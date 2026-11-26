#if !SWIFT_PACKAGE && canImport(UIKit)
import Foundation
import UIKit
import Testing
@testable import AIChatTranslator

/// Executes the same coordinator compiled into App and Keyboard Extension, using
/// an actual bundled decoder/dictionary and a host-boundary spy. Model results are
/// conspicuous local fixtures: these are NOT physical keyboard UI or model passes.
@MainActor @Suite(.serialized) struct StandaloneCoordinatorV072Tests {
    @MainActor private final class HostProxy: NSObject, UITextDocumentProxy {
        var text: String
        var cursor: Int
        var selection: NSRange?
        var documentIdentifier = UUID()
        var returnKeyType: UIReturnKeyType = .default
        var reflectsWrites = true
        var contextsReadable = true
        var inserts: [String] = []
        var deletions = 0
        var movements: [Int] = []
        var markedWrites: [String] = []
        var unmarks = 0
        init(_ text: String = "前|后", cursor: Int = 1) {
            self.text = text; self.cursor = cursor
            super.init()
        }
        var hasText: Bool { !text.isEmpty }
        var documentInputMode: UITextInputMode? { nil }
        var documentContextBeforeInput: String? {
            guard contextsReadable else { return nil }
            return (text as NSString).substring(to: selection?.location ?? cursor)
        }
        var documentContextAfterInput: String? {
            guard contextsReadable else { return nil }
            let location = selection.map(NSMaxRange) ?? cursor
            return (text as NSString).substring(from: location)
        }
        var selectedText: String? {
            guard let selection, selection.length > 0 else { return nil }
            return (text as NSString).substring(with: selection)
        }
        var point: KeyboardInsertionPoint {
            .init(snapshot: .init(documentID: documentIdentifier, before: documentContextBeforeInput,
                                 selected: selectedText, after: documentContextAfterInput), hasText: hasText)
        }
        func insertText(_ value: String) {
            inserts.append(value)
            guard reflectsWrites else { return }
            let range = selection ?? NSRange(location: cursor, length: 0)
            text = (text as NSString).replacingCharacters(in: range, with: value)
            cursor = range.location + (value as NSString).length; selection = nil
        }
        func deleteBackward() {
            deletions += 1
            if let selected = selection, selected.length > 0 {
                text = (text as NSString).replacingCharacters(in: selected, with: "")
                cursor = selected.location; selection = nil
            } else if cursor > 0 {
                let range = (text as NSString).rangeOfComposedCharacterSequence(at: cursor - 1)
                text = (text as NSString).replacingCharacters(in: range, with: "")
                cursor = range.location
            }
        }
        func adjustTextPosition(byCharacterOffset offset: Int) {
            movements.append(offset); selection = nil
            cursor = max(0, min((text as NSString).length, cursor + offset))
        }
        func setMarkedText(_ markedText: String, selectedRange: NSRange) { markedWrites.append(markedText) }
        func unmarkText() { unmarks += 1 }
    }

    private func withStore(_ action: (KeyboardDraftStore, URL) throws -> Void) throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"),
                                      "Hosted App must include the real production dictionary")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("v072-coordinator-fixture-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try KeyboardDraftStore(directory: directory)
        try store.saveInputPreference(.aiInput)
        try action(store, dictionary)
    }
    private func coordinator(_ proxy: @escaping () -> (any UITextDocumentProxy)?, store: KeyboardDraftStore,
                             dictionary: URL) -> StandaloneKeyboardCoordinator {
        // false prevents any access-only Keychain/production App Group connection
        // read. Local input, persistence and explicit preview insertion still run.
        let model = StandaloneKeyboardCoordinator(proxy: proxy, fullAccess: { false },
                                                  localStore: store, dictionaryURL: dictionary)
        if (try? store.loadInputPreference()) == .aiInput { model.beginAIComposition() }
        return model
    }
    private func typePinyin(_ value: String, on model: StandaloneKeyboardCoordinator) {
        for key in value { model.type(String(key)) }
    }
    private func chooseGreeting(on model: StandaloneKeyboardCoordinator) throws {
        typePinyin("nihao", on: model)
        #expect(model.compositionText == "nihao")
        #expect(model.candidates.first?.text == "你好")
        model.choose(0, generation: model.candidateGeneration)
    }
    @Test func deletingACommittedGreetingInvalidatesCandidatePresentationWithoutClearingHost() throws {
        try withStore { store, dictionary in
            let host = HostProxy("", cursor: 0)
            let model = coordinator({ host }, store: store, dictionary: dictionary)
            model.enterHostEditing()
            typePinyin("nihao", on: model)
            let generation = model.candidateGeneration
            let choice = try #require(model.candidatePresentationPage(offset: 0, limit: 24, generation: generation)
                .first { $0.text == "你好" })
            model.choose(choice.index, generation: generation)
            #expect(host.text == "你好")
            let old = model.candidateGeneration
            model.backspace()
            #expect(host.text == "你" && model.compositionText.isEmpty)
            #expect(model.candidateCount == 0 && model.predictions.isEmpty)
            #expect(model.candidatePresentationPage(offset: 0, limit: 24, generation: old).isEmpty)
            #expect(KeyboardCandidateDisclosure(isExpanded: true, hasCandidates: model.candidateCount > 0).action == .dismissKeyboard)
            model.prepareForHostDisappearance()
            model.deactivate()
            model.activate()
            #expect(host.text == "你" && model.settings.target == .thai)
        }
    }

    private func prepareExplicitFixturePreview(_ model: StandaloneKeyboardCoordinator,
                                               host: HostProxy, text: String = "UNIT_FIXTURE_ONLY") throws {
        var preview = try KeyboardDraftTranslation(draft: model.draft, settings: model.requestSettings, point: host.point)
        try preview.receive(.init(requestID: preview.request.id, text: text, provider: "UNIT_FIXTURE_ONLY_NOT_A_MODEL"))
        model.session = preview
        try model.interaction.beginTranslation(); try model.interaction.showPreview()
        #expect(model.insertionDecision == .allowed)
    }

    @Test func confirmKeepsAIThenExplicitHostChoiceEnablesBackspaceCursorAndLiteralKeys() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            let model = coordinator({ host }, store: store, dictionary: dictionary)
            try chooseGreeting(on: model)
            #expect(model.draft.committedText == "你好" && host.inserts.isEmpty && host.text == "前|后")
            try prepareExplicitFixturePreview(model, host: host)
            #expect(host.inserts.isEmpty) // Preview alone has no host effect.
            model.insert()
            #expect(model.state == .aiComposing && model.session == nil)
            #expect(model.draft.committedText.isEmpty && model.draft.composition.isEmpty)
            #expect(host.text == "前UNIT_FIXTURE_ONLY|后" && host.inserts == ["UNIT_FIXTURE_ONLY"])
            #expect(try store.load()?.interactionState == .aiComposing)
            model.insert()
            #expect(host.inserts == ["UNIT_FIXTURE_ONLY"])
            // Insertion completes the AI draft; only the user's explicit mode
            // choice below may route subsequent editing keys into the host.
            model.backspace()
            #expect(host.deletions == 0 && host.text == "前UNIT_FIXTURE_ONLY|后")
            model.enterHostEditing()
            #expect(model.state == .hostEditing)
            model.backspace()
            #expect(host.deletions == 1 && host.text == "前UNIT_FIXTURE_ONL|后")
            #expect(model.draft.committedText.isEmpty)
            model.moveCursor(-1)
            #expect(host.movements == [-1])
            model.toggleEnglish(); model.type("X"); model.space(); model.newline(); model.type("!")
            #expect(host.text == "前UNIT_FIXTURE_ONX \n!L|后")
            #expect(host.inserts == ["UNIT_FIXTURE_ONLY", "X", " ", "\n", "!"])
            #expect(model.state == .hostEditing && model.draft.committedText.isEmpty)
            #expect(host.markedWrites.isEmpty && host.unmarks == 0)
        }
    }

    @Test func hostCandidatesCommitOnceAndCursorChangeRetainsUnconfirmedPinyin() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            let model = coordinator({ host }, store: store, dictionary: dictionary)
            model.enterHostEditing()
            typePinyin("nihao", on: model)
            #expect(host.text == "前|后" && host.inserts.isEmpty && model.draft.committedText.isEmpty)
            let chosenGeneration = model.candidateGeneration
            #expect(model.candidates.first?.text == "你好")
            model.choose(0, generation: chosenGeneration)
            #expect(host.text == "前你好|后" && model.hostComposition.isEmpty)
            model.choose(0, generation: chosenGeneration)
            #expect(host.inserts == ["你好"])
            typePinyin("mingtian", on: model)
            host.cursor = 0; model.hostChanged()
            model.choose(0, generation: model.candidateGeneration)
            #expect(host.inserts == ["你好"] && model.hostComposition == "mingtian")
            #expect(model.hostNeedsRebind)
            model.moveCursor(1)
            #expect(host.movements.isEmpty && model.hostComposition == "mingtian")
            model.rebindHostComposition()
            #expect(!model.hostNeedsRebind)
            #expect(model.candidates.first?.text == "明天")
            model.choose(0, generation: model.candidateGeneration)
            #expect(host.text == "明天前你好|后" && host.inserts == ["你好", "明天"])
            #expect(model.draft.committedText.isEmpty && model.hostComposition.isEmpty)
        }
    }

    @Test func switchingToDirectInputParksPartiallySelectedAIPinyinAcrossRecreation() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            let model = coordinator({ host }, store: store, dictionary: dictionary)
            try chooseGreeting(on: model)
            typePinyin("nihao", on: model)
            let partial = try #require(model.candidatePresentationPage(offset: 0, limit: 128,
                generation: model.candidateGeneration).first { $0.text == "你" })
            model.choose(partial.index, generation: model.candidateGeneration)
            let draft = model.draft
            let saved = try #require(store.load()?.pinyin)
            #expect(draft.committedText == "你好" && draft.hasUnconfirmedComposition && !saved.choices.isEmpty)
            model.enterHostEditing()
            #expect(model.state == .hostEditing && model.compositionText.isEmpty)
            #expect(host.inserts.isEmpty && model.draft == draft)
            model.deactivate()

            let reopened = coordinator({ host }, store: store, dictionary: dictionary)
            reopened.activate()
            #expect(reopened.state == .hostEditing && reopened.compositionText.isEmpty)
            typePinyin("mingtian", on: reopened)
            reopened.choose(0, generation: reopened.candidateGeneration)
            #expect(host.inserts == ["明天"] && reopened.draft == draft)
            reopened.beginAIComposition()
            #expect(reopened.state == .aiComposing && reopened.compositionText == draft.composition)
            #expect(try store.load()?.pinyin == saved)
            #expect(host.inserts == ["明天"])
        }
    }

    @Test func returningToAIThenCancelAndClearAffectOnlyInternalOwnedDraft() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            let model = coordinator({ host }, store: store, dictionary: dictionary)
            try chooseGreeting(on: model)
            try prepareExplicitFixturePreview(model, host: host)
            model.insert()
            let insertedHost = host.text, insertionCount = host.inserts.count
            model.beginAIComposition()
            #expect(model.state == .aiComposing && model.draft.committedText.isEmpty && !model.canTranslate)
            try chooseGreeting(on: model)
            #expect(model.draft.committedText == "你好" && host.text == insertedHost)
            try prepareExplicitFixturePreview(model, host: host)
            model.cancel()
            #expect(model.state == .aiComposing && model.session == nil && model.draft.committedText == "你好")
            #expect(host.text == insertedHost && host.inserts.count == insertionCount)
            model.clearDraft()
            #expect(model.draft.committedText.isEmpty && model.draft.composition.isEmpty && !model.canTranslate)
            #expect(host.text == insertedHost && host.deletions == 0 && host.inserts.count == insertionCount)
            typePinyin("mingtian", on: model)
            #expect(model.compositionText == "mingtian" && !model.canTranslate)
            model.clearDraft()
            #expect(model.compositionText.isEmpty && host.text == insertedHost)
        }
    }

    @Test func storedHostChoiceSurvivesWhileConsumedWriteNeedsExplicitAcknowledgementBeforeOneRetry() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            try store.save(.init(buffer: .init(), pinyin: nil, englishMode: true, interactionState: .hostEditing))
            let first = coordinator({ host }, store: store, dictionary: dictionary)
            #expect(first.state == .aiComposing && host.inserts.isEmpty)
            first.enterHostEditing()
            #expect(first.state == .hostEditing)
            first.type("A"); first.backspace(); first.deactivate()
            #expect(host.text == "前|后" && first.draft.committedText.isEmpty)
            let restored = coordinator({ host }, store: store, dictionary: dictionary)
            restored.activate()
            #expect(restored.state == .hostEditing && host.text == "前|后")
            restored.type("B")
            #expect(restored.state == .hostEditing && host.text == "前B|后")
            let token = UUID()
            try store.save(.init(buffer: .init(), pinyin: nil, englishMode: true, interactionState: .hostEditing,
                                 hostDocumentID: host.documentIdentifier,
                                 hostPendingInput: .init(text: "待核对", documentID: host.documentIdentifier, token: token, invoked: true)))
            let recoveredFence = coordinator({ host }, store: store, dictionary: dictionary)
            recoveredFence.activate()
            #expect(recoveredFence.state == .hostEditing && recoveredFence.canShowHostPendingText)
            let before = host.text, inserts = host.inserts.count, deletes = host.deletions
            recoveredFence.type("X"); recoveredFence.backspace(); recoveredFence.retryHostInput(token: token)
            #expect(host.text == before && host.inserts.count == inserts && host.deletions == deletes)
            #expect(recoveredFence.hostPendingInput?.invoked == true)
            recoveredFence.acknowledgeHostInput(wasInserted: false, token: token)
            let reviewed = try #require(recoveredFence.hostPendingInput)
            #expect(!reviewed.invoked && reviewed.token != token)
            recoveredFence.retryHostInput(token: reviewed.token)
            #expect(host.text == "前B待核对|后" && host.inserts.count == inserts + 1)
            #expect(recoveredFence.hostPendingInput == nil && recoveredFence.state == .hostEditing)
            recoveredFence.retryHostInput(token: reviewed.token)
            #expect(host.inserts.count == inserts + 1)
        }
    }

    @Test func unverifiedTranslationInsertionKeepsSourceAndFenceWithoutRepeatedWrite() throws {
        try withStore { store, dictionary in
            let host = HostProxy(); host.reflectsWrites = false
            let model = coordinator({ host }, store: store, dictionary: dictionary)
            try chooseGreeting(on: model)
            try prepareExplicitFixturePreview(model, host: host)
            model.insert()
            #expect(model.draft.committedText == "你好" && model.draft.hasUnverifiedInsertion)
            #expect(model.state == .translationPreview && host.text == "前|后")
            #expect(host.inserts == ["UNIT_FIXTURE_ONLY"])
            model.insert(); model.backspace()
            #expect(host.inserts == ["UNIT_FIXTURE_ONLY"] && host.deletions == 0)
            model.cancel(); model.clearDraft()
            #expect(model.draft.committedText == "你好" && model.draft.hasUnverifiedInsertion && !model.canTranslate)
            #expect(try store.load()?.buffer.committedText == "你好")
            #expect(try store.load()?.buffer.hasUnverifiedInsertion == true)
        }
    }

    @Test func missingProxyAndUnavailableTranslationPreserveChineseWithoutWritingHost() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            var attached: HostProxy? = host
            let model = coordinator({ attached }, store: store, dictionary: dictionary)
            try chooseGreeting(on: model)
            model.translate() // Full Access is explicitly false: no credential/model path.
            #expect(model.state == .aiComposing && model.draft.committedText == "你好" && host.inserts.isEmpty)
            try prepareExplicitFixturePreview(model, host: host)
            attached = nil; model.hostChanged(); model.insert()
            #expect(model.draft.committedText == "你好" && !model.draft.hasUnverifiedInsertion)
            #expect(model.session?.result != nil && host.inserts.isEmpty && host.text == "前|后")
            model.cancel()
            #expect(model.state == .aiComposing && model.draft.committedText == "你好")
        }
    }

    @Test func oldHostCompositionCannotCommitIntoAnotherDocumentAfterRestart() throws {
        try withStore { store, dictionary in
            let original = HostProxy(), other = HostProxy("其他|文本", cursor: 2)
            var attached = original
            let model = coordinator({ attached }, store: store, dictionary: dictionary)
            model.enterHostEditing(); typePinyin("nihao", on: model)
            attached = other; model.hostChanged()
            model.choose(0, generation: model.candidateGeneration); model.rebindHostComposition()
            #expect(model.state == .hostEditing && model.hostComposition == "nihao" && model.hostNeedsRebind)
            #expect(model.compositionText.isEmpty && model.candidateCount == 0)
            let persistedOwner1 = try store.load()?.hostDocumentID
            #expect(persistedOwner1 == original.documentIdentifier)
            model.rebindHostComposition(); model.choose(0, generation: model.candidateGeneration)
            #expect(original.inserts.isEmpty && other.inserts.isEmpty && model.hostComposition == "nihao")
            #expect(original.inserts.isEmpty && other.inserts.isEmpty)
            model.deactivate()
            let recovered = coordinator({ attached }, store: store, dictionary: dictionary)
            #expect(recovered.state == .hostEditing && recovered.hostComposition == "nihao")
            recovered.activate()
            #expect(recovered.state == .hostEditing && recovered.hostNeedsRebind)
            #expect(recovered.compositionText.isEmpty && recovered.candidateCount == 0 && recovered.fixedText.isEmpty)
            let persistedOwner2 = try store.load()?.hostDocumentID
            #expect(persistedOwner2 == original.documentIdentifier)
            recovered.rebindHostComposition(); recovered.choose(0, generation: recovered.candidateGeneration)
            #expect(original.inserts.isEmpty && other.inserts.isEmpty && recovered.hostComposition == "nihao")
            attached = original; recovered.hostChanged()
            #expect(recovered.state == .hostEditing && recovered.hostNeedsRebind)
            recovered.rebindHostComposition()
            recovered.choose(0, generation: recovered.candidateGeneration)
            #expect(original.text == "前你好|后" && other.text == "其他|文本")
            #expect(recovered.hostComposition.isEmpty && recovered.draft.committedText.isEmpty)
        }
    }

    @Test func foreignHostCanDeleteOldLocalSpellingWithoutAdoptingItOrDeletingEitherHost() throws {
        try withStore { store, dictionary in
            let original = HostProxy(), other = HostProxy("其他|文本", cursor: 2)
            var attached = original
            let model = coordinator({ attached }, store: store, dictionary: dictionary)
            model.enterHostEditing(); typePinyin("nihao", on: model); model.deactivate()
            attached = other
            let recovered = coordinator({ attached }, store: store, dictionary: dictionary)
            #expect(recovered.state == .hostEditing && recovered.hostComposition == "nihao")
            recovered.activate()
            #expect(recovered.state == .hostEditing && recovered.hostNeedsRebind)
            #expect(recovered.compositionText.isEmpty && recovered.candidateCount == 0)
            let persistedOwner3 = try store.load()?.hostDocumentID
            #expect(persistedOwner3 == original.documentIdentifier)
            recovered.rebindHostComposition(); recovered.choose(0, generation: recovered.candidateGeneration)
            #expect(recovered.hostComposition == "nihao" && original.inserts.isEmpty && other.inserts.isEmpty)
            for _ in 0..<5 { recovered.backspace() }
            #expect(recovered.hostComposition.isEmpty && recovered.draft.committedText.isEmpty)
            #expect(original.text == "前|后" && other.text == "其他|文本")
            #expect(original.inserts.isEmpty && other.inserts.isEmpty && original.deletions == 0 && other.deletions == 0)
        }
    }

    @Test func hostNewlineDoesNotInvokeASendStyleReturnKey() throws {
        try withStore { store, dictionary in
            let host = HostProxy(); host.returnKeyType = .send
            let model = coordinator({ host }, store: store, dictionary: dictionary)
            model.enterHostEditing(); model.newline()
            #expect(host.inserts.isEmpty && host.text == "前|后")
            host.returnKeyType = .default; model.newline()
            #expect(host.inserts == ["\n"] && host.text == "前\n|后")
            #expect(model.draft.committedText.isEmpty)
        }
    }

    @Test func unavailableDecoderKeepsPartialChoicesAndBackspaceEditsOnlyPendingHostSpelling() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            let decoder = try LocalPinyinEngine(dictionaryURL: dictionary)
            #expect(decoder.typeASCII("nihao"))
            let partial = try #require(decoder.candidates.first { $0.text == "你" })
            #expect(decoder.chooseCandidate(at: partial.index) == nil)
            let spelling = decoder.compositionState()
            #expect(spelling.pinyin == "nihao" && !spelling.choices.isEmpty)
            let ownedAI = KeyboardDraftBuffer(committedText: "原 AI 草稿🙂")
            try store.save(.init(buffer: ownedAI, pinyin: nil, englishMode: false,
                                 interactionState: .hostEditing, hostPinyin: spelling,
                                 hostDocumentID: host.documentIdentifier))
            let missingDictionary = store.directory.appendingPathComponent("missing-dictionary.dat")
            let unavailable = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false },
                                                             localStore: store, dictionaryURL: missingDictionary)
            #expect(unavailable.state == .hostEditing && unavailable.hostComposition == "nihao")
            unavailable.deactivate()
            #expect(try store.load()?.hostPinyin == spelling)
            #expect(try store.load()?.buffer == ownedAI)
            unavailable.activate()
            #expect(unavailable.state == .hostEditing && unavailable.draft == ownedAI)
            unavailable.enterHostEditing()
            #expect(unavailable.state == .hostEditing && unavailable.hostComposition == "nihao")
            unavailable.backspace()
            #expect(host.text == "前|后" && host.deletions == 0 && host.inserts.isEmpty)
            #expect(unavailable.hostComposition == "niha")
            #expect(unavailable.draft == ownedAI)
            #expect(try store.load()?.hostPinyin?.pinyin == "niha")
            #expect(try store.load()?.buffer == ownedAI)
        }
    }

    @Test func losingFocusBeforeLiteralKeyKeepsOwnedTextAndRequiresOneExplicitRetry() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            var active = true
            let model = coordinator({ active ? host : nil }, store: store, dictionary: dictionary)
            model.enterHostEditing(); model.toggleEnglish()
            #expect(model.state == .hostEditing && model.english)
            active = false
            model.type("X")
            let pending = try #require(model.hostPendingInput)
            #expect(pending.text == "X" && !pending.invoked)
            #expect(pending.documentID == host.documentIdentifier)
            #expect(host.inserts.isEmpty && host.text == "前|后")
            #expect(model.draft.committedText.isEmpty)
            #expect(try store.load()?.hostPendingInput == pending)
            active = true
            model.activate()
            #expect(host.inserts.isEmpty && host.text == "前|后")
            #expect(model.hostPendingInput == pending)
            model.retryHostInput(token: pending.token)
            #expect(host.inserts == ["X"] && host.text == "前X|后")
            #expect(model.hostPendingInput == nil && model.draft.committedText.isEmpty)
            model.retryHostInput(token: pending.token)
            #expect(host.inserts == ["X"])
        }
    }

    @Test func candidatePresentationReadsBeyondSixWithoutPagingAndPreservesSpaceChoice() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            let model = coordinator({ host }, store: store, dictionary: dictionary)
            let reference = try LocalPinyinEngine(dictionaryURL: dictionary)
            #expect(reference.typeASCII("ni"))
            typePinyin("ni", on: model)
            #expect(model.candidateCount > 6)
            model.nextCandidate()
            #expect(model.page == 1)
            let generation = model.candidateGeneration, draft = model.draft, notice = model.notice
            let candidates = model.candidates, saved = try store.load()
            let page = model.candidatePresentationPage(offset: 6, limit: 12, generation: generation)
            #expect(page == reference.candidatePage(offset: 6, limit: 12))
            #expect(page.first?.index == 6)
            #expect(model.candidatePresentationPage(offset: 0, limit: Int.max, generation: generation) ==
                    reference.candidatePage(offset: 0, limit: 128))
            #expect(model.candidatePresentationPage(offset: -1, limit: 6, generation: generation).isEmpty)
            #expect(model.candidatePresentationPage(offset: 0, limit: 0, generation: generation).isEmpty)
            #expect(model.candidatePresentationPage(offset: Int.max, limit: Int.max, generation: generation).isEmpty)
            #expect(model.page == 1 && model.candidateGeneration == generation)
            #expect(model.draft == draft && model.notice == notice && model.candidates == candidates)
            #expect(model.state == .aiComposing && model.session == nil)
            #expect(try store.load() == saved)
            #expect(host.text == "前|后" && host.inserts.isEmpty && host.deletions == 0 && host.movements.isEmpty)
            let expected = try #require(reference.chooseCandidate(at: 0))
            model.space() // Space confirms the overall first candidate, independent of browsing position.
            #expect(model.draft.committedText == expected && model.compositionText.isEmpty)
            #expect(host.text == "前|后" && host.inserts.isEmpty)
        }
    }

    @Test func candidatePresentationRejectsStaleGenerationAndUnsynchronizedSpellingWithoutMutation() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            let model = coordinator({ host }, store: store, dictionary: dictionary)
            typePinyin("ni", on: model)
            let oldGeneration = model.candidateGeneration
            let oldCandidate = try #require(model.candidatePresentationPage(offset: 6, limit: 6,
                                                                            generation: oldGeneration).first)
            typePinyin("hao", on: model)
            #expect(model.compositionText == "nihao" && model.candidateGeneration != oldGeneration)
            let draft = model.draft, generation = model.candidateGeneration, notice = model.notice
            #expect(model.candidatePresentationPage(offset: 0, limit: 128, generation: oldGeneration).isEmpty)
            model.choose(oldCandidate.index, generation: oldGeneration)
            #expect(model.draft == draft && model.candidateGeneration == generation && model.notice == notice)
            #expect(host.inserts.isEmpty && host.deletions == 0 && host.text == "前|后")
            // Exercise the read guard without invoking the coordinator's mutating sync/error helper.
            try model.draft.setComposition("mingtian")
            let unsynchronized = model.draft
            #expect(model.candidatePresentationPage(offset: 0, limit: 128, generation: generation).isEmpty)
            #expect(model.draft == unsynchronized && model.candidateGeneration == generation && model.notice == notice)
            #expect(model.page == 0 && model.session == nil && host.inserts.isEmpty)
        }
    }

    @Test func recentModeWaitsForManualPasteAndReceiveLanguageNeverChangesSendSettings() throws {
        try withStore { store, dictionary in
            let host = HostProxy(); var selections = 0
            let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false },
                localStore: store, dictionaryURL: dictionary, userSelectedRecent: { selections += 1 })
            model.activate(); model.beginAIComposition()
            typePinyin("nihao", on: model)
            let source = model.draft, originalSend = model.settings.target
            model.refresh(); #expect(selections == 0)
            model.enterRecentReplies(); #expect(selections == 0)
            model.refresh(); model.deactivate(); model.activate(); #expect(selections == 0)
            model.enterRecentReplies(); #expect(selections == 0)
            model.selectLanguage(.english)
            #expect(model.settings.receiveTarget == .english && model.recent.direction.target == .english)
            #expect(model.settings.target == originalSend && model.draft == source && model.draft.composition == "nihao")
            let savedReceiveTarget = try store.loadSettings()?.receiveTarget
            #expect(savedReceiveTarget == .english)
            model.leaveRecentReplies()
            #expect(host.text == "前|后" && host.inserts.isEmpty && host.deletions == 0 && host.movements.isEmpty)
        }
    }

    @Test func recentModeNeverTouchesHostOrSendingDraftAndKeepsPendingPinyin() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            let model = coordinator({ host }, store: store, dictionary: dictionary)
            typePinyin("nihao", on: model)
            let draft = model.draft, generation = model.candidateGeneration, saved = try store.load()
            model.enterRecentReplies()
            #expect(model.recentMode && model.state == .aiComposing)
            model.type("x"); model.choose(0); model.backspace(); model.space(); model.newline()
            model.moveCursor(1); model.clearDraft(); model.insert(); model.enterHostEditing(); model.beginAIComposition()
            #expect(model.draft == draft && model.compositionText == "nihao" && model.candidateGeneration == generation)
            #expect(try store.load() == saved)
            #expect(host.inserts.isEmpty && host.deletions == 0 && host.movements.isEmpty)
            model.leaveRecentReplies(); model.choose(0, generation: generation)
            #expect(model.draft.committedText == "你好" && model.compositionText.isEmpty)
            model.enterHostEditing(); typePinyin("mingtian", on: model)
            let hostSpelling = model.hostComposition, before = host.text
            model.enterRecentReplies(); model.type("x"); model.backspace(); model.choose(0); model.insert()
            #expect(model.hostComposition == hostSpelling && model.state == .hostEditing && host.text == before)
            #expect(host.inserts.isEmpty && host.deletions == 0)
            model.leaveRecentReplies(); model.choose(0, generation: model.candidateGeneration)
            #expect(host.inserts == ["明天"] && model.draft.committedText == "你好")
        }
    }

    @Test func candidatePresentationPreservesHostAndReadsExistingPredictionIndices() throws {
        try withStore { store, dictionary in
            let host = HostProxy()
            let model = coordinator({ host }, store: store, dictionary: dictionary)
            let reference = try LocalPinyinEngine(dictionaryURL: dictionary)
            model.enterHostEditing(); typePinyin("ni", on: model)
            #expect(reference.typeASCII("ni"))
            model.nextCandidate()
            let generation = model.candidateGeneration, notice = model.notice, saved = try store.load()
            let draft = model.draft, spelling = model.hostComposition
            #expect(model.candidatePresentationPage(offset: 6, limit: 24, generation: generation) ==
                    reference.candidatePage(offset: 6, limit: 24))
            #expect(model.page == 1 && model.candidateGeneration == generation && model.notice == notice)
            #expect(model.hostComposition == spelling && model.draft == draft && !model.hostNeedsRebind)
            #expect(try store.load() == saved)
            #expect(host.inserts.isEmpty && host.deletions == 0 && host.movements.isEmpty && host.cursor == 1)
            let expected = try #require(reference.chooseCandidate(at: 0))
            model.space()
            #expect(host.inserts == [expected] && host.text == "前" + expected + "|后")
            typePinyin("women", on: model)
            #expect(model.candidates.first?.text == "我们")
            model.choose(0, generation: model.candidateGeneration)
            #expect(model.compositionText.isEmpty && !model.predictions.isEmpty)
            let predictions = model.predictions, predictionGeneration = model.candidateGeneration
            let expectedPage = predictions.enumerated().dropFirst(1).prefix(8).map {
                PinyinCandidate(index: $0.offset, text: $0.element)
            }
            let before = host.text, inserts = host.inserts, predictionNotice = model.notice
            #expect(model.candidatePresentationPage(offset: 1, limit: 8, generation: predictionGeneration) == expectedPage)
            #expect(model.candidatePresentationPage(offset: Int.max, limit: Int.max, generation: predictionGeneration).isEmpty)
            #expect(model.predictions == predictions && model.candidateGeneration == predictionGeneration)
            #expect(model.notice == predictionNotice && model.page == 0 && model.state == .hostEditing)
            #expect(host.text == before && host.inserts == inserts && host.deletions == 0 && host.movements.isEmpty)
            host.cursor = 0; model.hostChanged()
            #expect(model.candidatePresentationPage(offset: 0, limit: 8, generation: predictionGeneration).isEmpty)
        }
    }
}
#endif
