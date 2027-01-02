import Foundation
import SQLite3

/// Wanxiang supplies whole words and corpus weights. The native decoder still
/// owns partial choices, abbreviations, sentence decoding and continuation.
@MainActor final class PinyinLexicon {
    struct Match: Equatable, Sendable {
        let word: String
        let weight: Int64
    }

    static let bundled = Bundle.main.url(forResource: "wanxiang-pinyin", withExtension: "sqlite")
    private final class Connection {
        let database: OpaquePointer
        let lookup: OpaquePointer
        let prefix: OpaquePointer?
        init?(url: URL) {
            var database: OpaquePointer?
            let status = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
            guard status == SQLITE_OK, let database else {
                sqlite3_close(database)
                return nil
            }
            sqlite3_exec(database, "PRAGMA cache_size = -256", nil, nil, nil)
            var lookup: OpaquePointer?
            let sql = """
                SELECT word, max(weight) AS frequency FROM lexicon
                WHERE spelling = ?1 AND (boundary & ?2) = ?2
                GROUP BY word ORDER BY frequency DESC, word LIMIT 96
                """
            guard sqlite3_prepare_v2(database, sql, -1, &lookup, nil) == SQLITE_OK, let lookup else {
                sqlite3_close(database)
                return nil
            }
            let prefixSQL = """
                SELECT word, MAX(weight * 1.0 /
                    ((1 + length(spelling) - ?3) * (1 + length(spelling) - ?3))) AS score
                FROM lexicon
                WHERE spelling > ?1 AND spelling < ?2 AND length(spelling) <= ?3 + 5
                    AND (boundary & ?4) = ?4 AND (boundary >> ?3) = 0
                GROUP BY word ORDER BY score DESC, length(word), word LIMIT 6
                """
            var prefix: OpaquePointer?
            sqlite3_prepare_v2(database, prefixSQL, -1, &prefix, nil)
            self.database = database
            self.lookup = lookup
            self.prefix = prefix
        }
        deinit {
            sqlite3_finalize(lookup)
            sqlite3_finalize(prefix)
            sqlite3_close(database)
        }
    }

    private let url: URL
    private lazy var connection = Connection(url: url)

    init(url: URL) { self.url = url }

    func words(for pinyin: String, learning: PinyinSelectionCounts.Snapshot, allowCompletion: Bool) -> [String] {
        matches(for: pinyin, learning: learning, allowCompletion: allowCompletion).map(\.word)
    }

    func matches(for pinyin: String, learning: PinyinSelectionCounts.Snapshot, allowCompletion: Bool) -> [Match] {
        guard pinyin.utf8.count >= 3, pinyin.utf8.count <= 63,
              let spelling = Self.spelling(pinyin), let connection else { return [] }
        let query = connection.lookup
        defer { sqlite3_reset(query); sqlite3_clear_bindings(query) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(query, 1, spelling.key, -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(query, 2, spelling.boundary) == SQLITE_OK else { return [] }
        var matches: [(match: Match, score: Double)] = []
        while sqlite3_step(query) == SQLITE_ROW {
            guard let bytes = sqlite3_column_text(query, 0) else { continue }
            let word = String(cString: bytes)
            let weight = sqlite3_column_int64(query, 1)
            let score = log1p(Double(weight)) + learning.legacyWeight(for: pinyin, word: word)
            matches.append((Match(word: word, weight: weight), score))
        }
        let exact = matches.sorted { lhs, rhs in
            lhs.score == rhs.score ? lhs.match.word < rhs.match.word : lhs.score > rhs.score
        }.map(\.match)
        // Keep normal exact rankings intact and avoid wide scans on short,
        // already productive spellings. Incomplete words appear after exact
        // matches and before the native fallback.
        guard allowCompletion, (4...62).contains(spelling.key.utf8.count), exact.count < 6,
              let prefix = connection.prefix else { return exact }
        let predicted = completions(of: spelling, using: prefix, transient: transient)
        let known = Set(exact.map(\.word))
        let completionMatches = predicted.filter { !known.contains($0) }
            .prefix(exact.isEmpty ? 6 : 3)
            .map { Match(word: $0, weight: 0) }
        return exact + completionMatches
    }

    private func completions(of spelling: (key: String, boundary: Int64), using query: OpaquePointer,
                             transient: sqlite3_destructor_type) -> [String] {
        defer { sqlite3_reset(query); sqlite3_clear_bindings(query) }
        guard sqlite3_bind_text(query, 1, spelling.key, -1, transient) == SQLITE_OK,
              sqlite3_bind_text(query, 2, spelling.key + "{", -1, transient) == SQLITE_OK,
              sqlite3_bind_int64(query, 3, Int64(spelling.key.utf8.count)) == SQLITE_OK,
              sqlite3_bind_int64(query, 4, spelling.boundary) == SQLITE_OK else { return [] }
        var words: [String] = []
        while sqlite3_step(query) == SQLITE_ROW {
            if let bytes = sqlite3_column_text(query, 0) { words.append(String(cString: bytes)) }
        }
        return words
    }

    private static func spelling(_ value: String) -> (key: String, boundary: Int64)? {
        var key: [UInt8] = [], boundary: Int64 = 0, separated = false
        for byte in value.utf8 {
            if byte == 39 {
                guard !key.isEmpty, !separated, key.count < 63 else { return nil }
                boundary |= 1 << key.count
                separated = true
            } else {
                guard (97...122).contains(byte) else { return nil }
                key.append(byte)
                separated = false
            }
        }
        guard !separated else { return nil }
        return (String(decoding: key, as: UTF8.self), boundary)
    }
}
