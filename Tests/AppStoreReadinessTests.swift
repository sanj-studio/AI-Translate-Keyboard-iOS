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

    @Test func cleanInstallDefaultsToAppleLocalAndUnacceptedThirdPartyConsent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("transkey-clean-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SharedStore(directory: dir, migratesRetiredProvider: true)
        let fresh = try store.settings()
        #expect(fresh.selectedProvider == .appleLocal)
        #expect(fresh.allowsSelectedProviderOnKeyboard)
        #expect(!fresh.hasAcceptedThirdPartyAIConsent)
        #expect(!fresh.needsThirdPartyAIConsent)
        #expect(fresh.showToolbarPasteButton)
        #expect(fresh.showEmojiButton)
    }

    @Test func legacySettingsJSONDefaultsToolbarButtonsToVisibleAndRoundTripsToggles() throws {
        // Legacy settings.json without showToolbarPasteButton / showEmojiButton must default both to true.
        let legacyJSON = Data(#"{"selectedProvider":"gemini","target":{"code":"ja","name":"日语"},"hasAcceptedThirdPartyAIConsent":true}"#.utf8)
        let decoded = try JSONDecoder().decode(TranslationSettings.self, from: legacyJSON)
        #expect(decoded.showToolbarPasteButton)
        #expect(decoded.showEmojiButton)
        #expect(decoded.target == .japanese)
        #expect(decoded.hasAcceptedThirdPartyAIConsent)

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
        #expect(reloaded2.target == .japanese && reloaded2.hasAcceptedThirdPartyAIConsent)

        let restorePasteOnly = try store.updateSettings { $0.showToolbarPasteButton = true }
        #expect(restorePasteOnly.showToolbarPasteButton && !restorePasteOnly.showEmojiButton)
        let reloaded3 = try SharedStore(directory: dir, migratesRetiredProvider: true).settings()
        #expect(reloaded3.showToolbarPasteButton && !reloaded3.showEmojiButton)
    }

    @Test func effectiveEngineDynamicReceiveFooterAndConsentConsistency() {
        let apple = EffectiveTranslationEngine(selectedProvider: .appleLocal, hasCredential: false)
        #expect(apple.isLocal && !apple.fellBackToLocal)
        #expect(!apple.needsThirdPartyAIConsent(hasAcceptedConsent: false))
        #expect(apple.appReceiveFooterText.contains("Apple"))
        #expect(apple.appReceiveFooterText.contains("不上传第三方云端"))
        #expect(apple.keyboardReceiveFooterText.contains("Apple"))
        #expect(apple.keyboardReceiveFooterText.contains("不上传第三方云端"))

        // Cloud provider without key falls back to Apple local: no third-party consent, local footer.
        for cloud in [AIProviderID.gemini, .openAI] {
            let fallback = EffectiveTranslationEngine(selectedProvider: cloud, hasCredential: false)
            #expect(fallback.isLocal && fallback.fellBackToLocal)
            #expect(!fallback.needsThirdPartyAIConsent(hasAcceptedConsent: false))
            #expect(fallback.appReceiveFooterText.contains("Apple"))
            #expect(!fallback.appReceiveFooterText.contains(cloud.displayName))
            #expect(fallback.keyboardReceiveFooterText.contains("Apple"))
            #expect(!fallback.keyboardReceiveFooterText.contains(cloud.displayName))

            // Cloud provider WITH key uses remote provider: requires consent until accepted, dynamic provider name in footer.
            let active = EffectiveTranslationEngine(selectedProvider: cloud, hasCredential: true)
            #expect(!active.isLocal && !active.fellBackToLocal)
            #expect(active.effectiveProvider == cloud)
            #expect(active.needsThirdPartyAIConsent(hasAcceptedConsent: false))
            #expect(!active.needsThirdPartyAIConsent(hasAcceptedConsent: true))
            #expect(active.appReceiveFooterText.contains(cloud.displayName))
            #expect(active.appReceiveFooterText.contains("不写入聊天框"))
            #expect(active.keyboardReceiveFooterText.contains(cloud.displayName))
            #expect(active.keyboardReceiveFooterText.contains("不写入聊天框"))
        }
    }

    @Test @MainActor func receiveCoordinatorSkipsConsentAndShowsLocalFooterWhenKeyMissing() async throws {
        @MainActor final class Spy {
            var settings = TranslationSettings()
            var hasKey = false
            var promptedProvider: AIProviderID?
            var sentCount = 0
            func record(_ request: TranslationRequest) throws -> TranslationResult {
                sentCount += 1
                return try TranslationResult(requestID: request.id, text: "你好", provider: "TEST_FIXTURE")
            }
        }
        let spy = Spy()
        spy.settings.selectedProvider = .gemini
        spy.settings.hasAcceptedThirdPartyAIConsent = false

        let receiver = RecentReplyCoordinator(
            settings: { spy.settings },
            fullAccess: { true },
            now: { Date() },
            hasCredential: { _ in spy.hasKey },
            translate: { request in try await spy.record(request) }
        )
        receiver.onRequireThirdPartyConsent = { provider, _ in
            spy.promptedProvider = provider
        }
        receiver.activate()
        #expect(receiver.effectiveEngine.isLocal)
        #expect(receiver.effectiveEngine.fellBackToLocal)
        #expect(receiver.effectiveEngine.keyboardReceiveFooterText.contains("Apple"))

        let token = try #require(receiver.beginPaste())
        receiver.acceptPaste(text: "Hello", token: token)
        receiver.translate()
        for _ in 0..<1_000 where spy.sentCount == 0 { await Task.yield() }
        #expect(spy.promptedProvider == nil)
        #expect(spy.sentCount == 1)

        // Once key becomes available, effective engine switches to Gemini and consent is enforced.
        spy.hasKey = true
        receiver.reload()
        #expect(receiver.effectiveEngine.effectiveProvider == .gemini)
        #expect(receiver.effectiveEngine.keyboardReceiveFooterText.contains("Gemini"))
        let token2 = try #require(receiver.beginPaste())
        receiver.acceptPaste(text: "World", token: token2)
        receiver.translate()
        #expect(spy.promptedProvider == .gemini)
        #expect(spy.sentCount == 1)
    }

    @Test func thirdPartyConsentStateRoundTripsAndGatesRemoteProvidersOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("transkey-consent-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SharedStore(directory: dir, migratesRetiredProvider: true)

        var settings = try store.settings()
        #expect(!AIProviderID.appleLocal.requiresThirdPartyAIConsent)
        #expect(AIProviderID.gemini.requiresThirdPartyAIConsent)
        #expect(AIProviderID.openAI.requiresThirdPartyAIConsent)

        settings.selectedProvider = .gemini
        #expect(settings.needsThirdPartyAIConsent)
        settings.selectedProvider = .openAI
        #expect(settings.needsThirdPartyAIConsent)

        let updated = try store.updateSettings {
            $0.selectedProvider = .gemini
            $0.hasAcceptedThirdPartyAIConsent = true
        }
        #expect(updated.hasAcceptedThirdPartyAIConsent)
        #expect(!updated.needsThirdPartyAIConsent)

        let reloaded = try store.settings()
        #expect(reloaded.hasAcceptedThirdPartyAIConsent)
        #expect(!reloaded.needsThirdPartyAIConsent)

        // Legacy settings JSON without the new field decodes with consent = false.
        let legacyJSON = Data(#"{"selectedProvider":"gemini","target":{"code":"en","name":"英语"}}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(TranslationSettings.self, from: legacyJSON)
        #expect(decodedLegacy.selectedProvider == .gemini)
        #expect(!decodedLegacy.hasAcceptedThirdPartyAIConsent)
        #expect(decodedLegacy.needsThirdPartyAIConsent)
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

    @Test @MainActor func receiveCoordinatorBlocksRemoteTranslateAndRefineUntilConsentAccepted() async throws {
        @MainActor final class Spy {
            var settings = TranslationSettings()
            var sentRequests: [TranslationRequest] = []
            var promptedProvider: AIProviderID?
            var resumeAction: (@MainActor () -> Void)?
            func record(_ request: TranslationRequest) throws -> TranslationResult {
                sentRequests.append(request)
                return try TranslationResult(requestID: request.id, text: "你好", provider: "TEST_FIXTURE")
            }
        }
        let spy = Spy()
        spy.settings.selectedProvider = .gemini
        spy.settings.hasAcceptedThirdPartyAIConsent = false

        let receiver = RecentReplyCoordinator(
            settings: { spy.settings },
            fullAccess: { true },
            now: { Date() },
            translate: { request in try await spy.record(request) }
        )
        receiver.onRequireThirdPartyConsent = { provider, resume in
            spy.promptedProvider = provider
            spy.resumeAction = resume
        }
        receiver.activate()
        let token = try #require(receiver.beginPaste())
        receiver.acceptPaste(text: "Hello", token: token)

        // First translate attempt must pause for consent and send zero requests.
        receiver.translate()
        #expect(spy.promptedProvider == .gemini)
        #expect(spy.sentRequests.isEmpty)
        #expect(!receiver.working)
        #expect(receiver.sourceText == "Hello")

        // After user accepts consent, resuming sends the request cleanly.
        spy.settings.hasAcceptedThirdPartyAIConsent = true
        spy.resumeAction?()
        for _ in 0..<1_000 where receiver.translatedText.isEmpty { await Task.yield() }
        #expect(spy.sentRequests.count == 1)
        #expect(receiver.translatedText == "你好")

        // Revoking consent also gates Gemini refinement before sending.
        spy.settings.hasAcceptedThirdPartyAIConsent = false
        spy.promptedProvider = nil
        spy.resumeAction = nil
        receiver.refineWithGemini()
        #expect(spy.promptedProvider == .gemini)
        #expect(spy.sentRequests.count == 1)
        #expect(!receiver.refining)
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
        spy.settings.hasAcceptedThirdPartyAIConsent = true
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

    @Test func firstTimeAPIKeySaveConsentPolicyGatesRemoteProvidersOnce() {
        #expect(ThirdPartyAIConsentNotice.saveConfirmTitle == "同意并保存")
        #expect(!ThirdPartyAIConsentNotice.needsConsentBeforeSavingKey(for: .appleLocal, hasAcceptedConsent: false))
        #expect(!ThirdPartyAIConsentNotice.needsConsentBeforeSavingKey(for: .appleLocal, hasAcceptedConsent: true))
        for cloud in [AIProviderID.gemini, .openAI] {
            #expect(ThirdPartyAIConsentNotice.needsConsentBeforeSavingKey(for: cloud, hasAcceptedConsent: false))
            #expect(!ThirdPartyAIConsentNotice.needsConsentBeforeSavingKey(for: cloud, hasAcceptedConsent: true))
            #expect(ThirdPartyAIConsentNotice.message(for: cloud).contains(cloud.displayName))
        }
    }
}

#if !SWIFT_PACKAGE && canImport(UIKit)
import UIKit

@MainActor @Suite(.serialized) struct FirstTimeAPIKeyConsentAppModelTests {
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

    @Test func firstTimeGeminiKeySaveRequiresConsentOnceThenNeverPromptsAgain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("app-gemini-consent-" + UUID().uuidString)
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

        // Invalid key must not prompt for consent or flip acceptance.
        #expect(!app.shouldPromptThirdPartyAIConsentBeforeSavingKey("Bearer bad", for: .gemini))
        #expect(!app.saveGeminiKey("Bearer bad"))
        #expect(!app.settings.hasAcceptedThirdPartyAIConsent)
        #expect(!app.geminiKeyConfigured)

        // First valid Gemini key save requires one-time consent.
        #expect(app.shouldPromptThirdPartyAIConsentBeforeSavingKey("AIzaSyValidTestKey12345", for: .gemini))
        #expect(app.saveGeminiKey("AIzaSyValidTestKey12345", acceptingThirdPartyAIConsent: true))
        #expect(app.geminiKeyConfigured)
        #expect(app.settings.hasAcceptedThirdPartyAIConsent)
        #expect(try store.settings().hasAcceptedThirdPartyAIConsent)
        #expect(!app.needsThirdPartyAIConsent)

        // Subsequent saves for Gemini or OpenAI never prompt again.
        #expect(!app.shouldPromptThirdPartyAIConsentBeforeSavingKey("AIzaSySecondKey67890", for: .gemini))
        #expect(!app.shouldPromptThirdPartyAIConsentBeforeSavingKey("sk-openai-valid-123456", for: .openAI))
        #expect(!app.needsThirdPartyAIConsent(for: .openAI))
    }

    @Test func firstTimeOpenAIKeySaveRequiresConsentOnceAndLegacyMigrationStillGates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("app-openai-consent-" + UUID().uuidString)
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

        #expect(app.shouldPromptThirdPartyAIConsentBeforeSavingKey("sk-openai-valid-123456", for: .openAI))
        #expect(app.saveOpenAIKey("sk-openai-valid-123456", acceptingThirdPartyAIConsent: true))
        #expect(app.openAIKeyConfigured)
        #expect(app.settings.hasAcceptedThirdPartyAIConsent)
        #expect(try store.settings().hasAcceptedThirdPartyAIConsent)
        #expect(!app.needsThirdPartyAIConsent)
        #expect(!app.needsThirdPartyAIConsent(for: .openAI))
        #expect(!app.shouldPromptThirdPartyAIConsentBeforeSavingKey("AIzaSyValidTestKey12345", for: .gemini))

        // Legacy migration: existing key in keychain with hasAcceptedThirdPartyAIConsent == false
        // still requires one-time consent on remote AI trigger, then remembers permanently.
        let legacyDir = FileManager.default.temporaryDirectory.appendingPathComponent("app-legacy-consent-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: legacyDir) }
        let legacyStore = try SharedStore(directory: legacyDir, migratesRetiredProvider: true)
        try legacyStore.updateSettings {
            $0.selectedProvider = .openAI
            $0.hasAcceptedThirdPartyAIConsent = false
        }
        let legacyCreds = InMemoryCredentials()
        legacyCreds.stored[.openAI] = "sk-legacy-12345678"
        let legacyApp = AppModel(
            store: legacyStore,
            saveCredential: legacyCreds.save,
            removeCredential: legacyCreds.remove,
            hasCredential: legacyCreds.has
        )
        #expect(legacyApp.openAIKeyConfigured)
        #expect(legacyApp.needsThirdPartyAIConsent)
        #expect(legacyApp.needsThirdPartyAIConsent(for: .openAI))
        legacyApp.acceptThirdPartyAIConsent()
        #expect(!legacyApp.needsThirdPartyAIConsent)
        #expect(!legacyApp.needsThirdPartyAIConsent(for: .openAI))
        #expect(try legacyStore.settings().hasAcceptedThirdPartyAIConsent)
    }
}

@MainActor @Suite(.serialized) struct KeyboardInlineConsentTests {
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

    @Test func keyboardSendShowsInlineConsentCardAndResumesOnlyAfterAccept() async throws {
        try HostProxy.installObjectiveCGetter()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-consent-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let draftStore = try KeyboardDraftStore(directory: dir)
        let sharedStore = try SharedStore(directory: dir.appendingPathComponent("shared"))
        try sharedStore.updateSettings {
            $0.selectedProvider = .gemini
            $0.hasAcceptedThirdPartyAIConsent = false
        }

        let host = HostProxy()
        var requestCount = 0
        let coordinator = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { true },
            localStore: draftStore,
            readSendSettings: { try sharedStore.settings() },
            persistThirdPartyConsent: {
                _ = try sharedStore.updateSettings { $0.hasAcceptedThirdPartyAIConsent = true }
            },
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

        // First tap triggers inline consent card without issuing any remote request.
        coordinator.translate()
        #expect(coordinator.pendingThirdPartyConsent?.provider == .gemini)
        #expect(requestCount == 0)
        #expect(host.text == "你好")

        // Declining dismisses the card and preserves the original text.
        coordinator.declineThirdPartyAIConsent()
        #expect(coordinator.pendingThirdPartyConsent == nil)
        #expect(requestCount == 0)
        #expect(host.text == "你好")
        #expect(try !sharedStore.settings().hasAcceptedThirdPartyAIConsent)

        // Accepting persists consent and immediately runs the translation.
        coordinator.translate()
        #expect(coordinator.pendingThirdPartyConsent?.provider == .gemini)
        coordinator.acceptThirdPartyAIConsent()
        #expect(coordinator.pendingThirdPartyConsent == nil)
        #expect(try sharedStore.settings().hasAcceptedThirdPartyAIConsent)
        for _ in 0..<1_000 where requestCount == 0 { await Task.yield() }
        #expect(requestCount == 1)
    }

    @Test func keyboardSendSkipsInlineConsentWhenCloudProviderFallsBackWithoutKey() async throws {
        try HostProxy.installObjectiveCGetter()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kb-fallback-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let draftStore = try KeyboardDraftStore(directory: dir)
        let sharedStore = try SharedStore(directory: dir.appendingPathComponent("shared"))
        try sharedStore.updateSettings {
            $0.selectedProvider = .gemini
            $0.hasAcceptedThirdPartyAIConsent = false
        }

        let host = HostProxy()
        var requestCount = 0
        let coordinator = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { true },
            localStore: draftStore,
            readSendSettings: { try sharedStore.settings() },
            persistThirdPartyConsent: {
                _ = try sharedStore.updateSettings { $0.hasAcceptedThirdPartyAIConsent = true }
            },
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
        #expect(coordinator.pendingThirdPartyConsent == nil)
        for _ in 0..<1_000 where requestCount == 0 { await Task.yield() }
        #expect(requestCount == 1)
        #expect(try !sharedStore.settings().hasAcceptedThirdPartyAIConsent)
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
