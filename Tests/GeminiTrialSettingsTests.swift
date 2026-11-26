import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct GeminiTrialSettingsTests {
    @Test func configuredTrialDefaultsToGeminiOnceWithoutOverwritingUserSettings() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let previous = try SharedStore(directory: path)
        try previous.updateSettings {
            $0.target = .english
            $0.keyboardDirectTranslation = true
            $0.pasteOnEnteringReceiveMode = true
        }
        let configured = try SharedStore(directory: path, prefersFirebaseGemini: true)
        let first = try configured.settings()
        #expect(first.selectedProvider == .gemini)
        #expect(first.target == .english)
        #expect(first.keyboardDirectTranslation)
        #expect(first.pasteOnEnteringReceiveMode)
        try configured.updateSettings { $0.selectedProvider = .chatGPT }
        let reopened = try SharedStore(directory: path, prefersFirebaseGemini: true)
        let changed = try reopened.settings()
        #expect(changed.selectedProvider == .chatGPT)
        #expect(changed.receiveSettings.selectedProvider == .chatGPT)
        try configured.updateSettings { $0.selectedProvider = .gemini }
        let gemini = try reopened.settings()
        #expect(gemini.selectedProvider == .gemini && gemini.receiveSettings.selectedProvider == .gemini)
    }

    @Test func onlyChatGPTRequiresItsSeparateKeyboardGrant() {
        var settings = TranslationSettings()
        #expect(!settings.allowsSelectedProviderOnKeyboard)
        settings.selectedProvider = .gemini
        #expect(settings.allowsSelectedProviderOnKeyboard)
        settings.selectedProvider = .grok
        #expect(!settings.allowsSelectedProviderOnKeyboard)
    }
}

#if os(iOS) && !SWIFT_PACKAGE
@MainActor struct UnconfiguredCloudStartupTests {
    @Test func cleanSourceDoesNotAssumeFirebaseOrOpenAICredentials() throws {
        let app = AppModel()
        // This is a clean-checkout test. Developer-configured local builds
        // intentionally do not share its no-credential assumptions.
        guard Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") == nil,
              !APIProviderCredentials.hasCredential(provider: .openAI) else { return }
        #expect(!FirebaseGeminiTranslationProvider.isConfigured)
        #expect(!app.openAIKeyConfigured)
        #expect(!APIProviderCredentials.hasCredential(provider: .openAI, keyboardOnly: true))
        #expect(!app.translationWorking)
    }
}
#endif
