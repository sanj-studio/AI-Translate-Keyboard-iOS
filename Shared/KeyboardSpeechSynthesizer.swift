import Foundation
import NaturalLanguage
import Observation
#if canImport(AVFoundation)
import AVFoundation
#endif

public struct KeyboardSpeechWord: Identifiable, Equatable, Sendable {
    public let id: Int
    public let text: String

    public init(id: Int, text: String) {
        self.id = id
        self.text = text
    }
}

public struct KeyboardSpeechSegment: Identifiable, Equatable, Sendable {
    public let id: Int
    public let text: String
    public let isWord: Bool
    public let attachesToPrevious: Bool
    public let isWhitespaceOnly: Bool

    public init(id: Int, text: String, isWord: Bool,
                attachesToPrevious: Bool = false, isWhitespaceOnly: Bool = false) {
        self.id = id
        self.text = text
        self.isWord = isWord
        self.attachesToPrevious = attachesToPrevious
        self.isWhitespaceOnly = isWhitespaceOnly
    }
}

public enum KeyboardSpeechKind: Equatable, Sendable {
    case word
    case sentence
}

public struct KeyboardSpeechUtteranceRequest: Equatable, Sendable {
    public let text: String
    public let languageCode: String?
    public let kind: KeyboardSpeechKind
    public let rate: Float

    public init(text: String, languageCode: String?, kind: KeyboardSpeechKind, rate: Float) {
        self.text = text
        self.languageCode = languageCode
        self.kind = kind
        self.rate = rate
    }
}

public enum KeyboardSpeechHighlight: Equatable, Sendable {
    case sendWord(Int)
    case sendSentence
    case receiveSourceWord(Int)
    case receiveSourceSentence
    case receiveTranslationWord(Int)
    case receiveTranslationSentence

    public var isSend: Bool {
        switch self {
        case .sendWord, .sendSentence: true
        default: false
        }
    }

    public var isReceive: Bool {
        switch self {
        case .receiveSourceWord, .receiveSourceSentence,
             .receiveTranslationWord, .receiveTranslationSentence: true
        default: false
        }
    }
}

/// On-device, zero-cost word segmentation and language resolution backed by
/// Apple NaturalLanguage (`NLTokenizer` + `NLLanguageRecognizer`).
public enum KeyboardSpeechTokenizer {
    private enum Script: Equatable {
        case latin, cjk, japaneseKana, hangul, thai, arabic, cyrillic, devanagari, greek, hebrew, bengali, tamil, neutral
    }

    private static let speechCodeByBase: [String: String] = [
        "zh-hans": "zh-CN", "zh-cn": "zh-CN", "zh-sg": "zh-CN", "zh": "zh-CN",
        "zh-hant": "zh-TW", "zh-tw": "zh-TW", "zh-hk": "zh-HK", "zh-mo": "zh-HK",
        "th": "th-TH", "en": "en-US", "ja": "ja-JP", "ko": "ko-KR", "vi": "vi-VN",
        "id": "id-ID", "fr": "fr-FR", "de": "de-DE", "es": "es-ES", "it": "it-IT",
        "pt": "pt-BR", "ar": "ar-SA", "ru": "ru-RU", "hi": "hi-IN", "ms": "ms-MY",
        "fil": "fil-PH", "tl": "fil-PH", "tr": "tr-TR", "nl": "nl-NL", "pl": "pl-PL",
        "sv": "sv-SE", "uk": "uk-UA", "el": "el-GR", "he": "he-IL", "bn": "bn-IN",
        "ta": "ta-IN", "ur": "ur-PK", "fa": "fa-IR"
    ]

    private static let latinLanguageBases: Set<String> = [
        "en", "vi", "id", "fr", "de", "es", "it", "pt", "ms", "fil", "tl", "tr", "nl", "pl", "sv"
    ]

    private static let attachableLeadingCharacters = CharacterSet(charactersIn: ",.;:!?)]}”’\"'%>»、，。！？；：）】》」』…~")
    private static let vietnameseDistinctiveScalars = CharacterSet(charactersIn:
        "ăĂâÂđĐêÊôÔơƠưƯ" +
        "ạẠảẢấẤầẦẩẨẫẪậẬắẮằẰẳẲẵẴặẶ" +
        "ẹẸẻẺẽẼếẾềỀểỂễỄệỆ" +
        "ỉỈịỊ" +
        "ọỌỏỎốỐồỒổỔỗỖộỘớỚờỜởỞỡỠợỢ" +
        "ụỤủỦứỨừỪửỬữỮựỰ" +
        "ỳỲỵỴỷỶỹỸ")

    public static func speechLanguageCode(for nlLanguage: NLLanguage) -> String? {
        switch nlLanguage {
        case .simplifiedChinese: return "zh-CN"
        case .traditionalChinese: return "zh-TW"
        case .thai: return "th-TH"
        case .english: return "en-US"
        case .japanese: return "ja-JP"
        case .korean: return "ko-KR"
        case .vietnamese: return "vi-VN"
        case .indonesian: return "id-ID"
        case .french: return "fr-FR"
        case .german: return "de-DE"
        case .spanish: return "es-ES"
        case .italian: return "it-IT"
        case .portuguese: return "pt-BR"
        case .arabic: return "ar-SA"
        case .russian: return "ru-RU"
        case .hindi: return "hi-IN"
        case .malay: return "ms-MY"
        case .turkish: return "tr-TR"
        case .dutch: return "nl-NL"
        case .polish: return "pl-PL"
        case .swedish: return "sv-SE"
        case .ukrainian: return "uk-UA"
        case .greek: return "el-GR"
        case .hebrew: return "he-IL"
        case .bengali: return "bn-IN"
        case .tamil: return "ta-IN"
        case .urdu: return "ur-PK"
        case .persian: return "fa-IR"
        case .undetermined: return nil
        default:
            return normalizeExplicitLanguageCode(nlLanguage.rawValue)
        }
    }

    public static func nlLanguage(for code: String?) -> NLLanguage? {
        guard let code = normalizedRawCode(code), code.lowercased() != "auto" else { return nil }
        let lower = code.lowercased()
        if ["zh", "zh-cn", "zh-sg", "zh-hans"].contains(lower) { return .simplifiedChinese }
        if ["zh-tw", "zh-hk", "zh-mo", "zh-hant"].contains(lower) { return .traditionalChinese }
        let base = baseSubtag(of: lower)
        switch base {
        case "th": return .thai
        case "en": return .english
        case "ja": return .japanese
        case "ko": return .korean
        case "vi": return .vietnamese
        case "id": return .indonesian
        case "fr": return .french
        case "de": return .german
        case "es": return .spanish
        case "it": return .italian
        case "pt": return .portuguese
        case "ar": return .arabic
        case "ru": return .russian
        case "hi": return .hindi
        case "ms": return .malay
        case "tr": return .turkish
        case "nl": return .dutch
        case "pl": return .polish
        case "sv": return .swedish
        case "uk": return .ukrainian
        case "el": return .greek
        case "he": return .hebrew
        case "bn": return .bengali
        case "ta": return .tamil
        case "ur": return .urdu
        case "fa": return .persian
        case "fil", "tl": return NLLanguage(rawValue: "tl")
        default: return nil
        }
    }

    public static func normalizeExplicitLanguageCode(_ raw: String?) -> String? {
        guard let cleaned = normalizedRawCode(raw), cleaned.lowercased() != "auto" else { return nil }
        let lower = cleaned.lowercased()
        if let mapped = speechCodeByBase[lower] { return mapped }
        let parts = cleaned.split(separator: "-").map(String.init)
        if parts.count == 2, parts[1].count == 2 {
            return parts[0].lowercased() + "-" + parts[1].uppercased()
        }
        if let base = parts.first?.lowercased(), let mapped = speechCodeByBase[base] {
            return mapped
        }
        return cleaned
    }

    public static func detectLanguageCode(for text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let script = dominantScript(of: trimmed)
        if script == .thai { return "th-TH" }
        if script == .japaneseKana { return "ja-JP" }
        if script == .hangul { return "ko-KR" }
        if script == .latin && containsVietnameseDistinctiveScalar(trimmed) {
            return "vi-VN"
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        if let dominant = recognizer.dominantLanguage, dominant != .undetermined,
           let recognized = speechLanguageCode(for: dominant),
           scriptMatches(languageCode: recognized, script: script) {
            return recognized
        }
        return fallbackSpeechCode(for: script)
    }

    public static func resolveSpeechLanguageCode(languageCode: String?, text: String) -> String? {
        if let explicit = normalizeExplicitLanguageCode(languageCode) {
            return explicit
        }
        return detectLanguageCode(for: text)
    }

    public static func resolveWordSpeechLanguageCode(word: String, contextLanguageCode: String?) -> String? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return normalizeExplicitLanguageCode(contextLanguageCode) }
        let context = normalizeExplicitLanguageCode(contextLanguageCode)
        let contextBase = context.map { baseSubtag(of: $0.lowercased()) }
        let script = dominantScript(of: trimmed)
        switch script {
        case .neutral:
            return context
        case .thai:
            return "th-TH"
        case .japaneseKana:
            return "ja-JP"
        case .hangul:
            return "ko-KR"
        case .cjk:
            if contextBase == "ja" { return "ja-JP" }
            if let context, ["zh-tw", "zh-hk", "zh-hant"].contains(context.lowercased()) {
                return context
            }
            return "zh-CN"
        case .latin:
            if containsVietnameseDistinctiveScalar(trimmed) { return "vi-VN" }
            if let context, let contextBase, latinLanguageBases.contains(contextBase) {
                return context
            }
            return "en-US"
        case .arabic:
            if let context, let contextBase, contextBase == "fa" || contextBase == "ur" { return context }
            return "ar-SA"
        case .cyrillic:
            if let context, contextBase == "uk" { return context }
            return "ru-RU"
        case .devanagari:
            return "hi-IN"
        case .greek:
            return "el-GR"
        case .hebrew:
            return "he-IL"
        case .bengali:
            return "bn-IN"
        case .tamil:
            return "ta-IN"
        }
    }

    public static func tokenizeLines(_ text: String, languageCode: String? = nil) -> [[KeyboardSpeechSegment]] {
        guard !text.isEmpty else { return [] }
        let documentLanguage = resolveSpeechLanguageCode(languageCode: languageCode, text: text)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var nextID = 0
        var result: [[KeyboardSpeechSegment]] = []
        result.reserveCapacity(rawLines.count)

        for line in rawLines {
            if line.isEmpty {
                result.append([])
                continue
            }
            let lineLanguage: String?
            if let explicit = normalizeExplicitLanguageCode(languageCode) {
                lineLanguage = explicit
            } else {
                lineLanguage = detectLanguageCode(for: line) ?? documentLanguage
            }
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = line
            if let nlLang = nlLanguage(for: lineLanguage) {
                tokenizer.setLanguage(nlLang)
            }

            var segments: [KeyboardSpeechSegment] = []
            var cursor = line.startIndex
            tokenizer.enumerateTokens(in: line.startIndex..<line.endIndex) { range, _ in
                let tokenText = String(line[range])
                guard isClickableWord(tokenText) else { return true }
                if cursor < range.lowerBound {
                    appendGapSegments(String(line[cursor..<range.lowerBound]), into: &segments, nextID: &nextID)
                }
                segments.append(KeyboardSpeechSegment(id: nextID, text: tokenText, isWord: true))
                nextID += 1
                cursor = range.upperBound
                return true
            }
            if cursor < line.endIndex {
                appendGapSegments(String(line[cursor..<line.endIndex]), into: &segments, nextID: &nextID)
            }
            result.append(segments)
        }
        return result
    }

    public static func words(in text: String, languageCode: String? = nil) -> [KeyboardSpeechWord] {
        var index = 0
        var output: [KeyboardSpeechWord] = []
        for line in tokenizeLines(text, languageCode: languageCode) {
            for segment in line where segment.isWord {
                output.append(KeyboardSpeechWord(id: index, text: segment.text))
                index += 1
            }
        }
        return output
    }

    private static func isClickableWord(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    private static func appendGapSegments(_ gap: String, into segments: inout [KeyboardSpeechSegment], nextID: inout Int) {
        guard !gap.isEmpty else { return }
        var index = gap.startIndex
        while index < gap.endIndex {
            let isSpace = gap[index].isWhitespace
            var end = gap.index(after: index)
            while end < gap.endIndex && gap[end].isWhitespace == isSpace {
                end = gap.index(after: end)
            }
            let piece = String(gap[index..<end])
            let attaches = !isSpace && piece.unicodeScalars.first.map { attachableLeadingCharacters.contains($0) } == true
            segments.append(KeyboardSpeechSegment(id: nextID, text: piece, isWord: false,
                                                  attachesToPrevious: attaches, isWhitespaceOnly: isSpace))
            nextID += 1
            index = end
        }
    }

    private static func normalizedRawCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func baseSubtag(of lowercasedCode: String) -> String {
        lowercasedCode.split(separator: "-").first.map(String.init) ?? lowercasedCode
    }

    private static func containsVietnameseDistinctiveScalar(_ text: String) -> Bool {
        text.unicodeScalars.contains { vietnameseDistinctiveScalars.contains($0) }
    }

    private static func dominantScript(of text: String) -> Script {
        var counts: [Script: Int] = [:]
        var hasKana = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            switch v {
            case 0x0E00...0x0E7F:
                counts[.thai, default: 0] += 1
            case 0x3040...0x30FF, 0x31F0...0x31FF:
                hasKana = true
                counts[.japaneseKana, default: 0] += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F:
                counts[.hangul, default: 0] += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF:
                counts[.cjk, default: 0] += 1
            case 0x0600...0x06FF, 0x0750...0x077F:
                counts[.arabic, default: 0] += 1
            case 0x0400...0x04FF:
                counts[.cyrillic, default: 0] += 1
            case 0x0900...0x097F:
                counts[.devanagari, default: 0] += 1
            case 0x0370...0x03FF:
                counts[.greek, default: 0] += 1
            case 0x0590...0x05FF:
                counts[.hebrew, default: 0] += 1
            case 0x0980...0x09FF:
                counts[.bengali, default: 0] += 1
            case 0x0B80...0x0BFF:
                counts[.tamil, default: 0] += 1
            case 0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F, 0x1E00...0x1EFF:
                counts[.latin, default: 0] += 1
            default:
                break
            }
        }
        if hasKana { return .japaneseKana }
        return counts.max(by: { $0.value < $1.value })?.key ?? .neutral
    }

    private static func scriptMatches(languageCode: String, script: Script) -> Bool {
        guard script != .neutral else { return true }
        let base = baseSubtag(of: languageCode.lowercased())
        switch script {
        case .latin: return latinLanguageBases.contains(base)
        case .cjk: return base == "zh" || base == "ja"
        case .japaneseKana: return base == "ja"
        case .hangul: return base == "ko"
        case .thai: return base == "th"
        case .arabic: return base == "ar" || base == "fa" || base == "ur"
        case .cyrillic: return base == "ru" || base == "uk"
        case .devanagari: return base == "hi"
        case .greek: return base == "el"
        case .hebrew: return base == "he"
        case .bengali: return base == "bn"
        case .tamil: return base == "ta"
        case .neutral: return true
        }
    }

    private static func fallbackSpeechCode(for script: Script) -> String? {
        switch script {
        case .thai: return "th-TH"
        case .japaneseKana: return "ja-JP"
        case .hangul: return "ko-KR"
        case .cjk: return "zh-CN"
        case .latin: return "en-US"
        case .arabic: return "ar-SA"
        case .cyrillic: return "ru-RU"
        case .devanagari: return "hi-IN"
        case .greek: return "el-GR"
        case .hebrew: return "he-IL"
        case .bengali: return "bn-IN"
        case .tamil: return "ta-IN"
        case .neutral: return nil
        }
    }
}

@MainActor public protocol KeyboardSpeechBackend: AnyObject {
    var onFinish: ((UUID) -> Void)? { get set }
    func speak(_ request: KeyboardSpeechUtteranceRequest, token: UUID)
    func stopImmediately()
}

#if canImport(AVFoundation)
@MainActor final class AVKeyboardSpeechBackend: KeyboardSpeechBackend {
    var onFinish: ((UUID) -> Void)?
    private var synthesizer: AVSpeechSynthesizer?
    private let delegateProxy = DelegateProxy()
    private var activeUtteranceID: ObjectIdentifier?
    private var activeToken: UUID?
    private var audioSessionActivated = false

    init() {
        delegateProxy.onEnd = { [weak self] utteranceID in
            self?.handleUtteranceEnded(utteranceID)
        }
    }

    func speak(_ request: KeyboardSpeechUtteranceRequest, token: UUID) {
        let synth = ensureSynthesizer()
        if synth.isSpeaking || synth.isPaused {
            synth.stopSpeaking(at: .immediate)
        }
        configureAudioSessionForPlayback()

        let utterance = AVSpeechUtterance(string: request.text)
        utterance.voice = Self.voice(for: request.languageCode)
        utterance.rate = request.rate
        activeUtteranceID = ObjectIdentifier(utterance)
        activeToken = token
        synth.speak(utterance)
    }

    func stopImmediately() {
        activeUtteranceID = nil
        activeToken = nil
        synthesizer?.stopSpeaking(at: .immediate)
        deactivateAudioSessionIfNeeded()
    }

    private func ensureSynthesizer() -> AVSpeechSynthesizer {
        if let synthesizer { return synthesizer }
        let created = AVSpeechSynthesizer()
        created.delegate = delegateProxy
        synthesizer = created
        return created
    }

    private func handleUtteranceEnded(_ utteranceID: ObjectIdentifier) {
        guard utteranceID == activeUtteranceID else { return }
        let finishedToken = activeToken
        activeUtteranceID = nil
        activeToken = nil
        deactivateAudioSessionIfNeeded()
        if let finishedToken {
            onFinish?(finishedToken)
        }
    }

    private func configureAudioSessionForPlayback() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers])
            try session.setActive(true, options: [])
            audioSessionActivated = true
        } catch {
            // Audio session activation may fail during calls or restricted host states.
            // Never crash or block typing.
        }
        #endif
    }

    private func deactivateAudioSessionIfNeeded() {
        #if os(iOS)
        guard audioSessionActivated else { return }
        audioSessionActivated = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private static func voice(for languageCode: String?) -> AVSpeechSynthesisVoice? {
        guard let languageCode, !languageCode.isEmpty else { return nil }
        if let exact = AVSpeechSynthesisVoice(language: languageCode) { return exact }
        if let base = languageCode.split(separator: "-").first.map(String.init),
           let fallback = AVSpeechSynthesisVoice(language: base) {
            return fallback
        }
        return nil
    }

    private final class DelegateProxy: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        var onEnd: (@MainActor (ObjectIdentifier) -> Void)?

        nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            Task { @MainActor [weak self] in self?.onEnd?(id) }
        }

        nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            let id = ObjectIdentifier(utterance)
            Task { @MainActor [weak self] in self?.onEnd?(id) }
        }
    }
}
#endif

@MainActor private final class NoopKeyboardSpeechBackend: KeyboardSpeechBackend {
    var onFinish: ((UUID) -> Void)?
    func speak(_ request: KeyboardSpeechUtteranceRequest, token: UUID) {}
    func stopImmediately() {}
}

/// On-device speech playback controller for keyboard word and sentence tap-to-speak.
@MainActor @Observable public final class KeyboardSpeechSynthesizer {
    public static let wordRate: Float = 0.45
    public static let sentenceRate: Float = 0.50

    public private(set) var activeHighlight: KeyboardSpeechHighlight?
    public private(set) var isSpeaking = false
    public private(set) var lastRequest: KeyboardSpeechUtteranceRequest?

    @ObservationIgnored private let backend: any KeyboardSpeechBackend
    @ObservationIgnored private var activeToken: UUID?

    public init(backend: (any KeyboardSpeechBackend)? = nil) {
        #if canImport(AVFoundation)
        self.backend = backend ?? AVKeyboardSpeechBackend()
        #else
        self.backend = backend ?? NoopKeyboardSpeechBackend()
        #endif
        self.backend.onFinish = { [weak self] token in
            self?.finishPlayback(token: token)
        }
    }

    public func speakWord(_ word: String, contextLanguageCode: String?, highlight: KeyboardSpeechHighlight) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let language = KeyboardSpeechTokenizer.resolveWordSpeechLanguageCode(
            word: trimmed, contextLanguageCode: contextLanguageCode)
        play(KeyboardSpeechUtteranceRequest(text: trimmed, languageCode: language,
                                            kind: .word, rate: Self.wordRate),
             highlight: highlight)
    }

    public func speakSentence(_ text: String, languageCode: String?, highlight: KeyboardSpeechHighlight) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let language = KeyboardSpeechTokenizer.resolveSpeechLanguageCode(
            languageCode: languageCode, text: trimmed)
        play(KeyboardSpeechUtteranceRequest(text: trimmed, languageCode: language,
                                            kind: .sentence, rate: Self.sentenceRate),
             highlight: highlight)
    }

    public func stopSpeaking() {
        activeToken = nil
        activeHighlight = nil
        isSpeaking = false
        backend.stopImmediately()
    }

    public func stopSpeakingIfMatching(_ predicate: (KeyboardSpeechHighlight) -> Bool) {
        if let activeHighlight, predicate(activeHighlight) {
            stopSpeaking()
        }
    }

    private func play(_ request: KeyboardSpeechUtteranceRequest, highlight: KeyboardSpeechHighlight) {
        let token = UUID()
        activeToken = token
        activeHighlight = highlight
        isSpeaking = true
        lastRequest = request
        backend.speak(request, token: token)
    }

    private func finishPlayback(token: UUID) {
        guard token == activeToken else { return }
        activeToken = nil
        activeHighlight = nil
        isSpeaking = false
    }
}
