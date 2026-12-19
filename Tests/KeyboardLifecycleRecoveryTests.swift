import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct KeyboardLifecycleRecoveryTests {
    @Test func crossHostBackgroundNotificationDoesNotDeactivateActiveZaloInstance() {
        let zaloContext = NSObject()
        let grabContext = NSObject()
        var state = KeyboardHostActivationState()

        let appear = state.viewWillAppear()
        #expect(state.hostIsActive && appear.shouldActivate && appear.shouldStartTimer)

        // Grab finishes entering background after Zalo has returned to foreground.
        let matchesGrab = KeyboardHostActivationState.matchesExtensionHost(grabContext, ownContext: zaloContext)
        #expect(!matchesGrab)
        let ignored = state.hostDidEnterBackground(matchesOwnHost: matchesGrab)
        #expect(state.hostIsActive)
        #expect(!ignored.shouldDeactivate && !ignored.shouldStopTimer && !ignored.shouldPrepareDisappearance)
        #expect(ignored.diagnosticEvent == .hostDidEnterBackgroundIgnoredOtherHost)

        // Nil object is also ignored when this controller owns an extensionContext.
        #expect(!KeyboardHostActivationState.matchesExtensionHost(nil, ownContext: zaloContext))
        // Own host context matches and deactivates cleanly.
        let matchesZalo = KeyboardHostActivationState.matchesExtensionHost(zaloContext, ownContext: zaloContext)
        #expect(matchesZalo)
        let background = state.hostDidEnterBackground(matchesOwnHost: matchesZalo)
        #expect(!state.hostIsActive)
        #expect(background.shouldPrepareDisappearance && background.shouldDeactivate && background.shouldStopTimer)
        #expect(background.diagnosticEvent == .hostDidEnterBackground)
    }

    @Test func deferredForegroundAndBecomeActiveRecoverOnceWindowAttaches() {
        var state = KeyboardHostActivationState()
        _ = state.viewWillAppear()
        _ = state.hostDidEnterBackground(matchesOwnHost: true)
        #expect(!state.hostIsActive)

        // Foreground arrives while InputUI has not reattached the remote view's window yet.
        let deferred = state.hostWillEnterForeground(matchesOwnHost: true, isViewLoaded: true, hasWindow: false)
        #expect(!state.hostIsActive && state.pendingForegroundActivation)
        #expect(!deferred.shouldActivate && deferred.diagnosticEvent == .hostWillEnterForegroundDeferredWindow)

        // Once the window attaches, the deferred foreground activation completes automatically.
        let attached = state.windowDidAttach(isViewLoaded: true, hasWindow: true)
        #expect(state.hostIsActive && !state.pendingForegroundActivation)
        #expect(attached.shouldActivate && attached.shouldRefresh && attached.shouldStartTimer)
        #expect(attached.diagnosticEvent == .reactivatedOnWindowAttach)

        // Repeated window attachment is a no-op once active.
        #expect(state.windowDidAttach(isViewLoaded: true, hasWindow: true) == .init())

        // didBecomeActive also recovers from an inactive state when mounted.
        _ = state.hostDidEnterBackground(matchesOwnHost: true)
        let active = state.hostDidBecomeActive(matchesOwnHost: true, isViewLoaded: true, hasWindow: true)
        #expect(state.hostIsActive && active.shouldActivate && active.shouldRefresh && active.shouldStartTimer)
        #expect(active.diagnosticEvent == .hostDidBecomeActive)
    }

    @Test func viewDidAppearStartsRefreshTimerAndHostCallbacksReactivateMountedController() {
        var state = KeyboardHostActivationState()
        let didAppear = state.viewDidAppear()
        #expect(state.hostIsActive && didAppear.shouldActivate && didAppear.shouldRefresh && didAppear.shouldStartTimer)

        // Background without viewWillDisappear, then return with only textDidChange/selectionDidChange.
        _ = state.hostDidEnterBackground(matchesOwnHost: true)
        #expect(!state.hostIsActive && !state.isDisappearing)

        // Without an attached window, callbacks do not reactivate.
        let unmounted = state.hostInputCallback(isViewLoaded: true, hasWindow: false)
        #expect(!state.hostIsActive && !unmounted.forwardHostCallback)

        // With an attached window, callbacks safely reactivate and forward.
        let reactivated = state.hostInputCallback(isViewLoaded: true, hasWindow: true)
        #expect(state.hostIsActive && reactivated.shouldActivate && reactivated.shouldRefresh &&
                reactivated.shouldStartTimer && reactivated.forwardHostCallback)
        #expect(reactivated.diagnosticEvent == .reactivatedOnHostCallback)

        // Subsequent callbacks while active forward silently without diagnostic churn.
        let steady = state.hostInputCallback(isViewLoaded: true, hasWindow: true)
        #expect(steady.forwardHostCallback && !steady.shouldActivate && steady.diagnosticEvent == nil)

        // Mid-dismissal (between viewWillDisappear and viewDidDisappear) must NOT reactivate.
        let disappearing = state.viewWillDisappear()
        #expect(!state.hostIsActive && state.isDisappearing && disappearing.shouldDeactivate)
        let trailing = state.hostInputCallback(isViewLoaded: true, hasWindow: true)
        #expect(!state.hostIsActive && !trailing.forwardHostCallback && !trailing.shouldActivate)

        // After viewDidDisappear completes, a later mounted host callback can safely recover.
        _ = state.viewDidDisappear()
        #expect(!state.isDisappearing)
        let recovered = state.hostInputCallback(isViewLoaded: true, hasWindow: true)
        #expect(state.hostIsActive && recovered.shouldActivate && recovered.forwardHostCallback)
    }

    @Test func opaqueNonEmptyContextPredicateIsStrict() {
        let id = UUID()
        let opaqueNil = KeyboardInsertionPoint(snapshot: .init(documentID: id, before: nil, selected: nil, after: nil), hasText: true)
        let opaqueEmpty = KeyboardInsertionPoint(snapshot: .init(documentID: id, before: "", selected: nil, after: ""), hasText: true)
        #expect(opaqueNil.hasOpaqueNonEmptyContext && !opaqueNil.canInsertWithoutReplacingSelection)
        #expect(opaqueEmpty.hasOpaqueNonEmptyContext && !opaqueEmpty.canInsertWithoutReplacingSelection)

        let selected = KeyboardInsertionPoint(snapshot: .init(documentID: id, before: nil, selected: "选区", after: nil), hasText: true)
        let unknownDoc = KeyboardInsertionPoint(snapshot: .init(documentID: nil, before: nil, selected: nil, after: nil), hasText: true)
        let trulyEmpty = KeyboardInsertionPoint(snapshot: .init(documentID: id, before: nil, selected: nil, after: nil), hasText: false)
        let readable = KeyboardInsertionPoint(snapshot: .init(documentID: id, before: "前", selected: nil, after: nil), hasText: true)
        #expect(!selected.hasOpaqueNonEmptyContext)
        #expect(!unknownDoc.hasOpaqueNonEmptyContext)
        #expect(!trulyEmpty.hasOpaqueNonEmptyContext)
        #expect(!readable.hasOpaqueNonEmptyContext)
    }

    @Test func lifecycleDiagnosticStoreEnforcesRingLimitRetentionAndRedactedSchema() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lifecycle-diag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try KeyboardLifecycleDiagnosticStore(directory: dir)
        let base = Date(timeIntervalSince1970: 1_800_000_000)

        // Old entry beyond 24h retention is pruned.
        try store.append(.init(timestamp: base.addingTimeInterval(-(25 * 60 * 60)),
                               event: .viewWillAppear, hostIsActive: true, hasWindow: true,
                               hasDocumentID: true, editBlockReason: .none), now: base)
        for offset in 0..<(KeyboardLifecycleDiagnosticStore.maxEntries + 10) {
            try store.append(.init(timestamp: base.addingTimeInterval(TimeInterval(offset)),
                                   event: offset.isMultiple(of: 2) ? .hostDidEnterBackgroundIgnoredOtherHost : .reactivatedOnHostCallback,
                                   hostIsActive: true, hasWindow: true, hasDocumentID: true,
                                   editBlockReason: .none), now: base.addingTimeInterval(TimeInterval(offset)))
        }

        let loaded = try store.load()
        #expect(loaded.count == KeyboardLifecycleDiagnosticStore.maxEntries)
        #expect(loaded.first?.timestamp == base.addingTimeInterval(10))

        // Verify strict redacted JSON keys (no text/documentID/bundleID fields).
        let raw = try Data(contentsOf: dir.appendingPathComponent(KeyboardLifecycleDiagnosticStore.fileName))
        let objects = try #require(try JSONSerialization.jsonObject(with: raw) as? [[String: Any]])
        let expectedKeys: Set<String> = ["timestamp", "event", "hostIsActive", "hasWindow", "hasDocumentID", "editBlockReason"]
        for entry in objects {
            #expect(Set(entry.keys) == expectedKeys)
        }
    }
}

#if !SWIFT_PACKAGE && canImport(UIKit)
import ObjectiveC
import UIKit

@MainActor @Suite(.serialized) struct KeyboardOpaqueContextRecoveryTests {
    private final class OpaqueHost: NSObject, UITextDocumentProxy {
        let documentIdentifier = UUID()
        @objc var rawIdentifier: NSObject? = NSUUID()
        var text = "已有消息"
        var selection: String?
        var hideContext = true
        var revealContextAfterNextWrite = false
        var delayedContextReads = 0
        private var staleBefore: String?
        var acceptsWrites = true
        var writes = 0
        var deletes = 0

        var hasText: Bool { !text.isEmpty || selection != nil }
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { selection }
        var documentContextBeforeInput: String? {
            if hideContext { return nil }
            if delayedContextReads > 0, let staleBefore {
                delayedContextReads -= 1
                return staleBefore
            }
            return text
        }
        var documentContextAfterInput: String? { hideContext ? nil : "" }

        func insertText(_ value: String) {
            writes += 1
            guard acceptsWrites else { return }
            if delayedContextReads > 0 { staleBefore = text }
            text += value
            selection = nil
            if revealContextAfterNextWrite {
                hideContext = false
                revealContextAfterNextWrite = false
            }
        }
        func deleteBackward() {
            deletes += 1
            if !text.isEmpty { text.removeLast() }
        }
        func adjustTextPosition(byCharacterOffset offset: Int) {}
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
        func unmarkText() {}

        static func installObjectiveCGetter() throws {
            let selector = #selector(getter: UITextDocumentProxy.documentIdentifier)
            let raw = try #require(class_getInstanceMethod(Self.self, #selector(getter: rawIdentifier)))
            class_replaceMethod(Self.self, selector, method_getImplementation(raw), method_getTypeEncoding(raw))
        }
    }

    private func makeStore() throws -> KeyboardDraftStore {
        try .init(directory: FileManager.default.temporaryDirectory.appendingPathComponent("opaque-recovery-\(UUID().uuidString)"))
    }

    @Test func opaqueNonEmptyHostAllowsPinyinAndOrdinaryKeysWithoutLockingHostPendingInput() throws {
        try OpaqueHost.installObjectiveCGetter()
        let host = OpaqueHost()
        let local = try makeStore()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        var events: [KeyboardLifecycleEvent] = []
        let model = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { false },
            localStore: local,
            dictionaryURL: dictionary,
            nativeHostComposition: true,
            recordLifecycleEvent: { events.append($0) }
        )
        model.activate()

        // Chinese pinyin starts cleanly in an opaque non-empty host (no HostEditingAnchor rejection).
        for key in "nihao" { model.type(String(key)) }
        #expect(model.compositionText == "nihao")
        #expect(model.hostPendingInput == nil)
        #expect(events.contains { $0.event == .opaqueContextCompositionFallback && $0.hasDocumentID })

        // Choosing a candidate writes once and never locks the keyboard into hostPendingInput.
        let choice = try #require(model.candidates.first { $0.text == "你好" })
        model.choose(choice.index, generation: model.candidateGeneration)
        #expect(host.text == "已有消息你好" && host.writes == 1)
        #expect(model.compositionText.isEmpty && model.hostPendingInput == nil)
        #expect(events.contains { $0.event == .opaqueContextWriteFallback && $0.hasDocumentID })

        // Ordinary punctuation, emoji, and English keys continue working without locking.
        model.type("！")
        model.insertEmoji("🙂")
        model.toggleEnglish()
        model.type("o")
        model.type("k")
        #expect(host.text == "已有消息你好！🙂ok" && host.writes == 5)
        #expect(model.hostPendingInput == nil)

        // When the host reports a real selection, pinyin composition remains blocked.
        model.toggleEnglish()
        host.selection = "选区"
        model.type("n")
        #expect(model.compositionText.isEmpty && host.writes == 5)
    }

    @Test func opaqueHostRevealingContextAfterCandidateRecordsPersonalization() async throws {
        try OpaqueHost.installObjectiveCGetter()
        let host = OpaqueHost()
        let local = try makeStore()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let learning = PinyinSelectionCounts(file: local.directory.appendingPathComponent("opaque-learning.json"))
        let dictionary = try #require(LocalPinyinEngine.bundledDictionaryURL)
        let lexicon = try #require(PinyinLexicon.bundled)
        let model = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { false },
            localStore: local,
            dictionaryURL: dictionary,
            lexiconURL: lexicon,
            pinyinLearning: learning,
            nativeHostComposition: true,
            recordLifecycleEvent: { _ in }
        )
        model.activate()
        for key in "zhang" { model.type(String(key)) }
        let generation = model.candidateGeneration
        let target = try #require(stride(from: 0, to: model.candidateCount, by: 24).lazy.flatMap {
            model.candidatePresentationPage(offset: $0, limit: 24, generation: generation)
        }.first { $0.text == "帐" })
        host.revealContextAfterNextWrite = true
        model.choose(target.index, generation: generation)
        #expect(host.text == "已有消息帐" && host.writes == 1 && model.hostPendingInput == nil)
        let count = try learning.load().bySpelling[PinyinSelectionCounts.digest("zhang")]?[PinyinSelectionCounts.digest("帐")]?.count
        #expect(count == 1)
    }

    @Test func delayedReadbackOnOrdinaryKeyClearsHostPendingInputWithoutRetrying() async throws {
        try OpaqueHost.installObjectiveCGetter()
        let host = OpaqueHost()
        host.hideContext = false
        host.delayedContextReads = 3
        let local = try makeStore()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let model = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { false },
            localStore: local,
            recordLifecycleEvent: { _ in }
        )
        model.activate()
        model.toggleEnglish()
        model.type("A")
        #expect(host.writes == 1 && host.text == "已有消息A")
        // Wait for read-only delayed readback check to confirm and unlock hostPendingInput.
        for _ in 0..<25 {
            if model.hostPendingInput == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.hostPendingInput == nil && host.writes == 1)

        // Rejected write still keeps hostPendingInput locked for explicit review.
        host.acceptsWrites = false
        model.type("B")
        try await Task.sleep(for: .milliseconds(220))
        #expect(model.hostPendingInput?.text == "B" && model.hostPendingInput?.invoked == true && host.writes == 2)
    }
}
#endif
