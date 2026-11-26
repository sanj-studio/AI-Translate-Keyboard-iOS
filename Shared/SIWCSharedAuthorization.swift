import Foundation
import Security
import Darwin

/// The lock file contains no credentials. The kernel releases the lease if its owner exits.
final class SIWCSessionLease {
    private let descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }

    static func tryAcquire(in directory: URL) throws -> SIWCSessionLease? {
        let path = directory.appendingPathComponent("siwc-renewal.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw SIWCRefreshFailure.busy }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return SIWCSessionLease(descriptor: fd) }
        let error = errno
        close(fd)
        if error == EWOULDBLOCK { return nil }
        throw SIWCRefreshFailure.busy
    }

    @MainActor static func acquire(in directory: URL) async throws -> SIWCSessionLease {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        repeat {
            try Task.checkCancellation()
            if let lease = try tryAcquire(in: directory) { return lease }
            try await clock.sleep(for: .milliseconds(100))
        } while clock.now < deadline
        throw SIWCRefreshFailure.busy
    }

    @MainActor static func acquire() async throws -> SIWCSessionLease? {
        try await acquire(in: SharedStore.live().directory)
    }

    @MainActor static func withExclusiveAccess<T>(_ body: () throws -> T) throws -> T {
        guard let lease = try tryAcquire(in: SharedStore.live().directory) else { throw SIWCRefreshFailure.busy }
        defer { withExtendedLifetime(lease) {} }
        return try body()
    }

    deinit { close(descriptor) }
}

/// No caller-provided strings, URLs, account identifiers, token values or message text enter the log.
struct SIWCAuthDiagnostics: Sendable {
    enum Origin: String, Codable, Sendable { case app, keyboard }
    enum Phase: String, Codable, Sendable {
        case read, migrated, legacyAccessOnly, registrationReused, registrationRequested, registrationMatched, registrationMissing, registrationMismatch
        case authorizationOpened, callbackValidated, exchangeStarted, exchangeResponse, exchangeTransportFailed, identityVerified
        case accountActivated, savedAccountSelected
        case refreshPost, refreshResponse, checkpointSaved, rotationSaved, failed
        case modelPost, modelResponse, modelSucceeded
    }
    private struct Entry: Codable {
        let time: Date
        let phase: Phase
        let planUsageGranted: Bool?
        let offlineAccessGranted: Bool?
        let refreshPresent: Bool?
        let pendingRotation: Bool?
        let accessExpiresAt: Date?
        let earliestRefreshAt: Date?
        let httpStatus: Int?
        let failureCategory: String?
        let clientIDSource: SIWCCodeExchange.ClientIDSource?
        let oauthError: String?
        let redactedErrorDescription: String?
        let requestID: String?
    }

    let origin: Origin
    private static let lock = NSLock()

    func record(_ phase: Phase, grant: SIWCCredentialRecord? = nil, httpStatus: Int? = nil, error: (any Error)? = nil,
                clientIDSource: SIWCCodeExchange.ClientIDSource? = nil, exchange: SIWCExchangeDiagnostic? = nil) {
        #if os(iOS)
        Self.lock.withLock {
            guard let directory = try? SharedStore.live().directory else { return }
            var file = directory.appendingPathComponent("siwc-\(origin.rawValue)-authorization.json")
            let stored = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
            let event = Entry(time: Date(), phase: phase,
                planUsageGranted: grant.map { $0.scopes.contains(SIWCRefreshProtocol.sharingScope) },
                offlineAccessGranted: grant.map { $0.scopes.contains("offline_access") },
                refreshPresent: grant.map { $0.refreshToken?.isEmpty == false },
                pendingRotation: grant.map { $0.pendingRefresh != nil },
                accessExpiresAt: grant?.expiresAt, earliestRefreshAt: grant?.earliestRefreshAt,
                httpStatus: httpStatus, failureCategory: error.map(SIWCAuthorizationStatus.safeFailureCategory),
                clientIDSource: clientIDSource, oauthError: exchange?.oauthError,
                redactedErrorDescription: exchange?.redactedDescription, requestID: exchange?.requestID)
            let recent = Array((stored + [event]).suffix(48))
            guard let bytes = try? JSONEncoder().encode(recent) else { return }
            try? bytes.write(to: file, options: [.atomic, .completeFileProtection])
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try? file.setResourceValues(values)
        }
        #endif
    }

    func modelEvent(_ phase: String, detail: String) {
        if phase == "responses.post" { record(.modelPost) }
        if phase == "responses.headers", let status = Int(detail) { record(.modelResponse, httpStatus: status) }
    }
}

/// A single atomic Keychain item for the authorized App and its keyboard.
/// The existing App Group entitlement grants this local Keychain namespace on iOS.
enum SIWCSharedGrant {
    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: SharedStore.appBundleID + ".shared-siwc",
         kSecAttrAccount: "grant", kSecAttrAccessGroup: SharedStore.sharedKeychainGroup, kSecAttrSynchronizable: false]
    }

    static func read() throws -> SIWCCredentialRecord? {
        var lookup = query; lookup[kSecReturnData] = true; lookup[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SIWCKeychainAccess.failure(status: status) }
        guard let bytes = result as? Data else { throw SIWCRefreshFailure.busy }
        return try JSONDecoder().decode(SIWCCredentialRecord.self, from: bytes)
    }

    static func write(_ value: SIWCCredentialRecord) throws {
        let bytes = try JSONEncoder().encode(value)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: bytes] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw SIWCKeychainAccess.failure(status: status) }
        var item = query
        item[kSecValueData] = bytes
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let inserted = SecItemAdd(item as CFDictionary, nil)
        guard inserted == errSecSuccess else { throw SIWCKeychainAccess.failure(status: inserted) }
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SIWCKeychainAccess.failure(status: status)
        }
    }
}

private final class SIWCOAuthNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum SIWCOAuthRenewal {
    private static let network: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config, delegate: SIWCOAuthNoRedirect(), delegateQueue: nil)
    }()

    static func refresh(_ saved: SIWCCredentialRecord, diagnostics: SIWCAuthDiagnostics,
                        event: @Sendable (String, String) -> Void = { _, _ in }) async throws -> SIWCPendingRefresh {
        guard let refresh = saved.refreshToken, !refresh.isEmpty else { throw SIWCRefreshFailure.reauthenticationRequired }
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "client_id", value: saved.clientID),
            URLQueryItem(name: "refresh_token", value: refresh),
            URLQueryItem(name: "resource", value: SIWCProtocol.resource)
        ]
        var request = URLRequest(url: URL(string: SIWCProtocol.issuer + "/api/accounts/oauth/token")!)
        request.httpMethod = "POST"
        request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        diagnostics.record(.refreshPost, grant: saved)
        event("oauth.refresh.post", "Existing grant; no new scopes")
        let (data, status) = try await response(request)
        diagnostics.record(.refreshResponse, httpStatus: status)
        event("oauth.refresh.headers", String(status))
        guard status == 200 else { throw SIWCRefreshProtocol.endpointFailure(data: data, status: status) }
        return try SIWCRefreshProtocol.rotation(data: data, previous: saved, receivedAt: Date())
    }

    static func verify(_ pending: SIWCPendingRefresh, clientID: String, subject: String) async throws -> String? {
        guard let token = pending.idToken else { return nil }
        let keys: Data
        do {
            let (discovery, status) = try await response(URLRequest(url: URL(string: SIWCProtocol.issuer + "/.well-known/openid-configuration")!))
            guard status == 200, let config = try JSONSerialization.jsonObject(with: discovery) as? [String: Any],
                  config["issuer"] as? String == SIWCProtocol.issuer,
                  let uri = config["jwks_uri"] as? String, let url = URL(string: uri),
                  url.scheme == "https", url.host == "auth.openai.com", url.port == nil,
                  url.user == nil, url.password == nil else { throw SIWCRefreshFailure.temporarilyUnavailable }
            let (data, jwksStatus) = try await response(URLRequest(url: url))
            guard jwksStatus == 200 else { throw SIWCRefreshFailure.temporarilyUnavailable }
            keys = data
        } catch { throw SIWCRefreshFailure.temporarilyUnavailable }
        return try SIWCProtocol.verifyRefreshedIDToken(token, jwks: keys, clientID: clientID,
            subject: subject, receivedAt: pending.receivedAt).email
    }

    private static func response(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await network.data(for: request)
        guard data.count <= 1_000_000, let http = response as? HTTPURLResponse else { throw SIWCFailure.invalidResponse }
        return (data, http.statusCode)
    }
}
