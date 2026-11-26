import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// Real private-store serialization/CAS contracts using temporary public fixtures.
/// No host context, credentials, model calls or Keyboard Extension UI are involved.
struct KeyboardInteractionPersistenceTests {
    private func withStore(_ action: (KeyboardDraftStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("v072-owned-draft-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try action(KeyboardDraftStore(directory: directory))
    }

    @Test func frozenV07EnvelopesDecodeWithoutMigratingOrClearingOwnedText() throws {
        let revision = try #require(UUID(uuidString: "11111111-1111-4111-8111-111111111111"))
        let fence = try #require(UUID(uuidString: "22222222-2222-4222-8222-222222222222"))
        let oldComposition = #"{"buffer":{"committedText":"公开旧稿🙂\n第二行","composition":"nihao","revision":"11111111-1111-4111-8111-111111111111"},"pinyin":{"pinyin":"nihao","choices":[]},"englishMode":false}"#
        let oldConsumedInsertion = #"{"buffer":{"committedText":"保留待核对原文","composition":"","revision":"11111111-1111-4111-8111-111111111111","insertionFence":"22222222-2222-4222-8222-222222222222"},"englishMode":true}"#
        for (json, expectedText, expectedSpelling, expectedFence, expectedEnglish) in [
            (oldComposition, "公开旧稿🙂\n第二行", "nihao", nil as UUID?, false),
            (oldConsumedInsertion, "保留待核对原文", "", fence as UUID?, true)
        ] {
            try withStore { store in
                let file = store.directory.appendingPathComponent("draft.json")
                let bytes = Data(json.utf8); try bytes.write(to: file)
                let decoded = try #require(try store.load())
                #expect(decoded.buffer.committedText == expectedText)
                #expect(decoded.buffer.composition == expectedSpelling)
                #expect(decoded.buffer.revision == revision)
                #expect(decoded.buffer.insertionFence == expectedFence)
                #expect(decoded.englishMode == expectedEnglish)
                #expect(decoded.pinyin?.pinyin == (expectedSpelling.isEmpty ? nil : expectedSpelling))
                #expect(decoded.interactionState == nil && decoded.hostPinyin == nil)
                #expect(decoded.hostDocumentID == nil && decoded.hostPendingInput == nil)
                #expect(try Data(contentsOf: file) == bytes) // Reading is not a destructive migration.
                let savedAgain = SavedKeyboardDraft(buffer: decoded.buffer, pinyin: decoded.pinyin,
                                                     englishMode: decoded.englishMode, interactionState: .aiComposing)
                try store.compareAndSave(expected: decoded, value: savedAgain)
                let recovered = try #require(try store.load())
                #expect(recovered.buffer == decoded.buffer && recovered.pinyin == decoded.pinyin)
                #expect(recovered.interactionState == .aiComposing)
                if expectedFence != nil {
                    #expect(throws: TranslationFailure.self) { try recovered.buffer.translationSource() }
                }
            }
        }
    }

    @Test func independentHostCompositionSurvivesRestartAlongsideTheUntouchedAIDraft() throws {
        try withStore { store in
            let ai = KeyboardDraftBuffer(committedText: "保留的 AI 原文🙂")
            let hostDocument = UUID()
            let pinyin = PinyinCompositionState(pinyin: "nihao", choices: [
                .init(pinyin: "nihao", candidateIndex: 1, candidateText: "你")
            ])
            let saved = SavedKeyboardDraft(buffer: ai, pinyin: nil, englishMode: false,
                                           interactionState: .hostEditing, hostPinyin: pinyin,
                                           hostDocumentID: hostDocument)
            try store.compareAndSave(expected: nil, value: saved)
            let restarted = try KeyboardDraftStore(directory: store.directory)
            let recovered = try #require(try restarted.load())
            #expect(recovered == saved)
            #expect(recovered.buffer.committedText == "保留的 AI 原文🙂")
            #expect(recovered.buffer.composition.isEmpty && recovered.pinyin == nil)
            #expect(recovered.hostPinyin?.pinyin == "nihao")
            #expect(recovered.hostPinyin?.choices == pinyin.choices)
            #expect(recovered.hostDocumentID == hostDocument && recovered.interactionState == .hostEditing)
        }
    }

    @Test func reservedAndConsumedHostWriteTokensRoundTripWithoutBecomingFreshWrites() throws {
        for invoked in [false, true] {
            try withStore { store in
                let documentID = UUID(), token = UUID()
                let owned = SavedHostInput(text: "已选候选🙂", documentID: documentID, token: token, invoked: invoked)
                let saved = SavedKeyboardDraft(buffer: .init(), pinyin: nil, englishMode: false,
                                               interactionState: .hostEditing,
                                               hostPinyin: .init(pinyin: "mingtian"),
                                               hostDocumentID: documentID, hostPendingInput: owned)
                try store.compareAndSave(expected: nil, value: saved)
                let secondInstance = try KeyboardDraftStore(directory: store.directory)
                let recovered = try #require(try secondInstance.load())
                #expect(recovered.hostPendingInput == owned)
                #expect(recovered.hostPendingInput?.token == token && recovered.hostPendingInput?.invoked == invoked)
                #expect(recovered.hostPinyin?.pinyin == "mingtian")
                #expect(recovered.buffer.committedText.isEmpty && recovered.buffer.composition.isEmpty)
                // Token/consumption state is not regenerated by a load/save cycle.
                try secondInstance.compareAndSave(expected: recovered, value: recovered)
                #expect(try secondInstance.load() == saved)
            }
        }
    }

    @Test func hostPersistenceSchemaContainsOnlyOwnedCompositionAndDocumentIdentity() throws {
        try withStore { store in
            let identifier = UUID()
            let value = SavedKeyboardDraft(buffer: .init(committedText: "AI 原文"), pinyin: nil,
                                           englishMode: true, interactionState: .hostEditing,
                                           hostPinyin: .init(pinyin: "nihao"), hostDocumentID: identifier,
                                           hostNativeMarkPresentationDocumentID: identifier,
                                           hostPendingInput: .init(text: "你好", documentID: identifier, invoked: true))
            try store.save(value)
            let data = try Data(contentsOf: store.directory.appendingPathComponent("draft.json"))
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(Set(object.keys) == ["buffer", "englishMode", "interactionState", "hostPinyin", "hostDocumentID", "hostNativeMarkPresentationDocumentID", "hostPendingInput"])
            let pending = try #require(object["hostPendingInput"] as? [String: Any])
            #expect(Set(pending.keys) == ["text", "documentID", "token", "invoked"])
            #expect(pending["text"] as? String == "你好")
            func keys(in value: Any) -> Set<String> {
                if let dict = value as? [String: Any] {
                    return Set(dict.keys).union(dict.values.reduce(into: Set<String>()) { $0.formUnion(keys(in: $1)) })
                }
                if let list = value as? [Any] { return list.reduce(into: Set<String>()) { $0.formUnion(keys(in: $1)) } }
                return []
            }
            let forbidden: Set<String> = ["before", "after", "selected", "snapshot", "context", "anchor",
                                           "accessToken", "refreshToken", "idToken", "session", "result", "provider"]
            #expect(keys(in: object).isDisjoint(with: forbidden))
        }
    }

    @Test func staleInstancesCannotEraseAReservedOrConsumedWriteWithAnUnchangedBufferRevision() throws {
        try withStore { first in
            let second = try KeyboardDraftStore(directory: first.directory)
            let documentID = UUID(), token = UUID()
            let original = SavedKeyboardDraft(buffer: .init(committedText: "另一模式的原文"), pinyin: nil,
                                              englishMode: false, interactionState: .hostEditing,
                                              hostPinyin: .init(pinyin: "nihao"), hostDocumentID: documentID)
            try first.compareAndSave(expected: nil, value: original)
            let staleRead = try second.load()
            var reserved = original
            reserved.hostPendingInput = .init(text: "你好", documentID: documentID, token: token, invoked: false)
            try first.compareAndSave(expected: original, value: reserved)
            #expect(reserved.buffer.revision == original.buffer.revision)
            var staleCleared = original
            staleCleared.hostPinyin = nil; staleCleared.hostDocumentID = nil; staleCleared.interactionState = .aiComposing
            #expect(throws: TranslationFailure.self) { try second.compareAndSave(expected: staleRead, value: staleCleared) }
            #expect(try first.load() == reserved)
            let readBeforeInvocation = try second.load()
            var consumed = reserved; consumed.hostPendingInput?.invoked = true
            try first.compareAndSave(expected: reserved, value: consumed)
            #expect(consumed.buffer.revision == reserved.buffer.revision)
            #expect(throws: TranslationFailure.self) { try second.compareAndSave(expected: readBeforeInvocation, value: original) }
            let backup = try second.saveRecovery(staleCleared, id: UUID())
            #expect(try JSONDecoder().decode(SavedKeyboardDraft.self, from: Data(contentsOf: backup)) == staleCleared)
            #expect(try first.load() == consumed)
            #expect(try first.load()?.hostPendingInput?.token == token)
            #expect(try first.load()?.hostPendingInput?.invoked == true)
        }
    }

    @Test func corruptInteractionStateDoesNotDeleteOrRewriteTheRecoverableFile() throws {
        try withStore { store in
            let saved = SavedKeyboardDraft(buffer: .init(committedText: "文件原文必须保留"), pinyin: nil,
                                           englishMode: false, interactionState: .hostEditing)
            var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
            object["interactionState"] = "UNKNOWN_STATE"
            let bytes = try JSONSerialization.data(withJSONObject: object)
            let file = store.directory.appendingPathComponent("draft.json")
            try bytes.write(to: file)
            #expect(throws: (any Error).self) { try store.load() }
            #expect(try Data(contentsOf: file) == bytes)
        }
    }
}
