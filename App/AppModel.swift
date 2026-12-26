import SwiftUI
import Observation

@MainActor @Observable final class AppModel {
    var settings = TranslationSettings()
    var pending: PendingTranslation?
    var error: String?
    var timingRecords: [TranslationTimingRecord] = []
    var openAIStatus = "未配置 API Key"
    var openAIKeyConfigured = false
    var openAIBusy = false
    var geminiKeyConfigured = false
    var geminiKeyError: String?
    private(set) var cloudModels: [AIProviderID: [String]] = [:]
    private(set) var cloudModelErrors: [AIProviderID: String] = [:]
    private(set) var refreshingCloudModels: Set<AIProviderID> = []
    private var modelCatalogCredentials: [AIProviderID: UUID] = [:]
    let translationCandidates = TranslationCandidateSession()
    var translationWorking: Bool { translationCandidates.running }
    private var store: SharedStore?
    private var lastSyncedSettings = TranslationSettings()
    private let saveCredentialImpl: (String, AIProviderID, Bool) throws -> Void
    private let removeCredentialImpl: (AIProviderID) throws -> Void
    private let hasCredentialImpl: (AIProviderID, Bool) -> Bool

    convenience init() {
        self.init(
            store: nil,
            saveCredential: { key, provider, allowKeyboard in
                try APIProviderCredentials.save(key, provider: provider, allowKeyboard: allowKeyboard)
            },
            removeCredential: { provider in
                try APIProviderCredentials.remove(provider: provider)
            },
            hasCredential: { provider, keyboardOnly in
                APIProviderCredentials.hasCredential(provider: provider, keyboardOnly: keyboardOnly)
            },
            usesLiveStore: true
        )
    }

    init(
        store: SharedStore?,
        saveCredential: @escaping (String, AIProviderID, Bool) throws -> Void,
        removeCredential: @escaping (AIProviderID) throws -> Void,
        hasCredential: @escaping (AIProviderID, Bool) -> Bool,
        usesLiveStore: Bool = false
    ) {
        self.saveCredentialImpl = saveCredential
        self.removeCredentialImpl = removeCredential
        self.hasCredentialImpl = hasCredential
        do {
            let resolvedStore: SharedStore
            if let store {
                resolvedStore = store
            } else if usesLiveStore {
                resolvedStore = try SharedStore.live()
            } else {
                throw TranslationFailure.noSharedContainer
            }
            self.store = resolvedStore
            // Cleanup failure must not replace saved sending settings with
            // defaults or affect the existing official account connection.
            try? LegacyReceiveCleanup(directory: resolvedStore.directory).run()
            settings = try resolvedStore.settings()
            // Former releases allowed arbitrary sending source languages. The keyboard
            // can compose Chinese and English only; retain automatic identification
            // while migrating other former source choices without touching targets.
            if ![TranslationLanguage.automatic, .chinese, .english].contains(settings.source) {
                settings = try resolvedStore.updateSettings { $0.source = .automatic }
            }
            lastSyncedSettings = settings; refresh()
            if usesLiveStore {
                syncKeyboardCredentialAccess(for: .openAI)
                syncKeyboardCredentialAccess(for: .gemini)
            }
            openAIKeyConfigured = hasCredentialImpl(.openAI, false)
            openAIStatus = openAIKeyConfigured ? "API Key 已安全保存在本机钥匙串，键盘可直接使用。" : "未配置 API Key"
            refreshGeminiKeyStatus()
        }
        catch { self.error = error.localizedDescription }
    }
    func refresh() {
        do {
            if settings == lastSyncedSettings, let fresh = try store?.settings() {
                settings = fresh; lastSyncedSettings = fresh
            }
            pending = try store?.pending()
        }
        catch { pending = nil; self.error = error.localizedDescription }
        refreshTimingRecords()
    }

    func refreshTimingRecords() {
        guard let store, let records = try? TranslationDiagnostics.recent(store: store),
              records != timingRecords else { return }
        timingRecords = records
    }
    func translatePrepared(startedAt: DispatchTime = .now()) {
        guard !translationWorking, let request = pending?.request, let store else { return }
        error = nil
        translationCandidates.start(request, startedAt: startedAt, offerLocal: true, surface: .app, validate: {
            try SelectedProviderSafety.validate(request, current: store.settings())
            guard let pending = try store.pending(), pending.request.id == request.id, pending.result == nil else {
                throw CancellationError()
            }
        }, validateLocalScope: {
            let fresh = try store.settings()
            guard !SelectedProviderSafety.sendConfigurationChanged(from: request.settings, to: fresh) else {
                throw CancellationError()
            }
        }, describe: Self.safeError, adopt: { result, _ in
            try store.complete(id: request.id, text: result.text, now: result.completedAt, provider: result.provider)
            return true
        }, finish: { [weak self] outcome in
            if case .failure(let error) = outcome { self?.error = Self.safeError(error) }
            self?.refresh()
        })
    }
    func invalidateSendDraft() {
        if translationWorking { translationCandidates.cancel() }
    }
    func validateReceiveConfiguration(_ request: TranslationRequest) throws {
        guard let store else { throw TranslationFailure.noSharedContainer }
        let fresh = try store.settings().receiveSettings
        try SelectedProviderSafety.validate(request, current: fresh)
        guard fresh.source == request.settings.source, fresh.target == request.settings.target,
              fresh.tone == request.settings.tone else { throw CancellationError() }
    }
    private func persistSettings() throws {
        guard let store else { throw TranslationFailure.noSharedContainer }
        let edited = settings, previous = lastSyncedSettings
        let merged = try store.updateSettings { value in
            if edited.source != previous.source { value.source = edited.source }
            if edited.target != previous.target { try value.chooseTarget(edited.target) }
            if edited.tone != previous.tone { value.tone = edited.tone }
            if edited.keyboardDirectTranslation != previous.keyboardDirectTranslation { value.keyboardDirectTranslation = edited.keyboardDirectTranslation }
            if edited.hasAcceptedThirdPartyAIConsent != previous.hasAcceptedThirdPartyAIConsent {
                value.hasAcceptedThirdPartyAIConsent = edited.hasAcceptedThirdPartyAIConsent
            }
            if edited.selectedProvider != previous.selectedProvider { value.selectedProvider = edited.selectedProvider }
            if edited.fastMode != previous.fastMode { value.fastMode = edited.fastMode }
            if edited.receiveSource != previous.receiveSource { value.receiveSource = edited.receiveSource }
            if edited.receiveTarget != previous.receiveTarget { value.receiveTarget = edited.receiveTarget }
            if edited.receiveTone != previous.receiveTone { value.receiveTone = edited.receiveTone }
            if edited.pasteOnEnteringReceiveMode != previous.pasteOnEnteringReceiveMode {
                value.pasteOnEnteringReceiveMode = edited.pasteOnEnteringReceiveMode
            }
            if edited.showToolbarPasteButton != previous.showToolbarPasteButton {
                value.showToolbarPasteButton = edited.showToolbarPasteButton
            }
            if edited.showEmojiButton != previous.showEmojiButton {
                value.showEmojiButton = edited.showEmojiButton
            }
            for key in Set(edited.providerConfigurations.keys).union(previous.providerConfigurations.keys) {
                if edited.providerConfigurations[key] != previous.providerConfigurations[key] {
                    value.providerConfigurations[key] = edited.providerConfigurations[key]
                }
            }
            // Remove before adding so replacing a favorite at the 12-item limit
            // cannot fail just because Set iteration happened to add first.
            for code in previous.favoriteTargetCodes where !edited.favoriteTargetCodes.contains(code) {
                if value.favoriteTargetCodes.contains(code) { try value.toggleFavorite(code: code) }
            }
            for code in edited.favoriteTargetCodes where !previous.favoriteTargetCodes.contains(code) {
                if !value.favoriteTargetCodes.contains(code) { try value.toggleFavorite(code: code) }
            }
        }
        settings = merged; lastSyncedSettings = merged
    }
    func saveSettings() {
        do {
            if SelectedProviderSafety.sendConfigurationChanged(from: lastSyncedSettings, to: settings) { stopTranslation() }
            try persistSettings()
        }
        catch { self.error = error.localizedDescription }
    }
    var selectedProviderHasCredential: Bool {
        hasCredential(for: settings.selectedProvider)
    }
    var effectiveTranslationEngine: EffectiveTranslationEngine {
        EffectiveTranslationEngine(
            selectedProvider: settings.selectedProvider,
            hasCredential: selectedProviderHasCredential
        )
    }
    var needsThirdPartyAIConsent: Bool {
        effectiveTranslationEngine.needsThirdPartyAIConsent(
            hasAcceptedConsent: settings.hasAcceptedThirdPartyAIConsent
        )
    }
    func needsThirdPartyAIConsent(for provider: AIProviderID) -> Bool {
        EffectiveTranslationEngine(
            selectedProvider: provider,
            hasCredential: hasCredential(for: provider)
        ).needsThirdPartyAIConsent(hasAcceptedConsent: settings.hasAcceptedThirdPartyAIConsent)
    }
    func needsThirdPartyAIConsentBeforeSavingKey(for provider: AIProviderID) -> Bool {
        ThirdPartyAIConsentNotice.needsConsentBeforeSavingKey(
            for: provider,
            hasAcceptedConsent: settings.hasAcceptedThirdPartyAIConsent
        )
    }
    func shouldPromptThirdPartyAIConsentBeforeSavingKey(_ key: String, for provider: AIProviderID) -> Bool {
        guard needsThirdPartyAIConsentBeforeSavingKey(for: provider) else { return false }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return (try? APITranslationProvider.validateCredential(trimmed)) != nil
    }
    var selectedCloudProviderMissingKey: Bool {
        switch settings.selectedProvider {
        case .gemini: !geminiKeyConfigured
        case .openAI: !openAIKeyConfigured
        default: false
        }
    }
    private func hasCredential(for provider: AIProviderID) -> Bool {
        switch provider {
        case .gemini: geminiKeyConfigured
        case .openAI: openAIKeyConfigured
        default: false
        }
    }
    func acceptThirdPartyAIConsent() {
        settings.hasAcceptedThirdPartyAIConsent = true
        saveSettings()
    }
    func prepare(text: String, capture: TextSnapshot? = nil) -> Bool {
        do {
            guard !translationWorking else { return false }
            guard let store else { throw TranslationFailure.noSharedContainer }
            let request = try TranslationRequest(source: text, settings: settings, capture: capture)
            try store.enqueue(request); pending = PendingTranslation(request: request); error = nil
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    func cancel() {
        if translationWorking {
            translationCandidates.cancel()
            return
        }
        stopTranslation()
        do { if let pending { try store?.cancel(id: pending.request.id) }; pending = nil }
        catch { self.error = error.localizedDescription }
    }
    func clearAll() {
        stopTranslation()
        do { try store?.clearTransient(); pending = nil }
        catch { self.error = error.localizedDescription }
    }
    private func stopTranslation() {
        translationCandidates.cancel()
    }
    static func safeError(_ error: any Error) -> String {
        if let value = error as? APIProviderFailure { return value.errorDescription ?? "服务连接未完成；原文保留。" }
        if let value = error as? SIWCFailure { return value.errorDescription ?? "官方连接未完成；原文保留。" }
        if let value = error as? SIWCRefreshFailure { return value.errorDescription ?? "授权续期未完成；原文保留。" }
        if let value = error as? TranslationFailure { return value.errorDescription ?? "翻译未完成；原文保留。" }
        if error is CancellationError { return "已取消，原文保留。" }
        if let url = error as? URLError, url.code == .timedOut { return "请求超时，请手动重试；原文保留。" }
        return "连接或翻译未完成。请检查网络、授权及模型配置；原文保留。"
    }

    private func syncKeyboardCredentialAccess(for provider: AIProviderID) {
        if APIProviderCredentials.hasCredential(provider: provider),
           !APIProviderCredentials.hasCredential(provider: provider, keyboardOnly: true) {
            try? APIProviderCredentials.setKeyboardAllowed(provider: provider, allowed: true)
        }
    }

    private func refreshGeminiKeyStatus() {
        geminiKeyConfigured = hasCredentialImpl(.gemini, false)
    }

    func refreshCloudModels(_ provider: AIProviderID) async {
        guard refreshingCloudModels.insert(provider).inserted else { return }
        defer { refreshingCloudModels.remove(provider) }
        cloudModelErrors[provider] = nil
        do {
            let credential = try APIProviderCredentials.readWithIdentity(provider: provider, keyboardOnly: false)
            let models = try await APITranslationProvider(provider: provider, credential: credential.secret).availableTextModels()
            guard try APIProviderCredentials.identity(provider: provider) == credential.id else {
                throw CancellationError()
            }
            cloudModels[provider] = models
            modelCatalogCredentials[provider] = credential.id
        } catch {
            cloudModels[provider] = nil
            modelCatalogCredentials[provider] = nil
            if !(error is CancellationError) { cloudModelErrors[provider] = Self.safeError(error) }
        }
    }

    func chooseCloudModel(_ id: String?, for provider: AIProviderID) {
        if let id {
            guard cloudModels[provider]?.contains(id) == true,
                  let identity = modelCatalogCredentials[provider],
                  (try? APIProviderCredentials.identity(provider: provider)) == identity else {
                cloudModelErrors[provider] = "请刷新当前 Key 的模型列表，再选择模型。"
                return
            }
        }
        var configuration = settings.providerConfigurations[provider.rawValue] ?? .init()
        configuration.selectedModelID = id
        settings.providerConfigurations[provider.rawValue] = configuration
        saveSettings()
    }

    @discardableResult
    func saveGeminiKey(_ key: String, acceptingThirdPartyAIConsent: Bool = false) -> Bool {
        stopTranslation()
        geminiKeyError = nil
        let hadKey = geminiKeyConfigured
        let previousConsent = settings.hasAcceptedThirdPartyAIConsent
        do {
            try saveCredentialImpl(key.trimmingCharacters(in: .whitespacesAndNewlines), .gemini, true)
            if acceptingThirdPartyAIConsent, !settings.hasAcceptedThirdPartyAIConsent {
                settings.hasAcceptedThirdPartyAIConsent = true
                do { try persistSettings() }
                catch {
                    settings.hasAcceptedThirdPartyAIConsent = previousConsent
                    if !hadKey { try? removeCredentialImpl(.gemini) }
                    throw error
                }
            }
            refreshGeminiKeyStatus()
            return true
        } catch {
            geminiKeyError = Self.safeError(error)
            refreshGeminiKeyStatus()
            return false
        }
    }

    func deleteGeminiKey() {
        updateGeminiCredentials { try removeCredentialImpl(.gemini) }
    }

    private func updateGeminiCredentials(_ change: () throws -> Void) {
        stopTranslation()
        geminiKeyError = nil
        do { try change() }
        catch { geminiKeyError = Self.safeError(error) }
        refreshGeminiKeyStatus()
    }

    @discardableResult
    func saveOpenAIKey(_ key: String, acceptingThirdPartyAIConsent: Bool = false) -> Bool {
        guard !openAIBusy else { return false }
        stopTranslation()
        var configuration = settings.providerConfigurations[AIProviderID.openAI.rawValue]
            ?? .init(modelID: APITranslationProvider.defaultOpenAIModelID)
        configuration.allowKeyboard = true
        let previousConfiguration = settings.providerConfigurations[AIProviderID.openAI.rawValue]
        let previousConsent = settings.hasAcceptedThirdPartyAIConsent
        let hadKey = openAIKeyConfigured
        do {
            try saveCredentialImpl(key.trimmingCharacters(in: .whitespacesAndNewlines), .openAI, true)
            settings.providerConfigurations[AIProviderID.openAI.rawValue] = configuration
            if acceptingThirdPartyAIConsent {
                settings.hasAcceptedThirdPartyAIConsent = true
            }
            do { try persistSettings() }
            catch {
                settings.providerConfigurations[AIProviderID.openAI.rawValue] = previousConfiguration
                settings.hasAcceptedThirdPartyAIConsent = previousConsent
                if !hadKey { try? removeCredentialImpl(.openAI) }
                throw error
            }
            openAIKeyConfigured = true
            openAIStatus = "API Key 已安全保存在本机钥匙串，键盘可直接使用。"
            return true
        } catch {
            openAIStatus = Self.safeError(error)
            self.error = Self.safeError(error)
            return false
        }
    }

    @discardableResult
    func testOpenAIConnection() async -> Bool {
        guard !openAIBusy else { return false }
        openAIBusy = true
        defer { openAIBusy = false }
        do {
            let credential = try APIProviderCredentials.read(provider: .openAI)
            let credentialID = try APIProviderCredentials.identity(provider: .openAI)
            var testSettings = settings
            testSettings.selectedProvider = .openAI
            testSettings.source = .english
            testSettings.target = .chinese
            testSettings.tone = .natural
            let request = try TranslationRequest(source: "Hello, have a nice day.", settings: testSettings)
            _ = try await APITranslationProvider(provider: .openAI, credential: credential).translate(request)
            guard try APIProviderCredentials.identity(provider: .openAI) == credentialID else {
                throw CancellationError()
            }
            openAIStatus = "连接测试成功，当前 API Key 可正常使用。"
            return true
        } catch {
            openAIStatus = Self.safeError(error)
            self.error = Self.safeError(error)
            return false
        }
    }

    func deleteOpenAIKey() {
        guard !openAIBusy else { return }
        stopTranslation()
        do {
            try removeCredentialImpl(.openAI)
            openAIKeyConfigured = false
            openAIStatus = "已删除本机 OpenAI API Key。"
        } catch {
            openAIStatus = Self.safeError(error)
            self.error = Self.safeError(error)
        }
    }
}
