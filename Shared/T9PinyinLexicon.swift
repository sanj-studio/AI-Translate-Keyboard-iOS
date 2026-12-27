import Foundation
import SQLite3

/// Lightweight, lazily-opened read-only T9 lexicon built from the Top 145k
/// highest-frequency Wanxiang phrases (~5.4 MiB on disk, 128 KiB SQLite cache).
@MainActor final class T9PinyinLexicon {
    struct Match: Equatable, Sendable {
        let word: String
        let spelling: String
        let weight: Int64
    }

    static let bundled = Bundle.main.url(forResource: "wanxiang-t9", withExtension: "sqlite")

    private final class Connection {
        let database: OpaquePointer
        let lookup: OpaquePointer

        init?(url: URL) {
            var database: OpaquePointer?
            let status = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
            guard status == SQLITE_OK, let database else {
                sqlite3_close(database)
                return nil
            }
            // Keep extension memory footprint bounded well below Jetsam limits.
            sqlite3_exec(database, "PRAGMA cache_size = -128", nil, nil, nil)
            var lookup: OpaquePointer?
            let sql = """
                SELECT word, spelling, max(weight) AS frequency
                FROM t9_lexicon
                WHERE digits = ?1 AND (boundary & ?2) = ?2
                GROUP BY word, spelling
                ORDER BY frequency DESC, word
                LIMIT 128
                """
            guard sqlite3_prepare_v2(database, sql, -1, &lookup, nil) == SQLITE_OK, let lookup else {
                sqlite3_close(database)
                return nil
            }
            self.database = database
            self.lookup = lookup
        }

        deinit {
            sqlite3_finalize(lookup)
            sqlite3_close(database)
        }
    }

    private let url: URL
    private lazy var connection = Connection(url: url)

    init(url: URL) { self.url = url }

    func words(forDigits input: String,
               lockedSyllables: [String],
               learning: PinyinSelectionCounts.Snapshot) -> [Match] {
        guard let parsed = Self.parseDigits(input),
              (2...32).contains(parsed.digits.utf8.count),
              let connection else { return [] }

        var boundaryMask = parsed.boundary
        let lockedPrefix = lockedSyllables.joined()
        if !lockedSyllables.isEmpty {
            var offset = 0
            for syllable in lockedSyllables {
                offset += syllable.utf8.count
                if offset < parsed.digits.utf8.count && offset < 63 {
                    boundaryMask |= (1 << offset)
                }
            }
        }

        let query = connection.lookup
        defer { sqlite3_reset(query); sqlite3_clear_bindings(query) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(query, 1, parsed.digits, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(query, 2, boundaryMask) == SQLITE_OK else { return [] }

        var bestByWord: [String: (match: Match, score: Double)] = [:]
        while sqlite3_step(query) == SQLITE_ROW {
            guard let wordBytes = sqlite3_column_text(query, 0),
                  let spellingBytes = sqlite3_column_text(query, 1) else { continue }
            let word = String(cString: wordBytes)
            let spelling = String(cString: spellingBytes)
            if !lockedPrefix.isEmpty && !spelling.hasPrefix(lockedPrefix) {
                continue
            }
            let weight = sqlite3_column_int64(query, 2)
            let score = log1p(Double(weight)) + learning.legacyWeight(for: spelling, word: word)
            let match = Match(word: word, spelling: spelling, weight: weight)
            if let existing = bestByWord[word] {
                if score > existing.score { bestByWord[word] = (match, score) }
            } else {
                bestByWord[word] = (match, score)
            }
        }

        return bestByWord.values.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.match.word < rhs.match.word
        }.map(\.match)
    }

    static func parseDigits(_ input: String) -> (digits: String, boundary: Int64, hasSeparator: Bool)? {
        var digits: [UInt8] = []
        var boundary: Int64 = 0
        var hasSeparator = false
        for byte in input.utf8 {
            if byte == 39 || byte == 49 { // ' or 1
                if !digits.isEmpty && digits.count < 63 {
                    boundary |= (1 << digits.count)
                    hasSeparator = true
                }
            } else if (50...57).contains(byte) { // '2'...'9'
                digits.append(byte)
            } else {
                return nil
            }
        }
        guard !digits.isEmpty else { return nil }
        // Ignore a trailing separator bit beyond the final digit.
        if digits.count < 63 {
            boundary &= ~(Int64(1) << digits.count)
        }
        return (String(decoding: digits, as: UTF8.self), boundary, hasSeparator)
    }
}
