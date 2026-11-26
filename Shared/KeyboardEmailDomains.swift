import Foundation

/// Transient candidates for the verified host caret. No email text is persisted.
struct KeyboardEmailDomains {
    static let values = [
        "gmail.com", "outlook.com", "163.com", "qq.com",
        "icloud.com", "yahoo.com", "hotmail.com", "proton.me"
    ]

    struct Offer {
        let id = UUID()
        fileprivate let point: KeyboardInsertionPoint
    }

    private(set) var offer: Offer?
    private var dismissed: KeyboardInsertionPoint?

    mutating func refresh(at point: KeyboardInsertionPoint?, activeDocumentID: UUID?, canOffer: Bool) {
        if point != dismissed { dismissed = nil }
        guard canOffer, let point, point != dismissed, activeDocumentID == point.snapshot.documentID,
              Self.isEmailCaret(point) else {
            invalidate()
            return
        }
        if offer?.point != point { offer = Offer(point: point) }
    }

    mutating func invalidate() {
        if offer != nil { offer = nil }
    }

    mutating func dismiss(id: UUID) {
        guard let offer, offer.id == id else { return }
        dismissed = offer.point
        invalidate()
    }

    /// A stale tap must never claim an offer refreshed for another caret.
    mutating func claim(_ domain: String, id: UUID, at point: KeyboardInsertionPoint) -> Bool {
        guard Self.values.contains(domain), let offer, offer.id == id,
              point == offer.point, Self.isEmailCaret(point) else { return false }
        dismiss(id: id)
        return true
    }

    static func isEmailCaret(_ point: KeyboardInsertionPoint) -> Bool {
        guard point.canInsertWithoutReplacingSelection, let before = point.snapshot.before, before.last == "@",
              point.snapshot.after?.first.map({ isBoundary($0) && $0 != "." }) != false else { return false }

        // Inspect only the local part next to @. Separators admit a mid-sentence
        // address, but another @ in the same token cannot start a new offer.
        let prefix = before.dropLast()
        let name = prefix.reversed().prefix(65).prefix(while: isLocalCharacter)
        let boundary = prefix.dropLast(name.count).last
        guard name.count <= 64, boundary.map(isBoundary) != false, name.first != ".", name.last != ".",
              name.contains(where: isASCIILetterOrDigit) else { return false }
        return !zip(name, name.dropFirst()).contains { $0 == "." && $1 == "." }
    }

    private static func isBoundary(_ character: Character) -> Bool {
        character.isWhitespace || "()[]{}<>\"“”‘’:,;!?。，、：；！？（）【】《》".contains(character)
    }

    private static func isLocalCharacter(_ character: Character) -> Bool {
        isASCIILetterOrDigit(character) || "._%+-".contains(character)
    }

    private static func isASCIILetterOrDigit(_ character: Character) -> Bool {
        guard let code = character.asciiValue else { return false }
        return (48...57).contains(code) || (65...90).contains(code) || (97...122).contains(code)
    }
}
