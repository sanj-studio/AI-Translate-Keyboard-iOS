import Foundation

enum KeyboardKeyGridMetrics {
    static let portraitHeight: Double = 304
    static let compactHeight: Double = 250
    static let compactThreshold: Double = 265
    static let horizontalInset: Double = 1
    static let rowCount = 4
    static let switcherWidth: Double = 44
    static let switcherLeadingInset: Double = 20

    static func switcherHeight(compact: Bool) -> Double { compact ? 32 : 44 }

    // Keep the portrait toolbar in its existing size when the extension also
    // has to provide the input-mode switcher.
    static func preferredHeight(compact: Bool, showsSwitcher: Bool) -> Double {
        if compact { return compactHeight }
        return showsSwitcher ? max(portraitHeight, compactThreshold + switcherHeight(compact: false)) : portraitHeight
    }

    static func rowHeight(keyArea: Double) -> Double { max(0, keyArea / Double(rowCount)) }

    // Gaps are visual only. Neighboring keys still own every point in the grid.
    static func faceHorizontalInset(cell: Double) -> Double { min(3.75, cell * 0.12) }
    static func faceVerticalInset(cell: Double, numericPadRow: Bool = false) -> Double {
        numericPadRow ? min(3.65, cell * 0.066) : min(5.8, cell * 0.103)
    }
    static let cornerRadius: Double = 7.5

    static func numericDigitInset(cell: Double) -> Double { min(3.1, faceHorizontalInset(cell: cell)) }
    static let modeLabelSize: Double = 16.8
    static let modeAlternateSize: Double = 11.6

    enum Glyph {
        case uppercase, lowercase, digit, punctuation, function, alternate, shift, delete, space

        func size(height: Double) -> Double {
            let (maximum, proportion): (Double, Double) = switch self {
            case .uppercase: (21.5, 0.48)
            case .lowercase: (22, 0.48)
            case .digit: (21, 0.47)
            case .punctuation: (22, 0.47)
            case .function: (16.5, 0.42)
            case .alternate: (9, 0.23)
            case .shift: (17.8, 0.42)
            case .delete: (19, 0.42)
            case .space: (17, 0.42)
            }
            return min(maximum, height * proportion)
        }

        var horizontalScale: Double { self == .delete ? 1.06 : 1 }
        var verticalScale: Double { self == .delete ? 0.93 : 1 }
    }

    static func modeLabelScale(width: Double, height: Double) -> Double { min(1, width / 44, height / 38) }
}

struct KeyboardKeyHorizontalInsets {
    let leading: Double
    let trailing: Double

    var centerOffset: Double { (leading - trailing) / 2 }
}

/// Alphabetic rows use ten equal columns. The outer keys in the third row
/// retain a one-and-a-half-column hit area; their faces sit toward the edges.
struct KeyboardLetterKeyLayout {
    static let horizontalPadding: Double = 4
    static let portraitHeight = KeyboardKeyGridMetrics.portraitHeight

    let contentWidth: Double
    var letter: Double { contentWidth / 10 }
    var middleInset: Double { letter / 2 }
    var modifier: Double { letter * 1.5 }
    func modifierFaceInsets(onLeadingEdge: Bool) -> KeyboardKeyHorizontalInsets {
        let outer = min(3, letter * 0.095)
        let inner = modifier - outer - letter * 1.18
        return onLeadingEdge ? .init(leading: outer, trailing: inner)
                             : .init(leading: inner, trailing: outer)
    }
    var symbol: Double { contentWidth * 0.132 }
    var number: Double { contentWidth * 0.117 }
    var punctuation: Double { max(min(36, contentWidth * 0.14), contentWidth * 0.099) }
    var language: Double { contentWidth * 0.118 }
    var enter: Double { contentWidth * 0.213 }
    var space: Double { max(0, contentWidth - symbol - number - punctuation - language - enter) }

    static func candidateHeight(compact: Bool) -> Double { compact ? 28 : 32 }
}

enum KeyboardLetterRows {
    static let letters = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    private static let chineseAlternates = ["1234567890", "~/:;()@“”", "-_#？！，。"]
    private static let englishAlternates = ["1234567890", "~/:;()@\"'", "-_#?!,*"]

    static func alternate(row: Int, column: Int, english: Bool) -> String {
        let row = (english ? englishAlternates : chineseAlternates)[row]
        return String(row[row.index(row.startIndex, offsetBy: column)])
    }

    static func punctuation(english: Bool) -> (primary: String, alternate: String) {
        english ? (".", ",") : ("，", "。")
    }

    static func primary(_ letter: String, shift: Bool) -> String {
        shift ? letter.uppercased() : letter
    }
}

struct EnglishKeyboardShift {
    enum State: Equatable { case off, once, locked }

    private(set) var state: State = .off
    private var lastTap: TimeInterval?

    var usesUppercase: Bool { state != .off }

    mutating func enterEnglish() {
        state = .once
        lastTap = nil
    }

    mutating func tap(at time: TimeInterval) {
        if state == .locked {
            self = .init()
        } else if let lastTap, (0...0.32).contains(time - lastTap) {
            state = .locked
            breakTapSequence()
        } else {
            state = state == .off ? .once : .off
            lastTap = time
        }
    }

    mutating func didEnterLetter() {
        if state == .once { state = .off }
        breakTapSequence()
    }

    mutating func breakTapSequence() { lastTap = nil }
}
