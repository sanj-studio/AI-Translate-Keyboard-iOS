import Foundation

/// Pure geometry and keycap descriptors for the Sogou-aligned Chinese T9 9-key layout.
public enum KeyboardT9Layout {
    public struct KeySpec: Equatable, Sendable {
        public let digit: String
        public let letters: String
        public init(digit: String, letters: String) {
            self.digit = digit; self.letters = letters
        }
    }

    public static let idleLeftPunctuation = ["，", "。", "？", "！"]

    public static let centerRows: [[KeySpec]] = [
        [.init(digit: "1", letters: "@ / ."), .init(digit: "2", letters: "ABC"), .init(digit: "3", letters: "DEF")],
        [.init(digit: "4", letters: "GHI"), .init(digit: "5", letters: "JKL"), .init(digit: "6", letters: "MNO")],
        [.init(digit: "7", letters: "PQRS"), .init(digit: "8", letters: "TUV"), .init(digit: "9", letters: "WXYZ")]
    ]

    public static let composingSplitKey = KeySpec(digit: "’", letters: "分词")

    public static func columnWidths(contentWidth: Double) -> (side: Double, digit: Double) {
        KeyboardSymbolLayout.numberPadWidths(contentWidth: contentWidth)
    }

    /// Bottom row widths for: [符, 123, 空格, 中/英, 发送/确定].
    public static func footerWidths(contentWidth: Double) -> [Double] {
        guard contentWidth.isFinite, contentWidth > 0 else { return Array(repeating: 0, count: 5) }
        let weights = [0.15, 0.14, 0.36, 0.15, 0.20]
        return weights.map { contentWidth * $0 }
    }
}
