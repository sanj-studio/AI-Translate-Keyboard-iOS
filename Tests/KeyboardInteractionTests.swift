import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// State/host-binding contracts only. Fixture strings never represent a model call
/// or actual Keyboard Extension / UITextDocumentProxy acceptance.
struct KeyboardInteractionTests {
    private func point(_ before: String? = "已有", _ after: String? = "后文", id: UUID? = UUID(),
                       selection: String? = nil, hasText: Bool = true) -> KeyboardInsertionPoint {
        .init(snapshot: .init(documentID: id, before: before, selected: selection, after: after), hasText: hasText)
    }

    @Test func verifiedInsertionKeepsAIInputOnlyAfterSourceHasBeenSafelyCleared() throws {
        let host = point()
        var draft = KeyboardDraftBuffer(committedText: "明天晚上八点见")
        var flow = KeyboardInteraction()
        var translation = try KeyboardDraftTranslation(draft: draft, settings: .init(), point: host)
        try flow.beginTranslation()
        try translation.receive(.init(requestID: translation.request.id, text: "UNIT_FIXTURE_ONLY", provider: "UNIT_FIXTURE_ONLY"))
        try flow.showPreview()
        #expect(flow.state == .translationPreview && draft.committedText == "明天晚上八点见")
        let result = try translation.reserveInsertion(draft: &draft, settings: .init(), point: host)
        try translation.markProxyInvocation(draft: draft, settings: .init(), point: host)
        let after = point("已有" + result, "后文", id: host.snapshot.documentID)
        #expect(try translation.finishInsertion(draft: &draft, after: after))
        try flow.insertionSucceeded()
        #expect(flow.state == .aiComposing)
        #expect(draft.committedText.isEmpty && draft.composition.isEmpty && !draft.hasUnverifiedInsertion)
        #expect(throws: (any Error).self) { try flow.insertionSucceeded() }
        #expect(flow.state == .aiComposing)
        try flow.beginTranslation() // No mode switch before the next message.
        #expect(flow.state == .translating)
        flow.cancelTranslation()
        #expect(flow.state == .aiComposing && draft.committedText.isEmpty)
    }

    @Test func twoConsecutiveVerifiedTranslationsNeedNoModeSwitchAndCannotReuseThePreviousInsertion() throws {
        let identifier = UUID()
        var prefix = "宿主已有文字|"
        var draft = KeyboardDraftBuffer()
        var flow = KeyboardInteraction()
        var lifecycle = KeyboardSessionLifecycle(preferredInput: .aiInput)
        lifecycle.activate(documentID: identifier)
        var settings = TranslationSettings(); settings.target = .english
        let preservedSettings = settings
        var requestIDs = Set<UUID>()
        for (source, output) in [("你好", "OFFLINE_FIXTURE_GREETING"), ("明天见", "OFFLINE_FIXTURE_FAREWELL")] {
            #expect(flow.state == .aiComposing && lifecycle.mode == .aiInput)
            try draft.appendCommitted(source)
            let at = point(prefix, "后文", id: identifier)
            var translation = try KeyboardDraftTranslation(draft: draft, settings: settings, point: at)
            #expect(requestIDs.insert(translation.request.id).inserted)
            try flow.beginTranslation()
            try translation.receive(.init(requestID: translation.request.id, text: output,
                                          provider: "OFFLINE_STATE_CONTRACT_NOT_A_MODEL"))
            try flow.showPreview()
            let text = try translation.reserveInsertion(draft: &draft, settings: settings, point: at)
            try translation.markProxyInvocation(draft: draft, settings: settings, point: at)
            prefix += text
            let after = point(prefix, "后文", id: identifier)
            #expect(try translation.finishInsertion(draft: &draft, after: after))
            try flow.insertionSucceeded(); lifecycle.insertionSucceeded(documentID: identifier)
            #expect(flow.state == .aiComposing && lifecycle.mode == .aiInput)
            #expect(draft.committedText.isEmpty && draft.composition.isEmpty && !draft.hasUnverifiedInsertion)
            #expect(translation.phase == .inserted && settings == preservedSettings)
            #expect(throws: TranslationFailure.self) {
                _ = try translation.reserveInsertion(draft: &draft, settings: settings, point: after)
            }
        }
        #expect(prefix == "宿主已有文字|OFFLINE_FIXTURE_GREETINGOFFLINE_FIXTURE_FAREWELL")
        #expect(requestIDs.count == 2 && flow.state == .aiComposing && lifecycle.mode == .aiInput)
    }

    @Test func cancelledAndFailedRequestsKeepOriginalAndCannotReenterPreviewOrHostEditing() throws {
        for cancelAtPreview in [false, true] {
            let draft = KeyboardDraftBuffer(committedText: "公开原文🙂")
            var flow = KeyboardInteraction()
            try flow.beginTranslation()
            if cancelAtPreview { try flow.showPreview() }
            flow.cancelTranslation()
            #expect(flow.state == .aiComposing && draft.committedText == "公开原文🙂")
            #expect(throws: (any Error).self) { try flow.showPreview() }
            #expect(throws: (any Error).self) { try flow.insertionSucceeded() }
            try flow.beginTranslation()
            flow.translationFailed()
            #expect(flow.state == .aiComposing && draft.committedText == "公开原文🙂")
        }
    }

    @Test func lateCancelOrFailureDoesNotRetargetHostKeysToAnOldAIDraft() throws {
        var flow = KeyboardInteraction()
        try flow.beginTranslation(); try flow.showPreview(); try flow.insertionSucceeded()
        #expect(flow.state == .aiComposing)
        // Host editing still works, but requires this explicit user choice.
        try flow.enterHostEditing()
        flow.translationFailed(); flow.cancelTranslation()
        #expect(flow.state == .hostEditing)
        #expect(throws: (any Error).self) { try flow.showPreview() }
        #expect(flow.state == .hostEditing)
    }

    @Test func unresolvedPhoneticTextCannotChangeItsDestinationSilently() throws {
        var ai = KeyboardInteraction()
        var draft = KeyboardDraftBuffer(committedText: "已选中文")
        try draft.setComposition("mingtian")
        try ai.enterHostEditing(hasUnconfirmedAIComposition: draft.hasUnconfirmedComposition)
        #expect(ai.state == .hostEditing)
        #expect(draft.composition == "mingtian" && draft.committedText == "已选中文")
        var host = KeyboardInteraction(state: .hostEditing)
        #expect(throws: (any Error).self) { try host.beginAIComposition(hasPendingHostComposition: true) }
        #expect(host.state == .hostEditing)
        try host.beginAIComposition(hasPendingHostComposition: false)
        #expect(host.state == .aiComposing)
    }

    @Test func activeRequestCannotBeDuplicatedOrBypassedByAnEditingModeToggle() throws {
        var flow = KeyboardInteraction()
        try flow.beginTranslation()
        #expect(throws: (any Error).self) { try flow.beginTranslation() }
        #expect(throws: (any Error).self) { try flow.enterHostEditing() }
        #expect(throws: (any Error).self) { try flow.beginAIComposition() }
        try flow.showPreview()
        #expect(throws: (any Error).self) { try flow.beginTranslation() }
        #expect(throws: (any Error).self) { try flow.enterHostEditing() }
        flow.cancelTranslation()
        try flow.enterHostEditing()
        #expect(flow.state == .hostEditing)
    }

    @Test func hostCompositionRejectsCursorSelectionAndDocumentChangesWithoutConsumingSpelling() throws {
        let original = point()
        let anchor = try HostEditingAnchor(point: original)
        let uncommitted = PinyinCompositionState(pinyin: "mingtian")
        #expect(anchor.decision(at: original) == .allowed)
        let cursorMoved = point("已有后", "文", id: original.snapshot.documentID)
        let selected = point("已有", "后文", id: original.snapshot.documentID, selection: "选区")
        let anotherField = point("已有", "后文")
        let hidden = point(nil, nil, id: original.snapshot.documentID)
        for changed in [cursorMoved, selected, anotherField, hidden] {
            #expect(anchor.decision(at: changed) != .allowed)
            #expect(uncommitted.pinyin == "mingtian")
        }
    }

    @Test func hostDisappearanceRequiresExplicitSameFieldReconfirmationEvenWhenTextMatches() throws {
        let original = point()
        var anchor = try HostEditingAnchor(point: original)
        anchor.invalidate()
        #expect(anchor.decision(at: original) != .allowed)
        #expect(throws: (any Error).self) { try anchor.rebind(to: point()) }
        #expect(anchor.invalidated)
        let newCursor = point("已", "有后文", id: original.snapshot.documentID)
        try anchor.rebind(to: newCursor)
        #expect(anchor.decision(at: newCursor) == .allowed)
        #expect(anchor.decision(at: original) != .allowed)
    }

    @Test func hiddenNonemptyContextAndSelectionsFailClosedButRealEmptyFieldIsAllowed() throws {
        for unsafe in [point(nil, nil), point("", ""), point(selection: "明确选区")] {
            #expect(throws: (any Error).self) { try HostEditingAnchor(point: unsafe) }
        }
        let empty = point(nil, nil, hasText: false)
        #expect(try HostEditingAnchor(point: empty).decision(at: empty) == .allowed)
        // A readable bounded window is sufficient for insertion, never whole-field deletion.
        let window = point(String(repeating: "前", count: 500), nil)
        let anchor = try HostEditingAnchor(point: window)
        #expect(anchor.decision(at: window) == .allowed)
        let clipped = point(String(repeating: "前", count: 499), nil, id: window.snapshot.documentID)
        #expect(anchor.decision(at: clipped) != .allowed)
    }
}
