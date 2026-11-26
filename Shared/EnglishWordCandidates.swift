import Foundation
import SQLite3

/// A word and its exact UTF-16 range in keyboard-owned text.
struct EnglishWord: Equatable {
    let text: String
    let range: NSRange

    static func around(_ cursor: Int, in text: String) -> Self? {
        let string = text as NSString
        guard cursor > 0, cursor <= string.length, isWordCharacter(string.character(at: cursor - 1)) else { return nil }
        var start = cursor, end = cursor
        while start > 0, cursor - start <= 32, isWordCharacter(string.character(at: start - 1)) { start -= 1 }
        while end < string.length, end - start <= 32, isWordCharacter(string.character(at: end)) { end += 1 }
        while start < cursor, string.character(at: start) == 39 || string.character(at: start) == 0x2019 { start += 1 }
        let range = NSRange(location: start, length: end - start)
        guard (2...32).contains(range.length) else { return nil }
        let word = string.substring(with: range)
        guard let first = word.utf16.first, let last = word.utf16.last, isLetter(first), isLetter(last) else { return nil }
        return Self(text: word, range: range)
    }

    private static func isLetter(_ unit: UInt16) -> Bool {
        (65...90).contains(unit) || (97...122).contains(unit)
    }

    static func isWordCharacter(_ unit: UInt16) -> Bool { isLetter(unit) || unit == 39 || unit == 0x2019 }
}

/// Local fallback verified against the OS spell checker, which can return no
/// results in a keyboard environment. Words and weights come from Wanxiang.
@MainActor final class EnglishWordCandidates {
    private struct RankedWord {
        let text: String
        let frequency: Int64
    }

    private final class Queries {
        let database: OpaquePointer
        let completions: OpaquePointer
        let exact: OpaquePointer

        init?(url: URL) {
            var database: OpaquePointer?
            guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database else {
                sqlite3_close(database)
                return nil
            }
            sqlite3_exec(database, "PRAGMA cache_size = -256", nil, nil, nil)
            var completions: OpaquePointer?, exact: OpaquePointer?
            let range = """
                SELECT word, weight FROM english WHERE word > ?1 AND word < ?2
                ORDER BY weight / ((1 + 0.4 * (length(word) - length(?1))) *
                                   (1 + 0.4 * (length(word) - length(?1)))) DESC, word LIMIT 24
                """
            let single = "SELECT weight FROM english WHERE word = ?1"
            guard sqlite3_prepare_v2(database, range, -1, &completions, nil) == SQLITE_OK, let completions,
                  sqlite3_prepare_v2(database, single, -1, &exact, nil) == SQLITE_OK, let exact else {
                sqlite3_finalize(completions)
                sqlite3_finalize(exact)
                sqlite3_close(database)
                return nil
            }
            self.database = database
            self.completions = completions
            self.exact = exact
        }
        deinit {
            sqlite3_finalize(completions)
            sqlite3_finalize(exact)
            sqlite3_close(database)
        }
    }

    private let url: URL?
    private lazy var queries = url.flatMap(Queries.init)
    private var previousWord: String?
    private var previousCandidates: [String] = []
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz".utf8)

    init(url: URL? = PinyinLexicon.bundled) { self.url = url }

    func canPredict(after word: String) -> Bool {
        let base = word.lowercased().replacingOccurrences(of: "’", with: "'")
        guard let queries, let frequency = weight(of: base, using: queries.exact) else { return false }
        // Rare dictionary entries can also be the beginning of much more
        // frequent words. An explicit space always confirms those entries.
        return frequency >= 256 || !complete(base, using: queries.completions).contains {
            $0.frequency > frequency * 4
        }
    }

    func suggestions(for word: String) -> [String] {
        if previousWord == word { return previousCandidates }
        previousWord = word
        guard let queries else { previousCandidates = []; return [] }
        let base = word.lowercased().replacingOccurrences(of: "’", with: "'")
        let completions = complete(base, using: queries.completions)
        var corrections: [RankedWord] = []
        if base.utf8.count >= 3, base.utf8.count <= 12, weight(of: base, using: queries.exact) == nil {
            let swapped = transpositions(base)
            corrections = ranked(swapped, using: queries.exact)
            if completions.isEmpty, corrections.isEmpty {
                corrections = ranked(singleEdits(base), using: queries.exact)
            }
        }
        let suggestions = corrections.prefix(3).map(\.text) + completions.map(\.text)
        var seen: Set<String> = []
        previousCandidates = suggestions.filter { seen.insert($0).inserted }.prefix(24).map {
            Self.applyCase(of: word, to: $0)
        }
        return previousCandidates
    }

    private func complete(_ prefix: String, using query: OpaquePointer) -> [RankedWord] {
        defer { sqlite3_reset(query); sqlite3_clear_bindings(query) }
        // The bundled alphabet ends at z. A sentinel after it bounds the prefix
        // scan, so SQLite seeks directly to matching rows via the primary key.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(query, 1, prefix, -1, transient) == SQLITE_OK,
              sqlite3_bind_text(query, 2, prefix + "{", -1, transient) == SQLITE_OK else { return [] }
        var words: [RankedWord] = []
        while sqlite3_step(query) == SQLITE_ROW {
            guard let text = sqlite3_column_text(query, 0) else { continue }
            words.append(.init(text: String(cString: text), frequency: sqlite3_column_int64(query, 1)))
        }
        return words
    }

    private func weight(of word: String, using query: OpaquePointer) -> Int64? {
        defer { sqlite3_reset(query); sqlite3_clear_bindings(query) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(query, 1, word, -1, transient) == SQLITE_OK,
              sqlite3_step(query) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(query, 0)
    }

    private func ranked(_ edits: Set<String>, using query: OpaquePointer) -> [RankedWord] {
        edits.compactMap { word in
            weight(of: word, using: query).map { RankedWord(text: word, frequency: $0) }
        }.sorted { $0.frequency == $1.frequency ? $0.text < $1.text : $0.frequency > $1.frequency }
    }

    private func transpositions(_ word: String) -> Set<String> {
        let letters = Array(word.utf8)
        return Set((1..<letters.count).compactMap { index in
            guard letters[index - 1] != letters[index] else { return nil }
            var swapped = letters
            swapped.swapAt(index - 1, index)
            return String(decoding: swapped, as: UTF8.self)
        })
    }

    private func singleEdits(_ word: String) -> Set<String> {
        let letters = Array(word.utf8)
        var edits: Set<String> = []
        for index in 0...letters.count {
            if index < letters.count {
                var shortened = letters
                shortened.remove(at: index)
                edits.insert(String(decoding: shortened, as: UTF8.self))
            }
            for letter in Self.alphabet {
                var longer = letters
                longer.insert(letter, at: index)
                edits.insert(String(decoding: longer, as: UTF8.self))
                if index < letters.count, letter != letters[index] {
                    var replaced = letters
                    replaced[index] = letter
                    edits.insert(String(decoding: replaced, as: UTF8.self))
                }
            }
        }
        return edits
    }

    private static func applyCase(of word: String, to candidate: String) -> String {
        if word == word.uppercased() { return candidate.uppercased() }
        if let initial = word.first, initial.isUppercase, word.dropFirst() == word.dropFirst().lowercased() {
            return candidate.prefix(1).uppercased() + candidate.dropFirst()
        }
        return candidate
    }
}
