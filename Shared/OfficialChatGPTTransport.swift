import Foundation

/// An app-issued, short-lived access session. No refresh token, identity token or profile.
public struct ChatGPTUsageSession: Codable, Sendable {
    let accessToken: String
    public let expiresAt: Date
    public let id: UUID
    public init(accessToken: String, expiresAt: Date, id: UUID = UUID()) {
        self.accessToken = accessToken; self.expiresAt = expiresAt; self.id = id
    }
    public func validate(now: Date = Date()) throws {
        guard !accessToken.isEmpty else { throw SIWCFailure.authenticationRequired }
        guard expiresAt > now.addingTimeInterval(30) else { throw SIWCRefreshFailure.temporarilyUnavailable }
    }
}

private final class OfficialNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class OfficialRequestMetrics: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let trace: TranslationTrace?
    init(_ trace: TranslationTrace?) { self.trace = trace }
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let durations = metrics.transactionMetrics.compactMap { item -> Double? in
            guard let start = item.connectStartDate, let end = item.connectEndDate else { return nil }
            return max(0, end.timeIntervalSince(start) * 1000)
        }
        if !durations.isEmpty { trace?.connection(milliseconds: durations.reduce(0, +)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

private actor OfficialModelCache {
    static let shared = OfficialModelCache()
    private var credential: String?
    private var slugs: [String] = []
    private var expires = Date.distantPast
    func read(token: String) -> [String]? { token == credential && expires > Date() ? slugs : nil }
    func save(token: String, values: [String]) { credential = token; slugs = values; expires = Date().addingTimeInterval(300) }
    func clear() { credential = nil; slugs = []; expires = .distantPast }
}

/// Official HTTPS endpoints only. Shared implementation does not perform browser sign-in.
public enum OfficialChatGPTTransport {
    // Minimum supported effort for each approved fast translation model.
    // Never select an unqualified catalog entry solely because it appears first.
    enum RequestProfile {
        private static let lightweight = "gpt-6-luna"
        private static let qualityFallback = "gpt-6.1-sol"
        case fast
        #if DEBUG
        case baseline
        #endif

        func configuration(visible slugs: [String], input: TranslationRequest) throws -> (model: String, parameters: TranslationModelParameters) {
            switch self {
            case .fast:
                // The device comparison found quality regressions on a multi-line,
                // literal-bearing message with the lightweight model.
                let needsFallback = try input.source.contains(where: \.isNewline) ||
                    TranslationOutputValidation.containsProtectedLiterals(input.source)
                if !needsFallback, slugs.contains(Self.lightweight) {
                    return (Self.lightweight, .init(reasoningEffort: "none", verbosity: "low"))
                }
                if slugs.contains(Self.qualityFallback) {
                    return (Self.qualityFallback, .init(reasoningEffort: "low", verbosity: "low"))
                }
                throw SIWCFailure.translationModelUnavailable
            #if DEBUG
            case .baseline:
                let selected = input.settings.providerConfigurations[AIProviderID.chatGPT.rawValue]?.modelID ?? ""
                guard let first = slugs.first, selected.isEmpty || slugs.contains(selected) else { throw APIProviderFailure.modelUnavailable }
                return (selected.isEmpty ? first : selected, .init(reasoningEffort: nil, verbosity: nil))
            #endif
            }
        }
        func body(for input: TranslationRequest, model: String, parameters: TranslationModelParameters) -> [String: Any] {
            let prompt: String
            switch self {
            case .fast: prompt = input.fastChatGPTPrompt(qualityFallback: model == Self.qualityFallback)
            #if DEBUG
            case .baseline: prompt = input.prompt
            #endif
            }
            var body: [String: Any] = ["model": model,
                "input": [["role": "user", "content": prompt]], "store": false, "stream": true]
            if let effort = parameters.reasoningEffort { body["reasoning"] = ["effort": effort] }
            if let verbosity = parameters.verbosity { body["text"] = ["verbosity": verbosity] }
            // The tool list is empty by default on Responses; none are supplied.
            return body
        }
    }
    private static let network: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        return URLSession(configuration: configuration, delegate: OfficialNoRedirect(), delegateQueue: nil)
    }()
    public static func clearModelCache() async { await OfficialModelCache.shared.clear() }
    public static func models(session: ChatGPTUsageSession, useCache: Bool = false) async throws -> [String] {
        try session.validate()
        if useCache, let cached = await OfficialModelCache.shared.read(token: session.accessToken) { return cached }
        var request = URLRequest(url: URL(string: SIWCProtocol.resource + "/models")!)
        request.timeoutInterval = 30
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await network.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw SIWCFailure.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw SIWCFailure.http(response.statusCode) }
        guard data.count <= 1_000_000,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["models"] as? [[String: Any]] else { throw SIWCFailure.invalidResponse }
        let slugs = list.filter { $0["visibility"] as? String == "list" }.compactMap { $0["slug"] as? String }
        guard !slugs.isEmpty, slugs.allSatisfy({ !$0.isEmpty && $0.count <= 200 }) else { throw SIWCFailure.invalidResponse }
        await OfficialModelCache.shared.save(token: session.accessToken, values: slugs)
        return slugs
    }
    public static func translate(_ input: TranslationRequest, session: ChatGPTUsageSession,
                                 event: @Sendable (String, String) -> Void = { _, _ in },
                                 trace: TranslationTrace? = nil,
                                 authorize: @Sendable () async throws -> Void = {}) async throws -> TranslationResult {
        try await translate(input, session: session, profile: .fast, event: event, trace: trace, authorize: authorize)
    }
    static func translate(_ input: TranslationRequest, session: ChatGPTUsageSession, profile: RequestProfile,
                          event: @Sendable (String, String) -> Void, trace: TranslationTrace?,
                          authorize: @Sendable () async throws -> Void) async throws -> TranslationResult {
        try input.validate(); try session.validate(); try Task.checkCancellation()
        trace?.protectCredential(session.accessToken)
        try await authorize()
        let slugs = try await models(session: session, useCache: true)
        try Task.checkCancellation(); try await authorize()
        try input.validate(); try session.validate()
        let (model, parameters) = try profile.configuration(visible: slugs, input: input)
        trace?.selectedModel(model)
        trace?.modelParameters(parameters)
        var request = URLRequest(url: URL(string: SIWCProtocol.resource + "/responses")!)
        request.httpMethod = "POST"; request.timeoutInterval = 90
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: profile.body(for: input, model: model, parameters: parameters))
        try Task.checkCancellation()
        event("responses.post", model)
        trace?.mark(.networkStarted)
        let (stream, response) = try await network.bytes(for: request, delegate: OfficialRequestMetrics(trace))
        guard let http = response as? HTTPURLResponse else { throw SIWCFailure.invalidResponse }
        trace?.mark(.headersReceived)
        trace?.http(status: http.statusCode, requestID: http.value(forHTTPHeaderField: "x-request-id"))
        event("responses.headers", String(http.statusCode))
        guard (200..<300).contains(http.statusCode) else { throw SIWCFailure.http(http.statusCode) }
        let type = http.value(forHTTPHeaderField: "Content-Type")?.components(separatedBy: ";").first?.lowercased()
        guard type == nil || type == "text/event-stream" else { throw SIWCFailure.invalidResponse }
        var decoder = ResponsesSSEDecoder()
        var sawText = false
        for try await byte in stream {
            try Task.checkCancellation()
            try decoder.consume(byte)
            if !sawText, decoder.hasVisibleOutputText { trace?.mark(.firstText); sawText = true }
            if decoder.completed { break }
        }
        try Task.checkCancellation()
        let text = try decoder.result()
        trace?.mark(.responseCompleted)
        if let reported = decoder.reportedParameters { trace?.modelParameters(reported, reportedByService: true) }
        try TranslationOutputValidation.validate(text, for: input)
        let result = try TranslationResult(requestID: input.id, text: text, provider: "Native SIWC · \(model)")
        trace?.mark(.parsed)
        event("response.completed", model)
        return result
    }
}
