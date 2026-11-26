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

}

/// Public model metadata only. A successful catalog response is not a quota or translation test.
public struct APIModelDescriptor: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let reasoningEfforts: [String]
    public init(id: String, name: String? = nil, reasoningEfforts: [String] = []) {
        self.id = id; self.name = name ?? id; self.reasoningEfforts = reasoningEfforts
    }
}

public struct APIProviderConfiguration: Codable, Equatable, Sendable {
    public var modelID: String
    public var allowKeyboard: Bool
    /// Whitelisted capabilities returned by the provider catalog. Never inferred from a model's size.
    public var reasoningEfforts: [String]
    public init(modelID: String = "", allowKeyboard: Bool = false, reasoningEfforts: [String] = []) {
        self.modelID = modelID; self.allowKeyboard = allowKeyboard; self.reasoningEfforts = reasoningEfforts
    }
    public init(model: APIModelDescriptor, allowKeyboard: Bool = false) {
        self.init(modelID: model.id, allowKeyboard: allowKeyboard, reasoningEfforts: model.reasoningEfforts)
    }
    private enum CodingKeys: CodingKey { case modelID, allowKeyboard, reasoningEfforts }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modelID = try c.decodeIfPresent(String.self, forKey: .modelID) ?? ""
        allowKeyboard = try c.decodeIfPresent(Bool.self, forKey: .allowKeyboard) ?? false
        reasoningEfforts = try c.decodeIfPresent([String].self, forKey: .reasoningEfforts) ?? []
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
        case .modelUnavailable: "所选模型不可用或尚未选择。请更新模型列表并重新选择；不会切换其他模型。"
        case .unsupportedProvider: "该入口不支持此服务，请使用既有 ChatGPT 官方授权。"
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

/// OpenAI's validated terminal event ends this stream without draining the HTTP body.
private enum APIStreamEnd: Error {
    case openAICompleted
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
        if task.originalRequest?.url?.host == "api.openai.com" {
            func duration(_ start: Date?, _ end: Date?) -> Double? {
                guard let start, let end, end >= start else { return nil }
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
                trace?.recordOpenAISystemPhases(timestamps, protocolName: proto)
                if transaction.isCellular { trace?.recordOpenAINetwork(.cellular, source: "task_metrics") }
            }
            trace?.recordOpenAIHTTP(.init(
                connectionReused: transaction?.isReusedConnection,
                transactionCount: metrics.transactionMetrics.count,
                dnsMilliseconds: duration(transaction?.domainLookupStartDate, transaction?.domainLookupEndDate),
                tlsMilliseconds: duration(transaction?.secureConnectionStartDate, transaction?.secureConnectionEndDate),
                requestSentToResponseMilliseconds: duration(transaction?.requestEndDate, transaction?.responseStartDate)
            ), requestStarted: transaction?.requestStartDate, requestSent: transaction?.requestEndDate,
               responseStarted: transaction?.responseStartDate)
            trace?.openAIMetricsCollected()
        }
    }
}

public struct OfficialAPIHTTPTransport: APIHTTPTransport {
    public init() {}
    private static let openAISession = makeSession(trace: nil)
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
        let pooled = request.url?.scheme == "https" && request.url?.host == "api.openai.com"
            && request.url?.path == "/v1/responses"
        let session = pooled ? Self.openAISession : Self.makeSession(trace: trace)
        #if canImport(Network)
        if pooled {
            let path = Self.pathMonitor.currentPath
            if path.status == .satisfied {
                if path.usesInterfaceType(.wifi) { trace?.recordOpenAINetwork(.wifi, source: "system_path_snapshot") }
                else if path.usesInterfaceType(.cellular) { trace?.recordOpenAINetwork(.cellular, source: "system_path_snapshot") }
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
                if byte == 10 || chunk.count >= 1024 {
                    try await onChunk(chunk); chunk.removeAll(keepingCapacity: true)
                }
            }
            if !chunk.isEmpty { try await onChunk(chunk) }
        } catch let end as APIStreamEnd { throw end }
        catch is CancellationError { throw CancellationError() }
        catch let failure as APIProviderFailure { throw failure }
        catch let e as URLError {
            if pooled { trace?.recordOpenAITransportFailure(e.code) }
            if e.code == .cancelled { throw CancellationError() }
            throw e.code == .timedOut ? APIProviderFailure.timeout : .network
        } catch { throw APIProviderFailure.network }
    }
}

actor APIBodyCollector {
    private var body = Data()
    private var status: Int = 0
    func headers(_ code: Int) { status = code }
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

/// Direct official BYOK text APIs. There is no fallback, silent retry, browser token import or tool execution.
public struct APITranslationProvider: TranslationProvider {
    public var displayName: String { provider.displayName }
    private let provider: AIProviderID
    private let configuration: APIProviderConfiguration
    private let fastMode: Bool
    private let credential: String
    private let transport: any APIHTTPTransport
    private let trace: TranslationTrace?
    public init(provider: AIProviderID, configuration: APIProviderConfiguration, fastMode: Bool,
                credential: String, trace: TranslationTrace? = nil,
                transport: any APIHTTPTransport = OfficialAPIHTTPTransport()) {
        self.provider = provider; self.configuration = configuration; self.fastMode = fastMode
        self.credential = credential; self.trace = trace; self.transport = transport
        trace?.protectCredential(credential)
    }
    public static func validateCredential(_ credential: String) throws {
        guard !credential.isEmpty else { throw APIProviderFailure.credentialMissing }
        guard credential.utf8.count >= 8, credential.utf8.count <= 4096,
              credential.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }),
              !credential.lowercased().hasPrefix("bearer"), !credential.contains("://") else {
            throw APIProviderFailure.unsafeCredential
        }
    }
    private static func validateModelID(_ model: String) throws {
        guard model.count <= 200, model.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil else {
            throw APIProviderFailure.modelUnavailable
        }
    }
    /// Ark data-plane API Keys do not authorize management-plane ListFoundationModels.
    /// These are deliberately a small documented catalog, not a fabricated /models call.
    public static let documentedDoubaoModels: [APIModelDescriptor] = [
        .init(id: "doubao-seed-2-0-mini-260428", name: "Doubao Seed 2.0 Mini · 260428 LTS"),
        .init(id: "doubao-seed-2-1-lite-260915", name: "Doubao Seed 2.1 Lite · 260915"),
        .init(id: "doubao-seed-2-1-pro-260915", name: "Doubao Seed 2.1 Pro · 260915")
    ]
    public static let openAIModels: [APIModelDescriptor] = [
        .init(id: "gpt-6-luna", name: "GPT-6 Luna"),
        .init(id: "gpt-6.1-terra", name: "GPT-6.1 Terra")
    ]
    public static let defaultOpenAIModelID = "gpt-6-luna"
    public static func models(provider: AIProviderID, credential: String,
                              transport: any APIHTTPTransport = OfficialAPIHTTPTransport()) async throws -> [APIModelDescriptor] {
        try validateCredential(credential); try Task.checkCancellation()
        if provider == .doubao { return documentedDoubaoModels }
        if provider == .openAI { return openAIModels }
        let path: String
        switch provider {
        case .gemini: path = "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000"
        case .grok: path = "https://api.x.ai/v1/language-models"
        default: throw APIProviderFailure.unsupportedProvider
        }
        var request = URLRequest(url: URL(string: path)!)
        request.timeoutInterval = 30; authenticate(&request, provider: provider, credential: credential)
        let bytes = try await collect(request, transport: transport)
        let object = try json(bytes)
        let list = object["models"] as? [[String: Any]] ?? []
        var result: [APIModelDescriptor] = []
        for item in list {
            let raw: String
            if provider == .gemini {
                guard (item["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true,
                      let name = item["name"] as? String, name.hasPrefix("models/") else { continue }
                raw = String(name.dropFirst(7))
                guard !["image", "tts", "audio", "live", "robotics"].contains(where: { raw.lowercased().contains($0) }) else { continue }
            } else {
                guard let name = item["id"] as? String,
                      (item["input_modalities"] as? [String])?.contains("text") == true,
                      (item["output_modalities"] as? [String])?.contains("text") == true else { continue }
                raw = name
            }
            guard (try? validateModelID(raw)) != nil else { continue }
            let capabilities = item["capabilities"] as? [String: Any]
            let efforts = (capabilities?["reasoning_effort"] as? [String] ?? []).filter { ["none", "minimal", "low", "medium", "high", "xhigh"].contains($0) }
            let name = (item["displayName"] as? String).flatMap { $0.count <= 128 ? $0 : nil } ?? raw
            if !result.contains(where: { $0.id == raw }) { result.append(.init(id: raw, name: name, reasoningEfforts: efforts)) }
        }
        guard !result.isEmpty else { throw APIProviderFailure.modelUnavailable }
        return result
    }
    /// Catalog/tokenization verification only. Never certifies translation quality or remaining credit.
    public static func verifyConnection(provider: AIProviderID, credential: String, modelID: String = "",
                                        transport: any APIHTTPTransport = OfficialAPIHTTPTransport()) async throws -> [APIModelDescriptor] {
        let catalog = try await models(provider: provider, credential: credential, transport: transport)
        let selected = modelID.isEmpty ? catalog[0].id : modelID
        try validateModelID(selected)
        guard catalog.contains(where: { $0.id == selected }) || (provider == .doubao && selected.hasPrefix("ep-")) else {
            throw APIProviderFailure.modelUnavailable
        }
        guard provider == .doubao else { return catalog }
        var request = URLRequest(url: URL(string: "https://ark.cn-beijing.volces.com/api/v3/tokenization")!)
        request.httpMethod = "POST"; request.timeoutInterval = 30
        authenticate(&request, provider: provider, credential: credential)
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model":selected, "text":"公开连接测试"])
        let body = try json(await collect(request, transport: transport))
        guard body["object"] as? String == "list", let data = body["data"] as? [[String: Any]], data.count == 1,
              data[0]["object"] as? String == "tokenization", data[0]["index"] as? Int == 0,
              let count = data[0]["total_tokens"] as? Int, count > 0 else { throw APIProviderFailure.malformedResponse }
        if selected.hasPrefix("ep-"), !catalog.contains(where: { $0.id == selected }) {
            return catalog + [.init(id: selected, name: "用户已校验的方舟接入点")]
        }
        return catalog
    }
    public func translate(_ input: TranslationRequest) async throws -> TranslationResult {
        try input.validate(); try Self.validateCredential(credential); try Task.checkCancellation()
        let request = try makeRequest(input)
        trace?.markOpenAI(.requestBodyReady)
        trace?.selectedModel(configuration.modelID); trace?.mark(.requestPrepared); trace?.mark(.authorizationReady)
        if provider == .openAI {
            trace?.recordOpenAIRequestTier("default")
            trace?.modelParameters(.init(reasoningEffort: "none", verbosity: nil))
        }
        let decoder = APIStreamAccumulator(provider: provider, trace: trace)
        trace?.mark(.networkStarted)
        if provider == .openAI { trace?.beginOpenAIRequest() }
        do {
            try await transport.perform(request, trace: trace, onHeaders: { headers in
                self.trace?.mark(.headersReceived)
                self.trace?.http(status: headers.statusCode, requestID: headers.value(forHTTPHeaderField: "x-request-id") ?? headers.value(forHTTPHeaderField: "x-goog-request-id"))
                self.trace?.recordOpenAIHeaders(processing: headers.value(forHTTPHeaderField: "openai-processing-ms"),
                                                serverTiming: headers.value(forHTTPHeaderField: "server-timing"))
                try await decoder.headers(headers)
            }, onChunk: { bytes in try await decoder.append(bytes) })
        } catch APIStreamEnd.openAICompleted {
            // The decoder has already checked completion and the exact final text.
        }
        if provider == .openAI { try Task.checkCancellation() }
        let text = try await decoder.result()
        trace?.mark(.responseCompleted)
        try TranslationOutputValidation.validate(text, for: input)
        let result = try TranslationResult(requestID: input.id, text: text, provider: "\(displayName) · \(configuration.modelID)")
        trace?.mark(.parsed)
        trace?.markOpenAI(.translationValidated)
        return result
    }
    /// Exposed for deterministic offline protocol tests; contains only the caller's provided key in memory.
    public func makeRequest(_ input: TranslationRequest) throws -> URLRequest {
        try Self.validateCredential(credential); try Self.validateModelID(configuration.modelID)
        var body: [String: Any]
        let url: URL
        let prompt: String
        switch provider {
        case .openAI, .gemini:
            prompt = input.cloudTranslationPrompt
        default:
            prompt = input.prompt + "\nDo not browse, search, call tools or retrieve external information. Translate only the supplied text."
        }
        switch provider {
        case .gemini:
            url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(configuration.modelID):streamGenerateContent?alt=sse")!
            var generation: [String: Any] = ["candidateCount":1, "maxOutputTokens":16384]
            if fastMode {
                // Exact current official capabilities; unknown/new models receive no guessed parameter.
                if ["gemini-2.5-flash", "gemini-2.5-flash-lite"].contains(configuration.modelID) {
                    generation["thinkingConfig"] = ["thinkingBudget":0]
                } else if ["gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-3-flash-preview"].contains(configuration.modelID) {
                    generation["thinkingConfig"] = ["thinkingLevel":"MINIMAL"]
                } else if ["gemini-3.8-flash", "gemini-4-argon", "gemini-3.1-pro-preview", "gemini-3-pro-preview"].contains(configuration.modelID) {
                    generation["thinkingConfig"] = ["thinkingLevel":"LOW"]
                }
            }
            body = ["contents":[["role":"user", "parts":[["text":prompt]]]], "generationConfig":generation]
        case .grok:
            url = URL(string: "https://api.x.ai/v1/responses")!
            body = ["model":configuration.modelID, "input":[["role":"user", "content":prompt]],
                    "store":false, "stream":true, "tools":[], "tool_choice":"none", "max_output_tokens":16384]
            if fastMode, let effort = ["none", "minimal", "low", "medium", "high", "xhigh"].first(where: { configuration.reasoningEfforts.contains($0) }) {
                body["reasoning"] = ["effort":effort]
            }
        case .openAI:
            guard Self.openAIModels.contains(where: { $0.id == configuration.modelID }) else {
                throw APIProviderFailure.modelUnavailable
            }
            url = URL(string: "https://api.openai.com/v1/responses")!
            body = ["model":configuration.modelID, "input":[["role":"user", "content":prompt]],
                    "store":false, "stream":true, "reasoning":["effort":"none"],
                    "service_tier":"default", "tools":[], "tool_choice":"none", "max_output_tokens":16384]
        case .doubao:
            guard Self.documentedDoubaoModels.contains(where: { $0.id == configuration.modelID }) || configuration.modelID.hasPrefix("ep-") else { throw APIProviderFailure.modelUnavailable }
            url = URL(string: "https://ark.cn-beijing.volces.com/api/v3/chat/completions")!
            body = ["model":configuration.modelID, "messages":[["role":"user", "content":prompt]],
                    "stream":true, "tools":[], "tool_choice":"none", "max_tokens":16384]
            if fastMode, Self.documentedDoubaoModels.contains(where: { $0.id == configuration.modelID }) { body["thinking"] = ["type":"disabled"] }
        default: throw APIProviderFailure.unsupportedProvider
        }
        var request = URLRequest(url: url); request.httpMethod = "POST"; request.timeoutInterval = 90
        Self.authenticate(&request, provider: provider, credential: credential)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
    private static func authenticate(_ request: inout URLRequest, provider: AIProviderID, credential: String) {
        request.setValue("application/json", forHTTPHeaderField:"Content-Type")
        if provider == .gemini { request.setValue(credential, forHTTPHeaderField:"x-goog-api-key") }
        else { request.setValue("Bearer \(credential)", forHTTPHeaderField:"Authorization") }
    }
    private static func collect(_ request: URLRequest, transport: any APIHTTPTransport) async throws -> Data {
        let collector = APIBodyCollector()
        try await transport.perform(request, trace:nil, onHeaders: { response in
            await collector.headers(response.statusCode)
        }, onChunk: { chunk in try await collector.append(chunk) })
        return try await collector.result()
    }
    private static func json(_ data: Data) throws -> [String: Any] {
        guard data.count <= 1_000_000, let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any], value["error"] == nil else {
            throw APIProviderFailure.malformedResponse
        }
        return value
    }
}

/// SSE framing consumes raw bytes so blank event separators and split UTF-8 are preserved.
/// Thoughts, tool calls, refusals and incomplete/length-limited output never become a translation.
public struct APIProviderSSEDecoder: Sendable {
    private let provider: AIProviderID
    private var line = Data()
    private var event: [String] = []
    private var receivedBytes = 0
    private(set) var receivedEvents = 0
    private(set) var receivedOpenAITextDelta = false
    private(set) var openAITextDeltas = 0
    private(set) var seenOpenAICompletion = false
    private(set) var openAIModel: String?
    private(set) var openAIResponse: OpenAIResponseDiagnostic?
    private(set) var openAIStatus: String?
    private(set) var openAIMetadataVersion = 0
    var verifiedOpenAICompletion: Bool { provider == .openAI && complete }
    private(set) public var text = ""
    private var complete = false
    private var doneMarker = false
    public init(provider: AIProviderID) { self.provider = provider }
    public mutating func append(_ bytes: Data) throws {
        receivedBytes += bytes.count
        guard receivedBytes <= 2_000_000 else { throw APIProviderFailure.malformedResponse }
        for byte in bytes {
            if byte == 10 { try flushLine() }
            else {
                line.append(byte)
                guard line.count <= 1_000_000 else { throw APIProviderFailure.malformedResponse }
            }
        }
    }
    private mutating func flushLine() throws {
        if line.last == 13 { line.removeLast() }
        guard let decoded = String(data:line, encoding:.utf8) else { throw APIProviderFailure.malformedResponse }
        line.removeAll(keepingCapacity:true)
        if decoded.isEmpty { try flushEvent() }
        else if decoded.hasPrefix("data:") {
            var data = String(decoded.dropFirst(5)); if data.first == " " { data.removeFirst() }
            event.append(data)
        }
    }
    private mutating func flushEvent() throws {
        guard !event.isEmpty else { return }
        let payload = event.joined(separator:"\n"); event.removeAll(keepingCapacity:true)
        receivedEvents += 1
        if payload == "[DONE]" { doneMarker = true; return }
        guard let data = payload.data(using:.utf8),
              let value = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { throw APIProviderFailure.malformedResponse }
        if value["error"] != nil { throw APIProviderFailure.response(status:400,body:data) }
        switch provider {
        case .gemini: try consumeGemini(value)
        case .grok, .openAI: try consumeResponses(value)
        case .doubao: try consumeChat(value)
        default: throw APIProviderFailure.unsupportedProvider
        }
        guard text.count <= TranslationRequest.maxCharacters * 4 else { throw TranslationFailure.tooLong }
    }
    private mutating func appendText(_ delta: String) throws {
        guard !complete else { if !delta.isEmpty { throw APIProviderFailure.malformedResponse }; return }
        text += delta
    }
    private mutating func consumeGemini(_ value:[String:Any]) throws {
        if let feedback = value["promptFeedback"] as? [String:Any], feedback["blockReason"] != nil { throw APIProviderFailure.refused }
        guard let candidates = value["candidates"] as? [[String:Any]], !candidates.isEmpty else {
            if value["usageMetadata"] != nil { return }
            throw APIProviderFailure.malformedResponse
        }
        guard candidates.count == 1, let candidate = candidates.first,
              (candidate["index"] as? Int ?? 0) == 0 else { throw APIProviderFailure.malformedResponse }
        if let content = candidate["content"] as? [String:Any], let parts = content["parts"] as? [[String:Any]] {
            for part in parts {
                guard part["functionCall"] == nil, part["executableCode"] == nil, part["codeExecutionResult"] == nil else { throw APIProviderFailure.refused }
                if part["thought"] as? Bool == true { continue }
                if let delta = part["text"] as? String { try appendText(delta) }
            }
        }
        if let reason = candidate["finishReason"] as? String {
            guard reason == "STOP" else { throw reason == "MAX_TOKENS" ? APIProviderFailure.incompleteResponse : .refused }
            complete = true
        }
    }
    private mutating func consumeResponses(_ value:[String:Any]) throws {
        guard let type = value["type"] as? String else { throw APIProviderFailure.malformedResponse }
        if provider == .openAI,
           ["response.created", "response.in_progress", "response.completed", "response.incomplete", "response.failed"].contains(type),
           let response = value["response"] as? [String: Any] {
            captureOpenAIResponseMetadata(response)
        }
        switch type {
        case "response.output_text.delta":
            guard let delta = value["delta"] as? String else { throw APIProviderFailure.malformedResponse }
            try appendText(delta)
            if provider == .openAI, delta.contains(where: { !$0.isWhitespace }) {
                receivedOpenAITextDelta = true
                openAITextDeltas += 1
            }
        case "response.refusal.delta", "response.refusal.done": throw APIProviderFailure.refused
        case "response.failed", "response.incomplete", "error": throw APIProviderFailure.incompleteResponse
        case "response.completed":
            if provider == .openAI { seenOpenAICompletion = true }
            guard let response = value["response"] as? [String:Any], response["status"] as? String == "completed",
                  response["error"] == nil || response["error"] is NSNull,
                  response["incomplete_details"] == nil || response["incomplete_details"] is NSNull,
                  let output = response["output"] as? [[String:Any]] else { throw APIProviderFailure.incompleteResponse }
            var finalText = ""
            for item in output {
                let kind = item["type"] as? String
                if kind == "reasoning" { continue }
                guard kind == "message", item["status"] as? String == "completed",
                      let content = item["content"] as? [[String:Any]] else { throw APIProviderFailure.refused }
                for part in content {
                    guard part["type"] as? String == "output_text", let fragment = part["text"] as? String else { throw APIProviderFailure.refused }
                    finalText += fragment
                }
            }
            if text.isEmpty { try appendText(finalText) }
            guard text == finalText else { throw APIProviderFailure.incompleteResponse }
            complete = true
        default:
            if type.contains("function_call") || type.contains("web_search") || type.contains("code_interpreter") { throw APIProviderFailure.refused }
        }
    }
    private mutating func captureOpenAIResponseMetadata(_ response: [String: Any]) {
        openAIMetadataVersion += 1
        if let model = response["model"] as? String { openAIModel = model }
        if let status = response["status"] as? String,
           ["queued", "in_progress", "completed", "incomplete", "failed", "cancelled"].contains(status) {
            openAIStatus = status
        }
        let knownTiers = ["default", "standard", "fast", "priority", "flex", "scale", "ultrafast"]
        let tier = (response["service_tier"] as? String).flatMap { knownTiers.contains($0) ? $0 : nil }
        let usage = response["usage"] as? [String: Any]
        let inputDetails = usage?["input_tokens_details"] as? [String: Any]
        let outputDetails = usage?["output_tokens_details"] as? [String: Any]
        var metadata = openAIResponse ?? OpenAIResponseDiagnostic()
        if let tier { metadata.serviceTier = tier }
        if let tokens = usage?["input_tokens"] as? Int { metadata.inputTokens = tokens }
        if let tokens = inputDetails?["cached_tokens"] as? Int { metadata.cachedInputTokens = tokens }
        if let tokens = usage?["output_tokens"] as? Int { metadata.outputTokens = tokens }
        if let tokens = outputDetails?["reasoning_tokens"] as? Int { metadata.reasoningTokens = tokens }
        openAIResponse = metadata
    }

    private mutating func consumeChat(_ value:[String:Any]) throws {
        guard let choices = value["choices"] as? [[String:Any]] else { throw APIProviderFailure.malformedResponse }
        if choices.isEmpty, value["usage"] != nil { return }
        guard choices.count == 1, let choice = choices.first, (choice["index"] as? Int ?? 0) == 0 else { throw APIProviderFailure.malformedResponse }
        if let delta = choice["delta"] as? [String:Any] {
            guard delta["refusal"] == nil || delta["refusal"] is NSNull,
                  (delta["tool_calls"] as? [Any] ?? []).isEmpty else { throw APIProviderFailure.refused }
            if let fragment = delta["content"] as? String { try appendText(fragment) }
        }
        if let reason = choice["finish_reason"] as? String {
            guard reason == "stop" else { throw reason == "length" ? APIProviderFailure.incompleteResponse : .refused }
            complete = true
        }
    }
    public mutating func result() throws -> String {
        if !line.isEmpty { try flushLine() }
        try flushEvent()
        guard complete, provider != .doubao || doneMarker else { throw APIProviderFailure.incompleteResponse }
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw TranslationFailure.emptyOutput }
        return text
    }
}

private actor APIStreamAccumulator {
    private var decoder: APIProviderSSEDecoder
    private let provider: AIProviderID
    private var markedFirstText = false
    private var markedFirstChunk = false
    private var recordedOpenAIMetadataVersion = 0
    private let trace: TranslationTrace?
    private var status: Int = 0
    private var errorBody = Data()
    init(provider: AIProviderID, trace: TranslationTrace?) {
        self.provider = provider
        decoder = .init(provider:provider); self.trace = trace
    }
    func headers(_ response: HTTPURLResponse) throws {
        status = response.statusCode
        if (200..<300).contains(status) {
            guard response.value(forHTTPHeaderField:"Content-Type")?.lowercased().hasPrefix("text/event-stream") == true else { throw APIProviderFailure.malformedResponse }
        }
    }
    func append(_ data: Data) throws {
        if provider == .openAI && !markedFirstChunk {
            markedFirstChunk = true
            trace?.mark(.firstParserChunk)
        }
        if !(200..<300).contains(status) {
            guard errorBody.count + data.count <= 16_384 else { throw APIProviderFailure.response(status:status,body:errorBody) }
            errorBody.append(data); return
        }
        let emptyBefore = decoder.text.isEmpty
        let eventsBefore = decoder.receivedEvents
        let deltasBefore = decoder.openAITextDeltas
        if provider == .openAI {
            defer { markOpenAIEvents(eventsBefore: eventsBefore, deltasBefore: deltasBefore) }
            try decoder.append(data)
            if decoder.verifiedOpenAICompletion { throw APIStreamEnd.openAICompleted }
        } else {
            try decoder.append(data)
            if emptyBefore && !decoder.text.isEmpty { trace?.mark(.firstText) }
        }
    }
    func result() throws -> String {
        guard (200..<300).contains(status) else { throw APIProviderFailure.response(status:status,body:errorBody) }
        let emptyBefore = decoder.text.isEmpty
        let eventsBefore = decoder.receivedEvents
        let deltasBefore = decoder.openAITextDeltas
        let text = try decoder.result()
        if provider == .openAI { markOpenAIEvents(eventsBefore: eventsBefore, deltasBefore: deltasBefore) }
        else if emptyBefore && !text.isEmpty { trace?.mark(.firstText) }
        return text
    }

    private func markOpenAIEvents(eventsBefore: Int, deltasBefore: Int) {
        guard let trace else { return }
        let receivedAt = trace.elapsed()
        if decoder.receivedEvents > eventsBefore {
            trace.recordOpenAIStream(events: decoder.receivedEvents, validDelta: decoder.openAITextDeltas > deltasBefore, at: receivedAt)
        }
        if eventsBefore == 0, decoder.receivedEvents > 0 { trace.mark(.firstSSEEvent, at: receivedAt) }
        if !markedFirstText, decoder.receivedOpenAITextDelta {
            markedFirstText = true
            trace.mark(.firstOpenAITextDelta, at: receivedAt)
            trace.mark(.firstText, at: receivedAt)
        }
        if decoder.seenOpenAICompletion { trace.mark(.openAICompletionEvent, at: receivedAt) }
        if let response = decoder.openAIResponse, decoder.openAIMetadataVersion > recordedOpenAIMetadataVersion {
            recordedOpenAIMetadataVersion = decoder.openAIMetadataVersion
            trace.recordOpenAIResponse(response, status: decoder.openAIStatus)
            trace.recordOpenAIReturnedModel(decoder.openAIModel)
        }
        // A complete-only response has usable text, but no streamed delta.
        if decoder.verifiedOpenAICompletion && !markedFirstText && !decoder.text.allSatisfy(\.isWhitespace) {
            trace.mark(.firstText, at: receivedAt)
        }
    }
}
