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
    var preservesUnreadableFile = false

    func load() throws -> Value? {
        let reader: FileHandle
        do { reader = try FileHandle(forReadingFrom: url) }
        catch let error as NSError where
            (error.domain == NSCocoaErrorDomain &&
                [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)) ||
            (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)) { return nil }
        defer { try? reader.close() }
        guard let data = try reader.read(upToCount: maxBytes + 1), data.count <= maxBytes else {
            if preservesUnreadableFile { throw CocoaError(.fileReadTooLarge) }
            return nil
        }
        if let header = try? JSONDecoder().decode(Header.self, from: data), header.version > 1 {
            throw CocoaError(.fileReadUnknown)
        }
        if preservesUnreadableFile { return try JSONDecoder().decode(Value.self, from: data) }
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

struct PinyinLearningSelection: Codable, Equatable, Sendable {
    let spellingDigest: String
    let isExplicit: Bool

    init(pinyin: String, isExplicit: Bool) {
        spellingDigest = PinyinSelectionCounts.digest(pinyin.lowercased())
        self.isExplicit = isExplicit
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
        // Optional so all Build 120 records remain readable without a migration.
        var latestExplicitBySpelling: [String: String]?

        func latestExplicit(for spelling: String) -> String? {
            guard rankingEnabled else { return nil }
            let key = PinyinSelectionCounts.digest(spelling.lowercased())
            guard let candidate = latestExplicitBySpelling?[key],
                  bySpelling[key]?[candidate] != nil else { return nil }
            return candidate
        }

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
    static let maxSelections = 5_000
    static let maxBytes = 2 * 1024 * 1024
    var fileURL: URL { storage.url }

    init(file: URL) { storage = .init(url: file, maxBytes: Self.maxBytes, preservesUnreadableFile: true) }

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
            $0.latestExplicitBySpelling = nil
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
            })
            $0.legacyHandled = true
            return true
        }
        if saved?.legacyHandled == true { try? FileManager.default.removeItem(at: url) }
    }

    func record(pinyin: String, word: String, at now: Date) -> Snapshot? {
        record(.init(pinyin: pinyin, isExplicit: true), word: word, at: now)
    }

    func record(_ selection: PinyinLearningSelection, word: String, at now: Date) -> Snapshot? {
        let spelling = selection.spellingDigest
        let candidate = Self.digest(word)
        return try? storage.change(default: Snapshot()) { snapshot in
            guard snapshot.rankingEnabled else { return false }
            let prior = snapshot.bySpelling[spelling]?[candidate]?.count ?? 0
            snapshot.bySpelling[spelling, default: [:]][candidate] = .init(count: min(prior, 999) + 1, lastSelected: now)
            if selection.isExplicit {
                var latest = snapshot.latestExplicitBySpelling ?? [:]
                latest[spelling] = candidate
                snapshot.latestExplicitBySpelling = latest
            }
            if prior == 0,
               snapshot.bySpelling.values.reduce(0, { $0 + $1.count }) > Self.maxSelections {
                evictOne(from: &snapshot, keeping: (spelling, candidate), at: now)
            }
            return true
        }
    }

    private func evictOne(from snapshot: inout Snapshot, keeping current: (String, String), at now: Date) {
        var victim: (spelling: String, candidate: String, weight: Double, lastSelected: Date)?
        for (spelling, choices) in snapshot.bySpelling {
            for (candidate, usage) in choices where (spelling, candidate) != current {
                let weight = usage.weight(at: now)
                if let victim,
                   (weight, usage.lastSelected, spelling, candidate) >=
                    (victim.weight, victim.lastSelected, victim.spelling, victim.candidate) { continue }
                victim = (spelling, candidate, weight, usage.lastSelected)
            }
        }
        guard let victim else { return }
        snapshot.bySpelling[victim.spelling]?.removeValue(forKey: victim.candidate)
        if snapshot.bySpelling[victim.spelling]?.isEmpty == true {
            snapshot.bySpelling.removeValue(forKey: victim.spelling)
        }
        if snapshot.latestExplicitBySpelling?[victim.spelling] == victim.candidate {
            snapshot.latestExplicitBySpelling?.removeValue(forKey: victim.spelling)
        }
    }

    static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }
}
