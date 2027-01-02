import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Keyboard-owned content only. Host context, OAuth material and model logs never enter
/// this file. The extension's private container is usable without keyboard Full Access.
/// A consumed, keyboard-owned local write. It is never a translated/model result.
/// Only explicitly typed/selected text and a document UUID are persisted, no host context.
public struct SavedHostInput: Codable, Equatable, Sendable {
    public let text: String
    public let documentID: UUID?
    public var token: UUID
    public var invoked: Bool
    var pinyinSelection: PinyinLearningSelection?
    var isExplicitToolbarPaste: Bool?
    public init(text: String, documentID: UUID?, token: UUID = UUID(), invoked: Bool = false,
                isExplicitToolbarPaste: Bool? = nil) {
        self.text = text; self.documentID = documentID; self.token = token; self.invoked = invoked
        self.isExplicitToolbarPaste = isExplicitToolbarPaste == true ? true : nil
    }
}

public struct SavedKeyboardDraft: Codable, Equatable, Sendable {
    public var buffer: KeyboardDraftBuffer
    public var pinyin: PinyinCompositionState?
    public var englishMode: Bool
    // Optional for backwards-compatible decoding of V0.7/V0.7.1 private drafts.
    public var interactionState: KeyboardInteractionState?
    public var hostPinyin: PinyinCompositionState?
    public var hostDocumentID: UUID?
    /// A capability observation only: this exact host document previously exposed
    /// one of this keyboard's native marked ranges. It contains no host text or
    /// cursor context and is never accepted for a different document.
    public var hostNativeMarkPresentationDocumentID: UUID?
    public var hostPendingInput: SavedHostInput?
    public init(buffer: KeyboardDraftBuffer, pinyin: PinyinCompositionState?, englishMode: Bool,
                interactionState: KeyboardInteractionState? = nil, hostPinyin: PinyinCompositionState? = nil,
                hostDocumentID: UUID? = nil, hostNativeMarkPresentationDocumentID: UUID? = nil,
                hostPendingInput: SavedHostInput? = nil) {
        self.buffer = buffer; self.pinyin = pinyin; self.englishMode = englishMode
        self.interactionState = interactionState; self.hostPinyin = hostPinyin
        self.hostDocumentID = hostDocumentID
        self.hostNativeMarkPresentationDocumentID = hostNativeMarkPresentationDocumentID
        self.hostPendingInput = hostPendingInput
    }
}

/// Payload-free selection for the ordinary top toolbar. Clipboard generation
/// metadata prevents repeated reopen attempts without storing copied content.
struct KeyboardToolbarPreference: Codable, Equatable, Sendable {
    var receiveSelected: Bool
    var pasteboardChangeCount: Int?
}

public struct KeyboardDraftStore: Sendable {
    public let directory: URL
    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var excluded = directory; try excluded.setResourceValues(values)
    }
    public static func local() throws -> Self {
        guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw TranslationFailure.unavailable("本地草稿存储不可用，尚未插入任何内容。")
        }
        return try Self(directory: root.appendingPathComponent("KeyboardDraftV07", isDirectory: true))
    }
    public func load() throws -> SavedKeyboardDraft? {
        try locked { try readDraft() }
    }
    private func readDraft() throws -> SavedKeyboardDraft? {
        let file = directory.appendingPathComponent("draft.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file)
        guard data.count <= 256 * 1_024 else { throw TranslationFailure.tooLong }
        return try JSONDecoder().decode(SavedKeyboardDraft.self, from: data)
    }
    /// Unconditional initialization/fixture write. Coordinators must use compareAndSave
    /// so an older extension instance cannot erase a newer draft or insertion fence.
    public func save(_ value: SavedKeyboardDraft) throws {
        try locked { try writeDraft(value) }
    }
    /// Compare the complete last-read envelope, including the insertion fence, IME
    /// choices and mode. A buffer revision alone does not change when reserving insert.
    public func compareAndSave(expected: SavedKeyboardDraft?, value: SavedKeyboardDraft) throws {
        try locked {
            guard try readDraft() == expected else {
                throw TranslationFailure.unavailable("草稿已在另一输入框更新，已阻止覆盖和插入；当前原文仍保留，请重新打开键盘核对。")
            }
            try writeDraft(value)
        }
    }
    private func writeDraft(_ value: SavedKeyboardDraft) throws {
        var sanitized = value
        if sanitized.hostPendingInput?.documentID == nil {
            sanitized.hostPendingInput = nil
        }
        let file = directory.appendingPathComponent("draft.json")
        try JSONEncoder().encode(sanitized).write(to: file, options: .atomic)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        #endif
    }
    /// Preserve an unsaved, keyboard-owned draft after a compare-and-save conflict.
    /// Reuse one ID per coordinator so edits replace its recovery, not another host's.
    @discardableResult public func saveRecovery(_ value: SavedKeyboardDraft, id: UUID) throws -> URL {
        try locked {
            let folder = directory.appendingPathComponent("recoveries", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            var excluded = folder; try excluded.setResourceValues(values)
            let file = folder.appendingPathComponent(id.uuidString + ".json")
            try JSONEncoder().encode(value).write(to: file, options: .atomic)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
            #endif
            return file
        }
    }
    private func locked<T>(_ action: () throws -> T) throws -> T {
        let descriptor = open(directory.appendingPathComponent("draft.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw TranslationFailure.unavailable("本地草稿无法安全加锁；原文未修改。") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw TranslationFailure.unavailable("本地草稿无法安全加锁；原文未修改。") }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try action()
    }
    public func loadSettings() throws -> TranslationSettings? {
        let file = directory.appendingPathComponent("languages.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(TranslationSettings.self, from: Data(contentsOf: file)).normalizedForSending()
    }
    public func saveSettings(_ value: TranslationSettings) throws {
        let file = directory.appendingPathComponent("languages.json")
        try JSONEncoder().encode(value.normalizedForSending()).write(to: file, options: .atomic)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        #endif
    }
    func loadInputPreference() throws -> KeyboardInputPreference? {
        let file = directory.appendingPathComponent("input-mode")
        do {
            let bytes = try Data(contentsOf: file)
            guard let mode = KeyboardInputPreference(rawValue: String(decoding: bytes, as: UTF8.self)) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return mode
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
    func saveInputPreference(_ mode: KeyboardInputPreference) throws {
        let file = directory.appendingPathComponent("input-mode")
        #if os(iOS)
        try Data(mode.rawValue.utf8).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try Data(mode.rawValue.utf8).write(to: file, options: .atomic)
        #endif
    }
    func loadToolbarPreference() throws -> KeyboardToolbarPreference? {
        let file = directory.appendingPathComponent("toolbar-mode-v58.json")
        do { return try JSONDecoder().decode(KeyboardToolbarPreference.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
    func saveToolbarPreference(_ value: KeyboardToolbarPreference) throws {
        let file = directory.appendingPathComponent("toolbar-mode-v58.json")
        #if os(iOS)
        try JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
        #endif
    }
}
