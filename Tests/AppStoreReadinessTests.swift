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
}

#if !SWIFT_PACKAGE && canImport(UIKit)
import UIKit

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
}
#endif
