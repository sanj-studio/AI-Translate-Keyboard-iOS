import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// Settings and request contracts only; no keyboard touch, clipboard or model.
struct V083LanguageSettingsTests {
    @Test func freshSettingsUseAutomaticSourceWithoutChangingDefaultTarget() {
        let settings = TranslationSettings()
        #expect(settings.source == .automatic)
        #expect(settings.target == .thai)
        #expect(settings.receiveTarget == .chinese)
        #expect(!settings.keyboardDirectTranslation)
    }

    @Test func missingSourceMigratesToAutomaticWithoutReplacingStoredTargets() throws {
        let saved = Data(#"{"target":{"code":"ja","name":"日语"},"receiveTarget":{"code":"en","name":"英语"},"tone":"polite"}"#.utf8)
        let settings = try JSONDecoder().decode(TranslationSettings.self, from: saved)
        #expect(settings.source == .automatic)
        #expect(settings.target == .japanese)
        #expect(settings.receiveTarget == .chinese)
        #expect(settings.tone == .polite)
    }

    @Test func explicitLegacySourceAndTargetRemainUnchanged() throws {
        let saved = Data(#"{"source":{"code":"zh-Hans","name":"中文"},"target":{"code":"vi","name":"越南语"},"receiveTarget":{"code":"de","name":"德语"},"keyboardDirectTranslation":true}"#.utf8)
        let settings = try JSONDecoder().decode(TranslationSettings.self, from: saved)
        #expect(settings.source == .chinese)
        #expect(settings.target == .vietnamese)
        #expect(settings.receiveTarget == .chinese)
        #expect(settings.keyboardDirectTranslation)
        let restored = try JSONDecoder().decode(TranslationSettings.self, from: JSONEncoder().encode(settings))
        #expect(restored == settings)
    }

    @Test func sourceTargetAndReceiveDirectionPersistIndependently() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("v083-language-settings-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SharedStore(directory: directory)
        var initial = TranslationSettings()
        initial.target = .portuguese
        initial.receiveTarget = .korean
        try store.saveSettings(initial)

        let sourceChanged = try store.updateSettings { $0.source = .english }
        #expect(sourceChanged.source == .english)
        #expect(sourceChanged.target == .portuguese && sourceChanged.receiveTarget == .chinese)
        let targetChanged = try store.updateSettings { try $0.chooseTarget(.japanese) }
        #expect(targetChanged.source == .english && targetChanged.receiveTarget == .chinese)
        // Former receive-language settings are migrated to fixed Chinese.
        let receiveChanged = try store.updateSettings { $0.receiveTarget = .french }
        #expect(receiveChanged.source == .english && receiveChanged.target == .japanese)
        #expect(receiveChanged.receiveTarget == .chinese)

        let restored = try SharedStore(directory: directory).settings()
        #expect(restored.source == .english && restored.target == .japanese && restored.receiveTarget == .chinese)
        let sending = try TranslationRequest(source: "japan 9:30 🙂", settings: restored)
        #expect(sending.settings.source == .english && sending.settings.target == .japanese)
        let receiving = try TranslationRequest(source: "PUBLIC_RECEIVED_TEXT", settings: restored.receiveSettings)
        #expect(receiving.settings.source == .automatic && receiving.settings.target == .chinese)
    }

    @Test func automaticSourceAndEveryExistingDestinationReachRequestsWithoutChangingLiteralDraft() throws {
        let original = "japan / 你好\n9:30 🙂"
        for target in TranslationLanguage.targetLanguages {
            var settings = TranslationSettings()
            try settings.chooseTarget(target)
            let request = try TranslationRequest(source: original, settings: settings)
            #expect(request.source == original)
            #expect(request.settings.source == .automatic)
            #expect(request.settings.target == target)
            #expect(request.prompt.contains("Source language code: auto"))
        }
    }
}
