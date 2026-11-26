import Foundation

public enum KeyboardSymbolPage: String, CaseIterable, Sendable {
    case numbers = "symbols"
    case symbols = "punctuation"
    case more = "moreSymbols"
}

public enum KeyboardPunctuationWidth: String, CaseIterable, Sendable {
    case half = "半角"
    case full = "全角"

    public var period: String { self == .full ? "。" : "." }
}

public enum KeyboardSymbolKey: Equatable, Sendable {
    case text(String)
    case backspace
    case toggleMore

    public var widthWeight: Double { self == .backspace || self == .toggleMore ? 1.5 : 1 }
}

public enum KeyboardSymbolLayout {
    public static let numberRows = ["123", "456", "789"].map { $0.map(String.init) }
    public static let numberLeft = ["%", "−", "+", "×"]
    public static let numberRight: [KeyboardSymbolKey] = [.backspace, .text("."), .text("@")]

    private static let numberSideFraction = 0.17

    public static func numberPadWidths(contentWidth: Double) -> (side: Double, digit: Double) {
        let side = contentWidth * numberSideFraction
        return (side, (contentWidth - 2 * side) / 3)
    }

    public static func rows(page: KeyboardSymbolPage, width: KeyboardPunctuationWidth) -> [[KeyboardSymbolKey]] {
        let full = width == .full
        switch page {
        case .numbers:
            return numberRows.map { $0.map(KeyboardSymbolKey.text) }
        case .symbols:
            let middle = full ? ["～", "/", "：", "；", "（", "）", "@", "“", "”"]
                              : ["~", "/", ":", ";", "(", ")", "@", "\"", "'"]
            let bottom = full ? ["−", "＿", "#", "？", "！", "，", "。"]
                              : ["−", "_", "#", "?", "!", ",", "."]
            return [
                Array("1234567890").map { .text(String($0)) },
                middle.map(KeyboardSymbolKey.text),
                [.toggleMore] + bottom.map(KeyboardSymbolKey.text) + [.backspace]
            ]
        case .more:
            let first = full ? ["【", "】", "｛", "｝", "＃", "％", "＾", "＊", "＋", "＝"]
                             : ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]
            let second = full ? ["¥", "＼", "｜", "&", "《", "》", "€", "£", "$", "·"]
                              : ["$", "\\", "|", "&", "<", ">", "€", "£", "¥", "•"]
            return [first.map(KeyboardSymbolKey.text), second.map(KeyboardSymbolKey.text),
                    [.toggleMore] + ["…", "°", "©", "®", "™", "±", "÷", "×"].map(KeyboardSymbolKey.text) + [.backspace]]
        }
    }

    static func rowHorizontalInset(page: KeyboardSymbolPage, row: Int, contentWidth: Double) -> Double {
        page == .symbols && row == 1 ? KeyboardLetterKeyLayout(contentWidth: contentWidth).middleInset : 0
    }

    static func footerPeriod(page: KeyboardSymbolPage, width: KeyboardPunctuationWidth) -> String {
        page == .symbols ? "." : width.period
    }

    static func keycapLabel(for output: String) -> String {
        // Keep the short underline on the cap while the selected width still
        // controls the character inserted by the key.
        output == "＿" ? "_" : output
    }

    public static func widths(for keys: [KeyboardSymbolKey], contentWidth: Double, spacing: Double) -> [Double] {
        guard !keys.isEmpty, contentWidth.isFinite, spacing.isFinite, contentWidth >= 0 else { return [] }
        let gap = safeSpacing(contentWidth: contentWidth, spacing: spacing, keyCount: keys.count)
        let available = max(0, contentWidth - gap * Double(keys.count - 1))
        let total = keys.reduce(0) { $0 + $1.widthWeight }
        return keys.map { available * $0.widthWeight / total }
    }

    public static func safeSpacing(contentWidth: Double, spacing: Double, keyCount: Int) -> Double {
        guard contentWidth.isFinite, spacing.isFinite, contentWidth >= 0, keyCount > 1 else { return 0 }
        return min(max(0, spacing), contentWidth / Double(keyCount - 1))
    }

    public static func footer(page: KeyboardSymbolPage, contentWidth: Double, spacing: Double) -> [Double] {
        if page == .numbers {
            let gap = safeSpacing(contentWidth: contentWidth, spacing: spacing, keyCount: 5)
            let pad = numberPadWidths(contentWidth: max(0, contentWidth - gap * 4))
            return [pad.side, pad.digit, pad.digit, pad.digit, pad.side]
        }
        let weights = [0.132, 0.117, 0.099, 0.321, 0.118, 0.213]
        let gap = safeSpacing(contentWidth: contentWidth, spacing: spacing, keyCount: weights.count)
        let available = max(0, contentWidth - gap * Double(weights.count - 1))
        let total = weights.reduce(0, +)
        return weights.map { available * $0 / total }
    }
}
