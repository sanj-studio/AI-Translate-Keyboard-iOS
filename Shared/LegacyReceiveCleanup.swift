import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Deletes only files left by retired receiving builds, without reading them.
public struct LegacyReceiveCleanup: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// Runs against this App's existing App Group; never another project's files.
    public static func live() throws {
        try Self(directory: SharedStore.live().directory).run()
    }

    public func run() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Old Broadcast completion takes screen -> recent-cache locks. Revoke
        // its session first in the same order, so delayed OCR cannot re-publish.
        try locked("screen-recognition.lock") {
            try remove("screen-session.json")
            try remove("screen-request.json")
            try locked("recent-message.lock") {
                try remove("recent-message.json")
                try remove("recent-capture.json")
            }
        }
        // Old network receivers may hold this lease for a long time. Do not
        // wait for them during startup; retry migration on the next activation.
        try locked("receive-work.lock", nonBlocking: true) {
            try locked("mailbox.lock") {
                try remove("receive.json")
                try remove("receive-diagnostic.json")
            }
        }
    }

    private func remove(_ name: String) throws {
        let file = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    private func locked<T>(_ name: String, nonBlocking: Bool = false, _ action: () throws -> T) throws -> T {
        let fd = open(directory.appendingPathComponent(name).path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw TranslationFailure.noSharedContainer }
        defer { close(fd) }
        let mode = LOCK_EX | (nonBlocking ? LOCK_NB : 0)
        guard flock(fd, mode) == 0 else {
            throw TranslationFailure.noSharedContainer
        }
        defer { flock(fd, LOCK_UN) }
        return try action()
    }
}
