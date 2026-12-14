import Foundation
import CryptoKit
import CPinyinDecoder

/// Snapshot of an unfinished local composition. It is not sent to a translation model.
public struct PinyinChoiceStep: Codable, Equatable, Sendable {
    public let pinyin: String
    public let candidateIndex: Int
    public let candidateText: String
    public init(pinyin: String, candidateIndex: Int, candidateText: String = "") {
        self.pinyin = pinyin; self.candidateIndex = candidateIndex; self.candidateText = candidateText
    }
}
public struct PinyinCompositionState: Codable, Equatable, Sendable {
    public var pinyin: String
    public var choices: [PinyinChoiceStep]
    public init(pinyin: String = "", choices: [PinyinChoiceStep] = []) { self.pinyin = pinyin; self.choices = choices }
}
public struct PinyinCandidate: Identifiable, Equatable, Sendable {
    public let index: Int
    public let text: String
    public var id: Int { index }
}
public enum LocalPinyinFailure: Error, LocalizedError {
    case dictionaryMissing, dictionaryInvalid, engineUnavailable, invalidComposition
    public var errorDescription: String? {
        switch self {
        case .dictionaryMissing: "本地拼音词库未随键盘安装，中文输入不可用。请重新安装完整版本；草稿未修改。"
        case .dictionaryInvalid: "本地拼音词库校验失败。未使用不完整词库；草稿未修改。"
        case .engineUnavailable: "本地拼音引擎暂时无法加载；草稿未修改。"
        case .invalidComposition: "未确认的拼音记录无法恢复；未把拼音当作已确认中文。"
        }
    }
}

/// AOSP's mature local sentence decoder. No network or platform input-method service.
/// MatrixSearch is per-instance; the C bridge serializes the upstream shared, same-dictionary tables.
@MainActor public final class LocalPinyinEngine {
    public static let engineVersion = "AOSP PinyinIME 49aebad1c1cfbbcaa9288ffed5161e79e57c3679 + Apple bridge 1"
    public static let dictionaryVersion = "AOSP dict_pinyin.dat 49aebad1"
    public static let dictionarySHA256 = "6bf0bbde4e3134cce38d08524a9f4dc1af40435243c8e36b38eb68d1e14462b2"
    public static let maximumCompositionBytes = 63
    public static let maximumLiteralSpellingBytes = 512
    var isLiteralSpelling: Bool { compositionString.utf8.count > Self.maximumCompositionBytes }
    private final class Handle: @unchecked Sendable {
        let raw: UnsafeMutableRawPointer
        init(_ raw: UnsafeMutableRawPointer) { self.raw = raw }
        deinit { aict_py_close(raw) } // C bridge serializes shared native tables, including destruction.
    }
    private let owner: Handle
    private var handle: UnsafeMutableRawPointer { owner.raw }
    public private(set) var compositionString = ""
    private var choices: [PinyinChoiceStep] = []
    private let lexicon: PinyinLexicon?
    private let learning: PinyinSelectionCounts?
    private var learned = PinyinSelectionCounts.Snapshot()
    private var wholeWords: [String] = []
    private var nativeDuplicates: [Int] = []
    private var promotedIndices: [Int] = []
    private var promotedInBaseOrder: [Int] = []

    public static var bundledDictionaryURL: URL? { Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat") }
    public init(dictionaryURL: URL? = nil, lexiconURL: URL? = nil, learningURL: URL? = nil) throws {
        lexicon = (lexiconURL ?? (dictionaryURL == nil ? PinyinLexicon.bundled : nil)).map(PinyinLexicon.init)
        learning = learningURL.map(PinyinSelectionCounts.init)
        guard let url = dictionaryURL ?? Self.bundledDictionaryURL else { throw LocalPinyinFailure.dictionaryMissing }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == Self.dictionarySHA256 else { throw LocalPinyinFailure.dictionaryInvalid }
        guard let engine = url.path.withCString({ aict_py_open($0) }) else { throw LocalPinyinFailure.engineUnavailable }
        owner = Handle(engine)
    }

    public var candidateCount: Int {
        isLiteralSpelling ? 0 : wholeWords.count + Int(aict_py_candidate_count(handle)) - nativeDuplicates.count
    }
    public var candidates: [PinyinCandidate] { candidatePage(offset: 0, limit: candidateCount) }
    public var fixedText: String {
        guard !isLiteralSpelling else { return "" }
        let first = nativeCandidateText(at: 0) ?? ""
        return String(first.prefix(Int(aict_py_fixed_length(handle))))
    }
    /// Parsed source prefix in the native nine-syllable/39-byte window.
    /// compositionString always retains all typed spelling, including the unparsed tail.
    public var decodedPinyinPrefix: String {
        guard !isLiteralSpelling else { return "" }
        var bytes = [CChar](repeating: 0, count: 128)
        let count = min(Int(aict_py_input(handle, &bytes, bytes.count)), Int(aict_py_decoded_length(handle)))
        return String(decoding: bytes.prefix(count).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
    public func candidatePage(offset: Int, limit: Int = 6) -> [PinyinCandidate] {
        guard offset >= 0, limit > 0, offset < candidateCount else { return [] }
        let pageCount = min(candidateCount - offset, min(limit, 512))
        return (offset..<(offset + pageCount)).compactMap { index in
            candidateText(at: index).map { PinyinCandidate(index: index, text: $0) }
        }
    }
    public func candidateText(at index: Int) -> String? {
        guard index >= 0, index < candidateCount else { return nil }
        return baseCandidateText(at: baseIndex(for: index))
    }
    private func baseCandidateText(at index: Int) -> String? {
        if index < wholeWords.count { return wholeWords[index] }
        return nativeCandidateText(at: nativeIndex(for: index))
    }
    private func baseIndex(for index: Int) -> Int {
        if index < promotedIndices.count { return promotedIndices[index] }
        var base = index - promotedIndices.count
        for promoted in promotedInBaseOrder where promoted <= base { base += 1 }
        return base
    }
    private func nativeIndex(for index: Int) -> Int {
        var native = index - wholeWords.count
        for duplicate in nativeDuplicates where duplicate <= native { native += 1 }
        return native
    }
    private func nativeCandidateText(at index: Int) -> String? {
        var buffer = [UInt16](repeating: 0, count: 128)
        let count = Int(aict_py_candidate(handle, index, &buffer, buffer.count))
        guard count > 0 else { return nil }
        return String(decoding: buffer.prefix(count), as: UTF16.self)
    }
    @discardableResult public func typeASCII(_ value: String) -> Bool {
        let normalized = value.lowercased()
        let newLength = compositionString.utf8.count + normalized.utf8.count
        guard Self.isPinyin(normalized), newLength <= Self.maximumLiteralSpellingBytes,
              newLength <= Self.maximumCompositionBytes || choices.isEmpty else { return false }
        if compositionString.isEmpty {
            aict_py_reset(handle); choices = []
            reloadLearning()
        }
        let wasLiteral = isLiteralSpelling
        compositionString += normalized
        if !isLiteralSpelling { search(compositionString) }
        else if !wasLiteral { clearCandidateOrder(); aict_py_reset(handle) }
        return true
    }
    /// Only an explicitly chosen Chinese portion is returned. A native nine-syllable
    /// prefix may be returned while its unconverted tail remains in compositionString.
    /// The caller must not translate until compositionString is empty.
    public func chooseCandidate(at index: Int) -> String? {
        guard !compositionString.isEmpty, index >= 0, index < candidateCount else { return nil }
        let prior = compositionString
        let baseIndex = baseIndex(for: index)
        if baseIndex < wholeWords.count {
            let word = wholeWords[baseIndex]
            reset()
            return word
        }
        let nativeIndex = nativeIndex(for: baseIndex)
        guard let selectedText = nativeCandidateText(at: nativeIndex) else { return nil }
        let count = aict_py_choose(handle, nativeIndex)
        guard count > 0 else { return nil }
        let fixed = aict_py_fixed_length(handle), syllables = aict_py_spelling_count(handle)
        guard fixed > 0 else { return nil }
        if fixed >= syllables {
            let consumed = Int(aict_py_decoded_length(handle))
            guard consumed > 0, consumed <= prior.utf8.count,
                  let committed = nativeCandidateText(at: 0), !committed.isEmpty else { return nil }
            compositionString = String(prior.dropFirst(consumed))
            choices = []; clearCandidateOrder()
            aict_py_reset(handle)
            if !compositionString.isEmpty { search(compositionString) }
            return committed
        }
        choices.append(.init(pinyin: prior, candidateIndex: nativeIndex, candidateText: selectedText))
        clearCandidateOrder()
        return nil
    }
    /// Recording is separate from decoder selection. A caller confirms the
    /// actual destination write before this becomes a learning event.
    func recordConfirmedSelection(pinyin: String, word: String, at date: Date = Date()) {
        guard compositionString.isEmpty, Self.isPinyin(pinyin) else { return }
        recordConfirmedSelection(.init(pinyin: pinyin, isExplicit: true), word: word, at: date)
    }

    func recordConfirmedSelection(_ selection: PinyinLearningSelection, word: String, at date: Date) {
        guard !word.isEmpty else { return }
        if let snapshot = learning?.record(selection, word: word, at: date) { learned = snapshot }
    }

    private func reloadLearning() {
        learned = (try? learning?.load()) ?? .init()
    }

    private func clearCandidateOrder() {
        wholeWords = []; nativeDuplicates = []; promotedIndices = []; promotedInBaseOrder = []
    }
    /// Deleting in a composition never mutates the host or an already-committed draft.
    /// Reopen local candidate choices after editing the spelling so no stale fixed choice survives.
    public func backspace() {
        guard !compositionString.isEmpty else { return }
        compositionString.removeLast(); choices = []; clearCandidateOrder()
        if !isLiteralSpelling {
            aict_py_reset(handle)
            if !compositionString.isEmpty { search(compositionString) }
        }
    }
    public func undoLastChoice() {
        guard !choices.isEmpty else { return }
        choices.removeLast()
        let state = PinyinCompositionState(pinyin: compositionString, choices: choices)
        // Current in-memory state is already validated; a failure keeps its spelling visible.
        try? restore(state)
    }
    public func reset() { compositionString = ""; choices = []; clearCandidateOrder(); aict_py_reset(handle) }
    public func compositionState() -> PinyinCompositionState { .init(pinyin: compositionString, choices: choices) }
    public func restore(_ state: PinyinCompositionState) throws {
        guard state.pinyin.utf8.count <= Self.maximumLiteralSpellingBytes,
              state.pinyin.isEmpty || Self.isPinyin(state.pinyin) else { throw LocalPinyinFailure.invalidComposition }
        aict_py_reset(handle); choices = []; compositionString = state.pinyin
        reloadLearning()
        if isLiteralSpelling {
            clearCandidateOrder()
            guard state.choices.isEmpty else { throw LocalPinyinFailure.invalidComposition }
            return
        }
        do {
            guard state.choices.count <= 9,
                  state.choices.allSatisfy({ Self.isPinyin($0.pinyin) && $0.pinyin.utf8.count <= Self.maximumCompositionBytes &&
                      $0.candidateIndex >= 0 && !$0.candidateText.isEmpty && state.pinyin.hasPrefix($0.pinyin) }) else {
                throw LocalPinyinFailure.invalidComposition
            }
            var previous = ""
            for step in state.choices {
                guard step.pinyin.hasPrefix(previous) else { throw LocalPinyinFailure.invalidComposition }
                search(step.pinyin)
                guard nativeCandidateText(at: step.candidateIndex) == step.candidateText,
                      aict_py_choose(handle, step.candidateIndex) > 0,
                      aict_py_fixed_length(handle) < aict_py_spelling_count(handle) else {
                    throw LocalPinyinFailure.invalidComposition
                }
                choices.append(step); previous = step.pinyin
            }
            search(state.pinyin)
        } catch {
            // Preserve every valid spelling byte but require fresh candidate selection.
            choices = []; aict_py_reset(handle); search(state.pinyin)
            throw error
        }
    }
    public func predictions(after text: String, limit: Int = 12) -> [String] {
        guard compositionString.isEmpty, !text.isEmpty, limit > 0 else { return [] }
        let recent = text.unicodeScalars.reversed().prefix { (0x3400...0x9FFF).contains($0.value) }.prefix(7).reversed()
        let history = recent.map { UInt16($0.value) }
        guard !history.isEmpty else { return [] }
        let count = history.withUnsafeBufferPointer { Int(aict_py_predict(handle, $0.baseAddress, $0.count)) }
        return (0..<min(count, min(limit, 500))).compactMap { index in
            var buffer = [UInt16](repeating: 0, count: 128)
            let n = Int(aict_py_prediction(handle, index, &buffer, buffer.count))
            return n > 0 ? String(decoding: buffer.prefix(n), as: UTF16.self) : nil
        }
    }
    private func search(_ pinyin: String) {
        guard pinyin.utf8.count <= Self.maximumCompositionBytes else { return }
        pinyin.withCString { _ = aict_py_search(handle, $0, pinyin.utf8.count) }
        clearCandidateOrder()
        let decodedAll = aict_py_decoded_length(handle) == pinyin.utf8.count
        let syllables = aict_py_spelling_count(handle)
        // A complete single syllable keeps its original character ordering.
        wholeWords = choices.isEmpty ? lexicon?.words(for: pinyin, learning: learned,
            allowCompletion: !decodedAll || syllables != 1) ?? [] : []
        if !wholeWords.isEmpty, decodedAll {
            let matches = Set(wholeWords)
            // The native decoder puts full matches before partial matches.
            for index in 0..<Int(aict_py_candidate_count(handle)) {
                guard let text = nativeCandidateText(at: index), text.utf16.count == syllables else { break }
                if matches.contains(text) { nativeDuplicates.append(index) }
            }
        }
        guard choices.isEmpty else { return }
        let latest = learned.latestExplicit(for: pinyin)
        let weights = learned.rank(for: pinyin, at: Date())
        // A single fully decoded syllable defaults to single Chinese characters.
        // Only an explicitly confirmed personal selection can move a phrase above them.
        // Multi-syllable composition keeps the dictionary's sentence/word ranking.
        let preferCharacters = decodedAll && syllables == 1
        guard latest != nil || !weights.isEmpty || preferCharacters else { return }
        var latestIndex: Int?
        var seen = Set<String>()
        var matches: [(index: Int, weight: Double)] = []
        var characters: [Int] = []
        for index in 0..<candidateCount {
            guard let word = baseCandidateText(at: index) else { continue }
            let key = latest != nil || !weights.isEmpty ? PinyinSelectionCounts.digest(word) : nil
            if let key, key == latest, latestIndex == nil {
                latestIndex = index
            } else if let key, let weight = weights[key], key != latest, seen.insert(key).inserted {
                matches.append((index, weight))
            } else if preferCharacters && word.unicodeScalars.count == 1,
                      word.unicodeScalars.allSatisfy({ (0x3400...0x9FFF).contains($0.value) }) {
                characters.append(index)
            }
        }
        let learnedFirst = matches.sorted {
            $0.weight == $1.weight ? $0.index < $1.index : $0.weight > $1.weight
        }.map(\.index)
        promotedIndices = [latestIndex].compactMap { $0 } + learnedFirst + characters
        promotedInBaseOrder = promotedIndices.sorted()
    }
    private static func isPinyin(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (97...122).contains($0) || $0 == 39 }
    }
}
