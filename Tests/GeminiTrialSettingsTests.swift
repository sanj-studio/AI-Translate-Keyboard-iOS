import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct FixedCloudSettingsTests {
    @Test func olderCloudSettingsUseFixedModelsAndPreserveGrants() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try SharedStore(directory: path, migratesRetiredProvider: true)
        let old = #"""
        {"selectedProvider":"openAI","geminiConnection":"firebase",
         "providerConfigurations":{"openAI":{"modelID":"gpt-6.1-terra","allowKeyboard":true,"reasoningEfforts":["low"]},
         "gemini":{"modelID":"another-gemini","allowKeyboard":true}},
         "tone":"formal","receiveTone":"polite","pasteOnEnteringReceiveMode":true}
        """#
        try Data(old.utf8).write(to: path.appendingPathComponent("settings.json"))
        let settings = try store.settings()
        #expect(settings.selectedProvider == .openAI)
        #expect(settings.providerConfiguration.modelID == "gpt-6-luna" && settings.allowsSelectedProviderOnKeyboard)
        #expect(settings.tone == .formal && settings.receiveTone == .polite && settings.pasteOnEnteringReceiveMode)
        #expect(settings.providerConfigurations["gemini"]?.allowKeyboard == true)
        try store.updateSettings { $0.selectedProvider = .gemini }
        let reopened = try store.settings()
        #expect(reopened.selectedProvider == .gemini && reopened.receiveSettings.selectedProvider == .gemini)
        #expect(reopened.providerConfiguration.modelID == "gemini-3.5-flash-lite")
        #expect(reopened.providerConfigurations["openAI"]?.allowKeyboard == true)
        try store.updateSettings { $0.selectedProvider = .appleLocal }
        #expect(try store.settings().selectedProvider == .appleLocal)
    }

    @Test func legacyAllowKeyboardFalseNeverBlocksCloudProvidersOnKeyboard() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try SharedStore(directory: path, migratesRetiredProvider: true)
        let legacyDisabled = #"""
        {"selectedProvider":"openAI",
         "providerConfigurations":{"openAI":{"modelID":"gpt-6-luna","allowKeyboard":false},
         "gemini":{"modelID":"gemini-3.5-flash-lite","allowKeyboard":false}}}
        """#
        try Data(legacyDisabled.utf8).write(to: path.appendingPathComponent("settings.json"))
        let openAISettings = try store.settings()
        #expect(openAISettings.selectedProvider == .openAI)
        #expect(openAISettings.providerConfigurations["openAI"]?.allowKeyboard == false)
        #expect(openAISettings.allowsSelectedProviderOnKeyboard)

        let geminiSettings = try store.updateSettings { $0.selectedProvider = .gemini }
        #expect(geminiSettings.allowsSelectedProviderOnKeyboard)

        // Fresh configurations and JSON without allowKeyboard default allowKeyboard to true.
        #expect(APIProviderConfiguration().allowKeyboard)
        let omitted = try JSONDecoder().decode(APIProviderConfiguration.self, from: Data(#"{"modelID":"gpt-6-luna"}"#.utf8))
        #expect(omitted.allowKeyboard)
    }

    @Test func retiredSelectionsMigrateWithoutOverwritingOtherSettings() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try SharedStore(directory: path, migratesRetiredProvider: true)
        var retired = TranslationSettings()
        retired.selectedProvider = .chatGPT
        try store.saveSettings(retired)
        let settings = try store.settings()
        #expect(settings.selectedProvider == .appleLocal && settings.target == .thai && settings.tone == .natural)
    }
}

#if os(iOS) && !SWIFT_PACKAGE
@MainActor struct UnconfiguredCloudStartupTests {
    @Test func cleanSourceDoesNotAssumeCloudCredentials() {
        let app = AppModel()
        // Developer-configured local builds can have one or both credentials.
        for provider in [AIProviderID.gemini, .openAI] {
            guard !APIProviderCredentials.hasCredential(provider: provider) else { continue }
            #expect(!APIProviderCredentials.hasCredential(provider: provider, keyboardOnly: true))
        }
        #expect(!app.translationWorking)
    }
}
#endif
