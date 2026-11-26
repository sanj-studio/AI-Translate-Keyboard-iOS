#if !SWIFT_PACKAGE && canImport(UIKit)
import Foundation
import UIKit
import UniformTypeIdentifiers
import Testing
@testable import AIChatTranslator

/// Actual coordinator/decoder plus injected boundary counters, and native
/// framework-decoded String delivery. NOT_SYSTEM_CLIPBOARD, NOT_PERMISSION, NOT_DEVICE,
/// NOT_MODEL. These cases never invoke a general-pasteboard getter.
@MainActor @Suite(.serialized) struct ExplicitRecentPasteTests {
    @MainActor private final class HostProxy: NSObject, UITextDocumentProxy {
        var documentIdentifier = UUID()
        var writes = 0
        var deletes = 0
        var hasText = true
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var documentContextBeforeInput: String? { hasText ? "PUBLIC_HOST_PREFIX" : nil }
        var documentContextAfterInput: String? { hasText ? "PUBLIC_HOST_SUFFIX" : nil }
        func insertText(_ value: String) { writes += 1 }
        func deleteBackward() { deletes += 1 }
        func adjustTextPosition(byCharacterOffset offset: Int) {}
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
        func unmarkText() {}
    }

    @MainActor private final class Environment {
        let store: KeyboardDraftStore
        let dictionary: URL
        let host = HostProxy()
        var now = Date()
        var count = 10
        var selectionReads = 0
        var resumeReads = 0
        var metadataReads = 0
        var automaticReads = 0
        var clipboardText: String?
        var settings = TranslationSettings()
        init(store: KeyboardDraftStore, dictionary: URL) {
            self.store = store; self.dictionary = dictionary
            settings.keyboardDirectTranslation = true
        }
        func make() -> StandaloneKeyboardCoordinator {
            let receiver = RecentReplyCoordinator(settings: { self.settings }, fullAccess: { true }, now: { self.now })
            return .init(proxy: { self.host }, fullAccess: { false }, localStore: store,
                         dictionaryURL: dictionary, recentCoordinator: receiver,
                         readClipboardForExplicitEntry: {
                             self.automaticReads += 1
                             return self.clipboardText
                         },
                         userSelectedRecent: { self.selectionReads += 1 },
                         userResumedRecent: { self.resumeReads += 1 },
                         pasteboardChangeCount: { self.metadataReads += 1; return self.count },
                         now: { self.now })
        }
        var reads: Int { selectionReads + resumeReads + metadataReads + automaticReads }
    }

    private func withEnvironment(_ action: (Environment) throws -> Void) throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("v084-manual-paste-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try action(Environment(store: KeyboardDraftStore(directory: directory), dictionary: dictionary))
    }
    private func paste(_ text: String, into value: RecentReplyCoordinator) throws {
        let token = try #require(value.beginPaste())
        value.acceptPaste(text: text, token: token)
    }

    @Test func modeEntryRefreshAndRepeatedActivationNeverReadClipboardOrItsMetadata() throws {
        try withEnvironment { env in
            let value = env.make(); value.activate(); value.enterRecentReplies()
            for _ in 0..<3 { value.activate(); value.refresh(); value.recent.reload() }
            #expect(value.recentMode && value.recent.sourceText.isEmpty)
            #expect(env.reads == 0)
            #expect(!value.recent.working && value.recent.requestID == nil)
            #expect(env.host.writes == 0 && env.host.deletes == 0)
        }
    }

    @Test func returningToSendRefreshesTheCurrentHostWithoutReadingPasteboardAgain() throws {
        try withEnvironment { env in
            let keyboard = env.make()
            keyboard.activate()
            keyboard.refresh()
            #expect(keyboard.canTranslate)
            keyboard.openQuickReceive()
            #expect(keyboard.quickReceivePresented && env.metadataReads == 1 && env.automaticReads == 0)

            env.host.hasText = false
            env.host.documentIdentifier = UUID()
            keyboard.selectSendToolbar()
            #expect(!keyboard.quickReceivePresented && !keyboard.canTranslate)
            #expect(keyboard.lifecycle.activeDocumentID == env.host.documentIdentifier)
            #expect(env.metadataReads == 1 && env.automaticReads == 0 && env.host.writes == 0 && env.host.deletes == 0)
        }
    }

    @Test func optingInReadsOnceOnSelectionAndKeepsManualRepasteAvailable() throws {
        try withEnvironment { env in
            env.settings.pasteOnEnteringReceiveMode = true
            env.clipboardText = "สวัสดี"
            let value = env.make()
            value.activate()
            #expect(env.reads == 0)
            value.enterRecentReplies()
            #expect(env.automaticReads == 1 && value.recent.sourceText == "สวัสดี")
            #expect(value.recent.canTranslate && !value.recent.working && value.recent.requestID == nil)

            env.clipboardText = "ขอบคุณ"
            value.enterRecentReplies()
            value.refresh()
            value.deactivate()
            let reopened = env.make()
            reopened.activate()
            #expect(reopened.recentMode && reopened.recent.sourceText == "สวัสดี" && env.reads == 1)
            let receiver = UserInitiatedPasteControl.Receiver(model: reopened.recent)
            let scope = UUID()
            receiver.present(scope)
            receiver.receiveFromSystem(["ขอบคุณ"], presentationID: scope, epoch: reopened.recent.nativePasteEpoch)
            #expect(reopened.recent.sourceText == "ขอบคุณ" && env.reads == 1)
            #expect(reopened.recent.translatedText.isEmpty && reopened.recent.requestID == nil)
            #expect(env.host.writes == 0 && env.host.deletes == 0)
        }
    }

    @Test func unavailableAutomaticPasteDoesNotRetryAndCanBeReplacedManually() throws {
        try withEnvironment { env in
            env.settings.pasteOnEnteringReceiveMode = true
            let value = env.make()
            value.activate()
            value.enterRecentReplies()
            #expect(env.reads == 1 && !value.recent.canTranslate && !value.recent.pasting)
            value.enterRecentReplies()
            value.deactivate()
            value.activate()
            #expect(env.reads == 1 && value.recentMode && value.recent.sourceText.isEmpty)
            try paste("PUBLIC_MANUAL_FALLBACK", into: value.recent)
            #expect(value.recent.canTranslate && env.reads == 1)
            #expect(env.host.writes == 0 && env.host.deletes == 0)
        }
    }

    @Test func oldSettingsOptOutAndOptInSurvivesRoundTrip() throws {
        let oldSettings = try JSONDecoder().decode(TranslationSettings.self, from: Data("{}".utf8))
        #expect(!oldSettings.pasteOnEnteringReceiveMode)
        var updated = oldSettings
        updated.pasteOnEnteringReceiveMode = true
        let restored = try JSONDecoder().decode(TranslationSettings.self, from: JSONEncoder().encode(updated))
        #expect(restored == updated)
    }

    @Test func copyContinuationRestoresModeWithoutReadingEvenWhenTheClipboardVersionChanges() throws {
        try withEnvironment { env in
            let value = env.make(); value.activate(); value.enterRecentReplies()
            try paste("PUBLIC_PREVIOUS_ORIGINAL", into: value.recent)
            value.deactivate(); env.count += 1; value.activate()
            #expect(value.recentMode && value.recent.sourceText == "PUBLIC_PREVIOUS_ORIGINAL")
            #expect(value.recent.canTranslate && value.recent.canRetranslate)
            #expect(value.recent.notice.contains("上次") && value.recent.notice.contains("重新粘贴"))
            #expect(env.reads == 0)
            value.deactivate(); env.host.documentIdentifier = UUID()
            let rebuilt = env.make(); rebuilt.activate()
            #expect(rebuilt.recentMode && rebuilt.recent.sourceText.isEmpty)
            #expect(!rebuilt.recent.canTranslate && env.reads == 0)
            try paste("PUBLIC_NEW_MANUALLY_PASTED_ORIGINAL", into: rebuilt.recent)
            #expect(rebuilt.recent.sourceText == "PUBLIC_NEW_MANUALLY_PASTED_ORIGINAL")
            #expect(rebuilt.recent.translatedText.isEmpty && rebuilt.recent.requestID == nil)
            #expect(env.reads == 0 && env.host.writes == 0 && env.host.deletes == 0)
        }
    }

    @Test func nativeReceiverAcceptsOnlyExplicitlyDecodedTextAndDoesNotTranslate() {
        let value = RecentReplyCoordinator(settings: { TranslationSettings() }, fullAccess: { false })
        value.activate()
        let receiver = UserInitiatedPasteControl.Receiver(model: value)
        let text = "PUBLIC_NATIVE_DECODED_STRING\nสวัสดี 🙂\n明天 9:30。"
        let scope = UUID(); receiver.present(scope)
        #expect(value.sourceText.isEmpty && !value.pasting)
        receiver.receiveFromSystem([text], presentationID: scope, epoch: value.nativePasteEpoch)
        #expect(value.sourceText == text && !value.pasting)
        #expect(value.translatedText.isEmpty && value.requestID == nil && !value.working)
        receiver.dismiss(scope)
    }

    @Test func emptyUnsupportedTextAndMultipleDecodedItemsKeepPriorOriginalAndDoNotRequestTranslation() throws {
        for kind in 0..<3 {
            let value = RecentReplyCoordinator(settings: { TranslationSettings() }, fullAccess: { false })
            value.activate(); try paste("PUBLIC_PREVIOUS_ORIGINAL", into: value)
            let receiver = UserInitiatedPasteControl.Receiver(model: value)
            let scope = UUID(); receiver.present(scope)
            // No String callback can contain an image or raw provider error.
            // An empty decoded result and an empty text payload are exercised
            // here without claiming that the system image path was operated.
            let strings: [String]
            if kind == 0 { strings = [] }
            else if kind == 1 { strings = [""] }
            else { strings = ["PUBLIC_A", "PUBLIC_B"] }
            receiver.receiveFromSystem(strings, presentationID: scope, epoch: value.nativePasteEpoch)
            #expect(value.sourceText == "PUBLIC_PREVIOUS_ORIGINAL" && !value.pasting)
            #expect(value.translatedText.isEmpty && value.requestID == nil && !value.working)
            #expect(value.notice.contains(kind == 2 ? "多个项目" : "没有可粘贴"))
            #expect(value.notice.contains("上一条原文"))
            receiver.dismiss(scope)
        }
    }
}
#endif
