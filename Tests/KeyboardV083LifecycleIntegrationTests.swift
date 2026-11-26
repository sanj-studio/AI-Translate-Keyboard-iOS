#if !SWIFT_PACKAGE && canImport(UIKit)
import Foundation
import UIKit
import Testing
@testable import AIChatTranslator

/// The production coordinator, production bundled decoder and real temporary
/// stores, with a local proxy/clock/clipboard-metadata boundary. These are not
/// physical-keyboard, system-paste-permission or real-model acceptance results.
@MainActor @Suite(.serialized) struct KeyboardV083LifecycleIntegrationTests {
    @MainActor private final class HostProxy: NSObject, UITextDocumentProxy {
        var text = "HOST<>"
        var cursor = 5
        var documentIdentifier = UUID()
        var returnKeyType: UIReturnKeyType = .default
        var writes: [String] = []
        var deletes = 0
        var hasText: Bool { !text.isEmpty }
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var documentContextBeforeInput: String? { (text as NSString).substring(to: cursor) }
        var documentContextAfterInput: String? { (text as NSString).substring(from: cursor) }
        func insertText(_ value: String) {
            writes.append(value)
            text = (text as NSString).replacingCharacters(in: NSRange(location: cursor, length: 0), with: value)
            cursor += (value as NSString).length
        }
        func deleteBackward() {
            deletes += 1
            guard cursor > 0 else { return }
            let range = (text as NSString).rangeOfComposedCharacterSequence(at: cursor - 1)
            text = (text as NSString).replacingCharacters(in: range, with: "")
            cursor = range.location
        }
        func adjustTextPosition(byCharacterOffset offset: Int) {
            cursor = max(0, min((text as NSString).length, cursor + offset))
        }
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
        func unmarkText() {}
    }

    @MainActor private final class Environment {
        let store: KeyboardDraftStore
        let dictionary: URL
        let host = HostProxy()
        var now = Date()
        var changeCount: Int? = 10
        var metadataReads = 0
        var explicitRecentSelections = 0
        var resumedRecentReads = 0
        var settings = TranslationSettings()

        init(directory: URL, dictionary: URL, preferredInput: KeyboardInputPreference?) throws {
            store = try .init(directory: directory); self.dictionary = dictionary
            if let preferredInput { try store.saveInputPreference(preferredInput) }
            settings.keyboardDirectTranslation = true
        }

        func coordinator(host: HostProxy? = nil) -> StandaloneKeyboardCoordinator {
            let selectedHost = host ?? self.host
            // The enclosing coordinator denies all production Keychain/App Group
            // access. Receiver eligibility alone is injected to test confirmed
            // versus stale source gating; no translate method is called.
            let receiver = RecentReplyCoordinator(settings: { self.settings }, fullAccess: { true }, now: { self.now })
            return .init(proxy: { selectedHost }, fullAccess: { false }, localStore: store,
                         dictionaryURL: dictionary, recentCoordinator: receiver,
                         userSelectedRecent: { self.explicitRecentSelections += 1 },
                         userResumedRecent: { self.resumedRecentReads += 1 },
                         pasteboardChangeCount: { self.metadataReads += 1; return self.changeCount },
                         now: { self.now })
        }
    }

    private func withEnvironment(preferredInput: KeyboardInputPreference? = .aiInput, _ action: (Environment) throws -> Void) throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"),
                                      "Use the App's actual local input dictionary")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("v083-lifecycle-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try action(Environment(directory: directory, dictionary: dictionary, preferredInput: preferredInput))
    }
    private func type(_ value: String, on model: StandaloneKeyboardCoordinator) {
        for character in value { model.type(String(character)) }
    }
    private func paste(_ text: String, into model: StandaloneKeyboardCoordinator) throws {
        let token = try #require(model.recent.beginPaste())
        model.recent.acceptPaste(text: text, token: token)
        #expect(model.recent.sourceText == text && model.recent.canTranslate)
    }

    @Test func returnCommitsRawPinyinWithoutSendingOrAddingANewline() throws {
        try withEnvironment { env in
            let model = env.coordinator()
            model.activate(); model.beginAIComposition()
            type("nihao", on: model)
            model.newline()
            #expect(model.draft.committedText == "nihao" && model.compositionText.isEmpty)
            #expect(!model.english && env.host.writes.isEmpty)
            model.newline()
            #expect(model.draft.committedText == "nihao\n")

            model.enterHostEditing()
            env.host.returnKeyType = .send
            type("nihao", on: model)
            model.newline()
            #expect(env.host.text == "HOST<nihao>" && env.host.writes == ["nihao"])
            #expect(model.compositionText.isEmpty && !model.english)
            model.newline()
            #expect(env.host.writes == ["nihao"], "An empty composition must still honor the host send-key fence")
        }
    }

    @Test func emojiUsesTheActiveEditorWithoutDiscardingPinyinOrReadingRecentText() throws {
        try withEnvironment { env in
            let model = env.coordinator()
            model.activate(); model.beginAIComposition()
            type("nihao", on: model)
            model.insertEmoji("😊")
            #expect(model.draft.committedText == "😊" && model.compositionText == "nihao")
            #expect(env.host.writes.isEmpty)
            model.choose(0)
            #expect(model.draft.committedText == "😊你好")
            model.enterHostEditing()
            type("nihao", on: model)
            model.insertEmoji("👍🏽")
            #expect(env.host.text == "HOST<👍🏽>")
            #expect(model.compositionText == "nihao")
            model.choose(0)
            #expect(env.host.text == "HOST<👍🏽你好>")
            model.enterRecentReplies()
            model.insertEmoji("😂")
            #expect(env.host.writes == ["👍🏽", "你好"])
            #expect(model.draft.committedText == "😊你好" && model.recent.sourceText.isEmpty)
        }
    }

    @Test func duplicateActivationHonorsTheCurrentExplicitHostChoice() throws {
        try withEnvironment { env in
            let model = env.coordinator(); model.activate()
            #expect(model.state == .hostEditing && !model.recentMode)
            model.beginAIComposition(); model.enterHostEditing(); model.toggleEnglish(); type("japan", on: model)
            model.activate(); model.activate()
            #expect(model.state == .hostEditing && model.english && !model.recentMode)
            #expect(env.host.text == "HOST<japan>" && env.host.writes.joined() == "japan")
            #expect(model.draft.committedText.isEmpty && env.metadataReads == 0)
            #expect(env.explicitRecentSelections == 0 && env.resumedRecentReads == 0)
        }
    }

    @Test func hostSelectionSurvivesDisappearanceDocumentChangeAndRecreation() throws {
        try withEnvironment { env in
            let model = env.coordinator(); model.activate(); model.beginAIComposition(); model.toggleEnglish()
            type("japan", on: model); model.enterHostEditing(); model.type("x")
            #expect(model.state == .hostEditing && env.host.text == "HOST<x>")
            model.deactivate(); model.activate()
            #expect(model.state == .hostEditing && model.english && !model.recentMode)
            #expect(model.draft.committedText == "japan" && model.draft.composition.isEmpty)
            #expect(env.host.text == "HOST<x>" && env.host.writes == ["x"] && env.metadataReads == 0)
            let other = HostProxy()
            let reopened = env.coordinator(host: other); reopened.activate()
            #expect(reopened.state == .hostEditing && reopened.committedText.isEmpty && reopened.compositionText.isEmpty)
            #expect(other.writes.isEmpty)
            reopened.type("y")
            #expect(other.text == "HOST<y>" && reopened.draft.committedText == "japan")
            reopened.beginAIComposition()
            let ai = env.coordinator(); ai.activate()
            #expect(ai.state == .hostEditing && ai.draft.committedText == "japan")
            ai.beginAIComposition()
            #expect(ai.state == .aiComposing && ai.draft.committedText == "japan")
        }
    }

    @Test func freshInstallAndLegacyModeRecordDefaultToDirectInputWithoutLosingDraft() throws {
        try withEnvironment(preferredInput: nil) { env in
            let fresh = env.coordinator(); fresh.activate()
            #expect(fresh.state == .hostEditing && fresh.lifecycle.mode == .hostEditing)
            #expect(try env.store.loadInputPreference() == nil)
            try env.store.save(.init(buffer: .init(committedText: "PUBLIC_EXISTING_DRAFT"), pinyin: nil,
                                     englishMode: false, interactionState: .aiComposing))
            let migrated = env.coordinator(); migrated.activate()
            #expect(migrated.state == .hostEditing && migrated.draft.committedText == "PUBLIC_EXISTING_DRAFT")
            migrated.beginAIComposition()
            #expect(migrated.state == .aiComposing && migrated.draft.committedText == "PUBLIC_EXISTING_DRAFT")
            migrated.enterHostEditing()
            #expect(try env.store.loadInputPreference() == .hostEditing)
        }
    }

    @Test func temporaryRecentModeDoesNotOverwriteHostPreferenceOrExposeAnotherDocument() throws {
        try withEnvironment { env in
            let model = env.coordinator(); model.activate(); model.enterHostEditing()
            model.enterRecentReplies()
            try paste("PUBLIC_OTHER_DOCUMENT", into: model)
            let ticket = try #require(model.lifecycle.recentTicket)
            model.deactivate()
            let reopened = env.coordinator(host: HostProxy()); reopened.activate()
            #expect(reopened.recentMode && reopened.recent.sourceText.isEmpty && !reopened.recent.canTranslate)
            #expect(try env.store.loadInputPreference() == .hostEditing)
            reopened.deactivate(); env.now = ticket.expiresAt
            let expired = env.coordinator(); expired.activate()
            #expect(expired.state == .hostEditing && !expired.recentMode && expired.recent.sourceText.isEmpty)
            #expect(env.host.writes.isEmpty && env.metadataReads == 0)
        }
    }

    @Test func successfulExplicitPasteStaysUsableAfterSameDocumentKeyboardRefocus() throws {
        for rebuild in [false, true] {
            try withEnvironment { env in
                let original = env.coordinator(); original.activate(); original.enterRecentReplies()
                try paste("สวัสดี PUBLIC_CONFIRMED_ONCE", into: original)
                let ticket = try #require(original.lifecycle.recentTicket)
                env.now = env.now.addingTimeInterval(20)
                original.deactivate()
                let restored = rebuild ? env.coordinator() : original
                restored.activate(); restored.activate()
                #expect(restored.recentMode && restored.recent.active)
                #expect(restored.recent.sourceText == "สวัสดี PUBLIC_CONFIRMED_ONCE")
                #expect(restored.recent.canTranslate && restored.recent.canRetranslate,
                        "The original was already explicitly pasted; same-document restoration must not require another paste")
                #expect(restored.recent.translatedText.isEmpty && restored.recent.requestID == nil)
                #expect(restored.lifecycle.recentTicket?.id == ticket.id &&
                        restored.lifecycle.recentTicket?.expiresAt == ticket.expiresAt)
                #expect(env.explicitRecentSelections == 0 && env.resumedRecentReads == 0 && env.metadataReads == 0)
                #expect(env.host.text == "HOST<>" && env.host.writes.isEmpty && env.host.deletes == 0)
            }
        }
    }

    @Test func selectingTheCurrentRecentModeDoesNotEraseConfirmedTextOrExtendItsDeadline() throws {
        try withEnvironment { env in
            let model = env.coordinator(); model.activate(); model.enterRecentReplies()
            try paste("PUBLIC_ALREADY_PASTED", into: model)
            let ticket = try #require(model.lifecycle.recentTicket)
            for _ in 0..<2 {
                env.now = env.now.addingTimeInterval(30)
                model.enterRecentReplies()
                #expect(model.recent.sourceText == "PUBLIC_ALREADY_PASTED" && model.recent.canTranslate)
                #expect(model.lifecycle.recentTicket?.id == ticket.id &&
                        model.lifecycle.recentTicket?.expiresAt == ticket.expiresAt,
                        "Choosing the already-active mode does not represent a fresh paste or renew the private lease")
                #expect(env.explicitRecentSelections == 0 && env.resumedRecentReads == 0 && env.metadataReads == 0)
            }
            env.now = ticket.expiresAt
            // A content-free event boundary is enough to exercise the owner's
            // checkpoint behavior without a model/provider request.
            model.recent.onEvent?(.translationStarted)
            #expect(model.lifecycle.recentTicket?.id == ticket.id &&
                    model.lifecycle.recentTicket?.expiresAt == ticket.expiresAt,
                    "Translate is not a new paste and cannot renew the expired recovery lease")
            model.deactivate(); model.activate()
            #expect(!model.recentMode && model.state == .hostEditing)
            #expect(model.recent.sourceText.isEmpty && model.recent.translatedText.isEmpty)
            #expect(env.host.text == "HOST<>" && env.host.writes.isEmpty && env.host.deletes == 0)
        }
    }

    @Test func interruptedOrFailedExplicitRepasteCannotRestoreConfirmationOfTheOldOriginal() throws {
        for cancelled in [false, true] {
            try withEnvironment { env in
                let original = env.coordinator(); original.activate(); original.enterRecentReplies()
                try paste("PUBLIC_PREVIOUS_SUCCESS", into: original)
                let attempt = try #require(original.recent.beginPaste())
                if cancelled { original.recent.cancelPaste(token: attempt) }
                else { original.recent.failPaste(token: attempt, failure: .unavailable) }
                #expect(original.recent.sourceText == "PUBLIC_PREVIOUS_SUCCESS" && !original.recent.canTranslate)
                original.deactivate(); env.now = env.now.addingTimeInterval(10)
                let restored = env.coordinator(); restored.activate()
                #expect(restored.recentMode && restored.recent.sourceText == "PUBLIC_PREVIOUS_SUCCESS")
                #expect(!restored.recent.canTranslate && !restored.recent.canRetranslate && restored.recent.translatedText.isEmpty,
                        "An unsuccessful new paste must not silently reconfirm its retained previous original")
                try paste("PUBLIC_NEW_EXPLICIT_SUCCESS", into: restored)
                #expect(restored.recent.canTranslate && restored.recent.sourceText == "PUBLIC_NEW_EXPLICIT_SUCCESS")
                #expect(env.explicitRecentSelections == 0 && env.resumedRecentReads == 0 && env.metadataReads == 0)
                #expect(env.host.text == "HOST<>" && env.host.writes.isEmpty && env.host.deletes == 0)
            }
        }
    }

    @Test func legacyRecentCacheWithoutAConfirmationMarkerCannotBecomeConfirmedOnRestore() throws {
        for completed in [false, true] {
            try withEnvironment { env in
                let original = env.coordinator(); original.activate(); original.enterRecentReplies()
                try paste("PUBLIC_LEGACY_ORIGINAL", into: original); original.deactivate()
                let file = env.store.directory.appendingPathComponent("RecentFlowV083/recent-flow-v083.json")
                let bytes = try Data(contentsOf: file)
                var record = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                let payload = try #require(record["payload"] as? [String: Any])
                let legacyFields: Set<String> = ["original", "translated", "pastedAt", "direction", "requestID"]
                record["payload"] = payload.filter { legacyFields.contains($0.key) }
                if completed {
                    var ticket = try #require(record["ticket"] as? [String: Any])
                    ticket["stage"] = RecentReplyResumeTicket.Stage.activeCompleted.rawValue
                    record["ticket"] = ticket
                }
                // Rewrite both public fixture files to the old schema. The old
                // owner fence had no independent mode ticket.
                try JSONSerialization.data(withJSONObject: record).write(to: file, options: .atomic)
                let ownerFile = file.deletingLastPathComponent().appendingPathComponent("AccessV083/current-owner.json")
                var owner = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: ownerFile)) as? [String: Any])
                owner.removeValue(forKey: "ticket")
                try JSONSerialization.data(withJSONObject: owner).write(to: ownerFile, options: .atomic)
                env.now = env.now.addingTimeInterval(10)
                let restored = env.coordinator(); restored.activate()
                #expect(restored.recentMode && restored.recent.sourceText == "PUBLIC_LEGACY_ORIGINAL")
                #expect(!restored.recent.canTranslate && !restored.recent.canRetranslate && restored.recent.translatedText.isEmpty)
                #expect(env.explicitRecentSelections == 0 && env.resumedRecentReads == 0 && env.metadataReads == 0)
                #expect(env.host.text == "HOST<>" && env.host.writes.isEmpty && env.host.deletes == 0)
            }
        }
    }

    @Test func copyContinuationRetainsTheConfirmedOriginalUntilAManualNewPaste() throws {
        try withEnvironment { env in
            let model = env.coordinator(); model.activate(); model.enterRecentReplies()
            try paste("สวัสดี PUBLIC_A", into: model)
            #expect(env.explicitRecentSelections == 0 && env.resumedRecentReads == 0)
            model.deactivate(); env.changeCount = 11; model.activate()
            #expect(model.recentMode && model.recent.active && env.resumedRecentReads == 0)
            #expect(model.recent.sourceText == "สวัสดี PUBLIC_A" && model.recent.canTranslate)
            model.activate(); model.activate()
            #expect(env.resumedRecentReads == 0 && model.recent.canTranslate)
            try paste("ขอบคุณ PUBLIC_B", into: model)
            #expect(model.recent.translatedText.isEmpty && env.host.text == "HOST<>" && env.host.writes.isEmpty)
            #expect(model.draft.committedText.isEmpty)
        }
    }

    @Test func differentDocumentRestoresOnlyRecentModeWithoutRevealingOrErasingScopedPayload() throws {
        try withEnvironment { env in
            let original = env.coordinator(); original.activate(); original.enterRecentReplies()
            try paste("สวัสดี PUBLIC_RESTART", into: original)
            original.deactivate(); env.changeCount = 11
            let otherHost = HostProxy(), foreign = env.coordinator(host: otherHost)
            foreign.activate()
            #expect(foreign.recentMode && foreign.state == .hostEditing)
            #expect(foreign.recent.sourceText.isEmpty && foreign.recent.translatedText.isEmpty)
            #expect(!foreign.recent.canTranslate && !foreign.recent.canRetranslate)
            #expect(env.resumedRecentReads == 0 && env.explicitRecentSelections == 0 && otherHost.writes.isEmpty)
            for _ in 0..<2 {
                foreign.activate(); foreign.deactivate(); foreign.activate()
                #expect(foreign.recentMode && foreign.recent.sourceText.isEmpty && foreign.recent.translatedText.isEmpty)
                #expect(!foreign.recent.canTranslate && env.resumedRecentReads == 0)
            }
            let cache = try KeyboardTransientStore(directory: env.store.directory.appendingPathComponent("RecentFlowV083"))
            let retained = try cache.load(documentID: env.host.documentIdentifier, now: env.now)
            #expect(retained?.payload?.original == "สวัสดี PUBLIC_RESTART",
                    "Restoring an empty mode in a new document must not overwrite or clear the old scoped payload")
            let rebuilt = env.coordinator(); rebuilt.activate()
            #expect(rebuilt.recentMode && rebuilt.recent.sourceText == "สวัสดี PUBLIC_RESTART")
            #expect(rebuilt.recent.canTranslate && env.resumedRecentReads == 0)
            rebuilt.activate()
            #expect(env.resumedRecentReads == 0 && env.explicitRecentSelections == 0)
            #expect(env.host.text == "HOST<>" && env.host.writes.isEmpty)
        }
    }

    @Test func manualPasteFromModeOnlyRecoveryCreatesANewDocumentScopedPayload() throws {
        try withEnvironment { env in
            let original = env.coordinator(); original.activate(); original.enterRecentReplies()
            try paste("สวัสดี PUBLIC_OLD_SCOPE", into: original); original.deactivate()
            env.changeCount = 11
            let newHost = HostProxy(), fresh = env.coordinator(host: newHost)
            fresh.activate()
            #expect(fresh.recentMode && fresh.recent.sourceText.isEmpty && fresh.recent.translatedText.isEmpty)
            #expect(!fresh.recent.canTranslate && env.resumedRecentReads == 0)
            try paste("ขอบคุณ PUBLIC_NEW_SCOPE", into: fresh)
            #expect(fresh.recent.sourceText == "ขอบคุณ PUBLIC_NEW_SCOPE" && fresh.recent.translatedText.isEmpty)
            #expect(fresh.lifecycle.recentTicket?.documentID == newHost.documentIdentifier)
            let cache = try KeyboardTransientStore(directory: env.store.directory.appendingPathComponent("RecentFlowV083"))
            let newlyScoped = try cache.load(documentID: newHost.documentIdentifier, now: env.now)
            let oldScope = try cache.load(documentID: env.host.documentIdentifier, now: env.now)
            #expect(newlyScoped?.payload?.original == "ขอบคุณ PUBLIC_NEW_SCOPE" && oldScope == nil)
            #expect(env.resumedRecentReads == 0 && env.explicitRecentSelections == 0)
            #expect(env.host.text == "HOST<>" && newHost.text == "HOST<>" && env.host.writes.isEmpty && newHost.writes.isEmpty)
        }
    }

    @Test func explicitExitFromAnEmptyModeOnlyRecoveryEndsTheContinuation() throws {
        try withEnvironment { env in
            let original = env.coordinator(); original.activate(); original.enterRecentReplies()
            try paste("PUBLIC_OLD_EXIT_SCOPE", into: original); original.deactivate()
            let changedHost = HostProxy(), emptyMode = env.coordinator(host: changedHost)
            emptyMode.activate()
            #expect(emptyMode.recentMode && emptyMode.recent.sourceText.isEmpty && emptyMode.recent.translatedText.isEmpty)
            emptyMode.leaveRecentReplies(); emptyMode.deactivate()
            for host in [env.host, changedHost, HostProxy()] {
                let next = env.coordinator(host: host); next.activate()
                #expect(!next.recentMode && next.state == .hostEditing)
                #expect(next.recent.sourceText.isEmpty && next.recent.translatedText.isEmpty)
                #expect(host.writes.isEmpty && host.deletes == 0)
            }
            #expect(env.resumedRecentReads == 0 && env.explicitRecentSelections == 0)
        }
    }

    @Test func unconfirmedRecoveredSourceSurvivesAnotherDisappearanceAndProcessRebuild() throws {
        try withEnvironment { env in
            let original = env.coordinator(); original.activate(); original.enterRecentReplies()
            try paste("สวัสดี PUBLIC_UNCONFIRMED", into: original)
            let failedPaste = try #require(original.recent.beginPaste())
            original.recent.failPaste(token: failedPaste, failure: .unavailable)
            original.deactivate(); original.activate() // A failed new paste leaves the retained original unconfirmed.
            #expect(original.recentMode && original.recent.sourceText == "สวัสดี PUBLIC_UNCONFIRMED")
            #expect(!original.recent.canTranslate && env.resumedRecentReads == 0)
            original.deactivate()
            let rebuilt = env.coordinator(); rebuilt.activate()
            #expect(rebuilt.recentMode && rebuilt.recent.sourceText == "สวัสดี PUBLIC_UNCONFIRMED",
                    "A second focus loss must not erase the recoverable, explicitly unconfirmed original")
            #expect(!rebuilt.recent.canTranslate && !rebuilt.recent.canRetranslate && env.resumedRecentReads == 0)
            rebuilt.deactivate()
            let rebuiltAgain = env.coordinator(); rebuiltAgain.activate()
            #expect(rebuiltAgain.recentMode && rebuiltAgain.recent.sourceText == "สวัสดี PUBLIC_UNCONFIRMED")
            #expect(!rebuiltAgain.recent.canTranslate && env.host.text == "HOST<>" && env.host.writes.isEmpty)
            try paste("ขอบคุณ PUBLIC_NEW_CONFIRMATION", into: rebuiltAgain)
            #expect(rebuiltAgain.recent.canTranslate && env.resumedRecentReads == 0)
        }
    }

    @Test func processReplacementWithoutDisappearanceRetainsAnExplicitlyConfirmedOriginal() throws {
        for newCount in [10, 11] {
            try withEnvironment { env in
                let terminated = env.coordinator(); terminated.activate(); terminated.enterRecentReplies()
                try paste("สวัสดี PUBLIC_NO_DISAPPEAR_CALLBACK", into: terminated)
                // Deliberately omit deactivate: iOS can replace the extension
                // after its activePending checkpoint without a lifecycle callback.
                env.changeCount = newCount
                let replacement = env.coordinator(); replacement.activate()
                #expect(replacement.recentMode && replacement.recent.sourceText == "สวัสดี PUBLIC_NO_DISAPPEAR_CALLBACK")
                #expect(replacement.recent.canTranslate && replacement.recent.canRetranslate)
                #expect(env.resumedRecentReads == 0)
                replacement.activate(); replacement.activate()
                #expect(env.resumedRecentReads == 0)
                #expect(env.host.text == "HOST<>" && env.host.writes.isEmpty && env.host.deletes == 0)
            }
        }
    }

    @Test func documentChangeWhileVisibleDoesNotRevealPreviousRecentContent() throws {
        try withEnvironment { env in
            let model = env.coordinator(); model.activate(); model.enterRecentReplies()
            try paste("PUBLIC_PREVIOUS_DOCUMENT", into: model)
            env.host.documentIdentifier = UUID(); model.hostChanged()
            #expect(model.recentMode && model.state == .hostEditing)
            #expect(model.recent.sourceText.isEmpty && model.recent.translatedText.isEmpty)
            #expect(!model.recent.canTranslate && !model.recent.canRetranslate)
            #expect(env.resumedRecentReads == 0 && env.host.writes.isEmpty && env.host.deletes == 0)
        }
    }

    @Test func expiredRecentContinuationFallsBackToDirectInputWithoutLosingOwnedDraft() throws {
        try withEnvironment { env in
            let model = env.coordinator(); model.activate(); model.beginAIComposition(); model.toggleEnglish(); type("PUBLIC_AI", on: model)
            model.enterRecentReplies(); try paste("สวัสดี PUBLIC_EXPIRY", into: model)
            model.deactivate(); env.now = env.now.addingTimeInterval(RecentReplyResumeTicket.lifetime)
            env.changeCount = 11
            let rebuilt = env.coordinator(); rebuilt.activate()
            #expect(!rebuilt.recentMode && rebuilt.state == .hostEditing)
            #expect(rebuilt.draft.committedText == "PUBLIC_AI" && rebuilt.english)
            #expect(rebuilt.recent.sourceText.isEmpty && rebuilt.recent.translatedText.isEmpty)
            #expect(env.resumedRecentReads == 0 && env.host.writes.isEmpty)
        }
    }

    @Test func clipboardMetadataCannotInvalidateAnExplicitlyPastedOriginalOrTriggerARead() throws {
        for count: Int? in [10, 9, nil] {
            try withEnvironment { env in
                let model = env.coordinator(); model.activate(); model.enterRecentReplies()
                try paste("สวัสดี PUBLIC_PREVIOUS_COPY", into: model)
                model.deactivate(); env.changeCount = count; model.activate()
                #expect(model.recentMode && model.recent.sourceText == "สวัสดี PUBLIC_PREVIOUS_COPY")
                #expect(model.recent.canTranslate && model.recent.canRetranslate && env.resumedRecentReads == 0)
                try paste("PUBLIC_EXPLICIT_PASTE", into: model)
                #expect(model.recent.canTranslate && env.host.writes.isEmpty)
            }
        }
    }

    @Test func clipboardCounterRollbackNeverReadsOrInvalidatesTheConfirmedOriginal() throws {
        try withEnvironment { env in
            let model = env.coordinator(); model.activate(); model.enterRecentReplies()
            try paste("สวัสดี PUBLIC_COUNT_10", into: model)
            model.deactivate(); env.changeCount = 9; model.activate()
            #expect(model.recentMode && model.recent.canTranslate && env.resumedRecentReads == 0)
            model.deactivate(); env.changeCount = 10; model.activate()
            #expect(model.recentMode && model.recent.canTranslate && env.resumedRecentReads == 0,
                    "10 → 9 → 10 never reads the clipboard; the previously explicit paste remains the displayed original")
            #expect(env.host.writes.isEmpty)
        }
    }

    @Test func clearCancelAndExitRevokeModeWhileCompletionRetainsOnlyEmptyMode() throws {
        for action in 0..<4 {
            try withEnvironment { env in
                let model = env.coordinator(); model.activate(); model.enterRecentReplies()
                try paste("PUBLIC_CANCEL", into: model)
                switch action {
                case 0: model.recent.clear()
                case 1: model.recent.cancelForUser()
                case 2: model.leaveRecentReplies()
                default:
                    // A completion-event boundary fixture, not a model request.
                    // Exercise the coordinator's actual completion handler.
                    model.recent.onEvent?(.translated)
                    #expect(model.lifecycle.recentTicket?.stage == .activeCompleted)
                    // A foreign document may reopen the mode, never its content.
                    let changedHost = HostProxy(), changed = env.coordinator(host: changedHost)
                    changed.activate()
                    #expect(changed.recentMode && changed.state == .hostEditing)
                    #expect(changed.recent.sourceText.isEmpty && changed.recent.translatedText.isEmpty)
                    #expect(env.resumedRecentReads == 0 && changedHost.writes.isEmpty)
                }
                model.deactivate(); env.changeCount = 11
                let rebuilt = env.coordinator(); rebuilt.activate()
                #expect(rebuilt.recentMode == (action == 3) && rebuilt.state == .hostEditing)
                #expect(rebuilt.recent.sourceText.isEmpty && rebuilt.recent.translatedText.isEmpty)
                #expect(env.resumedRecentReads == 0 && env.host.writes.isEmpty && env.host.deletes == 0)
                let foreignHost = HostProxy(), foreign = env.coordinator(host: foreignHost)
                foreign.activate()
                #expect(foreign.recentMode == (action == 3) && foreign.state == .hostEditing)
                #expect(foreign.recent.sourceText.isEmpty && foreign.recent.translatedText.isEmpty)
                #expect(env.resumedRecentReads == 0 && foreignHost.writes.isEmpty && foreignHost.deletes == 0)
            }
        }
    }

    @Test func pendingSendPreviewSurvivesReconstructionButRequiresExplicitCursorRebind() throws {
        try withEnvironment { env in
            let original = env.coordinator(); original.activate(); original.beginAIComposition(); original.toggleEnglish()
            type("PUBLIC_OWNED_PREVIEW", on: original)
            let point = KeyboardInsertionPoint(snapshot: .init(documentID: env.host.documentIdentifier,
                before: env.host.documentContextBeforeInput, selected: nil, after: env.host.documentContextAfterInput), hasText: true)
            var session = try KeyboardDraftTranslation(draft: original.draft, settings: original.requestSettings,
                                                       point: point, now: env.now)
            let result = try TranslationResult(requestID: session.request.id, text: "PUBLIC_PREVIEW_FIXTURE_ONLY",
                                            completedAt: env.now, provider: "OFFLINE_FIXTURE_NOT_A_MODEL")
            try session.receive(result, now: env.now)
            original.session = session
            try original.interaction.beginTranslation(); try original.interaction.showPreview()
            original.deactivate()
            let rebuilt = env.coordinator(); rebuilt.activate()
            #expect(rebuilt.state == .hostEditing && rebuilt.session == nil)
            rebuilt.beginAIComposition()
            #expect(rebuilt.state == .translationPreview && rebuilt.session?.request.id == session.request.id)
            #expect(rebuilt.session?.result == result && rebuilt.session?.hostInvalidated == true)
            #expect(rebuilt.insertionDecision != .allowed)
            #expect(rebuilt.draft.committedText == "PUBLIC_OWNED_PREVIEW" && !rebuilt.draft.hasUnverifiedInsertion)
            rebuilt.rebind()
            #expect(rebuilt.insertionDecision == .allowed && rebuilt.session?.hostInvalidated == false)
            #expect(env.host.text == "HOST<>" && env.host.writes.isEmpty && env.host.deletes == 0)
            rebuilt.cancel()
            #expect(rebuilt.state == .aiComposing && rebuilt.draft.committedText == "PUBLIC_OWNED_PREVIEW")
            rebuilt.deactivate()
            let afterCancel = env.coordinator(); afterCancel.activate()
            #expect(afterCancel.state == .hostEditing && afterCancel.session == nil)
            #expect(afterCancel.draft.committedText == "PUBLIC_OWNED_PREVIEW" && env.host.writes.isEmpty)
        }
    }

    @Test func survivingOwnerDoesNotReplaceNewerOriginalWithAnOlderCheckpoint() throws {
        try withEnvironment { env in
            let model = env.coordinator(); model.activate(); model.enterRecentReplies()
            try paste("PUBLIC_OLDER_COPY", into: model)
            let file = env.store.directory.appendingPathComponent("RecentFlowV083/recent-flow-v083.json")
            let previousCheckpoint = try Data(contentsOf: file)
            env.now = env.now.addingTimeInterval(1)
            try paste("PUBLIC_NEWER_COPY", into: model)
            model.deactivate()
            // Reproduce a checkpoint that could not advance while protected.
            // No user's file is touched; this is the fixture's own directory.
            try previousCheckpoint.write(to: file, options: .atomic)
            model.activate()
            #expect(model.recentMode && model.recent.sourceText == "PUBLIC_NEWER_COPY")
            #expect(model.recent.canTranslate && env.resumedRecentReads == 0)
            #expect(env.host.writes.isEmpty && env.host.deletes == 0)
        }
    }
}
#endif
