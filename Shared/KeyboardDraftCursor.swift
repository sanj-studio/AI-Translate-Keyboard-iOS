import Foundation

/// Offsets belong only to the keyboard-owned draft. Host selection/context is
/// never imported. Every edit lands on an extended grapheme boundary.
public enum KeyboardDraftCursor {
    public static func boundary(_ offset: Int, in text: String, forward: Bool = false) -> Int {
        let length = (text as NSString).length
        let bounded = min(max(0, offset), length)
        guard bounded > 0, bounded < length else { return bounded }
        let range = (text as NSString).rangeOfComposedCharacterSequence(at: bounded)
        if range.location == bounded { return bounded }
        return forward ? NSMaxRange(range) : range.location
    }
}

public struct KeyboardDraftDisplay: Equatable, Sendable {
    public let text: String
    public let caretUTF16: Int
    public let compositionRange: NSRange
    public init(draft: KeyboardDraftBuffer, compositionOverride: String? = nil) {
        let offset = draft.insertionOffsetUTF16
        let source = draft.committedText as NSString
        let shownComposition = compositionOverride ?? draft.composition
        text = source.substring(to: offset) + shownComposition + source.substring(from: offset)
        compositionRange = NSRange(location: offset, length: (shownComposition as NSString).length)
        caretUTF16 = offset + compositionRange.length
    }
    public init(composition: String) {
        text = composition; caretUTF16 = (composition as NSString).length
        compositionRange = NSRange(location: 0, length: caretUTF16)
    }
}
