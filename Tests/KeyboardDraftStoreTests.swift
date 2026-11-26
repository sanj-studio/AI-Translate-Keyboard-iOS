import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

@Suite struct KeyboardDraftStoreTests {
    private func withStore(_ operation: (KeyboardDraftStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try operation(KeyboardDraftStore(directory: directory))
    }

    @Test func compositionAndModeSurviveExtensionRestart() throws {
        try withStore { store in
            let buffer = KeyboardDraftBuffer(committedText: "你好！\nLINE 9:30 🙂", composition: "mingtian")
            let saved = SavedKeyboardDraft(buffer: buffer, pinyin: .init(pinyin: "mingtian", choices: []), englishMode: false)
            try store.save(saved)
            #expect(try store.load() == saved)
            #expect(throws: TranslationFailure.self) { try store.load()!.buffer.translationSource() }
        }
    }

    @Test func onlyKeyboardOwnedContentIsSerialized() throws {
        try withStore { store in
            try store.save(.init(buffer: .init(committedText: "公开测试"), pinyin: nil, englishMode: true))
            let data = try Data(contentsOf: store.directory.appendingPathComponent("draft.json"))
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(Set(object.keys) == ["buffer", "englishMode"])
            let json = String(decoding: data, as: UTF8.self)
            for prohibited in ["documentID", "before", "after", "accessToken", "refreshToken", "session", "result"] {
                #expect(!json.contains("\"\(prohibited)\""))
            }
        }
    }

    @Test func languagesAndTonePersistWithoutChangingDraft() throws {
        try withStore { store in
            let draft = SavedKeyboardDraft(buffer: .init(committedText: "明天见。"), pinyin: nil, englishMode: false)
            try store.save(draft)
            var settings = TranslationSettings()
            try settings.chooseTarget(.japanese)
            settings.tone = .polite
            try store.saveSettings(settings)
            #expect(try store.loadSettings() == settings)
            #expect(try store.load() == draft)
        }
    }

    @Test func oversizedAndCorruptFilesAreRejectedWithoutOverwriting() throws {
        try withStore { store in
            let file = store.directory.appendingPathComponent("draft.json")
            let invalid = Data("not-json".utf8)
            try invalid.write(to: file)
            #expect(throws: (any Error).self) { try store.load() }
            #expect(try Data(contentsOf: file) == invalid)
            try Data(repeating: 32, count: 256 * 1_024 + 1).write(to: file)
            #expect(throws: TranslationFailure.self) { try store.load() }
        }
    }

    @Test func twoInstancesCannotOverwriteNewerCompositionOrMode() throws {
        try withStore { first in
            let second = try KeyboardDraftStore(directory: first.directory)
            let initial = SavedKeyboardDraft(buffer: .init(committedText: "公开草稿"), pinyin: nil, englishMode: false)
            try first.compareAndSave(expected: nil, value: initial)
            let firstRead = try first.load(), secondRead = try second.load()
            // The full envelope matters even when buffer.revision remains unchanged.
            let newer = SavedKeyboardDraft(buffer: initial.buffer, pinyin: .init(pinyin: "nihao", choices: []), englishMode: true)
            try first.compareAndSave(expected: firstRead, value: newer)
            var staleBuffer = initial.buffer
            try staleBuffer.appendCommitted("不能覆盖")
            let stale = SavedKeyboardDraft(buffer: staleBuffer, pinyin: nil, englishMode: false)
            #expect(throws: TranslationFailure.self) { try second.compareAndSave(expected: secondRead, value: stale) }
            #expect(try first.load() == newer)
            #expect(stale.buffer.committedText == "公开草稿不能覆盖")
            #expect(throws: TranslationFailure.self) { try second.compareAndSave(expected: nil, value: initial) }
            #expect(try second.load() == newer)
        }
    }

    @Test func staleInstanceCannotEraseReservedInsertionFence() throws {
        try withStore { first in
            let second = try KeyboardDraftStore(directory: first.directory)
            var buffer = KeyboardDraftBuffer(committedText: "公开问候")
            let initial = SavedKeyboardDraft(buffer: buffer, pinyin: nil, englishMode: false)
            try first.compareAndSave(expected: nil, value: initial)
            let secondRead = try second.load()
            let point = KeyboardInsertionPoint(snapshot: .init(documentID: UUID(), before: nil, selected: nil, after: nil), hasText: false)
            var translation = try KeyboardDraftTranslation(draft: buffer, settings: .init(), point: point)
            try translation.receive(.init(requestID: translation.request.id, text: "UNIT_FIXTURE_ONLY translation", provider: "UNIT_FIXTURE_ONLY"))
            _ = try translation.reserveInsertion(draft: &buffer, settings: .init(), point: point)
            let reserved = SavedKeyboardDraft(buffer: buffer, pinyin: nil, englishMode: false)
            #expect(buffer.revision == initial.buffer.revision)
            try first.compareAndSave(expected: initial, value: reserved)
            #expect(throws: TranslationFailure.self) { try second.compareAndSave(expected: secondRead, value: initial) }
            let recovered = try #require(try first.load())
            #expect(recovered == reserved)
            #expect(recovered.buffer.hasUnverifiedInsertion)
            #expect(throws: TranslationFailure.self) { try recovered.buffer.translationSource() }
        }
    }

    @Test func conflictRecoveryUsesPrivateBackupExcludedPathWithoutReplacingLiveDraft() throws {
        try withStore { store in
            let live = SavedKeyboardDraft(buffer: .init(committedText: "另一输入框的新原文"), pinyin: nil, englishMode: false)
            try store.compareAndSave(expected: nil, value: live)
            let local = SavedKeyboardDraft(buffer: .init(committedText: "本页原文", composition: "nihao"), pinyin: .init(pinyin: "nihao", choices: []), englishMode: false)
            let identifier = UUID()
            let file = try store.saveRecovery(local, id: identifier)
            #expect(file == store.directory.appendingPathComponent("recoveries", isDirectory: true).appendingPathComponent(identifier.uuidString + ".json"))
            #if os(iOS)
            // macOS temporary-directory backup metadata depends on backupd IPC,
            // unavailable in the command sandbox; assert the actual flag on iOS.
            #expect(try file.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
            #endif
            let data = try Data(contentsOf: file)
            #expect(try JSONDecoder().decode(SavedKeyboardDraft.self, from: data) == local)
            #expect(try store.load() == live)
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(Set(object.keys) == ["buffer", "pinyin", "englishMode"])
            let json = String(decoding: data, as: UTF8.self)
            for prohibited in ["documentID", "before", "after", "accessToken", "refreshToken", "session", "result"] {
                #expect(!json.contains("\"\(prohibited)\""))
            }
            let samePath = try store.saveRecovery(live, id: identifier)
            #expect(samePath == file)
            #expect(try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil).count == 1)
        }
    }
}
