import Foundation
#if canImport(Network)
import Network
#endif

public enum AIProviderID: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case chatGPT, openAI, gemini, grok, doubao, appleLocal, groq120B, groq20B, geminiHydrogen
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .chatGPT: "ChatGPT"
        case .openAI: "OpenAI"
        case .gemini: "Gemini"
        case .geminiHydrogen: "Gemini 4 Hydrogen"
        case .appleLocal: "Apple 本地翻译"
        case .grok: "Grok"
        case .doubao: "豆包 · 火山方舟"
        case .groq120B: "Groq GPT-OSS 120B"
        case .groq20B: "Groq GPT-OSS 20B"
        }
    }

    /// Remote third-party AI engines send user-submitted text to an external provider
    /// and require explicit privacy disclosure consent before the first request.
    public var requiresThirdPartyAIConsent: Bool {
        self != .appleLocal
    }

}

/// The old model and keyboard-grant fields stay decodable so settings written by earlier builds can migrate.
public struct APIProviderConfiguration: Codable, Equatable, Sendable {
    public var modelID: String
    public var selectedModelID: String?
    public var allowKeyboard: Bool

    public init(modelID: String = "", allowKeyboard: Bool = true, selectedModelID: String? = nil) {
        self.modelID = modelID
        self.allowKeyboard = allowKeyboard
        self.selectedModelID = selectedModelID
    }

    private enum CodingKeys: CodingKey { case modelID, allowKeyboard, selectedModelID }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        modelID = try values.decodeIfPresent(String.self, forKey: .modelID) ?? ""
        allowKeyboard = try values.decodeIfPresent(Bool.self, forKey: .allowKeyboard) ?? true
        selectedModelID = try values.decodeIfPresent(String.self, forKey: .selectedModelID)
    }
}

public enum APIProviderFailure: Error, LocalizedError, Equatable, Sendable {
    case credentialMissing, invalidCredential, permissionDenied, quotaExceeded, modelUnavailable
    case unsupportedProvider, malformedResponse, incompleteResponse, refused, unsafeCredential, network, timeout
    case http(Int), keychainUnavailable
    public var errorDescription: String? {
        switch self {
        case .credentialMissing: "服务未连接。请在主 App 输入自己的 API Key；原文保留。"
        case .invalidCredential: "API 凭证无效或已撤销，请重新连接；原文保留。"
        case .permissionDenied: "API 权限不足。请检查密钥限制、项目/地区及模型访问权限；原文保留。"
        case .quotaExceeded: "API 额度不足或触及速率限制。请检查服务商控制台；不会自动充值或切换服务。"
        case .modelUnavailable: "所选模型不可用或尚未选择。请核对 API Key 所属项目的模型权限。"
        case .unsupportedProvider: "该入口不支持此服务；原文保留。"
        case .malformedResponse: "服务返回格式异常，未使用该结果；原文保留。"
        case .incompleteResponse: "译文未完整返回或达到输出限制，已阻止插入；原文保留。"
        case .refused: "服务拒绝了这次请求，未生成可用译文；原文保留。"
        case .unsafeCredential: "API Key 格式无效，请只填写密钥，不要填写网址、Bearer 前缀或换行。"
        case .network: "网络请求未完成。连接恢复后请手动重试；原文保留。"
        case .timeout: "翻译请求超时。请手动重试；原文保留。"
        case .http(let status): "服务返回 HTTP \(status)，翻译未完成；原文保留。"
        case .keychainUnavailable: "安全凭证存储不可用，请解锁设备或检查本 App 签名；未连接服务。"
        }
    }
    /// Parse only bounded, recognized error codes. Raw messages/bodies never leave this classifier.
    public static func response(status: Int, body: Data) -> Self {
        guard body.count <= 16_384, let object = try? JSONSerialization.jsonObject(with:body) as? [String:Any] else { return self.status(status) }
        let error = object["error"] as? [String:Any] ?? object
        var codes = [error["code"] as? String, error["status"] as? String].compactMap { $0?.lowercased() }
        for detail in error["details"] as? [[String:Any]] ?? [] { if let reason = detail["reason"] as? String { codes.append(reason.lowercased()) } }
        if codes.contains(where: { ["quotaexceeded", "quotaexceedederror", "insufficient_quota", "resource_exhausted", "insufficientbalance", "insufficientbalanceerror", "accountoverdueerror", "rate_limit_exceeded", "credits_exhausted"].contains($0) || $0.hasPrefix("quotaexceeded.") }) { return .quotaExceeded }
        if codes.contains(where: { ["api_key_invalid", "invalid_api_key", "unauthenticated", "authenticationerror"].contains($0) }) { return .invalidCredential }
        return self.status(status)
    }
    public static func status(_ code: Int) -> Self {
        switch code { case 401: .invalidCredential; case 403: .permissionDenied; case 402, 429: .quotaExceeded; case 404: .modelUnavailable; default: .http(code) }
    }
}

/// Injectable byte transport. Its production implementation refuses redirects, cookies and caches.
public protocol APIHTTPTransport: Sendable {
    func perform(_ request: URLRequest, trace: TranslationTrace?,
                 onHeaders: @escaping @Sendable (HTTPURLResponse) async throws -> Void,
                 onChunk: @escaping @Sendable (Data) async throws -> Void) async throws
}

private final class APINetworkDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let trace: TranslationTrace?
    init(trace: TranslationTrace?) { self.trace = trace }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let durations = metrics.transactionMetrics.compactMap { item -> Double? in
            guard let start = item.connectStartDate, let end = item.connectEndDate else { return nil }
            return max(0, end.timeIntervalSince(start) * 1000)
        }
        if !durations.isEmpty { trace?.connection(milliseconds: durations.reduce(0, +)) }
        if trace != nil {
            func duration(_ start: Date?, _ end: Date?) -> Double? {
                guard let start, let end, end > start else { return nil }
                return end.timeIntervalSince(start) * 1000
            }
            let transaction = metrics.transactionMetrics.last
            if let transaction {
                let proto = transaction.networkProtocolName
                var timestamps: [TranslationTracePhase: Date] = [:]
                func add(_ first: TranslationTracePhase, _ last: TranslationTracePhase, _ start: Date?, _ end: Date?) {
                    if let start, let end, end > start {
                        timestamps[first] = start
                        timestamps[last] = end
                    }
                }
                if !transaction.isReusedConnection {
                    add(.dnsStarted, .dnsEnded, transaction.domainLookupStartDate, transaction.domainLookupEndDate)
                    add(.connectStarted, .connectEnded, transaction.connectStartDate, transaction.connectEndDate)
                    add(.tlsStarted, .tlsEnded, transaction.secureConnectionStartDate, transaction.secureConnectionEndDate)
                    if let proto, ["h2", "h2c", "http/1.0", "http/1.1"].contains(proto) {
                        add(.tcpStarted, .tcpEnded, transaction.connectStartDate,
                            transaction.secureConnectionStartDate ?? transaction.connectEndDate)
                    }
                }
                trace?.recordCloudSystemPhases(timestamps, protocolName: proto)
                if transaction.isCellular { trace?.recordCloudNetwork(.cellular, source: "task_metrics") }
            }
            trace?.recordCloudHTTP(.init(
                connectionReused: transaction?.isReusedConnection,
                transactionCount: metrics.transactionMetrics.count,
                dnsMilliseconds: transaction?.isReusedConnection == true ? nil
                    : duration(transaction?.domainLookupStartDate, transaction?.domainLookupEndDate),
                tlsMilliseconds: transaction?.isReusedConnection == true ? nil
                    : duration(transaction?.secureConnectionStartDate, transaction?.secureConnectionEndDate),
                requestSentToResponseMilliseconds: duration(transaction?.requestEndDate, transaction?.responseStartDate)
            ), requestStarted: transaction?.requestStartDate, requestSent: transaction?.requestEndDate,
               responseStarted: transaction?.responseStartDate)
            trace?.cloudMetricsCollected()
        }
    }
}

public struct OfficialAPIHTTPTransport: APIHTTPTransport {
    public init() {}
    private static let openAISession = makeSession(trace: nil)
    private static let geminiSession = makeSession(trace: nil)
    #if canImport(Network)
    private static let pathMonitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue(label: "aict.openai.path", qos: .utility))
        return monitor
    }()
    #endif

    private static func makeSession(trace: TranslationTrace?) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        config.httpShouldSetCookies = false; config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: APINetworkDelegate(trace: trace), delegateQueue: nil)
    }

    public func perform(_ request: URLRequest, trace: TranslationTrace?,
                        onHeaders: @escaping @Sendable (HTTPURLResponse) async throws -> Void,
                        onChunk: @escaping @Sendable (Data) async throws -> Void) async throws {
        let openAI = request.url?.scheme == "https" && request.url?.host == "api.openai.com"
            && request.url?.path == "/v1/responses"
        let gemini = request.url?.scheme == "https" && request.url?.host == "generativelanguage.googleapis.com"
            && request.httpMethod == "POST"
        let pooled = openAI || gemini
        let session = openAI ? Self.openAISession : gemini ? Self.geminiSession : Self.makeSession(trace: trace)
        #if canImport(Network)
        if pooled, trace != nil {
            let path = Self.pathMonitor.currentPath
            if path.status == .satisfied {
                if path.usesInterfaceType(.wifi) { trace?.recordCloudNetwork(.wifi, source: "system_path_snapshot") }
                else if path.usesInterfaceType(.cellular) { trace?.recordCloudNetwork(.cellular, source: "system_path_snapshot") }
            }
        }
        #endif
        defer { if !pooled { session.invalidateAndCancel() } }
        do {
            // The task delegate owns only this request's trace. Cancelling one
            // request must never invalidate the session used by other requests.
            let (bytes, response) = try await session.bytes(
                for: request, delegate: pooled ? APINetworkDelegate(trace: trace) : nil
            )
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw APIProviderFailure.malformedResponse }
            try await onHeaders(http)
            var chunk = Data()
            var firstByte = true
            for try await byte in bytes {
                if pooled, firstByte {
                    firstByte = false
                    trace?.mark(.firstResponseByte)
                }
                try Task.checkCancellation(); chunk.append(byte)
                if chunk.count >= 8_192 {
                    try await onChunk(chunk); chunk.removeAll(keepingCapacity: true)
                }
            }
            if !chunk.isEmpty { try await onChunk(chunk) }
        } catch is CancellationError { throw CancellationError() }
        catch let failure as APIProviderFailure { throw failure }
        catch let e as URLError {
            if pooled { trace?.recordCloudTransportFailure(e.code) }
            if e.code == .cancelled { throw CancellationError() }
            throw e.code == .timedOut ? APIProviderFailure.timeout : .network
        } catch { throw APIProviderFailure.network }
    }
}

actor APIBodyCollector {
    private var body = Data()
    private var status: Int = 0
    func headers(_ response: HTTPURLResponse) throws {
        status = response.statusCode
        if (200..<300).contains(status) {
            guard response.value(forHTTPHeaderField: "Content-Type")?
                .split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() == "application/json" else {
                throw APIProviderFailure.malformedResponse
            }
        }
    }
    func append(_ chunk: Data) throws {
        let limit = (200..<300).contains(status) ? 1_000_000 : 16_384
        guard body.count + chunk.count <= limit else {
            throw (200..<300).contains(status) ? APIProviderFailure.malformedResponse : .response(status:status,body:body)
        }
        body.append(chunk)
    }
    func result() throws -> Data {
        guard (200..<300).contains(status) else { throw APIProviderFailure.response(status:status,body:body) }
        return body
    }
}

/// One buffered JSON response from the selected official API. No retries or provider fallback.
public struct APITranslationProvider: TranslationProvider {
    public static let defaultOpenAIModelID = "gpt-6-luna"
    public static let geminiModelID = "gemini-3.5-flash-lite"

    public var displayName: String { provider.displayName }
    private let provider: AIProviderID
    private let credential: String
    private let trace: TranslationTrace?
    private let transport: any APIHTTPTransport

    public init(provider: AIProviderID, credential: String, trace: TranslationTrace? = nil,
                transport: any APIHTTPTransport = OfficialAPIHTTPTransport()) {
        self.provider = provider
        self.credential = credential
        self.trace = trace
        self.transport = transport
        trace?.protectCredential(credential)
    }

    static func modelID(for provider: AIProviderID) -> String? {
        switch provider {
        case .openAI: defaultOpenAIModelID
        case .gemini: geminiModelID
        default: nil
        }
    }

    static func resolvedModel(for provider: AIProviderID, selected: String?) -> String? {
        if let selected, (try? modelProfile(selected, for: provider)) != nil { return selected }
        return modelID(for: provider)
    }

    private static func modelProfile(_ model: String, for provider: AIProviderID) throws -> String {
        switch provider {
        case .gemini:
            switch model {
            case "gemini-3.5-flash-lite": return "MINIMAL"
            case "gemini-4-hydrogen", "gemini-4-carbon", "gemini-4-neon", "gemini-3.8-flash": return "LOW"
            default: break
            }
        case .openAI:
            // These official Responses text families have explicit, compatible reasoning settings.
            let families = [
                "gpt-6.3-astra": "low", "gpt-6.2-astra": "low", "gpt-6.2-sol": "low",
                "gpt-6.1-sol": "low", "gpt-6-astra": "low", "gpt-6.1-terra": "none",
                "gpt-6-sol": "none", "gpt-6-luna": "none"
            ]
            let base = model.replacingOccurrences(of: #"-[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, with: "", options: .regularExpression)
            if let effort = families[base] { return effort }
        default: throw APIProviderFailure.unsupportedProvider
        }
        throw APIProviderFailure.modelUnavailable
    }

    static func catalogPage(_ data: Data, for provider: AIProviderID) throws -> (models: [String], next: String?) {
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = payload[provider == .gemini ? "models" : "data"] as? [[String: Any]]
        else { throw APIProviderFailure.malformedResponse }
        let models = entries.compactMap { entry -> String? in
            if provider == .gemini {
                guard let name = entry["name"] as? String, name.hasPrefix("models/"),
                      (entry["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true
                else { return nil }
                return String(name.dropFirst("models/".count))
            }
            return entry["id"] as? String
        }.filter { (try? modelProfile($0, for: provider)) != nil }
        let next = provider == .gemini ? payload["nextPageToken"] as? String : nil
        return (models, next?.isEmpty == false ? next : nil)
    }

    /// The project-scoped catalog does not issue billable generation probes.
    func availableTextModels() async throws -> [String] {
        try Self.validateCredential(credential)
        guard Self.modelID(for: provider) != nil else { throw APIProviderFailure.unsupportedProvider }
        let endpoint = provider == .gemini
            ? "https://generativelanguage.googleapis.com/v1beta/models" : "https://api.openai.com/v1/models"
        var models = Set<String>()
        var pageToken: String?
        var seen = Set<String>()
        repeat {
            var url = URLComponents(string: endpoint)!
            if provider == .gemini {
                url.queryItems = [.init(name: "pageSize", value: "100")]
                if let pageToken { url.queryItems?.append(.init(name: "pageToken", value: pageToken)) }
            }
            guard let address = url.url else { throw APIProviderFailure.malformedResponse }
            var request = URLRequest(url: address, timeoutInterval: 20)
            authorize(&request)
            let collector = APIBodyCollector()
            try await transport.perform(request, trace: nil, onHeaders: { try await collector.headers($0) },
                                        onChunk: { try await collector.append($0) })
            let page = try Self.catalogPage(try await collector.result(), for: provider)
            models.formUnion(page.models)
            if let next = page.next {
                guard next.utf8.count <= 2048, seen.count < 20, seen.insert(next).inserted else {
                    throw APIProviderFailure.malformedResponse
                }
            }
            pageToken = page.next
        } while pageToken != nil
        return models.sorted()
    }

    private func authorize(_ request: inout URLRequest) {
        if provider == .openAI { request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization") }
        else { request.setValue(credential, forHTTPHeaderField: "x-goog-api-key") }
    }

    public static func validateCredential(_ credential: String) throws {
        guard !credential.isEmpty else { throw APIProviderFailure.credentialMissing }
        guard (8...4096).contains(credential.utf8.count),
              credential.utf8.allSatisfy({ (33...126).contains($0) }),
              !credential.lowercased().hasPrefix("bearer"), !credential.contains("://") else {
            throw APIProviderFailure.unsafeCredential
        }
    }

    static func effectiveModel(for input: TranslationRequest) -> String {
        if let override = input.modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            return override
        }
        return input.settings.providerConfiguration.modelID
    }

    public func makeRequest(_ input: TranslationRequest) throws -> URLRequest {
        try Self.validateCredential(credential)
        guard input.settings.selectedProvider == provider else { throw TranslationFailure.wrongRequest }
        let model = Self.effectiveModel(for: input)
        let effort = try Self.modelProfile(model, for: provider)
        let url: URL
        let body: [String: Any]
        if provider == .openAI {
            url = URL(string: "https://api.openai.com/v1/responses")!
            body = ["model": model, "input": [["role": "user", "content": input.cloudTranslationPrompt]],
                    "store": false, "stream": false, "reasoning": ["effort": effort],
                    "service_tier": "default", "tools": [], "tool_choice": "none", "max_output_tokens": 16384]
        } else {
            url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!
            let geminiPrompt = input.geminiTranslationPrompt
            var generationConfig: [String: Any] = ["thinkingConfig": ["thinkingLevel": effort]]
            if model == Self.geminiModelID { generationConfig["temperature"] = 0.1 }
            body = [
                "systemInstruction": ["parts": [["text": geminiPrompt.systemInstruction]]],
                "contents": [["role": "user", "parts": [["text": geminiPrompt.userContent]]]],
                "generationConfig": generationConfig
            ]
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        authorize(&request)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    public func translate(_ input: TranslationRequest) async throws -> TranslationResult {
        try input.validate()
        try Task.checkCancellation()
        let request = try makeRequest(input)
        let model = Self.effectiveModel(for: input)
        let effort = try Self.modelProfile(model, for: provider)
        trace?.modelParameters(.init(reasoningEffort: effort.lowercased(), verbosity: nil))
        trace?.markCloud(.requestBodyReady)
        trace?.selectedModel(model)
        trace?.mark(.requestPrepared)
        trace?.mark(.authorizationReady)
        if provider == .openAI {
            trace?.recordOpenAIRequestTier("default")
            trace?.beginOpenAIRequest()
        } else {
            trace?.beginGeminiAttempt()
        }
        let collector = APIBodyCollector()
        trace?.mark(.networkStarted)
        try await transport.perform(request, trace: trace, onHeaders: { response in
            trace?.mark(.headersReceived)
            trace?.http(status: response.statusCode, requestID:
                response.value(forHTTPHeaderField: "x-request-id") ?? response.value(forHTTPHeaderField: "x-goog-request-id"))
            trace?.recordCloudHeaders(processing: response.value(forHTTPHeaderField: "openai-processing-ms"),
                                       serverTiming: response.value(forHTTPHeaderField: "server-timing"))
            try await collector.headers(response)
        }, onChunk: { chunk in
            trace?.markCloud(.firstParserChunk)
            try await collector.append(chunk)
        })
        try Task.checkCancellation()
        trace?.mark(.responseCompleted)
        let data = try await collector.result()
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw APIProviderFailure.malformedResponse
        }
        let text = try provider == .openAI ? openAIText(payload) : geminiText(payload, source: input.source)
        try Task.checkCancellation()
        let result = try TranslationResult(requestID: input.id, text: text, provider: "\(displayName) · \(model)")
        trace?.mark(.firstText)
        trace?.mark(.parsed)
        if provider == .openAI {
            try TranslationOutputValidation.validate(text, for: input)
            trace?.markCloud(.translationValidated)
        } else {
            try TranslationOutputValidation.validateGeminiOutput(text, for: input)
            trace?.markCloud(.translationValidated)
        }
        return result
    }

    private func openAIText(_ payload: [String: Any]) throws -> String {
        let tiers = ["default", "standard", "fast", "priority", "flex", "scale", "ultrafast"]
        let status = (payload["status"] as? String).flatMap {
            ["queued", "in_progress", "completed", "incomplete", "failed", "cancelled"].contains($0) ? $0 : nil
        }
        let usage = payload["usage"] as? [String: Any]
        let inputDetails = usage?["input_tokens_details"] as? [String: Any]
        let outputDetails = usage?["output_tokens_details"] as? [String: Any]
        var diagnostic = OpenAIResponseDiagnostic()
        diagnostic.serviceTier = (payload["service_tier"] as? String).flatMap { tiers.contains($0) ? $0 : nil }
        diagnostic.inputTokens = usage?["input_tokens"] as? Int
        diagnostic.outputTokens = usage?["output_tokens"] as? Int
        diagnostic.cachedInputTokens = inputDetails?["cached_tokens"] as? Int
        diagnostic.reasoningTokens = outputDetails?["reasoning_tokens"] as? Int
        trace?.recordOpenAIResponse(diagnostic, status: status)
        trace?.recordOpenAIReturnedModel(payload["model"] as? String)

        guard status == "completed", payload["error"] == nil || payload["error"] is NSNull,
              payload["incomplete_details"] == nil || payload["incomplete_details"] is NSNull,
              let output = payload["output"] as? [[String: Any]] else { throw APIProviderFailure.incompleteResponse }
        var text = ""
        for item in output {
            if item["type"] as? String == "reasoning" { continue }
            guard item["type"] as? String == "message", item["status"] as? String == "completed",
                  let parts = item["content"] as? [[String: Any]] else { throw APIProviderFailure.refused }
            for part in parts {
                guard part["type"] as? String == "output_text", let fragment = part["text"] as? String else {
                    throw APIProviderFailure.refused
                }
                text += fragment
            }
        }
        return text
    }

    private func geminiText(_ payload: [String: Any], source: String) throws -> String {
        if let feedback = payload["promptFeedback"] as? [String: Any], feedback["blockReason"] != nil {
            throw APIProviderFailure.refused
        }
        guard let candidates = payload["candidates"] as? [[String: Any]], candidates.count == 1,
              let candidate = candidates.first, (candidate["index"] as? Int ?? 0) == 0 else {
            throw APIProviderFailure.malformedResponse
        }
        let reason = candidate["finishReason"] as? String
        guard reason == "STOP" else {
            if reason == nil || reason == "MAX_TOKENS" { throw APIProviderFailure.incompleteResponse }
            throw APIProviderFailure.refused
        }
        guard let content = candidate["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else { throw APIProviderFailure.malformedResponse }
        var text = ""
        for part in parts {
            guard part["functionCall"] == nil, part["executableCode"] == nil, part["codeExecutionResult"] == nil else {
                throw APIProviderFailure.refused
            }
            if part["thought"] as? Bool == true { continue }
            if let fragment = part["text"] as? String { text += fragment }
        }
        if let model = payload["modelVersion"] as? String, model.hasPrefix("gemini-") { trace?.selectedModel(model) }
        if let usage = payload["usageMetadata"] as? [String: Any] {
            trace?.addGeminiUsage(prompt: usage["promptTokenCount"] as? Int, output: usage["candidatesTokenCount"] as? Int,
                                  thinking: usage["thoughtsTokenCount"] as? Int, total: usage["totalTokenCount"] as? Int,
                                  completeResponse: true)
        }
        if source.contains("<") || source.contains(">") || source.contains("&") {
            text = text
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;", with: "&")
        }
        return text
    }
}
