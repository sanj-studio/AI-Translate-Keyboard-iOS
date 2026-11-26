import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The single explicitly pasted message, never host-field context or a history.
/// This lives only in the keyboard's private, excluded-from-backup container and
/// is returned only with a fresh matching document-scoped continuation ticket.
public struct KeyboardRecentPayload: Codable, Equatable, Sendable {
    public let original: String
    public let translated: String
    public let pastedAt: Date
    public let direction: TranslationSettings
    public let requestID: UUID?
    /// Confirms only this saved original's successful user-initiated paste, not
    /// the current clipboard contents. Missing in old caches means unconfirmed.
    public let confirmed: Bool?

    public init(original: String, translated: String = "", pastedAt: Date,
                direction: TranslationSettings, requestID: UUID? = nil, confirmed: Bool? = nil) {
        self.original = original; self.translated = translated; self.pastedAt = pastedAt
        self.direction = direction; self.requestID = requestID; self.confirmed = confirmed
    }

    fileprivate func validated() throws -> Self {
        guard original.count <= 100_000, original.utf8.count <= 1_000_000,
              translated.count <= 100_000, translated.utf8.count <= 1_000_000,
              pastedAt.timeIntervalSince1970.isFinite else { throw TranslationFailure.tooLong }
        return .init(original: original, translated: translated, pastedAt: pastedAt,
                     direction: try direction.validated(), requestID: requestID, confirmed: confirmed)
    }
}

public struct KeyboardRecentTransient: Codable, Equatable, Sendable {
    public let ticket: RecentReplyResumeTicket
    public let payload: KeyboardRecentPayload?
    private let schemaVersion: Int

    public init(ticket: RecentReplyResumeTicket, payload: KeyboardRecentPayload?) {
        self.ticket = ticket; self.payload = payload; schemaVersion = 1
    }
    fileprivate var supportedSchema: Bool { schemaVersion == 1 }
}

/// One bounded current-message file, not App Group storage. Callers must pass the
/// keyboard-private directory. No account, clipboard, network or proxy API exists
/// here. Matching-token updates prevent an old asynchronous task replacing a newer
/// explicit flow; matching-token clears cannot delete another instance's message.
public struct KeyboardTransientStore: Sendable {
    public let directory: URL
    private static let fileName = "recent-flow-v083.json"
    private static let maximumBytes = 2_200_000
    /// One current owner, not a log of cancelled messages. The weaker protection
    /// is intentional: revocation must remain writable after the phone locks,
    /// while the separately protected message itself stays inaccessible.
    private struct AccessFence: Codable {
        let ticketID: UUID
        let expiresAt: Date
        var revoked: Bool
        var ticket: RecentReplyResumeTicket? = nil
    }
    private var removePayload: @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    private var metadataDirectory: URL { directory.appendingPathComponent("AccessV083", isDirectory: true) }
    private var metadataFile: URL { metadataDirectory.appendingPathComponent("current-owner.json") }

    public init(directory: URL) throws {
        self.directory = directory
        try prepareDirectories()
    }
    /// Targeted failure injection for a payload unlink that fails after its
    /// revocation has been persisted. Production always uses FileManager.
    init(directory: URL, removePayload: @escaping @Sendable (URL) throws -> Void) throws {
        self.directory = directory; self.removePayload = removePayload
        try prepareDirectories()
    }
    private func prepareDirectories() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var excluded = directory; try excluded.setResourceValues(values)
        try FileManager.default.createDirectory(at: metadataDirectory, withIntermediateDirectories: true)
        excluded = metadataDirectory; try excluded.setResourceValues(values)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                             ofItemAtPath: metadataDirectory.path)
        #endif
    }

    /// nil expectedTicketID is only for a new explicit user flow. For every
    /// callback/update use that flow's ID; a superseded writer fails closed.
    public func save(ticket: RecentReplyResumeTicket, payload: KeyboardRecentPayload?,
                     expectedTicketID: UUID? = nil, now: Date = Date()) throws {
        try locked {
            guard ticket.isCurrent(now: now) else { throw TranslationFailure.expired }
            guard payload == nil || ticket.isValid(documentID: ticket.documentID, now: now) else {
                throw TranslationFailure.unavailable("未确认输入框，旧消息未保存。")
            }
            let access = try readAccess()
            guard access?.ticketID != ticket.id || access?.revoked != true else {
                throw TranslationFailure.unavailable("本次接收已清除或取消，未恢复旧消息。")
            }
            if let expectedTicketID {
                guard let current = try continuation(access: access, now: now), ticket.id == expectedTicketID,
                      current.id == expectedTicketID, current.documentID == ticket.documentID,
                      current.createdAt == ticket.createdAt, current.expiresAt == ticket.expiresAt,
                      current.stage != .modeOnly || ticket.stage == .modeOnly else {
                    throw TranslationFailure.unavailable("本次临时接收流程已改变，未覆盖其他消息。")
                }
            }
            let safePayload = try payload?.validated()
            let bytes = try JSONEncoder().encode(KeyboardRecentTransient(ticket: ticket, payload: safePayload))
            guard bytes.count <= Self.maximumBytes else { throw TranslationFailure.tooLong }
            // Install ownership before the private payload. A process exit or
            // failed payload write can then only hide an older message, never
            // grant its previously revoked ticket permission again.
            try writeAccess(.init(ticketID: ticket.id, expiresAt: ticket.expiresAt, revoked: false, ticket: ticket))
            if ticket.stage == .modeOnly {
                if FileManager.default.fileExists(atPath: file.path) { try remove() }
                return
            }
            #if os(iOS)
            try bytes.write(to: file, options: [.atomic, .completeFileProtection])
            try FileManager.default.setAttributes([.posixPermissions: 0o600, .protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
            #else
            try bytes.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #endif
        }
    }

    /// No caller ever receives another document's payload. Expired or malformed
    /// files are removed; a locked/unreadable protected file is preserved and
    /// throws instead of being treated as safe to overwrite or erase.
    public func load(documentID: UUID?, now: Date = Date()) throws -> KeyboardRecentTransient? {
        try locked {
            guard let record = try read(now: now),
                  record.ticket.isValid(documentID: documentID, now: now) else { return nil }
            return record
        }
    }

    /// Presentation continuation only. This returns no original, translation or
    /// host text; it does not grant another document permission to load them.
    /// The protected current record and revocation fence are still validated,
    /// and neither the caller nor this read can extend the existing deadline.
    public func loadContinuationTicket(now: Date = Date()) throws -> RecentReplyResumeTicket? {
        try locked { try continuation(access: readAccess(), now: now) }
    }

    private func continuation(access: AccessFence?, now: Date) throws -> RecentReplyResumeTicket? {
        guard let access, !access.revoked else { return nil }
        guard access.expiresAt > now else {
            _ = try read(now: now)
            return nil
        }
        // The content-free fence is readable independently of the protected
        // message. Older installations still restore through the old record.
        guard let ticket = access.ticket else { return try read(now: now)?.ticket }
        guard ticket.id == access.ticketID, ticket.expiresAt == access.expiresAt,
              ticket.isCurrent(now: now) else { return nil }
        return ticket
    }

    public func clear(expectedTicketID: UUID? = nil) throws {
        try locked {
            if var access = try readAccess() {
                if let expectedTicketID, access.ticketID != expectedTicketID { return }
                // Commit the content-free revocation BEFORE attempting an unlink.
                // A protected/unreadable payload need not be opened to revoke it.
                access.revoked = true; access.ticket = nil
                try writeAccess(access)
            } else if expectedTicketID != nil {
                // Untracked/old-schema files cannot be loaded by this version.
                // Do not let an old owner delete another flow without a fence.
                return
            }
            if FileManager.default.fileExists(atPath: file.path) { try remove() }
        }
    }

    private var file: URL { directory.appendingPathComponent(Self.fileName) }

    private func read(now: Date) throws -> KeyboardRecentTransient? {
        let currentAccess = try readAccess()
        if let currentAccess, currentAccess.expiresAt <= now {
            if FileManager.default.fileExists(atPath: file.path) { try? remove() }
            try? FileManager.default.removeItem(at: metadataFile)
            return nil
        }
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard let access = currentAccess else {
            try? remove(); return nil
        }
        guard !access.revoked, access.ticket?.stage != .modeOnly, access.expiresAt > now,
              access.expiresAt.timeIntervalSince1970.isFinite else {
            // A durable revocation must take effect even if physical removal is
            // currently denied by protection/I/O. No payload getter is attempted.
            try? remove()
            return nil
        }
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber
        guard let size, size.intValue <= Self.maximumBytes else { try remove(); return nil }
        let bytes = try Data(contentsOf: file)
        let record: KeyboardRecentTransient
        do {
            record = try JSONDecoder().decode(KeyboardRecentTransient.self, from: bytes)
            guard record.supportedSchema,
                  record.ticket.id == access.ticketID, record.ticket.expiresAt == access.expiresAt,
                  access.ticket == nil || access.ticket == record.ticket,
                  record.ticket.isValid(documentID: record.ticket.documentID, now: now) else { try remove(); return nil }
            _ = try record.payload?.validated()
        } catch is DecodingError {
            try remove(); return nil
        } catch let error as TranslationFailure {
            // Only validated local-content/schema failures are corruption. File
            // protection and I/O failures escape; no raw error or source is logged.
            _ = error; try remove(); return nil
        }
        return record
    }

    private func readAccess() throws -> AccessFence? {
        guard FileManager.default.fileExists(atPath: metadataFile.path) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: metadataFile.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= 512 else { return nil }
        let bytes = try Data(contentsOf: metadataFile)
        guard bytes.count <= 512 else { return nil }
        return try? JSONDecoder().decode(AccessFence.self, from: bytes)
    }
    private func writeAccess(_ access: AccessFence) throws {
        let bytes = try JSONEncoder().encode(access)
        #if os(iOS)
        try bytes.write(to: metadataFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try FileManager.default.setAttributes([.posixPermissions: 0o600, .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                             ofItemAtPath: metadataFile.path)
        #else
        try bytes.write(to: metadataFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadataFile.path)
        #endif
    }
    private func remove() throws { try removePayload(file) }

    private func locked<T>(_ action: () throws -> T) throws -> T {
        let lockFile = directory.appendingPathComponent("recent-flow-v083.lock")
        let descriptor = open(lockFile.path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw TranslationFailure.unavailable("临时接收存储暂不可用，未读取其他会话。") }
        defer { close(descriptor) }
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: lockFile.path)
        #endif
        guard flock(descriptor, LOCK_EX) == 0 else { throw TranslationFailure.unavailable("临时接收存储暂不可用，未读取其他会话。") }
        defer { flock(descriptor, LOCK_UN) }
        return try action()
    }
}
