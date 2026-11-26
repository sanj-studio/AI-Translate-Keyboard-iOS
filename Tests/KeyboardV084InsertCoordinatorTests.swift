#if !SWIFT_PACKAGE && canImport(UIKit)
import Foundation
import UIKit
import Testing
@testable import AIChatTranslator

/// Production coordinator + bundled pinyin decoder + a scoped host boundary.
/// Preview responses below are conspicuous OFFLINE fixtures. These assertions
/// are not real translation, a physical extension, chat sending or provider QA.
@MainActor @Suite(.serialized) struct KeyboardV084InsertCoordinatorTests {
    @MainActor final class HostProxy: NSObject, UITextDocumentProxy {
        var text = "前|后"
        var cursor = 1
        var documentIdentifier = UUID()
        var returnKeyType: UIReturnKeyType = .default
        var reflectsWrites = true
        var consumesReturn = false
        var inserts: [String] = []
        var deletes = 0
        var hasText: Bool { !text.isEmpty }
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var documentContextBeforeInput: String? { (text as NSString).substring(to: cursor) }
        var documentContextAfterInput: String? { (text as NSString).substring(from: cursor) }
        var point: KeyboardInsertionPoint {
            .init(snapshot: .init(documentID: documentIdentifier, before: documentContextBeforeInput,
                                  selected: nil, after: documentContextAfterInput), hasText: hasText)
        }
        func insertText(_ value: String) {
            inserts.append(value)
            guard reflectsWrites else { return }
            if consumesReturn, value == "\n" { text = ""; cursor = 0; return }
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

    @Test func onlyExplicitReturnCanRequestHostActionAndTraitsAreRechecked() throws {
        try withFixture { model, host, _, _ in
            try choose("nihao", chinese: "你好", on: model)
            host.returnKeyType = .send
            host.consumesReturn = true
            model.refresh()
            #expect(model.returnAction == .draftNewline)
            try preview(model, host: host, output: "Hello\n")
            model.insert()
            #expect(host.inserts == ["Hello"])
            #expect(model.returnAction.title == "发送")
            let stale = model.returnAction
            host.returnKeyType = .search
            model.pressReturn(stale)
            #expect(host.inserts == ["Hello"] && model.returnAction.title == "搜索")
            host.returnKeyType = .send; model.refresh()
            model.pressReturn(model.returnAction)
            #expect(host.inserts == ["Hello", "\n"] && host.text.isEmpty)
            #expect(!model.returnEnabled && model.hostPendingInput == nil)
            model.pressReturn(.hostAction(.send))
            #expect(host.inserts.count == 2)
            host.returnKeyType = .done; model.refresh()
            #expect(model.returnEnabled && model.returnAction.title == "完成")
        }
    }

    @Test func literalHostNewlineIsSeparateFromATranslationDraftNewline() throws {
        try withFixture { model, host, _, _ in
            try choose("nihao", chinese: "你好", on: model)
            model.pressReturn(model.returnAction)
            #expect(model.draft.committedText == "你好\n" && host.inserts.isEmpty)
            model.clearDraft()
            try choose("nihao", chinese: "你好", on: model)
            try preview(model, host: host, output: "Hello")
            model.insert()
            #expect(model.returnAction == .hostNewline)
            model.pressReturn(model.returnAction)
            #expect(host.inserts == ["Hello", "\n"])
            #expect(model.draft.committedText.isEmpty)
        }
    }

    @Test func quickHostDeleteAndTemporaryEditingPreservePendingAIDraftAndMode() throws {
        try withFixture { model, host, store, _ in
            try choose("nihao", chinese: "你好", on: model)
            model.type("w")
            let original = model.draft
            model.deleteHostCharacter()
            #expect(host.text == "|后" && host.deletes == 1)
            #expect(model.draft == original)
            model.enterHostEditing(temporarily: true)
            #expect(model.temporaryHostDocumentID == host.documentIdentifier)
            #expect(model.state == .hostEditing && model.lifecycle.preferredInput == .aiInput)
            #expect(try store.loadInputPreference() == .aiInput)
            model.type("？")
            #expect(host.inserts == ["？"] && model.draft == original)
            model.deactivate(); model.activate()
            #expect(model.temporaryHostDocumentID == nil && model.state == .hostEditing)
            #expect(model.draft == original)
            model.beginAIComposition()
            model.enterHostEditing(temporarily: true)
            model.beginAIComposition()
            #expect(model.state == .aiComposing && model.draft == original)
        }
    }

    @Test func undoOnlyRemovesTheVerifiedInsertionAtTheSameCursorOnce() throws {
        try withFixture { model, host, _, _ in
            for fixture in ["Hello🙂", "Hello"] {
                try choose("nihao", chinese: "你好", on: model)
                try preview(model, host: host, output: fixture)
                model.insert()
                #expect(model.canUndoHostInsertion)
                if fixture == "Hello" {
                    host.cursor -= 1; model.hostChanged()
                    #expect(!model.canUndoHostInsertion)
                }
                let deletes = host.deletes
                model.undoHostInsertion(); model.undoHostInsertion()
                #expect(host.deletes - deletes == (fixture == "Hello🙂" ? fixture.count : 0))
                #expect(host.text == (fixture == "Hello🙂" ? "前|后" : "前Hello|后"))
                #expect(!model.canUndoHostInsertion && model.draft.committedText.isEmpty)
            }
        }
    }

    @Test func emailCompletionFollowsHostEditsAndInsertsOnlyOneDomain() throws {
        try withFixture { model, host, _, _ in
            host.text = "你好 sample-user 后文"
            host.cursor = ("你好 sample-user" as NSString).length
            model.enterHostEditing()
            model.showLayout(KeyboardSymbolPage.symbols.rawValue)
            model.type("@")
            let offer = try #require(model.emailDomainOffer)
            model.chooseEmailDomain("gmail.com", offerID: offer.id)
            model.chooseEmailDomain("outlook.com", offerID: offer.id)
            #expect(host.text == "你好 sample-user@gmail.com 后文")
            #expect(host.inserts == ["@", "gmail.com"] && host.deletes == 0)
            #expect(model.emailDomainOffer == nil)
            #expect(model.draft.committedText.isEmpty)
        }
    }

    @Test func externallyPastedEmailCanBeCompletedOrTypedManuallyInEnglish() throws {
        try withFixture { model, host, _, _ in
            model.enterHostEditing()
            if !model.english { model.toggleEnglish() }
            host.text = "你好 sample-user@"
            host.cursor = (host.text as NSString).length
            model.hostChanged()
            let pasted = try #require(model.emailDomainOffer)
            model.type("g")
            #expect(model.emailDomainOffer == nil)
            model.chooseEmailDomain("gmail.com", offerID: pasted.id)
            #expect(host.inserts == ["g"])
            model.backspace()
            let recovered = try #require(model.emailDomainOffer)
            model.chooseEmailDomain("proton.me", offerID: recovered.id)
            #expect(host.text == "你好 sample-user@proton.me")
            #expect(host.inserts == ["g", "proton.me"] && host.deletes == 1)
        }
    }

    @Test func switchingCaretOrInputFieldRevokesOldEmailButtons() throws {
        try withFixture { model, host, _, _ in
            host.text = "sample-user@"
            host.cursor = host.text.utf16.count
            model.enterHostEditing()
            let original = try #require(model.emailDomainOffer)
            host.cursor -= 1
            model.chooseEmailDomain("gmail.com", offerID: original.id)
            #expect(host.inserts.isEmpty && model.emailDomainOffer == nil)
            host.cursor += 1
            model.hostChanged(selectionChanged: true)
            let restored = try #require(model.emailDomainOffer)
            host.documentIdentifier = UUID()
            model.chooseEmailDomain("gmail.com", offerID: restored.id)
            #expect(host.inserts.isEmpty && model.emailDomainOffer == nil)
            model.hostChanged()
            #expect(model.emailDomainOffer?.id != restored.id)
            model.backspace()
            #expect(host.text == "sample-user" && model.emailDomainOffer == nil)
        }
    }

    @Test func activePinyinAndManualDismissalTakePriorityOverEmail() throws {
        try withFixture { model, host, _, _ in
            host.text = "a@"
            host.cursor = 2
            model.enterHostEditing()
            let first = try #require(model.emailDomainOffer)
            model.dismissEmailDomains(offerID: first.id)
            model.refresh()
            #expect(model.emailDomainOffer == nil)
            host.text = "b@"
            model.hostChanged()
            let updated = try #require(model.emailDomainOffer)
            model.type("n"); model.type("i")
            #expect(model.compositionText == "ni" && model.emailDomainOffer == nil)
            model.chooseEmailDomain("gmail.com", offerID: updated.id)
            #expect(host.inserts.isEmpty && model.compositionText == "ni")
            #expect(!model.candidatePresentationPage(offset: 0, limit: 6, generation: model.candidateGeneration).isEmpty)
        }
    }

    private func withFixture(_ action: (StandaloneKeyboardCoordinator, HostProxy, KeyboardDraftStore, URL) throws -> Void) throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("v084-insert-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try KeyboardDraftStore(directory: directory)
        try store.saveInputPreference(.aiInput)
        var settings = TranslationSettings(); settings.target = .english
        try store.saveSettings(settings)
        let host = HostProxy()
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false },
                                                  localStore: store, dictionaryURL: dictionary)
        model.activate(); model.beginAIComposition()
        try action(model, host, store, dictionary)
    }
    private func choose(_ spelling: String, chinese: String, on model: StandaloneKeyboardCoordinator) throws {
        for key in spelling { model.type(String(key)) }
        #expect(model.compositionText == spelling)
        let generation = model.candidateGeneration
        let candidates = model.candidatePresentationPage(offset: 0, limit: 128, generation: generation)
        let candidate = try #require(candidates.first { $0.text == chinese }, "Actual bundled decoder must supply the expected public word")
        model.choose(candidate.index, generation: generation)
        #expect(model.draft.committedText == chinese && model.draft.composition.isEmpty)
    }
    @discardableResult private func preview(_ model: StandaloneKeyboardCoordinator, host: HostProxy,
                                            output: String) throws -> UUID {
        var session = try KeyboardDraftTranslation(draft: model.draft, settings: model.requestSettings, point: host.point)
        try session.receive(.init(requestID: session.request.id, text: output,
                                  provider: "UNIT_FIXTURE_NOT_A_REAL_TRANSLATION"))
        model.session = session
        try model.interaction.beginTranslation(); try model.interaction.showPreview()
        #expect(model.insertionDecision == .allowed)
        return session.request.id
    }

    @Test func twoDistinctPinyinDraftsInsertOnceEachWithoutModeSwitchAndKeepExistingHostText() throws {
        try withFixture { model, host, store, dictionary in
            let settings = model.requestSettings
            var ids = Set<UUID>()
            for (spelling, chinese, fixture) in [
                ("nihao", "你好", "UNIT_FIXTURE_FIRST"),
                ("zaijian", "再见", "UNIT_FIXTURE_SECOND")
            ] {
                #expect(model.state == .aiComposing && model.lifecycle.mode == .aiInput && !model.recentMode)
                try choose(spelling, chinese: chinese, on: model)
                let count = host.inserts.count, previousHost = host.text
                let id = try preview(model, host: host, output: fixture)
                #expect(ids.insert(id).inserted && host.text == previousHost)
                model.insert()
                #expect(model.state == .aiComposing && model.lifecycle.mode == .aiInput)
                #expect(model.session == nil && model.draft.committedText.isEmpty && model.draft.composition.isEmpty)
                #expect(!model.draft.hasUnverifiedInsertion && host.inserts.count == count + 1)
                #expect(host.inserts.last == fixture && model.requestSettings == settings)
                let saved = try #require(try store.load())
                #expect(saved.buffer == model.draft && saved.interactionState == .aiComposing)
                model.insert(); model.backspace()
                #expect(host.inserts.count == count + 1 && host.deletes == 0)
            }
            #expect(host.text == "前UNIT_FIXTURE_FIRSTUNIT_FIXTURE_SECOND|后")
            #expect(host.inserts == ["UNIT_FIXTURE_FIRST", "UNIT_FIXTURE_SECOND"] && ids.count == 2)
            // A new extension starts in direct input, preserving the target
            // without reviving the previous draft's preview or insertion.
            model.deactivate()
            let rebuilt = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false },
                                                          localStore: store, dictionaryURL: dictionary)
            rebuilt.activate(); rebuilt.insert()
            #expect(rebuilt.state == .hostEditing && rebuilt.lifecycle.mode == .hostEditing)
            #expect(rebuilt.draft.committedText.isEmpty && rebuilt.session == nil && rebuilt.requestSettings == settings)
            #expect(host.inserts.count == 2 && host.deletes == 0)
            rebuilt.enterHostEditing(); rebuilt.backspace()
            #expect(rebuilt.state == .hostEditing && rebuilt.lifecycle.mode == .hostEditing)
            #expect(host.deletes == 1 && host.text == "前UNIT_FIXTURE_FIRSTUNIT_FIXTURE_SECON|后")
        }
    }

    @Test func cancelledAndUnverifiedPreviewRetainOwnedSourceWithoutImplicitHostMode() throws {
        try withFixture { model, host, _, _ in
            try choose("nihao", chinese: "你好", on: model)
            try preview(model, host: host, output: "UNIT_FIXTURE_CANCEL")
            model.cancel()
            #expect(model.state == .aiComposing && model.lifecycle.mode == .aiInput)
            #expect(model.draft.committedText == "你好" && host.text == "前|后" && host.inserts.isEmpty)
            try preview(model, host: host, output: "UNIT_FIXTURE_UNVERIFIED")
            host.reflectsWrites = false
            model.insert()
            #expect(model.state == .translationPreview && model.draft.hasUnverifiedInsertion)
            #expect(model.draft.committedText == "你好" && host.text == "前|后")
            model.insert()
            #expect(host.inserts == ["UNIT_FIXTURE_UNVERIFIED"])
            model.acknowledge(keep: false)
            #expect(model.state == .aiComposing && model.lifecycle.mode == .aiInput)
            #expect(model.draft.committedText.isEmpty && !model.draft.hasUnverifiedInsertion)
            #expect(host.text == "前|后" && host.inserts == ["UNIT_FIXTURE_UNVERIFIED"])
        }
    }

    @Test func confirmationUsesOneCleanProxyWriteForThaiAndEnglishEvenWithSendReturnTrait() throws {
        try withFixture { model, host, store, _ in
            host.returnKeyType = .send
            for (target, raw, expected) in [
                (TranslationLanguage.thai, "คุณกินอะไร\n", "คุณกินอะไร"),
                (.english, "\r\nWhat are you eating?\u{2029}", "What are you eating?")
            ] {
                var settings = model.settings; settings.target = target
                try store.saveSettings(settings); model.activate()
                try choose("nihao", chinese: "你好", on: model)
                try preview(model, host: host, output: raw)
                let start = host.inserts.count
                model.insert(); model.insert()
                #expect(Array(host.inserts.dropFirst(start)) == [expected])
                #expect(!model.draft.hasUnverifiedInsertion && model.draft.committedText.isEmpty)
            }
            #expect(host.text == "前คุณกินอะไรWhat are you eating?|后")
        }
    }

    @Test func multilineConfirmationPreservesBodyAndDoesNotWriteToAnActionReturnHost() throws {
        try withFixture { model, host, _, _ in
            try choose("nihao", chinese: "你好", on: model)
            model.newline()
            model.type("🙂")
            try preview(model, host: host, output: "Hello\n🙂\r\n")
            host.returnKeyType = .send
            model.insert()
            #expect(host.inserts.isEmpty && !model.draft.hasUnverifiedInsertion)
            #expect(model.draft.committedText == "你好\n🙂")
            host.returnKeyType = .default
            model.insert(); model.insert()
            #expect(host.inserts == ["Hello\n🙂"])
            #expect(host.text == "前Hello\n🙂|后")
        }
    }

    @Test func finishingAIDraftPreservesTheSeparateUnconfirmedHostPinyinAndItsOwner() throws {
        try withFixture { model, host, store, _ in
            model.enterHostEditing()
            for key in "mingtian" { model.type(String(key)) }
            #expect(model.state == .hostEditing && model.hostComposition == "mingtian")
            let beforeHost = try #require(try store.load())
            let ownedPinyin = try #require(beforeHost.hostPinyin)
            #expect(ownedPinyin.pinyin == "mingtian" && beforeHost.hostDocumentID == host.documentIdentifier)
            #expect(host.text == "前|后" && host.inserts.isEmpty)

            model.beginAIComposition()
            #expect(model.state == .aiComposing && model.hostComposition == "mingtian")
            try choose("nihao", chinese: "你好", on: model)
            try preview(model, host: host, output: "UNIT_FIXTURE_KEEP_PENDING")
            model.insert()
            #expect(model.state == .aiComposing && model.lifecycle.mode == .aiInput)
            #expect(model.draft.committedText.isEmpty && model.draft.composition.isEmpty)
            #expect(model.hostComposition == "mingtian")
            let afterAI = try #require(try store.load())
            #expect(afterAI.hostPinyin == ownedPinyin && afterAI.hostDocumentID == beforeHost.hostDocumentID)
            #expect(host.text == "前UNIT_FIXTURE_KEEP_PENDING|后" && host.inserts == ["UNIT_FIXTURE_KEEP_PENDING"])

            model.enterHostEditing()
            #expect(model.hostNeedsRebind && model.hostComposition == "mingtian")
            let candidate = try #require(model.candidatePresentationPage(offset: 0, limit: 128,
                generation: model.candidateGeneration).first { $0.text == "明天" })
            model.choose(candidate.index, generation: model.candidateGeneration)
            #expect(host.inserts == ["UNIT_FIXTURE_KEEP_PENDING"] && model.hostComposition == "mingtian")
            model.rebindHostComposition()
            #expect(!model.hostNeedsRebind)
            model.choose(candidate.index, generation: model.candidateGeneration)
            #expect(host.text == "前UNIT_FIXTURE_KEEP_PENDING明天|后")
            #expect(host.inserts == ["UNIT_FIXTURE_KEEP_PENDING", "明天"] && host.deletes == 0)
            #expect(model.hostComposition.isEmpty && model.draft.committedText.isEmpty)
        }
    }
}
#endif
