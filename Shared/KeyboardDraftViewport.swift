#if canImport(UIKit) && canImport(SwiftUI)
import UIKit
import SwiftUI
import CoreText

/// A single-line, fixed-size viewport. It never becomes a text responder, opens
/// another keyboard, reads a host proxy, or changes the source string for display.
struct KeyboardDraftViewport: UIViewRepresentable {
    let display: KeyboardDraftDisplay
    let identifier: String
    let editable: Bool
    let compositionColor: UIColor
    let selectCursor: (Int) -> Void

    func makeUIView(context: Context) -> DraftCaretScrollView { DraftCaretScrollView() }
    func updateUIView(_ view: DraftCaretScrollView, context: Context) {
        view.onSelect = editable ? selectCursor : nil
        view.showsCaret = editable || display.compositionRange.length > 0
        view.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
        view.compositionColor = compositionColor
        view.accessibilityIdentifier = identifier
        view.update(display)
    }
}

@MainActor final class DraftCaretScrollView: UIScrollView {
    private let canvas = DraftCaretCanvas()
    private let caret = CALayer()
    private var display = KeyboardDraftDisplay(composition: "")
    private var pendingFollow = true
    private var lastSize = CGSize.zero
    var onSelect: ((Int) -> Void)?
    var showsCaret = true {
        didSet { if oldValue != showsCaret { updateCaretBlink() } }
    }
    var compositionColor: UIColor = .systemBlue {
        didSet { canvas.compositionColor = compositionColor; canvas.update(display) }
    }
    private(set) var caretRect = CGRect.zero
    private let inset: CGFloat = 3

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsHorizontalScrollIndicator = false; showsVerticalScrollIndicator = false
        alwaysBounceVertical = false; alwaysBounceHorizontal = false
        contentInsetAdjustmentBehavior = .never
        clipsToBounds = true; backgroundColor = .clear
        isAccessibilityElement = true; accessibilityTraits = .staticText
        addSubview(canvas)
        canvas.layer.addSublayer(caret)
        let tap = UITapGestureRecognizer(target: self, action: #selector(selectAtTap(_:)))
        addGestureRecognizer(tap)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var canBecomeFirstResponder: Bool { false }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateCaretBlink()
    }

    func update(_ value: KeyboardDraftDisplay) {
        guard value != display || canvas.line == nil else { return }
        display = value; canvas.update(value); pendingFollow = true
        accessibilityLabel = value.text
        setNeedsLayout()
        updateCaretBlink()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let textWidth = canvas.textWidth
        let size = CGSize(width: max(bounds.width, textWidth + inset * 2 + 2), height: bounds.height)
        if contentSize != size { contentSize = size }
        canvas.frame = CGRect(origin: .zero, size: size)
        caretRect = CGRect(x: inset + canvas.caretX, y: max(0, (bounds.height - 16) / 2), width: 1.25, height: min(16, bounds.height))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        caret.frame = caretRect
        caret.backgroundColor = tintColor.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
        canvas.setNeedsDisplay()
        if (pendingFollow || lastSize != bounds.size), bounds.width > 0, !isDragging {
            let lower = max(0, caretRect.maxX + inset - bounds.width)
            let upper = max(0, caretRect.minX - inset)
            let maximum = max(0, contentSize.width - bounds.width)
            let x = min(maximum, max(lower, min(contentOffset.x, upper)))
            if abs(contentOffset.x - x) > 0.1 { setContentOffset(CGPoint(x: x, y: 0), animated: false) }
            pendingFollow = false
        }
        lastSize = bounds.size
        updateAccessibilityValue()
    }
    private func updateCaretBlink() {
        let active = showsCaret && window != nil
        caret.isHidden = !active
        caret.removeAnimation(forKey: "caret.blink")
        guard active else { return }
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 0, 1]
        blink.keyTimes = [0, 0.5, 1]
        blink.calculationMode = .discrete
        blink.duration = 1.06
        blink.repeatCount = .infinity
        caret.add(blink, forKey: "caret.blink")
    }
    private func updateAccessibilityValue() {
        let visible = caretRect.minX >= contentOffset.x - 0.5 && caretRect.maxX <= contentOffset.x + bounds.width + 0.5
        accessibilityValue = "cursorUTF16=\(display.caretUTF16);lengthUTF16=\((display.text as NSString).length);caretVisible=\(visible ? 1 : 0)"
    }
    @objc private func selectAtTap(_ tap: UITapGestureRecognizer) {
        guard let onSelect, let line = canvas.line else { return }
        let location = tap.location(in: canvas)
        let index = CTLineGetStringIndexForPosition(line, CGPoint(x: location.x - inset, y: 0))
        let offset = index == kCFNotFound ? (location.x < inset ? 0 : (display.text as NSString).length) : index
        onSelect(KeyboardDraftCursor.boundary(offset, in: display.text))
    }
}

@MainActor private final class DraftCaretCanvas: UIView {
    private(set) var line: CTLine?
    private(set) var textWidth: CGFloat = 0
    private(set) var caretX: CGFloat = 0
    var compositionColor: UIColor = .systemBlue
    private let font = UIFont.systemFont(ofSize: 13)
    private let inset: CGFloat = 3
    private var display = KeyboardDraftDisplay(composition: "")

    override init(frame: CGRect) { super.init(frame: frame); isOpaque = false; isAccessibilityElement = false }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func update(_ display: KeyboardDraftDisplay) {
        self.display = display
        // One UTF-16 code unit replaces each CR/LF only for drawing. The source,
        // caret offsets, persisted draft and model request remain unmodified.
        let visible = display.text.replacingOccurrences(of: "\r", with: "↵").replacingOccurrences(of: "\n", with: "↵")
        let value = NSMutableAttributedString(string: visible, attributes: [.font: font, .foregroundColor: UIColor.label.resolvedColor(with: traitCollection)])
        if display.compositionRange.length > 0, NSMaxRange(display.compositionRange) <= value.length {
            value.addAttribute(.foregroundColor, value: compositionColor.resolvedColor(with: traitCollection), range: display.compositionRange)
        }
        let line = CTLineCreateWithAttributedString(value as CFAttributedString)
        self.line = line; textWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        caretX = CTLineGetOffsetForStringIndex(line, display.caretUTF16, nil)
        setNeedsDisplay()
    }
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        update(display)
    }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let line else { return }
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: inset, y: (bounds.height - font.lineHeight) / 2 + font.ascender)
        context.scaleBy(x: 1, y: -1)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
#endif
