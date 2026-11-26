import Foundation
import Darwin
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// Isolated local files only. Never reads the production App Group, clipboard,
/// ChatGPT grant or a real screen; fixture state is not system capture consent.
struct LegacyReceiveCleanupTests {
    private struct Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-receive-retirement-" + UUID().uuidString)
        let store: SharedStore
        let cleanup: LegacyReceiveCleanup
        init() throws {
            store = try SharedStore(directory: directory)
            cleanup = LegacyReceiveCleanup(directory: directory)
        }
        func write(_ name: String, text: String = "PUBLIC_FIXTURE_ONLY") throws {
            try Data(text.utf8).write(to: directory.appendingPathComponent(name))
        }
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) }
        func clean() { try? FileManager.default.removeItem(at: directory) }
    }
    @Test func clearsOnlyRetiredReceiveStateAndPreservesSendingSettingsAndOtherFiles() throws {
        let f = try Fixture(); defer { f.clean() }
        let preserved = ["settings.json", "send.json", "keyboard-draft.json", "translation-timings.json", "unrelated.json"]
        for file in preserved { try f.write(file, text: file + "_UNCHANGED_PUBLIC_FIXTURE") }
        let originals = try Dictionary(uniqueKeysWithValues: preserved.map { ($0, try Data(contentsOf: f.directory.appendingPathComponent($0))) })
        for file in ["screen-session.json", "screen-request.json", "receive.json", "receive-diagnostic.json"] { try f.write(file) }
        try f.write("recent-message.json")
        try f.write("recent-capture.json")
        try f.cleanup.run()
        for file in ["screen-session.json", "screen-request.json", "receive.json", "receive-diagnostic.json", "recent-message.json", "recent-capture.json"] {
            #expect(!f.exists(file))
        }
        for file in preserved {
            #expect(try Data(contentsOf: f.directory.appendingPathComponent(file)) == originals[file])
        }
    }

    @Test func isIdempotentAndCreatesNoTextHistoryOrCopyOfDeletedFiles() throws {
        let f = try Fixture(); defer { f.clean() }
        try f.write("receive.json")
        try f.cleanup.run(); try f.cleanup.run()
        let names = try FileManager.default.contentsOfDirectory(atPath: f.directory.path)
        #expect(Set(names).isSubset(of: ["screen-recognition.lock", "receive-work.lock", "mailbox.lock", "recent-message.lock"]))
        #expect(!f.exists("receive.json") && !f.exists("recent-message.json"))
    }

    @Test func legacyWriterLeaseDefersResultPurgeButStillRevokesCaptureWithoutBlocking() throws {
        let f = try Fixture(); defer { f.clean() }
        try f.write("settings.json", text: "PRESERVED_SEND_CONFIGURATION_FIXTURE")
        try f.write("screen-session.json"); try f.write("screen-request.json")
        try f.write("receive.json")
        try f.write("recent-message.json")
        let fd = open(f.directory.appendingPathComponent("receive-work.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        try #require(fd >= 0)
        defer { close(fd) }
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        #expect(throws: TranslationFailure.self) { try f.cleanup.run() }
        #expect(!f.exists("screen-session.json") && !f.exists("screen-request.json"))
        #expect(!f.exists("recent-message.json"))
        // No false claim of completed migration while an older leased writer
        // can still publish. Retry after it finishes; no sleep or network wait.
        #expect(f.exists("receive.json"))
        try #require(flock(fd, LOCK_UN) == 0)
        try f.cleanup.run()
        #expect(!f.exists("receive.json"))
        #expect(try String(contentsOf: f.directory.appendingPathComponent("settings.json"), encoding: .utf8) == "PRESERVED_SEND_CONFIGURATION_FIXTURE")
    }
}
