import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// A host-boundary spy, not a real proxy or model. Tests assert the destination and
/// number of calls, and actual before/after host text supplied by that boundary.
@MainActor struct KeyboardHostEditingTests {
    private final class Document: KeyboardHostDocument {
        var id = UUID()
        var before: String? = "原文"
        var after: String? = "后文"
        var selected: String?
        var hasText = true
        var inserted: [String] = []
        var deletes = 0
        var moves: [Int] = []
        var reflectsInsertion = true
        var changesFieldOnInsertion = false
        var clipsReadback = false
        var contextLimit: Int?
        var delayedPostInsertionReadbacks = 0
        private var staleBeforeReadback: String?
        var rejectInsertion: String?
        var stopDeletionAt: Int?
        var deleteSingleScalar = false
        var point: KeyboardInsertionPoint {
            let readBefore: String?
            if delayedPostInsertionReadbacks > 0, let staleBeforeReadback {
                delayedPostInsertionReadbacks -= 1
                readBefore = staleBeforeReadback
            } else {
                readBefore = before
            }
            let boundedBefore = contextLimit.map { limit in
                String((readBefore ?? "").suffix(limit))
            } ?? readBefore
            let boundedAfter = contextLimit.map { limit in
                String((after ?? "").prefix(limit))
            } ?? after
            return .init(snapshot: .init(documentID: id, before: boundedBefore, selected: selected, after: boundedAfter),
                         hasText: hasText)
        }
        func insertText(_ text: String) {
            inserted.append(text)
            if delayedPostInsertionReadbacks > 0 { staleBeforeReadback = before }
            if changesFieldOnInsertion { id = UUID() }
            guard reflectsInsertion, text != rejectInsertion else { return }
            before = (before ?? "") + text; selected = nil; hasText = true
            if clipsReadback { before = String((before ?? "").suffix(2)) }
        }
        func deleteBackward() {
            deletes += 1
            guard stopDeletionAt != deletes else { return }
            if !(selected ?? "").isEmpty { selected = nil }
            else if deleteSingleScalar, before?.isEmpty == false { before?.unicodeScalars.removeLast() }
            else if before?.isEmpty == false { before?.removeLast() }
            hasText = !(before ?? "").isEmpty || !(after ?? "").isEmpty || !(selected ?? "").isEmpty
        }
        func adjustTextPosition(byCharacterOffset offset: Int) { moves.append(offset) }
    }

    @Test func explicitEnglishSpacePunctuationNewlineAndEmojiAllGoToHostOncePerKey() {
        let host = Document()
        for key in ["A", " ", "，", "\n", "🙂"] {
            #expect(HostEditingOperations.insert(key, using: host))
        }
        #expect(host.inserted == ["A", " ", "，", "\n", "🙂"])
        #expect(host.before == "原文A ，\n🙂" && host.after == "后文")
        #expect(host.deletes == 0 && host.moves.isEmpty)
    }

    @Test func explicitCharacterCanReplaceUserSelectionWhileAnchoredCandidateCannot() throws {
        let explicit = Document(); explicit.selected = "选中文字"
        #expect(HostEditingOperations.insert("B", using: explicit))
        #expect(explicit.before == "原文B" && explicit.selected == nil && explicit.after == "后文")
        let candidate = Document()
        let anchor = try HostEditingAnchor(point: candidate.point)
        candidate.selected = "新选区"
        #expect(!HostEditingOperations.insert("明天", using: candidate, anchor: anchor))
        #expect(candidate.inserted.isEmpty && candidate.selected == "新选区")
        #expect(candidate.before == "原文" && candidate.after == "后文")
    }

    @Test func fullySelectedFieldCanUseAnExplicitKeyWithoutInventingMissingContext() {
        let host = Document(); host.before = nil; host.after = nil; host.selected = "整个选区"
        #expect(HostEditingOperations.insert("X", using: host))
        #expect(host.inserted == ["X"] && host.before == "X" && host.selected == nil)
    }

    @Test func backspaceAndCursorAreHostCallsAndCursorRejectsLargeOffsets() {
        let host = Document()
        HostEditingOperations.deleteBackward(using: host)
        #expect(host.deletes == 1 && host.before == "原")
        host.selected = "用户选区"
        HostEditingOperations.deleteBackward(using: host)
        #expect(host.deletes == 2 && host.selected == nil && host.before == "原")
        #expect(HostEditingOperations.moveCursor(offset: -1, using: host))
        #expect(HostEditingOperations.moveCursor(offset: 1, using: host))
        #expect(!HostEditingOperations.moveCursor(offset: 0, using: host))
        #expect(!HostEditingOperations.moveCursor(offset: 100, using: host))
        #expect(host.moves == [-1, 1] && host.inserted.isEmpty)
    }

    @Test func changedFieldOrCursorBlocksCandidateBeforeAnyHostWrite() throws {
        for moveField in [false, true] {
            let host = Document(); let anchor = try HostEditingAnchor(point: host.point)
            if moveField { host.id = UUID() } else { host.before = "光标改变" }
            #expect(!HostEditingOperations.insert("明天", using: host, anchor: anchor))
            #expect(host.inserted.isEmpty)
        }
    }

    @Test func confirmedCandidateHasOneWriteAndItsOldAnchorCannotRepeatIt() throws {
        let host = Document(); let anchor = try HostEditingAnchor(point: host.point)
        #expect(HostEditingOperations.insert("明天", using: host, anchor: anchor))
        #expect(host.before == "原文明天" && host.after == "后文")
        #expect(!HostEditingOperations.insert("明天", using: host, anchor: anchor))
        #expect(host.inserted == ["明天"])
    }

    @Test func ignoredClippedOrDifferentFieldReadbackNeverRetriesTheWrite() {
        for mode in 0..<3 {
            let host = Document()
            if mode == 0 { host.reflectsInsertion = false }
            if mode == 1 { host.clipsReadback = true }
            if mode == 2 { host.changesFieldOnInsertion = true }
            #expect(!HostEditingOperations.insert("公开测试", using: host))
            #expect(host.inserted == ["公开测试"])
            #expect(host.deletes == 0 && host.moves.isEmpty)
        }
    }

    @Test(arguments: ["start", "middle", "end", "delayed"])
    func longMultilineExplicitPasteAcceptsOnlyBoundedNewTailEvidence(_ position: String) {
        // 2,000+ Unicode characters with line breaks, punctuation and emoji:
        // deliberately much larger than the mock's visible 96-character window.
        let pasted = String(repeating: "第一段中文聊天内容，包含标点和🙂。\n", count: 120) +
            "最后一行：仅此新尾部用于受限回读证据。✅"
        #expect((1500...4000).contains(pasted.count))
        let host = Document()
        host.contextLimit = 96
        switch position {
        case "start":
            host.before = ""; host.after = "已有聊天输入框右侧文字"; host.hasText = true
        case "middle":
            host.before = "前置聊天文字"; host.after = "右侧聊天文字"; host.hasText = true
        case "delayed":
            host.before = "前置聊天文字"; host.after = "右侧聊天文字"; host.hasText = true
            host.delayedPostInsertionReadbacks = 1
        default:
            host.before = "已有聊天输入框左侧文字"; host.after = ""; host.hasText = true
        }
        let originalBefore = host.before
        let result = HostEditingOperations.insertExplicitPaste(pasted, using: host)
        #expect(result == .boundedTail)
        #expect(host.inserted == [pasted] && host.deletes == 0 && host.moves.isEmpty)
        #expect(host.before == (originalBefore ?? "") + pasted)
    }

    @Test func boundedPasteEvidenceNeverBlessesARejectedOrChangedDocumentWrite() {
        let pasted = String(repeating: "多行中文文本🙂，\n", count: 180) + "最后一行：唯一末尾证据。"
        for mode in ["rejected", "changedDocument"] {
            let host = Document()
            host.contextLimit = 96
            host.before = "已有文字"; host.after = "右侧文字"; host.hasText = true
            if mode == "rejected" { host.reflectsInsertion = false }
            if mode == "changedDocument" { host.changesFieldOnInsertion = true }
            #expect(HostEditingOperations.insertExplicitPaste(pasted, using: host) == .unknown)
            #expect(host.inserted == [pasted] && host.deletes == 0 && host.moves.isEmpty)
        }
    }

    @Test func englishCandidateChecksExactHostAndReplacesOnlyCurrentWord() throws {
        let host = Document()
        host.before = "已有 Teh"; host.after = ", friend!"
        let original = host.point
        let word = try #require(EnglishWord.around(6, in: "已有 Teh"))
        host.selected = "新选区"
        #expect(!HostEditingOperations.replaceEnglishWord(word, with: "The", from: original, using: host))
        #expect(host.deletes == 0 && host.inserted.isEmpty)
        host.selected = nil
        #expect(HostEditingOperations.replaceEnglishWord(word, with: "The", from: original, using: host))
        #expect(host.before == "已有 The" && host.after == ", friend!")
        #expect(host.deletes == 2 && host.inserted == ["he"])
        #expect(!HostEditingOperations.replaceEnglishWord(word, with: "The", from: original, using: host))
        #expect(host.deletes == 2 && host.inserted.count == 1)
    }

    @Test func cancelledAnchorAndInvalidCharacterCauseNoMutation() throws {
        let host = Document(); var anchor = try HostEditingAnchor(point: host.point)
        anchor.invalidate()
        #expect(!HostEditingOperations.insert("明天", using: host, anchor: anchor))
        #expect(!HostEditingOperations.insert("", using: host))
        #expect(!HostEditingOperations.insert("\0", using: host))
        #expect(host.inserted.isEmpty && host.before == "原文" && host.after == "后文")
    }
    private func track(_ inputs: [String], in host: Document) throws -> HostTranslationRange {
        var range: HostTranslationRange?
        for text in inputs {
            let before = host.point
            host.insertText(text)
            range = try #require(HostTranslationRange.recordingInsertion(text, from: before,
                                                                       to: host.point, continuing: range))
        }
        return try #require(range)
    }

    @Test(arguments: [("你好", "", "你好"), ("", "你好", "你好"), ("你", "好", "你好"), ("你们", "好", "你们好"),
                      ("你", "", "你"), ("您", "好", "您好")])
    func sendResolvesTheLatestTextAfterAHostEditOrCursorMove(_ example: (String, String, String)) throws {
        let (left, right, expected) = example
        let host = Document()
        host.before = ""; host.after = ""; host.hasText = false
        let original = try track(["你好"], in: host)
        host.before = left; host.after = right
        let target = try HostTranslationRange.capture(at: host.point, verifiedField: original)
        #expect(target.source == expected)
        #expect(target.canWrite("Hello") == (expected == "你好"))
        #expect(host.inserted == ["你好"] && host.deletes == 0 && host.moves.isEmpty)
    }

    @Test func inlineTranslationReplacesOnlyTrackedTextAtTheCaret() throws {
        let host = Document()
        let range = try track(["今晚", " ", "eat", "🍲", "？"], in: host)
        #expect(range.source == "今晚 eat🍲？")
        #expect(range.replace(with: "คืนนี้กินข้าวไหม 🍲", using: host) == .replaced)
        #expect(host.before == "原文คืนนี้กินข้าวไหม 🍲")
        #expect(host.after == "后文")
        #expect(host.deletes == range.source.count && host.moves.isEmpty)
        #expect(range.replace(with: "duplicate", using: host) == .unchanged)
    }

    @Test func inlineOwnedEditsKeepOnlyTheCurrentWordAndGraphemeRange() throws {
        let host = Document()
        let tracked = try track(["wher"], in: host)
        let before = host.point
        host.before = "原文where"
        let completed = try #require(tracked.recordingOwnedEdit(removing: "wher", appending: "where",
                                                               from: before, to: host.point))
        let afterCompletion = host.point
        host.insertText(" are")
        let appended = try #require(HostTranslationRange.recordingInsertion(" are", from: afterCompletion,
                                                                          to: host.point, continuing: completed))
        let afterAppend = host.point
        host.deleteBackward()
        let edited = try #require(appended.recordingOwnedEdit(removing: "e", appending: "",
                                                             from: afterAppend, to: host.point))
        #expect(edited.source == "where ar")
    }

    @Test func inlineStaleRangeAndMultilineResultNeverTouchTheHost() throws {
        let host = Document()
        let range = try track(["一句话"], in: host)
        #expect(range.replace(with: "Line 1\nLine 2", using: host) == .unchanged)
        host.selected = "话"
        #expect(range.replace(with: "Translation", using: host) == .unchanged)
        host.selected = nil
        host.id = UUID()
        #expect(range.replace(with: "Translation", using: host) == .unchanged)
        #expect(host.deletes == 0 && host.inserted == ["一句话"])
    }

    @Test func inlineUsesOneInsertForAnExplicitSelectionAndPreviewsUnboundedDeletion() throws {
        let host = Document()
        host.selected = "选区"
        let selected = try #require(HostTranslationRange.selected(at: host.point))
        #expect(selected.replace(with: "Selected", using: host) == .replaced)
        #expect(host.deletes == 0 && host.inserted == ["Selected"] && host.after == "后文")

        let longHost = Document()
        let long = try track([String(repeating: "长", count: 129)], in: longHost)
        #expect(!long.canWrite("Long"))
        #expect(long.replace(with: "Long", using: longHost) == .unchanged)
        #expect(longHost.deletes == 0)
    }

    @Test func inlineRejectedWriteAndPartialUnicodeBackspaceRestoreOnlyMissingText() throws {
        for mode in ["reject", "stop", "scalar"] {
            let host = Document()
            let range = try track(["原句", "👩🏽‍💻"], in: host)
            if mode == "reject" { host.rejectInsertion = "Translation" }
            if mode == "stop" { host.stopDeletionAt = 2 }
            if mode == "scalar" { host.deleteSingleScalar = true }
            #expect(range.replace(with: "Translation", using: host) == .restored)
            #expect(host.before == "原文原句👩🏽‍💻" && host.after == "后文")
        }
    }

    @Test func inlineCannotClaimClippedContextOrWriteAfterFocusChangesMidMutation() throws {
        let host = Document()
        let start = host.point
        host.clipsReadback = true
        host.insertText("新词")
        #expect(HostTranslationRange.recordingInsertion("新词", from: start, to: host.point, continuing: nil) == nil)
        host.clipsReadback = false
        let range = try track(["测试"], in: host)
        host.changesFieldOnInsertion = true
        #expect(range.replace(with: "Translated", using: host) == .uncertain)
        #expect(host.inserted.filter { $0 == "Translated" }.count == 1)
        #expect(!host.inserted.dropFirst(2).contains("测试"))
    }

}

struct KeyboardEmailDomainTests {
    private let documentID = UUID()

    private func point(_ before: String?, after: String? = nil,
                       selection: String? = nil, documentID: UUID? = nil) -> KeyboardInsertionPoint {
        .init(snapshot: .init(documentID: documentID ?? self.documentID, before: before,
                              selected: selection, after: after), hasText: true)
    }

    @Test func domainCandidatesHaveFixedPriority() {
        #expect(KeyboardEmailDomains.values == ["gmail.com", "outlook.com", "163.com", "qq.com",
                                               "icloud.com", "yahoo.com", "hotmail.com", "proton.me"])
    }

    @Test func usesRealLocalPartAtCaretIncludingInsideASentence() {
        for before in ["a@", "sample-user@", "你好 sample-user@", "你好，（sample-user@", "a-b_1.test+tag@"] {
            #expect(KeyboardEmailDomains.isEmailCaret(point(before, after: " 后文")), "\(before)")
        }
        for before in ["@", "你好 @", "sample-user@gmail.com", "a@@", "a@b@", "sample-user@g@", ".a@", "a.@", "a..b@"] {
            #expect(!KeyboardEmailDomains.isEmailCaret(point(before)), "\(before)")
        }
        #expect(!KeyboardEmailDomains.isEmailCaret(point("sample-user@", after: "gmail.com")))
        #expect(!KeyboardEmailDomains.isEmailCaret(point("sample-user@", after: "@")))
        #expect(!KeyboardEmailDomains.isEmailCaret(point("sample-user@", selection: "选区")))
        #expect(!KeyboardEmailDomains.isEmailCaret(point(nil)))
    }

    @Test func pointAndOfferIDAreBothRequiredForOneDomainInsertion() throws {
        var suggestions = KeyboardEmailDomains()
        let expected = point("文本 sample-user@", after: " 后文")
        suggestions.refresh(at: expected, activeDocumentID: documentID, canOffer: true)
        let first = try #require(suggestions.offer)
        for changed in [point("文本 sample-user", after: "@ 后文"), point("sample-user@", after: " 后文"),
                        point("文本 sample-user@", after: "gmail.com 后文"),
                        point("文本 sample-user@", after: " 后文", documentID: UUID())] {
            let accepted = suggestions.claim("gmail.com", id: first.id, at: changed)
            #expect(!accepted)
        }
        let invalidDomain = suggestions.claim("@gmail.com", id: first.id, at: expected)
        let accepted = suggestions.claim("gmail.com", id: first.id, at: expected)
        let duplicate = suggestions.claim("gmail.com", id: first.id, at: expected)
        #expect(!invalidDomain && accepted && !duplicate)
        #expect(suggestions.offer == nil)
    }

    @Test func backspaceDismissalCompositionAndFieldChangesRefreshTheOffer() throws {
        var suggestions = KeyboardEmailDomains()
        let eligible = point("a@")
        suggestions.refresh(at: eligible, activeDocumentID: documentID, canOffer: true)
        let first = try #require(suggestions.offer)
        suggestions.dismiss(id: first.id)
        suggestions.refresh(at: eligible, activeDocumentID: documentID, canOffer: true)
        #expect(suggestions.offer == nil)
        suggestions.refresh(at: point("a"), activeDocumentID: documentID, canOffer: true)
        #expect(suggestions.offer == nil)
        suggestions.refresh(at: eligible, activeDocumentID: documentID, canOffer: false)
        #expect(suggestions.offer == nil)
        suggestions.refresh(at: eligible, activeDocumentID: UUID(), canOffer: true)
        #expect(suggestions.offer == nil)
        suggestions.refresh(at: eligible, activeDocumentID: documentID, canOffer: true)
        #expect(suggestions.offer != nil && suggestions.offer?.id != first.id)
        suggestions.invalidate()
        let stale = suggestions.claim("gmail.com", id: first.id, at: eligible)
        #expect(!stale)
    }
}
