import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// Settings and request contracts only; no keyboard touch, clipboard or model.
struct V083LanguageSettingsTests {
    @Test func freshSettingsUseFixedChineseSourceWithoutChangingDefaultTarget() {
        let settings = TranslationSettings()
        #expect(settings.source == .chinese)
        #expect(settings.target == .thai)
        #expect(settings.receiveSource == .automatic)
        #expect(settings.receiveTarget == .chinese)
        #expect(!settings.keyboardDirectTranslation)
    }

    @Test func legacyAutomaticOrMissingSourceMigratesToChineseWithoutReplacingStoredTargets() throws {
        let missingSource = Data(#"{"target":{"code":"ja","name":"日语"},"receiveTarget":{"code":"en","name":"英语"},"tone":"polite"}"#.utf8)
        let decodedMissing = try JSONDecoder().decode(TranslationSettings.self, from: missingSource)
        #expect(decodedMissing.source == .chinese)
        #expect(decodedMissing.target == .japanese)
        #expect(decodedMissing.receiveSource == .automatic)
        #expect(decodedMissing.receiveTarget == .chinese)
        #expect(decodedMissing.tone == .polite)

        let autoSource = Data(#"{"source":{"code":"auto","name":"自动识别"},"target":{"code":"th","name":"泰语"},"tone":"natural"}"#.utf8)
        let decodedAuto = try JSONDecoder().decode(TranslationSettings.self, from: autoSource)
        #expect(decodedAuto.source == .chinese)
        #expect(decodedAuto.target == .thai)
        #expect(decodedAuto.receiveSource == .automatic)
        #expect(decodedAuto.receiveTarget == .chinese)

        let englishSource = Data(#"{"source":{"code":"en","name":"英语"},"target":{"code":"ko","name":"韩语"}}"#.utf8)
        let decodedEnglish = try JSONDecoder().decode(TranslationSettings.self, from: englishSource)
        #expect(decodedEnglish.source == .chinese)
        #expect(decodedEnglish.target == .korean)
    }

    @Test func explicitLegacySourceAndTargetRemainUnchanged() throws {
        let saved = Data(#"{"source":{"code":"zh-Hans","name":"中文"},"target":{"code":"vi","name":"越南语"},"receiveTarget":{"code":"de","name":"德语"},"keyboardDirectTranslation":true}"#.utf8)
        let settings = try JSONDecoder().decode(TranslationSettings.self, from: saved)
        #expect(settings.source == .chinese)
        #expect(settings.target == .vietnamese)
        #expect(settings.receiveSource == .automatic)
        #expect(settings.receiveTarget == .chinese)
        #expect(settings.keyboardDirectTranslation)
        let restored = try JSONDecoder().decode(TranslationSettings.self, from: JSONEncoder().encode(settings))
        #expect(restored == settings)
    }

    @Test func sendingSourceStaysFixedChineseWhileTargetAndReceiveDirectionPersistIndependently() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("v083-language-settings-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SharedStore(directory: directory)
        var initial = TranslationSettings()
        initial.source = .automatic
        initial.target = .portuguese
        initial.receiveTarget = .korean
        try store.saveSettings(initial)

        let sourceAttempt = try store.updateSettings { $0.source = .english }
        #expect(sourceAttempt.source == .chinese)
        #expect(sourceAttempt.target == .portuguese && sourceAttempt.receiveSource == .automatic && sourceAttempt.receiveTarget == .chinese)
        let targetChanged = try store.updateSettings { try $0.chooseTarget(.japanese) }
        #expect(targetChanged.source == .chinese && targetChanged.receiveTarget == .chinese)
        // Former receive-language settings are migrated to fixed auto -> Chinese.
        let receiveChanged = try store.updateSettings { $0.receiveSource = .thai; $0.receiveTarget = .french }
        #expect(receiveChanged.source == .chinese && receiveChanged.target == .japanese)
        #expect(receiveChanged.receiveSource == .automatic && receiveChanged.receiveTarget == .chinese)

        let restored = try SharedStore(directory: directory).settings()
        #expect(restored.source == .chinese && restored.target == .japanese && restored.receiveSource == .automatic && restored.receiveTarget == .chinese)
        let sending = try TranslationRequest(source: "japan 9:30 🙂", settings: restored)
        #expect(sending.settings.source == .chinese && sending.settings.target == .japanese)
        let receiving = try TranslationRequest(source: "PUBLIC_RECEIVED_TEXT", settings: restored.receiveSettings)
        #expect(receiving.settings.source == .automatic && receiving.settings.target == .chinese)
    }

    @Test func fixedChineseSourceAndEveryExistingDestinationReachRequestsWithoutChangingLiteralDraft() throws {
        let original = "japan / 你好\n9:30 🙂"
        for target in TranslationLanguage.targetLanguages {
            var settings = TranslationSettings()
            try settings.chooseTarget(target)
            let request = try TranslationRequest(source: original, settings: settings)
            #expect(request.source == original)
            #expect(request.settings.source == .chinese)
            #expect(request.settings.target == target)
            #expect(request.prompt.contains("Source language code: zh-Hans"))
        }
    }
}
