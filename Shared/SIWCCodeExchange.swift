import Foundation

/// TCP may deliver the callback in fragments. Parse the target only after a complete request line.
struct SIWCLoopbackRequestLine: Sendable {
    private static let limit = 16_384
    private static let lineEnding = Data([13, 10])
    private var buffer = Data()

    var remainingCapacity: Int { Self.limit - buffer.count }

    mutating func append(_ bytes: Data?, isComplete: Bool) throws -> String? {
        if let bytes {
            guard bytes.count <= remainingCapacity else { throw SIWCFailure.invalidCallback }
            buffer.append(bytes)
        }
        guard let ending = buffer.range(of: Self.lineEnding) else {
            guard !isComplete, remainingCapacity > 0 else { throw SIWCFailure.invalidCallback }
            return nil
        }

        guard let line = String(data: buffer[..<ending.lowerBound], encoding: .utf8) else {
            throw SIWCFailure.invalidCallback
        }
        let fields = line.split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == "GET",
              fields[1].hasPrefix("/"), !fields[1].hasPrefix("//"),
              fields[2] == "HTTP/1.1" || fields[2] == "HTTP/1.0" else {
            throw SIWCFailure.invalidCallback
        }
        return String(fields[1])
    }
}

/// Binds one loopback callback and one exchange request to the browser authorization.
struct SIWCCodeExchange {
    struct Submission {
        let request: URLRequest
        let clientID: String
        let clientIDSource: ClientIDSource
    }

    enum ClientIDSource: String, Codable {
        case issuedByCallback, savedRegistration
    }

    private let redirect: URL
    private let resource: String
    private let state: String
    private let verifier: String
    private let existingClientID: String?
    private(set) var submitted = false

    init(authorizationURL: URL, verifier: String) throws {
        let items = URLComponents(url: authorizationURL, resolvingAgainstBaseURL: false)?.queryItems
        func value(_ name: String) -> String? { items?.first { $0.name == name }?.value }
        guard let clientID = value("client_id"), !clientID.isEmpty,
              let redirect = value("redirect_uri").flatMap({ URL(string: $0) }),
              redirect.scheme == "http", redirect.host == "127.0.0.1", redirect.port != nil,
              redirect.path == "/auth/callback", redirect.query == nil, redirect.fragment == nil,
              let resource = value("resource"), resource == SIWCProtocol.resource,
              let state = value("state"), !state.isEmpty,
              value("code_challenge_method") == "S256",
              value("code_challenge") == SIWCProtocol.challenge(verifier) else {
            throw SIWCFailure.invalidCallback
        }
        self.redirect = redirect
        self.resource = resource
        self.state = state
        self.verifier = verifier
        self.existingClientID = clientID == "dynamic_agent_client" ? nil : clientID
    }

    mutating func takeSubmission(callbackURL: URL) throws -> Submission {
        guard !submitted, var callback = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw SIWCFailure.invalidCallback
        }
        let hasIssuedID = callback.queryItems?.contains { $0.name == "client_id" && $0.value != nil } == true
        callback.query = nil
        guard callback.url == redirect else { throw SIWCFailure.invalidCallback }
        let (code, clientID) = try SIWCProtocol.callback(callbackURL, state: state, existingClientID: existingClientID)
        let fields = [("grant_type", "authorization_code"), ("client_id", clientID),
                      ("code", code), ("code_verifier", verifier), ("redirect_uri", redirect.absoluteString),
                      ("resource", resource)]
        var request = URLRequest(url: URL(string: SIWCProtocol.issuer + "/api/accounts/oauth/token")!)
        request.httpMethod = "POST"
        request.httpBody = Data(fields.map { Self.formComponent($0.0) + "=" + Self.formComponent($0.1) }
            .joined(separator: "&").utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        submitted = true
        return Submission(request: request, clientID: clientID,
                          clientIDSource: hasIssuedID ? .issuedByCallback : .savedRegistration)
    }

    private static func formComponent(_ value: String) -> String {
        value.utf8.map { byte in
            switch byte {
            case 48...57, 65...90, 97...122, 42, 45, 46, 95: String(UnicodeScalar(byte))
            case 32: "+"
            default: String(format: "%%%02X", byte)
            }
        }.joined()
    }
}

/// Only fixed error categories and request IDs with a known safe format leave this parser.
struct SIWCExchangeDiagnostic {
    let oauthError: String?
    let redactedDescription: String?
    let requestID: String?

    private static let allowedErrors: Set<String> = [
        "invalid_request", "invalid_client", "invalid_grant", "unauthorized_client", "unsupported_grant_type",
        "invalid_scope", "invalid_target", "access_denied", "server_error", "temporarily_unavailable",
        "3p_login_workspace_scope_denied"
    ]

    init(data: Data, response: HTTPURLResponse) {
        requestID = [response.value(forHTTPHeaderField: "x-request-id"),
                     response.value(forHTTPHeaderField: "x-openai-request-id")]
            .compactMap { $0 }.first(where: Self.isSafeRequestID)
        guard !(200..<300).contains(response.statusCode) else {
            oauthError = nil
            redactedDescription = nil
            return
        }

        let object = data.count <= 65_536 ? (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] : nil
        let errorObject = object?["error"] as? [String: Any]
        let codes = [object?["error"], errorObject?["code"], errorObject?["type"]].compactMap { $0 as? String }
        oauthError = codes.first(where: Self.allowedErrors.contains) ?? (codes.isEmpty ? nil : "unrecognized_oauth_error")
        let description = (object?["error_description"] as? String) ?? (errorObject?["error_description"] as? String)
            ?? (errorObject?["message"] as? String)
        redactedDescription = description.map(Self.classifyDescription)
    }

    private static func classifyDescription(_ value: String) -> String {
        let message = value.prefix(2048).lowercased()
        if message.contains("redirect_uri") || message.contains("redirect uri") { return "redirect_uri_mentioned" }
        if message.contains("code_verifier") || message.contains("code verifier") || message.contains("pkce")
            || message.contains("code_challenge") { return "pkce_mentioned" }
        if message.contains("already used") || message.contains("already redeemed") { return "already_used_mentioned" }
        if message.contains("expired") { return "expiration_mentioned" }
        if message.contains("resource") || message.contains("audience") { return "resource_or_audience_mentioned" }
        if message.contains("client_id") || message.contains("client id") { return "client_id_mentioned" }
        if message.contains("authorization code") || message.contains("authorization_code") { return "authorization_code_mentioned" }
        return "description_redacted"
    }

    private static func isSafeRequestID(_ value: String) -> Bool {
        if value.utf8.count == 36, UUID(uuidString: value) != nil { return true }
        let hex = value.hasPrefix("req_") ? value.dropFirst(4) : value[...]
        return (16...64).contains(hex.utf8.count) && hex.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }
}
