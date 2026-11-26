import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// Pure safety contracts. Returned strings are explicitly fixtures, never model evidence.
struct KeyboardDraftTests {
    private func point(_ before: String? = "", _ after: String? = "", id: UUID? = UUID(), selected: String? = nil, hasText: Bool? = nil) -> KeyboardInsertionPoint {
        .init(snapshot: .init(documentID: id, before: before, selected: selected, after: after),
              hasText: hasText ?? (!(before ?? "").isEmpty || !(after ?? "").isEmpty || !(selected ?? "").isEmpty))
    }
    private func prepared(_ source: String = "你好！明天 9:30 我们在 LINE 联系。🙂", at point: KeyboardInsertionPoint) throws -> (KeyboardDraftBuffer, KeyboardDraftTranslation) {
        let draft = KeyboardDraftBuffer(committedText: source)
        var session = try KeyboardDraftTranslation(draft: draft, settings: .init(), point: point)
        try session.receive(TranslationResult(requestID: session.request.id, text: "UNIT_FIXTURE_ONLY translated 🙂", provider: "UNIT_FIXTURE_ONLY"))
        return (draft, session)
    }
    @Test func compositionNeverLeaksIntoTranslationAndCandidateCannotCommitTwice() throws {
        var draft = KeyboardDraftBuffer(committedText: "已确认")
        try draft.setComposition("nihao")
        #expect(throws: (any Error).self) { try draft.translationSource() }
        #expect(throws: (any Error).self) { try draft.appendCommitted(" ") }
        draft.deleteBackward(); #expect(draft.composition == "niha"); #expect(draft.committedText == "已确认")
        try draft.setComposition("nihao")
        try draft.commitCandidate("你好")
        #expect(try draft.translationSource() == "已确认你好")
        #expect(throws: (any Error).self) { try draft.commitCandidate("你好") }
        #expect(draft.committedText == "已确认你好")
    }
    @Test func completePublicSentencesAndUnicodeDeleteStayInOwnDraft() throws {
        var draft = KeyboardDraftBuffer()
        let pieces = ["你好", "明天晚上八点我们见面吧。", "我今天有点忙，等下再回复你。", "你好！明天 9:30 我们在 LINE 联系。", "这件事情我已经确认了，请放心。", "\n第二段 LINE / https://example.com @public 🙂👍🏽"]
        for piece in pieces { try draft.appendCommitted(piece) }
        #expect(try draft.translationSource() == pieces.joined())
        draft.deleteBackward()
        #expect(draft.committedText.hasSuffix("🙂")) // skin-tone emoji removed as a grapheme
        draft.deleteBackward(); #expect(draft.committedText.hasSuffix(" "))
    }
    @Test func emptyStartMiddleEndAndMultilineInsertionsPreserveHostText() throws {
        let locations: [(String?, String?, Bool)] = [(nil, nil, false), (nil, "已有文字", true), ("前文", "后文", true), ("前文\n第二行", nil, true)]
        for (before, after, hasText) in locations {
            let host = point(before, after, hasText: hasText)
            var (draft, session) = try prepared(at: host)
            #expect(session.decision(draft: draft, settings: .init(), point: host) == .allowed)
            let text = try session.reserveInsertion(draft: &draft, settings: .init(), point: host)
            #expect(session.reservedDecision(draft: draft, settings: .init(), point: host) == .allowed)
            let changed = point((before ?? "") + text, after, id: host.snapshot.documentID, hasText: true)
            try session.markProxyInvocation(draft: draft, settings: .init(), point: host)
            #expect(try session.finishInsertion(draft: &draft, after: changed))
            #expect(draft.committedText.isEmpty && draft.composition.isEmpty)
            #expect(draft.insertionFence == nil && session.phase == .inserted)
            #expect(session.decision(draft: draft, settings: .init(), point: changed) != .allowed)
        }
    }
    @Test func previewRetainsProviderLineBreaks() throws {
        for raw in ["คุณกินอะไร\n", "\r\nWhat are you eating?\r\n", "\nสวัสดี\r\nกินข้าวหรือยัง\u{2029} "] {
            let host = point("前", "后")
            var draft = KeyboardDraftBuffer(committedText: "你吃什么？")
            var session = try KeyboardDraftTranslation(draft: draft, settings: .init(), point: host)
            try session.receive(.init(requestID: session.request.id, text: raw))
            #expect(session.result?.text.utf8.elementsEqual(raw.utf8) == true)
            #expect(try session.reserveInsertion(draft: &draft, settings: .init(), point: host) == raw)
        }
    }
    @Test func selectionAndHiddenNonemptyContextCannotOverwriteExistingContent() throws {
        for host in [point("前", "后", selected: "已选文字"), point(nil, nil, hasText: true), point("", "", hasText: true)] {
            let (draft, session) = try prepared(at: host)
            #expect(session.decision(draft: draft, settings: .init(), point: host) != .allowed)
            #expect(draft.committedText.hasPrefix("你好")); #expect(session.result != nil)
        }
    }
    @Test func unsafeControlCharacterCanBeReviewedButNotInserted() throws {
        let host = point()
        var draft = KeyboardDraftBuffer(committedText: "你好")
        var session = try KeyboardDraftTranslation(draft: draft, settings: .init(), point: host)
        let raw = "Hello\0World"
        try session.receive(.init(requestID: session.request.id, text: raw))
        #expect(session.result?.text == raw)
        #expect(throws: TranslationFailure.self) {
            try session.reserveInsertion(draft: &draft, settings: .init(), point: host)
        }
        #expect(draft.committedText == "你好")
        #expect(draft.insertionFence == nil)
    }
    @Test func cursorChangeCannotAutomaticallyRecoverAfterReturningToSameContext() throws {
        let host = point("前文", "后文")
        var (draft, session) = try prepared(at: host)
        session.invalidateHost()
        #expect(session.decision(draft: draft, settings: .init(), point: host) != .allowed)
        let otherApp = point("前文", "后文")
        #expect(throws: (any Error).self) { try session.rebind(to: otherApp) }
        #expect(session.result != nil && !draft.committedText.isEmpty)
        let explicitCursor = point("前文后", "文", id: host.snapshot.documentID)
        try session.rebind(to: explicitCursor)
        #expect(session.decision(draft: draft, settings: .init(), point: explicitCursor) == .allowed)
        let text = try session.reserveInsertion(draft: &draft, settings: .init(), point: explicitCursor)
        #expect(text == session.result?.text)
    }
    @Test func changingDraftAndRestoringSameTextStillInvalidatesOldResult() throws {
        let host = point()
        var (draft, session) = try prepared(at: host)
        let original = draft.committedText
        try draft.appendCommitted("改"); draft.deleteBackward()
        #expect(draft.committedText == original)
        #expect(session.decision(draft: draft, settings: .init(), point: host) != .allowed)
        session.invalidateHost(); try session.rebind(to: host)
        #expect(session.decision(draft: draft, settings: .init(), point: host) != .allowed)
    }
    @Test func languageToneAndPartialCandidateChangesDoNotEraseDraftButBlockOldPreview() throws {
        let host = point()
        var (draft, session) = try prepared(at: host)
        let original = draft.committedText
        var changed = TranslationSettings(); changed.target = .english
        #expect(session.decision(draft: draft, settings: changed, point: host) != .allowed)
        changed = .init(); changed.tone = .formal
        #expect(session.decision(draft: draft, settings: changed, point: host) != .allowed)
        session.invalidateConfiguration()
        #expect(session.decision(draft: draft, settings: .init(), point: host) != .allowed)
        #expect(throws: (any Error).self) { try session.rebind(to: host) }
        #expect(draft.committedText == original)
        let revision = draft.revision
        try draft.setComposition("", forceRevision: true)
        #expect(draft.revision != revision && draft.committedText == original)
    }
    @Test func cancellationAndLateModelCompletionCannotConsumeDraft() throws {
        let host = point()
        let draft = KeyboardDraftBuffer(committedText: "公开原文")
        var session = try KeyboardDraftTranslation(draft: draft, settings: .init(), point: host)
        session.cancel()
        #expect(throws: TranslationFailure.wrongRequest) {
            try session.receive(TranslationResult(requestID: session.request.id, text: "UNIT_FIXTURE_ONLY"))
        }
        #expect(draft.committedText == "公开原文" && session.result == nil)
    }
    @Test func persistedUnverifiedFencePreventsRetriesAndKeepsSourceAndTranslation() throws {
        let host = point("前文", "后文")
        var (draft, session) = try prepared(at: host)
        let original = draft.committedText
        _ = try session.reserveInsertion(draft: &draft, settings: .init(), point: host)
        #expect(throws: (any Error).self) { try session.reserveInsertion(draft: &draft, settings: .init(), point: host) }
        let unreadable = point(nil, nil, id: host.snapshot.documentID, hasText: true)
        try session.markProxyInvocation(draft: draft, settings: .init(), point: host)
        #expect(try !session.finishInsertion(draft: &draft, after: unreadable))
        #expect(session.phase == .unverified && session.result != nil && draft.committedText == original)
        let recovered = try JSONDecoder().decode(KeyboardDraftBuffer.self, from: JSONEncoder().encode(draft))
        #expect(recovered.insertionFence == session.request.id)
        #expect(throws: (any Error).self) { try recovered.translationSource() }
        var acknowledged = recovered
        acknowledged.acknowledgeUnverifiedInsertion(keepDraft: true)
        #expect(try acknowledged.translationSource() == original)
        #expect(session.decision(draft: acknowledged, settings: .init(), point: host) != .allowed)
        let fresh = try KeyboardDraftTranslation(draft: acknowledged, settings: .init(), point: host)
        #expect(fresh.request.id != session.request.id)
    }
    @Test func storageFailureBeforeProxyCallCanAbortButAfterCallCannotRetry() throws {
        let host = point()
        var (draft, session) = try prepared(at: host)
        _ = try session.reserveInsertion(draft: &draft, settings: .init(), point: host)
        session.abortBeforeInsertion(draft: &draft)
        #expect(draft.insertionFence == nil && session.phase == .preview)
        _ = try session.reserveInsertion(draft: &draft, settings: .init(), point: host)
        try session.markProxyInvocation(draft: draft, settings: .init(), point: host)
        _ = try session.finishInsertion(draft: &draft, after: host) // host may have ignored insertText
        session.abortBeforeInsertion(draft: &draft)
        #expect(draft.insertionFence != nil && session.phase == .unverified)
    }
    @Test func bindingIsRecheckedAfterPersistentReservationBeforeSoleMutation() throws {
        let host = point("前文", "后文")
        var (draft, session) = try prepared(at: host)
        _ = try session.reserveInsertion(draft: &draft, settings: .init(), point: host)
        let changed = point("前文后", "文", id: host.snapshot.documentID)
        #expect(session.reservedDecision(draft: draft, settings: .init(), point: changed) != .allowed)
        session.abortBeforeInsertion(draft: &draft)
        #expect(session.result != nil && draft.insertionFence == nil)
    }
    @Test func fullReadbackIsRequiredBeforeClearingSource() throws {
        let host = point(String(repeating: "前", count: 500), "后文")
        var (draft, session) = try prepared(at: host)
        let text = try session.reserveInsertion(draft: &draft, settings: .init(), point: host)
        // A clipped suffix proves neither the original prefix nor the whole insertion.
        let clipped = point(text, "后文", id: host.snapshot.documentID, hasText: true)
        try session.markProxyInvocation(draft: draft, settings: .init(), point: host)
        #expect(try !session.finishInsertion(draft: &draft, after: clipped))
        #expect(!draft.committedText.isEmpty && draft.hasUnverifiedInsertion)
    }
    @Test func wrongExpiredAndMalformedResultsNeverEnableInsertion() throws {
        let host = point()
        let draft = KeyboardDraftBuffer(committedText: "公开原文")
        for output in ["```json\n{\"translation\":\"hi\"}\n```", "{\"translation\":\"hi\"}", "{\"translation\":", "bad\0text", "bad\u{FFFD}text"] {
            var session = try KeyboardDraftTranslation(draft: draft, settings: .init(), point: host)
            #expect(throws: (any Error).self) { try session.receive(TranslationResult(requestID: session.request.id, text: output)) }
            #expect(session.decision(draft: draft, settings: .init(), point: host) != .allowed)
        }
        var wrong = try KeyboardDraftTranslation(draft: draft, settings: .init(), point: host)
        #expect(throws: TranslationFailure.wrongRequest) { try wrong.receive(TranslationResult(requestID: UUID(), text: "UNIT_FIXTURE_ONLY")) }
        let now = Date()
        var expired = try KeyboardDraftTranslation(draft: draft, settings: .init(), point: host, now: now.addingTimeInterval(-601))
        #expect(throws: TranslationFailure.expired) { try expired.receive(TranslationResult(requestID: expired.request.id, text: "UNIT_FIXTURE_ONLY"), now: now) }
        #expect(draft.committedText == "公开原文")
    }
    @Test func enteringProxyInvocationPermanentlyDisablesSafeToRetryAbort() throws {
        let host = point()
        var (draft, session) = try prepared(at: host)
        _ = try session.reserveInsertion(draft: &draft, settings: .init(), point: host)
        try session.markProxyInvocation(draft: draft, settings: .init(), point: host)
        session.abortBeforeInsertion(draft: &draft)
        #expect(session.phase == .invoked && draft.insertionFence == session.request.id)
        #expect(throws: (any Error).self) { try session.reserveInsertion(draft: &draft, settings: .init(), point: host) }
        #expect(throws: (any Error).self) { try draft.translationSource() }
    }
    @Test func corruptedDecodedPreviewDoesNotBypassValidation() throws {
        let host = point()
        let (draft, session) = try prepared(at: host)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any])
        var result = try #require(object["result"] as? [String: Any])
        result["text"] = ""; object["result"] = result
        let corrupt = try JSONDecoder().decode(KeyboardDraftTranslation.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(corrupt.decision(draft: draft, settings: .init(), point: host) != .allowed)
        #expect(draft.committedText.hasPrefix("你好"))
    }
    @Test func typedCompositionAndFenceSurviveCodableRestoration() throws {
        var draft = KeyboardDraftBuffer(committedText: "已选中文\nLINE 9:30 🙂")
        try draft.setComposition("mingtian")
        let restored = try JSONDecoder().decode(KeyboardDraftBuffer.self, from: JSONEncoder().encode(draft))
        #expect(restored == draft)
        #expect(throws: (any Error).self) { try restored.translationSource() }
        var changed = restored; changed.deleteBackward()
        #expect(changed.composition == "mingtia" && changed.committedText == draft.committedText)
    }
}
