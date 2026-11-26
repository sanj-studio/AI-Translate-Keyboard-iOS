import Foundation
import CoreFoundation
import Security

/// OAuth material stored only in the private or explicitly shared device Keychain.
struct SIWCCredentialRecord: Codable, Equatable, Sendable {
    let clientID: String
    let subject: String
    let email: String?
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date
    let scopes: [String]
    var earliestRefreshAt: Date? = nil
    var pendingRefresh: SIWCPendingRefresh? = nil
    var grantID: UUID? = nil
    var idToken: String? = nil
    var planUsageDenied: Bool? = nil
}

/// Received rotating credentials are a checkpoint, never permission to call a model before verification.
struct SIWCPendingRefresh: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
    let scopes: [String]
    let earliestRefreshAt: Date?
    let idToken: String?
    let receivedAt: Date
}

/// Maps only the operating system's numeric status; never accepts or inspects Keychain contents.
enum SIWCKeychainAccess {
    static func failure(status: Int32) -> any Error {
        status == errSecInteractionNotAllowed
            ? SIWCRefreshFailure.protectedDataUnavailable
            : SIWCRefreshFailure.keychainUnavailable(status)
    }
}

enum SIWCRefreshFailure: Error, LocalizedError, CustomLocalizedStringResourceConvertible, Equatable {
    case reauthenticationRequired, temporarilyUnavailable, protectedDataUnavailable, keychainUnavailable(Int32), migrationRequired, busy, quotaExceeded, invalidClient, http(Int)
    var localizedStringResource: LocalizedStringResource { "\(errorDescription ?? "官方授权续期未完成，请重试。")" }
    var errorDescription: String? {
        switch self {
        case .reauthenticationRequired: "本机 ChatGPT 授权已不可用，请在主 App 重新连接；原文未修改。"
        case .temporarilyUnavailable: "官方授权暂时无法续期，已保留凭据。请检查网络后重试。"
        case .protectedDataUnavailable: "本机安全授权暂时无法访问。请解锁手机后重试；原文未修改。"
        case .keychainUnavailable(let code): "本机安全存储访问未完成（错误码 \(code)）。请重试；原文未修改。"
        case .migrationRequired: "请打开主 App 一次以准备键盘自动续期。已连接的账户会保留。"
        case .busy: "另一进程正在续期，或本机授权记录暂不可用。请稍后重试。"
        case .quotaExceeded: "ChatGPT 套餐额度不足或请求过于频繁，请稍后重试或检查套餐用量。"
        case .invalidClient: "官方服务拒绝此客户端配置，请检查保存的注册信息。"
        case .http(let status): "官方授权续期返回 HTTP \(status)，已保留连接信息，请稍后重试。"
        }
    }
}

enum SIWCRefreshProtocol {
    static let sharingScope = "chatgpt.tokens.use.direct"
    static func earliestRefreshDate(_ value: Any?) -> Date? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite {
            return Date(timeIntervalSince1970: number.doubleValue)
        }
        if let text = value as? String {
            let formatter = ISO8601DateFormatter()
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions.insert(.withFractionalSeconds)
            return formatter.date(from: text)
        }
        return nil
    }
    static func endpointFailure(data: Data, status: Int) -> SIWCRefreshFailure {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let code = (object?["error"] as? String) ?? (object?["error"] as? [String: Any])?["code"] as? String
        // Apply this list only to the refresh grant, never to Responses admission or a general HTTP 401.
        if let code, ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                      "refresh_token_invalidated", "refresh_token_reused"].contains(code) { return .reauthenticationRequired }
        if status == 429 || status == 402 { return .quotaExceeded }
        if code == "invalid_client" { return .invalidClient }
        return .http(status)
    }
    static func rotation(data: Data, previous: SIWCCredentialRecord, receivedAt: Date) throws -> SIWCPendingRefresh {
        guard data.count <= 1_000_000,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let access = object["access_token"] as? String, !access.isEmpty,
              let refresh = object["refresh_token"] as? String, !refresh.isEmpty,
              let type = object["token_type"] as? String, type.lowercased() == "bearer",
              let expiry = object["expires_in"] as? NSNumber, CFGetTypeID(expiry) != CFBooleanGetTypeID(),
              expiry.doubleValue > 0, expiry.doubleValue.isFinite,
              (receivedAt.timeIntervalSince1970 + expiry.doubleValue).isFinite else { throw SIWCFailure.invalidResponse }
        let scopes: [String]
        if let value = object["scope"] { guard let text = value as? String else { throw SIWCFailure.invalidResponse }; scopes = text.split(whereSeparator: \.isWhitespace).map(String.init) }
        else { scopes = previous.scopes }
        let idToken: String?
        if let value = object["id_token"] { guard let text = value as? String, !text.isEmpty else { throw SIWCFailure.invalidResponse }; idToken = text }
        else { idToken = nil }
        return SIWCPendingRefresh(accessToken: access, refreshToken: refresh,
            expiresAt: receivedAt.addingTimeInterval(expiry.doubleValue), scopes: scopes,
            earliestRefreshAt: earliestRefreshDate(object["earliest_refresh_at"]), idToken: idToken, receivedAt: receivedAt)
    }
}

/// Each process coalesces its callers. The lease serializes the entire read,
/// rotation, and durable checkpoint across the App and keyboard processes.
@MainActor final class SIWCRefreshCoordinator {
    typealias Read = @MainActor () throws -> SIWCCredentialRecord?
    typealias Write = @MainActor (SIWCCredentialRecord) throws -> Void
    typealias Refresh = @MainActor (SIWCCredentialRecord) async throws -> SIWCPendingRefresh
    typealias Verify = @MainActor (SIWCPendingRefresh, String, String) async throws -> String?
    private let read: Read
    private let write: Write
    private let refresh: Refresh
    private let verify: Verify
    private let now: @MainActor () -> Date
    private let acquireLease: @MainActor () async throws -> SIWCSessionLease?
    private let diagnostic: SIWCAuthDiagnostics?
    private var checkpointLease: SIWCSessionLease?
    private var epoch = UUID()
    private var changingConnection = false
    private var inFlight: (id: UUID, epoch: UUID, task: Task<SIWCCredentialRecord, any Error>)?
    // Process memory only. A received rotation must not be lost if protected persistence is interrupted.
    private var retainedCheckpoint: (epoch: UUID, record: SIWCCredentialRecord)?

    init(read: @escaping Read, write: @escaping Write, refresh: @escaping Refresh,
         verify: @escaping Verify, now: @escaping @MainActor () -> Date = Date.init,
         acquireLease: @escaping @MainActor () async throws -> SIWCSessionLease? = { nil },
         diagnostic: SIWCAuthDiagnostics? = nil) {
        self.read = read; self.write = write; self.refresh = refresh; self.verify = verify; self.now = now
        self.acquireLease = acquireLease; self.diagnostic = diagnostic
    }
    /// Synchronous epoch changes prevent a late refresh from resurrecting a disconnected or replaced session.
    @discardableResult func beginConnectionChange() -> UUID {
        epoch = UUID(); changingConnection = true; inFlight = nil; retainedCheckpoint = nil; checkpointLease = nil; return epoch
    }
    func isCurrentConnectionChange(_ value: UUID) -> Bool { changingConnection && epoch == value }
    func finishConnectionChange(_ value: UUID) { if epoch == value { changingConnection = false } }
    func invalidate() { epoch = UUID(); changingConnection = false; inFlight = nil; retainedCheckpoint = nil; checkpointLease = nil }
    var authorizationEpoch: UUID { epoch }
    func assertAuthorization(epoch expected: UUID) throws {
        guard epoch == expected, !changingConnection else { throw CancellationError() }
    }

    func credentials() async throws -> SIWCCredentialRecord {
        try Task.checkCancellation()
        guard !changingConnection else { throw SIWCRefreshFailure.temporarilyUnavailable }
        let currentEpoch = epoch
        if let task = inFlight?.task {
            return try await checkedResult(of: task, epoch: currentEpoch)
        }
        let id = UUID()
        // Caller cancellation cannot discard an already received rotation.
        let task = Task { @MainActor in
            defer { if self.inFlight?.id == id { self.inFlight = nil } }
            do { return try await self.resolve(epoch: currentEpoch) }
            catch {
                self.diagnostic?.record(.failed, error: error)
                throw error
            }
        }
        inFlight = (id, currentEpoch, task)
        return try await checkedResult(of: task, epoch: currentEpoch)
    }

    private func resolve(epoch expected: UUID) async throws -> SIWCCredentialRecord {
        let lease: SIWCSessionLease?
        if let checkpointLease { lease = checkpointLease }
        else { lease = try await acquireLease() }
        defer { withExtendedLifetime(lease) {} }
        try assertAuthorization(epoch: expected)

        let saved: SIWCCredentialRecord
        if let retainedCheckpoint, retainedCheckpoint.epoch == expected { saved = retainedCheckpoint.record }
        else {
            guard let stored = try read() else { throw SIWCFailure.authenticationRequired }
            saved = stored
        }
        diagnostic?.record(.read, grant: saved)
        if saved.planUsageDenied == true { throw SIWCFailure.planUsageNotGranted }
        guard saved.scopes.contains(SIWCRefreshProtocol.sharingScope) else { throw SIWCRefreshFailure.reauthenticationRequired }
        if saved.pendingRefresh == nil, !saved.accessToken.isEmpty, saved.expiresAt > now().addingTimeInterval(60) {
            return try permitted(saved)
        }
        if saved.pendingRefresh == nil, let earliest = saved.earliestRefreshAt, earliest > now() {
            if !saved.accessToken.isEmpty, saved.expiresAt > now().addingTimeInterval(30) { return try permitted(saved) }
            throw SIWCRefreshFailure.temporarilyUnavailable
        }
        return try await rotate(saved, epoch: expected, lease: lease)
    }
    private func checkedResult(of task: Task<SIWCCredentialRecord, any Error>, epoch expected: UUID) async throws -> SIWCCredentialRecord {
        do {
            let value = try await task.value
            try assertAuthorization(epoch: expected)
            try Task.checkCancellation()
            return try permitted(value)
        } catch {
            // A late failed waiter must not interpret an old grant's terminal error as revoking a new connection.
            try assertAuthorization(epoch: expected)
            throw error
        }
    }
    private func permitted(_ value: SIWCCredentialRecord) throws -> SIWCCredentialRecord {
        guard value.scopes.contains(SIWCRefreshProtocol.sharingScope) else { throw SIWCRefreshFailure.reauthenticationRequired }
        guard value.pendingRefresh == nil, !value.accessToken.isEmpty,
              value.expiresAt > now().addingTimeInterval(30) else { throw SIWCRefreshFailure.temporarilyUnavailable }
        return value
    }
    private func rotate(_ saved: SIWCCredentialRecord, epoch expected: UUID, lease: SIWCSessionLease?) async throws -> SIWCCredentialRecord {
        do {
            try assertAuthorization(epoch: expected)
            let rotation: SIWCPendingRefresh
            if let pending = saved.pendingRefresh { rotation = pending }
            else {
                guard let token = saved.refreshToken, !token.isEmpty else { throw SIWCRefreshFailure.reauthenticationRequired }
                do { rotation = try await refresh(saved) }
                catch is URLError where saved.expiresAt > now().addingTimeInterval(30) {
                    return try permitted(saved)
                }
                guard epoch == expected, !changingConnection else { throw CancellationError() }
            }
            var checkpoint = saved; checkpoint.pendingRefresh = rotation
            retainedCheckpoint = (expected, checkpoint)
            // Retry interrupted persistence before verification; never reuse the already consumed old refresh token.
            // This record remains unusable for inference until verification and the final write complete.
            do { try write(checkpoint) }
            catch {
                // Keep this lease until the sole replacement has a durable checkpoint.
                checkpointLease = lease
                throw error
            }
            checkpointLease = nil
            // From here a restarted or competing process can resume this durable checkpoint.
            // Do not prefer a memory copy over another process's newer rotation on retry.
            retainedCheckpoint = nil
            diagnostic?.record(.checkpointSaved, grant: checkpoint)
            try assertAuthorization(epoch: expected)
            let email = try await verify(rotation, saved.clientID, saved.subject)
            guard epoch == expected, !changingConnection else { throw CancellationError() }
            let next = SIWCCredentialRecord(clientID: saved.clientID, subject: saved.subject,
                email: email ?? saved.email, accessToken: rotation.accessToken, refreshToken: rotation.refreshToken,
                expiresAt: rotation.expiresAt, scopes: rotation.scopes, earliestRefreshAt: rotation.earliestRefreshAt,
                grantID: saved.grantID, idToken: rotation.idToken ?? saved.idToken)
            try write(next)
            diagnostic?.record(.rotationSaved, grant: next)
            if retainedCheckpoint?.epoch == expected { retainedCheckpoint = nil }
            return next
        } catch {
            guard epoch == expected, !changingConnection else { throw CancellationError() }
            if error as? SIWCFailure == .identityKeysUnavailable {
                // Discovery may return HTTP 200 while its key set is empty/stale. Keep the received rotation for retry.
                throw SIWCRefreshFailure.temporarilyUnavailable
            }
            if error as? SIWCRefreshFailure == .reauthenticationRequired || error as? SIWCFailure == .invalidIdentity {
                // Preserve registration and validated identity for reauthorization, but stop using invalid tokens.
                let invalid = SIWCCredentialRecord(clientID: saved.clientID, subject: saved.subject, email: saved.email,
                    accessToken: "", refreshToken: nil, expiresAt: .distantPast, scopes: [], grantID: saved.grantID)
                try write(invalid)
                if retainedCheckpoint?.epoch == expected { retainedCheckpoint = nil }
            }
            throw error
        }
    }
}
