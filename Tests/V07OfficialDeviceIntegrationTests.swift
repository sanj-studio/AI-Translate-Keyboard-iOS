#if !SWIFT_PACKAGE && !targetEnvironment(simulator)
import Foundation
import Testing
@testable import AIChatTranslator

/// Physical hosted-App integration only. It deliberately does not claim keyboard typing,
/// language-picker UI, insertion, chat compatibility, or five independent requests per language.
@Suite(.serialized) struct V07OfficialDeviceIntegrationTests {
    private struct Record: Encodable {
        var targetCode: String
        var targetName: String
        var source: String
        var sourceCode = "zh-Hans"
        var tone = "natural"
        var status = "NOT_STARTED"
        var requestID: String?
        var responseRequestID: String?
        var responseStatus: String?
        var responseHTTPStatus: Int? // The client does not expose it here; never invent 200.
        var translated: String?
        var provider: String?
        var completedAt: Date?
        var failureCategory: String?
        var keyboardInputPerformed = false
        var targetSelectedInsideKeyboard = false
        var userConfirmed = false
        var insertionInvoked = false
        var chatMessageSent = false
        var qualityReview = "NOT_REVIEWED"
    }
    private struct Run: Encodable {
        let scope = "Physical iPhone hosted App Native client; no keyboard UI or insertion"
        let authorizationRoute = "Existing official ChatGPT grant; no login or credential export"
        let publicSource: String
        let publicScenarioLines = ["greeting", "daily_conversation", "long_sentence", "numbers_time_URL_username_emoji", "negation_question"]
        let startedAt = Date()
        var finishedAt: Date?
        var status = "STARTING"
        var authorizationReady = false
        var authorizationStatus: String?
        var realTranslationAttempts = 0
        var completedResponses = 0
        var automaticRetries = 0
        var failureCategory: String?
        var records: [Record]
        let mockOrPrecomputedTranslationsUsed = false
        let keyboardInputPerformed = false
        let insertionPerformed = false
        let physicalBackTapPerformed = false
        let planTierIndependentlyRead = false
    }
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AICT_V07_LIVE"] == "eleven-public-bundles"))
    func elevenOfficialPublicLanguageBundlesWithoutKeyboardInsertion() async throws {
        guard ProcessInfo.processInfo.environment["AICT_V07_LIVE"] == "eleven-public-bundles" else { return }
        let source = """
        你好！
        我今天有点忙，等下再回复你。
        这件事情我已经确认了，请放心，明天晚上八点我们在 LINE 联系。
        明天 9:30 请在 https://example.com 联系 @public_test。🙂
        我今天不去，你明天晚上八点能来吗？
        """
        let languages = TranslationLanguage.targetLanguages
        try #require(languages.map(\.code) == ["th", "en", "ja", "ko", "vi", "id", "fr", "de", "es", "it", "pt"])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("v07-official-language-native.json")
        var run = Run(publicSource: source, records: languages.map { Record(targetCode: $0.code, targetName: $0.name, source: source) })
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        func save() throws { try encoder.encode(run).write(to: file, options: .atomic) }
        try save()
        let client = NativeChatGPTClient()
        await client.restoreConnectionIfNeeded()
        run.authorizationReady = client.connected && client.status.hasPrefix("已官方授权")
        run.authorizationStatus = client.status
        guard run.authorizationReady else {
            run.status = "BLOCKED_AUTHORIZATION"; run.failureCategory = "authorization.not_ready"
            run.finishedAt = Date(); try save()
            try #require(run.authorizationReady, "Existing official authorization unavailable; no model request, login, or retry performed")
            return
        }
        run.status = "RUNNING"; try save()
        for (index, language) in languages.enumerated() {
            do {
                try Task.checkCancellation()
                var settings = TranslationSettings()
                settings.source = .chinese; settings.tone = .natural
                try settings.chooseTarget(language)
                let request = try TranslationRequest(source: source, settings: settings)
                run.records[index].requestID = request.id.uuidString
                run.records[index].status = "NATIVE_TRANSLATION_ATTEMPTED"
                run.realTranslationAttempts += 1
                try save()
                // No local result injection, translation cache, alternate API key, or auto-retry.
                let response = try await client.translate(request)
                run.records[index].responseRequestID = response.requestID.uuidString
                run.records[index].translated = response.text
                run.records[index].provider = response.provider
                run.records[index].completedAt = response.completedAt
                guard response.requestID == request.id else { throw TranslationFailure.wrongRequest }
                try request.validate(now: response.completedAt)
                guard !response.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationFailure.emptyOutput }
                run.records[index].responseStatus = "COMPLETE_NATIVE_RESULT"
                run.records[index].status = "NATIVE_RESPONSE_RECEIVED_UI_AND_INSERTION_NOT_TESTED"
                run.completedResponses += 1
                try save()
            } catch {
                let category = SIWCAuthorizationStatus.safeFailureCategory(error)
                run.records[index].status = error is CancellationError ? "CANCELLED" : "FAILED"
                run.records[index].failureCategory = category
                run.status = "STOPPED_AFTER_FIRST_FAILURE"; run.failureCategory = category
                run.finishedAt = Date(); try save()
                throw error
            }
        }
        run.status = "COMPLETE_NATIVE_RESPONSES_ONLY"; run.finishedAt = Date(); try save()
        #expect(run.completedResponses == 11)
        #expect(run.realTranslationAttempts == 11)
        #expect(run.automaticRetries == 0)
    }
}
#endif
