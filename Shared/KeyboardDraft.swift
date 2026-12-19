import Foundation

/// Keyboard-owned text, never a copy of the host input field. Keep composition separate
/// so an unconfirmed phonetic sequence cannot silently become a translation request.
public struct KeyboardDraftBuffer: Codable, Equatable, Sendable {
    public private(set) var committedText: String
    public private(set) var composition: String
    public private(set) var revision: UUID
    // Optional keeps all pre-V0.8.4 envelopes decodable. nil means the end.
    public private(set) var cursorUTF16: Int? = nil
    /// Persist before invoking insertText. A recovered fence requires explicit review;
    /// an extension crash must not turn an uncertain insertion into an automatic retry.
    public private(set) var insertionFence: UUID?

    public init(committedText: String = "", composition: String = "") {
        self.committedText = committedText; self.composition = composition
        revision = UUID(); insertionFence = nil
    }
    public var hasUnconfirmedComposition: Bool { !composition.isEmpty }
    public var hasUnverifiedInsertion: Bool { insertionFence != nil }
    public var insertionOffsetUTF16: Int {
        KeyboardDraftCursor.boundary(cursorUTF16 ?? (committedText as NSString).length, in: committedText)
    }
    public var committedPrefix: String { (committedText as NSString).substring(to: insertionOffsetUTF16) }

    public mutating func moveCursor(toUTF16 offset: Int) throws {
        guard composition.isEmpty, insertionFence == nil else { throw Self.compositionFailure }
        let next = KeyboardDraftCursor.boundary(offset, in: committedText)
        guard next != insertionOffsetUTF16 else { return }
        cursorUTF16 = next; revision = UUID()
    }
    public mutating func insertCommitted(_ text: String) throws {
        guard composition.isEmpty else { throw Self.compositionFailure }
        try insertAtCursor(text)
    }
    /// The visible Emoji panel inserts at the committed cursor and leaves
    /// unresolved pinyin pending for the next candidate selection.
    mutating func insertEmoji(_ emoji: String) throws { try insertAtCursor(emoji) }

    private mutating func insertAtCursor(_ text: String) throws {
        guard insertionFence == nil else { throw TranslationFailure.wrongRequest }
        guard committedText.count + text.count <= TranslationRequest.maxCharacters else { throw TranslationFailure.tooLong }
        guard !text.isEmpty else { return }
        let offset = insertionOffsetUTF16
        committedText = (committedText as NSString).replacingCharacters(in: NSRange(location: offset, length: 0), with: text)
        cursorUTF16 = KeyboardDraftCursor.boundary(offset + (text as NSString).length, in: committedText, forward: true)
        revision = UUID()
    }

    mutating func replaceEnglishWord(_ expected: EnglishWord, with text: String) throws {
        guard composition.isEmpty, insertionFence == nil,
              EnglishWord.around(insertionOffsetUTF16, in: committedText) == expected else {
            throw TranslationFailure.wrongRequest
        }
        let updated = (committedText as NSString).replacingCharacters(in: expected.range, with: text)
        guard updated.count <= TranslationRequest.maxCharacters else { throw TranslationFailure.tooLong }
        committedText = updated
        cursorUTF16 = KeyboardDraftCursor.boundary(expected.range.location + text.utf16.count, in: updated, forward: true)
        revision = UUID()
    }

    public mutating func appendCommitted(_ text: String) throws {
        guard composition.isEmpty else { throw Self.compositionFailure }
        guard committedText.count + text.count <= TranslationRequest.maxCharacters else { throw TranslationFailure.tooLong }
        guard !text.isEmpty else { return }
        committedText += text; cursorUTF16 = nil; revision = UUID()
    }
    public mutating func replaceCommittedText(_ text: String) throws {
        guard text.count <= TranslationRequest.maxCharacters else { throw TranslationFailure.tooLong }
        guard text != committedText else { return }
        committedText = text; cursorUTF16 = nil; revision = UUID()
    }
    /// forceRevision covers choosing a different partially fixed IME candidate while the
    /// raw pinyin string stays the same. The engine, not this buffer, owns IME decoding.
    public mutating func setComposition(_ text: String, forceRevision: Bool = false) throws {
        guard text.count <= 512 else { throw TranslationFailure.unavailable("拼音组合过长，请先选择候选词。") }
        guard text != composition || forceRevision else { return }
        composition = text; revision = UUID()
    }
    public mutating func commitCandidate(_ text: String, remainingComposition: String = "") throws {
        guard !composition.isEmpty else { throw TranslationFailure.unavailable("该候选词已处理，请继续输入。") }
        guard !text.isEmpty else { throw TranslationFailure.emptyInput }
        guard committedText.count + text.count <= TranslationRequest.maxCharacters else { throw TranslationFailure.tooLong }
        guard remainingComposition.count <= 512 else { throw Self.compositionFailure }
        try insertAtCursor(text); composition = remainingComposition
    }
    public mutating func deleteBackward() {
        if !composition.isEmpty { composition.removeLast(); revision = UUID() }
        else if insertionOffsetUTF16 > 0, insertionFence == nil {
            let range = (committedText as NSString).rangeOfComposedCharacterSequence(at: insertionOffsetUTF16 - 1)
            committedText = (committedText as NSString).replacingCharacters(in: range, with: "")
            cursorUTF16 = range.location; revision = UUID()
        }
    }
    public mutating func clear() {
        committedText = ""; composition = ""; cursorUTF16 = nil; insertionFence = nil; revision = UUID()
    }
    public func translationSource() throws -> String {
        guard insertionFence == nil else { throw TranslationFailure.unavailable("上次已尝试插入，请先检查聊天输入框；草稿仍保留。") }
        guard composition.isEmpty else { throw Self.compositionFailure }
        guard !committedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationFailure.emptyInput }
        guard committedText.count <= TranslationRequest.maxCharacters else { throw TranslationFailure.tooLong }
        return committedText
    }
    /// Explicit user acknowledgement only; never call this from polling or viewDidAppear.
    public mutating func acknowledgeUnverifiedInsertion(keepDraft: Bool) {
        guard insertionFence != nil else { return }
        if !keepDraft { committedText = ""; composition = ""; cursorUTF16 = nil }
        insertionFence = nil; revision = UUID()
    }
    fileprivate mutating func reserve(_ id: UUID) throws {
        guard insertionFence == nil else { throw TranslationFailure.wrongRequest }
        insertionFence = id
    }
    fileprivate mutating func releaseBeforeInvocation(_ id: UUID) {
        if insertionFence == id { insertionFence = nil }
    }
    fileprivate mutating func clearVerified(_ id: UUID, revision expected: UUID) -> Bool {
        guard insertionFence == id, revision == expected else { return false }
        clear(); return true
    }
    private static var compositionFailure: TranslationFailure {
        .unavailable("拼音尚未确认，请先选择中文候选词；草稿未改变。")
    }
}

/// Bounded context establishes a cursor binding, not full-field access. No host content
/// enters the model request. hasText distinguishes a real empty field from hidden context.
public struct KeyboardInsertionPoint: Codable, Equatable, Sendable {
    public let snapshot: TextSnapshot
    public let hasText: Bool
    public init(snapshot: TextSnapshot, hasText: Bool) { self.snapshot = snapshot; self.hasText = hasText }
    public var canInsertWithoutReplacingSelection: Bool {
        guard snapshot.documentID != nil, !snapshot.hasSelection else { return false }
        return !hasText || !(snapshot.before ?? "").isEmpty || !(snapshot.after ?? "").isEmpty
    }
    /// True when UIKit identifies the active document and reports no selection,
    /// yet temporarily omits both surrounding context windows even though the
    /// field contains text (for example after an app switch or at custom chat
    /// editor boundaries).
    public var hasOpaqueNonEmptyContext: Bool {
        snapshot.documentID != nil && !snapshot.hasSelection && hasText &&
            (snapshot.before ?? "").isEmpty && (snapshot.after ?? "").isEmpty
    }
}

public enum KeyboardDraftTranslationPhase: String, Codable, Sendable {
    case waiting, preview, cancelled, reserved, invoked, inserted, unverified
}

/// One independently translated draft. The host binding is invalidated by ANY host
/// callback or disappearance; moving away and back never silently restores permission.
public struct KeyboardDraftTranslation: Codable, Equatable, Sendable {
    public let request: TranslationRequest
    public let draftRevision: UUID
    public private(set) var point: KeyboardInsertionPoint
    public private(set) var result: TranslationResult?
    public private(set) var phase: KeyboardDraftTranslationPhase = .waiting
    public private(set) var hostInvalidated = false
    public private(set) var configurationInvalidated = false

    public init(draft: KeyboardDraftBuffer, settings: TranslationSettings, point: KeyboardInsertionPoint, now: Date = Date()) throws {
        request = try TranslationRequest(source: draft.translationSource(), settings: settings, now: now)
        draftRevision = draft.revision; self.point = point
    }
    /// Recover only the keyboard-owned request/result. Never reuse serialized
    /// host context or insertion permission; the person must rebind the cursor.
    public init(restoring saved: SavedKeyboardPreview, draft: KeyboardDraftBuffer,
                settings: TranslationSettings, point: KeyboardInsertionPoint, now: Date = Date()) throws {
        try saved.validate(now: now)
        let fresh = try settings.validated()
        guard saved.documentID == point.snapshot.documentID,
              saved.draftRevision == draft.revision,
              try draft.translationSource() == saved.request.source,
              saved.request.settings.source == fresh.source,
              saved.request.settings.target == fresh.target,
              saved.request.settings.tone == fresh.tone,
              saved.request.settings.selectedProvider == fresh.selectedProvider,
              saved.request.settings.providerConfiguration.modelID == fresh.providerConfiguration.modelID,
              saved.request.settings.fastMode == fresh.fastMode else { throw TranslationFailure.wrongRequest }
        let preview = try Self.preparePreview(saved.result, for: saved.request)
        request = saved.request; draftRevision = saved.draftRevision; self.point = point
        result = preview; phase = .preview; hostInvalidated = true
    }
    public mutating func receive(_ result: TranslationResult, now: Date = Date()) throws {
        guard phase == .waiting, result.requestID == request.id else { throw TranslationFailure.wrongRequest }
        try request.validate(now: now)
        guard result.completedAt >= request.createdAt, result.completedAt <= now.addingTimeInterval(30) else { throw TranslationFailure.expired }
        self.result = try Self.preparePreview(result, for: request); phase = .preview
    }
    public mutating func invalidateHost() { hostInvalidated = true }
    public mutating func invalidateConfiguration() { configurationInvalidated = true }
    public mutating func cancel() { phase = .cancelled; result = nil }

    /// User must explicitly confirm the cursor after returning to the original field.
    /// A different field or app cannot inherit an old draft's insertion permission.
    public mutating func rebind(to current: KeyboardInsertionPoint) throws {
        guard phase == .preview, !configurationInvalidated else { throw TranslationFailure.wrongRequest }
        guard let documentID = point.snapshot.documentID, current.snapshot.documentID == documentID else {
            throw TranslationFailure.unavailable("请回到发起翻译的原输入框，再确认插入位置；草稿和译文仍保留。")
        }
        guard current.canInsertWithoutReplacingSelection else {
            throw TranslationFailure.unavailable("请取消输入框选区并放置光标；不能覆盖已有文字。")
        }
        point = current; hostInvalidated = false
    }
    public func decision(draft: KeyboardDraftBuffer, settings: TranslationSettings, point current: KeyboardInsertionPoint,
                         now: Date = Date()) -> ReplacementDecision {
        guard phase == .preview, draft.insertionFence == nil else { return .blocked("本次请求尚不可插入，或已处理；请检查输入框。") }
        return commonDecision(draft: draft, settings: settings, point: current, now: now)
    }
    /// After this succeeds, persist the changed buffer BEFORE invoking the proxy.
    /// Then re-read the proxy and call reservedDecision immediately before insertText.
    public mutating func reserveInsertion(draft: inout KeyboardDraftBuffer, settings: TranslationSettings,
                                          point current: KeyboardInsertionPoint, now: Date = Date()) throws -> String {
        let evaluated = decision(draft: draft, settings: settings, point: current, now: now)
        guard evaluated == .allowed, let result else { throw TranslationFailure.unavailable(evaluated.reason ?? "无法插入。") }
        try draft.reserve(request.id); phase = .reserved
        return result.text
    }
    public func reservedDecision(draft: KeyboardDraftBuffer, settings: TranslationSettings, point current: KeyboardInsertionPoint,
                                 now: Date = Date()) -> ReplacementDecision {
        guard phase == .reserved, draft.insertionFence == request.id else { return .blocked("插入请求已失效。") }
        return commonDecision(draft: draft, settings: settings, point: current, now: now)
    }
    /// The last step before the sole proxy call. Once entered, even an exception or
    /// missing readback must retain the consumed fence rather than enabling a retry.
    public mutating func markProxyInvocation(draft: KeyboardDraftBuffer, settings: TranslationSettings,
                                            point current: KeyboardInsertionPoint, now: Date = Date()) throws {
        let evaluated = reservedDecision(draft: draft, settings: settings, point: current, now: now)
        guard evaluated == .allowed else { throw TranslationFailure.unavailable(evaluated.reason ?? "无法插入。") }
        phase = .invoked
    }
    /// Only when insertText has NOT been invoked. A void proxy call that cannot be
    /// verified must use finishInsertion instead, never this safe-to-retry path.
    public mutating func abortBeforeInsertion(draft: inout KeyboardDraftBuffer) {
        guard phase == .reserved else { return }
        draft.releaseBeforeInvocation(request.id); phase = .preview
    }
    @discardableResult public mutating func finishInsertion(draft: inout KeyboardDraftBuffer, after: KeyboardInsertionPoint) throws -> Bool {
        guard phase == .invoked, draft.insertionFence == request.id, let result,
              result.requestID == request.id else { throw TranslationFailure.wrongRequest }
        try Self.validateInsertionText(result.text, original: request.source)
        let verified = Self.verifiesInsertion(text: result.text, from: point, after: after)
        if verified, draft.clearVerified(request.id, revision: draftRevision) { phase = .inserted; return true }
        // Keep both the original draft and the consumed fence if the API cannot prove
        // the result. Repeating insertText here could duplicate a successful insertion.
        phase = .unverified; return false
    }
    private func commonDecision(draft: KeyboardDraftBuffer, settings: TranslationSettings,
                                point current: KeyboardInsertionPoint, now: Date) -> ReplacementDecision {
        do { try request.validate(now: now) } catch { return .blocked(error.localizedDescription) }
        guard let result, result.requestID == request.id,
              result.completedAt >= request.createdAt, result.completedAt <= now.addingTimeInterval(30) else {
            return .blocked("尚无当前请求的完整译文。")
        }
        do { try Self.validateInsertionText(result.text, original: request.source) }
        catch { return .blocked(error.localizedDescription) }
        guard !configurationInvalidated,
              request.settings.source == settings.source, request.settings.target == settings.target,
              request.settings.tone == settings.tone,
              request.settings.selectedProvider == settings.selectedProvider,
              request.settings.providerConfiguration.modelID == settings.providerConfiguration.modelID,
              request.settings.fastMode == settings.fastMode else { return .blocked("语言、语气或翻译服务已改变，请重新翻译；草稿未改变。") }
        guard draft.revision == draftRevision, draft.composition.isEmpty, draft.committedText == request.source else {
            return .blocked("草稿或拼音已改变，请重新翻译。")
        }
        guard !hostInvalidated else { return .blocked("输入位置已改变，请回到原输入框并明确确认插入位置。") }
        guard point == current else { return .blocked("输入框、光标或文字已改变，请重新确认插入位置。") }
        guard current.canInsertWithoutReplacingSelection else { return .blocked("输入框有选区或上下文不可确认，不能覆盖已有文字。") }
        return .allowed
    }
    public static func verifiesInsertion(text: String, from before: KeyboardInsertionPoint, after: KeyboardInsertionPoint) -> Bool {
        guard before.canInsertWithoutReplacingSelection, after.snapshot.documentID == before.snapshot.documentID,
              !after.snapshot.hasSelection, after.hasText, let newBefore = after.snapshot.before,
              newBefore == (before.snapshot.before ?? "") + text else { return false }
        // An unreadable suffix cannot certify preservation of an existing readable suffix.
        if let suffix = before.snapshot.after { return after.snapshot.after == suffix }
        return after.snapshot.after == nil || after.snapshot.after?.isEmpty == true
    }
    private static let lineSeparators = CharacterSet.newlines.union(CharacterSet(charactersIn: "\u{001C}\u{001D}\u{001E}"))

    static func hasLineSeparator(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: lineSeparators.contains)
    }

    /// Preserve the provider text exactly. Host write restrictions apply only at insertion.
    static func preparePreview(_ raw: TranslationResult, for request: TranslationRequest) throws -> TranslationResult {
        guard raw.requestID == request.id else { throw TranslationFailure.wrongRequest }
        return try .init(requestID: raw.requestID, text: raw.text, completedAt: raw.completedAt, provider: raw.provider)
    }

    private static func validateInsertionText(_ text: String, original: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationFailure.emptyOutput }
        guard text.count <= TranslationRequest.maxCharacters * 4 else { throw TranslationFailure.tooLong }
        guard !text.unicodeScalars.contains(where: { ($0.value < 0x20 || (0x7F...0x9F).contains($0.value))
                  && $0 != "\n" && $0 != "\r" && $0 != "\t" }),
              !text.contains("\u{FFFD}") || original.contains("\u{FFFD}") else {
            throw TranslationFailure.unavailable("译文含无法安全写入的控制字符或编码异常，草稿仍保留。")
        }
    }
}
