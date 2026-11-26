import Foundation

/// Presentation-only recovery state. Never retain an Error, response, URL or OAuth material.
struct SIWCAuthorizationStatus {
    private(set) var failureMessage: String?

    mutating func clearFailure() { failureMessage = nil }

    mutating func rememberFailure(_ error: any Error) -> String {
        let message: String
        if let known = error as? SIWCFailure {
            message = known.errorDescription ?? "官方连接未完成，请稍后重试。"
        } else if let known = error as? SIWCRefreshFailure {
            message = known.errorDescription ?? "官方授权续期未完成，请稍后重试。"
        } else if let transport = error as? URLError {
            message = transport.code == .notConnectedToInternet
                ? "网络不可用，官方授权暂未恢复。请联网后重试。"
                : "官方授权的网络连接未完成（错误码 \(transport.code.rawValue)），请稍后重试。"
        } else if error as? TranslationFailure == .noSharedContainer {
            message = "本机共享安全存储暂不可用，请稍后重试。"
        } else if error is DecodingError {
            message = "本机官方授权记录无法解析。请在主 App 检查连接状态；未使用该记录。"
        } else {
            // Unknown LocalizedError descriptions may include URLs, response bodies or credentials.
            message = "官方授权暂时无法恢复，请稍后重试。"
        }
        failureMessage = message
        return message
    }

    mutating func reloaded(validCredentials: Bool, savedCredentialsPresent: Bool, current: String) -> String {
        // A synchronous access-token read cannot prove that an interrupted refresh has recovered.
        if let failureMessage { return failureMessage }
        if validCredentials {
            clearFailure()
            return "已官方授权。套餐用量以模型请求结果为准。"
        }
        if savedCredentialsPresent {
            return "已保存 ChatGPT 授权。翻译前会自动尝试续期。"
        }
        return current
    }

    /// Fixed categories only. Never interpolate an unknown error or its userInfo.
    static func safeFailureCategory(_ error: any Error) -> String {
        if let known = error as? SIWCFailure {
            switch known {
            case .authenticationRequired: return "siwc.authentication_required"
            case .authorizationInterrupted: return "oauth.authorization_interrupted"
            case .workspaceScopeDenied: return "3p_login_workspace_scope_denied"
            case .consentDenied: return "oauth.access_denied"
            case .planUsageNotGranted: return "oauth.plan_usage_not_granted"
            case .invalidCallback: return "siwc.invalid_callback"
            case .invalidIdentity: return "siwc.invalid_identity"
            case .identityKeysUnavailable: return "siwc.identity_keys_unavailable"
            case .invalidResponse: return "siwc.invalid_response"
            case .quotaExceeded: return "siwc.quota_exceeded"
            case .incompleteStream: return "siwc.incomplete_stream"
            case .translationModelUnavailable: return "siwc.translation_model_unavailable"
            case .http(let code): return "siwc.http.\(code)"
            }
        }
        if let known = error as? SIWCRefreshFailure {
            switch known {
            case .reauthenticationRequired: return "refresh.reauthentication_required"
            case .temporarilyUnavailable: return "refresh.temporarily_unavailable"
            case .protectedDataUnavailable: return "storage.protected_data_unavailable"
            case .keychainUnavailable(let code): return "storage.keychain_unavailable.\(code)"
            case .migrationRequired: return "storage.migration_required"
            case .busy: return "refresh.busy"
            case .quotaExceeded: return "refresh.quota_exceeded"
            case .invalidClient: return "refresh.invalid_client"
            case .http(let code): return "refresh.http.\(code)"
            }
        }
        if let transport = error as? URLError { return "url.transport.\(transport.code.rawValue)" }
        if error as? TranslationFailure == .noSharedContainer { return "storage.shared_container_unavailable" }
        if error is DecodingError { return "stored_record.decode_failed" }
        if error is CancellationError { return "cancelled" }
        return "unclassified_error"
    }
}
