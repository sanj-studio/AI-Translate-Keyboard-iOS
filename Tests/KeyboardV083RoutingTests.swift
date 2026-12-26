#if !SWIFT_PACKAGE && canImport(UIKit)
import Foundation
import UIKit
import Testing
@testable import AIChatTranslator

/// Coordinator + bundled pinyin decoder contracts. The proxy is a local boundary
/// spy, not Instagram, a physical keyboard, the system clipboard or a model.
@MainActor @Suite(.serialized) struct KeyboardV083RoutingTests {
    @MainActor private final class HostProxy: NSObject, UITextDocumentProxy {
        var text = "HOST<>"
        var cursor = 5
        var documentIdentifier = UUID()
        var returnKeyType: UIReturnKeyType = .default
        var writes: [String] = []
        var deletes = 0
        var markedWrites: [String] = []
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
        func setMarkedText(_ markedText: String, selectedRange: NSRange) { markedWrites.append(markedText) }
        func unmarkText() {}
    }

    private func withEnvironment(_ action: (KeyboardDraftStore, URL, HostProxy) throws -> Void) throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"),
                                      "The hosted App must provide the production local dictionary")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("v083-routing-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try KeyboardDraftStore(directory: directory)
        try store.saveInputPreference(.aiInput)
        try action(store, dictionary, HostProxy())
    }
    private func coordinator(_ store: KeyboardDraftStore, _ dictionary: URL, _ host: HostProxy) -> StandaloneKeyboardCoordinator {
        // Denies Keychain/production App Group access and all model requests.
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false },
                                                  localStore: store, dictionaryURL: dictionary)
        model.beginAIComposition()
        return model
    }
    private func type(_ value: String, on model: StandaloneKeyboardCoordinator) {
        for key in value { model.type(String(key)) }
    }

    @Test func choosingEnglishBeforeTypingJapanRoutesLiterallyToHost() throws {
        try withEnvironment { store, dictionary, host in
            let model = coordinator(store, dictionary, host)
            model.enterHostEditing(); model.toggleEnglish()
            #expect(model.english && model.state == .hostEditing)
            type("japan", on: model)
            #expect(host.text == "HOST<japan>" && host.writes.joined() == "japan")
            #expect(model.hostComposition.isEmpty && model.draft.committedText.isEmpty)
            #expect(model.candidates.isEmpty && host.markedWrites.isEmpty)
        }
    }

    @Test func choosingEnglishBeforeTypingJapanRoutesOnlyToAIDraft() throws {
        try withEnvironment { store, dictionary, host in
            let model = coordinator(store, dictionary, host)
            model.toggleEnglish(); type("japan", on: model)
            #expect(model.english && model.state == .aiComposing)
            #expect(model.draft.committedText == "japan" && model.draft.composition.isEmpty)
            #expect(model.candidates.isEmpty && host.text == "HOST<>" && host.writes.isEmpty)
        }
    }

    @Test func switchingPendingJapanToEnglishPreservesSpellingOnceInHost() throws {
        try withEnvironment { store, dictionary, host in
            let model = coordinator(store, dictionary, host)
            model.enterHostEditing(); type("japan", on: model)
            #expect(!model.english && model.hostComposition == "japan")
            #expect(host.text == "HOST<>" && host.writes.isEmpty)
            model.toggleEnglish()
            #expect(model.english, "The actual 中/英 action must escape a pending phonetic sequence")
            #expect(model.notice.isEmpty)
            #expect(model.hostComposition.isEmpty && model.compositionText.isEmpty)
            #expect(host.text == "HOST<japan>" && host.writes.joined() == "japan")
            #expect(model.draft.committedText.isEmpty && model.candidates.isEmpty)
            model.type("!")
            #expect(host.text == "HOST<japan!>" && host.writes.joined() == "japan!")
            model.toggleEnglish()
            #expect(!model.english && model.notice.isEmpty)
        }
    }

    @Test func switchingPendingJapanToEnglishPreservesSpellingOnceInAIDraft() throws {
        try withEnvironment { store, dictionary, host in
            let model = coordinator(store, dictionary, host)
            type("japan", on: model)
            #expect(!model.english && model.draft.composition == "japan")
            model.toggleEnglish()
            #expect(model.english && model.draft.composition.isEmpty)
            #expect(model.notice.isEmpty)
            #expect(model.draft.committedText == "japan" && model.candidates.isEmpty)
            #expect(host.text == "HOST<>" && host.writes.isEmpty)
            model.type("!"); model.toggleEnglish()
            #expect(!model.english && model.draft.committedText == "japan!")
            #expect(model.notice.isEmpty)
            #expect(host.text == "HOST<>" && host.writes.isEmpty)
        }
    }

    @Test func sendTranslationSourceRemainsFixedChineseAcrossKeyboardInputLanguageToggles() throws {
        try withEnvironment { store, dictionary, host in
            let model = coordinator(store, dictionary, host)
            model.settings.source = .japanese
            #expect(model.sourceLanguage == .chinese && model.requestSettings.source == .chinese)
            model.toggleEnglish(); type("japan", on: model)
            #expect(model.sourceLanguage == .chinese && model.requestSettings.source == .chinese)
            model.settings.source = .automatic; model.toggleEnglish()
            #expect(!model.english && model.sourceLanguage == .chinese && model.requestSettings.source == .chinese)
            #expect(model.draft.committedText == "japan" && host.writes.isEmpty)
        }
    }

    @Test func explicitModeOverridesLegacyDraftSnapshotWithoutErasingEitherDraft() throws {
        try withEnvironment { store, dictionary, host in
            let saved = SavedKeyboardDraft(buffer: .init(committedText: "PUBLIC_AI_DRAFT"), pinyin: nil,
                                          englishMode: false, interactionState: .hostEditing,
                                          hostPinyin: .init(pinyin: "mingtian"), hostDocumentID: host.documentIdentifier)
            try store.save(saved)
            let model = coordinator(store, dictionary, host)
            #expect(model.state == .aiComposing, "The explicit saved input choice wins over the legacy draft snapshot")
            #expect(model.draft.committedText == "PUBLIC_AI_DRAFT")
            #expect(model.hostComposition == "mingtian", "Changing the default must not erase owned pending spelling")
            #expect(host.text == "HOST<>" && host.writes.isEmpty && host.deletes == 0)
        }
    }

    @Test func chinesePinyinCandidateSelectionStillUsesTheSelectedOwner() throws {
        for directlyInHost in [false, true] {
            try withEnvironment { store, dictionary, host in
                let model = coordinator(store, dictionary, host)
                if directlyInHost { model.enterHostEditing() }
                type("nihao", on: model)
                #expect(model.compositionText == "nihao" && !model.english)
                let candidate = try #require(model.candidates.first)
                #expect(candidate.text == "你好")
                model.choose(candidate.index, generation: model.candidateGeneration)
                #expect(model.compositionText.isEmpty)
                if directlyInHost {
                    #expect(host.text == "HOST<你好>" && model.draft.committedText.isEmpty)
                } else {
                    #expect(host.text == "HOST<>" && model.draft.committedText == "你好")
                }
                #expect(host.markedWrites.isEmpty)
            }
        }
    }
}
#endif
