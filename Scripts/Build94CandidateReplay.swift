import Foundation
import Security
@testable import TranslatorCore

private enum ReplayFailure: Error { case provider, stale }

@MainActor private final class ControlledTranslation {
    var count = 0
    var request: TranslationRequest?
    private var continuation: CheckedContinuation<TranslationResult, any Error>?

    func generate(_ request: TranslationRequest, trace: TranslationTrace) async throws -> TranslationResult {
        count += 1
        self.request = request
        // Deliberately ignore cancellation until the caller delivers a late response.
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func complete(text: String, wrongID: Bool = false) throws {
        let request = self.request!
        let result = try TranslationResult(requestID: wrongID ? UUID() : request.id, text: text,
                                           provider: request.settings.selectedProvider.displayName)
        continuation?.resume(returning: result); continuation = nil
    }

    func fail() {
        continuation?.resume(throwing: ReplayFailure.provider); continuation = nil
    }
}

@MainActor private final class Host: KeyboardHostDocument {
    var documentID = UUID()
    var before = "前 "
    var after = " 后"
    var selected = "你好"
    var writes = 0
    var point: KeyboardInsertionPoint {
        .init(snapshot: .init(documentID: documentID, before: before,
                              selected: selected.isEmpty ? nil : selected, after: after), hasText: true)
    }
    func insertText(_ text: String) { writes += 1; before += text; selected = "" }
    func deleteBackward() { preconditionFailure("Unexpected delete") }
    func adjustTextPosition(byCharacterOffset offset: Int) { preconditionFailure("Unexpected move") }
}

private enum Surface: CaseIterable {
    case appSend, appReceive, keyboardSend, keyboardReceive
    var receive: Bool { self == .appReceive || self == .keyboardReceive }
    var diagnostics: FirebaseGeminiTranslationProvider.Surface {
        switch self {
        case .appSend: .app
        case .appReceive: .appReceive
        case .keyboardSend: .keyboardSend
        case .keyboardReceive: .keyboardReceive
        }
    }
}

@MainActor private final class Scenario {
    let session = TranslationCandidateSession()
    let gemini = ControlledTranslation()
    let apple = ControlledTranslation()
    let host = Host()
    let storage: SharedStore
    let request: TranslationRequest
    let range: HostTranslationRange
    let surface: Surface
    let initialRevision = UUID()
    var revision: UUID
    var composition = "ni"
    var active = true
    var adopted = [String]()
    var finished = 0
    var output: String { surface.receive ? "你好" : "สวัสดี" }

    init(_ surface: Surface, root: URL, delay: Duration = .zero, elapsed: Int = 3001,
         source: String? = nil, provider: AIProviderID = .gemini,
         confirmBeforeApplying: Bool? = nil) throws {
        self.surface = surface
        revision = initialRevision
        if let source, surface == .keyboardSend { host.selected = source }
        range = try HostTranslationRange.capture(at: host.point, verifiedField: nil)
        var settings = TranslationSettings()
        settings.selectedProvider = provider
        settings.target = surface.receive ? .chinese : .thai
        request = try TranslationRequest(source: source ?? (surface.receive ? "สวัสดี" : host.selected), settings: settings)
        storage = try SharedStore(directory: root.appendingPathComponent(UUID().uuidString))
        if surface == .appSend { try storage.enqueue(request) }
        session.start(request, startedAt: .now() - .milliseconds(elapsed), offerLocal: true,
                      surface: surface.diagnostics, persist: false, offerDelay: delay,
                      validate: { [weak self] in
            guard let self, self.active, self.revision == self.initialRevision else { throw CancellationError() }
            if self.surface == .keyboardSend, !self.range.matches(self.host.point) { throw ReplayFailure.stale }
            if self.surface == .appSend, try self.storage.pending()?.request.id != self.request.id { throw ReplayFailure.stale }
        }, primary: gemini.generate, local: apple.generate,
                      confirmBeforeApplying: confirmBeforeApplying ?? (surface == .keyboardSend), describe: { _ in "translation failed" }, adopt: { [weak self] result, _ in
            guard let self else { throw CancellationError() }
            precondition(self.adopted.isEmpty)
            self.adopted.append(result.provider)
            switch self.surface {
            case .appSend: try self.storage.complete(id: self.request.id, text: result.text, provider: result.provider)
            case .keyboardSend: precondition(self.range.replace(with: result.text, using: self.host) == .replaced)
            case .appReceive, .keyboardReceive: break
            }
            return true
        }, finish: { [weak self] _ in self?.finished += 1 })
    }

    func checkAdopted(_ engine: AIProviderID?) throws {
        precondition(adopted == engine.map { [$0.displayName] } ?? [])
        precondition(host.writes == (engine != nil && surface == .keyboardSend ? 1 : 0))
        if surface == .appSend {
            let pending = try storage.pending()
            precondition((pending?.result != nil) == (engine != nil))
            precondition(pending?.request.source == request.source)
        }
        precondition(gemini.count == 1 && composition == "ni")
    }
}

@main private struct CandidateReplay {
    @MainActor static func until(_ condition: () -> Bool) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        preconditionFailure("Replay timed out")
    }

    @MainActor static func main() async throws {
        try await openAIProtocolAndSettings()
        try await modelOutput()

        let parent = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let root = parent.appendingPathComponent("aict94-replay-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for surface in Surface.allCases {
            let openAI = try Scenario(surface, root: root, delay: .seconds(3), elapsed: 0,
                                      provider: .openAI, confirmBeforeApplying: false)
            await until { openAI.gemini.request != nil }
            try openAI.gemini.complete(text: openAI.output)
            await until { openAI.finished == 1 }
            precondition(!openAI.session.choosing)
            try openAI.checkAdopted(.openAI)

            func start() async throws -> Scenario {
                let run = try Scenario(surface, root: root)
                await until { run.gemini.request != nil && run.session.offerVisible }
                return run
            }
            let fast = try Scenario(surface, root: root, delay: .seconds(3), elapsed: 0)
            await until { fast.gemini.request != nil }
            try fast.gemini.complete(text: fast.output)
            if surface == .keyboardSend {
                await until { fast.session.choosing }
                try fast.checkAdopted(nil)
                fast.session.choose(.gemini)
            }
            await until { fast.finished == 1 }
            fast.session.openLocal()
            precondition(!fast.session.offerVisible && fast.apple.count == 0)
            try fast.checkAdopted(.gemini)

            let idle = try await start()
            precondition(idle.apple.count == 0)
            try idle.gemini.complete(text: idle.output)
            if surface == .keyboardSend {
                await until { idle.session.choosing }
                try idle.checkAdopted(nil)
                idle.session.choose(.gemini)
            }
            await until { idle.finished == 1 }
            idle.session.openLocal() // Gemini wins the boundary.
            precondition(!idle.session.choosing && idle.apple.count == 0)
            try idle.checkAdopted(.gemini)

            let manual = try await start()
            manual.session.openLocal() // User wins the boundary.
            manual.session.openLocal()
            try manual.gemini.complete(text: manual.output)
            await until { manual.apple.request != nil && manual.session.results[.gemini] != nil }
            precondition(manual.apple.count == 1)
            try manual.checkAdopted(nil)
            try manual.apple.complete(text: manual.output)
            await until { manual.session.results.count == 2 }
            manual.session.choose(.gemini)
            manual.session.choose(.apple)
            try manual.checkAdopted(.gemini)

            for engine in TranslationCandidateEngine.allCases {
                let run = try await start()
                run.session.openLocal()
                await until { run.apple.request != nil }
                let chosen = engine == .apple ? run.apple : run.gemini
                let late = engine == .apple ? run.gemini : run.apple
                try chosen.complete(text: run.output)
                await until { run.session.results[engine] != nil }
                run.session.choose(engine)
                try late.complete(text: run.output)
                await Task.yield()
                run.session.choose(engine == .apple ? .gemini : .apple)
                try run.checkAdopted(engine == .apple ? .appleLocal : .gemini)
            }

            for reason in ["cancel", "revision", "close", "scope"] {
                let run = try await start()
                run.session.openLocal()
                await until { run.apple.request != nil }
                switch reason {
                case "cancel": run.session.cancel()
                case "revision": run.revision = UUID(); run.session.invalidateIfNeeded()
                case "scope" where surface == .keyboardSend:
                    run.host.documentID = UUID(); run.session.invalidateIfNeeded()
                default: run.active = false; run.session.invalidateIfNeeded()
                }
                // A reopened keyboard reuses its coordinator, not its old run.
                run.active = true
                try run.gemini.complete(text: run.output)
                try run.apple.complete(text: run.output)
                await Task.yield()
                precondition(!run.session.running && run.session.results.isEmpty && run.finished == 1)
                try run.checkAdopted(nil)
            }

            for failed in TranslationCandidateEngine.allCases {
                let run = try await start()
                run.session.openLocal()
                await until { run.apple.request != nil }
                if failed == .apple { run.apple.fail() }
                else { try run.gemini.complete(text: run.output, wrongID: true) }
                let usable: TranslationCandidateEngine = failed == .apple ? .gemini : .apple
                try (usable == .apple ? run.apple : run.gemini).complete(text: run.output)
                await until { run.session.errors[failed] != nil && run.session.results[usable] != nil }
                try run.checkAdopted(nil)
                run.session.choose(failed)
                try run.checkAdopted(nil)
                run.session.choose(usable)
                try run.checkAdopted(usable == .apple ? .appleLocal : .gemini)
            }

            if surface == .keyboardSend {
                for change in ["cursor", "selection"] {
                    let run = try await start()
                    run.session.openLocal()
                    await until { run.apple.request != nil }
                    try run.apple.complete(text: run.output)
                    await until { run.session.results[.apple] != nil }
                    if change == "cursor" { run.host.before = "其他 " } else { run.host.selected = "再见" }
                    run.session.choose(.apple)
                    try run.gemini.complete(text: run.output)
                    try run.checkAdopted(nil)
                    precondition(run.host.selected == (change == "selection" ? "再见" : "你好"))
                }
            }
            let original = "你好 https://example.com/a @public_test"
            let changed = "译文 https://example.net/b @public_other"
            for provider in [AIProviderID.gemini, .openAI, .appleLocal] {
                let review = try Scenario(surface, root: root, delay: .seconds(3), source: original, provider: provider)
                await until { review.gemini.request != nil }
                try review.gemini.complete(text: changed)
                await until { review.session.choosing }
                precondition(review.session.warnings[.gemini] == .both)
                precondition(review.session.results[.gemini]?.text == changed && !review.session.includesLocalCandidate)
                try review.checkAdopted(nil)
                review.session.choose(.gemini)
                review.session.choose(.gemini)
                try review.checkAdopted(provider)
            }
            let staleReview = try Scenario(surface, root: root, delay: .seconds(3), source: original)
            await until { staleReview.gemini.request != nil }
            try staleReview.gemini.complete(text: changed)
            await until { staleReview.session.choosing }
            staleReview.revision = UUID()
            staleReview.session.choose(.gemini)
            try staleReview.checkAdopted(nil)
            let pairReview = try Scenario(surface, root: root, source: original)
            await until { pairReview.gemini.request != nil && pairReview.session.offerVisible }
            pairReview.session.openLocal()
            await until { pairReview.apple.request != nil }
            try pairReview.gemini.complete(text: changed)
            try pairReview.apple.complete(text: original)
            await until { pairReview.session.results.count == 2 }
            precondition(pairReview.session.includesLocalCandidate && pairReview.session.warnings[.gemini] == .both)
            precondition(pairReview.session.warnings[.apple] == nil)
            try pairReview.checkAdopted(nil)
            pairReview.session.choose(.gemini)
            try pairReview.checkAdopted(.gemini)
            print("\(surface): timing, stale results, explicit adoption, literal warnings in both engines PASS")
        }
        print("OpenAI complete results auto-applied on app send/receive and keyboard send/receive; changed URL/handles still required confirmation PASS")
        try diagnostics(root: root)
    }

    private actor RequestCount {
        var value = 0
        func increment() { value += 1 }
    }

    private struct OfflineWire: APIHTTPTransport {
        let status: Int
        let body: Data
        let count: RequestCount
        var chunkSize = 1
        func perform(_ request: URLRequest, trace: TranslationTrace?,
                     onHeaders: @escaping @Sendable (HTTPURLResponse) async throws -> Void,
                     onChunk: @escaping @Sendable (Data) async throws -> Void) async throws {
            await count.increment()
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type":"text/event-stream"])!
            try await onHeaders(response)
            var offset = 0
            while offset < body.count {
                try Task.checkCancellation()
                let end = min(body.count, offset + chunkSize)
                try await onChunk(body.subdata(in: offset..<end))
                offset = end
            }
        }
    }

    private static func event(_ value: [String: Any]) throws -> Data {
        var result = Data("data: ".utf8)
        result.append(try JSONSerialization.data(withJSONObject: value))
        result.append(Data("\n\n".utf8))
        return result
    }

    private static func openAIRequest() throws -> TranslationRequest {
        var settings = TranslationSettings()
        settings.selectedProvider = .openAI
        settings.source = .english
        settings.target = .chinese
        settings.providerConfigurations[AIProviderID.openAI.rawValue] = .init(modelID: APITranslationProvider.defaultOpenAIModelID)
        return try TranslationRequest(source: "Hello, have a nice day.", settings: settings)
    }

    private static func openAIProtocolAndSettings() async throws {
        let key = "offline-openai-key-not-real"
        let request = try openAIRequest()
        let api = APITranslationProvider(provider: .openAI, configuration: request.settings.providerConfiguration,
                                         fastMode: true, credential: key)
        let outgoing = try api.makeRequest(request)
        precondition(outgoing.url?.absoluteString == "https://api.openai.com/v1/responses")
        precondition(outgoing.value(forHTTPHeaderField: "Authorization") == "Bearer " + key)
        precondition(outgoing.url?.absoluteString.contains(key) == false)
        let body = try JSONSerialization.jsonObject(with: outgoing.httpBody!) as! [String: Any]
        precondition(body["model"] as? String == "gpt-6-luna")
        precondition(body["store"] as? Bool == false && body["stream"] as? Bool == true)
        precondition((body["reasoning"] as? [String: String])?["effort"] == "none")
        precondition((body["tools"] as? [Any])?.isEmpty == true && body["tool_choice"] as? String == "none")
        precondition(body["max_output_tokens"] as? Int == 16384)

        var stream = try event(["type":"response.output_text.delta", "delta":"你好，祝你今天愉快。"])
        let output: [[String: Any]] = [["type":"message", "status":"completed",
            "content":[["type":"output_text", "text":"你好，祝你今天愉快。"]]]]
        stream.append(try event(["type":"response.completed", "response":["status":"completed", "output":output]]))
        let count = RequestCount()
        let translated = try await APITranslationProvider(provider: .openAI,
            configuration: request.settings.providerConfiguration, fastMode: true, credential: key,
            transport: OfflineWire(status: 200, body: stream, count: count)).translate(request)
        let requestCount = await count.value
        precondition(translated.text == "你好，祝你今天愉快。" && requestCount == 1)

        var partial = try event(["type":"response.output_text.delta", "delta":"不完整"])
        partial.append(Data("data: [DONE]\n\n".utf8))
        do {
            _ = try await APITranslationProvider(provider: .openAI,
                configuration: request.settings.providerConfiguration, fastMode: true, credential: key,
                transport: OfflineWire(status: 200, body: partial, count: RequestCount(), chunkSize: 2)).translate(request)
            preconditionFailure("OpenAI partial stream was accepted")
        } catch APIProviderFailure.incompleteResponse {}
        for (status, expected) in [(401, APIProviderFailure.invalidCredential),
                                   (403, .permissionDenied), (429, .quotaExceeded)] {
            do {
                _ = try await APITranslationProvider(provider: .openAI,
                    configuration: request.settings.providerConfiguration, fastMode: true, credential: key,
                    transport: OfflineWire(status: status, body: Data("{}".utf8), count: RequestCount())).translate(request)
                preconditionFailure("HTTP failure was accepted")
            } catch let failure as APIProviderFailure { precondition(failure == expected) }
        }

        let privateQuery = APIProviderCredentials.query(.openAI, shared: false)
        let sharedQuery = APIProviderCredentials.query(.openAI, shared: true)
        precondition(privateQuery[kSecAttrAccessGroup] as? String == APIProviderCredentials.privateAccessGroup)
        precondition(sharedQuery[kSecAttrAccessGroup] as? String == APIProviderCredentials.sharedAccessGroup)
        precondition(privateQuery[kSecAttrService] as? String != sharedQuery[kSecAttrService] as? String)
        precondition(privateQuery[kSecAttrSynchronizable] as? Bool == false)
        precondition(sharedQuery[kSecAttrSynchronizable] as? Bool == false)

        let old = Data(#"{"selectedProvider":"gemini"}"#.utf8)
        let oldSettings = try JSONDecoder().decode(TranslationSettings.self, from: old)
        precondition(oldSettings.selectedProvider == .gemini)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aict97-settings-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SharedStore(directory: root, prefersFirebaseGemini: true)
        var selected = TranslationSettings()
        selected.selectedProvider = .openAI
        selected.providerConfigurations[AIProviderID.openAI.rawValue] = .init(modelID: "gpt-6.1-terra", allowKeyboard: true)
        try store.saveSettings(selected)
        let reloaded = try store.settings()
        precondition(reloaded.selectedProvider == .openAI)
        precondition(reloaded.providerConfiguration.modelID == "gpt-6.1-terra" && reloaded.providerConfiguration.allowKeyboard)
        print("OpenAI request headers/body, one-byte SSE, 401/403/429, incomplete stream, settings migration and Keychain groups PASS")
    }

    @MainActor static func modelOutput() async throws {
        for (source, target, output) in [
            ("花", TranslationLanguage.japanese, "花"), ("山", .japanese, "山"),
            ("雨", .japanese, "雨"), ("吃饭", .japanese, "吃饭"), ("吃饭", .japanese, "食事をする"),
            ("你好", .thai, "สวัสดี"), ("你好", .english, "Hello"),
            ("สวัสดี", .chinese, "你好"), ("สวัสดี", .chinese, "สวัสดี"),
            ("สวัสดี", .chinese, " \nThai\n\n你好  "), ("上海", .japanese, "上海"),
            ("你好", .english, "你好")
        ] {
            var settings = TranslationSettings()
            settings.selectedProvider = .gemini
            settings.target = target
            let request = try TranslationRequest(source: source, settings: settings)
            var calls = 0
            let response = try await GeminiTranslationOutput.translate(request) { _ in
                calls += 1
                return .init(text: output, modelVersion: nil, totalTokenCount: nil)
            }
            precondition(calls == 1 && response.text.utf8.elementsEqual(output.utf8))
            let result = try TranslationResult(requestID: request.id, text: response.text)
            let preview = try KeyboardDraftTranslation.preparePreview(result, for: request)
            precondition(preview.text.utf8.elementsEqual(output.utf8))
        }
        let request = try TranslationRequest(source: "https://example.com/a @public_test", settings: .init())
        precondition(TranslationOutputValidation.literalWarning("https://example.com/b @public_test", for: request) == .links)
        precondition(TranslationOutputValidation.literalWarning("https://example.com/a @Public_test", for: request) == .handles)
        precondition(TranslationOutputValidation.literalWarning(
            "https://example.com/a @public_test @public_test", for: request) == .handles)
        precondition(TranslationOutputValidation.literalWarning("https://example.com/a @public_test", for: request) == nil)
        var calls = 0
        do {
            _ = try await GeminiTranslationOutput.translate(request) { _ in
                calls += 1
                return .init(text: " \n ", modelVersion: nil, totalTokenCount: nil)
            }
            preconditionFailure("Empty response was accepted")
        } catch TranslationFailure.emptyOutput { precondition(calls == 1) }
        calls = 0
        do {
            _ = try await GeminiTranslationOutput.translate(request) { _ in
                calls += 1
                throw URLError(.notConnectedToInternet)
            }
            preconditionFailure("Network error was accepted")
        } catch is URLError { precondition(calls == 1) }
        print("Public multilingual samples, unchanged/unaltered results, link/handle comparison and single-attempt empty/network handling PASS")
    }

    static func diagnostics(root: URL) throws {
        let store = try SharedStore(directory: root.appendingPathComponent("diagnostics"))
        let id = UUID()
        let url = store.directory.appendingPathComponent("translation-timings.json")
        let old = """
        [{"requestID":"\(id)","provider":"gemini","recordedAt":\(Date().timeIntervalSinceReferenceDate),"status":"succeeded","elapsedMilliseconds":{},"geminiUsage":{"prompt":7,"output":3,"thinking":0,"total":10,"responses":1}}]
        """
        try Data(old.utf8).write(to: url)
        let decoded = try TranslationDiagnostics.recent(store: store)
        precondition(decoded.count == 1 && decoded[0].candidate == nil && decoded[0].geminiUsage?.total == 10)

        let trace = TranslationTrace(requestID: id, provider: .gemini)
        trace.beginGeminiAttempt()
        trace.addGeminiUsage(prompt: 12, output: 6, thinking: 0, total: 18, completeResponse: true)
        trace.beginGeminiAttempt()
        trace.recordGeminiCorrection(.cancelled)
        trace.recordCandidate(.init(offerMilliseconds: 3001, openedMilliseconds: 3010, geminiStatus: .cancelled,
                                    appleStatus: .succeeded, selected: .apple, applied: true))
        try TranslationDiagnostics.save(trace.finish(status: .succeeded), store: store)
        let updated = try TranslationDiagnostics.recent(store: store)
        precondition(updated.count == 1 && updated[0].geminiUsageMetadata?.metadataComplete == false)
        precondition(updated[0].geminiUsageMetadata?.thinking == nil && updated[0].candidate?.applied == true)
        precondition(updated[0].geminiUsageMetadata?.knownTotal == nil)
        struct ReadableByBuild91: Decodable { let geminiUsage: GeminiTokenUsage? }
        let rollback = try JSONDecoder().decode([ReadableByBuild91].self, from: Data(contentsOf: url))
        precondition(rollback.count == 1 && rollback[0].geminiUsage == nil)
        let unknown = TranslationTrace(requestID: UUID(), provider: .gemini)
        unknown.beginGeminiAttempt()
        let missing = unknown.finish(status: .failed)
        precondition(missing.geminiUsageMetadata?.total == nil && missing.geminiUsageMetadata?.metadataComplete == false)
        // Change only the previous record timestamp, keeping Build 91's wire shape.
        var oldRecord = try JSONSerialization.jsonObject(with: Data(old.utf8)) as! [[String: Any]]
        oldRecord[0]["recordedAt"] = Date().addingTimeInterval(-86_401).timeIntervalSinceReferenceDate
        try JSONSerialization.data(withJSONObject: oldRecord).write(to: url)
        let beforeSave = try TranslationDiagnostics.recent(store: store)
        precondition(beforeSave.isEmpty)
        for _ in 0..<33 {
            try TranslationDiagnostics.save(unknownOrPlaceholder(), store: store)
        }
        let retained = try TranslationDiagnostics.recent(store: store)
        precondition(retained.count == 32)
        let excluded = try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        if ProcessInfo.processInfo.environment["AICT_REQUIRE_BACKUP_ATTRIBUTE"] == "1" {
            precondition(excluded == true, "Backup exclusion was not observable at \(url.path)")
        }
        let serialized = try String(contentsOf: url, encoding: .utf8)
        precondition(!serialized.contains("\"source\"") && !serialized.contains("\"text\"") && !serialized.contains("documentID") && !serialized.contains("characterCount"))
        print("Legacy telemetry, partial/unknown tokens, single record, 32-item cap and 24-hour expiry PASS")
        print(excluded == true ? "Backup exclusion after repeated writes PASS" : "Backup exclusion readback NOT RUN (host filesystem)")
    }

    private static func unknownOrPlaceholder() -> TranslationTimingRecord {
        TranslationTrace(requestID: UUID(), provider: .gemini).finish(status: .failed)
    }
}
