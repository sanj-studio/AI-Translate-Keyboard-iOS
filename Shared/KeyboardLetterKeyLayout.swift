import Foundation

enum KeyboardKeyGridMetrics {
    static let portraitHeight: Double = 304
    static let compactHeight: Double = 250
    static let compactThreshold: Double = 265
    /// Upper bound for the inner keyboard panel (toolbar + candidate strip + 4 key rows).
    /// Protects against transient OS container expansion (such as UIPasteboard alerts)
    /// while preserving all standard portrait heights up to 312pt.
    static let maxPanelHeight: Double = 312
    /// Upper bound for a single key row height: (312 - (36 + 32 + 2 + 8)) / 4 = 58.5pt.
    static let maxRowHeight: Double = 58.5
    static let horizontalInset: Double = 1
    static let rowCount = 4
    static let switcherWidth: Double = 44
    static let switcherLeadingInset: Double = 20

    struct PanelVerticalLayout: Equatable, Sendable {
        let panelHeight: Double
        let compact: Bool
        let toolbarHeight: Double
        let candidateHeight: Double
        let sectionGap: Double
        let verticalPadding: Double
        let keyAreaHeight: Double
        let rowHeight: Double
    }

    static func switcherHeight(compact: Bool) -> Double { compact ? 32 : 44 }

    // Keep the portrait toolbar in its existing size when the extension also
    // has to provide the input-mode switcher.
    static func preferredHeight(compact: Bool, showsSwitcher: Bool) -> Double {
        if compact { return compactHeight }
        return showsSwitcher ? max(portraitHeight, compactThreshold + switcherHeight(compact: false)) : portraitHeight
    }

    static func maxOuterHeight(compact: Bool, showsSwitcher: Bool) -> Double {
        preferredHeight(compact: compact, showsSwitcher: showsSwitcher)
    }

    static func maxPanelHeight(compact: Bool, showsSwitcher: Bool) -> Double {
        let switcher = showsSwitcher ? switcherHeight(compact: compact) : 0
        return min(maxPanelHeight, max(0, preferredHeight(compact: compact, showsSwitcher: showsSwitcher) - switcher))
    }

    static func clampedPanelHeight(_ proposedHeight: Double) -> Double {
        guard proposedHeight.isFinite else { return portraitHeight }
        return min(max(0, proposedHeight), maxPanelHeight)
    }

    static func rowHeight(keyArea: Double) -> Double {
        guard keyArea.isFinite else { return 0 }
        return min(max(0, keyArea / Double(rowCount)), maxRowHeight)
    }

    static func panelVerticalLayout(containerHeight: Double) -> PanelVerticalLayout {
        let panelHeight = clampedPanelHeight(containerHeight)
        let compact = panelHeight < compactThreshold
        let toolbarHeight: Double = compact ? 28 : 36
        let candidateHeight = KeyboardLetterKeyLayout.candidateHeight(compact: compact)
        let sectionGap: Double = 2
        let verticalPadding: Double = compact ? 2 : 4
        let reserved = toolbarHeight + candidateHeight + sectionGap + verticalPadding * 2
        let keyAreaHeight = max(0, panelHeight - reserved)
        let rowHeight = rowHeight(keyArea: keyAreaHeight)
        return PanelVerticalLayout(
            panelHeight: panelHeight,
            compact: compact,
            toolbarHeight: toolbarHeight,
            candidateHeight: candidateHeight,
            sectionGap: sectionGap,
            verticalPadding: verticalPadding,
            keyAreaHeight: keyAreaHeight,
            rowHeight: rowHeight
        )
    }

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

struct KeyboardLetterKeyLayout {
    static let horizontalPadding: Double = 4
    static let portraitHeight = KeyboardKeyGridMetrics.portraitHeight
    private static let edgeKeyReduction: Double = 7
    private static let minimumEdgeHitWidth: Double = 44
    private static let letterFaceGain: Double = 2

    let contentWidth: Double
    // The symbol grid also uses these original column and face proportions.
    var letter: Double { contentWidth / 10 }
    var middleInset: Double { letter / 2 }
    var modifier: Double { letter * 1.5 }
    func modifierFaceInsets(onLeadingEdge: Bool) -> KeyboardKeyHorizontalInsets {
        let outer = min(3, letter * 0.095)
        let inner = modifier - outer - letter * 1.18
        return onLeadingEdge ? .init(leading: outer, trailing: inner)
                             : .init(leading: inner, trailing: outer)
    }

    var letterRowModifierWidth: Double {
        min(modifier, max(Self.minimumEdgeHitWidth, modifier - Self.edgeKeyReduction))
    }
    var centeredLetterRowInset: Double { (contentWidth - 9 * letterWidth(row: 1)) / 2 }

    func letterWidth(row: Int) -> Double {
        switch row {
        case 1: letter + min(Self.letterFaceGain / 2, letter / 9)
        case 2: (contentWidth - 2 * letterRowModifierWidth) / 7
        default: letter
        }
    }

    func letterFaceInsets(row: Int) -> KeyboardKeyHorizontalInsets? {
        // Ten cells already span row one. Enlarge its caps inside the existing
        // hit areas. Row two can also expand into its symmetric outer margins.
        guard row < 2 else { return nil }
        let originalFace = letter - 2 * KeyboardKeyGridMetrics.faceHorizontalInset(cell: letter)
        let inset = max(0, (letterWidth(row: row) - originalFace - Self.letterFaceGain) / 2)
        return .init(leading: inset, trailing: inset)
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
