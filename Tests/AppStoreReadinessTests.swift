import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct AppStoreReadinessTests {
    @Test func defaultAppIdentifiersUseTransKeyMigration() {
        #expect(SharedStore.appBundleID == "com.sanj.transkey")
        #expect(SharedStore.groupID == "group.com.sanj.transkey")
    }

    @Test func cleanInstallDefaultsToAppleLocal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("transkey-clean-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SharedStore(directory: dir, migratesRetiredProvider: true)
        let fresh = try store.settings()
        #expect(fresh.selectedProvider == .appleLocal)
        #expect(fresh.allowsSelectedProviderOnKeyboard)
        #expect(fresh.showToolbarPasteButton)
        #expect(fresh.showEmojiButton)
        #expect(fresh.inputLayout == .qwerty26)
    }

    @Test func inputLayoutDefaultsToQwerty26AndRoundTrips() throws {
        let legacy = Data(#"{"target":{"code":"vi","name":"越南语"}}"#.utf8)
        let decoded = try JSONDecoder().decode(TranslationSettings.self, from: legacy)
        #expect(decoded.inputLayout == .qwerty26)
        #expect(decoded.inputLayout.title == "全键盘（26 键）")
        #expect(KeyboardInputLayout.t9NineKey.title == "九宫格（9 键）")
        let encoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(TranslationSettings.self, from: encoded)
        #expect(roundTripped.inputLayout == .qwerty26)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("transkey-layout-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SharedStore(directory: dir, migratesRetiredProvider: true)
        let updated = try store.updateSettings { $0.inputLayout = .t9NineKey }
        #expect(updated.inputLayout == .t9NineKey)
        let reloaded = try SharedStore(directory: dir, migratesRetiredProvider: true).settings()
        #expect(reloaded.inputLayout == .t9NineKey)
    }

    @Test func shortPhraseTranslationCacheClearRemovesEntriesAndAllowsReuse() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("transkey-phrase-clear-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = try ShortPhraseTranslationCache(fileURL: dir.appendingPathComponent("short-phrase-cache.json"))
        let key = ShortPhraseCacheKey(provider: "gemini", modelID: "gemini-3.5-flash-lite", sourceCode: "zh-Hans", targetCode: "th", tone: "natural", sourceText: "你好")
        cache.insert(key: key, translatedText: "สวัสดี")
        #expect(cache.entryCount() == 1)
        #expect(cache.lookup(key: key) == "สวัสดี")

        try cache.clear()
        #expect(cache.entryCount() == 0)
        #expect(cache.lookup(key: key) == nil)

        cache.insert(key: key, translatedText: "สวัสดีครับ")
        #expect(cache.entryCount() == 1)
        #expect(cache.lookup(key: key) == "สวัสดีครับ")
    }

    @Test func legacySettingsJSONDefaultsToolbarButtonsToVisibleAndRoundTripsToggles() throws {
        // Legacy settings.json (including retired consent field and missing UI toggle fields)
        // must decode cleanly and default both toolbar buttons to true.
        let legacyJSON = Data(#"{"selectedProvider":"gemini","target":{"code":"ja","name":"日语"},"hasAcceptedThirdPartyAIConsent":true}"#.utf8)
        let decoded = try JSONDecoder().decode(TranslationSettings.self, from: legacyJSON)
        #expect(decoded.showToolbarPasteButton)
        #expect(decoded.showEmojiButton)
        #expect(decoded.target == .japanese)
        #expect(decoded.selectedProvider == .gemini)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("transkey-kb-ui-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SharedStore(directory: dir, migratesRetiredProvider: true)
        try store.saveSettings(decoded)

        // Independent toggle persistence to settings.json
        let hidePaste = try store.updateSettings { $0.showToolbarPasteButton = false }
        #expect(!hidePaste.showToolbarPasteButton)
        #expect(hidePaste.showEmojiButton)
        let reloaded1 = try SharedStore(directory: dir, migratesRetiredProvider: true).settings()
        #expect(!reloaded1.showToolbarPasteButton && reloaded1.showEmojiButton)

        let hideBoth = try store.updateSettings { $0.showEmojiButton = false }
        #expect(!hideBoth.showToolbarPasteButton && !hideBoth.showEmojiButton)
        let reloaded2 = try SharedStore(directory: dir, migratesRetiredProvider: true).settings()
        #expect(!reloaded2.showToolbarPasteButton && !reloaded2.showEmojiButton)
        #expect(reloaded2.target == .japanese)

        let restorePasteOnly = try store.updateSettings { $0.showToolbarPasteButton = true }
        #expect(restorePasteOnly.showToolbarPasteButton && !restorePasteOnly.showEmojiButton)
        let reloaded3 = try SharedStore(directory: dir, migratesRetiredProvider: true).settings()
        #expect(reloaded3.showToolbarPasteButton && !reloaded3.showEmojiButton)
    }

    @Test func effectiveEngineDynamicReceiveFooterConsistency() {
        let apple = EffectiveTranslationEngine(selectedProvider: .appleLocal, hasCredential: false)
        #expect(apple.isLocal && !apple.fellBackToLocal)
        #expect(apple.appReceiveFooterText.contains("Apple"))
        #expect(apple.appReceiveFooterText.contains("不上传第三方云端"))
        #expect(apple.keyboardReceiveFooterText.contains("Apple"))
        #expect(apple.keyboardReceiveFooterText.contains("不上传第三方云端"))

        // Cloud provider without key falls back to Apple local with local footer.
        for cloud in [AIProviderID.gemini, .openAI] {
            let fallback = EffectiveTranslationEngine(selectedProvider: cloud, hasCredential: false)
            #expect(fallback.isLocal && fallback.fellBackToLocal)
            #expect(fallback.appReceiveFooterText.contains("Apple"))
            #expect(!fallback.appReceiveFooterText.contains(cloud.displayName))
            #expect(fallback.keyboardReceiveFooterText.contains("Apple"))
            #expect(!fallback.keyboardReceiveFooterText.contains(cloud.displayName))

            // Cloud provider WITH key uses remote provider with dynamic provider name in footer.
            let active = EffectiveTranslationEngine(selectedProvider: cloud, hasCredential: true)
            #expect(!active.isLocal && !active.fellBackToLocal)
            #expect(active.effectiveProvider == cloud)
            #expect(active.appReceiveFooterText.contains(cloud.displayName))
            #expect(active.appReceiveFooterText.contains("不写入聊天框"))
            #expect(active.keyboardReceiveFooterText.contains(cloud.displayName))
            #expect(active.keyboardReceiveFooterText.contains("不写入聊天框"))
        }
    }

    @Test @MainActor func receiveCoordinatorTranslatesAndRefinesImmediatelyWithoutConsentGate() async throws {
        @MainActor final class Spy {
            var settings = TranslationSettings()
            var hasKey = false
            var sentRequests: [TranslationRequest] = []
            func record(_ request: TranslationRequest) throws -> TranslationResult {
                sentRequests.append(request)
                return try TranslationResult(requestID: request.id, text: "你好", provider: "TEST_FIXTURE")
            }
        }
        let spy = Spy()
        spy.settings.selectedProvider = .gemini

        let receiver = RecentReplyCoordinator(
            settings: { spy.settings },
            fullAccess: { true },
            now: { Date() },
            hasCredential: { _ in spy.hasKey },
            translate: { request in try await spy.record(request) }
        )
        receiver.activate()
        #expect(receiver.effectiveEngine.isLocal)
        #expect(receiver.effectiveEngine.fellBackToLocal)
        #expect(receiver.effectiveEngine.keyboardReceiveFooterText.contains("Apple"))
        #expect(!receiver.showsGeminiRefine)
        #expect(!receiver.canRefineWithGemini)

        let token = try #require(receiver.beginPaste())
        receiver.acceptPaste(text: "Hello", token: token)
        #expect(!receiver.canRefineWithGemini)
        receiver.translate()
        for _ in 0..<1_000 where spy.sentRequests.count < 1 || receiver.translatedText.isEmpty { await Task.yield() }
        #expect(spy.sentRequests.count == 1)

        // Without a Gemini key, refineWithGemini must not submit a fallback request.
        receiver.refineWithGemini()
        await Task.yield()
        #expect(spy.sentRequests.count == 1)

        // Once key becomes available, effective engine switches to Gemini and translates directly.
        spy.hasKey = true
        receiver.reload()
        #expect(receiver.effectiveEngine.effectiveProvider == .gemini)
        #expect(receiver.effectiveEngine.keyboardReceiveFooterText.contains("Gemini"))
        #expect(receiver.showsGeminiRefine)
        #expect(receiver.canRefineWithGemini)
        let token2 = try #require(receiver.beginPaste())
        receiver.acceptPaste(text: "World", token: token2)
        receiver.translate()
        for _ in 0..<1_000 where spy.sentRequests.count < 2 || receiver.translatedText.isEmpty { await Task.yield() }
        #expect(spy.sentRequests.count == 2)
        #expect(receiver.translatedText == "你好")

        // Gemini refinement also executes directly without any consent prompt.
        receiver.refineWithGemini()
        for _ in 0..<1_000 where spy.sentRequests.count < 3 { await Task.yield() }
        #expect(spy.sentRequests.count == 3)
        #expect(spy.sentRequests.last?.modelOverride == RecentReplyCoordinator.refineModelID)
    }

    @Test @MainActor func noKeyFallbackResolvesToAppleLocalWithoutBlocking() {
        let apple = SelectedTranslationEngine.resolveProvider(selected: .appleLocal, hasCredential: false)
        #expect(apple.provider == .appleLocal && !apple.fellBackToLocal)

        let geminiNoKey = SelectedTranslationEngine.resolveProvider(selected: .gemini, hasCredential: false)
        #expect(geminiNoKey.provider == .appleLocal && geminiNoKey.fellBackToLocal)

        let openAINoKey = SelectedTranslationEngine.resolveProvider(selected: .openAI, hasCredential: false)
        #expect(openAINoKey.provider == .appleLocal && openAINoKey.fellBackToLocal)

        let geminiWithKey = SelectedTranslationEngine.resolveProvider(selected: .gemini, hasCredential: true)
        #expect(geminiWithKey.provider == .gemini && !geminiWithKey.fellBackToLocal)

        let openAIWithKey = SelectedTranslationEngine.resolveProvider(selected: .openAI, hasCredential: true)
        #expect(openAIWithKey.provider == .openAI && !openAIWithKey.fellBackToLocal)
    }

    @Test @MainActor func openAIWithLegacyAllowKeyboardFalseStillTranslatesOnKeyboardWhenKeyPresent() async throws {
        @MainActor final class Spy {
            var settings = TranslationSettings()
            var sentCount = 0
            func record(_ request: TranslationRequest) throws -> TranslationResult {
                sentCount += 1
                return try TranslationResult(requestID: request.id, text: "你好", provider: "OpenAI · gpt-6-luna")
            }
        }
        let spy = Spy()
        spy.settings.selectedProvider = .openAI
        spy.settings.providerConfigurations[AIProviderID.openAI.rawValue] = .init(modelID: "gpt-6-luna", allowKeyboard: false)
        #expect(spy.settings.allowsSelectedProviderOnKeyboard)

        let receiver = RecentReplyCoordinator(
            settings: { spy.settings },
            fullAccess: { true },
            now: { Date() },
            hasCredential: { $0 == .openAI },
            translate: { request in try await spy.record(request) }
        )
        receiver.activate()
        let token = try #require(receiver.beginPaste())
        receiver.acceptPaste(text: "Hello", token: token)
        receiver.translate()
        for _ in 0..<1_000 where receiver.translatedText.isEmpty { await Task.yield() }
        #expect(spy.sentCount == 1)
        #expect(receiver.translatedText == "你好")
    }
}

#if !SWIFT_PACKAGE && canImport(UIKit)
import UIKit

@MainActor @Suite(.serialized) struct APIKeySaveAppModelTests {
    private final class InMemoryCredentials {
        var stored: [AIProviderID: String] = [:]
        func save(_ key: String, provider: AIProviderID, allowKeyboard: Bool) throws {
            try APITranslationProvider.validateCredential(key)
            stored[provider] = key
        }
        func remove(_ provider: AIProviderID) throws {
            stored.removeValue(forKey: provider)
        }
        func has(_ provider: AIProviderID, keyboardOnly: Bool) -> Bool {
            stored[provider] != nil
        }
    }

    @Test func geminiKeySaveTakesEffectImmediatelyAndRejectsInvalidKey() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("app-gemini-save-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SharedStore(directory: dir, migratesRetiredProvider: true)
        let credentials = InMemoryCredentials()
        let app = AppModel(
            store: store,
            saveCredential: credentials.save,
            removeCredential: credentials.remove,
            hasCredential: credentials.has
        )
        app.settings.selectedProvider = .gemini
        app.saveSettings()

        // Invalid key fails cleanly without configuring the credential.
        #expect(!app.saveGeminiKey("Bearer bad"))
        #expect(!app.geminiKeyConfigured)
        #expect(app.geminiKeyError != nil)

        // Valid Gemini key saves immediately and activates remote engine.
        #expect(app.saveGeminiKey("AIzaSyValidTestKey12345"))
        #expect(app.geminiKeyConfigured)
        #expect(app.geminiKeyError == nil)
        #expect(app.effectiveTranslationEngine.effectiveProvider == .gemini)
        #expect(!app.selectedCloudProviderMissingKey)
    }

    @Test func openAIKeySaveTakesEffectImmediatelyAndAllowsKeyboard() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("app-openai-save-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SharedStore(directory: dir, migratesRetiredProvider: true)
        let credentials = InMemoryCredentials()
        let app = AppModel(
            store: store,
            saveCredential: credentials.save,
            removeCredential: credentials.remove,
            hasCredential: credentials.has
        )
        app.settings.selectedProvider = .openAI
        app.saveSettings()

        #expect(app.saveOpenAIKey("sk-openai-valid-123456"))
        #expect(app.openAIKeyConfigured)
        #expect(app.effectiveTranslationEngine.effectiveProvider == .openAI)
        #expect(!app.selectedCloudProviderMissingKey)
        #expect(try store.settings().providerConfigurations[AIProviderID.openAI.rawValue]?.allowKeyboard == true)
    }

    @Test func keyboardExtensionEnabledDetectionChecksAppleKeyboards() throws {
        let suiteName = "transkey.kb.detect." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(!AppModel.detectKeyboardExtensionEnabled(bundleID: "com.sanj.transkey.keyboard", defaults: defaults))
        defaults.set(["en_US@hw=Automatic;sw=QWERTY"], forKey: "AppleKeyboards")
        #expect(!AppModel.detectKeyboardExtensionEnabled(bundleID: "com.sanj.transkey.keyboard", defaults: defaults))
        defaults.set(["en_US@hw=Automatic;sw=QWERTY", "com.sanj.transkey.keyboard"], forKey: "AppleKeyboards")
        #expect(AppModel.detectKeyboardExtensionEnabled(bundleID: "com.sanj.transkey.keyboard", defaults: defaults))
    }

    @Test func appModelConnectionTestCoversAllThreeEnginesAndResetsOnKeyChange() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("app-conn-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SharedStore(directory: dir.appendingPathComponent("shared"), migratesRetiredProvider: true)
        let cache = try ShortPhraseTranslationCache(fileURL: dir.appendingPathComponent("cache/short-phrase-cache.json"))
        let sampleKey = ShortPhraseCacheKey(provider: "gemini", modelID: "gemini-3.5-flash-lite", sourceCode: "zh-Hans", targetCode: "en", tone: "natural", sourceText: "谢谢")
        cache.insert(key: sampleKey, translatedText: "Thanks")

        @MainActor final class ProbeState {
            var keyboardEnabled = false
            var shouldFailNext = false
            var testedProviders: [AIProviderID] = []
        }
        let credentials = InMemoryCredentials()
        let probe = ProbeState()

        let app = AppModel(
            store: store,
            saveCredential: credentials.save,
            removeCredential: credentials.remove,
            hasCredential: credentials.has,
            phraseCache: cache,
            keyboardEnabledCheck: { probe.keyboardEnabled },
            connectionTester: { provider, _ in
                probe.testedProviders.append(provider)
                if probe.shouldFailNext {
                    throw APIProviderFailure.invalidCredential
                }
                return "OK:\(provider.rawValue)"
            }
        )

        // Keyboard status & phrase cache count reflect injected state and refresh
        #expect(!app.isKeyboardExtensionEnabled)
        #expect(app.phraseCacheEntryCount == 1)
        probe.keyboardEnabled = true
        app.refresh()
        #expect(app.isKeyboardExtensionEnabled)
        #expect(app.clearPhraseCache())
        #expect(app.phraseCacheEntryCount == 0)

        // 1. Apple local engine is always testable without API Key
        app.settings.selectedProvider = .appleLocal
        app.saveSettings()
        #expect(app.canTestSelectedEngineConnection)
        #expect(await app.testSelectedEngineConnection())
        #expect(app.activeConnectionTestState == .succeeded("OK:appleLocal"))

        // 2. Gemini without key cannot test and reports clear missing-key failure
        app.settings.selectedProvider = .gemini
        app.saveSettings()
        #expect(!app.canTestSelectedEngineConnection)
        #expect(!(await app.testSelectedEngineConnection()))
        if case .failed(let msg) = app.activeConnectionTestState {
            #expect(msg.contains("Gemini"))
        } else {
            Issue.record("Expected failed state when Gemini key is missing")
        }

        // Saving Gemini key resets previous failure state and enables connection test
        #expect(app.saveGeminiKey("AIzaSyValidTestKey98765"))
        #expect(app.activeConnectionTestState == .idle)
        #expect(app.canTestSelectedEngineConnection)
        #expect(await app.testSelectedEngineConnection())
        #expect(app.activeConnectionTestState == .succeeded("OK:gemini"))

        // Deleting Gemini key resets stale success state
        app.deleteGeminiKey()
        #expect(app.activeConnectionTestState == .idle)

        // 3. OpenAI connection test handles both failure and success cleanly
        app.settings.selectedProvider = .openAI
        app.saveSettings()
        #expect(app.saveOpenAIKey("sk-openai-test-999999"))
        probe.shouldFailNext = true
        #expect(!(await app.testSelectedEngineConnection()))
        if case .failed(let msg) = app.activeConnectionTestState {
            #expect(msg.contains("凭证无效"))
        } else {
            Issue.record("Expected failed state on invalid OpenAI credential")
        }
        probe.shouldFailNext = false
        #expect(await app.testSelectedEngineConnection())
        #expect(app.activeConnectionTestState == .succeeded("OK:openAI"))
        #expect(probe.testedProviders == [.appleLocal, .gemini, .openAI, .openAI])
    }
}

@MainActor @Suite(.serialized) struct KeyboardSendImmediateTranslationTests {
    @MainActor private final class HostProxy: NSObject, UITextDocumentProxy {
        var text = "你好"
        var cursor = 2
        var documentIdentifier = UUID()
        @objc var rawIdentifier = NSUUID()
        var returnKeyType: UIReturnKeyType = .default
        var hasText: Bool { !text.isEmpty }
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var documentContextBeforeInput: String? { (text as NSString).substring(to: cursor) }
        var documentContextAfterInput: String? { (text as NSString).substring(from: cursor) }
        func insertText(_ value: String) {
            text = (text as NSString).replacingCharacters(in: NSRange(location: cursor, length: 0), with: value)
            cursor += (value as NSString).length
        }
        func deleteBackward() {
            guard cursor > 0 else { return }
            let range = (text as NSString).rangeOfComposedCharacterSequence(at: cursor - 1)
            text = (text as NSString).replacingCharacters(in: range, with: "")
            cursor = range.location
        }
        func adjustTextPosition(byCharacterOffset offset: Int) {
            cursor = max(0, min((text as NSString).length, cursor + offset))
        }
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
        func unmarkText() {}
        static func installObjectiveCGetter() throws {
            let selector = #selector(getter: UITextDocumentProxy.documentIdentifier)
            let raw = try #require(class_getInstanceMethod(Self.self, #selector(getter: rawIdentifier)))
            class_replaceMethod(Self.self, selector, method_getImplementation(raw), method_getTypeEncoding(raw))
        }
    }

    @Test func keyboardSendTranslatesImmediatelyWithCloudProviderWithoutConsentCard() async throws {
        try HostProxy.installObjectiveCGetter()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-send-direct-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let draftStore = try KeyboardDraftStore(directory: dir)
        let sharedStore = try SharedStore(directory: dir.appendingPathComponent("shared"))
        try sharedStore.updateSettings {
            $0.selectedProvider = .gemini
        }

        let host = HostProxy()
        var requestCount = 0
        let coordinator = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { true },
            localStore: draftStore,
            readSendSettings: { try sharedStore.settings() },
            inlineTranslator: { request in
                requestCount += 1
                return try TranslationResult(requestID: request.id, text: "Hello", provider: "TEST_FIXTURE")
            }
        )
        coordinator.activate()
        host.text = ""
        host.cursor = 0
        coordinator.hostChanged()
        coordinator.type("你好")

        // First tap translates immediately with no consent interception.
        coordinator.translate()
        #expect(coordinator.effectiveSendEngine.effectiveProvider == .gemini)
        for _ in 0..<1_000 where requestCount == 0 { await Task.yield() }
        #expect(requestCount == 1)
    }

    @Test func keyboardSendFallsBackToAppleLocalWhenKeyMissing() async throws {
        try HostProxy.installObjectiveCGetter()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-fallback-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let draftStore = try KeyboardDraftStore(directory: dir)
        let sharedStore = try SharedStore(directory: dir.appendingPathComponent("shared"))
        try sharedStore.updateSettings {
            $0.selectedProvider = .gemini
        }

        let host = HostProxy()
        var requestCount = 0
        let coordinator = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { true },
            localStore: draftStore,
            readSendSettings: { try sharedStore.settings() },
            hasKeyboardCredential: { _ in false },
            inlineTranslator: { request in
                requestCount += 1
                return try TranslationResult(requestID: request.id, text: "Hello", provider: "Apple 本地翻译")
            }
        )
        coordinator.activate()
        host.text = ""
        host.cursor = 0
        coordinator.hostChanged()
        coordinator.type("你好")

        coordinator.translate()
        #expect(coordinator.effectiveSendEngine.isLocal && coordinator.effectiveSendEngine.fellBackToLocal)
        for _ in 0..<1_000 where requestCount == 0 { await Task.yield() }
        #expect(requestCount == 1)
    }

    @Test func sendSourceIsFixedToChineseWhileReceiveStaysAutomaticAndTargetChangesWork() async throws {
        try HostProxy.installObjectiveCGetter()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-fixed-zh-source-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let draftStore = try KeyboardDraftStore(directory: dir.appendingPathComponent("drafts"))
        let sharedDir = dir.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        // Seed legacy settings.json with "auto" source and Thai target
        let legacyData = Data(#"{"source":{"code":"auto","name":"自动识别"},"target":{"code":"th","name":"泰语"},"selectedProvider":"gemini"}"#.utf8)
        try legacyData.write(to: sharedDir.appendingPathComponent("settings.json"))
        let sharedStore = try SharedStore(directory: sharedDir)
        let migrated = try sharedStore.settings()
        #expect(migrated.source == .chinese)
        #expect(migrated.target == .thai)
        #expect(migrated.receiveSettings.source == .automatic)
        #expect(migrated.receiveSettings.target == .chinese)

        let host = HostProxy()
        var capturedRequest: TranslationRequest?
        let coordinator = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { true },
            localStore: draftStore,
            readSendSettings: { try sharedStore.settings() },
            inlineTranslator: { request in
                capturedRequest = request
                return try TranslationResult(requestID: request.id, text: "Hello", provider: "TEST_FIXTURE")
            }
        )
        coordinator.activate()
        #expect(coordinator.sourceLanguage == .chinese)
        #expect(coordinator.requestSettings.source == .chinese)
        #expect(coordinator.settings.target == .thai)
        #expect(coordinator.quickReceive.direction.source == .automatic)
        #expect(coordinator.quickReceive.direction.target == .chinese)

        // Selecting a new target updates target while source remains Chinese
        try sharedStore.updateSettings { try $0.chooseTarget(.japanese) }
        coordinator.refresh()
        #expect(coordinator.settings.target == .japanese)
        #expect(coordinator.sourceLanguage == .chinese)
        #expect(coordinator.requestSettings.source == .chinese)

        // Direct coordinator target selection without fullAccess also preserves fixed Chinese source
        let offlineCoordinator = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { false },
            localStore: draftStore
        )
        offlineCoordinator.selectLanguage(.korean)
        #expect(offlineCoordinator.settings.target == .korean)
        #expect(offlineCoordinator.sourceLanguage == .chinese)
        #expect(offlineCoordinator.requestSettings.source == .chinese)

        host.text = ""
        host.cursor = 0
        coordinator.hostChanged()
        coordinator.type("你好")
        coordinator.translate()
        for _ in 0..<1_000 where capturedRequest == nil { await Task.yield() }
        let request = try #require(capturedRequest)
        #expect(request.settings.source == .chinese)
        #expect(request.settings.target == .japanese)
    }

    @Test func pasteErrorNoticeNeverAppearsWithoutExplicitTapAndAutoClearsOnTimeoutOrInteraction() async throws {
        try HostProxy.installObjectiveCGetter()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-transient-paste-notice-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let draftStore = try KeyboardDraftStore(directory: dir.appendingPathComponent("drafts"))
        let host = HostProxy()
        var clipboardReads = 0
        let coordinator = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { true },
            localStore: draftStore,
            readClipboardForExplicitEntry: { clipboardReads += 1; return nil },
            pasteboardChangeCount: { 1 },
            transientNoticeDuration: .milliseconds(80)
        )

        // Activation, refresh, host changes, language panel, typing never read clipboard or show paste notice
        coordinator.activate()
        coordinator.refresh()
        coordinator.hostChanged()
        coordinator.languagePicker = true
        coordinator.languagePicker = false
        coordinator.type("！")
        #expect(clipboardReads == 0)
        #expect(!coordinator.notice.contains("没有可粘贴"))

        // Explicit paste tap with empty clipboard shows notice transiently, then auto-clears after timeout
        coordinator.pasteText()
        #expect(clipboardReads == 1)
        #expect(coordinator.notice == "没有可粘贴的文字，或未允许粘贴。")
        try await Task.sleep(for: .milliseconds(160))
        #expect(coordinator.notice.isEmpty)

        // Opening language panel clears paste notice immediately
        coordinator.pasteText()
        #expect(coordinator.notice == "没有可粘贴的文字，或未允许粘贴。")
        coordinator.languagePicker = true
        #expect(coordinator.notice.isEmpty)
        coordinator.languagePicker = false

        // Opening emoji panel (via clearTransientNotice) clears paste notice immediately
        coordinator.pasteText()
        #expect(coordinator.notice == "没有可粘贴的文字，或未允许粘贴。")
        coordinator.clearTransientNotice()
        #expect(coordinator.notice.isEmpty)

        // Switching to receive translation clears paste notice immediately
        coordinator.pasteText()
        #expect(coordinator.notice == "没有可粘贴的文字，或未允许粘贴。")
        coordinator.openQuickReceive()
        #expect(coordinator.notice.isEmpty)
        coordinator.selectSendToolbar()
        #expect(coordinator.notice.isEmpty)

        // Pressing any key clears paste notice immediately
        coordinator.pasteText()
        #expect(coordinator.notice == "没有可粘贴的文字，或未允许粘贴。")
        coordinator.toggleLetterShift()
        #expect(coordinator.notice.isEmpty)

        coordinator.pasteText()
        #expect(coordinator.notice == "没有可粘贴的文字，或未允许粘贴。")
        coordinator.showLayout("numbers")
        #expect(coordinator.notice.isEmpty)
        coordinator.showLayout("letters")

        // Deactivating clears paste notice immediately
        coordinator.pasteText()
        #expect(coordinator.notice == "没有可粘贴的文字，或未允许粘贴。")
        coordinator.deactivate()
        #expect(coordinator.notice.isEmpty)

        // Non-paste notices are preserved when clearTransientNotice is called
        coordinator.activate()
        coordinator.notice = "草稿无法安全保存；原文字仍保留。"
        coordinator.clearTransientNotice()
        #expect(coordinator.notice == "草稿无法安全保存；原文字仍保留。")
    }
}
#endif

#if !SWIFT_PACKAGE && canImport(UIKit) && targetEnvironment(simulator)
import SwiftUI

@MainActor @Suite(.serialized) struct KeyboardInterfaceManagementPanelTests {
    @MainActor private final class HostProxy: NSObject, UITextDocumentProxy {
        let documentIdentifier = UUID()
        var hasText: Bool { true }
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var documentContextBeforeInput: String? { "Hello" }
        var documentContextAfterInput: String? { nil }
        func insertText(_ text: String) {}
        func deleteBackward() {}
        func adjustTextPosition(byCharacterOffset offset: Int) {}
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
        func unmarkText() {}
    }

    @Test func toolbarPasteAndEmojiButtonsRespectSettingsVisibility() async throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-ui-visibility-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let localStore = try KeyboardDraftStore(directory: dir.appendingPathComponent("drafts"))
        let sharedStore = try SharedStore(directory: dir.appendingPathComponent("shared"))

        let hostProxy = HostProxy()
        let model = StandaloneKeyboardCoordinator(
            proxy: { hostProxy },
            fullAccess: { true },
            localStore: localStore,
            dictionaryURL: dictionary,
            readSendSettings: { try sharedStore.settings() }
        )
        model.activate()
        model.enterHostEditing()
        model.refresh()

        final class FrameProbe { var frames: [String: CGRect] = [:] }
        let probe = FrameProbe()
        let size = CGSize(width: 390, height: 308)
        let panel = StandaloneKeyboardPanel(model: model)
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: KeyboardTestKeyFrames.coordinateSpace)
            .onPreferenceChange(KeyboardTestKeyFrames.self) { frames in
                Task { @MainActor in probe.frames = frames }
            }
            .environment(\.colorScheme, .light)
        let canvas = try await makeHostingCanvas(panel.ignoresSafeArea(), size: size)
        defer { canvas.close() }

        func waitForFrames(_ predicate: @escaping ([String: CGRect]) -> Bool) async throws -> [String: CGRect] {
            for _ in 0..<40 {
                canvas.canvas.setNeedsLayout()
                canvas.canvas.layoutIfNeeded()
                canvas.hostView.layoutIfNeeded()
                if predicate(probe.frames) { return probe.frames }
                try await Task.sleep(for: .milliseconds(50))
            }
            return probe.frames
        }

        // Default: both paste and emoji buttons visible
        let allVisible = try await waitForFrames { $0["draft.paste"] != nil && $0["draft.emojiToolbar"] != nil }
        let translateWithPaste = try #require(allVisible["draft.translate"])
        let receiveWithPaste = try #require(allVisible["quickReceive.open"])
        let pasteFrame = try #require(allVisible["draft.paste"])
        let emojiFrame = try #require(allVisible["draft.emojiToolbar"])
        let expandFrame = try #require(allVisible["draft.expandCandidates"])
        #expect(pasteFrame.width > 0 && emojiFrame.width > 0 && expandFrame.width > 0)
        #expect(pasteFrame.minX >= receiveWithPaste.maxX - 1)
        #expect(emojiFrame.maxX <= expandFrame.minX + 1)

        // Hide paste button only: toolbar tabs expand naturally while emoji & chevron remain
        try sharedStore.updateSettings {
            $0.showToolbarPasteButton = false
            $0.showEmojiButton = true
        }
        model.refresh()
        let noPaste = try await waitForFrames { $0["draft.paste"] == nil && $0["draft.emojiToolbar"] != nil }
        #expect(noPaste["draft.paste"] == nil)
        let translateWithoutPaste = try #require(noPaste["draft.translate"])
        let receiveWithoutPaste = try #require(noPaste["quickReceive.open"])
        #expect(translateWithoutPaste.width > translateWithPaste.width)
        #expect(receiveWithoutPaste.width > receiveWithPaste.width)
        #expect(noPaste["draft.emojiToolbar"] != nil)
        #expect(noPaste["draft.expandCandidates"] != nil)

        // Hide emoji button only: paste returns, emoji disappears, chevron stays flush-right
        try sharedStore.updateSettings {
            $0.showToolbarPasteButton = true
            $0.showEmojiButton = false
        }
        model.refresh()
        let noEmoji = try await waitForFrames { $0["draft.paste"] != nil && $0["draft.emojiToolbar"] == nil }
        #expect(noEmoji["draft.paste"] != nil)
        #expect(noEmoji["draft.emojiToolbar"] == nil)
        let expandWithoutEmoji = try #require(noEmoji["draft.expandCandidates"])
        #expect(abs(expandWithoutEmoji.maxX - expandFrame.maxX) < 1.0)

        // Hide both buttons: neither appears, toolbar tabs & chevron remain intact
        try sharedStore.updateSettings {
            $0.showToolbarPasteButton = false
            $0.showEmojiButton = false
        }
        model.refresh()
        let hideBoth = try await waitForFrames { $0["draft.paste"] == nil && $0["draft.emojiToolbar"] == nil }
        #expect(hideBoth["draft.paste"] == nil)
        #expect(hideBoth["draft.emojiToolbar"] == nil)
        #expect(hideBoth["draft.translate"] != nil)
        #expect(hideBoth["quickReceive.open"] != nil)
        let expandHideBoth = try #require(hideBoth["draft.expandCandidates"])
        #expect(abs(expandHideBoth.maxX - expandFrame.maxX) < 1.0)
    }

    @Test func quickReceiveRefineButtonHidesUnlessGeminiIsActiveWithKey() async throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-quick-receive-refine-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let localStore = try KeyboardDraftStore(directory: dir.appendingPathComponent("drafts"))

        var receiveSettings = TranslationSettings()
        receiveSettings.keyboardDirectTranslation = true
        receiveSettings.selectedProvider = .appleLocal
        var configuredKeys: Set<AIProviderID> = []

        let quickReceive = RecentReplyCoordinator(
            settings: { receiveSettings },
            fullAccess: { true },
            hasCredential: { configuredKeys.contains($0) },
            translate: { request in
                try TranslationResult(requestID: request.id, text: "你好", provider: "TEST_FIXTURE")
            }
        )
        let hostProxy = HostProxy()
        let model = StandaloneKeyboardCoordinator(
            proxy: { hostProxy },
            fullAccess: { true },
            localStore: localStore,
            dictionaryURL: dictionary,
            quickReceiveCoordinator: quickReceive
        )
        model.activate()
        model.enterHostEditing()
        model.openQuickReceive()

        final class FrameProbe { var frames: [String: CGRect] = [:] }
        let probe = FrameProbe()
        let size = CGSize(width: 390, height: 308)
        let panel = StandaloneKeyboardPanel(model: model)
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: KeyboardTestKeyFrames.coordinateSpace)
            .onPreferenceChange(KeyboardTestKeyFrames.self) { frames in
                Task { @MainActor in probe.frames = frames }
            }
            .environment(\.colorScheme, .light)
        let canvas = try await makeHostingCanvas(panel.ignoresSafeArea(), size: size)
        defer { canvas.close() }

        func waitForFrames(_ predicate: @escaping ([String: CGRect]) -> Bool) async throws -> [String: CGRect] {
            for _ in 0..<40 {
                canvas.canvas.setNeedsLayout()
                canvas.canvas.layoutIfNeeded()
                canvas.hostView.layoutIfNeeded()
                if predicate(probe.frames) { return probe.frames }
                try await Task.sleep(for: .milliseconds(50))
            }
            return probe.frames
        }

        // 1. Apple Local: refine button must be hidden.
        let appleFrames = try await waitForFrames { $0["quickReceive.open"] != nil && $0["quickReceive.refine"] == nil }
        #expect(appleFrames["quickReceive.refine"] == nil)

        // 2. OpenAI (even with OpenAI + Gemini keys): refine button must stay hidden.
        receiveSettings.selectedProvider = .openAI
        configuredKeys = [.openAI, .gemini]
        quickReceive.reload()
        let openAIFrames = try await waitForFrames { $0["quickReceive.refine"] == nil }
        #expect(openAIFrames["quickReceive.refine"] == nil)

        // 3. Gemini selected WITHOUT Gemini key: refine button must stay hidden.
        receiveSettings.selectedProvider = .gemini
        configuredKeys = []
        quickReceive.reload()
        let geminiNoKeyFrames = try await waitForFrames { $0["quickReceive.refine"] == nil }
        #expect(geminiNoKeyFrames["quickReceive.refine"] == nil)
        #expect(!quickReceive.showsGeminiRefine)

        // 4. Gemini selected WITH Gemini key: refine button appears.
        configuredKeys = [.gemini]
        quickReceive.reload()
        let geminiWithKeyFrames = try await waitForFrames { $0["quickReceive.refine"] != nil }
        let refineFrame = try #require(geminiWithKeyFrames["quickReceive.refine"])
        #expect(refineFrame.width > 0 && refineFrame.height > 0)
        #expect(quickReceive.showsGeminiRefine)

        // 5. Removing Gemini key hides the refine button again.
        configuredKeys = []
        quickReceive.reload()
        let geminiKeyRemovedFrames = try await waitForFrames { $0["quickReceive.refine"] == nil }
        #expect(geminiKeyRemovedFrames["quickReceive.refine"] == nil)
    }

    private struct Canvas { let canvas: UIView; let hostView: UIView; let close: () -> Void }
    private func makeHostingCanvas<V: View>(_ content: V, size: CGSize) async throws -> Canvas {
        func scene() -> UIWindowScene? {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        }
        var available = scene()
        for _ in 0..<50 where available == nil { try await Task.sleep(for: .milliseconds(100)); available = scene() }
        let active = try #require(available)
        let prior = active.windows.first { $0.isKeyWindow }
        let container = UIViewController(), host = UIHostingController(rootView: content)
        let window = UIWindow(windowScene: active)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = container
        window.windowLevel = .alert + 1
        let canvas = UIView(frame: CGRect(origin: .zero, size: size))
        canvas.backgroundColor = .systemBackground
        container.view.addSubview(canvas)
        container.addChild(host)
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.autoresizingMask = []
        canvas.addSubview(host.view)
        host.didMove(toParent: container)
        window.makeKeyAndVisible()
        canvas.layoutIfNeeded()
        host.view.layoutIfNeeded()
        return .init(canvas: canvas, hostView: host.view, close: {
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            window.isHidden = true
            window.rootViewController = nil
            prior?.makeKey()
        })
    }
}
#endif
