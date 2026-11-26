#if !SWIFT_PACKAGE && !targetEnvironment(simulator)
import Foundation
import Testing
@testable import AIChatTranslator

/// Explicitly enabled physical own-App service integration. Public fixtures only.
/// This is not a Keyboard Extension touch, chat send or physical Back Tap test.
@MainActor @Suite(.serialized) struct V08OfficialIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AICT_V08_LIVE"] == "public-current-provider"))
    func currentSelectedProviderPublicBenchmark() async throws {
        guard ProcessInfo.processInfo.environment["AICT_V08_LIVE"] == "public-current-provider" else { return }
        let store = try SharedStore.live(), settings = try store.settings()
        let provider = settings.selectedProvider, client = NativeChatGPTClient()
        let service = AppTranslationService(chatGPT: client)
        var records: [[String: Any]] = []
        var blocked: String?
        if provider == .chatGPT {
            await client.restoreConnectionIfNeeded()
            if !client.connected { blocked = "BLOCKED_AUTH" }
        } else {
            do { _ = try APIProviderCredentials.identity(provider: provider) }
            catch { blocked = error as? APIProviderFailure == .credentialMissing ? "BLOCKED_CREDENTIALS" : "BLOCKED_KEYCHAIN" }
        }
        if blocked == nil {
            let samples: [(String, TranslationLanguage, TranslationLanguage)] = [
                ("你好！明天 9:30 在 LINE 见。", .chinese, .thai),
                ("我今天不能去，明天上午九点可以吗？", .chinese, .english),
                ("ขอบคุณมากนะ พรุ่งนี้เจอกันตอนเก้าโมง", .automatic, .chinese)
            ]
            for (source, from, to) in samples {
                var direction = settings; direction.source = from; direction.target = to
                let request = try TranslationRequest(source: source, settings: direction)
                do {
                    let result = try await service.translate(request)
                    let timing = try TranslationDiagnostics.recent(store: store).last(where: { $0.requestID == request.id })
                    records.append(["localRequestID":request.id.uuidString,"source":source,"sourceLanguage":from.code,
                        "targetLanguage":to.code,"translation":result.text,"actualProvider":result.provider,
                        "status":"COMPLETED_REAL_RESPONSE","qualityReview":"PENDING_SEMANTIC_REVIEW",
                        "timing":try timingObject(timing),"hostInserted":false])
                } catch {
                    records.append(["localRequestID":request.id.uuidString,"source":source,"targetLanguage":to.code,
                        "status":"FAILED_REAL_REQUEST","safeFailure":AppModel.safeError(error),"hostInserted":false])
                    break // No automatic duplicate request after auth/quota/network failure.
                }
            }
        }
        let completed = records.filter { ($0["status"] as? String)?.hasPrefix("COMPLETED_REAL") == true }.count
        let report: [String: Any] = ["scope":"Physical iPhone existing main-App service integration using user-authorized current provider; NOT_EXTENSION_TOUCH/NOT_CHAT_SEND/NOT_BACK_TAP",
            "version":Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") ?? "unknown",
            "build":Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") ?? "unknown",
            "observedAtUTC":ISO8601DateFormatter().string(from:Date()),"provider":provider.rawValue,
            "blocked":blocked ?? "none","attemptedTranslationCount":records.count,"completedRealResponseCount":completed,
            "records":records,"userSettingsChanged":false,"credentialsExported":false,
            "independentUIRunnerAdded":false,"realChatMessagesSent":0,"screenshotsUploaded":0,
            "physicalFlowStatus":"NOT_TESTED","otherProviders":"BLOCKED_CREDENTIALS unless independently configured and tested; no fallback"]
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("v08-live-" + provider.rawValue + ".public.json")
        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]).write(to:destination,options:.atomic)
        print("V08_LIVE_PUBLIC provider=\(provider.rawValue) completed=\(completed) blocked=\(blocked ?? "none") noCredentialsExported NOT_EXTENSION NOT_BACK_TAP")
        #expect(blocked == nil && completed == 3, "Inspect public report; unavailable authorization is BLOCKED, never real translation PASS.")
    }
    private func timingObject(_ value: TranslationTimingRecord?) throws -> Any {
        guard let value else { return NSNull() }
        return try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }
}
#endif
