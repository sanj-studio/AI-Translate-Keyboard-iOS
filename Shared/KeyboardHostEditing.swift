import Foundation

/// The keyboard's only ordinary host-editing boundary. A UIKit adapter supplies
/// the current UITextDocumentProxy; this protocol never owns or persists host text.
@MainActor public protocol KeyboardHostDocument: AnyObject {
    var point: KeyboardInsertionPoint { get }
    func insertText(_ text: String)
    func deleteBackward()
    func adjustTextPosition(byCharacterOffset offset: Int)
}

struct NativeHostMark {
    let base: KeyboardInsertionPoint
    let spelling: String
    var checkedSelection = false
    /// Earlier spellings sent for this exact `base` during the same composition.
    /// Used both to tolerate lagged XPC echoes of our own earlier keystrokes
    /// and to detect hosts that commit instead of replacing marked text.
    var priorSpellings: [String] = []

    func isVisible(at current: KeyboardInsertionPoint) -> Bool {
        matchesSpelling(spelling, at: current, allowSelection: true)
    }

    private func matchesSpelling(_ expectedSpelling: String, at current: KeyboardInsertionPoint,
                                 allowSelection: Bool) -> Bool {
        guard !expectedSpelling.isEmpty,
              let id = base.snapshot.documentID, current.snapshot.documentID == id,
              (current.snapshot.after ?? "").utf8.elementsEqual((base.snapshot.after ?? "").utf8)
        else { return false }
        let prefix = base.snapshot.before ?? ""
        let before = current.snapshot.before ?? ""
        // A host can report the whole mark as the selection and omit it
        // from the surrounding context. Match the mark and both boundaries
        // before treating that as our own selection.
        if current.snapshot.hasSelection {
            return allowSelection &&
                current.snapshot.selected?.utf8.elementsEqual(expectedSpelling.utf8) == true &&
                before.utf8.elementsEqual(prefix.utf8)
        }
        // hasText may stay false while the only text is an uncommitted mark.
        let expected = (prefix + expectedSpelling).utf8
        // UITextDocumentProxy can clip everything before the active mark.
        // A bounded context containing only our spelling is still enough
        // evidence when it is for the same document, has the unchanged
        // trailing context above, and differs from the pre-mark context.
        // The last condition prevents an unsupported host whose existing
        // text merely ends in the spelling from masquerading as our mark.
        let visible = before.utf8
        return !visible.elementsEqual(prefix.utf8) &&
            visible.count >= expectedSpelling.utf8.count &&
            visible.count <= expected.count && visible.elementsEqual(expected.suffix(visible.count))
    }

    func matchesPriorSpelling(at current: KeyboardInsertionPoint) -> Bool {
        guard !priorSpellings.isEmpty, !current.snapshot.hasSelection else { return false }
        return priorSpellings.contains { matchesSpelling($0, at: current, allowSelection: false) }
    }

    func matches(_ current: KeyboardInsertionPoint) -> Bool {
        current == base || isPresented(at: current)
    }

    func matchesOrLagged(_ current: KeyboardInsertionPoint) -> Bool {
        matches(current) || matchesPriorSpelling(at: current)
    }

    /// Detects a controlled/non-replacing host (for example React Native or
    /// binding-rewriting TextFields) that committed an earlier marked range so
    /// the next `setMarkedText` appended instead of replacing (e.g. "k" -> "kku").
    func detectsCorruptedMarkWrite(at current: KeyboardInsertionPoint) -> Bool {
        guard !spelling.isEmpty,
              let id = base.snapshot.documentID, current.snapshot.documentID == id,
              !current.snapshot.hasSelection,
              (current.snapshot.after ?? "").utf8.elementsEqual((base.snapshot.after ?? "").utf8),
              !matchesOrLagged(current),
              let visible = current.snapshot.before, !visible.isEmpty else { return false }
        let prefix = base.snapshot.before ?? ""
        let visibleBytes = visible.utf8
        let spellingBytes = spelling.utf8
        let candidates = priorSpellings + [spelling]
        for prior in candidates where !prior.isEmpty {
            let duplicated = (prior + spelling).utf8
            if visibleBytes.count >= duplicated.count,
               visibleBytes.suffix(duplicated.count).elementsEqual(duplicated),
               !prefix.utf8.suffix(duplicated.count).elementsEqual(duplicated) {
                return true
            }
        }
        if visibleBytes.starts(with: prefix.utf8) {
            let delta = visibleBytes.dropFirst(prefix.utf8.count)
            if delta.count > spellingBytes.count,
               delta.suffix(spellingBytes.count).elementsEqual(spellingBytes) {
                let leaked = delta.dropLast(spellingBytes.count)
                if spellingBytes.starts(with: leaked) { return true }
            }
        }
        return false
    }

    func isPresented(at current: KeyboardInsertionPoint) -> Bool {
        if isVisible(at: current) { return true }
        // UIKit may report hasText for a native mark while omitting all
        // three context fields. Only accept this shape for the verified
        // empty document on which we installed the mark.
        guard let id = base.snapshot.documentID, current.snapshot.documentID == id,
              !base.hasText, current.hasText else { return false }
        return [base.snapshot.before, base.snapshot.selected, base.snapshot.after,
                current.snapshot.before, current.snapshot.selected, current.snapshot.after]
            .allSatisfy { $0?.isEmpty != false }
    }

    func isCleared(at current: KeyboardInsertionPoint) -> Bool {
        current.snapshot.documentID == base.snapshot.documentID && !current.snapshot.hasSelection &&
        current.hasText == base.hasText &&
        (current.snapshot.before ?? "").utf8.elementsEqual((base.snapshot.before ?? "").utf8) &&
        (current.snapshot.after ?? "").utf8.elementsEqual((base.snapshot.after ?? "").utf8)
    }

    @MainActor func replaceForBackspace(with shortened: String, using document: any KeyboardHostDocument,
                                       setMarkedText: (String, NSRange) -> Void, unmarkText: () -> Void) -> Bool {
        let original = document.point
        guard base.snapshot.documentID != nil, matches(original) else { return false }
        setMarkedText(shortened, NSRange(location: shortened.utf16.count, length: 0))
        let current = document.point
        if !shortened.isEmpty {
            return NativeHostMark(base: base, spelling: shortened).matches(current)
        }
        if isCleared(at: current) {
            if isPresented(at: original) { unmarkText() }
            return true
        }

        // An unchanged snapshot may be stale even when the empty write
        // succeeded. Require a new, observable selection of our final letter
        // at both original boundaries before a single explicit deletion.
        guard spelling.utf8.count == 1, current == original, !current.snapshot.hasSelection,
              isVisible(at: current),
              (current.snapshot.before ?? "").utf8.elementsEqual(((base.snapshot.before ?? "") + spelling).utf8)
        else { return false }
        setMarkedText(spelling, NSRange(location: 0, length: 1))
        let selected = document.point
        guard selected.snapshot.hasSelection, isVisible(at: selected) else { return false }
        document.deleteBackward()
        return isCleared(at: document.point)
    }
}

@MainActor public enum HostEditingOperations {
    /// `UITextDocumentProxy` context is bounded and has no completeness signal.
    /// `boundedTail` confirms only a distinctive tail of one long multiline
    /// explicit paste at the same cursor; it never proves the whole field.
    enum InsertionReadback: Equatable {
        case exact
        case boundedTail
        case boundedCandidate
        case unknown

        var confirmsSingleWrite: Bool {
            self != .unknown
        }
    }

    /// Exactly one explicit host write. false is NOT permission to retry: the host
    /// may have accepted the write without exposing adequate bounded readback.
    /// Candidate callers must persist their consumed-composition fence beforehand.
    @discardableResult public static func insert(_ text: String, using document: any KeyboardHostDocument,
                                                 anchor: HostEditingAnchor? = nil) -> Bool {
        insert(text, using: document, anchor: anchor, permitsBoundedPasteEvidence: false) == .exact
    }

    /// Performs exactly one visible-toolbar Paste write. UIKit frequently exposes
    /// only a suffix after a large multiline insert, so this path can return a
    /// bounded-tail observation. Callers must not turn that observation into a
    /// whole-field/range/undo capability.
    static func insertExplicitPaste(_ text: String, using document: any KeyboardHostDocument,
                                    anchor: HostEditingAnchor? = nil) -> InsertionReadback {
        insert(text, using: document, anchor: anchor, permitsBoundedPasteEvidence: true)
    }

    private static func insert(_ text: String, using document: any KeyboardHostDocument,
                               anchor: HostEditingAnchor?, permitsBoundedPasteEvidence: Bool) -> InsertionReadback {
        guard !text.isEmpty, !text.contains("\0") else { return .unknown }
        let before = document.point
        if let anchor, anchor.decision(at: before) != .allowed { return .unknown }
        document.insertText(text)
        let after = document.point
        if anchor == nil, before.snapshot.hasSelection {
            // An ordinary, explicit English/punctuation key has standard keyboard
            // semantics: replacing a user selection is intentional. AI/pinyin
            // candidate commits require an anchor and never use this branch.
            return verifiesExplicitSelectionInsertion(text, before: before, after: after) ? .exact : .unknown
        }
        let firstReadback = insertionReadback(text: text, before: before, after: after,
                                              permitsBoundedPasteEvidence: permitsBoundedPasteEvidence)
        guard firstReadback == .unknown, permitsBoundedPasteEvidence,
              qualifiesForBoundedPasteEvidence(text) else { return firstReadback }
        // A proxy may lag one synchronous context read. Read again, but never
        // replay the void `insertText` mutation or change the cursor.
        return insertionReadback(text: text, before: before, after: document.point,
                                 permitsBoundedPasteEvidence: permitsBoundedPasteEvidence)
    }

    /// A candidate can truncate the proxy's left context. Verify the whole
    /// candidate plus surviving context at the same caret; this proves no range.
    static func candidateReadback(_ text: String, before: KeyboardInsertionPoint,
                                  after: KeyboardInsertionPoint) -> InsertionReadback {
        if KeyboardDraftTranslation.verifiesInsertion(text: text, from: before, after: after) { return .exact }
        guard before.canInsertWithoutReplacingSelection, after.snapshot.documentID == before.snapshot.documentID,
              after.hasText, !after.snapshot.hasSelection,
              bytesEqual(before.snapshot.after, after.snapshot.after),
              let oldLeft = before.snapshot.before, let newLeft = after.snapshot.before,
              !bytesEqual(oldLeft, newLeft), newLeft.utf8.count > text.utf8.count,
              newLeft.utf16.count <= oldLeft.utf16.count, hasByteSuffix(oldLeft + text, newLeft)
        else { return .unknown }
        return .boundedCandidate
    }

    private static func insertionReadback(text: String, before: KeyboardInsertionPoint,
                                          after: KeyboardInsertionPoint,
                                          permitsBoundedPasteEvidence: Bool) -> InsertionReadback {
        if KeyboardDraftTranslation.verifiesInsertion(text: text, from: before, after: after) {
            return .exact
        }
        return permitsBoundedPasteEvidence && verifiesBoundedExplicitPaste(text, from: before, after: after)
            ? .boundedTail : .unknown
    }

    /// This admission is intentionally narrow: only long multiline toolbar
    /// pastes, a stable same-document caret, an unchanged visible right context,
    /// and a new terminal tail of the pasted text. It does not infer an unseen
    /// prefix, complete field, selection, or a permission to repeat the write.
    private static func verifiesBoundedExplicitPaste(_ text: String, from before: KeyboardInsertionPoint,
                                                      after: KeyboardInsertionPoint) -> Bool {
        guard qualifiesForBoundedPasteEvidence(text),
              before.canInsertWithoutReplacingSelection,
              after.snapshot.documentID == before.snapshot.documentID,
              !after.snapshot.hasSelection, after.hasText,
              bytesEqual(after.snapshot.after, before.snapshot.after),
              let readableTail = after.snapshot.before else { return false }
        return hasNewTerminalEvidence(of: text, before: before.snapshot.before, after: readableTail)
    }

    private static func qualifiesForBoundedPasteEvidence(_ text: String) -> Bool {
        text.utf8.count >= 512 && text.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) })
    }

    private static func hasNewTerminalEvidence(of text: String, before: String?, after: String) -> Bool {
        // Require at least 16 UTF-8 bytes. A short shared word is ambiguous; a
        // bounded suffix keeps the test independent of field completeness.
        var suffix = ""
        var suffixBytes = 0
        for character in text.reversed() {
            suffix.insert(character, at: suffix.startIndex)
            suffixBytes += String(character).utf8.count
            if suffixBytes >= 16,
               hasByteSuffix(after, suffix),
               before.map({ hasByteSuffix($0, suffix) }) != true {
                return true
            }
            if suffixBytes >= 256 { break }
        }
        return false
    }

    private static func hasByteSuffix(_ text: String, _ suffix: String) -> Bool {
        text.utf8.count >= suffix.utf8.count &&
            text.utf8.suffix(suffix.utf8.count).elementsEqual(suffix.utf8)
    }

    private static func bytesEqual(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (.some(left), .some(right)): left.utf8.elementsEqual(right.utf8)
        default: false
        }
    }

    /// Explicit English correction at a verified word end. Keep the common
    /// prefix (completion usually deletes nothing), check readback after every
    /// deletion, and never replay an uncertain mutation.
    static func replaceEnglishWord(_ expected: EnglishWord, with replacement: String,
                                   from original: KeyboardInsertionPoint,
                                   using document: any KeyboardHostDocument) -> Bool {
        guard original.snapshot.documentID != nil, !replacement.isEmpty, document.point == original, !original.snapshot.hasSelection,
              let before = original.snapshot.before,
              EnglishWord.around(before.utf16.count, in: before) == expected,
              original.snapshot.after?.utf16.first.map(EnglishWord.isWordCharacter) != true else { return false }
        let shared = zip(expected.text, replacement).prefix { $0.0 == $0.1 }.count
        var remaining = before
        for _ in shared..<expected.text.count {
            remaining.removeLast()
            document.deleteBackward()
            let current = document.point
            guard current.snapshot.documentID == original.snapshot.documentID,
                  !current.snapshot.hasSelection,
                  (current.snapshot.before ?? "").utf8.elementsEqual(remaining.utf8),
                  current.snapshot.after == original.snapshot.after else { return false }
        }
        let suffix = String(replacement.dropFirst(shared))
        return suffix.isEmpty || insert(suffix, using: document)
    }

    /// A user's Backspace applies once to the current host, including its explicit
    /// selection. There is no context crawl, delete loop or internal-draft fallback.
    public static func deleteBackward(using document: any KeyboardHostDocument) {
        document.deleteBackward()
    }

    /// The coordinator blocks this while phonetic composition is unresolved.
    /// An edge-of-field no-op is valid; do not infer movement from clipped context.
    @discardableResult public static func moveCursor(offset: Int, using document: any KeyboardHostDocument) -> Bool {
        guard offset == -1 || offset == 1 else { return false }
        let identifier = document.point.snapshot.documentID
        document.adjustTextPosition(byCharacterOffset: offset)
        return identifier == nil || document.point.snapshot.documentID == identifier
    }

    private static func verifiesExplicitSelectionInsertion(_ text: String, before: KeyboardInsertionPoint,
                                                           after: KeyboardInsertionPoint) -> Bool {
        guard let id = before.snapshot.documentID, after.snapshot.documentID == id, !after.snapshot.hasSelection,
              after.hasText, let newBefore = after.snapshot.before,
              newBefore == (before.snapshot.before ?? "") + text else { return false }
        if let suffix = before.snapshot.after { return after.snapshot.after == suffix }
        return after.snapshot.after == nil || after.snapshot.after?.isEmpty == true
    }
}

/// In-memory receipt for one verified insertion. Never restore a deletion
/// capability after the keyboard is dismissed or the surrounding text changes.
struct HostInsertionUndo {
    private let original: KeyboardInsertionPoint
    private let inserted: KeyboardInsertionPoint
    private let text: String

    init?(text: String, before: KeyboardInsertionPoint, after: KeyboardInsertionPoint) {
        let prefix = before.snapshot.before ?? ""
        let suffix = before.snapshot.after ?? ""
        guard !text.isEmpty, text.count <= 128,
              KeyboardDraftTranslation.verifiesInsertion(text: text, from: before, after: after),
              Self.bytesMatch(after.snapshot.before, prefix + text),
              Self.bytesMatch(after.snapshot.after, before.snapshot.after),
              (prefix + text).count == prefix.count + text.count,
              (prefix + text + suffix).count == prefix.count + text.count + suffix.count else { return nil }
        self.original = before; self.inserted = after; self.text = text
    }

    func matches(_ current: KeyboardInsertionPoint) -> Bool { Self.matches(current, inserted) }

    @MainActor func remove(using document: any KeyboardHostDocument) -> Bool {
        guard matches(document.point) else { return false }
        let prefix = original.snapshot.before ?? ""
        var remaining = text
        while !remaining.isEmpty {
            remaining.removeLast()
            document.deleteBackward()
            let current = document.point
            if remaining.isEmpty {
                return Self.matches(current, original)
            }
            guard current.snapshot.documentID == inserted.snapshot.documentID,
                  !current.snapshot.hasSelection,
                  Self.bytesMatch(current.snapshot.before, prefix + remaining),
                  Self.bytesMatch(current.snapshot.after, inserted.snapshot.after) else { return false }
        }
        return false
    }

    private static func matches(_ lhs: KeyboardInsertionPoint, _ rhs: KeyboardInsertionPoint) -> Bool {
        lhs.snapshot.documentID == rhs.snapshot.documentID && !lhs.snapshot.hasSelection &&
        lhs.hasText == rhs.hasText && bytesMatch(lhs.snapshot.before, rhs.snapshot.before) &&
        bytesMatch(lhs.snapshot.after, rhs.snapshot.after)
    }

    private static func bytesMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (.some(left), .some(right)): left.utf8.elementsEqual(right.utf8)
        default: false
        }
    }
}

/// A fresh send target or a receipt for verified keyboard writes. UIKit's
/// surrounding context has no completeness flag and is preview-only by default.
enum HostReplacementReason: String, Codable, Sendable {
    case documentUnknown = "document_unknown", sourceUnavailable = "source_unavailable"
    case emptySource = "empty_source", whitespaceSource = "whitespace_source"
    case unverifiedRange = "range_unverified", sourceControl = "source_control"
    case outputEmpty = "output_empty", outputLineBreak = "output_line_break", outputControl = "output_control"
    case sourceLimit = "source_range_limit", sourceBoundary = "source_boundary", outputBoundary = "output_boundary"
    case documentChanged = "document_changed", sourceChanged = "source_changed"
    case cursorChanged = "cursor_or_selection_changed", settingsChanged = "settings_changed"
    case compositionActive = "composition_active", requestInvalid = "request_invalid"
    case writeUnchanged = "host_write_unchanged", writeRestored = "host_write_restored", writeUncertain = "host_write_uncertain"
}

struct HostReplacementError: Error, LocalizedError {
    let reason: HostReplacementReason
    var errorDescription: String? {
        switch reason {
        case .documentUnknown: "无法确认当前输入框。请重新点一下输入框再试。"
        case .sourceUnavailable: "iOS 未提供当前文字。请在输入框选中要翻译的文字后再试。"
        case .emptySource: "当前输入框为空。"
        case .whitespaceSource: "当前读取范围只有空白。"
        case .unverifiedRange: "无法确认全文。请在输入框选中原文后再翻译。"
        case .sourceLimit: "原文范围过长，无法安全原位替换。"
        case .sourceControl: "原文含换行或控制字符，未执行原位替换。"
        case .outputLineBreak: "译文包含多行，原文保留；可复制完整译文。"
        case .outputControl: "译文包含宿主控制字符，原文保留；可复制完整译文。"
        case .outputEmpty: "模型未返回有效译文。原文保留。"
        case .sourceBoundary, .outputBoundary: "文字边界无法安全确认，原文保留；可复制译文。"
        case .documentChanged: "输入框已切换，旧译文未插入。"
        case .sourceChanged: "原文已改变，请重新翻译。"
        case .cursorChanged: "光标或选区已改变，原文保留；可复制译文。"
        case .settingsChanged: "翻译设置已改变，请重新翻译。"
        case .compositionActive: "请先选词确认拼音，再发送翻译。"
        case .requestInvalid: "译文请求已失效，请重新翻译。"
        case .writeUnchanged: "宿主尚未接受替换，完整译文已保留；再次点击只重试替换。"
        case .writeRestored: "替换未完成，原文已恢复；再次点击只重试替换。"
        case .writeUncertain: "无法确认替换结果，已停止写入；请核对聊天框，可复制译文。"
        }
    }
}

struct HostReplacementDiagnostic: Codable, Sendable, Equatable {
    enum Stage: String, Codable, Sendable { case preflight, result, replacement, reuse }
    var stage: Stage
    var reason: HostReplacementReason?
    var attempts: Int
    var reusedTranslation: Bool
    var removedEdgeNewlines: Bool
}

struct HostTranslationRange {
    let source: String
    let point: KeyboardInsertionPoint
    private let prefix: String
    private let suffix: String
    private let isSelection: Bool
    private let isVisibleContext: Bool
    let verifiedWholeField: Bool
    let requiresBoundaryRecheck: Bool

    private init(source: String, point: KeyboardInsertionPoint, prefix: String, suffix: String,
                 isSelection: Bool, isVisibleContext: Bool = false, verifiedWholeField: Bool = false,
                 requiresBoundaryRecheck: Bool = false) {
        self.source = source
        self.point = point
        self.prefix = prefix
        self.suffix = suffix
        self.isSelection = isSelection
        self.isVisibleContext = isVisibleContext
        self.verifiedWholeField = verifiedWholeField
        self.requiresBoundaryRecheck = requiresBoundaryRecheck
    }

    static func capture(at point: KeyboardInsertionPoint, verifiedField: Self?) throws -> Self {
        guard point.snapshot.documentID != nil else {
            throw HostReplacementError(reason: .documentUnknown)
        }
        let source = point.snapshot.source
        if source.isEmpty {
            throw HostReplacementError(reason: point.hasText ? .sourceUnavailable : .emptySource)
        }
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HostReplacementError(reason: .whitespaceSource)
        }
        return selected(at: point) ?? verifiedField?.reanchoredWholeField(at: point) ??
            Self(source: source, point: point, prefix: "", suffix: "", isSelection: false, isVisibleContext: true)
    }

    /// A proxy snapshot alone can be a clipped window, even if one side is
    /// empty. Verify the entire candidate at both caret boundaries and require
    /// observable, reversible movement through the candidate before using it.
    /// This probes only the active draft and never writes or deletes any text.
    @MainActor func confirmingWholeField(using document: any KeyboardHostDocument) -> Self? {
        guard let id = point.snapshot.documentID, !point.snapshot.hasSelection,
              matches(document.point), !Self.containsHostControl(source),
              source.count <= 128, source.utf8.count <= 512,
              source.utf16.count == source.count else { return nil }
        let original = (point.snapshot.before ?? "").count
        let end = source.count
        func verifiesPosition(_ offset: Int) -> Bool {
            Self.verifies(document.point, id: id, left: String(source.prefix(offset)),
                          right: String(source.dropFirst(offset)))
        }
        guard end > 0, verifiesPosition(original) else { return nil }
        var position = original
        func move(to destination: Int) -> Bool {
            guard verifiesPosition(position) else { return false }
            if destination != position { document.adjustTextPosition(byCharacterOffset: destination - position) }
            guard verifiesPosition(destination) else { return false }
            position = destination
            return true
        }
        defer {
            if position != original, verifiesPosition(position) { _ = move(to: original) }
        }
        func edgeHasNoFurtherText(direction: Int) -> Bool {
            guard verifiesPosition(position) else { return false }
            document.adjustTextPosition(byCharacterOffset: direction)
            if verifiesPosition(position) { return true }

            // If the document has hidden text, reverse the single step only
            // when both the original field and the observable step are known.
            let snapshot = document.point.snapshot
            guard snapshot.documentID == id, !snapshot.hasSelection else { return false }
            let context = (direction < 0 ? snapshot.after : snapshot.before) ?? ""
            let remainder = direction < 0 ? context.dropFirst() : context.dropLast()
            if context.utf16.count == end + 1, Self.equal(String(remainder), source) {
                document.adjustTextPosition(byCharacterOffset: -direction)
            }
            return false
        }

        guard move(to: 0), edgeHasNoFurtherText(direction: -1),
              move(to: end), edgeHasNoFurtherText(direction: 1),
              move(to: original), matches(document.point) else { return nil }
        return Self(source: source, point: point, prefix: "", suffix: "",
                    isSelection: false, verifiedWholeField: true, requiresBoundaryRecheck: true)
    }

    var unverifiedRangeReason: String? {
        isVisibleContext
            ? "无法确认全文。请在输入框选中原文后再翻译。"
            : nil
    }

    func reanchoredWholeField(at current: KeyboardInsertionPoint) -> Self? {
        guard verifiedWholeField, let id = point.snapshot.documentID,
              !current.snapshot.hasSelection, current.hasText,
              Self.verifies(current, id: id, left: current.snapshot.before ?? "", right: current.snapshot.after ?? ""),
              Self.equal(source, current.snapshot.source) else { return nil }
        return Self(source: source, point: current, prefix: "", suffix: "",
                    isSelection: false, verifiedWholeField: true, requiresBoundaryRecheck: requiresBoundaryRecheck)
    }

    func verifiedFieldAfterReplacing(with text: String, at current: KeyboardInsertionPoint) -> Self? {
        guard verifiedWholeField, let id = point.snapshot.documentID,
              Self.verifies(current, id: id, left: text, right: "") else { return nil }
        return Self(source: text, point: current, prefix: "", suffix: "",
                    isSelection: false, verifiedWholeField: true)
    }

    static func selected(at point: KeyboardInsertionPoint) -> Self? {
        guard let text = point.snapshot.selected, !text.isEmpty else { return nil }
        return Self(source: text, point: point, prefix: point.snapshot.before ?? "",
                    suffix: point.snapshot.after ?? "", isSelection: true)
    }

    static func recordingInsertion(_ text: String, from before: KeyboardInsertionPoint,
                                   to after: KeyboardInsertionPoint, continuing old: Self?) -> Self? {
        let left = before.snapshot.before ?? "", right = before.snapshot.after ?? ""
        guard let id = before.snapshot.documentID, !text.isEmpty, before.canInsertWithoutReplacingSelection,
              preservesBoundaries(left, text, right),
              verifies(after, id: id, left: left + text, right: right) else { return nil }
        let prior = old.flatMap { !$0.isSelection && $0.matches(before) ? $0 : nil }
        // Only a verified insertion from a truly empty field, or an edit of
        // an already proven whole field, can establish this proof.
        let whole = (!before.hasText && left.isEmpty && right.isEmpty) || prior?.verifiedWholeField == true
        let source = whole ? left + text + right : (prior?.source ?? "") + text
        guard source.utf8.count <= 4 * TranslationRequest.maxCharacters else { return nil }
        return Self(source: source, point: after, prefix: whole ? "" : prior?.prefix ?? left,
                    suffix: whole ? "" : right, isSelection: false, verifiedWholeField: whole)
    }

    func recordingOwnedEdit(removing tail: String, appending replacement: String,
                            from before: KeyboardInsertionPoint, to after: KeyboardInsertionPoint) -> Self? {
        guard let id = point.snapshot.documentID, !isSelection, matches(before), !tail.isEmpty else { return nil }
        if verifiedWholeField {
            let left = before.snapshot.before ?? "", right = before.snapshot.after ?? ""
            let kept = String(left.dropLast(tail.count))
            let changed = kept + replacement + right
            guard Self.equal(kept + tail, left), !changed.isEmpty,
                  changed.utf8.count <= 4 * TranslationRequest.maxCharacters,
                  Self.preservesBoundaries(kept, replacement, right),
                  Self.verifies(after, id: id, left: kept + replacement, right: right) else { return nil }
            return Self(source: changed, point: after, prefix: "", suffix: "",
                        isSelection: false, verifiedWholeField: true)
        }
        guard source.hasSuffix(tail),
              source.utf8.suffix(tail.utf8.count).elementsEqual(tail.utf8) else { return nil }
        let kept = String(source.dropLast(tail.count))
        guard Self.equal(kept + tail, source) else { return nil }
        let changed = kept + replacement
        guard !changed.isEmpty, Self.preservesBoundaries(prefix, changed, suffix),
              Self.verifies(after, id: id, left: prefix + changed, right: suffix) else { return nil }
        return Self(source: changed, point: after, prefix: prefix, suffix: suffix, isSelection: false)
    }

    func matches(_ current: KeyboardInsertionPoint) -> Bool {
        point.snapshot.documentID != nil && current.snapshot.documentID == point.snapshot.documentID && current.hasText == point.hasText &&
        current.snapshot.hasSelection == point.snapshot.hasSelection &&
        Self.equal(current.snapshot.selected ?? "", point.snapshot.selected ?? "") &&
        Self.equal(current.snapshot.before ?? "", point.snapshot.before ?? "") &&
        Self.equal(current.snapshot.after ?? "", point.snapshot.after ?? "")
    }

    enum WriteOutcome: Equatable { case replaced, unchanged, restored, uncertain, unverifiedRange }

    @MainActor func replace(with translation: String, using document: any KeyboardHostDocument) -> WriteOutcome {
        guard let id = point.snapshot.documentID, matches(document.point), canWrite(translation) else { return .unchanged }
        if Self.equal(source, translation) { return .replaced }
        if requiresBoundaryRecheck, confirmingWholeField(using: document) == nil { return .unverifiedRange }
        if isSelection {
            // UIKit owns the selected range and replaces it in one operation.
            document.insertText(translation)
            let current = document.point
            if Self.verifies(current, id: id, left: prefix + translation, right: suffix) { return .replaced }
            return matches(current) ? .unchanged : .uncertain
        }

        if verifiedWholeField {
            var left = point.snapshot.before ?? ""
            var right = point.snapshot.after ?? ""
            // Each move is within the verified source and has exact readback.
            // Refusal, a different cursor unit or a focus change stops before deletion.
            while let next = right.first {
                left.append(next); right.removeFirst()
                document.adjustTextPosition(byCharacterOffset: 1)
                guard Self.verifies(document.point, id: id, left: left, right: right) else { return .unchanged }
            }
        }

        var remaining = source
        while !remaining.isEmpty {
            remaining.removeLast()
            document.deleteBackward()
            let current = document.point
            guard Self.verifies(current, id: id, left: prefix + remaining, right: suffix) else {
                return restoreIfKnown(using: document, current: current)
            }
        }

        document.insertText(translation)
        let current = document.point
        if Self.verifies(current, id: id, left: prefix + translation, right: suffix) { return .replaced }
        // The host may reject a write. Only compensate if no part of the
        // translation was written and the original insertion point is proven.
        guard Self.verifies(current, id: id, left: prefix, right: suffix) else { return .uncertain }
        return restoreIfKnown(using: document, current: current)
    }

    func canWrite(_ translation: String) -> Bool {
        // Hosts can interpret control characters as actions. Multiline results
        // stay in the preview. Keep the non-atomic delete path strictly bounded.
        writeRejection(translation) == nil
    }

    /// A host may ignore an initial mutation. Retry at most once in the same
    /// user action, and only after a complete readback proves the original
    /// range is untouched or restored. An uncertain/partial write is terminal.
    @MainActor func replaceAfterRevalidation(with translation: String, using document: any KeyboardHostDocument)
        -> (outcome: WriteOutcome, attempts: Int) {
        let outcome = replace(with: translation, using: document)
        guard outcome == .unchanged || outcome == .restored else { return (outcome, 1) }
        let current = document.point
        let fresh = matches(current) ? self : reanchoredWholeField(at: current)
        guard let fresh, fresh.canWrite(translation) else { return (outcome, 1) }
        return (fresh.replace(with: translation, using: document), 2)
    }

    func writeRejection(_ translation: String) -> HostReplacementReason? {
        if isVisibleContext { return .unverifiedRange }
        if point.snapshot.documentID == nil { return .documentUnknown }
        if translation.isEmpty { return .outputEmpty }
        if Self.containsHostControl(source) { return .sourceControl }
        if KeyboardDraftTranslation.hasLineSeparator(translation) { return .outputLineBreak }
        if Self.containsHostControl(translation) { return .outputControl }
        if !isSelection && (source.count > 128 || source.utf8.count > 512) { return .sourceLimit }
        if !Self.preservesBoundaries(prefix, source, suffix) { return .sourceBoundary }
        if !Self.preservesBoundaries(prefix, translation, suffix) { return .outputBoundary }
        return nil
    }

    @MainActor private func restoreIfKnown(using document: any KeyboardHostDocument,
                                           current: KeyboardInsertionPoint) -> WriteOutcome {
        if matches(current) { return .unchanged }
        guard let id = point.snapshot.documentID else { return .uncertain }
        let original = prefix + source
        let left = current.snapshot.before ?? ""
        guard Self.verifies(current, id: id, left: left, right: suffix),
              left.utf8.starts(with: prefix.utf8), original.utf8.starts(with: left.utf8),
              let missing = String(bytes: original.utf8.dropFirst(left.utf8.count), encoding: .utf8),
              !missing.isEmpty else { return .uncertain }
        // Restore only the missing bytes, including a scalar split by a host's
        // Backspace. An unrecognizable range is never written to a second time.
        document.insertText(missing)
        // Restoration at the end is valid even if the original caret was in
        // the middle of the proven whole field.
        return Self.verifies(document.point, id: id, left: original, right: suffix) ? .restored : .uncertain
    }

    private static func verifies(_ point: KeyboardInsertionPoint, id: UUID, left: String, right: String) -> Bool {
        point.snapshot.documentID == id && !point.snapshot.hasSelection &&
        point.hasText == (!left.isEmpty || !right.isEmpty) &&
        equal(point.snapshot.before ?? "", left) && equal(point.snapshot.after ?? "", right)
    }

    private static func preservesBoundaries(_ prefix: String, _ text: String, _ suffix: String) -> Bool {
        (prefix + text).count == prefix.count + text.count &&
        (prefix + text + suffix).count == prefix.count + text.count + suffix.count
    }

    private static func equal(_ left: String, _ right: String) -> Bool {
        left.utf8.elementsEqual(right.utf8)
    }

    private static func containsHostControl(_ text: String) -> Bool {
        KeyboardDraftTranslation.hasLineSeparator(text) ||
        text.unicodeScalars.contains { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }
    }
}

/// Completed text is held only by the active keyboard. No Codable conformance,
/// draft persistence, host-context log or new model request is involved.
struct RetainedInlineTranslation {
    let request: TranslationRequest
    let result: TranslationResult
    let target: HostTranslationRange
    let trace: TranslationTrace
    var attempts = 0
    var writeUncertain = false
    var copyOnly = false

    func validatedTarget(at point: KeyboardInsertionPoint, settings: TranslationSettings,
                         now: Date) throws -> HostTranslationRange {
        guard request.id == result.requestID, result.completedAt >= request.createdAt,
              result.completedAt <= now.addingTimeInterval(30),
              (try? request.validate(now: now)) != nil else {
            throw HostReplacementError(reason: .requestInvalid)
        }
        guard !SelectedProviderSafety.sendConfigurationChanged(from: request.settings, to: settings) else {
            throw HostReplacementError(reason: .settingsChanged)
        }
        guard let id = target.point.snapshot.documentID, id == point.snapshot.documentID else {
            throw HostReplacementError(reason: .documentChanged)
        }
        guard request.source.utf8.elementsEqual(point.snapshot.source.utf8) else {
            throw HostReplacementError(reason: .sourceChanged)
        }
        if target.matches(point) { return target }
        guard let moved = target.reanchoredWholeField(at: point) else {
            throw HostReplacementError(reason: .cursorChanged)
        }
        return moved
    }

    var insertionText: String {
        // A single-line source cannot authorize host newlines. Strip only outer
        // line separators for insertion; retain the exact raw result for Copy.
        result.text.trimmingCharacters(in: .newlines)
    }
}
