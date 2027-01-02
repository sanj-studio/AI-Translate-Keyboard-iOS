#if canImport(UIKit)
import UIKit
import SwiftUI
import Observation

enum KeyboardReturnAction: Equatable {
    case composition, rawSpelling, t9Confirm, draftNewline, hostNewline, hostAction(UIReturnKeyType)

    var title: String {
        switch self {
        case .hostAction(.send): "发送"
        case .hostAction(.done): "完成"
        case .hostAction(.search), .hostAction(.google), .hostAction(.yahoo): "搜索"
        case .hostAction(.go), .hostAction(.route): "前往"
        case .hostAction(.next), .hostAction(.continue): "继续"
        case .hostAction(.join): "加入"
        case .hostAction(.emergencyCall): "紧急呼叫"
        case .hostAction: "回车"
        case .rawSpelling: "原样"
        case .t9Confirm: "确定"
        case .composition, .draftNewline, .hostNewline: "换行"
        }
    }
}

@MainActor @Observable final class StandaloneKeyboardCoordinator {
    var draft = KeyboardDraftBuffer()
    var settings = TranslationSettings()
    var session: KeyboardDraftTranslation?
    var candidates: [PinyinCandidate] = []
    var predictions: [String] = []
    var t9Syllables: [T9SyllableOption] = []
    var fixedText = ""
    var page = 0
    var candidateGeneration = UUID()
    var inputLanguage: KeyboardInputLanguage = .chinesePinyin
    var english: Bool {
        get { inputLanguage == .english }
        set { inputLanguage = newValue ? .english : .chinesePinyin }
    }
    var caps = false
    private(set) var englishShift = EnglishKeyboardShift()
    var letterShifted: Bool { english ? englishShift.usesUppercase : caps }
    var layout = "letters"
    var languagePicker = false {
        didSet {
            clearTransientNotice()
            if languagePicker { clearSentTranslationForSpeech() }
        }
    }
    var otherLanguages = false
    var interaction = KeyboardInteraction()
    // Separate read-only presentation mode: the existing sending/host state and
    // decoder remain intact while reviewing an incoming message.
    private(set) var lifecycle = KeyboardSessionLifecycle()
    var recentMode: Bool { lifecycle.mode == .recentReplies }
    let recent: RecentReplyCoordinator
    let quickReceive: RecentReplyCoordinator
    private(set) var quickReceivePresented = false
    @ObservationIgnored private var quickReceivePoint: KeyboardInsertionPoint?
    var state: KeyboardInteractionState { interaction.state }
    var working: Bool { state == .translating }
    private(set) var inlineWorking = false
    var usesInlineHostFixture: Bool { Self.isInputLabFixture }
    private static var isInputLabFixture: Bool {
        #if AICT_INLINE_HOST_FIXTURE
        #if DEBUG && targetEnvironment(simulator)
        Bundle.main.bundleIdentifier == SharedStore.appBundleID + ".keyboard"
        #else
        Bundle.main.bundleIdentifier == SharedStore.appBundleID + ".InputLab.keyboard"
        #endif
        #else
        false
        #endif
    }

    private(set) var inlineSendNotice: String?
    private(set) var retainedInlineTranslation: RetainedInlineTranslation?

    struct SpokenSendTranslation: Equatable {
        let id: UUID
        let text: String
        let languageCode: String?
        let words: [KeyboardSpeechWord]
        fileprivate let point: KeyboardInsertionPoint
    }

    let speech: KeyboardSpeechSynthesizer
    private(set) var lastSentTranslation: SpokenSendTranslation?
    @ObservationIgnored private var verifiedHostField: HostTranslationRange?
    @ObservationIgnored private var inlineAnchor: HostTranslationRange?
    @ObservationIgnored private var inlinePreparation: Task<Void, Never>?
    @ObservationIgnored private var inlineVisibleOffer: KeyboardInsertionPoint?
    @ObservationIgnored private var hostChangeCount: UInt64 = 0
    @ObservationIgnored private var unboundCompositionPoint: KeyboardInsertionPoint?
    @ObservationIgnored private var nativeHostMark: NativeHostMark?
    @ObservationIgnored private let nativeHostComposition: Bool
    /// Persisted only as an exact document capability. This is established by
    /// observing our mark, never by an attempted write or surrounding text.
    @ObservationIgnored private var nativeMarkPresentationDocumentID: UUID?
    /// In-memory circuit breaker for hosts observed to commit/duplicate
    /// `setMarkedText` instead of replacing the active marked range.
    @ObservationIgnored private var nativeMarkDisabledDocumentIDs: Set<UUID> = []
    private var hostMarkPresented = false
    var hostComposition = ""
    var hostPendingInput: SavedHostInput?
    /// Pending host review that applies to the currently focused document.
    /// A pending review belonging to a different known `documentID` never locks
    /// unrelated input fields.
    var activeHostPendingInput: SavedHostInput? {
        guard let pending = hostPendingInput,
              let pendingDocID = pending.documentID else { return nil }
        let activeDocID = currentDocumentID ?? lifecycle.activeDocumentID
        if let activeDocID, pendingDocID != activeDocID {
            return nil
        }
        return pending
    }
    var hasActiveHostPendingInput: Bool { activeHostPendingInput != nil }
    @ObservationIgnored private var pinyinReadbackToken: UUID?
    private(set) var temporaryHostDocumentID: UUID?
    private var hostReturnKeyType: UIReturnKeyType?
    private(set) var hostHasText = false
    private var undoReceipt: HostInsertionUndo?
    private(set) var canUndoHostInsertion = false
    var hostNeedsRebind: Bool {
        guard state == .hostEditing, !hostComposition.isEmpty else { return false }
        if unboundCompositionPoint != nil { return false }
        guard let current = try? currentPoint(), let hostAnchor else { return true }
        return hostAnchor.decision(at: current) != .allowed
    }
    var foreignHostComposition: Bool {
        state == .hostEditing && !hostComposition.isEmpty && unboundCompositionPoint == nil &&
            (lifecycle.activeDocumentID == nil || hostDocumentID != lifecycle.activeDocumentID)
    }
    private var hasComposition: Bool { !(state == .hostEditing ? hostComposition : draft.composition).isEmpty }

    private func compositionScope(at point: KeyboardInsertionPoint?) -> KeyboardToolbarPasteTrace.CompositionScope {
        guard hasComposition || nativeHostMark != nil else { return .none }
        guard state == .hostEditing else { return .currentOrUnverified }
        guard unboundCompositionPoint == nil, let documentID = point?.snapshot.documentID,
              documentID == lifecycle.activeDocumentID else { return .currentOrUnverified }
        if !hostComposition.isEmpty {
            guard let owner = hostDocumentID, owner != documentID else { return .currentOrUnverified }
        }
        if let mark = nativeHostMark {
            guard let owner = mark.base.snapshot.documentID, owner != documentID else { return .currentOrUnverified }
        }
        return .otherDocument
    }

    var compositionText: String { state == .hostEditing ? (foreignHostComposition ? "" : hostComposition) : draft.composition }
    var usesT9ChineseLayout: Bool { settings.inputLayout == .t9NineKey && !english && layout == "letters" }
    var isT9Composing: Bool { !compositionText.isEmpty && engine?.isT9Active == true && engine?.compositionString == compositionText }
    var displayCompositionText: String {
        guard !compositionText.isEmpty, let engine, engine.isT9Active, engine.compositionString == compositionText else {
            return compositionText
        }
        return engine.t9DisplayComposition
    }
    var longSpellingNotice: String? {
        guard compositionText.utf8.count > LocalPinyinEngine.maximumCompositionBytes else { return nil }
        if compositionText.utf8.count == LocalPinyinEngine.maximumLiteralSpellingBytes {
            return "已达拼音上限，点「原样」保留字母。"
        }
        return "长拼音已保留，点「原样」输入字母。"
    }
    var showsHostCompositionInRibbon: Bool {
        state == .hostEditing && !hostMarkPresented && !compositionText.isEmpty
    }
    var canShowHostPendingText: Bool {
        guard let id = hostPendingInput?.documentID else { return false }
        return id == lifecycle.activeDocumentID
    }
    var committedText: String { state == .hostEditing ? "" : draft.committedText }
    @ObservationIgnored private var hostAnchor: HostEditingAnchor?
    @ObservationIgnored private var hostDocumentID: UUID?
    @ObservationIgnored private var lastHostWord = ""
    var draftConflict = false
    var fullAccess = false
    var notice = "直接输入拼音并选择中文候选；翻译前不会改动聊天输入框。"
    var connection = "本地拼音输入"
    @ObservationIgnored private var engine: LocalPinyinEngine?
    @ObservationIgnored private var emojiHistory: EmojiHistory?
    private(set) var recentEmoji: [String] = []
    @ObservationIgnored private let englishCandidates = EnglishWordCandidates()
    @ObservationIgnored private let englishNextWords = EnglishNextWordModel()
    @ObservationIgnored private var englishTarget: EnglishCandidateTarget?
    @ObservationIgnored private var englishAction: EnglishCandidateAction?

    struct SemanticEmojiOffer {
        enum Scope {
            case host(KeyboardInsertionPoint)
            case draft(UUID)
        }

        let id = UUID()
        let values: [String]
        fileprivate let scope: Scope
    }

    private(set) var semanticEmojiOffer: SemanticEmojiOffer?

    private var emailDomains = KeyboardEmailDomains()
    var emailDomainOffer: KeyboardEmailDomains.Offer? {
        canOfferEmailDomains ? emailDomains.offer : nil
    }

    private var canOfferEmailDomains: Bool {
        state == .hostEditing && canEdit && !hasComposition && nativeHostMark == nil &&
        !inlineWorking && !quickReceivePresented && !languagePicker
    }

    func dismissEmailDomains(offerID: UUID) { emailDomains.dismiss(id: offerID) }

    func chooseEmailDomain(_ domain: String, offerID: UUID) {
        clearTransientNotice()
        guard canOfferEmailDomains, let point = try? currentPoint(),
              point.snapshot.documentID == lifecycle.activeDocumentID,
              emailDomains.claim(domain, id: offerID, at: point) else {
            refreshEmailDomains()
            return
        }
        retainedInlineTranslation = nil
        inlineSendNotice = nil
        clearSentTranslationForSpeech()
        do {
            let anchor = try HostEditingAnchor(point: point)
            try commitHostText(domain, anchor: anchor, expectedPoint: point)
        } catch { notice = error.localizedDescription }
        updateCandidates()
    }

    private func refreshEmailDomains() {
        guard canOfferEmailDomains else { emailDomains.invalidate(); return }
        emailDomains.refresh(at: try? currentPoint(), activeDocumentID: lifecycle.activeDocumentID, canOffer: true)
    }

    private enum EnglishCandidateTarget: Equatable {
        case draft(EnglishCandidateContext, UUID)
        case host(EnglishCandidateContext, KeyboardInsertionPoint)

        var context: EnglishCandidateContext {
            switch self { case .draft(let context, _), .host(let context, _): context }
        }
    }
    @ObservationIgnored private var local: KeyboardDraftStore?
    let sendCandidates = TranslationCandidateSession()
    private var manualDraftResult = false
    @ObservationIgnored private var run: UUID?
    @ObservationIgnored private var applying = false
    private struct BackspacePress {
        let id = UUID()
        let state: KeyboardInteractionState
        let startedWithComposition: Bool
        var documentID: UUID?
        var point: KeyboardInsertionPoint?
        var baselineAfter: String?
        var repeated = false
        var emptyLeftProbe: (generation: UInt64, deadline: ContinuousClock.Instant)?
    }
    private static let backspaceInitialDelay = Duration.milliseconds(380)
    private static let backspaceSlowInterval = Duration.milliseconds(85)
    private static let backspaceAccelerateAfter = Duration.milliseconds(900)
    private static let backspaceFastInterval = Duration.milliseconds(35)
    private static let backspaceEmptyLeftProbeWindow = Duration.milliseconds(160)
    @ObservationIgnored private var hostTextChangeGeneration: UInt64 = 0
    @ObservationIgnored private var backspacePress: BackspacePress?
    @ObservationIgnored private var backspaceTask: Task<Void, Never>?
    @ObservationIgnored private var storageReadable = false
    @ObservationIgnored private var diskSnapshot: SavedKeyboardDraft?
    @ObservationIgnored private let recoveryID = UUID()
    @ObservationIgnored private let proxy: () -> (any UITextDocumentProxy)?
    @ObservationIgnored private let fullAccessProvider: () -> Bool
    @ObservationIgnored private let readClipboardForExplicitEntry: () -> String?
    @ObservationIgnored private let pasteboardChangeCount: () -> Int?
    @ObservationIgnored private let isInLayoutTransition: () -> Bool
    @ObservationIgnored private var quickReceiveClipboardTask: Task<Void, Never>?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let readSendSettings: () throws -> TranslationSettings
    @ObservationIgnored private let hasKeyboardCredential: (AIProviderID) -> Bool
    @ObservationIgnored private let inlineTranslator: (@MainActor (TranslationRequest) async throws -> TranslationResult)?
    private struct ToolbarPaste {
        let id = UUID()
        let clickedAt: Date
        let started: ContinuousClock.Instant
        let initial: KeyboardInsertionPoint?
        let atClick: KeyboardToolbarPasteTrace.HostSample
        let clipboardVersion: Int?
        let draftRevision: UUID
        let mode: KeyboardInteractionState
        var observed: KeyboardInsertionPoint?
        var targetChanged = false
        var clipboardUnchanged: Bool?
        var recheckMilliseconds: Double?
    }
    private static let toolbarPasteRecoveryWindow = Duration.milliseconds(250)
    @ObservationIgnored private var toolbarPasteActive = false
    @ObservationIgnored private var pendingToolbarPaste: ToolbarPaste?
    @ObservationIgnored private var toolbarPasteTask: Task<Void, Never>?
    @ObservationIgnored private var transientNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var transientNoticeText: String?
    @ObservationIgnored private let transientNoticeDuration: Duration
    @ObservationIgnored private let recordToolbarPaste: (KeyboardToolbarPasteTrace) -> Void
    @ObservationIgnored private let recordLifecycleEvent: (KeyboardLifecycleEvent) -> Void
    @ObservationIgnored private var transient: KeyboardTransientStore?
    @ObservationIgnored private var previewStore: KeyboardPreviewStore?
    @ObservationIgnored private var previewCacheID: UUID?
    @ObservationIgnored private var recentCacheID: UUID?
    @ObservationIgnored private var revokedRecentIDs: Set<UUID> = []

    init(proxy: @escaping () -> (any UITextDocumentProxy)?, fullAccess: @escaping () -> Bool,
         localStore: KeyboardDraftStore? = nil, dictionaryURL: URL? = nil, lexiconURL: URL? = nil,
         t9LexiconURL: URL? = nil,
         pinyinLearning: PinyinSelectionCounts? = nil,
         recentCoordinator: RecentReplyCoordinator? = nil,
         quickReceiveCoordinator: RecentReplyCoordinator? = nil,
         nativeHostComposition: Bool = false,
         readClipboardForExplicitEntry: @escaping () -> String? = { nil },
         // Legacy test/caller labels stay source-compatible, but are never
         // stored or invoked.
         userSelectedRecent _: @escaping () -> Void = {},
         userResumedRecent _: @escaping () -> Void = {},
         pasteboardChangeCount: @escaping () -> Int? = { nil },
         isInLayoutTransition: @escaping () -> Bool = { false },
         recordToolbarPaste: @escaping (KeyboardToolbarPasteTrace) -> Void = KeyboardToolbarPasteTrace.record,
         recordLifecycleEvent: @escaping (KeyboardLifecycleEvent) -> Void = KeyboardLifecycleDiagnostics.record,
         now: @escaping () -> Date = { Date() },
         readSendSettings: @escaping () throws -> TranslationSettings = { try SharedStore.live().settings() },
         hasKeyboardCredential: ((AIProviderID) -> Bool)? = nil,
         inlineTranslator: (@MainActor (TranslationRequest) async throws -> TranslationResult)? = nil,
         speech: KeyboardSpeechSynthesizer? = nil,
         transientNoticeDuration: Duration = .seconds(2)) {
        self.proxy = proxy; self.fullAccessProvider = fullAccess
        self.nativeHostComposition = nativeHostComposition
        self.readClipboardForExplicitEntry = readClipboardForExplicitEntry
        self.pasteboardChangeCount = pasteboardChangeCount
        self.isInLayoutTransition = isInLayoutTransition
        self.transientNoticeDuration = transientNoticeDuration
        self.recordToolbarPaste = recordToolbarPaste
        self.recordLifecycleEvent = recordLifecycleEvent
        self.now = now
        self.readSendSettings = readSendSettings
        if let hasKeyboardCredential {
            self.hasKeyboardCredential = hasKeyboardCredential
        } else if inlineTranslator != nil {
            self.hasKeyboardCredential = { $0 != .appleLocal }
        } else {
            self.hasKeyboardCredential = { APIProviderCredentials.hasCredential(provider: $0, keyboardOnly: true) }
        }
        self.inlineTranslator = inlineTranslator
        self.speech = speech ?? KeyboardSpeechSynthesizer()
        self.recent = recentCoordinator ?? RecentReplyCoordinator(fullAccess: fullAccess, hasCredential: hasKeyboardCredential)
        let isFixture = Self.isInputLabFixture
        self.quickReceive = quickReceiveCoordinator ?? RecentReplyCoordinator(settings: {
            var settings = try SharedStore.live().settings()
            settings.receiveTarget = .chinese
            if isFixture { settings.keyboardDirectTranslation = true }
            return settings
        }, fullAccess: fullAccess, now: now, hasCredential: hasKeyboardCredential, translate: Self.quickReceiveFixture)
        self.quickReceive.scopeIsCurrent = { [weak self] in
            guard let self, let point = self.quickReceivePoint else { return false }
            return self.canShowQuickReceive && (try? self.currentPoint()) == point
        }
        do { local = try localStore ?? KeyboardDraftStore.local() }
        catch { notice = error.localizedDescription }
        if let local {
            emojiHistory = EmojiHistory(directory: local.directory)
            recentEmoji = emojiHistory?.recent() ?? []
        }
        do {
            let learning = pinyinLearning ?? (localStore == nil ? try? PinyinSelectionCounts.shared() : nil)
            if let local {
                learning?.adoptLegacy(from: local.directory.appendingPathComponent("pinyin-selection-counts.json"))
            }
            engine = try LocalPinyinEngine(dictionaryURL: dictionaryURL, lexiconURL: lexiconURL,
                t9LexiconURL: t9LexiconURL, learningURL: learning?.fileURL)
        } catch { notice = error.localizedDescription + " 原草稿仍保留。" }
        do { try restore() }
        catch { notice = error.localizedDescription }
        interaction = .init(state: lifecycle.preferredInput.interaction)
        if let local {
            transient = try? KeyboardTransientStore(directory: local.directory.appendingPathComponent("RecentFlowV083"))
            previewStore = try? KeyboardPreviewStore(directory: local.directory)
        }
        self.recent.onEvent = { [weak self] event in self?.recentChanged(event) }
        self.recent.scopeIsCurrent = { [weak self] in
            guard let self, let id = self.currentDocumentID else { return false }
            return self.recentMode && id == self.lifecycle.activeDocumentID
        }
        #if AICT_INLINE_HOST_FIXTURE
        self.quickReceive.onEvent = { [weak self] event in
            if case .translated = event, let self, self.usesInlineHostFixture {
                InlineHostFixture.recordReceiveDisplayed(self.quickReceive.sourceText)
            }
        }
        #endif
        restoreActiveComposition(); updateCandidates()
    }
    private static var quickReceiveFixture: (@Sendable (TranslationRequest) async throws -> TranslationResult)? {
        #if AICT_INLINE_HOST_FIXTURE
        if isInputLabFixture {
            return { request in try await InlineHostFixture.receiveResult(for: request) }
        }
        #endif
        return nil
    }

    private var canShowQuickReceive: Bool {
        state == .hostEditing && !recentMode && !inlineWorking && !languagePicker && temporaryHostDocumentID == nil &&
        !draftConflict && !draft.hasUnverifiedInsertion
    }

    private func syncQuickReceiveScope(_ point: KeyboardInsertionPoint?) {
        let active = canShowQuickReceive && point?.snapshot.documentID != nil &&
            point?.snapshot.documentID == lifecycle.activeDocumentID
        let current = active ? point : nil
        if current != quickReceivePoint {
            closeQuickReceive()
            quickReceivePoint = current
        }
        if current == nil {
            if quickReceive.active { quickReceive.deactivate() }
        } else if !quickReceive.active {
            quickReceive.activate()
        }
    }

    func receiveFromToolbar(_ strings: [String], epoch: UUID) {
        clearTransientNotice()
        cancelQuickReceiveClipboardRead()
        let startedAt = DispatchTime.now()
        // Recheck UIKit immediately before the native callback can start a request.
        syncQuickReceiveScope(try? currentPoint())
        guard quickReceive.receiveAndTranslate(strings, epoch: epoch, startedAt: startedAt) else { return }
        clearSentTranslationForSpeech()
        speech.stopSpeakingIfMatching { $0.isReceive }
        semanticEmojiOffer = nil
        quickReceivePresented = true
    }

    func openQuickReceive() {
        clearTransientNotice()
        let startedAt = DispatchTime.now()
        guard canShowQuickReceive, !quickReceivePresented else { return }
        clearSentTranslationForSpeech()
        semanticEmojiOffer = nil
        cancelBackspacePress()
        let wasActive = quickReceive.active
        syncQuickReceiveScope(try? currentPoint())
        if wasActive && quickReceive.active { quickReceive.reload() }
        let changeCount = pasteboardChangeCount()
        try? local?.saveToolbarPreference(.init(receiveSelected: true,
                                                 pasteboardChangeCount: changeCount))
        quickReceivePresented = true
        // Defer UIPasteboard read until after the SwiftUI panel transition
        // commits so a system paste permission alert never blocks layout.
        scheduleQuickReceiveClipboardRead(startedAt: startedAt)
    }

    private func cancelQuickReceiveClipboardRead() {
        quickReceiveClipboardTask?.cancel()
        quickReceiveClipboardTask = nil
    }

    private func scheduleQuickReceiveClipboardRead(startedAt: DispatchTime) {
        cancelQuickReceiveClipboardRead()
        let expectedPoint = quickReceivePoint
        let expectedEpoch = quickReceive.nativePasteEpoch
        let expectedDocumentID = lifecycle.activeDocumentID
        quickReceiveClipboardTask = Task { @MainActor [weak self] in
            // Yield past the enclosing UIKit lifecycle or SwiftUI state-change pass.
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            if self.isInLayoutTransition() {
                for _ in 0..<20 {
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                    guard !Task.isCancelled else { return }
                    if !self.isInLayoutTransition() { break }
                }
            }
            guard !Task.isCancelled,
                  self.toolbarPasteActive,
                  self.quickReceivePresented,
                  self.canShowQuickReceive,
                  self.quickReceive.active,
                  self.quickReceivePoint == expectedPoint,
                  self.lifecycle.activeDocumentID == expectedDocumentID,
                  self.quickReceive.nativePasteEpoch == expectedEpoch else { return }
            self.quickReceiveClipboardTask = nil
            self.quickReceive.pasteOnExplicitEntry(
                translateImmediately: true,
                startedAt: startedAt,
                readText: self.readClipboardForExplicitEntry
            )
        }
    }

    func notifyLayoutTransitionSettled() {
        refreshHostControls()
        if let paste = pendingToolbarPaste, toolbarPasteTask != nil, !isInLayoutTransition() {
            recheckToolbarPaste(paste.id)
        }
    }

    /// Explicit top-toolbar selection only. Lifecycle/scope cleanup uses
    /// closeQuickReceive() directly so app switches cannot erase this choice.
    func selectSendToolbar() {
        clearTransientNotice()
        try? rememberSendToolbarSelection()
        refreshHostControls()
        closeQuickReceive()
    }

    private func rememberSendToolbarSelection() throws {
        try local?.saveToolbarPreference(.init(receiveSelected: false, pasteboardChangeCount: nil))
    }

    func closeQuickReceive() {
        clearTransientNotice()
        cancelQuickReceiveClipboardRead()
        quickReceivePresented = false
        speech.stopSpeakingIfMatching { $0.isReceive }
        quickReceive.resetForSessionChange()
    }

    private func recordSentTranslationForSpeech(_ text: String, languageCode: String?, at point: KeyboardInsertionPoint) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedLanguage = KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: languageCode, text: trimmed)
        let words = KeyboardSpeechTokenizer.words(in: trimmed, languageCode: resolvedLanguage)
        guard !trimmed.isEmpty, !words.isEmpty else {
            clearSentTranslationForSpeech()
            return
        }
        lastSentTranslation = SpokenSendTranslation(id: UUID(), text: trimmed, languageCode: resolvedLanguage,
                                                    words: words, point: point)
    }

    func clearSentTranslationForSpeech() {
        lastSentTranslation = nil
        speech.stopSpeakingIfMatching { $0.isSend }
    }

    func speakSentWord(_ word: KeyboardSpeechWord) {
        guard let sent = lastSentTranslation, sent.words.contains(word) else { return }
        speech.speakWord(word.text, contextLanguageCode: sent.languageCode, highlight: .sendWord(word.id))
    }

    func speakSentSentence() {
        guard let sent = lastSentTranslation else { return }
        speech.speakSentence(sent.text, languageCode: sent.languageCode, highlight: .sendSentence)
    }

    func speakReceiveWord(_ word: String, segmentID: Int, contextLanguageCode: String?, isTranslation: Bool) {
        let highlight: KeyboardSpeechHighlight = isTranslation
            ? .receiveTranslationWord(segmentID)
            : .receiveSourceWord(segmentID)
        speech.speakWord(word, contextLanguageCode: contextLanguageCode, highlight: highlight)
    }

    func speakReceiveSentence(_ text: String, languageCode: String?, isTranslation: Bool) {
        let highlight: KeyboardSpeechHighlight = isTranslation
            ? .receiveTranslationSentence
            : .receiveSourceSentence
        speech.speakSentence(text, languageCode: languageCode, highlight: highlight)
    }

    func stopSpeaking() {
        speech.stopSpeaking()
    }

    var sourceLanguage: TranslationLanguage { .chinese }
    var requestSettings: TranslationSettings {
        var value = settings; value.source = .chinese; return value
    }
    var canTranslate: Bool {
        if recentMode { return recent.canTranslate }
        if state == .hostEditing {
            return canEdit && !inlineWorking && hostHasText &&
                compositionScope(at: try? currentPoint()) != .currentOrUnverified
        }
        return state == .aiComposing && !draftConflict && !draft.hasUnconfirmedComposition && !draft.hasUnverifiedInsertion &&
        !draft.committedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var insertionDecision: ReplacementDecision {
        guard let session, let point = try? currentPoint() else { return .blocked("译文确认后会插入光标处，不自动发送。") }
        return session.decision(draft: draft, settings: requestSettings, point: point)
    }
    var candidateCount: Int {
        if compositionText.isEmpty { return predictions.count }
        guard let engine, engine.compositionString == compositionText else { return 0 }
        return engine.candidateCount
    }
    /// Reads the current decoder/association results for presentation only.
    /// Does not page the decoder, refresh candidate tokens or alter input state.
    func candidatePresentationPage(offset: Int, limit: Int, generation: UUID) -> [PinyinCandidate] {
        guard generation == candidateGeneration, offset >= 0, limit > 0 else { return [] }
        let boundedLimit = min(limit, 128)
        if compositionText.isEmpty {
            return predictions.enumerated().dropFirst(offset).prefix(boundedLimit).map {
                PinyinCandidate(index: $0.offset, text: $0.element)
            }
        }
        guard let engine, engine.compositionString == compositionText else { return [] }
        return engine.candidatePage(offset: offset, limit: boundedLimit)
    }
    func activate() {
        toolbarPasteActive = true
        activate(documentID: currentDocumentID)
        refresh()
    }
    private func activate(documentID: UUID?) {
        semanticEmojiOffer = nil
        do { try restore() } catch {
            if !draftConflict && !draft.hasUnverifiedInsertion {
                clearTransientNotice()
                notice = ""
            } else {
                notice = error.localizedDescription
            }
        }
        if fullAccessProvider() { try? LegacyReceiveCleanup.live() }
        for id in revokedRecentIDs { try? transient?.clear(expectedTicketID: id) }
        let memoryTicket = lifecycle.recentTicket
        let memoryPayload = recent.exportPayload()
        var restored = try? transient?.load(documentID: documentID, now: now())
        var ticketOnly = restored?.ticket
        var continuationRead = false
        if let transient {
            do {
                ticketOnly = try transient.loadContinuationTicket(now: now())
                continuationRead = true
            } catch { /* Keep a valid in-memory flow when storage is unavailable. */ }
        }
        if let id = ticketOnly?.id, revokedRecentIDs.contains(id) { ticketOnly = nil }
        if restored?.ticket.id != ticketOnly?.id { restored = nil }
        // A durable exit from another instance must beat a stale owner in
        // memory. A mode-only checkpoint must also beat a prior payload stage.
        if continuationRead, let id = memoryTicket?.id, recentCacheID == id, ticketOnly == nil {
            lifecycle.invalidateRecentContinuation()
        }
        let matchingMemoryOwner = memoryTicket?.isCurrent(now: now()) == true &&
            (ticketOnly == nil ? (!continuationRead || recentCacheID != memoryTicket?.id)
                               : (ticketOnly?.id == memoryTicket?.id && ticketOnly?.stage != .modeOnly))
        let toolbar = try? local?.loadToolbarPreference()
        let activation = lifecycle.activate(documentID: documentID,
                                             restoredTicket: matchingMemoryOwner ? memoryTicket : ticketOnly,
                                             storedInput: .hostEditing,
                                             now: now())
        // viewWillAppear/viewDidAppear can activate the same visible session
        // repeatedly. Clipboard metadata is sampled only for a genuine reopen.
        let currentToolbarPasteboardCount = pendingToolbarPaste == nil && activation != .sameSession && toolbar?.receiveSelected == true
            ? pasteboardChangeCount() : nil
        if activation != .sameSession {
            clearTransientNotice()
            if !draftConflict && !draft.hasUnverifiedInsertion { notice = "" }
            try? clearHostMark()
            // viewWillAppear may run before UIKit has attached the proxy to a
            // document. That is not evidence of a different host, so keep an
            // exact, previously verified capability until a non-nil identity
            // can either confirm or revoke it. A nil identity never authorizes
            // presenting or writing a native mark.
            if let documentID, nativeMarkPresentationDocumentID != documentID {
                nativeMarkPresentationDocumentID = nil
            }
            clearHostCompositionState()
            clearInlineSession()
            speech.stopSpeaking()
            temporaryHostDocumentID = nil
            invalidateHostUndo()
            lastHostWord = ""
        }
        switch activation {
        case .sameSession: break
        case .newAI, .restoreHost, .awaitingDocument:
            recent.deactivate(); recent.resetForSessionChange(); recentCacheID = nil
            stopWork(); session?.invalidateHost()
            // This result belongs to the keyboard's own draft. Losing the
            // document removes insertion permission, not its read-only preview.
            if activation != .awaitingDocument || state != .translationPreview { restorePreferredInput() }
        case .restoreRecent:
            restorePreferredInput()
            recent.resetForSessionChange()
            if documentID != nil { recent.activate() } else { recent.deactivate() }
            recentCacheID = restored?.ticket.id
            let ticket = lifecycle.recentTicket
            // The exact document/lease can retain an original already confirmed
            // by a native paste. This never claims it is the current clipboard.
            // A failed paste or old cache stays unconfirmed, regardless of stage.
            let unfinished = ticket?.stage != .activeCompleted
            let sameMemoryFlow = memoryTicket?.id == ticket?.id &&
                memoryTicket?.isValid(documentID: documentID, now: now()) == true
            if let payload = (sameMemoryFlow ? memoryPayload : nil) ?? restored?.payload {
                recent.restorePayload(payload, requiresPasteConfirmation: payload.confirmed != true)
            }
            if unfinished {
                lifecycle.markRecentActive(changeCount: nil)
                if recent.sourceText.isEmpty { recent.notice = "已恢复粘贴翻译。请点粘贴消息，核对后再翻译。" }
                persistRecent()
            }
        case .restoreRecentModeOnly:
            // UIKit/hosts can rebuild the document identifier while copying.
            // Restore only the person's short-lived mode intent, never the old
            // document's message or a clipboard read without an exact binding.
            restorePreferredInput()
            recent.resetForSessionChange()
            if documentID != nil { recent.activate() } else { recent.deactivate() }
            recentCacheID = lifecycle.recentTicket?.id
            recent.notice = "已恢复粘贴翻译；输入框已重新建立，请点粘贴消息。未显示其他输入框的旧消息。"
        }
        updateCandidates()
        syncQuickReceiveScope(try? currentPoint())
        if pendingToolbarPaste == nil {
            restoreQuickReceiveToolbar(toolbar, currentCount: currentToolbarPasteboardCount,
                                       reopened: activation != .sameSession)
        }
    }
    private func restoreQuickReceiveToolbar(_ preference: KeyboardToolbarPreference?,
                                            currentCount: Int?, reopened: Bool) {
        guard preference?.receiveSelected == true, canShowQuickReceive,
              quickReceivePoint != nil else { return }
        quickReceivePresented = true
        guard reopened, let baseline = preference?.pasteboardChangeCount,
              baseline >= 0, let currentCount, currentCount > baseline else { return }
        // Consume the generation before requesting its payload. A denial,
        // unsupported/image clipboard or failed read must not loop on refresh.
        try? local?.saveToolbarPreference(.init(receiveSelected: true,
                                                 pasteboardChangeCount: currentCount))
        // Never synchronously block activate()/viewWillAppear/viewWillLayoutSubviews
        // with a UIPasteboard read that may trigger a system permission alert.
        scheduleQuickReceiveClipboardRead(startedAt: .now())
    }
    private func restorePreferredInput() {
        let input = lifecycle.preferredInput.interaction
        guard state != .translationPreview || input == .hostEditing else { return }
        if state != input {
            stopWork(); session = nil
            interaction = .init(state: input)
        }
        restoreActiveComposition()
    }
    private func restoreActiveComposition() {
        guard let engine else { return }
        engine.reset()
        let saved = state == .hostEditing ? nil : diskSnapshot?.pinyin
        if let saved, saved.pinyin == compositionText { try? engine.restore(saved) }
        else if !compositionText.isEmpty {
            if LocalPinyinEngine.isT9Input(compositionText) { _ = engine.typeT9(compositionText) }
            else { _ = engine.typeASCII(compositionText) }
        }
        page = 0; updateCandidates()
    }
    private func restorePendingPreview(documentID: UUID?) {
        guard !draft.hasUnverifiedInsertion, !draftConflict, session == nil,
              let record = try? previewStore?.load(documentID: documentID, now: now()),
              let point = try? currentPoint() else { return }
        do {
            session = try .init(restoring: record, draft: draft, settings: requestSettings, point: point, now: now())
            interaction = .init(state: .translationPreview); previewCacheID = record.request.id
            notice = "待确认译文已恢复；请重新确认原输入框光标后插入。"
        } catch { notice = "上次译文仍受会话保护，当前草稿保留；请重新翻译或回到原输入框。" }
    }
    private func savePreview() {
        guard !manualDraftResult, let session, session.phase == .preview, session.point.snapshot.documentID != nil else { return }
        guard let previewStore else {
            notice = "译文仍在当前键盘中，临时恢复保存不可用；原文保留。"; return
        }
        do { try previewStore.save(.init(session: session, now: now()), now: now()); previewCacheID = session.request.id }
        catch { notice = "译文仍在当前键盘中，临时恢复保存未完成；原文保留。" }
    }
    private func clearPreview() {
        if let id = session?.request.id ?? previewCacheID { try? previewStore?.clear(requestID: id) }
        previewCacheID = nil
    }
    @discardableResult private func clearRecentCache(owner: UUID?) -> Bool {
        guard let owner else { return true }
        revokedRecentIDs.insert(owner)
        do {
            guard let transient else { throw TranslationFailure.unavailable("临时缓存不可用。") }
            try transient.clear(expectedTicketID: owner)
            return true
        } catch {
            recent.notice = "本次操作已取消；本机临时缓存清理尚未完成，最多保留至本次短期流程到期。不会在当前会话恢复或自动上传。"
            return false
        }
    }
    private func persistRecent(newFlow: Bool = false) {
        guard let ticket = lifecycle.recentTicket, ticket.isCurrent(now: now()) else { return }
        let ownsPayload = ticket.isValid(documentID: lifecycle.activeDocumentID, now: now())
        guard ownsPayload || ticket.stage == .modeOnly else { return }
        guard let transient else {
            recent.notice = "本次内容仍在当前键盘；临时恢复保存不可用，请核对后操作。"; return
        }
        do {
            try transient.save(ticket: ticket, payload: ownsPayload ? recent.exportPayload() : nil,
                                expectedTicketID: newFlow ? nil : ticket.id, now: now())
            recentCacheID = ticket.id
        } catch { recent.notice = "本次内容仍在当前键盘；临时恢复保存未完成，请核对后操作。" }
    }
    private func recentChanged(_ event: RecentReplyEvent) {
        guard recentMode else { return }
        switch event {
        case .pasteStarted:
            if lifecycle.recentTicket?.isValid(documentID: currentDocumentID, now: now()) != true {
                lifecycle.select(mode: .recentReplies, documentID: currentDocumentID,
                                 now: now())
                persistRecent(newFlow: true)
            } else { lifecycle.markRecentActive(changeCount: nil); persistRecent() }
        case .translationStarted:
            // Translating an already displayed original is not a new paste.
            // Keep its existing recovery deadline; never renew an expired lease.
            guard lifecycle.recentTicket?.isValid(documentID: currentDocumentID, now: now()) == true else { return }
            lifecycle.markRecentActive(changeCount: nil); persistRecent()
        case .pasteFinished:
            lifecycle.markRecentActive(changeCount: nil); persistRecent()
        case .translated:
            lifecycle.completeRecent(); persistRecent()
        case .cleared, .cancelled:
            clearRecentCache(owner: lifecycle.recentTicket?.id ?? recentCacheID)
            lifecycle.invalidateRecentContinuation(); recentCacheID = nil
        }
    }
    func refresh() {
        refreshHostControls()
        fullAccess = fullAccessProvider()
        if recentMode { recent.reload() }
        if quickReceivePresented { quickReceive.reload() }
        do {
            if fullAccess {
                var fresh = try readSendSettings()
                fresh.source = .chinese
                if fresh.target != settings.target || fresh.tone != settings.tone || fresh.source != settings.source ||
                    fresh.selectedProvider != settings.selectedProvider || fresh.providerConfiguration != settings.providerConfiguration ||
                    fresh.fastMode != settings.fastMode { invalidateConfiguration() }
                let previousLayout = settings.inputLayout
                settings = fresh
                try? local?.saveSettings(fresh)
                if previousLayout != fresh.inputLayout {
                    reconcileInputLayoutChange(to: fresh.inputLayout)
                }
            }
            let permitted = settings.allowsSelectedProviderOnKeyboard
            if fullAccess && permitted {
                connection = "本地输入 · 点击翻译后使用 " + settings.selectedProvider.displayName
            } else {
                connection = fullAccess ? "请在主 App 开启并连接键盘直接翻译" : "本地输入可用 · 翻译需要允许完全访问"
                if working || (inlineWorking && !usesInlineHostFixture) { stopWork() }
            }
        } catch {
            var status = SIWCAuthorizationStatus()
            connection = status.rememberFailure(error)
        }
    }
    private func restore() throws {
        guard let local else { return }
        guard !draftConflict else { notice = "另一输入框已更新草稿；请先选择保留哪份原文。"; return }
        storageReadable = false
        let saved = try local.load()
        storageReadable = true
        if saved != diskSnapshot, let saved {
            clearHostCompositionState()
            temporaryHostDocumentID = nil
            stopWork(); session = nil; draft = saved.buffer; english = saved.englishMode
            interaction = .init(state: lifecycle.preferredInput.interaction)
            hostDocumentID = saved.hostDocumentID; hostPendingInput = nil
            nativeMarkPresentationDocumentID = saved.hostNativeMarkPresentationDocumentID
            let activePinyin = state == .hostEditing ? nil : saved.pinyin
            if let activePinyin {
                do { try engine?.restore(activePinyin) }
                catch { notice = "未确认拼音已保留，请重新核对候选。" }
            } else { engine?.reset() }
            if engine?.compositionString != compositionText, let engine {
                engine.reset()
                if LocalPinyinEngine.isT9Input(compositionText) { _ = engine.typeT9(compositionText) }
                else { _ = engine.typeASCII(compositionText) }
            }
        }
        diskSnapshot = saved
        if var cached = try local.loadSettings() {
            cached.source = .chinese
            settings = cached
        }
        updateCandidates()
    }
    private var savedValue: SavedKeyboardDraft {
        let currentPinyin = engine?.compositionState()
        let aiPinyin: PinyinCompositionState? = draft.composition.isEmpty ? nil :
            (state != .hostEditing && currentPinyin?.pinyin == draft.composition ? currentPinyin :
                (diskSnapshot?.pinyin?.pinyin == draft.composition ? diskSnapshot?.pinyin : .init(pinyin: draft.composition)))
        let persistedPendingInput = hostPendingInput?.documentID != nil ? hostPendingInput : nil
        return .init(buffer: draft, pinyin: aiPinyin, englishMode: english,
                     interactionState: state == .hostEditing && temporaryHostDocumentID == nil ? .hostEditing : .aiComposing,
                     hostPinyin: nil, hostDocumentID: hostDocumentID,
                     hostNativeMarkPresentationDocumentID: nativeMarkPresentationDocumentID,
                     hostPendingInput: persistedPendingInput)
    }
    private func save() throws {
        guard let local, storageReadable else {
            draftConflict = true
            if let local { _ = try? local.saveRecovery(savedValue, id: recoveryID) }
            throw TranslationFailure.unavailable("草稿无法安全保存；原文字仍保留，尚未自动重试写入。")
        }
        do { let value = savedValue; try local.compareAndSave(expected: diskSnapshot, value: value); diskSnapshot = value }
        catch { draftConflict = true; _ = try? local.saveRecovery(savedValue, id: recoveryID); throw error }
    }
    func resolveConflict(useThisDraft: Bool) {
        guard draftConflict, let local else { return }
        do {
            let thisDraft = savedValue
            try local.saveRecovery(thisDraft, id: recoveryID)
            let latest = try local.load()
            if useThisDraft {
                guard latest?.buffer.hasUnverifiedInsertion != true, latest?.hostPendingInput == nil else {
                    throw TranslationFailure.unavailable("另一份草稿有尚未核对的插入，请先载入并核对；不能绕过重复插入保护。")
                }
                if let latest { try local.saveRecovery(latest, id: UUID()) }
                try local.compareAndSave(expected: latest, value: thisDraft)
                diskSnapshot = thisDraft
            }
            stopWork(); session = nil; draftConflict = false
            diskSnapshot = nil
            try restore(); notice = "草稿已恢复，两份冲突前原文均保留在本机；请重新翻译。"
        } catch { notice = error.localizedDescription + " 本页原文仍保留，未插入。" }
    }
    private func stopWork() {
        retainedInlineTranslation = nil
        clearSentTranslationForSpeech()
        inlineVisibleOffer = nil
        inlinePreparation?.cancel(); inlinePreparation = nil
        run = nil; sendCandidates.cancel(); interaction.translationFailed()
        inlineAnchor = nil; inlineWorking = false
        if manualDraftResult { session = nil; manualDraftResult = false }
    }
    @discardableResult private func edited() -> Bool {
        semanticEmojiOffer = nil
        clearPreview()
        stopWork(); session?.invalidateConfiguration()
        var saved = false
        do { try save(); saved = true } catch { notice = error.localizedDescription }
        page = 0; updateCandidates()
        return saved
    }
    var editBlockReason: KeyboardLifecycleEvent.EditBlockReason {
        if recentMode { return .recentMode }
        if draftConflict { return .draftConflict }
        if draft.hasUnverifiedInsertion { return .unverifiedDraftInsertion }
        if hasActiveHostPendingInput { return .hostPendingInput }
        if state != .aiComposing && state != .hostEditing { return .unsupportedInteractionState }
        if temporaryHostDocumentID != nil && currentDocumentID != temporaryHostDocumentID { return .temporaryHostMismatch }
        guard let p = proxy() else { return .proxyUnavailable }
        if point(for: p).hasOpaqueNonEmptyContext { return .opaqueContext }
        return .none
    }
    private func recordCoordinatorLifecycle(_ event: KeyboardLifecycleEvent.Event,
                                            hasDocumentID: Bool? = nil,
                                            blockReason: KeyboardLifecycleEvent.EditBlockReason? = nil) {
        let p = proxy()
        let docPresent = hasDocumentID ?? (p.flatMap { UIKitHostDocument.identifier(of: $0) } != nil)
        recordLifecycleEvent(.init(
            timestamp: now(),
            event: event,
            hostIsActive: p != nil,
            hasWindow: p != nil,
            hasDocumentID: docPresent,
            editBlockReason: blockReason ?? editBlockReason
        ))
    }
    private var canEdit: Bool {
        !recentMode && !draftConflict && !draft.hasUnverifiedInsertion && !hasActiveHostPendingInput &&
        (state == .aiComposing || state == .hostEditing) &&
        (temporaryHostDocumentID == nil || currentDocumentID == temporaryHostDocumentID)
    }
    func type(_ key: String) {
        if english { englishShift.breakTapSequence() }
        applyTypedInput(key)
    }
    @discardableResult private func applyTypedInput(_ key: String) -> Bool {
        clearTransientNotice()
        retainedInlineTranslation = nil
        inlineSendNotice = nil
        clearSentTranslationForSpeech()
        guard canEdit else {
            recordCoordinatorLifecycle(.inputBlocked)
            notice = "请先结束预览、处理保存冲突或核对上次写入；原文保留。"
            return false
        }
        semanticEmojiOffer = nil
        if state == .hostEditing {
            let accepted = typeHost(key)
            if english { updateCandidates() }
            else if !hasComposition { refreshEmailDomains() }
            return accepted
        }
        do {
            if routesToPinyinComposition(key) {
                guard let engine, compositionIsSynchronized() else { return false }
                guard engine.typeASCII(key) else { notice = spellingLimitNotice; return false }
                try draft.setComposition(engine.compositionString)
            } else { try draft.insertCommitted(key) }
            notice = "原文保存在键盘内，尚未写入聊天框。"
            return edited()
        } catch {
            notice = error.localizedDescription
            return false
        }
    }
    func pasteText() {
        clearTransientNotice()
        let clickedAt = now(), started = ContinuousClock.now
        if let previous = pendingToolbarPaste { finishToolbarPaste(previous.id, .superseded) }
        retainedInlineTranslation = nil
        inlineSendNotice = nil
        clearSentTranslationForSpeech()
        let point = try? currentPoint()
        let issue = toolbarPastePreflight(at: point)
        let paste = ToolbarPaste(clickedAt: clickedAt, started: started, initial: point, atClick: toolbarPasteSample(at: point),
                                clipboardVersion: issue == nil ? pasteboardChangeCount() : nil,
                                draftRevision: draft.revision, mode: state)
        pendingToolbarPaste = paste
        if let issue { finishToolbarPaste(paste.id, issue); return }

        // The first read may precede UIKit's caret callback after foregrounding,
        // or overlap an active appearance/layout transition. Keep the same tap
        // alive within its original recovery window while avoiding blocking layout.
        if !isInLayoutTransition(),
           let point, pasteTargetIssue(point) == nil, point.snapshot.documentID == lifecycle.activeDocumentID {
            completeToolbarPaste(paste.id, at: point)
        } else {
            scheduleToolbarPasteRecheck(for: paste)
        }
    }

    private func scheduleToolbarPasteRecheck(for paste: ToolbarPaste) {
        toolbarPasteTask?.cancel()
        toolbarPasteTask = Task { @MainActor [weak self] in
            if self?.isInLayoutTransition() == true {
                for _ in 0..<12 {
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                    guard let self, self.pendingToolbarPaste?.id == paste.id else { return }
                    if !self.isInLayoutTransition() {
                        self.recheckToolbarPaste(paste.id)
                        break
                    }
                }
            } else {
                do { try await Task.sleep(for: .milliseconds(55)) } catch { return }
                self?.recheckToolbarPaste(paste.id)
            }
            guard let self, self.pendingToolbarPaste?.id == paste.id else { return }
            let deadline = paste.started.advanced(by: Self.toolbarPasteRecoveryWindow)
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            self.expireToolbarPaste(paste.id)
        }
    }

    private func toolbarPastePreflight(at point: KeyboardInsertionPoint?) -> KeyboardToolbarPasteTrace.Outcome? {
        guard toolbarPasteActive else { return .inactive }
        guard !recentMode, !draftConflict, !draft.hasUnverifiedInsertion, !hasActiveHostPendingInput,
              state == .aiComposing || state == .hostEditing,
              !inlineWorking, !quickReceivePresented, !languagePicker else { return .blockedEditingState }
        guard compositionScope(at: point) != .currentOrUnverified else { return .composing }
        return fullAccessProvider() ? nil : .fullAccessRequired
    }

    private func pasteTargetIssue(_ point: KeyboardInsertionPoint?) -> KeyboardToolbarPasteTrace.Outcome? {
        guard let point else { return .proxyUnavailable }
        guard point.snapshot.documentID != nil else { return .documentUnavailable }
        // Bounded left/right context describes the caret; full-field
        // completeness is only needed by translation replacement.
        return point.canInsertWithoutReplacingSelection || point.snapshot.hasSelection ? nil : .caretUnavailable
    }

    private func recheckToolbarPaste(_ id: UUID) {
        guard var paste = pendingToolbarPaste, paste.id == id else { return }
        let elapsed = Self.pasteMilliseconds(since: paste.started)
        paste.recheckMilliseconds = elapsed
        pendingToolbarPaste = paste
        // iOS can suspend the extension. Never run a delayed tap on a much
        // later foreground, even if it happens to expose the same text.
        guard paste.started.duration(to: .now) <= Self.toolbarPasteRecoveryWindow else {
            finishToolbarPaste(id, .recheckExpired); return
        }
        guard !isInLayoutTransition() else { return }
        let current = try? currentPoint()
        if let issue = toolbarPastePreflight(at: current) { finishToolbarPaste(id, issue); return }
        guard !paste.targetChanged else { finishToolbarPaste(id, .positionChanged); return }
        guard paste.clipboardVersion != nil else { finishToolbarPaste(id, .clipboardVersionUnavailable); return }
        // A transiently missing caret leaves this tap eligible for the first
        // valid host callback. The deadline never attempts an insertion.
        guard let current, pasteTargetIssue(current) == nil,
              let documentID = current.snapshot.documentID else { return }
        if let initial = paste.initial {
            if let initialID = initial.snapshot.documentID, initialID != documentID {
                finishToolbarPaste(id, .documentChanged); return
            }
            // When UIKit omitted the ID but supplied readable context, retain
            // that position as evidence. Unavailable context is never reused.
            let sample = initial.snapshot
            if sample.before?.isEmpty == false || sample.after?.isEmpty == false || sample.hasSelection || !initial.hasText {
                let after = current.snapshot
                guard sample.before == after.before, sample.after == after.after, sample.selected == after.selected else {
                    finishToolbarPaste(id, .positionChanged); return
                }
            }
        }
        guard paste.observed.map({ $0 == current }) != false,
              paste.draftRevision == draft.revision, paste.mode == state else {
            finishToolbarPaste(id, .positionChanged); return
        }
        // Synchronize the same live host before any clipboard read. This uses
        // the already verified snapshot and also restores hostHasText.
        refreshHostControls(using: current)
        guard pendingToolbarPaste?.id == id, paste.draftRevision == draft.revision, paste.mode == state,
              current == (try? currentPoint()), documentID == lifecycle.activeDocumentID else {
            finishToolbarPaste(id, .positionChanged); return
        }
        completeToolbarPaste(id, at: current)
    }

    private func expireToolbarPaste(_ id: UUID) {
        guard let paste = pendingToolbarPaste, paste.id == id else { return }
        pendingToolbarPaste?.recheckMilliseconds = Self.pasteMilliseconds(since: paste.started)
        finishToolbarPaste(id, pasteTargetIssue(try? currentPoint()) ?? .recheckExpired)
    }

    private func completeToolbarPaste(_ id: UUID, at point: KeyboardInsertionPoint) {
        guard let paste = pendingToolbarPaste, paste.id == id else { return }
        guard !isInLayoutTransition() else {
            if toolbarPasteTask == nil { scheduleToolbarPasteRecheck(for: paste) }
            return
        }
        if let issue = toolbarPastePreflight(at: point) { finishToolbarPaste(id, issue); return }
        guard canEdit, lifecycle.activeDocumentID == point.snapshot.documentID else {
            finishToolbarPaste(id, .positionChanged); return
        }
        let stateVersion = hostChangeCount
        guard paste.clipboardVersion == pasteboardChangeCount() else {
            finishToolbarPaste(id, .clipboardChanged, clipboardChanged: true); return
        }
        pendingToolbarPaste?.clipboardUnchanged = paste.clipboardVersion.map { _ in true }
        let text = readClipboardForExplicitEntry()
        // The system may show a paste-permission prompt inside the getter.
        // Absence or a new UUID means this tap no longer owns the operation.
        guard pendingToolbarPaste?.id == id else { return }
        guard paste.clipboardVersion == pasteboardChangeCount() else {
            finishToolbarPaste(id, .clipboardChanged, clipboardChanged: true); return
        }
        guard point == (try? currentPoint()), toolbarPastePreflight(at: point) == nil,
              canEdit, paste.mode == state, paste.draftRevision == draft.revision,
              stateVersion == hostChangeCount else { finishToolbarPaste(id, .positionChanged); return }
        guard let text, !text.isEmpty else { finishToolbarPaste(id, .clipboardUnavailable); return }
        guard text.utf8.count <= 64 * 1024, !text.contains("\0") else { finishToolbarPaste(id, .invalidText); return }
        // A newline-only insert can act as Return in some chat fields.
        guard !text.allSatisfy(\.isNewline) else { finishToolbarPaste(id, .newlineOnly); return }
        do {
            if paste.mode == .aiComposing { enterHostEditing() }
            guard pendingToolbarPaste?.id == id, state == .hostEditing, canEdit,
                  stateVersion == hostChangeCount, point == (try? currentPoint()) else {
                finishToolbarPaste(id, .positionChanged); return
            }
            try rememberSendToolbarSelection()
            guard paste.clipboardVersion == pasteboardChangeCount() else {
                finishToolbarPaste(id, .clipboardChanged, clipboardChanged: true); return
            }
            let outcome = try commitHostTextOutcome(text, expectedPoint: point, isExplicitToolbarPaste: true)
            page = 0; updateCandidates()
            let traceOutcome: KeyboardToolbarPasteTrace.Outcome
            switch outcome {
            case .confirmed: traceOutcome = .inserted
            case .unverifiedWrite: traceOutcome = .writeUnverified
            case .abortedBeforeWrite: traceOutcome = .positionChanged
            }
            finishToolbarPaste(id, traceOutcome)
        } catch {
            finishToolbarPaste(id, .localWriteFailed)
        }
    }

    private func observeToolbarPaste(at point: KeyboardInsertionPoint?) {
        guard let paste = pendingToolbarPaste, toolbarPasteTask != nil else { return }
        if let seen = paste.observed, point != seen {
            pendingToolbarPaste?.targetChanged = true
        } else if paste.observed == nil, let point, pasteTargetIssue(point) == nil {
            pendingToolbarPaste?.observed = point
            // Run after the enclosing host refresh has bound the new snapshot.
            // Only the first usable observation can schedule this recheck.
            let id = paste.id
            Task { @MainActor [weak self] in self?.recheckToolbarPaste(id) }
        }
    }

    private func toolbarPasteSample(at point: KeyboardInsertionPoint?) -> KeyboardToolbarPasteTrace.HostSample {
        .init(active: toolbarPasteActive, version: hostChangeCount, point: point,
              bound: lifecycle.activeDocumentID, compositionScope: compositionScope(at: point))
    }

    private static func pasteMilliseconds(since started: ContinuousClock.Instant) -> Double {
        let elapsed = started.duration(to: .now).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1_000_000_000_000_000
    }

    private func finishToolbarPaste(_ id: UUID, _ outcome: KeyboardToolbarPasteTrace.Outcome,
                                    clipboardChanged: Bool? = nil) {
        guard let paste = pendingToolbarPaste, paste.id == id else { return }
        pendingToolbarPaste = nil
        toolbarPasteTask?.cancel(); toolbarPasteTask = nil
        recordToolbarPaste(.init(traceID: id, clickedAt: paste.clickedAt, atClick: paste.atClick,
                                 atEnd: toolbarPasteSample(at: try? currentPoint()),
                                 clipboardVersionChanged: clipboardChanged ?? paste.clipboardUnchanged.map { !$0 },
                                 recheckMilliseconds: paste.recheckMilliseconds,
                                 elapsedMilliseconds: Self.pasteMilliseconds(since: paste.started), outcome: outcome))
        switch outcome {
        case .proxyUnavailable, .documentUnavailable, .caretUnavailable, .recheckExpired:
            setTransientPasteNotice("输入框位置无法确认，未粘贴。")
        case .documentChanged, .positionChanged:
            setTransientPasteNotice("输入位置已改变，未粘贴。")
        case .composing: setTransientPasteNotice("请先确认当前拼音，再粘贴。")
        case .fullAccessRequired: setTransientPasteNotice("请先允许键盘完全访问，再粘贴。")
        case .clipboardChanged: setTransientPasteNotice("剪贴板已更新，本次未粘贴。")
        case .clipboardVersionUnavailable, .clipboardUnavailable: setTransientPasteNotice("没有可粘贴的文字，或未允许粘贴。")
        case .invalidText: setTransientPasteNotice("剪贴板文字过长或包含不支持的字符，未粘贴。")
        case .newlineOnly: setTransientPasteNotice("剪贴板只有换行，未粘贴。")
        case .localWriteFailed: setTransientPasteNotice("无法保存粘贴状态，原文保留。")
        default: break
        }
    }

    private func setTransientPasteNotice(_ message: String) {
        transientNoticeTask?.cancel()
        transientNoticeText = message
        notice = message
        let duration = transientNoticeDuration
        transientNoticeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            guard !Task.isCancelled else { return }
            self?.clearTransientNotice(matching: message)
        }
    }

    func clearTransientNotice(matching expected: String? = nil) {
        transientNoticeTask?.cancel()
        transientNoticeTask = nil
        guard let active = transientNoticeText else { return }
        guard expected == nil || expected == active else { return }
        transientNoticeText = nil
        if notice == active { notice = "" }
    }

    /// Routes a visible letter key. Chinese Shift deliberately emits literal
    /// uppercase Latin; unshifted Chinese keys remain pinyin decoder input.
    func typeLetter(_ letter: String) {
        let text = KeyboardLetterRows.primary(letter, shift: letterShifted)
        if applyTypedInput(text), english { englishShift.didEnterLetter() }
    }
    func toggleLetterShift(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        clearTransientNotice()
        if english { englishShift.tap(at: time) }
        else { caps.toggle() }
    }
    func chooseSemanticEmoji(_ emoji: String, offerID: UUID) {
        clearTransientNotice()
        clearSentTranslationForSpeech()
        guard let offer = semanticEmojiOffer, offer.id == offerID, offer.values.contains(emoji) else { return }
        semanticEmojiOffer = nil
        guard canEdit, !hasComposition, !quickReceivePresented, !languagePicker, !inlineWorking else { return }
        switch offer.scope {
        case .host(let point):
            guard state == .hostEditing, point == (try? currentPoint()) else { return }
            insertEmoji(emoji, at: point)
        case .draft(let revision):
            guard state == .aiComposing, draft.revision == revision else { return }
            insertEmoji(emoji)
        }
        updateCandidates()
    }

    private func offerEmoji(for confirmedWord: String, in documentID: UUID?) {
        guard !hasComposition else { return }
        let values = KeyboardEmojiSuggestions.forConfirmedWord(confirmedWord)
        guard !values.isEmpty else { return }
        if state == .hostEditing {
            guard let documentID, documentID == lifecycle.activeDocumentID,
                  let point = try? currentPoint(), point.snapshot.documentID == documentID,
                  point.canInsertWithoutReplacingSelection,
                  point.snapshot.before?.hasSuffix(confirmedWord) == true else { return }
            semanticEmojiOffer = .init(values: values, scope: .host(point))
        } else {
            semanticEmojiOffer = .init(values: values, scope: .draft(draft.revision))
        }
    }

    func insertEmoji(_ emoji: String, at expectedPoint: KeyboardInsertionPoint? = nil) {
        clearTransientNotice()
        retainedInlineTranslation = nil
        clearSentTranslationForSpeech()
        guard canEdit else { return }
        semanticEmojiOffer = nil
        do {
            let confirmed: Bool
            if state == .hostEditing {
                try discardDetachedHostCompositionForNewInput()
                let anchor: HostEditingAnchor?
                if let expectedPoint { anchor = try HostEditingAnchor(point: expectedPoint) }
                else { anchor = hostComposition.isEmpty ? nil : try anchorForComposition() }
                confirmed = try commitHostText(emoji, anchor: anchor, expectedPoint: expectedPoint)
            } else {
                try draft.insertEmoji(emoji)
                confirmed = edited()
            }
            if confirmed, let recent = emojiHistory?.record(emoji, at: now()) { recentEmoji = recent }
        } catch { notice = error.localizedDescription }
    }

    private static func isPinyin(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.allSatisfy { (97...122).contains($0) || $0 == 39 }
    }
    private func routesToPinyinComposition(_ key: String) -> Bool {
        guard !english, layout == "letters", Self.isPinyin(key) else { return false }
        if key == "'" {
            return !compositionText.isEmpty && !isT9Composing
        }
        return true
    }
    private func typeHost(_ key: String) -> Bool {
        do {
            if key.contains("\n") { newline(); return false }
            try discardDetachedHostCompositionForNewInput()
            if routesToPinyinComposition(key) {
                guard let engine else { throw LocalPinyinFailure.engineUnavailable }
                if hostComposition.isEmpty {
                    inlineAnchor = nil
                    let at = try currentPoint()
                    if at.snapshot.documentID == nil || at.hasOpaqueNonEmptyContext {
                        guard !at.snapshot.hasSelection else { throw TranslationFailure.unavailable("请先取消聊天框选区。") }
                        unboundCompositionPoint = at
                        hostAnchor = nil
                        if at.hasOpaqueNonEmptyContext {
                            recordCoordinatorLifecycle(.opaqueContextCompositionFallback,
                                                       hasDocumentID: true,
                                                       blockReason: .opaqueContext)
                        }
                    } else {
                        hostAnchor = try HostEditingAnchor(point: at)
                    }
                    hostDocumentID = at.snapshot.documentID
                }
                _ = try anchorForComposition()
                guard compositionIsSynchronized() else { return false }
                guard engine.typeASCII(key) else { notice = spellingLimitNotice; return false }
                hostComposition = engine.compositionString
                if unboundCompositionPoint == nil { try save() }
                syncHostMarkedComposition()
                page = 0; updateCandidates()
                notice = "拼音仅临时组合，选择中文后写入聊天框。"
                return true
            } else {
                guard hostComposition.isEmpty else { throw TranslationFailure.unavailable("请先选择当前拼音候选。") }
                return try commitHostText(key)
            }
        } catch {
            if proxy() == nil {
                recordCoordinatorLifecycle(.inputBlocked, hasDocumentID: false, blockReason: .proxyUnavailable)
            }
            notice = error.localizedDescription + " 未确认内容保留。"
            return false
        }
    }
    private func reconcileInputLayoutChange(to nextLayout: KeyboardInputLayout) {
        guard hasComposition, let engine else { return }
        let incompatible = (nextLayout == .t9NineKey && !engine.isT9Active) ||
                           (nextLayout == .qwerty26 && engine.isT9Active)
        if incompatible {
            resetT9Composition()
        }
    }

    @discardableResult func typeT9Digit(_ digit: String) -> Bool {
        clearTransientNotice()
        retainedInlineTranslation = nil
        inlineSendNotice = nil
        clearSentTranslationForSpeech()
        guard canEdit else {
            recordCoordinatorLifecycle(.inputBlocked)
            notice = "请先结束预览、处理保存冲突或核对上次写入；原文保留。"
            return false
        }
        guard !english, layout == "letters" else { return false }
        semanticEmojiOffer = nil
        if state == .hostEditing {
            do {
                try discardDetachedHostCompositionForNewInput()
                guard let engine else { throw LocalPinyinFailure.engineUnavailable }
                if hostComposition.isEmpty {
                    inlineAnchor = nil
                    let at = try currentPoint()
                    if at.snapshot.documentID == nil || at.hasOpaqueNonEmptyContext {
                        guard !at.snapshot.hasSelection else { throw TranslationFailure.unavailable("请先取消聊天框选区。") }
                        unboundCompositionPoint = at
                        hostAnchor = nil
                        if at.hasOpaqueNonEmptyContext {
                            recordCoordinatorLifecycle(.opaqueContextCompositionFallback,
                                                       hasDocumentID: true,
                                                       blockReason: .opaqueContext)
                        }
                    } else {
                        hostAnchor = try HostEditingAnchor(point: at)
                    }
                    hostDocumentID = at.snapshot.documentID
                }
                _ = try anchorForComposition()
                guard compositionIsSynchronized() else { return false }
                guard engine.typeT9(digit) else {
                    if digit != "'" && digit != "1" { notice = spellingLimitNotice }
                    return false
                }
                hostComposition = engine.compositionString
                if unboundCompositionPoint == nil { try save() }
                syncHostMarkedComposition()
                page = 0; updateCandidates()
                notice = "拼音仅临时组合，选择中文后写入聊天框。"
                return true
            } catch {
                if proxy() == nil {
                    recordCoordinatorLifecycle(.inputBlocked, hasDocumentID: false, blockReason: .proxyUnavailable)
                }
                notice = error.localizedDescription + " 未确认内容保留。"
                return false
            }
        }
        do {
            guard let engine, compositionIsSynchronized() else { return false }
            guard engine.typeT9(digit) else {
                if digit != "'" && digit != "1" { notice = spellingLimitNotice }
                return false
            }
            try draft.setComposition(engine.compositionString, forceRevision: true)
            notice = "原文保存在键盘内，尚未写入聊天框。"
            return edited()
        } catch {
            notice = error.localizedDescription
            return false
        }
    }

    func typeT9Separator() {
        guard isT9Composing else { return }
        _ = typeT9Digit("'")
    }

    func selectT9Syllable(_ syllable: String) {
        clearTransientNotice()
        clearSentTranslationForSpeech()
        guard canEdit, isT9Composing, let engine, compositionIsSynchronized() else { return }
        guard engine.selectT9Syllable(syllable) else { return }
        if state == .hostEditing {
            syncHostMarkedComposition()
        }
        page = 0; updateCandidates()
    }

    func resetT9Composition() {
        clearTransientNotice()
        retainedInlineTranslation = nil
        inlineSendNotice = nil
        clearSentTranslationForSpeech()
        cancelBackspacePress()
        guard canEdit, hasComposition || nativeHostMark != nil else { return }
        semanticEmojiOffer = nil
        if state == .hostEditing {
            try? clearHostMark()
            let wasUnbound = unboundCompositionPoint != nil
            hostComposition = ""
            hostAnchor = nil
            unboundCompositionPoint = nil
            engine?.reset()
            if !wasUnbound { try? save() }
            refreshHostControls()
            page = 0; updateCandidates()
            notice = ""
        } else {
            try? draft.setComposition("", forceRevision: true)
            engine?.reset()
            edited()
        }
    }

    func confirmT9Pinyin() {
        clearTransientNotice()
        clearSentTranslationForSpeech()
        guard canEdit, hasComposition else { return }
        do {
            guard try commitRawSpelling() else { return }
            if state == .hostEditing { page = 0; updateCandidates() }
            else { edited() }
        } catch {
            notice = error.localizedDescription + " 拼音仍保留，未自动重试。"
        }
    }

    func choose(_ index: Int, generation: UUID? = nil, isExplicit: Bool = true) {
        clearTransientNotice()
        inlineSendNotice = nil
        clearSentTranslationForSpeech()
        if let generation, generation != candidateGeneration { return }
        guard canEdit else { return }
        if english { chooseEnglish(index); return }
        let priorBuffer = draft, priorEngine = engine?.compositionState(), priorHost = hostComposition
        let documentID = state == .hostEditing ? currentDocumentID : nil
        var confirmedWord: String?
        do {
            if !compositionText.isEmpty, let engine {
                guard compositionIsSynchronized() else { return }
                let learningPinyin: String? = engine.isT9Active
                    ? engine.t9CandidatePinyin(at: index)
                    : priorEngine?.pinyin
                if state == .hostEditing {
                    let anchor = try anchorForComposition()
                    if let chinese = engine.chooseCandidate(at: index) {
                        hostComposition = engine.compositionString
                        let selection = learningPinyin.flatMap { py in
                            hostComposition.isEmpty ? PinyinLearningSelection(pinyin: py, isExplicit: isExplicit) : nil
                        }
                        if try commitHostText(chinese, anchor: anchor, pinyinSelection: selection) {
                            confirmedWord = chinese
                        }
                    } else {
                        hostComposition = engine.compositionString
                        if unboundCompositionPoint == nil { try save() }
                        syncHostMarkedComposition()
                    }
                } else if let chinese = engine.chooseCandidate(at: index) {
                    try draft.commitCandidate(chinese, remainingComposition: engine.compositionString)
                    if edited() {
                        confirmedWord = chinese
                        if let learningPinyin, engine.compositionString.isEmpty {
                            engine.recordConfirmedSelection(.init(pinyin: learningPinyin, isExplicit: isExplicit),
                                                            word: chinese, at: now())
                        }
                    }
                } else { try draft.setComposition(engine.compositionString, forceRevision: true); edited() }
            } else if predictions.indices.contains(index) {
                let word = predictions[index]
                if state == .hostEditing {
                    if try commitHostText(word) { confirmedWord = word }
                } else {
                    try draft.insertCommitted(word)
                    if edited() { confirmedWord = word }
                }
            }
            page = 0; updateCandidates()
            if let confirmedWord { offerEmoji(for: confirmedWord, in: documentID) }
        } catch {
            draft = priorBuffer; hostComposition = priorHost
            if let priorEngine { try? engine?.restore(priorEngine) }
            syncHostMarkedComposition()
            updateCandidates(); notice = error.localizedDescription + " 原拼音与候选仍保留。"
        }
    }
    func previousCandidate() { page = max(0, page - 1); updateCandidates() }
    func nextCandidate() { if (page + 1) * 6 < candidateCount { page += 1; updateCandidates() } }
    func undoCandidate() {
        guard canEdit, let engine, !compositionText.isEmpty, compositionIsSynchronized() else { return }
        engine.undoLastChoice()
        if state == .hostEditing {
            hostComposition = engine.compositionString
            if unboundCompositionPoint == nil { try? save() }
            syncHostMarkedComposition()
            updateCandidates()
        }
        else { try? draft.setComposition(engine.compositionString, forceRevision: true); edited() }
    }
    func beginBackspacePress() {
        clearTransientNotice()
        clearSentTranslationForSpeech()
        guard backspacePress == nil, canEdit, !quickReceivePresented else { return }
        let initialState = state
        let startedWithComposition = hasComposition
        var initialPoint: KeyboardInsertionPoint?
        var initialDocumentID: UUID?
        var baselineAfter: String?

        if initialState == .hostEditing {
            guard let point = try? currentPoint() else { return }
            if !startedWithComposition {
                if Self.isConfirmedEmptyHost(point) { return }
                guard point.snapshot.documentID != nil || !point.snapshot.hasSelection else { return }
            }
            initialPoint = point
            initialDocumentID = point.snapshot.documentID
            baselineAfter = point.snapshot.after ?? ""
        }

        let initialHadEmptyLeft = initialState == .hostEditing && !startedWithComposition &&
            (initialPoint?.snapshot.before?.isEmpty != false)
        let revisionBefore = draft.revision
        let compositionBefore = compositionText
        let generationBefore = hostTextChangeGeneration

        backspace(expectedHostPoint: initialPoint)

        guard canEdit, !quickReceivePresented, state == initialState else { return }
        if startedWithComposition {
            guard hasComposition, compositionText != compositionBefore else { return }
        } else if initialState == .aiComposing {
            guard draft.revision != revisionBefore, draft.insertionOffsetUTF16 > 0 else { return }
        }

        var press = BackspacePress(
            state: initialState,
            startedWithComposition: startedWithComposition,
            documentID: initialDocumentID,
            point: initialPoint,
            baselineAfter: baselineAfter
        )

        if initialState == .hostEditing {
            guard let after = try? currentPoint() else { return }
            if let expectedID = press.documentID, after.snapshot.documentID != expectedID { return }
            if press.documentID == nil, let observedID = after.snapshot.documentID {
                press.documentID = observedID
            }
            guard !after.snapshot.hasSelection,
                  Self.bytesEqual(after.snapshot.after ?? "", press.baselineAfter ?? "") else { return }
            if !startedWithComposition {
                if Self.isConfirmedEmptyHost(after) { return }
                if initialHadEmptyLeft, after.snapshot.before?.isEmpty != false,
                   hostTextChangeGeneration == generationBefore {
                    press.emptyLeftProbe = (generationBefore, .now.advanced(by: Self.backspaceEmptyLeftProbeWindow))
                }
            }
            press.point = after
        }

        backspacePress = press
        let pressID = press.id
        backspaceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.backspaceInitialDelay)
                let clock = ContinuousClock()
                let accelerateAt = clock.now.advanced(by: Self.backspaceAccelerateAfter)
                while !Task.isCancelled {
                    guard self?.repeatBackspace(pressID) == true else {
                        if self?.backspacePress?.id == pressID { self?.cancelBackspacePress() }
                        return
                    }
                    let interval = clock.now < accelerateAt
                        ? Self.backspaceSlowInterval
                        : Self.backspaceFastInterval
                    try await Task.sleep(for: interval)
                }
            } catch { return }
        }
    }

    func finishBackspacePress(acceptTap: Bool) {
        _ = acceptTap
        cancelBackspacePress()
    }

    func cancelBackspacePress() {
        backspaceTask?.cancel()
        backspaceTask = nil
        backspacePress = nil
    }

    private static func isConfirmedEmptyHost(_ point: KeyboardInsertionPoint) -> Bool {
        !point.hasText &&
        (point.snapshot.before ?? "").isEmpty &&
        (point.snapshot.after ?? "").isEmpty &&
        !point.snapshot.hasSelection
    }

    private static func bytesEqual(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    private func reconcileActiveBackspacePress() {
        guard var press = backspacePress else { return }
        guard canEdit, !quickReceivePresented, press.state == state,
              press.startedWithComposition == hasComposition else {
            cancelBackspacePress()
            return
        }
        guard press.state == .hostEditing else { return }
        guard let current = try? currentPoint(),
              !current.snapshot.hasSelection,
              Self.bytesEqual(current.snapshot.after ?? "", press.baselineAfter ?? "") else {
            cancelBackspacePress()
            return
        }
        if let expectedID = press.documentID {
            guard current.snapshot.documentID == expectedID else {
                cancelBackspacePress()
                return
            }
        } else if let observedID = current.snapshot.documentID {
            press.documentID = observedID
        }
        if !press.startedWithComposition, Self.isConfirmedEmptyHost(current) {
            cancelBackspacePress()
            return
        }
        press.point = current
        backspacePress = press
    }

    private func repeatBackspace(_ id: UUID) -> Bool {
        guard var press = backspacePress, press.id == id else { return false }
        guard canEdit, !quickReceivePresented, press.state == state,
              press.startedWithComposition == hasComposition else {
            cancelBackspacePress()
            return false
        }

        if press.state == .hostEditing {
            guard let current = try? currentPoint(),
                  !current.snapshot.hasSelection,
                  Self.bytesEqual(current.snapshot.after ?? "", press.baselineAfter ?? "") else {
                cancelBackspacePress()
                return false
            }
            if let expectedID = press.documentID {
                guard current.snapshot.documentID == expectedID else {
                    cancelBackspacePress()
                    return false
                }
            } else if let observedID = current.snapshot.documentID {
                press.documentID = observedID
            }

            if press.startedWithComposition {
                guard hasComposition else {
                    cancelBackspacePress()
                    return false
                }
            } else {
                if Self.isConfirmedEmptyHost(current) {
                    cancelBackspacePress()
                    return false
                }
                if let pending = press.emptyLeftProbe {
                    let leftRevealed = !(current.snapshot.before ?? "").isEmpty
                    let textChanged = hostTextChangeGeneration != pending.generation
                    if leftRevealed || textChanged {
                        press.emptyLeftProbe = nil
                    } else if ContinuousClock.now < pending.deadline {
                        press.point = current
                        backspacePress = press
                        return true
                    } else {
                        cancelBackspacePress()
                        return false
                    }
                }
            }

            let hadEmptyLeft = !press.startedWithComposition && (current.snapshot.before?.isEmpty != false)
            let compositionBefore = compositionText
            let generationBefore = hostTextChangeGeneration
            press.point = current
            press.repeated = true
            backspacePress = press

            backspace(expectedHostPoint: current)

            guard var updated = backspacePress, updated.id == id,
                  canEdit, !quickReceivePresented, state == .hostEditing else {
                return false
            }
            if updated.startedWithComposition {
                guard hasComposition, compositionText != compositionBefore else {
                    cancelBackspacePress()
                    return false
                }
            }
            guard let after = try? currentPoint(),
                  !after.snapshot.hasSelection,
                  Self.bytesEqual(after.snapshot.after ?? "", updated.baselineAfter ?? "") else {
                cancelBackspacePress()
                return false
            }
            if let expectedID = updated.documentID, after.snapshot.documentID != expectedID {
                cancelBackspacePress()
                return false
            }
            if !updated.startedWithComposition {
                if Self.isConfirmedEmptyHost(after) {
                    cancelBackspacePress()
                    return false
                }
                if hadEmptyLeft, after.snapshot.before?.isEmpty != false,
                   hostTextChangeGeneration == generationBefore {
                    updated.emptyLeftProbe = (generationBefore, .now.advanced(by: Self.backspaceEmptyLeftProbeWindow))
                } else {
                    updated.emptyLeftProbe = nil
                }
            }
            updated.point = after
            backspacePress = updated
            return true
        }

        if press.startedWithComposition {
            guard hasComposition else {
                cancelBackspacePress()
                return false
            }
        } else {
            guard draft.insertionOffsetUTF16 > 0 else {
                cancelBackspacePress()
                return false
            }
        }
        let revisionBefore = draft.revision
        let compositionBefore = compositionText
        press.repeated = true
        backspacePress = press
        backspace(expectedHostPoint: nil)
        guard backspacePress?.id == id else { return false }
        if press.startedWithComposition {
            return hasComposition && compositionText != compositionBefore
        }
        return draft.revision != revisionBefore && draft.insertionOffsetUTF16 > 0
    }

    func backspace(expectedHostPoint: KeyboardInsertionPoint? = nil) {
        clearTransientNotice()
        retainedInlineTranslation = nil
        inlineSendNotice = nil
        clearSentTranslationForSpeech()
        guard canEdit else { return }
        semanticEmojiOffer = nil
        if state == .hostEditing {
            if !hostComposition.isEmpty || nativeHostMark != nil {
                backspaceHostComposition(expectedHostPoint: expectedHostPoint)
            } else if let p = proxy() {
                invalidateHostUndo()
                inlineAnchor = nil
                let document = UIKitHostDocument(p), before = document.point
                if let expectedHostPoint, before != expectedHostPoint { return }
                guard before.snapshot.documentID != nil || !before.snapshot.hasSelection else { return }
                applying = true; HostEditingOperations.deleteBackward(using: document); applying = false
                verifiedHostField = before.snapshot.before?.last.flatMap { tail in
                    verifiedHostField?.reanchoredWholeField(at: before)?.recordingOwnedEdit(
                        removing: String(tail), appending: "", from: before, to: document.point)
                }
                lastHostWord = ""; updateCandidates(); notice = "已删除聊天框中的文字。"
                refreshHostControls()
            } else { notice = "聊天框暂不可用；没有删除内部草稿。" }
            return
        }
        if !draft.composition.isEmpty, let engine {
            if engine.compositionString == draft.composition { engine.backspace(); try? draft.setComposition(engine.compositionString, forceRevision: true) }
            else {
                draft.deleteBackward(); engine.reset()
                if LocalPinyinEngine.isT9Input(draft.composition) { _ = engine.typeT9(draft.composition) }
                else { _ = engine.typeASCII(draft.composition) }
            }
        } else { draft.deleteBackward() }
        edited()
    }
    private func backspaceHostComposition(expectedHostPoint: KeyboardInsertionPoint?) {
        if let expectedHostPoint, (try? currentPoint()) != expectedHostPoint { return }
        let previous = hostComposition.isEmpty ? (nativeHostMark?.spelling ?? "") : hostComposition
        guard !previous.isEmpty else { return }
        let previousEngine = engine?.compositionState()
        let shortened: String
        if let engine, engine.compositionString == previous {
            engine.backspace()
            shortened = engine.compositionString
        } else {
            shortened = String(previous.dropLast())
            engine?.reset()
            if LocalPinyinEngine.isT9Input(shortened) { _ = engine?.typeT9(shortened) }
            else { _ = engine?.typeASCII(shortened) }
        }

        // Keep the old composition and its binding until the host confirms
        // the edit. A host that ignores an empty mark can otherwise leave
        // visible pinyin behind with no keyboard state to edit it.
        if let mark = nativeHostMark {
            let shortenedMark: String
            if shortened.isEmpty || shortened.utf8.count > LocalPinyinEngine.maximumCompositionBytes {
                shortenedMark = ""
            } else if let engine, engine.isT9Active, engine.compositionString == shortened {
                shortenedMark = engine.t9DisplayComposition
            } else {
                shortenedMark = shortened
            }
            applying = true
            defer { applying = false }
            guard let p = proxy(),
                  mark.replaceForBackspace(with: shortenedMark, using: UIKitHostDocument(p),
                                           setMarkedText: p.setMarkedText, unmarkText: p.unmarkText) else {
                if let p = proxy(), let documentID = mark.base.snapshot.documentID {
                    let afterFailedBackspace = UIKitHostDocument(p).point
                    if mark.detectsCorruptedMarkWrite(at: afterFailedBackspace) ||
                       mark.isPresented(at: afterFailedBackspace) {
                        applying = false
                        disableNativeMark(for: documentID, using: p, clearCurrentMark: true, preserveComposition: true)
                    }
                }
                if let previousEngine { try? engine?.restore(previousEngine) }
                notice = "宿主未确认退格。可用系统键盘删除末尾拼音。"
                return
            }
            if shortenedMark.isEmpty {
                nativeHostMark = nil
                hostMarkPresented = false
            } else {
                let updated = NativeHostMark(base: mark.base, spelling: shortenedMark,
                                             checkedSelection: mark.checkedSelection)
                let readback = UIKitHostDocument(p).point
                nativeHostMark = updated
                hostMarkPresented = updated.isPresented(at: readback) ||
                    (hostMarkPresented && readback == updated.base)
            }
        }

        let wasUnbound = unboundCompositionPoint != nil
        hostComposition = shortened
        if shortened.isEmpty {
            hostAnchor = nil
            unboundCompositionPoint = nil
            refreshHostControls()
        }
        notice = ""
        if !wasUnbound {
            do { try save() } catch { notice = error.localizedDescription }
        }
        updateCandidates()
    }

    func moveCursor(_ offset: Int) {
        clearTransientNotice()
        inlineSendNotice = nil
        clearSentTranslationForSpeech()
        guard state == .hostEditing, canEdit else { return }
        guard hostComposition.isEmpty else { notice = "请先选词或删除未确认拼音，再移动光标。"; return }
        guard let p = proxy() else { notice = "输入框暂不可用。"; return }
        semanticEmojiOffer = nil
        invalidateHostUndo()
        inlineAnchor = nil
        applying = true; let moved = HostEditingOperations.moveCursor(offset: offset, using: UIKitHostDocument(p)); applying = false
        notice = moved ? "光标操作已提交到聊天框。" : "宿主没有确认光标操作，请检查位置。"
        refreshHostControls()
        lastHostWord = ""; updateCandidates()
    }
    func moveDraftCursor(toUTF16 offset: Int) {
        guard !recentMode, state == .aiComposing, canEdit else { return }
        do { try draft.moveCursor(toUTF16: offset); edited() }
        catch { notice = "请先确认当前拼音，再移动草稿光标；原文保留。" }
    }
    func space() { if hasComposition { choose(0, isExplicit: false) } else { type(" ") } }
    var returnAction: KeyboardReturnAction { returnAction(for: hostReturnKeyType) }
    var returnEnabled: Bool {
        if case .hostAction(let trait) = returnAction { return trait == .done || hostHasText }
        return true
    }

    private func returnAction(for trait: UIReturnKeyType?) -> KeyboardReturnAction {
        if hasComposition {
            if isT9Composing { return .t9Confirm }
            return longSpellingNotice == nil ? .composition : .rawSpelling
        }
        if state == .aiComposing, !draft.committedText.isEmpty { return .draftNewline }
        if let trait, trait != .default, trait != .emergencyCall { return .hostAction(trait) }
        return state == .hostEditing || canUndoHostInsertion ? .hostNewline : .draftNewline
    }

    /// The labeled Return key is the only path that may offer a host action.
    /// UIKit gives the host a newline; it has no dedicated send/submit API.
    func pressReturn(_ expected: KeyboardReturnAction) {
        clearTransientNotice()
        clearSentTranslationForSpeech()
        guard canEdit else { return }
        inlineSendNotice = nil
        refreshHostControls()
        let p = proxy()
        guard returnAction(for: p?.returnKeyType) == expected else {
            notice = "宿主回车功能已变化，请重新核对按键。"; return
        }
        switch expected {
        case .t9Confirm: confirmT9Pinyin()
        case .composition, .rawSpelling, .draftNewline: newline()
        case .hostNewline, .hostAction:
            guard let p else { return }
            let current = point(for: p)
            guard !current.snapshot.hasSelection else { notice = "请先取消聊天框选区。"; return }
            if expected == .hostNewline, state == .aiComposing, undoReceipt?.matches(current) != true { return }
            if case .hostAction(let trait) = expected, trait != .done, !current.hasText { return }
            invalidateHostUndo()
            if case .hostAction = expected {
                // No durable retry or verification write for an action which
                // the host may consume without adding any text.
                inlineAnchor = nil; verifiedHostField = nil
                applying = true
                p.insertText("\n")
                applying = false
                clearSendNotice()
            } else if ((p.returnKeyType as UIReturnKeyType?) ?? .default) == .default {
                do { try writeExplicitHostText("\n") }
                catch { notice = error.localizedDescription }
            }
            refreshHostControls()
        }
    }

    func newline() {
        clearTransientNotice()
        clearSentTranslationForSpeech()
        guard canEdit else { return }
        if hasComposition {
            do {
                guard try commitRawSpelling() else { return }
                if state == .hostEditing { page = 0; updateCandidates() }
                else { edited() }
            } catch { notice = error.localizedDescription + " 拼音仍保留，未自动重试。" }
            return
        }
        if state == .hostEditing {
            guard let p = proxy(), ((p.returnKeyType as UIReturnKeyType?) ?? .default) == .default else {
                notice = "该输入框将回车作为主操作；为避免发送，请使用聊天软件自己的按钮。"; return
            }
            do { try commitHostText("\n") } catch { notice = error.localizedDescription }
        } else { type("\n") }
    }
    /// Return consumes an unresolved spelling without inserting a newline.
    /// Language switching uses the same explicit commit and host anchor.
    private var spellingLimitNotice: String {
        "拼音组合已达上限，请完成或撤销已选部分，再继续输入。"
    }
    private func commitRawSpelling() throws -> Bool {
        guard !foreignHostComposition, compositionIsSynchronized() else { return false }
        let isT9 = engine?.isT9Active == true
        if !isT9 {
            guard (engine?.fixedText ?? "").isEmpty else {
                notice = "已有部分中文选词，请先完成或撤销选词；拼音和中文均保留。"
                return false
            }
        }
        let spelling = isT9 ? (engine?.t9ConfirmablePinyin ?? compositionText) : compositionText
        let priorComposition = compositionText
        if state == .hostEditing {
            let anchor = try anchorForComposition()
            let previousEngine = engine?.compositionState()
            hostComposition = ""; engine?.reset()
            do { try commitHostText(spelling, anchor: anchor) }
            catch {
                if !hasActiveHostPendingInput {
                    hostComposition = priorComposition
                    if let previousEngine { try? engine?.restore(previousEngine) }
                }
                throw error
            }
        } else {
            try draft.commitCandidate(spelling)
            engine?.reset()
        }
        return true
    }

    func toggleEnglish() {
        clearTransientNotice()
        clearSentTranslationForSpeech()
        guard canEdit else { return }
        semanticEmojiOffer = nil
        let beforeDraft = draft, beforeHost = hostComposition, beforeEnglish = english
        let beforeEngine = engine?.compositionState()
        var consumedHostSpelling = false
        do {
            if !english, hasComposition {
                guard try commitRawSpelling() else { return }
                consumedHostSpelling = state == .hostEditing
            }
            english.toggle(); layout = "letters"
            try save()
            if english { englishShift.enterEnglish() }
            else { englishShift = .init() }
            updateCandidates()
            notice = ""
        } catch {
            if !consumedHostSpelling && !hasActiveHostPendingInput {
                draft = beforeDraft; hostComposition = beforeHost; english = beforeEnglish
                if let beforeEngine { try? engine?.restore(beforeEngine) }
            }
            updateCandidates(); notice = error.localizedDescription + " 输入文字仍保留，未自动重试。"
        }
    }
    func showLayout(_ next: String) {
        clearTransientNotice()
        clearSentTranslationForSpeech()
        guard canEdit else { return }
        if next != layout { englishShift.breakTapSequence() }
        layout = next
        if english { updateCandidates() }
        else { refreshEmailDomains() }
    }
    private func compositionIsSynchronized() -> Bool {
        guard engine?.compositionString == compositionText else { notice = "未确认拼音仍保留，候选需重新核对。"; return false }
        return true
    }
    private func currentEnglishTarget() -> EnglishCandidateTarget? {
        guard english, layout == "letters", !hasComposition, canEdit else { return nil }
        if state == .hostEditing {
            guard let point = try? currentPoint(), point.snapshot.documentID != nil, !point.snapshot.hasSelection,
                  let prefix = point.snapshot.before,
                  point.snapshot.after?.utf16.first.map(EnglishWord.isWordCharacter) != true else { return nil }
            let word = EnglishWord.around(prefix.utf16.count, in: prefix)
            return .host(.init(left: prefix, right: point.snapshot.after, current: word), point)
        }
        let text = draft.committedText as NSString
        let cursor = draft.insertionOffsetUTF16
        let word = EnglishWord.around(cursor, in: draft.committedText)
        return .draft(.init(left: draft.committedPrefix, right: text.substring(from: cursor), current: word), draft.revision)
    }

    private func chooseEnglish(_ index: Int) {
        guard predictions.indices.contains(index), let target = englishTarget,
              let action = englishAction, currentEnglishTarget() == target else { updateCandidates(); return }
        let selected = predictions[index]
        do {
            switch (target, action) {
            case (.draft, .replace(let word)):
                try draft.replaceEnglishWord(word, with: selected); edited()
            case (.draft, .append(let space)):
                try draft.insertCommitted((space ? " " : "") + selected); edited()
            case (.host(_, let point), .append(let space)):
                try commitHostText((space ? " " : "") + selected, anchor: HostEditingAnchor(point: point))
                refreshHostControls()
                updateCandidates()
            case (.host(_, let point), .replace(let word)):
                guard let p = proxy() else { return }
                invalidateHostUndo()
                inlineAnchor = nil
                let document = UIKitHostDocument(p)
                applying = true
                let verified = HostEditingOperations.replaceEnglishWord(word, with: selected, from: point, using: document)
                applying = false
                verifiedHostField = verified ? verifiedHostField?.reanchoredWholeField(at: point)?.recordingOwnedEdit(
                    removing: word.text, appending: selected, from: point, to: document.point) : nil
                notice = verified ? "已替换当前英文单词。" : "无法确认宿主写入；请核对当前单词，未自动重试。"
                refreshHostControls()
                updateCandidates()
            }
        } catch {
            notice = error.localizedDescription
            updateCandidates()
        }
    }

    private func updateEnglishCandidates() {
        englishTarget = currentEnglishTarget()
        englishAction = nil
        predictions = []
        guard let context = englishTarget?.context else { return }
        if let last = context.preceding.last, !context.needsSpace || englishCandidates.canPredict(after: last) {
            let next = englishNextWords.predict(after: context.preceding)
            if !next.isEmpty {
                englishAction = .append(spaceBefore: context.needsSpace)
                predictions = next
                return
            }
        }
        if let word = context.current {
            englishAction = .replace(word)
            predictions = englishCandidates.suggestions(for: word.text)
        }
    }

    private func updateCandidates() {
        refreshEmailDomains()
        if english || foreignHostComposition {
            candidateGeneration = UUID(); fixedText = ""; candidates = []; t9Syllables = []
            updateEnglishCandidates()
            return
        }
        englishTarget = nil
        englishAction = nil
        candidateGeneration = UUID(); fixedText = engine?.fixedText ?? ""
        if compositionText.isEmpty {
            predictions = engine?.predictions(after: state == .hostEditing ? lastHostWord : draft.committedPrefix, limit: 18) ?? []
            candidates = []
            t9Syllables = []
        } else {
            predictions = []
            let synced = engine?.compositionString == compositionText
            candidates = synced ? (engine?.candidatePage(offset: page * 6, limit: 6) ?? []) : []
            t9Syllables = (synced && engine?.isT9Active == true) ? (engine?.t9Syllables ?? []) : []
        }
    }
    func clearDraft() {
        guard !recentMode else { return }
        guard state == .aiComposing, !draftConflict, !draft.hasUnverifiedInsertion else { return }
        try? previewStore?.clear(); previewCacheID = nil
        let before = draft, spelling = engine?.compositionState()
        draft.clear(); engine?.reset(); session = nil
        do { try save(); page = 0; updateCandidates(); notice = "仅清空 AI 原文；聊天框未修改。" }
        catch { draft = before; if let spelling { try? engine?.restore(spelling) }; _ = try? local?.saveRecovery(savedValue, id: recoveryID); updateCandidates(); notice = "清空未保存，原文仍保留。" }
    }
    func beginAIComposition() {
        guard !recentMode, !inlineWorking else { return }
        clearSentTranslationForSpeech()
        semanticEmojiOffer = nil
        syncQuickReceiveScope(nil)
        do {
            guard !hasActiveHostPendingInput else { throw TranslationFailure.unavailable("请先核对待写文字。") }
            try clearHostMark()
            var next = interaction
            try next.beginAIComposition()
            if temporaryHostDocumentID == nil { try local?.saveInputPreference(.aiInput) }
            let changed = state != next.state
            temporaryHostDocumentID = nil
            clearInlineSession()
            interaction = next
            lifecycle.select(mode: .aiInput, documentID: currentDocumentID, now: now())
            guard changed else { return }
            session = nil; restoreActiveComposition(); lastHostWord = ""
            try save(); updateCandidates(); notice = "翻译输入：输入新原文后翻译，聊天框内容不读取。"
            restorePendingPreview(documentID: currentDocumentID)
        } catch { notice = error.localizedDescription }
    }
    func enterHostEditing(temporarily: Bool = false) {
        guard !recentMode else { return }
        if temporarily, !canEdit { return }
        clearSentTranslationForSpeech()
        semanticEmojiOffer = nil
        do {
            guard !draft.hasUnverifiedInsertion, !draftConflict else { return }
            let current = try currentPoint()
            let foreignComposition = !hostComposition.isEmpty && hostDocumentID != current.snapshot.documentID
            var next = interaction
            try next.enterHostEditing()
            if state == .aiComposing, draft.hasUnconfirmedComposition {
                // Save the decoder's partial choices before loading the host's
                // independent composition. No pending text goes to the proxy.
                try save()
            }
            if temporarily {
                guard state == .aiComposing, let documentID = current.snapshot.documentID else { return }
                temporaryHostDocumentID = documentID
            } else {
                try local?.saveInputPreference(.hostEditing)
                temporaryHostDocumentID = nil
                lifecycle.select(mode: .hostEditing, documentID: current.snapshot.documentID, now: now())
            }
            interaction = next
            // Preserve the original composition's owner. In a different host,
            // Backspace may remove that local spelling, but candidate writes
            // and rebinding remain blocked by its original document identity.
            if hostComposition.isEmpty { hostDocumentID = current.snapshot.documentID }
            restoreActiveComposition(); session = nil; try save(); updateCandidates()
            notice = foreignComposition
                ? "上个输入框的未确认拼音仍保留；可退格删除拼音，选词写入须回到原输入框。"
                : "直接输入：按键写入当前聊天框，AI 原文仍保留。"
        } catch { notice = error.localizedDescription }
    }
    func rebindHostComposition() {
        guard !recentMode else { return }
        do {
            let current = try currentPoint()
            guard let documentID = current.snapshot.documentID, documentID == hostDocumentID
            else { throw TranslationFailure.unavailable("请回到开始拼音的原输入框；不会写入其他聊天。") }
            if hostAnchor != nil { try hostAnchor?.rebind(to: current) } else { hostAnchor = try .init(point: current) }
            syncHostMarkedComposition()
            notice = "当前光标已确认；可选择中文候选。"; updateCandidates()
        } catch { notice = error.localizedDescription }
    }
    private func discardDetachedHostCompositionForNewInput() throws {
        guard !hostComposition.isEmpty else { return }
        if let mark = nativeHostMark, let p = proxy(),
           let docID = mark.base.snapshot.documentID,
           mark.detectsCorruptedMarkWrite(at: UIKitHostDocument(p).point) {
            disableNativeMark(for: docID, using: p, preserveComposition: true)
            return
        }
        let current = try currentPoint()
        if unboundCompositionPoint == current || hostAnchor?.decision(at: current) == .allowed { return }
        // Some hosts expose *our own* marked pinyin as selectedText. This is
        // not a user-selected chat range; only a mark proven at the exact
        // original boundaries may be cleared as part of fresh typing.
        let ownsVisibleMarkedSelection = nativeHostMark?.isVisible(at: current) == true
        guard (!current.snapshot.hasSelection &&
               (current.snapshot.documentID == nil || current.canInsertWithoutReplacingSelection || current.hasOpaqueNonEmptyContext)) ||
              ownsVisibleMarkedSelection else {
            throw TranslationFailure.unavailable("请先取消聊天框选区并确认光标。")
        }
        // LINE and other hosts can invalidate our pinyin anchor after a caret
        // callback while keeping the native marked range alive. Previously the
        // mere presence of nativeHostMark bypassed this recovery, so every new
        // letter failed anchorForComposition and the keyboard appeared frozen.
        // A new key is an explicit fresh-input action, not permission to move
        // or submit the old unconfirmed word at a different cursor.
        if let mark = nativeHostMark {
            if mark.matches(current) {
                // Only clear a mark we can still prove is ours, at its original
                // location. Never unmark a guessed range or modify host prose.
                try clearHostMark()
            } else {
                // The mark belongs to another position/document. Revoke the
                // local presentation only; do not touch the old host editor.
                nativeHostMark = nil
                hostMarkPresented = false
                nativeMarkPresentationDocumentID = nil
            }
        }
        // Preserve the independent AI draft and all committed host text.
        // The stale local composition alone is replaced by the user's new key.
        let previous = hostComposition
        hostComposition = ""
        do {
            if unboundCompositionPoint == nil { try save() }
            hostAnchor = nil; unboundCompositionPoint = nil
            engine?.reset(); page = 0; updateCandidates()
        } catch {
            hostComposition = previous
            throw error
        }
    }
    private enum HostWriteOutcome {
        case confirmed
        case unverifiedWrite
        case abortedBeforeWrite
    }

    @discardableResult private func commitHostText(_ text: String, anchor: HostEditingAnchor? = nil,
                                                    expectedPoint: KeyboardInsertionPoint? = nil,
                                                    isExplicitToolbarPaste: Bool = false,
                                                    pinyinSelection: PinyinLearningSelection? = nil) throws -> Bool {
        try commitHostTextOutcome(text, anchor: anchor, expectedPoint: expectedPoint,
                                  isExplicitToolbarPaste: isExplicitToolbarPaste,
                                  pinyinSelection: pinyinSelection) == .confirmed
    }

    private func commitHostTextOutcome(_ text: String, anchor: HostEditingAnchor? = nil,
                                       expectedPoint: KeyboardInsertionPoint? = nil,
                                       isExplicitToolbarPaste: Bool = false,
                                       pinyinSelection: PinyinLearningSelection? = nil) throws -> HostWriteOutcome {
        guard state == .hostEditing else { throw TranslationFailure.unavailable("请先选择直接输入。") }
        semanticEmojiOffer = nil
        // A paste targets the verified current editor. Keep another editor's
        // unfinished spelling and mark attached to their original owner.
        if isExplicitToolbarPaste, compositionScope(at: expectedPoint) == .otherDocument {
            return try writeExplicitHostTextOutcome(text, anchor: anchor, expectedPoint: expectedPoint,
                                                    isExplicitToolbarPaste: true)
        }
        try clearHostMark()
        let outcome = try writeExplicitHostTextOutcome(text, anchor: anchor, expectedPoint: expectedPoint,
                                                       isExplicitToolbarPaste: isExplicitToolbarPaste,
                                                       pinyinSelection: pinyinSelection)
        syncHostMarkedComposition()
        return outcome
    }

    private func syncHostMarkedComposition() {
        guard nativeHostComposition, state == .hostEditing else { return }
        if hostComposition.isEmpty || hostComposition.utf8.count > LocalPinyinEngine.maximumCompositionBytes {
            try? clearHostMark()
            return
        }
        guard let p = proxy(), let anchor = hostAnchor,
              anchor.decision(at: point(for: p)) == .allowed else { return }
        let base = anchor.point
        if let documentID = base.snapshot.documentID, nativeMarkDisabledDocumentIDs.contains(documentID) {
            nativeHostMark = nil
            hostMarkPresented = false
            return
        }
        let raw = UIKitHostDocument(p).point
        if let previous = nativeHostMark, previous.detectsCorruptedMarkWrite(at: raw),
           let documentID = previous.base.snapshot.documentID {
            disableNativeMark(for: documentID, using: p, preserveComposition: true)
            return
        }
        guard nativeHostMark?.matchesOrLagged(raw) ?? (raw == base) else { return }
        let text = displayCompositionText
        let previous = nativeHostMark
        var priorSpellings = previous?.base == base ? (previous?.priorSpellings ?? []) : []
        if let previous, previous.base == base, previous.spelling != text,
           !priorSpellings.contains(previous.spelling) {
            priorSpellings.append(previous.spelling)
            if priorSpellings.count > 6 { priorSpellings.removeFirst(priorSpellings.count - 6) }
        }
        // Keep the expected spelling even when the immediate readback is
        // still unmarked. Let a delayed first mark settle before probing.
        let mark = NativeHostMark(base: base, spelling: text,
                                  checkedSelection: previous?.checkedSelection ?? false,
                                  priorSpellings: priorSpellings)
        nativeHostMark = mark
        applying = true
        p.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
        applying = false
        let current = UIKitHostDocument(p).point
        if mark.detectsCorruptedMarkWrite(at: current), let documentID = base.snapshot.documentID {
            disableNativeMark(for: documentID, using: p, preserveComposition: true)
            return
        }
        if mark.matchesPriorSpelling(at: current) {
            if let documentID = base.snapshot.documentID, nativeMarkPresentationDocumentID == documentID {
                hostMarkPresented = true
            }
            return
        }
        if previous != nil {
            _ = checkHostMarkPresentation(mark, at: current, using: p)
        } else {
            updateHostMarkPresentation(mark, at: current)
        }
    }

    private func disableNativeMark(for documentID: UUID, using proxy: (any UITextDocumentProxy)?,
                                   clearCurrentMark: Bool = true,
                                   preserveComposition: Bool) {
        if nativeMarkDisabledDocumentIDs.count >= 16, !nativeMarkDisabledDocumentIDs.contains(documentID) {
            nativeMarkDisabledDocumentIDs.removeAll(keepingCapacity: true)
        }
        nativeMarkDisabledDocumentIDs.insert(documentID)
        if nativeMarkPresentationDocumentID == documentID {
            nativeMarkPresentationDocumentID = nil
            if unboundCompositionPoint == nil { try? save() }
        }
        if clearCurrentMark, let proxy, nativeHostMark != nil {
            applying = true
            proxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
            applying = false
        }
        nativeHostMark = nil
        hostMarkPresented = false
        recordCoordinatorLifecycle(.nativeMarkDisabledAfterCorruption, hasDocumentID: true, blockReason: .none)
        guard preserveComposition, let proxy else { return }
        let fresh = UIKitHostDocument(proxy).point
        guard fresh.snapshot.documentID == documentID, !fresh.snapshot.hasSelection else { return }
        if fresh.canInsertWithoutReplacingSelection {
            hostAnchor = try? HostEditingAnchor(point: fresh)
            unboundCompositionPoint = nil
        } else if fresh.hasOpaqueNonEmptyContext {
            hostAnchor = nil
            unboundCompositionPoint = fresh
        }
    }

    private func checkHostMarkPresentation(_ mark: NativeHostMark, at raw: KeyboardInsertionPoint,
                                           using proxy: any UITextDocumentProxy) -> KeyboardInsertionPoint {
        var current = raw
        var observedSelection = false
        if !mark.checkedSelection, mark.base.hasText, raw == mark.base,
           let documentID = mark.base.snapshot.documentID,
           !nativeMarkDisabledDocumentIDs.contains(documentID),
           nativeMarkPresentationDocumentID != documentID {
            var checked = mark
            checked.checkedSelection = true
            nativeHostMark = checked
            let document = UIKitHostDocument(proxy)
            let length = mark.spelling.utf16.count
            // Some hosts expose only committed text around a collapsed mark.
            // Select only our marked range once, then restore its caret.
            applying = true
            proxy.setMarkedText(mark.spelling, selectedRange: NSRange(location: 0, length: length))
            current = document.point
            if mark.detectsCorruptedMarkWrite(at: current) {
                applying = false
                disableNativeMark(for: documentID, using: proxy, preserveComposition: true)
                return document.point
            }
            if mark.matches(current) {
                observedSelection = current.snapshot.hasSelection && mark.isVisible(at: current)
                proxy.setMarkedText(mark.spelling, selectedRange: NSRange(location: length, length: 0))
                current = document.point
            }
            applying = false
            if mark.detectsCorruptedMarkWrite(at: current) {
                disableNativeMark(for: documentID, using: proxy, preserveComposition: true)
                return document.point
            }
        }
        updateHostMarkPresentation(mark, at: current, observedSelection: observedSelection)
        return current
    }

    private func updateHostMarkPresentation(_ mark: NativeHostMark, at current: KeyboardInsertionPoint,
                                            observedSelection: Bool = false) {
        guard let documentID = mark.base.snapshot.documentID, current.snapshot.documentID == documentID else {
            hostMarkPresented = false
            return
        }
        if mark.isPresented(at: current) || (observedSelection && current == mark.base) {
            // This is the sole authority for carrying a presentation capability
            // across keyboard switching / extension recreation.
            nativeMarkPresentationDocumentID = documentID
            try? save()
            hostMarkPresented = true
        } else {
            // The proxy may report only committed text for subsequent marks.
            // Preserve the known presentation mode for this active document
            // while the cursor and committed context are still at the mark.
            // This evidence never authorizes a write or widens mark matching.
            hostMarkPresented = nativeMarkPresentationDocumentID == documentID && current == mark.base
        }
    }

    private func clearHostMark() throws {
        guard let mark = nativeHostMark else { return }
        guard let p = proxy() else {
            throw TranslationFailure.unavailable("输入框已关闭，未写入候选。")
        }
        let raw = UIKitHostDocument(p).point
        guard mark.matchesOrLagged(raw) else {
            throw TranslationFailure.unavailable("输入框的拼音位置已改变，未写入候选。")
        }
        applying = true
        defer { applying = false }
        p.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        let afterClear = UIKitHostDocument(p).point
        guard mark.isCleared(at: afterClear) else {
            if let documentID = mark.base.snapshot.documentID,
               mark.isPresented(at: afterClear) || mark.detectsCorruptedMarkWrite(at: afterClear) {
                applying = false
                disableNativeMark(for: documentID, using: p, clearCurrentMark: false, preserveComposition: true)
            }
            throw TranslationFailure.unavailable("无法确认宿主已清除临时拼音，未写入候选。")
        }
        // If the host never exposed the mark, unmarking could commit opaque
        // spelling. Leave the empty marked range for the host's next insert.
        if mark.isPresented(at: raw) { p.unmarkText() }
        nativeHostMark = nil
        hostMarkPresented = false
    }

    private func clearHostCompositionState() {
        nativeHostMark = nil
        hostMarkPresented = false
        unboundCompositionPoint = nil
        hostComposition = ""
        hostAnchor?.invalidate()
        hostAnchor = nil
        if state == .hostEditing {
            engine?.reset()
            page = 0
        }
    }

    func prepareForHostDisappearance() {
        clearTransientNotice()
        if !draftConflict && !draft.hasUnverifiedInsertion { notice = "" }
        pinyinReadbackToken = nil
        semanticEmojiOffer = nil
        speech.stopSpeaking()
        cancelBackspacePress()
        try? clearHostMark()
        clearHostCompositionState()
        updateCandidates()
    }
    private func anchorForComposition() throws -> HostEditingAnchor? {
        let current = try currentPoint()
        if let unboundCompositionPoint, unboundCompositionPoint == current { return nil }
        if let hostAnchor, hostAnchor.decision(at: current) == .allowed { return hostAnchor }
        throw TranslationFailure.unavailable("输入位置无法确认；请核对光标，未确认拼音保留。")
    }
    private func discardUnboundComposition() {
        guard unboundCompositionPoint != nil else { return }
        unboundCompositionPoint = nil
        hostComposition = ""; hostAnchor = nil
        if state == .hostEditing { engine?.reset(); page = 0 }
    }
    @discardableResult private func writeExplicitHostText(_ text: String, anchor: HostEditingAnchor? = nil,
                                                           expectedPoint: KeyboardInsertionPoint? = nil,
                                                           isExplicitToolbarPaste: Bool = false,
                                                           pinyinSelection: PinyinLearningSelection? = nil) throws -> Bool {
        try writeExplicitHostTextOutcome(text, anchor: anchor, expectedPoint: expectedPoint,
                                         isExplicitToolbarPaste: isExplicitToolbarPaste,
                                         pinyinSelection: pinyinSelection) == .confirmed
    }

    private func writeExplicitHostTextOutcome(_ text: String, anchor: HostEditingAnchor? = nil,
                                              expectedPoint: KeyboardInsertionPoint? = nil,
                                              isExplicitToolbarPaste: Bool = false,
                                              pinyinSelection: PinyinLearningSelection? = nil) throws -> HostWriteOutcome {
        guard !recentMode else { throw CancellationError() }
        guard !text.isEmpty, !hasActiveHostPendingInput else { throw TranslationFailure.unavailable("请先处理当前待写文字。") }
        guard let p = proxy() else {
            recordCoordinatorLifecycle(.inputBlocked, hasDocumentID: false, blockReason: .proxyUnavailable)
            guard expectedPoint == nil else { return .abortedBeforeWrite }
            guard unboundCompositionPoint == nil else {
                throw TranslationFailure.unavailable("输入框已关闭，未写入未确认拼音。")
            }
            // A key can race disappearance. Keep this keyboard-owned input only when
            // bound to a known documentID, and never infer a destination or write it
            // on the next activation.
            if let docID = hostDocumentID {
                var pending = SavedHostInput(text: text, documentID: docID, invoked: false,
                                             isExplicitToolbarPaste: isExplicitToolbarPaste)
                pending.pinyinSelection = pinyinSelection
                hostPendingInput = pending
                do { try save(); notice = "聊天框暂不可用，待写文字保留；不会自动写入。" }
                catch { notice = error.localizedDescription + " 待写文字仍留在本页。" }
            } else {
                notice = "聊天框暂不可用，未写入；请重新聚焦输入框。"
            }
            return .abortedBeforeWrite
        }
        let document = UIKitHostDocument(p), before = point(for: p)
        if let expectedPoint, expectedPoint != before { return .abortedBeforeWrite }
        guard let documentID = before.snapshot.documentID else {
            guard state == .hostEditing, anchor == nil, !before.snapshot.hasSelection,
                  unboundCompositionPoint.map({ $0 == before }) != false else {
                throw TranslationFailure.unavailable("输入框身份无法确认，未改动聊天框。")
            }
            // A single user key/candidate can still insert at the current
            // cursor. No retry, readback claim, undo receipt or tracked range.
            invalidateHostUndo()
            inlineAnchor = nil; verifiedHostField = nil
            applying = true; p.insertText(text); applying = false
            let after = document.point
            if !hostComposition.isEmpty, unboundCompositionPoint != nil, after.snapshot.documentID == nil {
                unboundCompositionPoint = after
            } else {
                discardUnboundComposition()
            }
            lastHostWord = ""
            refreshHostControls(using: after)
            return .unverifiedWrite
        }
        if !isExplicitToolbarPaste, state == .hostEditing, anchor == nil, before.hasOpaqueNonEmptyContext {
            guard unboundCompositionPoint.map({ $0 == before }) != false else {
                throw TranslationFailure.unavailable("输入框已重新建立，请重新输入未确认拼音。")
            }
            // The host identifies this document with no selection but temporarily
            // omits both context windows. Issue exactly one write without locking
            // the keyboard into hostPendingInput; never retry or claim undo/range.
            recordCoordinatorLifecycle(.opaqueContextWriteFallback, hasDocumentID: true, blockReason: .opaqueContext)
            hostDocumentID = documentID
            invalidateHostUndo()
            inlineAnchor = nil; verifiedHostField = nil
            applying = true; p.insertText(text); applying = false
            let after = document.point
            let confirmed = Self.confirmsOpaqueWrite(text, in: documentID, after: after)
            if !hostComposition.isEmpty, unboundCompositionPoint != nil {
                if after.hasOpaqueNonEmptyContext, after.snapshot.documentID == documentID {
                    unboundCompositionPoint = after
                } else if after.canInsertWithoutReplacingSelection, after.snapshot.documentID == documentID {
                    unboundCompositionPoint = nil
                    hostAnchor = try? HostEditingAnchor(point: after)
                } else {
                    discardUnboundComposition()
                }
            } else {
                discardUnboundComposition()
            }
            refreshHostControls(using: after)
            if confirmed {
                if let pinyinSelection {
                    engine?.recordConfirmedSelection(pinyinSelection, word: text, at: now())
                }
                lastHostWord = text
                notice = "已写入聊天框，可继续删除、移动光标或补充文字。"
                return .confirmed
            }
            lastHostWord = ""
            if after == before, let pinyinSelection {
                recheckOpaquePinyinSelection(pinyinSelection, word: text, documentID: documentID, before: before)
            }
            notice = "已写入聊天框，可继续删除、移动光标或补充文字。"
            return .unverifiedWrite
        }
        guard unboundCompositionPoint == nil else {
            throw TranslationFailure.unavailable("输入框已重新建立，请重新输入未确认拼音。")
        }
        let preservesOtherComposition = isExplicitToolbarPaste && compositionScope(at: before) == .otherDocument
        if !preservesOtherComposition { hostDocumentID = documentID }
        if let anchor {
            let decision = anchor.decision(at: before)
            guard decision == .allowed else { throw TranslationFailure.unavailable(decision.reason ?? "光标需核对。") }
        }
        if isExplicitToolbarPaste {
            // Explicit toolbar paste issues at most one proxy write and never
            // retains hostPendingInput or locks the keyboard, regardless of
            // exact, bounded-tail, or unverified readback. Stay silent on write.
            guard document.point == before else { return .abortedBeforeWrite }
            invalidateHostUndo()
            inlineAnchor = nil
            applying = true
            let readback = HostEditingOperations.insertExplicitPaste(text, using: document, anchor: anchor)
            applying = false
            let after = document.point
            let confirmed = readback.confirmsSingleWrite
            if state == .hostEditing, readback == .exact,
               let field = HostTranslationRange.recordingInsertion(text, from: before, to: after,
                    continuing: verifiedHostField?.reanchoredWholeField(at: before)), field.verifiedWholeField {
                verifiedHostField = field
            } else {
                verifiedHostField = nil
            }
            refreshHostControls(using: after)
            if confirmed {
                lastHostWord = text
                if !preservesOtherComposition {
                    if hostComposition.isEmpty { hostAnchor = nil }
                    else { hostAnchor = try? HostEditingAnchor(point: document.point); hostDocumentID = document.point.snapshot.documentID }
                }
            } else {
                lastHostWord = ""
                if !preservesOtherComposition, hostComposition.isEmpty {
                    hostAnchor = nil
                }
            }
            notice = ""
            if local != nil, storageReadable, savedValue != diskSnapshot {
                try? save()
            }
            return confirmed ? .confirmed : .unverifiedWrite
        }
        let preservedForeignPending = hostPendingInput
        var pending = SavedHostInput(text: text, documentID: documentID, invoked: true,
                                     isExplicitToolbarPaste: false)
        pending.pinyinSelection = pinyinSelection
        hostPendingInput = pending
        do { try save() } catch { hostPendingInput = preservedForeignPending; throw error }
        // Every operation after the durable record is consumed exactly once, even
        // if readback/persistence fails. A false readback NEVER triggers a retry.
        do {
            guard document.point == before else {
                throw TranslationFailure.unavailable("输入位置已改变，文字保留待核对。")
            }
            invalidateHostUndo()
            inlineAnchor = nil
            applying = true
            var readback: HostEditingOperations.InsertionReadback =
                HostEditingOperations.insert(text, using: document, anchor: anchor) ? .exact : .unknown
            applying = false
            let after = document.point
            if readback == .unknown, pinyinSelection != nil {
                readback = HostEditingOperations.candidateReadback(text, before: before, after: after)
            }
            let confirmed = readback.confirmsSingleWrite
            if state == .hostEditing, readback == .exact,
               let field = HostTranslationRange.recordingInsertion(text, from: before, to: after,
                    continuing: verifiedHostField?.reanchoredWholeField(at: before)), field.verifiedWholeField {
                verifiedHostField = field
            } else {
                verifiedHostField = nil
            }
            #if AICT_INLINE_HOST_FIXTURE
            if usesInlineHostFixture, let scenario = InlineHostFixture.inputKind(text) {
                let phase = !confirmed ? "write_unconfirmed" :
                    (verifiedHostField == nil ? "written_range_unverified" : "written_range_tracked")
                InlineHostFixture.record(phase, scenario: scenario)
            }
            #endif
            refreshHostControls(using: after)
            if confirmed {
                hostPendingInput = preservedForeignPending
                try? save()
                if let pinyinSelection {
                    engine?.recordConfirmedSelection(pinyinSelection, word: text, at: now())
                }
                lastHostWord = text
                if hostComposition.isEmpty { hostAnchor = nil }
                else { hostAnchor = try? HostEditingAnchor(point: document.point); hostDocumentID = document.point.snapshot.documentID }
                notice = "已写入聊天框，可继续删除、移动光标或补充文字。"
                return .confirmed
            } else {
                notice = "写入回读不足，请核对；待写文字保留且不会自动重试。"
                if after.snapshot.documentID == before.snapshot.documentID, let token = hostPendingInput?.token {
                    recheckDelayedHostWrite(token: token, text: text, before: before, isCandidate: pinyinSelection != nil)
                }
                return .unverifiedWrite
            }
        } catch {
            applying = false
            hostPendingInput = preservedForeignPending
            try? save()
            notice = error.localizedDescription
            return .unverifiedWrite
        }
    }
    private static func confirmsOpaqueWrite(_ text: String, in documentID: UUID, after: KeyboardInsertionPoint) -> Bool {
        guard after.snapshot.documentID == documentID, !after.snapshot.hasSelection, after.hasText,
              let newBefore = after.snapshot.before,
              newBefore.utf8.count >= text.utf8.count else { return false }
        return newBefore.utf8.suffix(text.utf8.count).elementsEqual(text.utf8)
    }
    private func recheckOpaquePinyinSelection(_ selection: PinyinLearningSelection, word: String,
                                              documentID: UUID, before: KeyboardInsertionPoint) {
        let token = UUID()
        pinyinReadbackToken = token
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(250))
        Task { [weak self] in
            defer {
                if self?.pinyinReadbackToken == token { self?.pinyinReadbackToken = nil }
            }
            for delay in [30, 60, 90] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, clock.now < deadline, let self, self.state == .hostEditing,
                      self.pinyinReadbackToken == token, let proxy = self.proxy() else { return }
                let current = UIKitHostDocument(proxy).point
                if Self.confirmsOpaqueWrite(word, in: documentID, after: current) {
                    self.engine?.recordConfirmedSelection(selection, word: word, at: self.now())
                    self.lastHostWord = word
                    self.refreshHostControls(using: current)
                    self.updateCandidates()
                    return
                }
                guard current == before else { return }
            }
        }
    }
    private func recheckDelayedHostWrite(token: UUID, text: String, before: KeyboardInsertionPoint, isCandidate: Bool) {
        pinyinReadbackToken = token
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(250))
        Task { [weak self] in
            defer {
                if self?.pinyinReadbackToken == token { self?.pinyinReadbackToken = nil }
            }
            // Keep the old caret in memory for a short read-only check.
            // A document switch, keyboard dismissal or another edit invalidates it.
            for delay in [30, 60, 90] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, clock.now < deadline, let self, self.state == .hostEditing,
                      self.pinyinReadbackToken == token, self.hostPendingInput?.token == token,
                      let proxy = self.proxy() else { return }
                let current = UIKitHostDocument(proxy).point
                let verified = isCandidate
                    ? HostEditingOperations.candidateReadback(text, before: before, after: current).confirmsSingleWrite
                    : KeyboardDraftTranslation.verifiesInsertion(text: text, from: before, after: current)
                if verified {
                    self.acknowledgeHostInput(wasInserted: true, token: token)
                    if self.hostPendingInput == nil {
                        self.hostAnchor = nil
                        self.lastHostWord = text
                        self.notice = "已写入聊天框，可继续删除、移动光标或补充文字。"
                        self.refreshHostControls(using: current)
                        self.updateCandidates()
                    }
                    return
                }
                guard current.snapshot.documentID == before.snapshot.documentID else { return }
            }
        }
    }
    func acknowledgeHostInput(wasInserted: Bool, token: UUID) {
        guard !recentMode else { return }
        guard var pending = hostPendingInput, pending.token == token, pending.invoked else { return }
        let old = pending
        if wasInserted { hostPendingInput = nil }
        else { pending.invoked = false; pending.token = UUID(); hostPendingInput = pending }
        do {
            try save()
            if wasInserted, let selection = old.pinyinSelection {
                engine?.recordConfirmedSelection(selection, word: old.text, at: now())
            }
            updateCandidates()
        } catch { hostPendingInput = old; notice = error.localizedDescription }
    }
    func retryHostInput(token: UUID) {
        guard !recentMode else { return }
        guard let pending = hostPendingInput, pending.token == token, !pending.invoked else { return }
        do {
            let current = try currentPoint()
            guard let id = pending.documentID, current.snapshot.documentID == id
            else { throw TranslationFailure.unavailable("请回到原输入框，再明确写入保留文字。") }
            let anchor = try HostEditingAnchor(point: current)
            let previousPending = pending
            hostPendingInput = nil
            // Recover only this explicitly reviewed host write, preserving its
            // original flags so retrying never re-enters a verification loop.
            // It does not change the person's current AI/Host presentation mode.
            do {
                let outcome = try writeExplicitHostTextOutcome(
                    pending.text,
                    anchor: anchor,
                    isExplicitToolbarPaste: pending.isExplicitToolbarPaste == true,
                    pinyinSelection: pending.pinyinSelection
                )
                if outcome == .abortedBeforeWrite {
                    hostPendingInput = previousPending
                } else if pending.isExplicitToolbarPaste == true, local != nil, storageReadable, savedValue != diskSnapshot {
                    try? save()
                }
            } catch {
                hostPendingInput = previousPending
                throw error
            }
            updateCandidates()
        } catch { notice = error.localizedDescription }
    }
    func discardHostInput(token: UUID) {
        guard !recentMode else { return }
        guard let pending = hostPendingInput, pending.token == token, !pending.invoked else { return }
        hostPendingInput = nil
        do { try save(); updateCandidates(); notice = "仅清除保留的待写文字，宿主未修改。" }
        catch { hostPendingInput = pending; notice = error.localizedDescription }
    }
    func selectLanguage(_ language: TranslationLanguage) {
        if recentMode {
            guard !recent.working, !recent.pasting else { return }
            do {
                let chosen = try TranslationLanguage.resolve(code: language.code)
                if fullAccess { settings = try SharedStore.live().updateSettings { $0.receiveTarget = chosen } }
                else { settings.receiveTarget = chosen }
                try local?.saveSettings(settings)
                recent.applyReceiveSettings(settings)
                languagePicker = false; otherLanguages = false
            } catch { recent.notice = "接收语言未能保存，请重试；原文与发送语言未修改。" }
            return
        }
        let previousTarget = settings.target
        do {
            if fullAccess {
                settings = try SharedStore.live().updateSettings { try $0.chooseTarget(language) }
            } else { try settings.chooseTarget(language) }
            try local?.saveSettings(settings)
            if settings.target != previousTarget { invalidateConfiguration() }
            languagePicker = false; otherLanguages = false
            notice = "目标语言已切换，中文草稿和拼音保留。"
        } catch { notice = error.localizedDescription }
    }
    func favorite(_ language: TranslationLanguage) {
        do {
            if fullAccess { settings = try SharedStore.live().updateSettings { try $0.toggleFavorite(language) } }
            else { try settings.toggleFavorite(language) }
            try local?.saveSettings(settings)
        } catch { notice = error.localizedDescription }
    }
    func setTone(_ tone: TranslationTone) {
        do {
            if fullAccess { settings = try SharedStore.live().updateSettings { $0.tone = tone } }
            else { settings.tone = tone }
            try local?.saveSettings(settings); invalidateConfiguration()
        } catch { notice = error.localizedDescription }
    }
    private func invalidateConfiguration() {
        clearPreview(); inlineSendNotice = nil; stopWork(); session?.invalidateConfiguration(); interaction.cancelTranslation(); session = nil
    }
    func hostWillChange() {
        guard !applying else { return }
        emailDomains.invalidate()
        reconcileActiveBackspacePress()
        hostChangeCount &+= 1
        discardUnboundComposition()
        closeQuickReceive()
        inlineAnchor = nil
        if inlineWorking || sendCandidates.offerVisible || sendCandidates.choosing {
            sendCandidates.invalidateIfNeeded()
        }
        if recent.working { recent.candidates.cancel() }
    }
    func hostChanged(selectionChanged: Bool = false) {
        if !selectionChanged { hostTextChangeGeneration &+= 1 }
        guard !applying else { return }
        if let retained = retainedInlineTranslation {
            if retained.writeUncertain {
                if (try? currentPoint().snapshot.documentID) != retained.target.point.snapshot.documentID {
                    retainedInlineTranslation = nil
                }
            } else if (try? retained.validatedTarget(at: currentPoint(), settings: requestSettings, now: now())) == nil {
                retainedInlineTranslation = nil
            }
        }
        if let sent = lastSentTranslation, (try? currentPoint()) != sent.point {
            clearSentTranslationForSpeech()
        }
        // A delayed echo of our failed/restored write must not hide the only
        // Copy/retry action. Actual edits invalidate the receipt above first.
        if retainedInlineTranslation == nil { inlineSendNotice = nil }
        hostWillChange()
        if selectionChanged {
            pinyinReadbackToken = nil
            invalidateHostUndo()
            if case .draft? = semanticEmojiOffer?.scope { semanticEmojiOffer = nil }
        }
        if let mark = nativeHostMark, let p = proxy() {
            let raw = UIKitHostDocument(p).point
            if mark.detectsCorruptedMarkWrite(at: raw), let docID = mark.base.snapshot.documentID {
                disableNativeMark(for: docID, using: p, preserveComposition: true)
                refreshHostControls()
                updateCandidates()
                return
            }
            if mark.matchesPriorSpelling(at: raw) {
                return
            }
            let current = checkHostMarkPresentation(mark, at: raw, using: p)
            if mark.matches(current) { return }
        }
        refreshHostControls()
        session?.invalidateHost()
        let preserveRibbonFallbackAnchor: Bool = {
            guard nativeHostMark == nil, !hostComposition.isEmpty,
                  let current = try? currentPoint(),
                  let docID = current.snapshot.documentID,
                  nativeMarkDisabledDocumentIDs.contains(docID) else { return false }
            return hostAnchor?.decision(at: current) == .allowed
        }()
        if !preserveRibbonFallbackAnchor,
           longSpellingNotice == nil || (try? currentPoint()).map({ hostAnchor?.decision(at: $0) == .allowed }) != true {
            hostAnchor?.invalidate()
        }
        if state == .hostEditing, !lastHostWord.isEmpty {
            // UIKit can notify us of our own insertion as well as external edits.
            let snapshot = try? currentPoint().snapshot
            if snapshot?.hasSelection != false || snapshot?.before?.hasSuffix(lastHostWord) != true {
                lastHostWord = ""
            }
        }
        updateCandidates()
    }
    func deactivate() {
        clearTransientNotice()
        if !draftConflict && !draft.hasUnverifiedInsertion { notice = "" }
        cancelQuickReceiveClipboardRead()
        pinyinReadbackToken = nil
        toolbarPasteActive = false
        if let paste = pendingToolbarPaste { finishToolbarPaste(paste.id, .inactive) }
        emailDomains = .init()
        semanticEmojiOffer = nil
        cancelBackspacePress()
        try? clearHostMark()
        hostChangeCount &+= 1
        clearHostCompositionState()
        hostPendingInput = nil
        syncQuickReceiveScope(nil)
        clearInlineSession()
        speech.stopSpeaking()
        invalidateHostUndo()
        let owner = lifecycle.recentTicket?.id ?? recentCacheID
        let ownsPayload = lifecycle.recentTicket?.documentID == lifecycle.activeDocumentID
        if recentMode { persistRecent() }
        savePreview()
        let ticket = lifecycle.deactivate(now: now())
        if let ticket, ownsPayload || ticket.stage == .modeOnly {
            do {
                guard let transient else { throw TranslationFailure.unavailable("临时恢复保存不可用。") }
                try transient.save(ticket: ticket, payload: ticket.stage == .modeOnly ? nil : recent.exportPayload(),
                                   expectedTicketID: ticket.id, now: now())
                if ticket.stage == .modeOnly { recent.resetForSessionChange() }
            }
            catch { recent.notice = "当前原文保留；临时恢复保存未完成。" }
        } else if ticket == nil, let owner {
            clearRecentCache(owner: owner); recentCacheID = nil
            recent.resetForSessionChange()
        }
        recent.deactivate(); stopWork(); session?.invalidateHost(); hostAnchor?.invalidate(); try? save()
        if temporaryHostDocumentID != nil {
            temporaryHostDocumentID = nil
            restorePreferredInput()
        }
    }
    func enterRecentReplies() {
        clearTransientNotice()
        guard !working, !inlineWorking, state != .translationPreview, !draftConflict,
              !draft.hasUnverifiedInsertion, temporaryHostDocumentID == nil else { return }
        semanticEmojiOffer = nil
        syncQuickReceiveScope(nil)
        clearInlineSession()
        speech.stopSpeaking()
        invalidateHostUndo()
        languagePicker = false; otherLanguages = false
        if recentMode, let documentID = currentDocumentID,
           lifecycle.activeDocumentID == documentID {
            if let ticket = lifecycle.recentTicket,
               ticket.isCurrent(now: now()) {
                // Selecting the mode that is already visible is not a new
                // paste, and cannot erase its original or renew the deadline.
                recent.activate(); return
            }
            // An expired/cleared flow stays empty. A later explicit native
            // paste can establish fresh intent without extending old content.
            recent.clear(); recent.activate(); return
        }
        guard let documentID = currentDocumentID else {
            recent.resetForSessionChange(); recent.deactivate()
            notice = "输入框身份暂无法确认，未读取剪贴板。"
            return
        }
        lifecycle.select(mode: .recentReplies, documentID: documentID, now: now())
        recent.resetForSessionChange(); recent.activate(); recentCacheID = nil
        recent.notice = "请先复制一条文字消息，再点“粘贴消息”。按钮不可用时，复制内容可能为空或非文本。"
        persistRecent(newFlow: true)
        if let ticket = lifecycle.recentTicket,
           ticket.isValid(documentID: currentDocumentID, now: now()) {
            let performPaste = { [weak self] in
                guard let self else { return }
                self.recent.pasteOnExplicitEntry {
                    let text = self.readClipboardForExplicitEntry()
                    guard self.lifecycle.recentTicket?.id == ticket.id,
                          ticket.isValid(documentID: self.currentDocumentID, now: self.now()) else { return nil }
                    return text
                }
            }
            if isInLayoutTransition() {
                Task { @MainActor [weak self] in
                    await Task.yield()
                    guard let self else { return }
                    if self.isInLayoutTransition() {
                        for _ in 0..<20 {
                            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                            if !self.isInLayoutTransition() { break }
                        }
                    }
                    guard self.toolbarPasteActive, self.recentMode,
                          self.lifecycle.recentTicket?.id == ticket.id,
                          ticket.isValid(documentID: self.currentDocumentID, now: self.now()) else { return }
                    performPaste()
                }
            } else {
                performPaste()
            }
        }
    }
    func leaveRecentReplies() {
        clearTransientNotice()
        guard recentMode else { return }
        speech.stopSpeakingIfMatching { $0.isReceive }
        clearRecentCache(owner: lifecycle.recentTicket?.id ?? recentCacheID)
        recent.resetForSessionChange(); recent.deactivate(); recentCacheID = nil
        lifecycle.select(mode: lifecycle.preferredInput.workspace,
                         documentID: currentDocumentID, now: now())
        languagePicker = false; otherLanguages = false
        syncQuickReceiveScope(try? currentPoint())
        // No reset/save/restore of sending state or decoder here: even an
        // unconfirmed pinyin sequence survives a read-only mode round trip.
    }
    private var currentDocumentID: UUID? {
        proxy().flatMap { UIKitHostDocument.identifier(of: $0) }
    }
    private func currentPoint() throws -> KeyboardInsertionPoint {
        guard let p = proxy() else { throw TranslationFailure.unavailable("输入框暂时不可用；草稿保留。") }
        return point(for: p)
    }
    private func invalidateHostUndo() {
        undoReceipt = nil
        canUndoHostInsertion = false
    }

    func refreshHostControls(using readback: KeyboardInsertionPoint? = nil) {
        let current = proxy()
        hostReturnKeyType = current?.returnKeyType
        let snapshot = readback ?? current.map { point(for: $0) }
        observeToolbarPaste(at: snapshot)
        // UIKit can echo our own insertion. Keep its offer only while the
        // same verified cursor, document and selection are still observable.
        if case .host(let offeredPoint)? = semanticEmojiOffer?.scope, offeredPoint != snapshot {
            semanticEmojiOffer = nil
        }
        if let sent = lastSentTranslation, snapshot != sent.point {
            clearSentTranslationForSpeech()
        }
        let id = snapshot?.snapshot.documentID
        if id != lifecycle.activeDocumentID {
            let abandonedInlineTranslation = inlineWorking
            syncQuickReceiveScope(nil)
            // A live field losing its identity revokes its private payload.
            // A fresh instance may still restore a matching, verified ticket.
            if lifecycle.activeDocumentID != nil, id == nil, recentMode {
                clearRecentCache(owner: lifecycle.recentTicket?.id ?? recentCacheID)
                lifecycle.invalidateRecentContinuation()
            }
            activate(documentID: id)
            if abandonedInlineTranslation { reportInlineSend("输入框已切换，请重新翻译。") }
        }
        syncQuickReceiveScope(snapshot)
        if pendingToolbarPaste == nil, (try? local?.loadToolbarPreference())?.receiveSelected == true,
           canShowQuickReceive, quickReceivePoint != nil {
            // Scope/document callbacks may rebuild the panel without being a
            // new clipboard-reopen event. Restore presentation only; activate()
            // owns the one-shot clipboard generation check.
            quickReceivePresented = true
            cancelBackspacePress()
        }
        hostHasText = snapshot?.hasText == true
        emailDomains.refresh(at: snapshot, activeDocumentID: lifecycle.activeDocumentID, canOffer: canOfferEmailDomains)
        if let snapshot, !snapshot.snapshot.hasSelection {
            verifiedHostField = verifiedHostField?.reanchoredWholeField(at: snapshot)
        } else if let field = verifiedHostField {
            let visible = snapshot.map {
                ($0.snapshot.before ?? "") + ($0.snapshot.selected ?? "") + ($0.snapshot.after ?? "")
            }
            if id != field.point.snapshot.documentID || visible?.utf8.elementsEqual(field.source.utf8) != true {
                verifiedHostField = nil
            }
        }
        if let anchor = inlineAnchor, snapshot.map({ anchor.matches($0) }) != true {
            inlineAnchor = nil
        }
        if let undoReceipt, snapshot.map({ undoReceipt.matches($0) }) != true {
            invalidateHostUndo()
        }
    }

    func deleteHostCharacter() {
        clearTransientNotice()
        retainedInlineTranslation = nil
        clearSentTranslationForSpeech()
        guard canEdit, let p = proxy(), !point(for: p).snapshot.hasSelection else { return }
        invalidateHostUndo()
        inlineAnchor = nil; verifiedHostField = nil
        applying = true; p.deleteBackward(); applying = false
        hostAnchor?.invalidate()
        lastHostWord = ""; updateCandidates()
        refreshHostControls()
    }

    func undoHostInsertion() {
        clearSentTranslationForSpeech()
        guard canEdit, let receipt = undoReceipt, let p = proxy() else { return }
        invalidateHostUndo()
        inlineAnchor = nil; verifiedHostField = nil
        applying = true
        let restored = receipt.remove(using: UIKitHostDocument(p))
        applying = false
        hostAnchor?.invalidate()
        lastHostWord = ""; updateCandidates()
        notice = restored ? "已撤回本次插入。" : "位置或文字发生变化，已停止撤回，请核对聊天框。"
    }
    private func point(for p: any UITextDocumentProxy) -> KeyboardInsertionPoint {
        let raw = UIKitHostDocument(p).point
        if let mark = nativeHostMark, mark.matchesOrLagged(raw) { return mark.base }
        return raw
    }
    func translate() {
        clearTransientNotice()
        inlineVisibleOffer = nil
        inlineSendNotice = nil
        clearSentTranslationForSpeech()
        semanticEmojiOffer = nil
        let clickedAt = DispatchTime.now()
        if quickReceivePresented { closeQuickReceive() }
        #if AICT_INLINE_HOST_FIXTURE
        if usesInlineHostFixture {
            refreshHostControls()
            if state == .hostEditing, !recentMode, canTranslate { translateInline(startedAt: clickedAt) }
            return
        }
        #endif
        if recentMode { recent.translate(startedAt: clickedAt); return }
        refresh()
        guard canTranslate else {
            if !inlineWorking {
                if state == .hostEditing {
                    if compositionScope(at: try? currentPoint()) == .currentOrUnverified { notice = "请先选词确认拼音，再发送翻译。" }
                    else if !canEdit { notice = "请先处理待写入内容，再发送翻译。" }
                    else { notice = proxy() == nil ? "当前输入框不可用。请重新聚焦输入框。" : "当前输入框为空。" }
                } else { notice = "请先输入原文并确认拼音。" }
            }
            return
        }
        guard fullAccess && settings.allowsSelectedProviderOnKeyboard else {
            let message = fullAccess ? "请在主 App 允许所选翻译引擎；草稿保留。" : "请先允许键盘完全访问；草稿保留。"
            if state == .hostEditing { reportInlineSend(message) } else { notice = message }
            return
        }
        if state == .hostEditing {
            if retryRetainedInlineTranslation() { return }
            translateInline(startedAt: clickedAt)
            return
        }
        do {
            let prepared = try KeyboardDraftTranslation(draft: draft, settings: requestSettings, point: currentPoint(), now: now())
            session = prepared
            manualDraftResult = false
            let id = UUID(); try interaction.beginTranslation(); run = id
            let changeCount = hostChangeCount
            notice = "翻译中；取消请求会保留原文。"
            sendCandidates.start(prepared.request, startedAt: clickedAt, offerLocal: true, surface: .keyboardSend, now: { [weak self] in self?.now() ?? Date() },
                                 validate: { [weak self] in
                guard let self, self.session?.request.id == prepared.request.id,
                      self.draft.revision == prepared.draftRevision else { throw CancellationError() }
                try self.validateSend(prepared.request, runID: id)
            }, validateLocalScope: { [weak self] in
                guard let self, self.hostChangeCount == changeCount, try self.currentPoint() == prepared.point else {
                    throw CancellationError()
                }
            }, describe: translationFailureMessage, adopt: { [weak self] result, manual in
                guard let self else { throw CancellationError() }
                let output = try TranslationResult(requestID: prepared.request.id, text: result.text,
                                                   completedAt: result.completedAt, provider: result.provider)
                try self.session?.receive(output, now: self.now())
                try self.interaction.showPreview()
                if manual {
                    self.manualDraftResult = true
                    let wrote = self.insert()
                    if self.session != nil, !self.draft.hasUnverifiedInsertion {
                        self.session = nil
                        self.interaction = .init(state: .aiComposing)
                    }
                    self.manualDraftResult = false
                    return wrote
                }
                self.notice = "核对完整译文后确认插入；聊天软件不会自动发送。"
                self.savePreview()
                return nil
            }, finish: { [weak self] outcome in
                guard let self, self.run == id else { return }
                self.run = nil
                switch outcome {
                case .success: break
                case .failure(let error):
                    self.interaction.translationFailed()
                    self.session = nil
                    self.notice = self.translationFailureMessage(error)
                }
            })
        } catch { notice = error.localizedDescription + " 草稿保留。" }
    }

    private func validateSend(_ request: TranslationRequest, runID: UUID) throws {
        guard run == runID, fullAccessProvider() else { throw CancellationError() }
        var fresh = try readSendSettings()
        fresh.source = .chinese
        try SelectedProviderSafety.validate(request, current: fresh)
        guard !SelectedProviderSafety.sendConfigurationChanged(from: request.settings, to: fresh) else {
            throw CancellationError()
        }
    }

    private func translateInline(startedAt: DispatchTime) {
        retainedInlineTranslation = nil
        do {
            let target = try HostTranslationRange.capture(at: currentPoint(), verifiedField: verifiedHostField)
            if target.unverifiedRangeReason != nil {
                prepareExternalInline(target, startedAt: startedAt)
            } else {
                startInlineTranslation(target, startedAt: startedAt)
            }
        } catch { reportInlinePreflight(error, startedAt: startedAt) }
    }

    private func prepareExternalInline(_ target: HostTranslationRange, startedAt: DispatchTime) {
        inlineWorking = true
        inlinePreparation = Task { [weak self] in
            // Give the system time to deliver final dictation/selection
            // notifications before probing. Never adopt a different snapshot.
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            guard let self, self.state == .hostEditing, self.canEdit,
                  self.compositionScope(at: try? self.currentPoint()) != .currentOrUnverified else {
                self?.finishInlinePreparation()
                return
            }
            let confirmed = self.confirmInlineBoundaries(target)
            // The probe moves the caret and can produce delayed UIKit echoes.
            // Drain these before a model request is bound to hostChangeCount.
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            self.finishInlinePreparation()
            guard self.state == .hostEditing, self.canEdit, let point = try? self.currentPoint(),
                  self.compositionScope(at: point) != .currentOrUnverified else { return }
            guard target.matches(point) else {
                self.reportInlinePreflight(HostReplacementError(reason: .cursorChanged), startedAt: startedAt)
                return
            }
            if let confirmed { self.startInlineTranslation(confirmed, startedAt: startedAt) }
            else { self.offerVisibleInlineTranslation(target, reason: .unverifiedRange, startedAt: startedAt) }
        }
    }

    private func finishInlinePreparation() {
        inlinePreparation = nil
        inlineWorking = false
    }

    private func confirmInlineBoundaries(_ target: HostTranslationRange) -> HostTranslationRange? {
        guard let p = proxy() else { return nil }
        applying = true
        defer { applying = false }
        return target.confirmingWholeField(using: UIKitHostDocument(p))
    }

    private func offerVisibleInlineTranslation(_ target: HostTranslationRange, reason: HostReplacementReason,
                                               startedAt: DispatchTime) {
        reportInlinePreflight(HostReplacementError(reason: reason), startedAt: startedAt)
        inlineVisibleOffer = target.point
        reportInlineSend("无法安全替换全文。可翻译当前可见文字，原文保留。")
    }

    var canTranslateVisibleHostText: Bool {
        guard inlineSendNotice != nil, state == .hostEditing, canTranslate,
              let offered = inlineVisibleOffer else { return false }
        return (try? currentPoint()) == offered
    }

    var effectiveSendEngine: EffectiveTranslationEngine {
        let selected = settings.selectedProvider
        return EffectiveTranslationEngine(
            selectedProvider: selected,
            hasCredential: hasKeyboardCredential(selected)
        )
    }

    func translateVisibleHostText() {
        guard canTranslateVisibleHostText, let point = inlineVisibleOffer else { return }
        inlineVisibleOffer = nil
        let startedAt = DispatchTime.now()
        do {
            let target = try HostTranslationRange.capture(at: point, verifiedField: nil)
            startInlineTranslation(target, startedAt: startedAt, copyOnly: true)
        } catch { reportInlinePreflight(error, startedAt: startedAt) }
    }

    private func startInlineTranslation(_ target: HostTranslationRange, startedAt: DispatchTime, copyOnly: Bool = false) {
        do {
            guard target.matches(try currentPoint()) else {
                throw HostReplacementError(reason: .cursorChanged)
            }
            if !copyOnly, let reason = target.writeRejection(target.source) {
                offerVisibleInlineTranslation(target, reason: reason, startedAt: startedAt)
                return
            }
            var capturedSettings = requestSettings
            #if AICT_INLINE_HOST_FIXTURE
            if usesInlineHostFixture { capturedSettings.target = .thai }
            #endif
            let request = try TranslationRequest(source: target.source, settings: capturedSettings, now: now())
            let trace = TranslationTrace(requestID: request.id, provider: request.settings.selectedProvider, startedAt: startedAt)
            if [.gemini, .openAI].contains(request.settings.selectedProvider) {
                trace.setCloudSurface(.keyboardInline)
                trace.markCloud(.inputSafetyChecked)
            }
            let id = UUID()
            let changeCount = hostChangeCount
            syncQuickReceiveScope(nil)
            inlineAnchor = target; inlineWorking = true; run = id; notice = ""
            var primary: TranslationCandidateSession.Generate?
            if let inlineTranslator {
                primary = { request, _ in try await inlineTranslator(request) }
            }
            #if AICT_INLINE_HOST_FIXTURE
            if primary == nil, usesInlineHostFixture {
                let clock = now
                primary = { request, _ in try await InlineHostFixture.result(for: request, now: clock) }
            }
            #endif
            sendCandidates.start(request, startedAt: startedAt, offerLocal: primary == nil,
                                 surface: .keyboardSend, persist: !usesInlineHostFixture, trace: trace, now: { [weak self] in self?.now() ?? Date() },
                                 validate: { [weak self] in
                guard let self, self.run == id, self.state == .hostEditing, !self.recentMode else {
                    throw CancellationError()
                }
                if !self.usesInlineHostFixture { try self.validateSend(request, runID: id) }
                let current = try self.currentPoint()
                let reason: HostReplacementReason? =
                    current.snapshot.documentID != target.point.snapshot.documentID ? .documentChanged :
                    self.compositionScope(at: current) == .currentOrUnverified ? .compositionActive :
                    !current.snapshot.source.utf8.elementsEqual(target.source.utf8) ? .sourceChanged :
                    self.inlineAnchor == nil || self.hostChangeCount != changeCount || !target.matches(current) ? .cursorChanged : nil
                if let reason {
                    trace.recordHostReplacement(.init(stage: .result, reason: reason, attempts: 0,
                                                      reusedTranslation: false, removedEdgeNewlines: false))
                    throw HostReplacementError(reason: reason)
                }
            }, primary: primary,
            describe: translationFailureMessage, adopt: { [weak self] result, _ in
                guard let self else { throw CancellationError() }
                if request.settings.selectedProvider == .openAI || copyOnly {
                    self.retainedInlineTranslation = .init(request: request, result: result, target: target, trace: trace,
                                                          copyOnly: copyOnly)
                }
                if copyOnly {
                    trace.recordHostReplacement(.init(stage: .result, reason: .unverifiedRange, attempts: 0,
                                                      reusedTranslation: false, removedEdgeNewlines: false))
                    self.reportInlineSend("可见文字已翻译。原文保留，可复制译文。")
                    return nil
                }
                let text = self.retainedInlineTranslation?.insertionText ?? result.text
                return self.applyInlineReplacement(target, translation: text,
                                                   languageCode: request.settings.target.code,
                                                   changeCount: changeCount)
            }, finish: { [weak self] outcome in
                guard let self, self.run == id else { return }
                self.run = nil; self.inlineAnchor = nil; self.inlineWorking = false
                if case .failure(let error) = outcome { self.reportInlineSend(self.translationFailureMessage(error)) }
                self.refreshHostControls()
            })
        } catch { reportInlinePreflight(error, startedAt: startedAt) }
    }

    private func reportInlinePreflight(_ error: any Error, startedAt: DispatchTime) {
        if let failure = error as? HostReplacementError {
            let trace = TranslationTrace(requestID: UUID(), provider: requestSettings.selectedProvider, startedAt: startedAt)
            if requestSettings.selectedProvider == .openAI {
                trace.setCloudSurface(.keyboardInline)
                trace.recordCloudFailure(failure)
            }
            trace.recordHostReplacement(.init(stage: .preflight, reason: failure.reason, attempts: 0,
                                              reusedTranslation: false, removedEdgeNewlines: false))
            if !usesInlineHostFixture { TranslationDiagnostics.persist(trace.finish(status: .failed)) }
        }
        reportInlineSend(error.localizedDescription)
    }

    private func translationFailureMessage(_ error: any Error) -> String {
        if error is CancellationError { return "已取消等待，原文保留。" }
        if let failure = error as? HostReplacementError { return failure.localizedDescription }
        return (error as? TranslationFailure)?.localizedDescription ?? "翻译未完成，请重试。原文已保留。"
    }

    private func reportInlineSend(_ message: String) {
        notice = message
        inlineSendNotice = message
    }

    private func recordInlineOutcome(_ reason: HostReplacementReason?, status: TranslationTraceStatus,
                                     retained snapshot: RetainedInlineTranslation? = nil) {
        guard let retained = snapshot ?? retainedInlineTranslation else { return }
        retained.trace.markCloud(.replacementEnded)
        if let reason { retained.trace.recordCloudFailure(HostReplacementError(reason: reason)) }
        if status == .succeeded { retained.trace.mark(.translationAvailable) }
        retained.trace.recordHostReplacement(.init(stage: retained.attempts > 1 ? .reuse : .replacement,
            reason: reason, attempts: retained.attempts, reusedTranslation: retained.attempts > 1,
            removedEdgeNewlines: retained.insertionText != retained.result.text))
        // The session persists the initial attempt. A later local reuse has no live session.
        if run == nil, !usesInlineHostFixture { TranslationDiagnostics.persist(retained.trace.finish(status: status), trace: retained.trace) }
    }

    private func recordInlineRejection(_ reason: HostReplacementReason) {
        recordInlineOutcome(reason, status: .failed)
        reportInlineSend(HostReplacementError(reason: reason).localizedDescription)
    }

    /// True means this tap was handled without issuing another model request.
    private func retryRetainedInlineTranslation() -> Bool {
        guard let retained = retainedInlineTranslation else { return false }
        if retained.writeUncertain {
            recordInlineRejection(.writeUncertain)
            return true
        }
        do {
            let target = try retained.validatedTarget(at: currentPoint(), settings: try readSendSettings(), now: now())
            if retained.copyOnly {
                reportInlineSend("可见文字已翻译。原文保留，可复制译文。")
                return true
            }
            inlineAnchor = target; inlineWorking = true
            _ = applyInlineReplacement(target, translation: retained.insertionText,
                                       languageCode: retained.request.settings.target.code,
                                       changeCount: hostChangeCount)
            inlineAnchor = nil; inlineWorking = false
            return true
        } catch let error as HostReplacementError {
            switch error.reason {
            case .requestInvalid, .settingsChanged, .sourceChanged, .documentChanged:
                retainedInlineTranslation = nil
                return false
            default:
                recordInlineRejection(error.reason)
                return true
            }
        } catch {
            recordInlineRejection(.sourceUnavailable)
            return true
        }
    }

    var canCopyRetainedTranslation: Bool {
        guard !inlineWorking, let retained = retainedInlineTranslation,
              let point = try? currentPoint(), point.snapshot.documentID == retained.target.point.snapshot.documentID,
              (try? retained.request.validate(now: now())) != nil,
              !SelectedProviderSafety.sendConfigurationChanged(from: retained.request.settings, to: requestSettings)
        else { return false }
        return true
    }

    func copyRetainedTranslation() {
        guard canCopyRetainedTranslation, let retained = retainedInlineTranslation else { return }
        UIPasteboard.general.string = retained.result.text
        reportInlineSend("完整译文已复制，聊天框未修改。")
    }

    private func clearSendNotice() {
        notice = ""
        inlineSendNotice = nil
    }

    private func applyInlineReplacement(_ target: HostTranslationRange, translation: String,
                                        languageCode: String?, changeCount: UInt64) -> Bool {
        retainedInlineTranslation?.trace.markCloud(.replacementStarted)
        retainedInlineTranslation?.attempts += 1
        guard let proxy = proxy(), target.point.snapshot.documentID == UIKitHostDocument.identifier(of: proxy) else {
            recordInlineRejection(.documentChanged)
            return false
        }
        let document = UIKitHostDocument(proxy)
        let point = document.point
        let compositionBlocked = compositionScope(at: point) == .currentOrUnverified
        guard state == .hostEditing, canEdit, !compositionBlocked,
              inlineAnchor != nil, changeCount == hostChangeCount, target.matches(point) else {
            recordInlineRejection(compositionBlocked ? .compositionActive : .cursorChanged)
            return false
        }
        if let reason = target.writeRejection(translation) {
            recordInlineRejection(reason)
            return false
        }
        invalidateHostUndo()
        verifiedHostField = nil
        applying = true
        let outcome: HostTranslationRange.WriteOutcome
        if retainedInlineTranslation != nil {
            let write = target.replaceAfterRevalidation(with: translation, using: document)
            retainedInlineTranslation?.attempts += write.attempts - 1
            outcome = write.outcome
        } else { outcome = target.replace(with: translation, using: document) }
        applying = false
        let postReplacementPoint = document.point
        if outcome == .replaced {
            verifiedHostField = target.verifiedFieldAfterReplacing(with: translation, at: postReplacementPoint)
        }
        let retained = retainedInlineTranslation
        refreshHostControls()
        updateCandidates()
        guard target.point.snapshot.documentID == currentDocumentID else {
            recordInlineOutcome(.documentChanged, status: .failed, retained: retained)
            return false
        }
        switch outcome {
        case .replaced:
            recordInlineOutcome(nil, status: .succeeded)
            retainedInlineTranslation = nil
            clearSendNotice()
            recordSentTranslationForSpeech(translation, languageCode: languageCode, at: postReplacementPoint)
            #if AICT_INLINE_HOST_FIXTURE
            if usesInlineHostFixture { InlineHostFixture.record("replacement_verified", source: target.source) }
            #endif
            return true
        case .unchanged: recordInlineRejection(.writeUnchanged)
        case .restored: recordInlineRejection(.writeRestored)
        case .unverifiedRange:
            recordInlineOutcome(.unverifiedRange, status: .failed)
            reportInlineSend("全文边界已无法确认，原文保留。可复制译文。")
        case .uncertain:
            retainedInlineTranslation?.writeUncertain = true
            recordInlineRejection(.writeUncertain)
        }
        return false
    }

    func cancelInline() {
        guard inlineWorking else { return }
        if let inlinePreparation {
            inlinePreparation.cancel()
            finishInlinePreparation()
            reportInlineSend("已取消，原文保留。")
        } else { sendCandidates.cancel() }
    }

    private func clearInlineSession() {
        inlineVisibleOffer = nil
        retainedInlineTranslation = nil
        clearSentTranslationForSpeech()
        verifiedHostField = nil
        inlineSendNotice = nil
        if inlineWorking { stopWork() }
    }

    func cancel() {
        if recentMode { recent.cancelForUser(); return }
        clearPreview()
        stopWork(); interaction.cancelTranslation(); session?.cancel(); session = nil; notice = "已取消翻译，中文草稿和拼音保留。"
        if !draft.hasUnverifiedInsertion {
            // A stale protected preview must not become eligible again even if
            // its unlink failed. Advance only the draft revision, never its text.
            do { try draft.setComposition(draft.composition, forceRevision: true); try save() }
            catch { notice = "已取消当前预览，原文仍保留；恢复状态未能保存，下次打开请核对，未自动插入。" }
        }
    }
    func rebind() {
        refresh()
        do { try session?.rebind(to: currentPoint()); notice = "已确认当前光标，请再次核对并插入。" }
        catch { notice = error.localizedDescription }
    }
    func acknowledge(keep: Bool) {
        guard draft.hasUnverifiedInsertion else { return }
        try? previewStore?.clear(); previewCacheID = nil
        let before = draft, oldFlow = interaction
        draft.acknowledgeUnverifiedInsertion(keepDraft: keep); session = nil
        interaction = .init(state: lifecycle.preferredInput.interaction)
        if !keep { engine?.reset() }
        do { try save(); restoreActiveComposition() }
        catch { draft = before; interaction = oldFlow; notice = error.localizedDescription }
    }
    @discardableResult func insert() -> Bool {
        guard !recentMode else { return false }
        refresh()
        guard state == .translationPreview, var current = session, !working, !draftConflict else { return false }
        var invoked = false
        do {
            let text = try current.reserveInsertion(draft: &draft, settings: requestSettings, point: currentPoint())
            session = current
            try save() // Durable anti-duplicate fence BEFORE the only host mutation.
            guard let p = proxy() else { throw TranslationFailure.unavailable("输入框已关闭，草稿保留。") }
            if KeyboardDraftTranslation.hasLineSeparator(text),
               ((p.returnKeyType as UIReturnKeyType?) ?? .default) != .default {
                throw TranslationFailure.unavailable("该输入框将回车作为主操作，不能安全插入多行译文。")
            }
            let before = point(for: p)
            try current.markProxyInvocation(draft: draft, settings: requestSettings, point: before)
            session = current
            invalidateHostUndo()
            applying = true; invoked = true
            let insertStarted = DispatchTime.now().uptimeNanoseconds
            p.insertText(text)
            let insertMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - insertStarted) / 1_000_000
            applying = false
            let fencedSource = draft
            let after = point(for: p)
            let verified = try current.finishInsertion(draft: &draft, after: after)
            session = current
            if verified {
                clearPreview()
                try interaction.insertionSucceeded()
                lifecycle.insertionSucceeded(documentID: after.snapshot.documentID)
                engine?.reset(); session = nil; hostAnchor = nil
                // Only the translated AI draft is consumed. A separately owned
                // unfinished host composition must survive this insertion.
                if hostComposition.isEmpty { hostDocumentID = after.snapshot.documentID }
                do { try save() } // Cleared source and AI mode are one atomic envelope.
                catch {
                    draft = fencedSource; interaction = .init(state: .translationPreview); session = current
                    _ = try? local?.saveRecovery(savedValue, id: recoveryID); throw error
                }
                undoReceipt = HostInsertionUndo(text: text, before: before, after: after)
                canUndoHostInsertion = undoReceipt != nil
                refreshHostControls()
                clearSendNotice()
                if !manualDraftResult {
                    try? TranslationDiagnostics.markKeyboardFilled(requestID: current.request.id, insertionMilliseconds: insertMilliseconds)
                }
            } else {
                try save()
                notice = "已请求插入，但回读不足。请核对；禁止重复写入，原文保留。"
            }
            updateCandidates()
            return verified
        } catch {
            applying = false
            if !invoked { current.abortBeforeInsertion(draft: &draft); session = current; try? save() }
            notice = error.localizedDescription + " 请检查输入框；不会自动重试插入。"
            return false
        }
    }
}
/// The sole bridge to UIKit; production host editing and boundary tests share the
/// exact operation implementation. It never reads a whole host field or sends.
@MainActor final class UIKitHostDocument: KeyboardHostDocument {
    let proxy: any UITextDocumentProxy
    init(_ proxy: any UITextDocumentProxy) { self.proxy = proxy }
    static func identifier(of proxy: AnyObject) -> UUID? {
        var bytes: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        guard AICTReadHostDocumentIdentifier(proxy, &bytes) else { return nil }
        return UUID(uuid: bytes)
    }
    var point: KeyboardInsertionPoint {
        let id = Self.identifier(of: proxy)
        let before = proxy.documentContextBeforeInput, selected = proxy.selectedText
        let after = proxy.documentContextAfterInput, hasText = proxy.hasText
        let verifiedID = id == nil || Self.identifier(of: proxy) == id ? id : nil
        return .init(snapshot: .init(documentID: verifiedID, before: before, selected: selected, after: after),
                     hasText: hasText)
    }
    func insertText(_ text: String) { proxy.insertText(text) }
    func deleteBackward() { proxy.deleteBackward() }
    func adjustTextPosition(byCharacterOffset offset: Int) { proxy.adjustTextPosition(byCharacterOffset: offset) }
}
#if AICT_INLINE_HOST_FIXTURE
/// Compiled only into the isolated Input Lab QA extension. Fixed public fixtures,
/// no network, and no source text, translation, account or document ID in telemetry.
@MainActor private enum InlineHostFixture {
    private static func sample(_ source: String) -> (name: String, output: String)? {
        if source == "你好" { return ("plain", "สวัสดี") }
        if source == "你好\n你好" { return ("multiline", "สวัสดี\nสวัสดี") }
        guard source.hasPrefix("你好") else { return nil }
        let suffix = source.dropFirst(2)
        let spaces = suffix.prefix(while: isSpace)
        guard spaces.count <= 4 else { return nil }
        let remainder = suffix.dropFirst(spaces.count)
        if remainder.isEmpty, !spaces.isEmpty { return ("space", "สวัสดี" + suffix) }
        guard isSingleEmoji(String(remainder)) else { return nil }
        let name = spaces.isEmpty ? "emoji_no_space" : "space_emoji"
        return (name, "สวัสดี" + suffix)
    }

    private static func isSpace(_ character: Character) -> Bool {
        character == " " || character == "\u{00A0}" || character == "\u{3000}"
    }

    private static func isSingleEmoji(_ value: String) -> Bool {
        guard value.count == 1 else { return false }
        let scalars = value.unicodeScalars
        return scalars.contains { $0.properties.isEmojiPresentation } ||
            (scalars.contains { $0.value == 0xFE0F } && scalars.contains { $0.properties.isEmoji })
    }

    static func inputKind(_ value: String) -> String? {
        if let first = value.first, value.count == 1, isSpace(first) { return "space_key" }
        if isSingleEmoji(value) { return "emoji_key" }
        return nil
    }

    private struct Event: Codable {
        let time: Date
        let scenario: String
        let phase: String
    }

    static func result(for request: TranslationRequest, now: () -> Date) async throws -> TranslationResult {
        guard let fixture = sample(request.source) else {
            record("sample_unrecognized", scenario: "unclassified")
            throw TranslationFailure.unavailable("离线模拟仅接受「你好」、加空格和一个表情，或两行「你好」。")
        }
        record("started", source: request.source)
        try await Task.sleep(for: .seconds(7))
        return try TranslationResult(requestID: request.id, text: fixture.output, completedAt: now(),
                                     provider: "OFFLINE_FIXTURE_NOT_A_MODEL")
    }

    private static let receiveSamples: [String: (scenario: String, output: String)] = [
        "สวัสดี": ("receive_thai", "你好"),
        "Hello": ("receive_english", "你好"),
        "Good morning": ("receive_english_morning", "早上好"),
        "Xin chào": ("receive_vietnamese", "你好"),
        "สวัสดี 😊\nGood morning": ("receive_multiline", "你好 😊\n早上好")
    ]

    static func receiveResult(for request: TranslationRequest) async throws -> TranslationResult {
        guard let fixture = receiveSamples[request.source] else {
            record("receive_sample_unrecognized", scenario: "receive_unknown")
            throw TranslationFailure.unavailable("离线验收仅接受 สวัสดี、Hello、Good morning、Xin chào 或指定的两行样例。")
        }
        record("receive_started", scenario: fixture.scenario)
        return try TranslationResult(requestID: request.id, text: fixture.output,
                                     provider: "OFFLINE_FIXTURE_NOT_A_MODEL")
    }

    static func recordReceiveDisplayed(_ source: String) {
        guard let fixture = receiveSamples[source] else { return }
        record("receive_displayed", scenario: fixture.scenario)
    }

    static func record(_ phase: String, source: String) {
        guard let fixture = sample(source) else { return }
        record(phase, scenario: fixture.name)
    }

    static func record(_ phase: String, scenario: String) {
        guard let store = try? SharedStore.live() else { return }
        let file = store.directory.appendingPathComponent("inline-host-fixture.public.json")
        let prior = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Event].self, from: $0) } ?? []
        let events = Array((prior + [.init(time: Date(), scenario: scenario, phase: phase)]).suffix(30))
        if let encoded = try? JSONEncoder().encode(events) {
            try? encoded.write(to: file, options: [.atomic, .completeFileProtection])
        }
    }
}
#endif

#endif
