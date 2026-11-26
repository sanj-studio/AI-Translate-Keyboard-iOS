#if !SWIFT_PACKAGE && !targetEnvironment(simulator)
import Foundation
import Testing
@testable import AIChatTranslator

/// Explicit, physical hosted-App requests only. Neither successful HTTP nor a nonempty
/// model response establishes translation quality, keyboard input, insertion or sending.
@Suite(.serialized) struct V071QualityAcceptanceTests {
    private struct ProtocolEvent: Decodable, Encodable, Equatable {
        let phase: String
        let detail: String
        let time: String
    }
    private struct ProtocolObservation: Encodable {
        var status = "NOT_OBSERVED"
        var events: [ProtocolEvent] = []
        var httpStatus: Int?
        let binding = "Fresh metadata tail from one serial Native client call; not a server request-ID binding"
    }
    private struct CaseRecord: Encodable {
        let caseID: String
        let category: String
        let source: String
        let targetCode: String
        let targetName: String
        let sourceCode = "zh-Hans"
        let tone = "natural"
        var status = "NOT_STARTED"
        var requestID: String?
        var requestCreatedAt: Date?
        var nativeCallStartedAt: Date?
        var finishedAt: Date?
        var responseRequestID: String?
        var responseStatus: String?
        var responseHTTPStatus: Int?
        var translated: String?
        var provider: String?
        var modelCompletedAt: Date?
        var failureCategory: String?
        var protocolObservation = ProtocolObservation()
        let qualityReview = "NOT_REVIEWED"
        let keyboardInputPerformed = false
        let languageSelectedInsideKeyboard = false
        let userConfirmed = false
        let proxyInsertionInvoked = false
        let chatMessageSent = false
    }
    private struct Run: Encodable {
        let schemaVersion = 1
        let scope = "Physical iPhone hosted App: 11 languages x 5 independent public requests; quality requires separate review"
        let authorizationRoute = "Existing official NativeChatGPTClient grant; no login or credential export"
        let startedAt = Date()
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let installedAppVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let installedAppBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let maximumTranslationCalls = 55
        var finishedAt: Date?
        var status = "STARTING"
        var authorizationReady = false
        var authorizationStatus: String?
        var realTranslationCalls = 0
        var completeNativeResponses = 0
        var failedCases = 0
        var failureCategory: String?
        var records: [CaseRecord]
        let automaticRetries = 0
        let mockOrCachedTranslationInjected = false
        let qualityReview = "NOT_REVIEWED"
        let planTierIndependentlyRead = false
        let keyboardUIOrInsertionTested = false
        let assertionScope = "Request budget, identity and Native response availability only; never translation-quality PASS"
    }
    private enum AcceptanceStopped: Error {
        case existingAuthorizationUnavailable
        case stopped(String)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AICT_V071_QUALITY"] == "explicit-public-fifty-five"))
    func fiftyFiveIndependentOfficialPublicTranslationsWithoutKeyboardInsertion() async throws {
        guard ProcessInfo.processInfo.environment["AICT_V071_QUALITY"] == "explicit-public-fifty-five" else { return }
        let samples: [(String, String)] = [
            ("greeting", "你好，很高兴认识你。"),
            ("natural_colloquial", "我今天有点忙，等下再回复你。"),
            ("question", "明天晚上八点我们见面，好吗？"),
            ("negation", "我今天不去，也还没有确认这件事，请先不要替我预约。"),
            ("numbers_time", "明天 9:30 请在 LINE 联系我，预算是 250 泰铢，两个人。🙂")
        ]
        let languages = TranslationLanguage.targetLanguages
        try #require(languages.map(\.code) == ["th", "en", "ja", "ko", "vi", "id", "fr", "de", "es", "it", "pt"])
        var run = Run(records: languages.flatMap { language in
            samples.map { category, source in
                CaseRecord(caseID: language.code + "-" + category, category: category,
                           source: source, targetCode: language.code, targetName: language.name)
            }
        })
        try #require(run.records.count == 55)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("v071-quality-five-cases.json")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        func save() throws { try encoder.encode(run).write(to: file, options: .atomic) }
        try save()
        let client = NativeChatGPTClient()
        await client.restoreConnectionIfNeeded()
        run.authorizationReady = client.connected && client.status.hasPrefix("已官方授权")
        run.authorizationStatus = client.status
        guard run.authorizationReady else {
            run.status = "STOPPED_EXISTING_AUTHORIZATION_UNAVAILABLE"
            run.failureCategory = "authorization.not_ready"; run.finishedAt = Date(); try save()
            throw AcceptanceStopped.existingAuthorizationUnavailable
        }
        run.status = "RUNNING_QUALITY_NOT_REVIEWED"; try save()
        var seenRequests = Set<UUID>()
        for index in run.records.indices {
            if Task.isCancelled {
                run.status = "STOPPED_CANCELLED"; run.failureCategory = "cancelled"
                run.finishedAt = Date(); try save(); throw AcceptanceStopped.stopped("cancelled")
            }
            try #require(run.realTranslationCalls < 55, "Explicit public request budget exhausted; no additional request")
            var settings = TranslationSettings(); settings.source = .chinese; settings.tone = .natural
            try settings.chooseTarget(code: run.records[index].targetCode)
            let request = try TranslationRequest(source: run.records[index].source, settings: settings)
            try #require(seenRequests.insert(request.id).inserted, "Duplicate App request ID; no request submitted")
            run.records[index].requestID = request.id.uuidString
            run.records[index].requestCreatedAt = request.createdAt
            run.records[index].nativeCallStartedAt = Date()
            run.records[index].status = "NATIVE_CALL_ABOUT_TO_START_QUALITY_NOT_REVIEWED"
            run.realTranslationCalls += 1
            // A failed evidence write stops before the next call; it is never swallowed
            // as an ordinary model failure or used to continue unrecorded requests.
            try save()
            let before = Self.protocolEvents()
            let began = Date()
            var stopCategory: String?
            do {
                let response = try await client.translate(request) // Exactly once per case.
                run.records[index].responseRequestID = response.requestID.uuidString
                run.records[index].translated = response.text
                run.records[index].provider = response.provider
                run.records[index].modelCompletedAt = response.completedAt
                guard response.requestID == request.id else { throw TranslationFailure.wrongRequest }
                try request.validate(now: response.completedAt)
                guard !response.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationFailure.emptyOutput }
                run.records[index].responseStatus = "COMPLETE_NATIVE_RESULT"
                run.records[index].status = "RESPONSE_RECEIVED_QUALITY_NOT_REVIEWED"
                run.completeNativeResponses += 1
            } catch {
                let category = Self.failureCategory(error)
                run.records[index].status = category == "cancelled" ? "CANCELLED" : "FAILED_NATIVE_CALL"
                run.records[index].failureCategory = category
                run.failedCases += 1
                if Self.mustStop(error) { stopCategory = category }
                // Other single-case failures are recorded, then the next distinct
                // public case may run. No retry, output repair or alternate API call.
            }
            let finished = Date()
            let observation = Self.protocolTail(before: before, after: Self.protocolEvents(), began: began, finished: finished)
            run.records[index].protocolObservation = observation
            run.records[index].responseHTTPStatus = observation.httpStatus
            run.records[index].finishedAt = finished
            try save()
            if let stopCategory {
                run.status = "STOPPED_AUTHORIZATION_STORAGE_OR_CANCELLED"
                run.failureCategory = stopCategory; run.finishedAt = Date(); try save()
                throw AcceptanceStopped.stopped(stopCategory)
            }
        }
        run.status = run.failedCases == 0 ? "COMPLETE_NATIVE_RESPONSES_QUALITY_NOT_REVIEWED" : "COMPLETE_WITH_RECORDED_FAILURES_QUALITY_NOT_REVIEWED"
        run.finishedAt = Date(); try save()
        #expect(run.realTranslationCalls == 55)
        #expect(seenRequests.count == run.realTranslationCalls)
        #expect(run.automaticRetries == 0)
        #expect(run.failedCases == 0, "At least one Native response failed; see public per-case records. No quality PASS is inferred even if all responses returned.")
    }

    private static func failureCategory(_ error: any Error) -> String {
        if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled { return "cancelled" }
        if let failure = error as? TranslationFailure {
            switch failure {
            case .wrongRequest: return "translation.wrong_request"
            case .expired: return "translation.expired"
            case .emptyOutput: return "translation.empty_output"
            case .tooLong: return "translation.too_long"
            case .unavailable: return "translation.unavailable"
            case .emptyInput: return "translation.empty_input"
            case .noSharedContainer: return "storage.no_shared_container"
            }
        }
        return SIWCAuthorizationStatus.safeFailureCategory(error)
    }
    private static func mustStop(_ error: any Error) -> Bool {
        if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled { return true }
        if let code = (error as? URLError)?.code, [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost].contains(code) { return true }
        if let failure = error as? SIWCFailure {
            switch failure {
            case .authenticationRequired, .invalidIdentity, .http(401), .http(403), .http(429): return true
            default: return false
            }
        }
        if let failure = error as? SIWCRefreshFailure {
            switch failure {
            case .reauthenticationRequired, .invalidClient, .protectedDataUnavailable, .keychainUnavailable, .http(401), .http(403), .http(429): return true
            default: return false
            }
        }
        return error as? TranslationFailure == .noSharedContainer
    }

    /// Existing Native client's DEBUG file contains only protocol metadata. Never read
    /// Keychain, request headers, OAuth storage, a mailbox or an unrelated App container.
    private static func protocolEvents() -> [ProtocolEvent] {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("siwc-live-request-events.json")
        guard let bytes = try? Data(contentsOf: file), bytes.count <= 65_536,
              let rows = try? JSONDecoder().decode([ProtocolEvent].self, from: bytes), rows.count <= 64 else { return [] }
        return rows.filter { event in
            guard ISO8601DateFormatter().date(from: event.time) != nil else { return false }
            switch event.phase {
            case "responses.headers": return Int(event.detail).map { (100...599).contains($0) } ?? false
            case "responses.post", "response.completed":
                return event.detail.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,199}$"#, options: .regularExpression) != nil
            default: return false
            }
        }
    }
    private static func protocolTail(before: [ProtocolEvent], after: [ProtocolEvent], began: Date, finished: Date) -> ProtocolObservation {
        var overlap = min(before.count, after.count)
        while overlap > 0 && Array(before.suffix(overlap)) != Array(after.prefix(overlap)) { overlap -= 1 }
        let fresh = Array(after.dropFirst(overlap))
        var observation = ProtocolObservation()
        guard !fresh.isEmpty else { return observation }
        let lower = Date(timeIntervalSince1970: floor(began.timeIntervalSince1970))
        let upper = finished.addingTimeInterval(2)
        guard fresh.allSatisfy({ event in
            guard let time = ISO8601DateFormatter().date(from: event.time) else { return false }
            return time >= lower && time <= upper
        }) else { observation.status = "AMBIGUOUS_METADATA_WINDOW_HTTP_UNBOUND"; return observation }
        observation.events = fresh
        let posts = fresh.indices.filter { fresh[$0].phase == "responses.post" }
        let headers = fresh.indices.filter { fresh[$0].phase == "responses.headers" }
        guard posts.count == 1, headers.count == 1, posts[0] < headers[0],
              let code = Int(fresh[headers[0]].detail) else {
            observation.status = "PARTIAL_OR_AMBIGUOUS_METADATA_HTTP_UNBOUND"; return observation
        }
        observation.httpStatus = code
        let completions = fresh.indices.filter { fresh[$0].phase == "response.completed" }
        observation.status = completions.count == 1 && headers[0] < completions[0]
            ? "FRESH_SERIAL_POST_HEADERS_COMPLETED_OBSERVED" : "FRESH_SERIAL_HTTP_STATUS_ONLY_NO_COMPLETION"
        return observation
    }
}
#endif
