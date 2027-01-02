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
public struct T9SyllableOption: Identifiable, Equatable, Sendable {
    public let text: String
    public let digitLength: Int
    public let isSelected: Bool
    public var id: String { text }
    public init(text: String, digitLength: Int, isSelected: Bool = false) {
        self.text = text; self.digitLength = digitLength; self.isSelected = isSelected
    }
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
    public private(set) var isT9Active = false
    public private(set) var t9Digits = ""
    public private(set) var t9LockedSyllables: [String] = []
    public private(set) var t9Syllables: [T9SyllableOption] = []
    private var t9FixedPrefixText = ""
    private var t9FixedHistory: [(digits: String, text: String, pinyin: String)] = []
    private var t9BestPinyin = ""
    private var t9Candidates: [(text: String, consumedDigits: Int, pinyin: String)] = []
    private var choices: [PinyinChoiceStep] = []
    private let lexicon: PinyinLexicon?
    private let t9Lexicon: T9PinyinLexicon?
    private let learning: PinyinSelectionCounts?
    private var learned = PinyinSelectionCounts.Snapshot()
    private var wholeWords: [String] = []
    private var wholeWordWeights: [Int64] = []
    private var nativeDuplicates: [Int] = []
    private var promotedIndices: [Int] = []
    private var promotedInBaseOrder: [Int] = []

    public static var bundledDictionaryURL: URL? { Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat") }
    public init(dictionaryURL: URL? = nil, lexiconURL: URL? = nil, t9LexiconURL: URL? = nil, learningURL: URL? = nil) throws {
        lexicon = (lexiconURL ?? (dictionaryURL == nil ? PinyinLexicon.bundled : nil)).map(PinyinLexicon.init)
        t9Lexicon = (t9LexiconURL ?? (dictionaryURL == nil ? T9PinyinLexicon.bundled : nil)).map(T9PinyinLexicon.init)
        learning = learningURL.map(PinyinSelectionCounts.init)
        guard let url = dictionaryURL ?? Self.bundledDictionaryURL else { throw LocalPinyinFailure.dictionaryMissing }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == Self.dictionarySHA256 else { throw LocalPinyinFailure.dictionaryInvalid }
        guard let engine = url.path.withCString({ aict_py_open($0) }) else { throw LocalPinyinFailure.engineUnavailable }
        owner = Handle(engine)
    }

    public var t9DisplayComposition: String {
        guard isT9Active else { return compositionString }
        return t9FixedPrefixText + t9BestPinyin
    }

    public var t9ConfirmablePinyin: String {
        guard isT9Active else { return compositionString }
        let letters = t9BestPinyin.replacingOccurrences(of: "'", with: "")
        let fallback = t9Digits.replacingOccurrences(of: "'", with: "")
        return t9FixedPrefixText + (letters.isEmpty ? fallback : letters)
    }

    public func t9CandidatePinyin(at index: Int) -> String? {
        guard isT9Active, t9Candidates.indices.contains(index) else { return nil }
        let cleaned = t9Candidates[index].pinyin.replacingOccurrences(of: "'", with: "")
        return Self.isPinyin(cleaned) ? cleaned : nil
    }

    public var candidateCount: Int {
        if isT9Active { return t9Candidates.count }
        return isLiteralSpelling ? 0 : wholeWords.count + Int(aict_py_candidate_count(handle)) - nativeDuplicates.count
    }
    public var candidates: [PinyinCandidate] { candidatePage(offset: 0, limit: candidateCount) }
    public var fixedText: String {
        if isT9Active { return t9FixedPrefixText }
        guard !isLiteralSpelling else { return "" }
        let first = nativeCandidateText(at: 0) ?? ""
        return String(first.prefix(Int(aict_py_fixed_length(handle))))
    }
    /// Parsed source prefix in the native nine-syllable/39-byte window.
    /// compositionString always retains all typed spelling, including the unparsed tail.
    public var decodedPinyinPrefix: String {
        guard !isT9Active, !isLiteralSpelling else { return "" }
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
        if isT9Active { return t9Candidates[index].text }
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
        if isT9Active { reset() }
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

    /// Appends T9 digits ('2'...'9') or syllable separators ('1' / '\'').
    @discardableResult public func typeT9(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        let normalized = value.replacingOccurrences(of: "1", with: "'")
        guard normalized.utf8.allSatisfy({ (50...57).contains($0) || $0 == 39 }) else { return false }
        if !isT9Active, !compositionString.isEmpty { reset() }
        if !isT9Active {
            guard normalized.utf8.contains(where: { (50...57).contains($0) }) else { return false }
            aict_py_reset(handle)
            clearCandidateOrder()
            clearT9State()
            isT9Active = true
            reloadLearning()
        }
        var nextDigits = t9Digits
        for ch in normalized {
            if ch == "'" {
                if nextDigits.isEmpty || nextDigits.hasSuffix("'") {
                    if normalized.count == 1 { return false }
                    continue
                }
            }
            nextDigits.append(ch)
        }
        let fixedDigits = t9FixedHistory.map(\.digits).joined()
        let fullComposition = fixedDigits + nextDigits
        let cleanDigitCount = nextDigits.utf8.filter { (50...57).contains($0) }.count
        guard !nextDigits.isEmpty, cleanDigitCount > 0,
              fullComposition.utf8.count <= Self.maximumCompositionBytes,
              cleanDigitCount <= 32 else { return false }
        t9Digits = nextDigits
        compositionString = fullComposition
        searchT9()
        return true
    }

    /// Locks or switches a syllable from the T9 vertical left-column list.
    @discardableResult public func selectT9Syllable(_ syllable: String) -> Bool {
        guard isT9Active, !t9Digits.isEmpty,
              t9Syllables.contains(where: { $0.text == syllable }) else { return false }
        let cleanCount = t9Digits.utf8.filter { (50...57).contains($0) }.count
        let lockedCount = t9LockedSyllables.reduce(0) { $0 + $1.utf8.count }
        if lockedCount >= cleanCount, !t9LockedSyllables.isEmpty {
            t9LockedSyllables[t9LockedSyllables.count - 1] = syllable
        } else {
            t9LockedSyllables.append(syllable)
        }
        searchT9()
        return true
    }

    /// Only an explicitly chosen Chinese portion is returned. A native nine-syllable
    /// prefix may be returned while its unconverted tail remains in compositionString.
    /// The caller must not translate until compositionString is empty.
    public func chooseCandidate(at index: Int) -> String? {
        guard !compositionString.isEmpty, index >= 0, index < candidateCount else { return nil }
        if isT9Active { return chooseT9Candidate(at: index) }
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

    private func chooseT9Candidate(at index: Int) -> String? {
        guard t9Candidates.indices.contains(index) else { return nil }
        let item = t9Candidates[index]
        let (consumedSegment, remainingDigits) = Self.splitT9Digits(t9Digits, consumingCleanDigits: item.consumedDigits)
        if remainingDigits.isEmpty {
            let committed = t9FixedPrefixText + item.text
            reset()
            return committed
        }
        t9FixedHistory.append((digits: consumedSegment, text: item.text, pinyin: item.pinyin))
        t9FixedPrefixText += item.text
        t9Digits = remainingDigits
        // Drop locked syllables consumed by this prefix choice; keep any remaining locks aligned.
        var toDrop = item.consumedDigits
        while toDrop > 0, !t9LockedSyllables.isEmpty {
            let firstLen = t9LockedSyllables[0].utf8.count
            if firstLen <= toDrop {
                toDrop -= firstLen
                t9LockedSyllables.removeFirst()
            } else {
                t9LockedSyllables.removeAll()
                break
            }
        }
        compositionString = t9FixedHistory.map(\.digits).joined() + t9Digits
        searchT9()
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
        wholeWords = []; wholeWordWeights = []; nativeDuplicates = []; promotedIndices = []; promotedInBaseOrder = []
    }

    private func clearT9State() {
        isT9Active = false
        t9Digits = ""
        t9LockedSyllables = []
        t9Syllables = []
        t9FixedPrefixText = ""
        t9FixedHistory = []
        t9BestPinyin = ""
        t9Candidates = []
    }

    /// Deleting in a composition never mutates the host or an already-committed draft.
    /// Reopen local candidate choices after editing the spelling so no stale fixed choice survives.
    public func backspace() {
        guard !compositionString.isEmpty else { return }
        if isT9Active {
            backspaceT9()
            return
        }
        compositionString.removeLast(); choices = []; clearCandidateOrder()
        if !isLiteralSpelling {
            aict_py_reset(handle)
            if !compositionString.isEmpty { search(compositionString) }
        }
    }

    private func backspaceT9() {
        if !t9Digits.isEmpty {
            t9Digits.removeLast()
            trimLockedT9Syllables()
        }
        if t9Digits.isEmpty, let lastFixed = t9FixedHistory.popLast() {
            t9FixedPrefixText = String(t9FixedPrefixText.dropLast(lastFixed.text.count))
            t9Digits = lastFixed.digits
            t9LockedSyllables = []
        }
        let full = t9FixedHistory.map(\.digits).joined() + t9Digits
        if full.isEmpty {
            reset()
            return
        }
        compositionString = full
        if t9Digits.utf8.contains(where: { (50...57).contains($0) }) {
            searchT9()
        } else {
            // Only separator(s) remained; strip them cleanly.
            t9Digits = ""
            backspaceT9()
        }
    }

    private func trimLockedT9Syllables() {
        let cleanCount = t9Digits.utf8.filter { (50...57).contains($0) }.count
        var used = 0
        var kept: [String] = []
        for syl in t9LockedSyllables {
            let len = syl.utf8.count
            if used + len <= cleanCount {
                kept.append(syl)
                used += len
            } else {
                break
            }
        }
        t9LockedSyllables = kept
    }

    public func undoLastChoice() {
        if isT9Active {
            guard let lastFixed = t9FixedHistory.popLast() else { return }
            t9FixedPrefixText = String(t9FixedPrefixText.dropLast(lastFixed.text.count))
            t9Digits = lastFixed.digits + t9Digits
            t9LockedSyllables = []
            compositionString = t9FixedHistory.map(\.digits).joined() + t9Digits
            searchT9()
            return
        }
        guard !choices.isEmpty else { return }
        choices.removeLast()
        let state = PinyinCompositionState(pinyin: compositionString, choices: choices)
        // Current in-memory state is already validated; a failure keeps its spelling visible.
        try? restore(state)
    }
    public func reset() {
        compositionString = ""; choices = []; clearCandidateOrder(); clearT9State(); aict_py_reset(handle)
    }
    public func compositionState() -> PinyinCompositionState { .init(pinyin: compositionString, choices: choices) }
    public func restore(_ state: PinyinCompositionState) throws {
        guard state.pinyin.utf8.count <= Self.maximumLiteralSpellingBytes,
              state.pinyin.isEmpty || Self.isPinyin(state.pinyin) || Self.isT9Input(state.pinyin) else {
            throw LocalPinyinFailure.invalidComposition
        }
        reset()
        reloadLearning()
        if state.pinyin.isEmpty { return }
        if Self.isT9Input(state.pinyin) {
            guard typeT9(state.pinyin) else { throw LocalPinyinFailure.invalidComposition }
            return
        }
        compositionString = state.pinyin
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

    private func searchT9() {
        t9Candidates = []
        t9Syllables = []
        t9BestPinyin = ""
        guard let parsed = T9PinyinLexicon.parseDigits(t9Digits) else { return }
        let cleanCount = parsed.digits.utf8.count
        let lockedStr = t9LockedSyllables.joined(separator: "'")
        t9Digits.withCString { digitsPtr in
            lockedStr.withCString { lockedPtr in
                _ = aict_py_t9_search(handle, digitsPtr, t9Digits.utf8.count, lockedPtr, lockedStr.utf8.count)
            }
        }

        // Best pinyin for marked text & 确定 commit.
        var pyBuf = [CChar](repeating: 0, count: 128)
        let pyLen = Int(aict_py_t9_best_pinyin(handle, &pyBuf, pyBuf.count))
        if pyLen > 0 {
            t9BestPinyin = String(decoding: pyBuf.prefix(pyLen).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        } else {
            t9BestPinyin = t9Digits
        }

        // Vertical left-column syllable candidates.
        let sylCount = Int(aict_py_t9_syllable_count(handle))
        var syllables: [T9SyllableOption] = []
        syllables.reserveCapacity(sylCount)
        for i in 0..<sylCount {
            var buf = [CChar](repeating: 0, count: 32)
            var digitLen: Int = 0
            var selected: Int32 = 0
            let len = Int(aict_py_t9_syllable(handle, i, &buf, buf.count, &digitLen, &selected))
            if len > 0 {
                let text = String(decoding: buf.prefix(len).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                syllables.append(T9SyllableOption(text: text, digitLength: digitLen, isSelected: selected != 0))
            }
        }
        t9Syllables = syllables

        // Native Beam-Viterbi candidates.
        let nativeCount = Int(aict_py_t9_candidate_count(handle))
        var nativeItems: [(text: String, consumedDigits: Int, pinyin: String)] = []
        nativeItems.reserveCapacity(nativeCount)
        for i in 0..<nativeCount {
            var textBuf = [UInt16](repeating: 0, count: 128)
            var candPyBuf = [CChar](repeating: 0, count: 128)
            var consumed: Int = 0
            let n = Int(aict_py_t9_candidate(handle, i, &textBuf, textBuf.count, &consumed, &candPyBuf, candPyBuf.count))
            guard n > 0 else { continue }
            let text = String(decoding: textBuf.prefix(n), as: UTF16.self)
            let pyEnd = candPyBuf.firstIndex(of: 0) ?? candPyBuf.count
            let candPy = String(decoding: candPyBuf.prefix(pyEnd).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            nativeItems.append((text: text, consumedDigits: consumed, pinyin: candPy))
        }

        // High-frequency multi-character words from lightweight wanxiang-t9.sqlite.
        let lexiconMatches = t9Lexicon?.words(forDigits: t9Digits,
                                              lockedSyllables: t9LockedSyllables,
                                              learning: learned) ?? []

        // Detect single-syllable full match (e.g. 94664 -> "中" [zhong], 9426 -> "先" [xian])
        // so single characters aren't buried under rare 2-char collisions like 94664 -> "因你".
        let hasSingleSyllableTopMatch = !parsed.hasSeparator && t9LockedSyllables.count <= 1 &&
            nativeItems.first.map { $0.consumedDigits == cleanCount && $0.text.unicodeScalars.count == 1 } == true

        var merged: [(text: String, consumedDigits: Int, pinyin: String)] = []
        merged.reserveCapacity(lexiconMatches.count + nativeItems.count)
        var seen = Set<String>()

        func appendItem(_ item: (text: String, consumedDigits: Int, pinyin: String)) {
            if seen.insert(item.text).inserted { merged.append(item) }
        }

        if hasSingleSyllableTopMatch {
            let leadingSingleCharLimit = 4
            var exactSingleChars: [(text: String, consumedDigits: Int, pinyin: String)] = []
            var prefixSingleChars: [(text: String, consumedDigits: Int, pinyin: String)] = []
            var nativeMultiCharFull: [(text: String, consumedDigits: Int, pinyin: String)] = []
            for item in nativeItems {
                if item.consumedDigits == cleanCount && item.text.unicodeScalars.count == 1 {
                    if item.pinyin.utf8.count == cleanCount {
                        exactSingleChars.append(item)
                    } else {
                        prefixSingleChars.append(item)
                    }
                } else if item.consumedDigits == cleanCount && item.text.unicodeScalars.count > 1 {
                    nativeMultiCharFull.append(item)
                }
            }
            for item in exactSingleChars.prefix(leadingSingleCharLimit) {
                appendItem(item)
            }
            for match in lexiconMatches where match.weight >= 10_000 {
                appendItem((text: match.word, consumedDigits: cleanCount, pinyin: match.spelling))
            }
            for item in nativeMultiCharFull {
                appendItem(item)
            }
            for item in exactSingleChars.dropFirst(leadingSingleCharLimit) {
                appendItem(item)
            }
            for match in lexiconMatches {
                appendItem((text: match.word, consumedDigits: cleanCount, pinyin: match.spelling))
            }
            for item in prefixSingleChars {
                appendItem(item)
            }
            for item in nativeItems {
                appendItem(item)
            }
        } else {
            for match in lexiconMatches {
                appendItem((text: match.word, consumedDigits: cleanCount, pinyin: match.spelling))
            }
            for item in nativeItems {
                appendItem(item)
            }
        }

        // Apply personal learning promotion for full-length candidates matching the primary decoded spelling.
        if t9FixedHistory.isEmpty, let primaryPinyin = merged.first?.pinyin.replacingOccurrences(of: "'", with: ""),
           Self.isPinyin(primaryPinyin) {
            let latest = learned.latestExplicit(for: primaryPinyin)
            let weights = learned.rank(for: primaryPinyin, at: Date())
            if latest != nil || !weights.isEmpty {
                var latestIdx: Int?
                var weighted: [(index: Int, weight: Double)] = []
                var seenKeys = Set<String>()
                for (idx, item) in merged.enumerated() where item.consumedDigits == cleanCount {
                    let key = PinyinSelectionCounts.digest(item.text)
                    if key == latest, latestIdx == nil {
                        latestIdx = idx
                    } else if let w = weights[key], key != latest, seenKeys.insert(key).inserted {
                        weighted.append((idx, w))
                    }
                }
                let promotedOrder = [latestIdx].compactMap { $0 } +
                    weighted.sorted { $0.weight == $1.weight ? $0.index < $1.index : $0.weight > $1.weight }.map(\.index)
                if !promotedOrder.isEmpty {
                    let promotedSet = Set(promotedOrder)
                    var reordered = promotedOrder.map { merged[$0] }
                    for (idx, item) in merged.enumerated() where !promotedSet.contains(idx) {
                        reordered.append(item)
                    }
                    merged = reordered
                }
            }
        }

        t9Candidates = merged
    }

    private static func splitT9Digits(_ digits: String, consumingCleanDigits target: Int) -> (consumed: String, remaining: String) {
        guard target > 0 else { return ("", digits) }
        var clean = 0
        var index = digits.startIndex
        while index < digits.endIndex && clean < target {
            let ch = digits[index]
            if let ascii = ch.asciiValue, (50...57).contains(ascii) { clean += 1 }
            index = digits.index(after: index)
        }
        // Also absorb any immediately trailing syllable separators after the consumed segment.
        while index < digits.endIndex && digits[index] == "'" {
            index = digits.index(after: index)
        }
        return (String(digits[..<index]), String(digits[index...]))
    }

    private func search(_ pinyin: String) {
        guard pinyin.utf8.count <= Self.maximumCompositionBytes else { return }
        pinyin.withCString { _ = aict_py_search(handle, $0, pinyin.utf8.count) }
        clearCandidateOrder()
        let decodedAll = aict_py_decoded_length(handle) == pinyin.utf8.count
        let syllables = aict_py_spelling_count(handle)
        // A complete single syllable keeps a few top single characters first, then
        // interleaves high-weight whole-word phrases before remaining characters.
        let lexiconMatches = choices.isEmpty ? lexicon?.matches(for: pinyin, learning: learned,
            allowCompletion: !decodedAll || syllables != 1) ?? [] : []
        wholeWords = lexiconMatches.map(\.word)
        wholeWordWeights = lexiconMatches.map(\.weight)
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
        var highWeightWholeWords: [Int] = []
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
            } else if preferCharacters && index < wholeWordWeights.count && wholeWordWeights[index] >= 1_000 {
                highWeightWholeWords.append(index)
            }
        }
        let learnedFirst = matches.sorted {
            $0.weight == $1.weight ? $0.index < $1.index : $0.weight > $1.weight
        }.map(\.index)
        let leadingCharacterCount = 4
        promotedIndices = [latestIndex].compactMap { $0 } + learnedFirst +
            Array(characters.prefix(leadingCharacterCount)) +
            highWeightWholeWords +
            Array(characters.dropFirst(leadingCharacterCount))
        promotedInBaseOrder = promotedIndices.sorted()
    }
    private static func isPinyin(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (97...122).contains($0) || $0 == 39 }
    }
    public static func isT9Input(_ text: String) -> Bool {
        !text.isEmpty &&
        text.utf8.allSatisfy { (50...57).contains($0) || $0 == 39 || $0 == 49 } &&
        text.utf8.contains { (50...57).contains($0) }
    }
}
