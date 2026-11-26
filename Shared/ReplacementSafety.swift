import Foundation

/// Context is a bounded window, not evidence of the complete input field.
public struct TextSnapshot: Codable, Equatable, Sendable {
    public let documentID: UUID?
    public let before: String?
    public let selected: String?
    public let after: String?
    public init(documentID: UUID?, before: String?, selected: String?, after: String?) {
        self.documentID = documentID; self.before = before; self.selected = selected; self.after = after
    }
    public var source: String {
        if let selected, !selected.isEmpty { return selected }
        return (before ?? "") + (after ?? "")
    }
    public var hasSelection: Bool { !(selected ?? "").isEmpty }
}

public enum ReplacementDecision: Equatable, Sendable {
    case allowed
    case blocked(String)
    public var reason: String? { if case .blocked(let reason) = self { return reason }; return nil }
}

public enum ReplacementSafety {
    /// Only one insertText is permitted. Never crawl context or use a deleteBackward loop.
    public static func evaluate(request: TranslationRequest, result: TranslationResult?, current: TextSnapshot,
                                invalidated: Bool = false, now: Date = Date()) -> ReplacementDecision {
        do { try request.validate(now: now) } catch { return .blocked(error.localizedDescription) }
        guard let result, result.requestID == request.id else { return .blocked("尚无当前请求的译文。") }
        guard result.completedAt >= request.createdAt, result.completedAt <= now.addingTimeInterval(30),
              !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .blocked("译文无效。请重新翻译。") }
        guard let original = request.capture, original.hasSelection else {
            return .blocked("当前仅有可读上下文，无法证明输入框全文。请选中待翻译原文，再读取并翻译。")
        }
        guard !invalidated else { return .blocked("读取后光标、选区或文字已改变。请重新读取并翻译。") }
        guard let documentID = original.documentID, documentID == current.documentID else {
            return .blocked("输入框身份无法确认或已改变。原文未修改。")
        }
        guard original == current, current.selected == request.source else { return .blocked("原文或选区已改变。原文未修改。") }
        // UIKit returns nil context at a fully selected boundary (verified on iOS 26.3).
        // The explicit, unchanged selectedText is the replacement range; context never proves full-field coverage.
        return .allowed
    }
}
