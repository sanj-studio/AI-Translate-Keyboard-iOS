import Foundation
import CryptoKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Atomic writes and a separate lock allow the app and an already running
/// extension to change preferences without resurrecting a cleared history.
struct KeyboardUsageFile<Value: Codable> {
    private struct Header: Decodable { var version: Int }
    let url: URL
    var maxBytes = 128 * 1024

    func load() throws -> Value? {
        let reader: FileHandle
        do { reader = try FileHandle(forReadingFrom: url) }
        catch let error as NSError where
            (error.domain == NSCocoaErrorDomain &&
                [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)) ||
            (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)) { return nil }
        defer { try? reader.close() }
        guard let data = try reader.read(upToCount: maxBytes + 1), data.count <= maxBytes else { return nil }
        if let header = try? JSONDecoder().decode(Header.self, from: data), header.version > 1 {
            throw CocoaError(.fileReadUnknown)
        }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    func change(default initial: Value, _ update: (inout Value) -> Bool) throws -> Value {
        let lock = url.appendingPathExtension("lock")
        let descriptor = open(lock.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { _ = flock(descriptor, LOCK_UN) }

        var value = try load() ?? initial
        guard update(&value) else { return value }
        let data = try JSONEncoder().encode(value)
        guard data.count <= maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
        return value
    }
}

struct PinyinSelectionCounts {
    struct Usage: Codable {
        var count: Int
        var lastSelected: Date

        func weight(at now: Date) -> Double {
            let days = max(0, now.timeIntervalSince(lastSelected)) / 86_400
            return Double(count) * pow(0.5, days / 60) + 2 * pow(0.5, days / 7)
        }
    }

    struct Snapshot: Codable {
        var version = 1
        var enabled = true
        var bySpelling: [String: [String: Usage]] = [:]
        var importedCounts: [String: Int] = [:]
        var legacyHandled = false

        var rankingEnabled: Bool { version == 1 && enabled }

        func rank(for spelling: String, at now: Date) -> [String: Double] {
            guard rankingEnabled else { return [:] }
            return bySpelling[PinyinSelectionCounts.digest(spelling.lowercased()), default: [:]]
                .mapValues { $0.weight(at: now) }
                .filter { $0.value >= 0.25 }
        }

        func legacyWeight(for spelling: String, word: String) -> Double {
            guard rankingEnabled, !importedCounts.isEmpty, !spelling.contains("'") else { return 0 }
            return Double(importedCounts[PinyinSelectionCounts.digest(spelling + "\0" + word), default: 0]) * 0.7
        }
    }

    private let storage: KeyboardUsageFile<Snapshot>
    private static let maxSelections = 256
    var fileURL: URL { storage.url }

    init(file: URL) { storage = .init(url: file) }

    static func shared() throws -> Self {
        try .init(file: SharedStore.live().directory.appendingPathComponent("pinyin-personalization.json"))
    }

    func load() throws -> Snapshot { try storage.load() ?? Snapshot() }

    func setEnabled(_ enabled: Bool) throws {
        let updated = try storage.change(default: Snapshot()) {
            guard $0.version == 1, $0.enabled != enabled else { return false }
            $0.enabled = enabled
            return true
        }
        guard updated.version == 1 else { throw CocoaError(.fileWriteUnknown) }
    }

    func clear() throws {
        let updated = try storage.change(default: Snapshot()) {
            guard $0.version == 1 else { return false }
            $0.bySpelling.removeAll()
            $0.importedCounts.removeAll()
            $0.legacyHandled = true
            return true
        }
        guard updated.version == 1 else { throw CocoaError(.fileWriteUnknown) }
    }

    func adoptLegacy(from url: URL) {
        guard let current = try? load(), current.version == 1 else { return }
        if current.legacyHandled {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let old = try? KeyboardUsageFile<[String: Int]>(url: url, maxBytes: 32_768).load() else { return }
        let saved = try? storage.change(default: Snapshot()) {
            guard $0.version == 1, !$0.legacyHandled else { return false }
            $0.importedCounts = Dictionary(uniqueKeysWithValues: old.filter {
                $0.key.count == 44 && (1...8).contains($0.value)
            }.sorted { $0.key < $1.key }.prefix(Self.maxSelections).map { ($0.key, $0.value) })
            $0.legacyHandled = true
            return true
        }
        if saved?.legacyHandled == true { try? FileManager.default.removeItem(at: url) }
    }

    func record(pinyin: String, word: String, at now: Date) -> Snapshot? {
        let spelling = Self.digest(pinyin.lowercased())
        let candidate = Self.digest(word)
        return try? storage.change(default: Snapshot()) { snapshot in
            guard snapshot.rankingEnabled else { return false }
            let prior = snapshot.bySpelling[spelling]?[candidate]?.count ?? 0
            snapshot.bySpelling[spelling, default: [:]][candidate] = .init(count: min(prior, 999) + 1, lastSelected: now)
            let entries = snapshot.bySpelling.flatMap { key, choices in
                choices.map { (key, $0.key, $0.value) }
            }
            if entries.count > Self.maxSelections, let victim = entries.filter({
                $0.0 != spelling || $0.1 != candidate
            }).min(by: { $0.2.weight(at: now) < $1.2.weight(at: now) }) {
                snapshot.bySpelling[victim.0]?.removeValue(forKey: victim.1)
                if snapshot.bySpelling[victim.0]?.isEmpty == true { snapshot.bySpelling.removeValue(forKey: victim.0) }
            }
            return true
        }
    }

    static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }
}
