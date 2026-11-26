import Foundation

/// Routes input events, not text storage. The AI draft and the host's unfinished
/// phonetic composition remain separate owners; changing state never erases either.
public enum KeyboardInteractionState: String, Codable, CaseIterable, Sendable {
    case aiComposing = "AI_COMPOSING"
    case translating = "TRANSLATING"
    case translationPreview = "TRANSLATION_PREVIEW"
    case hostEditing = "HOST_EDITING"
}

public struct KeyboardInteraction: Equatable, Sendable {
    public private(set) var state: KeyboardInteractionState

    public init(state: KeyboardInteractionState = .aiComposing) { self.state = state }

    public mutating func beginTranslation() throws {
        guard state == .aiComposing else { throw Self.invalidTransition }
        state = .translating
    }

    public mutating func showPreview() throws {
        guard state == .translating else { throw Self.invalidTransition }
        state = .translationPreview
    }

    /// A late failure from a cancelled request cannot pull host editing back into AI.
    public mutating func translationFailed() {
        if state == .translating { state = .aiComposing }
    }

    public mutating func cancelTranslation() {
        if state == .translating || state == .translationPreview { state = .aiComposing }
    }

    /// The caller must have verified the sole proxy insertion and durable draft
    /// cleanup first. An unverified insertion must never call this transition.
    /// The next keys belong to a new AI draft; host editing remains an explicit
    /// user choice through enterHostEditing(), never an insertion side effect.
    public mutating func insertionSucceeded() throws {
        guard state == .translationPreview else { throw Self.invalidTransition }
        state = .aiComposing
    }

    public mutating func beginAIComposition(hasPendingHostComposition: Bool = false) throws {
        guard state == .aiComposing || state == .hostEditing else { throw Self.invalidTransition }
        guard !hasPendingHostComposition else {
            throw TranslationFailure.unavailable("请先确认或取消当前拼音，再进入 翻译输入；未确认拼音仍保留。")
        }
        state = .aiComposing
    }

    /// Explicit user choice only. The coordinator keeps pending AI phonetics
    /// with the translation draft when switching the active editor.
    public mutating func enterHostEditing(hasUnconfirmedAIComposition _: Bool = false) throws {
        guard state == .aiComposing || state == .hostEditing else { throw Self.invalidTransition }
        state = .hostEditing
    }

    private static var invalidTransition: TranslationFailure {
        .unavailable("当前操作尚未完成，请先返回编辑或核对插入；原文仍保留。")
    }
}

/// An ephemeral binding for *uncommitted* host-editing pinyin. It deliberately is
/// not Codable: host context must not enter persisted keyboard drafts or logs.
/// Context is a cursor fingerprint only, never proof that the whole field is read.
public struct HostEditingAnchor: Equatable, Sendable {
    public private(set) var point: KeyboardInsertionPoint
    public private(set) var invalidated = false

    public init(point: KeyboardInsertionPoint) throws {
        guard point.canInsertWithoutReplacingSelection else { throw Self.unavailablePoint }
        self.point = point
    }

    /// Call for every external host/selection callback and disappearance. Returning
    /// to identical text does not silently restore permission to commit an old word.
    public mutating func invalidate() { invalidated = true }

    public func decision(at current: KeyboardInsertionPoint) -> ReplacementDecision {
        guard current.snapshot.documentID == point.snapshot.documentID else {
            return .blocked("输入框已改变；未确认拼音仍保留，请回到原输入框后确认位置。")
        }
        guard !invalidated else {
            return .blocked("输入位置已改变；请先明确确认当前光标，拼音仍保留。")
        }
        guard current.canInsertWithoutReplacingSelection else {
            return .blocked("当前有选区或上下文不可确认；不会覆盖宿主文字，拼音仍保留。")
        }
        guard current == point else {
            return .blocked("宿主文字、选区或光标已改变；请先确认位置，拼音仍保留。")
        }
        return .allowed
    }

    /// Explicit reconfirmation only; never use from refresh or automatic polling.
    /// A new input field cannot inherit an unfinished word from the previous field.
    public mutating func rebind(to current: KeyboardInsertionPoint) throws {
        guard current.snapshot.documentID == point.snapshot.documentID else {
            throw TranslationFailure.unavailable("请回到原输入框；不能将旧拼音提交到另一个输入框。")
        }
        guard current.canInsertWithoutReplacingSelection else { throw Self.unavailablePoint }
        point = current; invalidated = false
    }

    private static var unavailablePoint: TranslationFailure {
        .unavailable("请取消宿主选区并放置可确认的光标；原文字和拼音均未修改。")
    }
}
