import SwiftUI
import Observation
#if os(iOS) && canImport(Translation)
@preconcurrency import Translation
#endif

@MainActor @Observable final class AppModel {
    enum ConnectionTestState: Equatable {
        case idle
        case testing
        case succeeded(String)
        case failed(String)
    }

    var settings = TranslationSettings()
    var pending: PendingTranslation?
    var error: String?
    var timingRecords: [TranslationTimingRecord] = []
    var isKeyboardExtensionEnabled = false
    var phraseCacheEntryCount = 0
    var phraseCacheNotice: String?
    var openAIStatus = "未配置 API Key"
    var openAIKeyConfigured = false
    var openAIBusy = false
    var geminiKeyConfigured = false
    var geminiKeyError: String?
    private(set) var connectionTestStates: [AIProviderID: ConnectionTestState] = [:]
    private(set) var cloudModels: [AIProviderID: [String]] = [:]
    private(set) var cloudModelErrors: [AIProviderID: String] = [:]
    private(set) var refreshingCloudModels: Set<AIProviderID> = []
    private var modelCatalogCredentials: [AIProviderID: UUID] = [:]
    let translationCandidates = TranslationCandidateSession()
    var translationWorking: Bool { translationCandidates.running }
    private var store: SharedStore?
    private var lastSyncedSettings = TranslationSettings()
    private let phraseCache: ShortPhraseTranslationCache?
    private let keyboardEnabledCheck: () -> Bool
    private let saveCredentialImpl: (String, AIProviderID, Bool) throws -> Void
    private let removeCredentialImpl: (AIProviderID) throws -> Void
    private let hasCredentialImpl: (AIProviderID, Bool) -> Bool
    private let connectionTesterImpl: @MainActor (AIProviderID, TranslationSettings) async throws -> String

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
        usesLiveStore: Bool = false,
        phraseCache: ShortPhraseTranslationCache? = nil,
        keyboardEnabledCheck: (() -> Bool)? = nil,
        connectionTester: (@MainActor (AIProviderID, TranslationSettings) async throws -> String)? = nil
    ) {
        self.saveCredentialImpl = saveCredential
        self.removeCredentialImpl = removeCredential
        self.hasCredentialImpl = hasCredential
        self.phraseCache = phraseCache ?? (usesLiveStore ? ShortPhraseTranslationCache.live : nil)
        self.keyboardEnabledCheck = keyboardEnabledCheck ?? { Self.detectKeyboardExtensionEnabled() }
        self.connectionTesterImpl = connectionTester ?? { provider, currentSettings in
            try await Self.liveConnectionTest(provider: provider, settings: currentSettings)
        }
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
            // Sending translation source is fixed to Chinese; migrate any legacy source choice
            // without touching saved target languages or receive settings.
            if settings.source != .chinese {
                settings = try resolvedStore.updateSettings { $0.source = .chinese }
            }
            lastSyncedSettings = settings
            refresh()
            if usesLiveStore {
                syncKeyboardCredentialAccess(for: .openAI)
                syncKeyboardCredentialAccess(for: .gemini)
            }
            openAIKeyConfigured = hasCredentialImpl(.openAI, false)
            openAIStatus = openAIKeyConfigured ? "API Key 已安全保存在本机钥匙串，键盘可直接使用。" : "未配置 API Key"
            refreshGeminiKeyStatus()
        }
        catch {
            self.error = error.localizedDescription
            refreshKeyboardExtensionStatus()
            refreshPhraseCacheCount()
        }
    }

    static func detectKeyboardExtensionEnabled(
        bundleID: String = SharedStore.keyboardBundleID,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard let keyboards = defaults.object(forKey: "AppleKeyboards") as? [String] else { return false }
        return keyboards.contains { $0 == bundleID || $0.hasPrefix(bundleID + ".") }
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
        refreshKeyboardExtensionStatus()
        refreshPhraseCacheCount()
    }

    func refreshKeyboardExtensionStatus() {
        isKeyboardExtensionEnabled = keyboardEnabledCheck()
    }

    func refreshPhraseCacheCount() {
        phraseCacheEntryCount = phraseCache?.entryCount() ?? 0
    }

    @discardableResult
    func clearPhraseCache() -> Bool {
        guard let phraseCache else {
            phraseCacheEntryCount = 0
            phraseCacheNotice = "当前无待清理的短语缓存。"
            return true
        }
        do {
            try phraseCache.clear()
            phraseCacheEntryCount = phraseCache.entryCount()
            phraseCacheNotice = "短语翻译缓存已清除。"
            return true
        } catch {
            self.error = "无法清除短语翻译缓存。"
            return false
        }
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
            value.source = .chinese
            if edited.target != previous.target { try value.chooseTarget(edited.target) }
            if edited.tone != previous.tone { value.tone = edited.tone }
            if edited.keyboardDirectTranslation != previous.keyboardDirectTranslation { value.keyboardDirectTranslation = edited.keyboardDirectTranslation }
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
            if edited.inputLayout != previous.inputLayout {
                value.inputLayout = edited.inputLayout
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

    var selectedCloudProviderMissingKey: Bool {
        switch settings.selectedProvider {
        case .gemini: !geminiKeyConfigured
        case .openAI: !openAIKeyConfigured
        default: false
        }
    }

    var activeConnectionTestState: ConnectionTestState {
        connectionTestStates[settings.selectedProvider] ?? .idle
    }

    var isTestingConnection: Bool {
        activeConnectionTestState == .testing
    }

    var canTestSelectedEngineConnection: Bool {
        guard !isTestingConnection else { return false }
        switch settings.selectedProvider {
        case .appleLocal: return true
        case .gemini: return geminiKeyConfigured
        case .openAI: return openAIKeyConfigured
        default: return false
        }
    }

    func resetConnectionTest(for provider: AIProviderID? = nil) {
        connectionTestStates[provider ?? settings.selectedProvider] = .idle
    }

    private func hasCredential(for provider: AIProviderID) -> Bool {
        switch provider {
        case .gemini: geminiKeyConfigured
        case .openAI: openAIKeyConfigured
        default: false
        }
    }

    func prepare(text: String, capture: TextSnapshot? = nil) -> Bool {
        do {
            guard !translationWorking else { return false }
            guard let store else { throw TranslationFailure.noSharedContainer }
            let request = try TranslationRequest(source: text, settings: settings.normalizedForSending(), capture: capture)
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
        connectionTestStates[provider] = .idle
        saveSettings()
    }

    @discardableResult
    func saveGeminiKey(_ key: String) -> Bool {
        stopTranslation()
        geminiKeyError = nil
        do {
            try saveCredentialImpl(key.trimmingCharacters(in: .whitespacesAndNewlines), .gemini, true)
            refreshGeminiKeyStatus()
            connectionTestStates[.gemini] = .idle
            return true
        } catch {
            geminiKeyError = Self.safeError(error)
            refreshGeminiKeyStatus()
            return false
        }
    }

    func deleteGeminiKey() {
        updateGeminiCredentials { try removeCredentialImpl(.gemini) }
        connectionTestStates[.gemini] = .idle
    }

    private func updateGeminiCredentials(_ change: () throws -> Void) {
        stopTranslation()
        geminiKeyError = nil
        do { try change() }
        catch { geminiKeyError = Self.safeError(error) }
        refreshGeminiKeyStatus()
    }

    @discardableResult
    func saveOpenAIKey(_ key: String) -> Bool {
        guard !openAIBusy else { return false }
        stopTranslation()
        var configuration = settings.providerConfigurations[AIProviderID.openAI.rawValue]
            ?? .init(modelID: APITranslationProvider.defaultOpenAIModelID)
        configuration.allowKeyboard = true
        let previousConfiguration = settings.providerConfigurations[AIProviderID.openAI.rawValue]
        let hadKey = openAIKeyConfigured
        do {
            try saveCredentialImpl(key.trimmingCharacters(in: .whitespacesAndNewlines), .openAI, true)
            settings.providerConfigurations[AIProviderID.openAI.rawValue] = configuration
            do { try persistSettings() }
            catch {
                settings.providerConfigurations[AIProviderID.openAI.rawValue] = previousConfiguration
                if !hadKey { try? removeCredentialImpl(.openAI) }
                throw error
            }
            openAIKeyConfigured = true
            openAIStatus = "API Key 已安全保存在本机钥匙串，键盘可直接使用。"
            connectionTestStates[.openAI] = .idle
            return true
        } catch {
            openAIStatus = Self.safeError(error)
            self.error = Self.safeError(error)
            return false
        }
    }

    @discardableResult
    func testSelectedEngineConnection() async -> Bool {
        await testConnection(for: settings.selectedProvider)
    }

    @discardableResult
    func testOpenAIConnection() async -> Bool {
        await testConnection(for: .openAI)
    }

    @discardableResult
    func testConnection(for provider: AIProviderID) async -> Bool {
        guard connectionTestStates[provider] != .testing else { return false }
        if provider == .gemini && !geminiKeyConfigured {
            connectionTestStates[.gemini] = .failed("尚未配置 Gemini API Key，请先粘贴并保存。")
            return false
        }
        if provider == .openAI && !openAIKeyConfigured {
            let message = "尚未配置 OpenAI API Key，请先粘贴并保存。"
            openAIStatus = message
            connectionTestStates[.openAI] = .failed(message)
            return false
        }
        connectionTestStates[provider] = .testing
        if provider == .openAI { openAIBusy = true }
        defer {
            if provider == .openAI { openAIBusy = false }
        }
        do {
            let message = try await connectionTesterImpl(provider, settings)
            connectionTestStates[provider] = .succeeded(message)
            if provider == .openAI { openAIStatus = message }
            return true
        } catch {
            let message = Self.safeError(error)
            connectionTestStates[provider] = .failed(message)
            if provider == .openAI { openAIStatus = message }
            return false
        }
    }

    private static func liveConnectionTest(provider: AIProviderID, settings: TranslationSettings) async throws -> String {
        switch provider {
        case .appleLocal:
            #if os(iOS) && canImport(Translation)
            if #available(iOS 26.0, *) {
                let target = settings.target
                if target == .chinese {
                    return "连接测试成功：Apple 设备端本地翻译已就绪。"
                }
                let from = Locale.Language(identifier: "zh-Hans")
                let to = Locale.Language(identifier: target.code)
                let status = await LanguageAvailability().status(from: from, to: to)
                switch status {
                case .installed:
                    let session = TranslationSession(installedSource: from, target: to)
                    let response = try await session.translate("你好")
                    guard !response.targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw TranslationFailure.emptyOutput
                    }
                    return "连接测试成功：Apple 设备端本地翻译（中文 → \(target.name)）已就绪。"
                case .supported:
                    throw TranslationFailure.unavailable("Apple 本地翻译：\(target.name)语言包尚未下载，请前往「本地语言管理」下载。")
                case .unsupported:
                    throw TranslationFailure.unavailable("Apple 本地翻译：系统暂不支持中文 → \(target.name) 离线翻译，可切换目标语言或使用云端 AI。")
                @unknown default:
                    throw TranslationFailure.unavailable("Apple 本地翻译状态暂不可用，请稍后重试。")
                }
            }
            #endif
            throw TranslationFailure.unavailable("Apple 设备端本地翻译需要 iOS 26 或更新版本，当前系统建议使用 Gemini AI 或 OpenAI。")
        case .gemini, .openAI:
            let credential = try APIProviderCredentials.readWithIdentity(provider: provider, keyboardOnly: false)
            var testSettings = settings
            testSettings.selectedProvider = provider
            testSettings.source = .english
            testSettings.target = .chinese
            testSettings.tone = .natural
            let sample = provider == .openAI ? "Hello, have a nice day." : "Hello"
            let request = try TranslationRequest(source: sample, settings: testSettings)
            let modelID = APITranslationProvider.effectiveModel(for: request)
            _ = try await APITranslationProvider(provider: provider, credential: credential.secret).translate(request)
            guard try APIProviderCredentials.identity(provider: provider) == credential.id else {
                throw CancellationError()
            }
            return "连接测试成功：\(provider.displayName)（\(modelID)）响应正常。"
        default:
            throw APIProviderFailure.unsupportedProvider
        }
    }

    func deleteOpenAIKey() {
        guard !openAIBusy else { return }
        stopTranslation()
        do {
            try removeCredentialImpl(.openAI)
            openAIKeyConfigured = false
            openAIStatus = "已删除本机 OpenAI API Key。"
            connectionTestStates[.openAI] = .idle
        } catch {
            openAIStatus = Self.safeError(error)
            self.error = Self.safeError(error)
        }
    }
}
