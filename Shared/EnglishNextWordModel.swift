import Foundation
import SQLite3

enum EnglishCandidateAction {
    case replace(EnglishWord)
    case append(spaceBefore: Bool)
}

/// Parse at most two words on the left. Punctuation and line breaks stop the
/// context. A cursor inside a word can only produce a bounded replacement.
struct EnglishCandidateContext: Equatable {
    let current: EnglishWord?
    let preceding: [String]
    let needsSpace: Bool

    init(left: String, right: String?, current: EnglishWord?) {
        self.current = current
        guard right?.utf16.first.map(EnglishWord.isWordCharacter) != true else {
            preceding = []; needsSpace = false; return
        }
        let string = left as NSString
        var end = string.length
        needsSpace = end > 0 && Self.isLetter(string.character(at: end - 1))
        var words: [String] = []
        for _ in 0..<2 {
            while end > 0, Self.isHorizontalSpace(string.character(at: end - 1)) { end -= 1 }
            var start = end
            while start > 0, end - start <= 32, EnglishWord.isWordCharacter(string.character(at: start - 1)) {
                start -= 1
            }
            guard (1...32).contains(end - start), Self.isLetter(string.character(at: end - 1)) else { break }
            while start < end, !Self.isLetter(string.character(at: start)) { start += 1 }
            guard start < end else { break }
            words.append(string.substring(with: NSRange(location: start, length: end - start)).lowercased()
                .replacingOccurrences(of: "’", with: "'"))
            end = start
        }
        preceding = Array(words.reversed())
    }

    private static func isLetter(_ unit: UInt16) -> Bool {
        (65...90).contains(unit) || (97...122).contains(unit)
    }

    private static func isHorizontalSpace(_ unit: UInt16) -> Bool {
        unit == 32 || unit == 9 || unit == 160
    }
}

/// Read-only local bigram/trigram probabilities. The corpus is compiled into
/// small per-context lists, so runtime memory does not scale with corpus size.
@MainActor final class EnglishNextWordModel {
    static let bundled = Bundle.main.url(forResource: "english-ngram", withExtension: "sqlite")
    private final class Reader {
        let database: OpaquePointer
        let query: OpaquePointer

        init?(url: URL) {
            var database: OpaquePointer?
            guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database else {
                sqlite3_close(database)
                return nil
            }
            sqlite3_exec(database, "PRAGMA cache_size = -128", nil, nil, nil)
            var query: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT words FROM predictions WHERE context = ?1", -1, &query, nil) == SQLITE_OK,
                  let query else {
                sqlite3_close(database)
                return nil
            }
            self.database = database
            self.query = query
        }

        deinit {
            sqlite3_finalize(query)
            sqlite3_close(database)
        }
    }

    private let url: URL?
    private lazy var reader = url.flatMap(Reader.init)

    init(url: URL? = EnglishNextWordModel.bundled) { self.url = url }

    func predict(after context: [String]) -> [String] {
        guard let last = context.last, let query = reader?.query else { return [] }
        let general = distribution(for: last, query: query)
        let contextual = context.count >= 2 ? distribution(for: context.suffix(2).joined(separator: " "), query: query) : [:]
        let distributions: [([String: Double], Double)]
        if contextual.isEmpty {
            let clause = distribution(for: "^ " + last, query: query)
            let shortClause = distribution(for: "~ " + last, query: query)
            // Only unknown contexts use the short-utterance prior. A known
            // phrase retains its measured trigram, including past-tense forms.
            distributions = shortClause.isEmpty ? [(general, 0.20), (clause, 0.80)] :
                [(general, 0.15), (clause, 0.20), (shortClause, 0.65)]
        } else {
            distributions = [(general, 0.20), (contextual, 0.80)]
        }
        var scores: [String: Double] = [:]
        for (distribution, weight) in distributions {
            for (word, probability) in distribution {
                scores[word, default: 0] += probability * weight
            }
        }
        return scores.sorted { lhs, rhs in
            lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value
        }.prefix(12).map { $0.key == "i" || $0.key.hasPrefix("i'") ? "I" + $0.key.dropFirst() : $0.key }
    }

    private func distribution(for context: String, query: OpaquePointer) -> [String: Double] {
        defer { sqlite3_reset(query); sqlite3_clear_bindings(query) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(query, 1, context, -1, transient) == SQLITE_OK,
              sqlite3_step(query) == SQLITE_ROW, let bytes = sqlite3_column_text(query, 0) else { return [:] }
        let values = String(cString: bytes).split(separator: " ").compactMap { entry -> (String, Double)? in
            let fields = entry.split(separator: ":", maxSplits: 1)
            guard fields.count == 2, let count = Double(fields[1]), count > 0 else { return nil }
            return (String(fields[0]), count)
        }
        let total = values.reduce(0) { $0 + $1.1 }
        return Dictionary(values.map { ($0.0, $0.1 / total) }, uniquingKeysWith: +)
    }
}
