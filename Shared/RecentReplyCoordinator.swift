import Foundation
import Observation

enum RecentReplyEvent { case pasteStarted, pasteFinished, translationStarted, translated, cleared, cancelled }
private enum RecentSourceState { case none, confirmed, needsPaste }

public enum RecentPasteFailure: Sendable {
    case emptyOrNonText, multipleItems, unavailable, tooLong, timedOut
    var message: String {
        switch self {
        case .emptyOrNonText: "没有可粘贴的文本。请先在聊天软件复制一条文字消息，再点粘贴。"
        case .multipleItems: "复制内容含多个项目。请每次复制一条文字消息；没有忽略或合并项目。"
        case .unavailable: "系统未能提供文本。请使用系统粘贴按钮，并按系统提示允许粘贴；未绕过授权。"
        case .tooLong: "复制内容过大，未载入或截断。请重新复制较短的一段文字。"
        case .timedOut: "粘贴等待超时。请重新点击系统粘贴按钮；没有提交文字。"
        }
    }
}

/// Keyboard-owned receive state. A scoped owner may checkpoint this one active
/// flow briefly; no document proxy, clipboard getter or insertion API exists here.
@MainActor @Observable final class RecentReplyCoordinator {
    static let lifetime: TimeInterval = 600
    static let maximumDisplayCharacters = 100_000
    static let refineModelID = "gemini-4-hydrogen"
    private(set) var sourceText = ""
    private(set) var translatedText = ""
    var notice = "请先复制文字消息，再点“粘贴消息”。粘贴按钮不可用时，剪贴板可能为空或非文本。"
    let candidates = TranslationCandidateSession()
    private(set) var working = false
    private(set) var refining = false
    private(set) var pasting = false
    private(set) var direction = TranslationSettings().receiveSettings
    private(set) var effectiveEngine = EffectiveTranslationEngine(selectedProvider: .appleLocal, hasCredential: false)
    private(set) var requestID: UUID?
    private(set) var active = false
    // Revokes a framework-owned, not-yet-decoded native paste. It is not a
    // permission flag and never causes a clipboard read or model request.
    private(set) var nativePasteEpoch = UUID()
    @ObservationIgnored var scopeIsCurrent: (() -> Bool)?
    @ObservationIgnored var onEvent: ((RecentReplyEvent) -> Void)?
    @ObservationIgnored var onRequireThirdPartyConsent: ((AIProviderID, @escaping @MainActor () -> Void) -> Void)?
    private var sourceState: RecentSourceState = .none
    @ObservationIgnored private var pastedAt: Date?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var pasteToken: UUID?
    @ObservationIgnored private var run: UUID?
    @ObservationIgnored private let readSettings: () throws -> TranslationSettings
    @ObservationIgnored private let fullAccess: () -> Bool
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let hasKeyboardCredential: (AIProviderID) -> Bool
    @ObservationIgnored private let translateRequest: (@Sendable (TranslationRequest) async throws -> TranslationResult)?

    init(settings: @escaping () throws -> TranslationSettings = { try SharedStore.live().settings() },
         fullAccess: @escaping () -> Bool,
         now: @escaping () -> Date = { Date() },
         hasCredential: ((AIProviderID) -> Bool)? = nil,
         translate: (@Sendable (TranslationRequest) async throws -> TranslationResult)? = nil) {
        self.readSettings = settings; self.fullAccess = fullAccess; self.now = now; self.translateRequest = translate
        if let hasCredential {
            self.hasKeyboardCredential = hasCredential
        } else if translate != nil {
            self.hasKeyboardCredential = { $0 != .appleLocal }
        } else {
            self.hasKeyboardCredential = { APIProviderCredentials.hasCredential(provider: $0, keyboardOnly: true) }
        }
        direction.source = .automatic
        refreshEffectiveEngine()
    }
    private func refreshEffectiveEngine() {
        let selected = direction.selectedProvider
        let resolved = EffectiveTranslationEngine(
            selectedProvider: selected,
            hasCredential: hasKeyboardCredential(selected)
        )
        if effectiveEngine != resolved { effectiveEngine = resolved }
    }
    var sourceLanguageName: String { "自动识别" }
    var targetLanguageName: String { direction.target.name }
    var hasFullAccess: Bool { fullAccess() }
    var tooLong: Bool { sourceText.count > TranslationRequest.maxCharacters }
    private var current: Bool {
        pastedAt.map { now() >= $0.addingTimeInterval(-5) && now().timeIntervalSince($0) < Self.lifetime } == true
    }
    var canTranslate: Bool {
        active && sourceState == .confirmed && fullAccess() && current && !working && !pasting && !tooLong &&
        !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && translatedText.isEmpty
    }
    var canRetranslate: Bool {
        active && sourceState == .confirmed && fullAccess() && current && !working && !pasting && !tooLong && !sourceText.isEmpty
    }
    var canRefineWithGemini: Bool {
        canRetranslate && direction.selectedProvider == .gemini
    }
    func activate() { active = true; reload() }
    func exportPayload() -> KeyboardRecentPayload? {
        // Preserving an old source is different from authorizing translation.
        // A refused new paste must not erase it from a recovery checkpoint.
        // Only a successful user paste confirms this original. A refused new
        // paste must not recover that permission from an old cached result.
        guard sourceState != .none, current, let pastedAt else { return nil }
        return .init(original: sourceText, translated: translatedText, pastedAt: pastedAt,
                     direction: direction, requestID: requestID, confirmed: sourceState == .confirmed)
    }
    func restorePayload(_ payload: KeyboardRecentPayload, requiresPasteConfirmation: Bool) {
        guard active, payload.original.count <= Self.maximumDisplayCharacters,
              payload.original.utf8.count <= 1_000_000 else { return }
        sourceText = payload.original; pastedAt = payload.pastedAt; requestID = nil
        guard current else { clear(); return }
        let confirmed = !requiresPasteConfirmation && payload.confirmed == true
        sourceState = confirmed ? .confirmed : .needsPaste
        if confirmed, Self.sameConfiguration(direction, payload.direction) {
            translatedText = payload.translated; requestID = payload.requestID
        } else { translatedText = "" }
        notice = confirmed
            ? "已恢复上次主动粘贴的原文；如果已复制新消息，请点粘贴消息重新粘贴。尚未读取新内容，聊天框未修改。"
            : "已恢复上一次原文，但未确认本次粘贴；请点粘贴消息后再翻译。"
    }
    /// Scope changes clear only visible memory; they must not delete another
    /// document's protected continuation on disk.
    func resetForSessionChange() {
        nativePasteEpoch = UUID()
        cancel(); pasteToken = nil; pasting = false; refining = false; revision = UUID(); pastedAt = nil
        sourceText = ""; translatedText = ""; requestID = nil; sourceState = .none
    }
    func applyReceiveSettings(_ settings: TranslationSettings) {
        var fresh = settings.receiveSettings; fresh.source = .automatic
        if !Self.sameConfiguration(direction, fresh) {
            cancel(); translatedText = ""; requestID = nil; revision = UUID()
        }
        direction = fresh
        refreshEffectiveEngine()
        notice = "接收目标已切换为\(fresh.target.name)。原文保留，点击翻译后才提交。"
    }
    func deactivate() {
        nativePasteEpoch = UUID()
        active = false; cancel(); pasteToken = nil; pasting = false; revision = UUID()
    }
    /// Refreshes settings and in-memory expiry without reading a pasteboard.
    func reload() {
        if pastedAt != nil && !current {
            if pasting {
                // Expire the previous payload without revoking the new paste.
                // A system/provider delivery can cross the old message's TTL.
                cancel(); sourceText = ""; translatedText = ""; requestID = nil
                pastedAt = nil; revision = UUID(); sourceState = .none
                notice = "上一条消息已过期，正在粘贴新消息…"
            } else { clear(); notice = "本次消息已过期，请重新粘贴。" }
        }
        guard fullAccess() else { refreshEffectiveEngine(); candidates.invalidateIfNeeded(); return }
        do {
            var fresh = try readSettings().receiveSettings; fresh.source = .automatic
            if !Self.sameConfiguration(direction, fresh) { cancel(); translatedText = ""; requestID = nil; revision = UUID() }
            direction = fresh
            refreshEffectiveEngine()
            candidates.invalidateIfNeeded()
        } catch { cancel(); translatedText = ""; requestID = nil; refreshEffectiveEngine(); notice = "接收语言设置暂不可用，原文仍保留；请在主 App 检查设置。" }
    }
    /// Only the explicit Receive Translation action can paste and translate in one step.
    /// The legacy mode keeps its opt-in behavior and never starts translation on entry.
    func pasteOnExplicitEntry(translateImmediately: Bool = false, startedAt: DispatchTime = .now(), readText: () -> String?) {
        guard active, fullAccess(), scopeIsCurrent?() != false else { return }
        guard translateImmediately || (try? readSettings().pasteOnEnteringReceiveMode) == true else { return }
        let epoch = nativePasteEpoch
        guard let text = readText(), nativePasteEpoch == epoch else { return }
        if translateImmediately {
            _ = receiveAndTranslate([text], epoch: epoch, startedAt: startedAt)
        } else if let token = beginPaste() {
            acceptPaste(text: text, token: token)
        }
    }
    /// Starts a paste supplied by the system button or an explicit mode entry.
    func beginPaste() -> UUID? {
        guard active, scopeIsCurrent?() != false else { return nil }
        cancel(); revision = UUID(); translatedText = ""; requestID = nil
        let token = UUID(); pasteToken = token; pasting = true
        sourceState = .needsPaste
        notice = sourceText.isEmpty ? "正在粘贴文字…" : "正在粘贴新消息；当前仍显示上一条原文。"
        onEvent?(.pasteStarted)
        return token
    }
    func acceptPaste(text: String, token: UUID) {
        guard active, pasteToken == token else { return }
        guard scopeIsCurrent?() != false else { resetForSessionChange(); return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { failPaste(token: token, failure: .emptyOrNonText); return }
        guard text.count <= Self.maximumDisplayCharacters, text.utf8.count <= 1_000_000 else { failPaste(token: token, failure: .tooLong); return }
        pasteToken = nil; pasting = false; revision = UUID(); sourceText = text; translatedText = ""; requestID = nil; pastedAt = now(); sourceState = .confirmed
        notice = tooLong ? "已完整显示 \(text.count) 字，未截断。每次最多翻译 \(TranslationRequest.maxCharacters) 字，请重新复制较短内容；尚未提交。" :
            "核对完整原文后点击翻译。内容仅在键盘内临时保留，不写入聊天框。"
        onEvent?(.pasteFinished)
    }
    /// Accept a payload from the system control or the explicit Receive Translation action.
    /// Replacing a confirmed message invalidates both its result and its request.
    func receiveAndTranslate(_ strings: [String], epoch: UUID, startedAt: DispatchTime = .now()) -> Bool {
        guard active, nativePasteEpoch == epoch, scopeIsCurrent?() != false else { return false }
        nativePasteEpoch = UUID()
        guard let token = beginPaste() else { return false }
        guard strings.count == 1 else {
            failPaste(token: token, failure: strings.isEmpty ? .emptyOrNonText : .multipleItems)
            return true
        }
        acceptPaste(text: strings[0], token: token)
        if !fullAccess(), sourceState == .confirmed {
            notice = "请先允许键盘完全访问，再点接收翻译。原文已保留。"
        } else {
            translate(startedAt: startedAt)
        }
        return true
    }
    func failPaste(token: UUID, failure: RecentPasteFailure) {
        guard active, pasteToken == token else { return }
        pasteToken = nil; pasting = false; translatedText = ""
        sourceState = .needsPaste
        notice = failure.message + (sourceText.isEmpty ? "" : " 仍保留上一条原文，未替换成新内容。")
        onEvent?(.pasteFinished)
    }
    func cancelPaste(token: UUID) {
        guard pasteToken == token else { return }
        pasteToken = nil; pasting = false
        sourceState = .needsPaste
        if active { notice = "粘贴已取消，原文保留。" }
    }
    func cancelCurrentPaste() {
        guard let pasteToken else { return }
        cancelPaste(token: pasteToken); cancelForUser()
    }
    func cancelForUser() {
        if working {
            candidates.cancel()
            return
        }
        // The owner's clear callback can report a protected-storage failure.
        // Do not overwrite that result with an unconditional success notice.
        clear()
    }
    func clear() {
        nativePasteEpoch = UUID()
        cancel(); pasteToken = nil; pasting = false; refining = false; revision = UUID(); pastedAt = nil
        sourceText = ""; translatedText = ""; requestID = nil; sourceState = .none; notice = "暂无消息。请复制文字后点“粘贴消息”。"
        onEvent?(.cleared)
    }
    func cancel() {
        let wasWorking = working
        run = nil; working = false; refining = false
        candidates.cancel()
        if wasWorking { notice = "翻译已取消，原文保留。已提交的请求无法撤回，不会显示迟到结果。" }
    }
    func retranslate(modelOverride: String? = nil) {
        let clickedAt = DispatchTime.now()
        reload(); guard canRetranslate else { return }
        refining = modelOverride != nil
        translatedText = ""; translate(startedAt: clickedAt, modelOverride: modelOverride)
    }
    func refineWithGemini() {
        let clickedAt = DispatchTime.now()
        reload(); guard canRefineWithGemini else { return }
        refining = true
        translatedText = ""; translate(startedAt: clickedAt, modelOverride: Self.refineModelID)
    }
    func translate(startedAt: DispatchTime = .now(), modelOverride: String? = nil) {
        reload(); guard canTranslate, scopeIsCurrent?() != false else { refining = false; return }
        do {
            guard direction.allowsSelectedProviderOnKeyboard else {
                throw TranslationFailure.unavailable("请在主 App 允许所选翻译引擎在键盘使用。原文保留。")
            }
            refreshEffectiveEngine()
            if effectiveEngine.needsThirdPartyAIConsent(hasAcceptedConsent: direction.hasAcceptedThirdPartyAIConsent) {
                let provider = effectiveEngine.effectiveProvider
                let resumeOverride = modelOverride
                refining = false
                if let onRequireThirdPartyConsent {
                    onRequireThirdPartyConsent(provider) { [weak self] in
                        self?.translate(startedAt: .now(), modelOverride: resumeOverride)
                    }
                } else {
                    notice = "请先同意第三方 AI 数据传输提示后再发送；原文保留。"
                }
                return
            }
            let request = try TranslationRequest(source: sourceText, settings: direction, now: now(), sourceIsOCR: false, modelOverride: modelOverride)
            let id = UUID(), sourceRevision = revision
            run = id; working = true; refining = modelOverride != nil; requestID = request.id; translatedText = ""
            notice = refining ? "精译中；结果仅在键盘内显示。" : "翻译中；结果仅在键盘内显示。"
            onEvent?(.translationStarted)
            let primary: TranslationCandidateSession.Generate?
            if let translateRequest {
                primary = { request, _ in try await translateRequest(request) }
            } else { primary = nil }
            candidates.start(request, startedAt: startedAt, offerLocal: translateRequest == nil,
                             surface: .keyboardReceive, persist: translateRequest == nil, now: { [weak self] in self?.now() ?? Date() },
                             validate: { [weak self] in
                guard let self else { throw CancellationError() }
                try self.validate(request, revision: sourceRevision, run: id)
            }, primary: primary, describe: Self.safeFailure, adopt: { [weak self] result, _ in
                guard let self else { throw CancellationError() }
                self.translatedText = result.text; self.notice = "译文仅在键盘内显示，聊天框未修改。"
                return true
            }, finish: { [weak self] outcome in
                guard let self, self.run == id else { return }
                self.run = nil; self.working = false; self.refining = false
                switch outcome {
                case .success: self.onEvent?(.translated)
                case .failure(let error):
                    self.translatedText = ""; self.requestID = nil
                    self.notice = error is CancellationError ? "翻译已停止，原文保留。" : Self.safeFailure(error) + " 未显示成功译文，原文保留。"
                    if !self.current { self.clear(); self.notice = "本次消息已过期，请重新粘贴。" }
                }
            })
        } catch { refining = false; notice = Self.safeFailure(error) + " 未修改聊天框。" }
    }
    private func validate(_ request: TranslationRequest, revision sourceRevision: UUID, run id: UUID) throws {
        guard active, current, revision == sourceRevision, run == id, fullAccess(),
              scopeIsCurrent?() != false, sourceText == request.source else { throw CancellationError() }
        try request.validate(now: now())
        var fresh = try readSettings().receiveSettings; fresh.source = .automatic
        guard Self.sameConfiguration(fresh, request.settings) else { throw CancellationError() }
    }
    private static func sameConfiguration(_ lhs: TranslationSettings, _ rhs: TranslationSettings) -> Bool {
        lhs.source == rhs.source && lhs.target == rhs.target && lhs.tone == rhs.tone && lhs.selectedProvider == rhs.selectedProvider &&
        lhs.providerConfiguration == rhs.providerConfiguration && lhs.fastMode == rhs.fastMode && lhs.keyboardDirectTranslation == rhs.keyboardDirectTranslation
    }
    private static func safeFailure(_ error: any Error) -> String {
        if let known = error as? TranslationFailure { return known.errorDescription ?? "翻译未完成。" }
        if let known = error as? APIProviderFailure { return known.localizedDescription }
        var presentation = SIWCAuthorizationStatus(); return presentation.rememberFailure(error)
    }
}
