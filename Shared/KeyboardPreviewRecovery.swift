import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One pending, keyboard-owned send preview. Deliberately does not contain a
/// KeyboardInsertionPoint, host prefix/suffix, clipboard, account or credential.
public struct SavedKeyboardPreview: Codable, Equatable, Sendable {
    public let request: TranslationRequest
    public let result: TranslationResult
    public let draftRevision: UUID
    public let documentID: UUID
    public let expiresAt: Date

    public init(session: KeyboardDraftTranslation, now: Date = Date()) throws {
        guard session.phase == .preview, !session.configurationInvalidated,
              let result = session.result, let documentID = session.point.snapshot.documentID
        else { throw TranslationFailure.wrongRequest }
        request = session.request; self.result = result
        draftRevision = session.draftRevision
        self.documentID = documentID
        expiresAt = request.createdAt.addingTimeInterval(TranslationRequest.lifetime)
        try validate(now: now)
    }

    /// Decode does not imply trust. Both the store and restoring initializer
    /// validate dates, payload and scope again before displaying a preview.
    public func validate(now: Date = Date()) throws {
        guard request.capture == nil, request.sourceIsOCR != true,
              !request.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              request.source.count <= TranslationRequest.maxCharacters,
              try request.settings.validated() == request.settings else { throw TranslationFailure.wrongRequest }
        try request.validate(now: now)
        guard expiresAt > now, expiresAt >= request.createdAt,
              expiresAt <= request.createdAt.addingTimeInterval(TranslationRequest.lifetime) else {
            throw TranslationFailure.expired
        }
        guard result.requestID == request.id,
              result.completedAt >= request.createdAt, result.completedAt <= now.addingTimeInterval(30),
              !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              result.text.count <= TranslationRequest.maxCharacters * 4 else {
            throw TranslationFailure.wrongRequest
        }
    }
}

/// Current preview only, in the extension's private protected container. No
/// App Group, history, host context, model call or automatic insertion exists.
public struct KeyboardPreviewStore: Sendable {
    public static let fileName = "send-preview.json"
    public static let maximumBytes = 1_048_576
    public let directory: URL
    private var file: URL { directory.appendingPathComponent(Self.fileName) }

    public init(directory: URL) throws {
        // Own a child folder so stronger preview protection never changes the
        // existing draft store's directory attributes or settings permissions.
        self.directory = directory.appendingPathComponent("SendPreviewV083", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var folder = self.directory; try folder.setResourceValues(values)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: self.directory.path)
        #endif
    }

    public func save(_ value: SavedKeyboardPreview, now: Date = Date()) throws {
        try value.validate(now: now)
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= Self.maximumBytes else { throw TranslationFailure.tooLong }
        try locked {
            if let current = try readValidated(now: now) {
                if current.request.id == value.request.id {
                    guard current == value else { throw TranslationFailure.wrongRequest }
                } else {
                    // A late completion from an older request cannot overwrite a
                    // newer preview. Equal timestamps are ambiguous: fail closed.
                    guard value.request.createdAt > current.request.createdAt else { throw TranslationFailure.wrongRequest }
                }
            }
            try bytes.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
            #endif
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            var saved = file; try saved.setResourceValues(values)
        }
    }

    public func load(documentID: UUID?, now: Date = Date()) throws -> SavedKeyboardPreview? {
        try locked {
            // Expired or malformed payloads are purged even when the current
            // document is unknown. Valid foreign-document content stays private.
            guard let value = try readValidated(now: now), let documentID,
                  value.documentID == documentID else { return nil }
            return value
        }
    }

    public func clear(requestID: UUID? = nil) throws {
        try locked {
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            if let requestID {
                // Do not validate against wall time here: an owner may remove its
                // own expired preview, but a stale owner must not remove a new one.
                guard let bytes = try boundedBytes(),
                      let stored = try? JSONDecoder().decode(SavedKeyboardPreview.self, from: bytes) else {
                    // Corrupt/unbounded cache data cannot be a valid newer
                    // preview. Purge it rather than retaining private bytes.
                    try FileManager.default.removeItem(at: file)
                    return
                }
                guard stored.request.id == requestID else { return }
            }
            try FileManager.default.removeItem(at: file)
        }
    }

    private func boundedBytes() throws -> Data? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let length = attrs[.size] as? NSNumber, length.intValue <= Self.maximumBytes else { return nil }
        let bytes = try Data(contentsOf: file)
        guard bytes.count <= Self.maximumBytes else { return nil }
        return bytes
    }

    private func readValidated(now: Date) throws -> SavedKeyboardPreview? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard let bytes = try boundedBytes(),
              let value = try? JSONDecoder().decode(SavedKeyboardPreview.self, from: bytes),
              (try? value.validate(now: now)) != nil else {
            // Removing this one private cache never clears the independent draft
            // or its consumed insertion fence. No invalid payload is displayed.
            try FileManager.default.removeItem(at: file)
            return nil
        }
        return value
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        let descriptor = open(directory.appendingPathComponent("send-preview.lock").path,
                              O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw Self.storageFailure }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw Self.storageFailure }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }
    private static var storageFailure: TranslationFailure {
        .unavailable("待确认译文暂存不可用，原文仍保留；不会自动写入聊天框。")
    }
}
