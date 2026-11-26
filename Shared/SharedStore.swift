import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct PendingTranslation: Codable, Equatable, Sendable {
    public let request: TranslationRequest
    public var result: TranslationResult?
    public init(request: TranslationRequest, result: TranslationResult? = nil) { self.request = request; self.result = result }
}

/// Short-lived, local, app-group mailbox. A process lock serializes all read-modify-write operations.
public struct SharedStore: Sendable {
    private static func bundleSetting(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty, !value.contains("$(") else { return nil }
        return value
    }

    static let appBundleID = bundleSetting("AICTAppBundleIdentifier") ?? "org.example.AIChatTranslator"
    public static let groupID = bundleSetting("AICTAppGroupIdentifier") ?? "group." + appBundleID
    static let keychainPrefix = bundleSetting("AICTKeychainPrefix") ?? ""
    static let sharedKeychainGroup = keychainPrefix + groupID
    public let directory: URL
    private let prefersFirebaseGemini: Bool
    public init(directory: URL, prefersFirebaseGemini: Bool = false) throws {
        self.directory = directory
        self.prefersFirebaseGemini = prefersFirebaseGemini
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    public static func live() throws -> Self {
        #if os(iOS)
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            throw TranslationFailure.noSharedContainer
        }
        return try Self(directory: url.appendingPathComponent("TransientTranslations", isDirectory: true),
                        prefersFirebaseGemini: FirebaseGeminiTranslationProvider.isConfigured)
        #else
        throw TranslationFailure.noSharedContainer
        #endif
    }
    private func locked<T>(_ action: () throws -> T) throws -> T {
        let fd = open(directory.appendingPathComponent("mailbox.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw TranslationFailure.noSharedContainer }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw TranslationFailure.noSharedContainer }
        defer { flock(fd, LOCK_UN) }
        return try action()
    }
    private func read<T: Decodable>(_ type: T.Type, _ name: String) throws -> T? {
        let path = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: path))
    }
    private func write<T: Encodable>(_ value: T, _ name: String) throws {
        let path = directory.appendingPathComponent(name)
        try JSONEncoder().encode(value).write(to: path, options: .atomic)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: path.path)
        #endif
        var resource = URLResourceValues(); resource.isExcludedFromBackup = true
        var excluded = path; try excluded.setResourceValues(resource)
    }
    private func remove(_ name: String) throws {
        let path = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
    }
    func recordKeyboardToolbarPaste(_ trace: KeyboardToolbarPasteTrace) throws {
        try locked {
            let name = "keyboard-toolbar-paste.json"
            let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
            let existing = (try? read([KeyboardToolbarPasteTrace].self, name)) ?? []
            let current = (existing + [trace]).filter { $0.clickedAt >= cutoff }
                .sorted { $0.clickedAt < $1.clickedAt }.suffix(24)
            try write(Array(current), name)
        }
    }

    func geminiCallMode() throws -> GeminiCallMode {
        try locked { try read(GeminiCallMode.self, "gemini-call-mode.json") ?? .ordinary }
    }

    func setGeminiCallMode(_ mode: GeminiCallMode) throws {
        try locked { try write(mode, "gemini-call-mode.json") }
    }

    public func enqueue(_ request: TranslationRequest) throws {
        try locked { try write(PendingTranslation(request: request), "send.json") }
    }
    public func pending(now: Date = Date()) throws -> PendingTranslation? {
        try locked {
            guard let pending = try read(PendingTranslation.self, "send.json") else { return nil }
            do { try pending.request.validate(now: now) } catch { try remove("send.json"); throw error }
            return pending
        }
    }
    public func complete(id: UUID, text: String, now: Date = Date(), provider: String = "翻译服务") throws {
        try locked {
            guard var pending = try read(PendingTranslation.self, "send.json"), pending.request.id == id else { throw TranslationFailure.wrongRequest }
            try pending.request.validate(now: now)
            guard pending.result == nil else { throw TranslationFailure.wrongRequest }
            pending.result = try TranslationResult(requestID: id, text: text, completedAt: now, provider: provider)
            try write(pending, "send.json")
        }
    }
    /// Hold the same process lock through final validation, the sole insertion and consumption.
    public func confirm(_ expected: PendingTranslation, insertion: () throws -> Void) throws {
        try locked {
            guard let latest = try read(PendingTranslation.self, "send.json"), latest == expected,
                  latest.result != nil else { throw TranslationFailure.wrongRequest }
            try latest.request.validate()
            try insertion()
            try remove("send.json")
        }
    }
    public func cancel(id: UUID) throws {
        try locked {
            if try read(PendingTranslation.self, "send.json")?.request.id == id { try remove("send.json") }
        }
    }
    public func settings() throws -> TranslationSettings {
        try locked { try currentSettings() }
    }
    public func saveSettings(_ settings: TranslationSettings) throws { try locked { try write(settings.validated(), "settings.json") } }
    /// Merge small UI changes while holding the same cross-process mailbox lock.
    /// A keyboard language change must not overwrite the main App's credential opt-in.
    @discardableResult public func updateSettings(_ change: (inout TranslationSettings) throws -> Void) throws -> TranslationSettings {
        try locked {
            var current = try currentSettings()
            try change(&current)
            current = try current.validated()
            try write(current, "settings.json")
            return current
        }
    }
    private func currentSettings() throws -> TranslationSettings {
        var settings = try read(TranslationSettings.self, "settings.json") ?? TranslationSettings()
        if prefersFirebaseGemini && (!settings.firebaseGeminiTrialInitialized || settings.needsProviderMigration ||
                                     ![.appleLocal, .gemini, .openAI].contains(settings.selectedProvider)) {
            if ![.appleLocal, .gemini, .openAI].contains(settings.selectedProvider) { settings.selectedProvider = .gemini }
            settings.firebaseGeminiTrialInitialized = true
            settings.needsProviderMigration = false
            try write(settings, "settings.json")
        }
        return settings
    }
    public func clearTransient() throws { try locked { try remove("send.json") } }
}
