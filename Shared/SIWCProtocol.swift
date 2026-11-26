import Foundation
import CryptoKit
import Security

public enum SIWCFailure: Error, LocalizedError, CustomLocalizedStringResourceConvertible, Equatable {
    case authenticationRequired, authorizationInterrupted, workspaceScopeDenied, consentDenied, planUsageNotGranted
    case invalidCallback, invalidIdentity, identityKeysUnavailable, invalidResponse, incompleteStream, quotaExceeded, translationModelUnavailable, http(Int)
    /// Shortcuts reads this protocol when an App Intent throws; LocalizedError alone loses the actionable message.
    public var localizedStringResource: LocalizedStringResource {
        "\(errorDescription ?? "官方 ChatGPT 请求未完成，请重试。")"
    }
    public var errorDescription: String? {
        switch self {
        case .authenticationRequired: "请先在主 App 连接官方 ChatGPT 账户。"
        case .authorizationInterrupted: "官方授权在回调前结束。若官方页面显示错误，请核对其错误码。"
        case .workspaceScopeDenied: "官方页面拒绝此工作区的授权（3p_login_workspace_scope_denied）。请核对所选账号及其工作区。"
        case .consentDenied: "官方授权未获同意。"
        case .planUsageNotGranted: "ChatGPT 账号已验证。此次授权没有授予套餐模型使用权限。"
        case .invalidCallback: "官方回调校验失败。未保存凭据。"
        case .invalidIdentity: "ChatGPT 身份签名或声明校验失败。未保存凭据。"
        case .identityKeysUnavailable: "ChatGPT 身份验证密钥暂不可用，请稍后重试。"
        case .invalidResponse: "ChatGPT 返回了无法验证的数据。"
        case .incompleteStream: "ChatGPT 响应未完整结束。不会使用部分译文。"
        case .translationModelUnavailable: "当前 ChatGPT 账号没有可用的快速翻译模型，请稍后重试。原文已保留。"
        case .quotaExceeded, .http(402), .http(429): "ChatGPT 套餐额度不足或请求过于频繁，请稍后重试或检查套餐用量。"
        case .http(let status): "官方服务返回 HTTP \(status)。没有返回假译文。"
        }
    }
}

public enum SIWCProtocol {
    public static let issuer = "https://auth.openai.com"
    public static let resource = "https://api.openai.com/v1"
    public static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    public static func randomValue() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw SIWCFailure.invalidResponse }
        return base64URL(Data(bytes))
    }
    public static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    public static func challenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    public static func decode(_ value: String) throws -> Data {
        guard value.count <= 65_536, !value.isEmpty, value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { throw SIWCFailure.invalidIdentity }
        let normalized = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let bytes = Data(base64Encoded: normalized + String(repeating: "=", count: (4 - normalized.count % 4) % 4)) else { throw SIWCFailure.invalidIdentity }
        return bytes
    }
    public static func callback(_ url: URL, state: String, existingClientID: String?) throws -> (code: String, clientID: String) {
        guard url.scheme == "http", url.host == "127.0.0.1", url.path == "/auth/callback", let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { throw SIWCFailure.invalidCallback }
        guard Set(items.map(\.name)).count == items.count,
              items.first(where: { $0.name == "state" })?.value == state else { throw SIWCFailure.invalidCallback }
        if let denial = items.first(where: { $0.name == "error" }) {
            switch denial.value {
            case "3p_login_workspace_scope_denied": throw SIWCFailure.workspaceScopeDenied
            case "access_denied": throw SIWCFailure.consentDenied
            default: throw SIWCFailure.invalidCallback
            }
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty, code.count <= 8192,
              let client = items.first(where: { $0.name == "client_id" })?.value ?? existingClientID,
              client != "dynamic_agent_client", client.count <= 200,
              !client.isEmpty, client.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }),
              existingClientID == nil || client == existingClientID else { throw SIWCFailure.invalidCallback }
        return (code, client)
    }
    private static func derLength(_ count: Int) -> Data {
        if count < 128 { return Data([UInt8(count)]) }
        var value = count; var bytes = [UInt8]()
        while value > 0 { bytes.insert(UInt8(value & 255), at: 0); value >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
    private static func derInteger(_ bytes: Data) -> Data {
        var value = bytes
        while value.count > 1 && value.first == 0 { value.removeFirst() }
        if (value.first ?? 0) >= 128 { value.insert(0, at: 0) }
        return Data([0x02]) + derLength(value.count) + value
    }
    public struct Identity: Sendable { public let subject: String; public let email: String? }
    public static func verifyIDToken(_ token: String, jwks: Data, clientID: String, nonce: String, now: Date = Date()) throws -> Identity {
        try verifyIdentity(token, jwks: jwks, clientID: clientID, expectedNonce: nonce, now: now)
    }
    /// Refresh has no new authorization nonce. Signature/claims and the previously verified account remain mandatory.
    public static func verifyRefreshedIDToken(_ token: String, jwks: Data, clientID: String,
                                             subject: String, receivedAt: Date) throws -> Identity {
        let identity = try verifyIdentity(token, jwks: jwks, clientID: clientID, expectedNonce: nil, now: receivedAt)
        guard identity.subject == subject else { throw SIWCFailure.invalidIdentity }
        return identity
    }
    private static func verifyIdentity(_ token: String, jwks: Data, clientID: String, expectedNonce: String?, now: Date) throws -> Identity {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let header = (try? JSONSerialization.jsonObject(with: decode(parts[0]))) as? [String: Any],
              header["alg"] as? String == "RS256", let kid = header["kid"] as? String, !kid.isEmpty else { throw SIWCFailure.invalidIdentity }
        // A well-formed token cannot be classified as a bad identity until a usable verification key is available.
        // Empty/stale/malformed JWKS is an availability problem; refresh must retain its sole rotating checkpoint.
        guard let document = (try? JSONSerialization.jsonObject(with: jwks)) as? [String: Any],
              let keys = document["keys"] as? [[String: Any]] else { throw SIWCFailure.identityKeysUnavailable }
        let candidates = keys.filter {
            $0["kid"] as? String == kid && $0["kty"] as? String == "RSA" &&
                ($0["alg"] == nil || $0["alg"] as? String == "RS256") &&
                ($0["use"] == nil || $0["use"] as? String == "sig")
        }
        guard candidates.count == 1, let key = candidates.first,
              let n = key["n"] as? String, let e = key["e"] as? String,
              let modulus = try? decode(n), let exponent = try? decode(e),
              modulus.count >= 256, modulus.count <= 1024, !exponent.isEmpty, exponent.count <= 8 else { throw SIWCFailure.identityKeysUnavailable }
        let body = derInteger(modulus) + derInteger(exponent)
        let der = Data([0x30]) + derLength(body.count) + body
        guard let rsa = SecKeyCreateWithData(der as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil) else { throw SIWCFailure.identityKeysUnavailable }
        guard SecKeyVerifySignature(rsa, .rsaSignatureMessagePKCS1v15SHA256, Data("\(parts[0]).\(parts[1])".utf8) as CFData, try decode(parts[2]) as CFData, nil),
              let claims = (try? JSONSerialization.jsonObject(with: decode(parts[1]))) as? [String: Any],
              claims["iss"] as? String == issuer,
              expectedNonce == nil || claims["nonce"] as? String == expectedNonce,
              let expiry = claims["exp"] as? Double, expiry.isFinite, expiry > now.timeIntervalSince1970 - 5,
              let issued = claims["iat"] as? Double, issued.isFinite, issued <= now.timeIntervalSince1970 + 5,
              let subject = claims["sub"] as? String, !subject.isEmpty else { throw SIWCFailure.invalidIdentity }
        let audience = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
        guard audience.contains(clientID),
              claims["azp"] == nil || claims["azp"] as? String == clientID,
              audience.count <= 1 || claims["azp"] as? String == clientID else { throw SIWCFailure.invalidIdentity }
        return Identity(subject: subject, email: claims["email"] as? String)
    }
}

public struct ResponsesStream: Sendable {
    public private(set) var text = ""
    public private(set) var completed = false
    private(set) var hasVisibleText = false
    private(set) var reportedParameters: TranslationModelParameters?
    public init() {}
    public mutating func consume(json: String) throws {
        guard json.utf8.count <= 1_000_000, let bytes = json.data(using: .utf8),
              let value = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], let type = value["type"] as? String else { throw SIWCFailure.invalidResponse }
        guard !completed else { return }
        if type == "response.output_text.delta" {
            guard let delta = value["delta"] as? String else { throw SIWCFailure.invalidResponse }
            text += delta
            guard text.count <= TranslationRequest.maxCharacters * 4 else { throw TranslationFailure.tooLong }
            if !hasVisibleText { hasVisibleText = delta.contains { !$0.isWhitespace } }
        } else if type == "response.completed" {
            if let response = value["response"] as? [String: Any] {
                if let status = response["status"] as? String, status != "completed" { throw SIWCFailure.incompleteStream }
                if let output = response["output"] as? [[String: Any]] {
                    var finalText = ""
                    for item in output {
                        if item["type"] as? String == "reasoning" { continue }
                        guard item["type"] as? String == "message",
                              item["status"] == nil || item["status"] as? String == "completed",
                              let content = item["content"] as? [[String: Any]] else { throw SIWCFailure.incompleteStream }
                        for part in content {
                            guard part["type"] as? String == "output_text",
                                  let value = part["text"] as? String else { throw SIWCFailure.incompleteStream }
                            finalText += value
                        }
                    }
                    guard finalText == text else { throw SIWCFailure.incompleteStream }
                }
                reportedParameters = .init(reasoningEffort: (response["reasoning"] as? [String: Any])?["effort"] as? String,
                                           verbosity: (response["text"] as? [String: Any])?["verbosity"] as? String)
            }
            completed = true
        }
        else if type.contains("refusal") || type.contains("function_call") || type.contains("web_search_call") {
            throw TranslationFailure.unavailable("服务未返回纯译文，未使用该结果；原文保留。")
        }
        else if type == "response.output_item.added", let item = value["item"] as? [String: Any],
                let kind = item["type"] as? String, kind.hasSuffix("_call") {
            throw TranslationFailure.unavailable("翻译不使用工具调用，未使用该结果；原文保留。")
        }
        else if ["response.failed", "response.incomplete", "error"].contains(type) {
            let responseError = (value["response"] as? [String: Any])?["error"] as? [String: Any]
            let topLevelError = value["error"] as? [String: Any]
            let code = responseError?["code"] as? String ?? topLevelError?["code"] as? String ?? value["code"] as? String
            switch code {
            case "insufficient_quota", "rate_limit_exceeded", "subscription_sharing_usage_limit_exceeded":
                throw SIWCFailure.quotaExceeded
            case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable":
                throw SIWCFailure.http(503)
            default: break
            }
            throw SIWCFailure.incompleteStream
        }
    }
    public func result() throws -> String {
        guard completed else { throw SIWCFailure.incompleteStream }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationFailure.emptyOutput }
        return text
    }
}

/// SSE needs empty lines. Foundation AsyncLineSequence skips them, so decode raw bytes.
public struct ResponsesSSEDecoder: Sendable {
    private var stream = ResponsesStream()
    private var line = Data()
    private var event = [String]()
    private var bytesRead = 0
    public var completed: Bool { stream.completed }
    public var hasVisibleOutputText: Bool { stream.hasVisibleText }
    var reportedParameters: TranslationModelParameters? { stream.reportedParameters }
    public init() {}
    public mutating func consume(_ byte: UInt8) throws {
        bytesRead += 1
        guard bytesRead <= 2_000_000, line.count <= 1_000_000 else { throw SIWCFailure.invalidResponse }
        if byte == 10 { try flushLine() }
        else { line.append(byte) }
    }
    private mutating func flushLine() throws {
        if line.last == 13 { line.removeLast() }
        guard let text = String(data: line, encoding: .utf8) else { throw SIWCFailure.invalidResponse }
        line.removeAll(keepingCapacity: true)
        if text.isEmpty { try flushEvent() }
        else if text.hasPrefix("data:") {
            var data = String(text.dropFirst(5))
            if data.first == " " { data.removeFirst() }
            if data != "[DONE]" { event.append(data) }
        }
    }
    private mutating func flushEvent() throws {
        guard !event.isEmpty else { return }
        let data = event.joined(separator: "\n"); event.removeAll(keepingCapacity: true)
        do { try stream.consume(json: data) }
        catch let error as SIWCFailure { throw error }
        catch let error as TranslationFailure { throw error }
        catch { throw SIWCFailure.invalidResponse }
    }
    public mutating func result() throws -> String {
        if !line.isEmpty { try flushLine() }
        if !completed { try flushEvent() }
        return try stream.result()
    }
}
