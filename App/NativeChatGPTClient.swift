import Foundation
import Security
import AuthenticationServices
import Network
import SwiftUI

/// Never forward bearer tokens or code-exchange bodies through an HTTP redirect.
private final class ChatGPTNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private typealias ChatGPTCredentials = SIWCCredentialRecord

/// Private registration data and grants for users who have not enabled keyboard sharing.
private enum ChatGPTKeychain {
    private static let service = SharedStore.appBundleID + ".native-siwc"
    static func read(_ account: String) throws -> Data? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: account, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne] as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw SIWCKeychainAccess.failure(status: status) }
        return data
    }
    static func write(_ data: Data, _ account: String) throws {
        let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as CFDictionary
        let update = SecItemUpdate(query, [kSecValueData: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw SIWCKeychainAccess.failure(status: update) }
        let inserted = SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as CFDictionary, nil)
        guard inserted == errSecSuccess else { throw SIWCKeychainAccess.failure(status: inserted) }
    }
    static func accountIDs() throws -> [String] {
        guard let data = try read("account-index.v1") else { return [] }
        return try JSONDecoder().decode([String].self, from: data)
    }

    static func account(_ clientID: String) throws -> ChatGPTCredentials? {
        guard let data = try read("account.v1." + clientID) else { return nil }
        let saved = try JSONDecoder().decode(ChatGPTCredentials.self, from: data)
        guard saved.clientID == clientID else { throw SIWCFailure.invalidIdentity }
        return saved
    }

    /// Each issued client has its own private Keychain record. The index only orders labels.
    static func saveAccount(_ grant: ChatGPTCredentials) throws {
        if let stored = try account(grant.clientID), stored.subject != grant.subject {
            throw SIWCFailure.invalidIdentity
        }
        var ids = try accountIDs()
        try write(JSONEncoder().encode(grant), "account.v1." + grant.clientID)
        if !ids.contains(grant.clientID) {
            ids.append(grant.clientID)
            try write(JSONEncoder().encode(ids), "account-index.v1")
        }
    }

    static func removeCredentials() throws {
        let status = SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecAttrAccount: "credentials"] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SIWCKeychainAccess.failure(status: status)
        }
    }
}

@MainActor @Observable final class NativeChatGPTClient: NSObject, ASWebAuthenticationPresentationContextProviding, TranslationProvider {
    nonisolated let displayName = "Native ChatGPT SIWC"
    private static let network = URLSession(configuration: .ephemeral, delegate: ChatGPTNoRedirect(), delegateQueue: nil)
    private static let diagnostics = SIWCAuthDiagnostics(origin: .app)
    private static var pendingStore: SIWCPendingRegistrationStore {
        SIWCPendingRegistrationStore(read: { try ChatGPTKeychain.read("pending-registrations.v1") },
            write: { try ChatGPTKeychain.write($0, "pending-registrations.v1") })
    }
    private static let renewal = makeRenewal()

    private static func makeRenewal() -> SIWCRefreshCoordinator {
        SIWCRefreshCoordinator(read: {
            try reconcileGrant(enabled: SharedStore.live().settings().keyboardDirectTranslation)
        }, write: { saved in
            try writeGrant(saved, shared: SIWCSharedGrant.read() != nil)
        }, refresh: { previous in
            try await SIWCOAuthRenewal.refresh(previous, diagnostics: diagnostics, event: recordLiveEvent)
        }, verify: { rotation, clientID, subject in
            let email = try await SIWCOAuthRenewal.verify(rotation, clientID: clientID, subject: subject)
            recordLiveEvent("oauth.refresh.identity", detail: rotation.idToken == nil
                ? "No replacement ID token; retained verified account" : "Signature, claims and same account verified")
            return email
        }, now: { Date() }, acquireLease: { try await SIWCSessionLease.acquire() }, diagnostic: SIWCAuthDiagnostics(origin: .app))
    }

    private static func privateGrant() throws -> ChatGPTCredentials? {
        guard let data = try ChatGPTKeychain.read("credentials") else { return nil }
        return try JSONDecoder().decode(ChatGPTCredentials.self, from: data)
    }

    private static func currentGrant() throws -> ChatGPTCredentials? {
        if let shared = try SIWCSharedGrant.read() { return shared }
        return try privateGrant()
    }

    /// Called with the cross-process lease. The shared record wins until its
    /// latest value has been written to the private Keychain on opt-out.
    private static func reconcileGrant(enabled: Bool) throws -> ChatGPTCredentials? {
        if let shared = try SIWCSharedGrant.read() {
            if !enabled {
                try writeGrant(shared, shared: false)
                try SIWCSharedGrant.remove()
                KeyboardChatGPTSession.removeLegacy()
            }
            return shared
        }
        guard var saved = try privateGrant() else { return nil }
        if enabled {
            if saved.grantID == nil { saved.grantID = UUID() }
            try writeGrant(saved, shared: true)
            // A failed cleanup cannot promote a stale private copy over the shared item.
            try? ChatGPTKeychain.removeCredentials()
            KeyboardChatGPTSession.removeLegacy()
            diagnostics.record(.migrated, grant: saved)
            if let registration = try? ChatGPTKeychain.read("client-id"),
               let client = String(data: registration, encoding: .utf8) {
                diagnostics.record(client == saved.clientID ? .registrationMatched : .registrationMismatch)
            } else { diagnostics.record(.registrationMissing) }
        }
        return saved
    }

    private static func writeGrant(_ saved: ChatGPTCredentials, shared: Bool) throws {
        if shared { try SIWCSharedGrant.write(saved) }
        else { try ChatGPTKeychain.write(JSONEncoder().encode(saved), "credentials") }
    }
    struct SavedAccount: Identifiable {
        let id: String
        let label: String
    }
    private(set) var savedAccounts: [SavedAccount] = []
    private(set) var activeAccount: SavedAccount?
    private(set) var pendingRegistrations: [SIWCPendingRegistration] = []

    private func loadPendingRegistrations(activeClientID: String? = nil) {
        var confirmed = Set(savedAccounts.map(\.id))
        if let activeClientID { confirmed.insert(activeClientID) }
        if let pending = try? Self.pendingStore.registrations(excluding: confirmed) {
            pendingRegistrations = pending
        }
    }

    private static func confirmedClientIDs(checking clientID: String) throws -> Set<String> {
        var ids = Set(try ChatGPTKeychain.accountIDs())
        if let active = try currentGrant() { ids.insert(active.clientID) }
        if try ChatGPTKeychain.account(clientID) != nil { ids.insert(clientID) }
        return ids
    }

    private func loadAccountLabels() throws {
        var ids = try ChatGPTKeychain.accountIDs()
        let active = try Self.currentGrant()
        if let active, !ids.contains(active.clientID) { ids.insert(active.clientID, at: 0) }
        let accounts = try ids.enumerated().compactMap { index, id -> SavedAccount? in
            let record = active?.clientID == id ? active : try ChatGPTKeychain.account(id)
            guard let record else { return nil }
            let label = "账号 " + String(index + 1)
            return SavedAccount(id: id, label: record.email.map { label + " · " + $0 } ?? label)
        }
        savedAccounts = accounts
        activeAccount = accounts.first { $0.id == active?.clientID }
    }

    /// With the renewal lease held, save the outgoing latest rotation before committing the new active slot.
    private static func activate(_ grant: ChatGPTCredentials) throws {
        let previous = try currentGrant()
        let enabled = try SharedStore.live().settings().keyboardDirectTranslation
        let shared = try SIWCSharedGrant.read() != nil
        try SIWCAccountActivation.commit(grant, replacing: previous, archive: ChatGPTKeychain.saveAccount) { next in
            try writeGrant(next, shared: enabled || shared)
        }
        if enabled { try? ChatGPTKeychain.removeCredentials() }
        else if shared {
            // This slot remains authoritative even if moving it back to private storage needs a retry.
            _ = try? reconcileGrant(enabled: false)
        }
        KeyboardChatGPTSession.removeLegacy()
    }

    func useSavedAccount(_ clientID: String) {
        guard !connecting else { return }
        do {
            try SIWCSessionLease.withExclusiveAccess {
                if try Self.currentGrant()?.clientID == clientID { return }
                guard let grant = try ChatGPTKeychain.account(clientID) else { throw SIWCFailure.authenticationRequired }
                try Self.activate(grant)
                Self.renewal.invalidate()
                Self.diagnostics.record(.savedAccountSelected, grant: grant)
            }
            authorizationStatus.clearFailure()
            resetAccountCatalog()
            try loadAccountLabels()
            reload()
        } catch { status = authorizationStatus.rememberFailure(error) }
    }

    private func resetAccountCatalog() {
        availableModelIDs = []
        modelCatalogStatus = "尚未读取原生模型列表"
        Task { await OfficialChatGPTTransport.clearModelCache() }
    }

    var connected = false
    var connecting = false
    var status = "尚未进行 iPhone 原生官方授权"
    var modelCatalogStatus = "尚未读取原生模型列表"
    private(set) var availableModelIDs: [String] = []
    // Public OAuth request URL used by simulator integration tooling. Contains no token or verifier.
    private(set) var authorizationURL: URL?
    private var listener: NWListener?
    private var browser: ASWebAuthenticationSession?
    private var codeExchange: SIWCCodeExchange?
    private var attemptState = ""
    private var verifier = ""
    private var nonce = ""
    private var registration: SIWCAccountRegistration?
    private var hostID = ""
    private var timeout: Task<Void, Never>?
    private var generation = UUID()
    private var credentialEpoch: UUID?
    private var authorizationStatus = SIWCAuthorizationStatus()
    override init() { super.init(); try? loadAccountLabels(); reload() }
    func reload() {
        guard !connecting else { return }
        do {
            let saved = try Self.currentGrant()
            loadPendingRegistrations(activeClientID: saved?.clientID)
            let hasScope = saved?.scopes.contains(SIWCRefreshProtocol.sharingScope) == true
            let usableAccess = hasScope && saved?.pendingRefresh == nil &&
                saved?.accessToken.isEmpty == false && (saved?.expiresAt ?? .distantPast) > Date().addingTimeInterval(30)
            let renewable = hasScope && (saved?.refreshToken?.isEmpty == false || saved?.pendingRefresh != nil)
            connected = usableAccess || renewable
            if saved?.planUsageDenied == true {
                status = authorizationStatus.rememberFailure(SIWCFailure.planUsageNotGranted)
            } else if saved != nil && !connected {
                status = authorizationStatus.rememberFailure(SIWCRefreshFailure.reauthenticationRequired)
            } else {
                status = authorizationStatus.reloaded(validCredentials: usableAccess,
                    savedCredentialsPresent: saved != nil, current: status)
            }
        } catch {
            connected = false
            status = authorizationStatus.rememberFailure(error)
        }
    }
    /// Call once when the main App becomes active, never from the repeating synchronous refresh timer.
    func restoreConnectionIfNeeded() async {
        guard !connecting else { return }
        let attempt = generation
        let epoch = Self.renewal.authorizationEpoch
        Self.recordLiveEvent("restore.started", detail: "Foreground authorization recovery; no inference")
        do {
            _ = try await usableCredentials()
            guard generation == attempt, Self.renewal.authorizationEpoch == epoch else { return }
            authorizationStatus.clearFailure()
            Self.recordLiveEvent("restore.succeeded", detail: "Usable authorization available; no inference")
            reload()
        } catch is CancellationError {
            Self.recordLiveEvent("restore.cancelled", detail: "Recovery caller cancelled or connection changed")
        }
        catch {
            guard generation == attempt, Self.renewal.authorizationEpoch == epoch else { return }
            Self.recordLiveEvent("restore.failed", detail: SIWCAuthorizationStatus.safeFailureCategory(error))
            status = authorizationStatus.rememberFailure(error)
            reload()
        }
    }
    /// Foreground bootstrap moves a previous private grant once. The next
    /// translation in either process renews it when needed.
    func prepareKeyboardAuthorization() async {
        guard !connecting else { return }
        do {
            let lease = try await SIWCSessionLease.acquire()
            defer { withExtendedLifetime(lease) {} }
            guard !connecting else { return }
            let enabled = try SharedStore.live().settings().keyboardDirectTranslation
            _ = try Self.reconcileGrant(enabled: enabled)
            authorizationStatus.clearFailure()
            reload()
        } catch {
            Self.diagnostics.record(.failed, error: error)
            status = authorizationStatus.rememberFailure(error)
        }
    }

    private func usableCredentials() async throws -> ChatGPTCredentials {
        let saved = try await Self.renewal.credentials()
        authorizationStatus.clearFailure()
        return saved
    }
    func connect() {
        do {
            let saved = try Self.currentGrant()
            guard try saved != nil || ChatGPTKeychain.accountIDs().isEmpty else {
                status = "请选择已保存的 ChatGPT 账号，或连接其他账号。"
                return
            }
            startAuthorization(SIWCAccountRegistration(saved: saved))
        } catch { status = authorizationStatus.rememberFailure(error) }
    }

    func connectDifferentAccount() { startAuthorization(SIWCAccountRegistration(saved: nil)) }

    func resumePendingRegistration(_ clientID: String) {
        guard !connecting else { return }
        do {
            let confirmed = try Self.confirmedClientIDs(checking: clientID)
            guard let pending = try Self.pendingStore.registrations(excluding: confirmed)
                .first(where: { $0.clientID == clientID }) else { throw SIWCFailure.invalidIdentity }
            startAuthorization(SIWCAccountRegistration(pending: pending))
        } catch { status = authorizationStatus.rememberFailure(error) }
    }

    func reauthorizeSavedAccount(_ clientID: String) {
        do {
            let active = try Self.currentGrant()
            let saved = active?.clientID == clientID ? active : try ChatGPTKeychain.account(clientID)
            guard let saved else { throw SIWCFailure.authenticationRequired }
            startAuthorization(SIWCAccountRegistration(saved: saved))
        } catch { status = authorizationStatus.rememberFailure(error) }
    }

    private func startAuthorization(_ registration: SIWCAccountRegistration) {
        guard !connecting else { return }
        authorizationStatus.clearFailure()
        do {
            // An in-flight rotation must persist its replacement before starting a new login.
            credentialEpoch = try SIWCSessionLease.withExclusiveAccess { Self.renewal.beginConnectionChange() }
        } catch {
            status = authorizationStatus.rememberFailure(error)
            return
        }
        self.registration = registration
        connecting = true; codeExchange = nil; status = "启动官方授权…"
        generation = UUID(); let attempt = generation
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            guard let self, self.connecting, self.generation == attempt, self.codeExchange?.submitted != true else { return }
            self.fail(SIWCFailure.authorizationInterrupted)
        }
        do {
            attemptState = try SIWCProtocol.randomValue(); nonce = try SIWCProtocol.randomValue(); verifier = try SIWCProtocol.randomValue()
            let storedHost = try ChatGPTKeychain.read("host-id").flatMap { String(data: $0, encoding: .utf8) }
            if let pendingHostID = registration.pendingHostID {
                guard storedHost == pendingHostID else { throw SIWCFailure.invalidIdentity }
                hostID = pendingHostID
            } else if let storedHost {
                hostID = storedHost
            } else {
                hostID = "urn:uuid:\(UUID().uuidString)"
                try ChatGPTKeychain.write(Data(hostID.utf8), "host-id")
            }
            Self.diagnostics.record(registration.isNew ? .registrationRequested : .registrationReused)
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let service = try NWListener(using: parameters); listener = service
            service.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self, self.isCurrentAttempt(attempt) else { connection.cancel(); return }
                    connection.start(queue: .main)
                    self.receive(connection, attempt: attempt, line: SIWCLoopbackRequestLine())
                }
            }
            service.stateUpdateHandler = { [weak self] value in
                Task { @MainActor in
                    guard let self, self.listener === service, self.isCurrentAttempt(attempt) else { return }
                    if case .ready = value, let port = service.port { self.openAuthorization(port: port.rawValue) }
                    else if case .failed = value { self.fail(SIWCFailure.invalidCallback) }
                }
            }
            service.start(queue: .main)
        } catch { fail(error) }
    }
    private func openAuthorization(port: UInt16) {
        let attempt = generation
        guard isCurrentAttempt(attempt) else { return }
        let redirect = "http://127.0.0.1:\(port)/auth/callback"
        guard let registration, let url = registration.authorizationURL(redirect: redirect, hostID: hostID,
            state: attemptState, nonce: nonce, challenge: SIWCProtocol.challenge(verifier)) else {
            fail(SIWCFailure.invalidCallback)
            return
        }
        do { codeExchange = try SIWCCodeExchange(authorizationURL: url, verifier: verifier) }
        catch { fail(error); return }
        // The official authorization URL with account hints stays inside the browser handoff.
        if !registration.containsPrivateHints, registration.pendingHostID == nil { authorizationURL = url }
        #if DEBUG && targetEnvironment(simulator)
        if let publicURL = authorizationURL, ProcessInfo.processInfo.arguments.contains("SIWC_SIMULATOR_INTEGRATION") {
            try? Data(publicURL.absoluteString.utf8).write(to: FileManager.default.temporaryDirectory.appendingPathComponent("siwc-public-authorization-url.txt"), options: .atomic)
        }
        #endif
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: nil) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.generation == attempt, self.codeExchange?.submitted == false else { return }
                self.fail(SIWCFailure.authorizationInterrupted)
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = registration.needsIsolatedBrowser
        Self.diagnostics.record(.authorizationOpened)
        // Keep unverified registrations isolated from other account sessions.
        browser = session
        status = "等待官方账户授权；未开始翻译"
        if !session.start() { fail(SIWCFailure.invalidCallback) }
    }
    private func receive(_ connection: NWConnection, attempt: UUID, line: SIWCLoopbackRequestLine) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: line.remainingCapacity) { [weak self] bytes, _, complete, error in
            Task { @MainActor in
                guard let self, self.isCurrentAttempt(attempt), error == nil else { connection.cancel(); return }
                var line = line
                let target: String?
                do { target = try line.append(bytes, isComplete: complete) }
                catch { connection.cancel(); return }
                guard let target else {
                    self.receive(connection, attempt: attempt, line: line)
                    return
                }
                guard let port = self.listener?.port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)\(target)") else {
                    connection.cancel()
                    return
                }
                if self.codeExchange?.submitted == true && url.path == "/auth/complete" {
                    let html = Data("<!doctype html><title>Return to AI Chat Translator</title><p>Return to AI Chat Translator. The app validates the connection.</p>".utf8)
                    let header = Data("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.count)\r\nConnection: close\r\n\r\n".utf8)
                    connection.send(content: header + html, completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
                guard self.codeExchange?.submitted == false else { connection.cancel(); return }
                do {
                    guard let registration = self.registration,
                          let submission = try self.codeExchange?.takeSubmission(callbackURL: url) else { throw SIWCFailure.invalidCallback }
                    if registration.isNew {
                        let pending = SIWCPendingRegistration(clientID: submission.clientID, hostID: self.hostID)
                        try Self.pendingStore.retain(pending, confirmed: Self.confirmedClientIDs(checking: pending.clientID))
                    }
                    Self.diagnostics.record(.callbackValidated, clientIDSource: submission.clientIDSource)
                    // The five-minute browser deadline ends at the callback. Network requests have their own timeout.
                    self.timeout?.cancel(); self.timeout = nil
                    // Remove the one-time code from the visible callback URL immediately.
                    let header = Data("HTTP/1.1 302 Found\r\nLocation: /auth/complete\r\nCache-Control: no-store\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                    connection.send(content: header, completion: .contentProcessed { _ in connection.cancel() })
                    self.browser?.cancel(); self.browser = nil
                    try await self.exchange(submission, registration: registration, attempt: attempt)
                } catch {
                    connection.cancel()
                    if self.generation == attempt { self.fail(error) }
                }
            }
        }
    }
    private func exchange(_ submission: SIWCCodeExchange.Submission, registration: SIWCAccountRegistration, attempt: UUID) async throws {
        let lease = try await SIWCSessionLease.acquire()
        defer { withExtendedLifetime(lease) {} }
        guard isCurrentAttempt(attempt) else { throw CancellationError() }
        status = "校验官方凭据与身份签名…"
        let expectedNonce = nonce
        let clientID = submission.clientID
        Self.diagnostics.record(.exchangeStarted, clientIDSource: submission.clientIDSource)
        let data = try await Self.fetch(submission.request, reportExchange: true)
        guard isCurrentAttempt(attempt) else { throw CancellationError() }
        guard let token = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let idToken = token["id_token"] as? String, !idToken.isEmpty else { throw SIWCFailure.invalidResponse }
        let scopes = (token["scope"] as? String ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        let planGranted = scopes.contains(SIWCRefreshProtocol.sharingScope)
        let access: String
        let expiresAt: Date
        if planGranted {
            guard let bearer = token["access_token"] as? String, !bearer.isEmpty,
                  let type = token["token_type"] as? String, type.lowercased() == "bearer",
                  let expiry = token["expires_in"] as? Double, expiry > 0, expiry.isFinite else {
                throw SIWCFailure.invalidResponse
            }
            access = bearer
            expiresAt = Date().addingTimeInterval(expiry)
        } else {
            access = ""
            expiresAt = .distantPast
        }
        let discovery = try await Self.fetch(URLRequest(url: URL(string: SIWCProtocol.issuer + "/.well-known/openid-configuration")!))
        guard isCurrentAttempt(attempt) else { throw CancellationError() }
        guard let config = try JSONSerialization.jsonObject(with: discovery) as? [String: Any],
              config["issuer"] as? String == SIWCProtocol.issuer,
              let uri = config["jwks_uri"] as? String, let jwksURL = URL(string: uri),
              jwksURL.scheme == "https", jwksURL.host == "auth.openai.com", jwksURL.port == nil else { throw SIWCFailure.invalidIdentity }
        let jwks = try await Self.fetch(URLRequest(url: jwksURL))
        guard isCurrentAttempt(attempt) else { throw CancellationError() }
        let identity = try SIWCProtocol.verifyIDToken(idToken, jwks: jwks, clientID: clientID, nonce: expectedNonce)
        try registration.validate(issuedClientID: clientID, verifiedSubject: identity.subject,
                                  savedClientIDs: Self.confirmedClientIDs(checking: clientID))
        Self.diagnostics.record(.identityVerified)
        let saved = ChatGPTCredentials(clientID: clientID, subject: identity.subject, email: identity.email,
            accessToken: access, refreshToken: planGranted ? token["refresh_token"] as? String : nil,
            expiresAt: expiresAt, scopes: scopes,
            earliestRefreshAt: SIWCRefreshProtocol.earliestRefreshDate(token["earliest_refresh_at"]),
            idToken: idToken, planUsageDenied: !planGranted)
        try Self.activate(saved)
        if registration.needsIsolatedBrowser {
            // An activated client is filtered out of the pending list if cleanup is interrupted.
            try? Self.pendingStore.complete(clientID: clientID)
        }
        Self.diagnostics.record(.accountActivated, grant: saved)
        if let credentialEpoch { Self.renewal.finishConnectionChange(credentialEpoch) }
        credentialEpoch = nil
        authorizationStatus.clearFailure()
        connecting = false; timeout?.cancel(); timeout = nil
        listener?.cancel(); listener = nil
        attemptState = ""; verifier = ""; nonce = ""; codeExchange = nil; self.registration = nil; authorizationURL = nil; clearPublicDiagnosticURL()
        resetAccountCatalog()
        try? loadAccountLabels()
        reload()
    }
    private static func fetch(_ request: URLRequest, reportExchange: Bool = false) async throws -> Data {
        var request = request; request.timeoutInterval = 30
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await network.data(for: request) }
        catch {
            if reportExchange { diagnostics.record(.exchangeTransportFailed, error: error) }
            throw error
        }
        guard let response = response as? HTTPURLResponse else {
            if reportExchange { diagnostics.record(.exchangeTransportFailed, error: SIWCFailure.invalidResponse) }
            throw SIWCFailure.invalidResponse
        }
        if reportExchange {
            diagnostics.record(.exchangeResponse, httpStatus: response.statusCode,
                               exchange: SIWCExchangeDiagnostic(data: data, response: response))
        }
        guard (200..<300).contains(response.statusCode) else { throw SIWCFailure.http(response.statusCode) }
        guard data.count <= 1_000_000 else { throw SIWCFailure.invalidResponse }
        return data
    }
    func checkModelCatalog() async {
        do {
            let names = try await verifiedModels()
            modelCatalogStatus = "PASS：原生模型列表读取成功（未请求翻译）\n" + names.joined(separator: ", ")
        } catch { modelCatalogStatus = "BLOCKED：" + ((error as? SIWCFailure)?.errorDescription ?? "原生模型列表读取失败") }
    }
    func verifiedModels() async throws -> [String] {
        let epoch = Self.renewal.authorizationEpoch
        let auth = try await usableCredentials()
        try Self.renewal.assertAuthorization(epoch: epoch)
        let names = try await OfficialChatGPTTransport.models(session: .init(accessToken: auth.accessToken, expiresAt: auth.expiresAt))
        try Self.renewal.assertAuthorization(epoch: epoch)
        availableModelIDs = Array(Set(names)).sorted()
        modelCatalogStatus = "PASS：原生模型列表读取成功（未请求翻译）\n" + names.joined(separator: ", ")
        return names
    }
    func translate(_ input: TranslationRequest) async throws -> TranslationResult {
        let trace = TranslationTrace(requestID: input.id, provider: .chatGPT)
        trace.mark(.requestPrepared)
        do {
            let result = try await translate(input, trace: trace)
            try? TranslationDiagnostics.save(trace.finish(status: .succeeded))
            return result
        } catch {
            try? TranslationDiagnostics.save(trace.finish(status: error is CancellationError ? .cancelled : .failed))
            throw error
        }
    }
    func translate(_ input: TranslationRequest, trace: TranslationTrace) async throws -> TranslationResult {
        do { return try await performTranslation(input, trace: trace) }
        catch {
            Self.recordLiveEvent("failed", detail: (error as? SIWCFailure)?.errorDescription ?? (error as? URLError).map { "URL transport code \($0.code.rawValue)" } ?? "invalid_response")
            throw error
        }
    }
    private func performTranslation(_ input: TranslationRequest, trace: TranslationTrace) async throws -> TranslationResult {
        let epoch = Self.renewal.authorizationEpoch
        let saved = try await usableCredentials()
        try Self.renewal.assertAuthorization(epoch: epoch)
        trace.protectCredential(saved.accessToken)
        trace.mark(.authorizationReady)
        let result = try await OfficialChatGPTTransport.translate(input,
            session: ChatGPTUsageSession(accessToken: saved.accessToken, expiresAt: saved.expiresAt),
            event: Self.recordLiveEvent,
            trace: trace,
            authorize: { try await Self.renewal.assertAuthorization(epoch: epoch) })
        try await Self.renewal.assertAuthorization(epoch: epoch)
        return result
    }
    /// The settings writer holds the same lease while publishing permission and moving credentials.
    func updateKeyboardConnection(enabled: Bool) throws {
        let saved = try Self.reconcileGrant(enabled: enabled)
        if enabled && saved == nil { throw SIWCFailure.authenticationRequired }
    }
    nonisolated private static func recordLiveEvent(_ phase: String, detail: String) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("LIVE_CHATGPT_INTEGRATION") else { return }
        // Only public protocol metadata, never tokens, codes, URLs, prompts or model output.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("siwc-live-request-events.json")
        var events = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [[String: String]] ?? []
        events.append(["phase": phase, "detail": detail, "time": ISO8601DateFormatter().string(from: Date())])
        try? JSONSerialization.data(withJSONObject: Array(events.suffix(64)), options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
        #endif
    }
    private func fail(_ error: any Error) {
        generation = UUID()
        if let credentialEpoch { Self.renewal.finishConnectionChange(credentialEpoch) }
        credentialEpoch = nil
        Self.diagnostics.record(.failed, error: error)
        // Do not surface arbitrary network response bodies, OAuth URLs, codes or credentials.
        status = authorizationStatus.rememberFailure(error)
        connecting = false; listener?.cancel(); listener = nil
        timeout?.cancel(); timeout = nil
        codeExchange = nil; browser?.cancel(); browser = nil
        attemptState = ""; verifier = ""; nonce = ""; registration = nil; authorizationURL = nil
        clearPublicDiagnosticURL()
        loadPendingRegistrations()
    }
    private func clearPublicDiagnosticURL() {
        #if DEBUG && targetEnvironment(simulator)
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("siwc-public-authorization-url.txt"))
        #endif
    }
    func cancelConnection() { fail(SIWCFailure.authorizationInterrupted) }
    func disconnectLocally() {
        do {
            try SIWCSessionLease.withExclusiveAccess {
                if let active = try Self.currentGrant() {
                    let signedOut = ChatGPTCredentials(clientID: active.clientID, subject: active.subject, email: active.email,
                        accessToken: "", refreshToken: nil, expiresAt: .distantPast, scopes: [])
                    try ChatGPTKeychain.saveAccount(signedOut)
                }
                try ChatGPTKeychain.removeCredentials()
                try SIWCSharedGrant.remove()
                KeyboardChatGPTSession.removeLegacy()
                Self.renewal.invalidate()
                cancelConnection()
                connected = false
                resetAccountCatalog()
                try? loadAccountLabels()
                authorizationStatus.clearFailure()
                status = "已移除本机凭据；如需撤销远端授权，请在 ChatGPT 的应用权限中撤销。"
            }
        } catch { status = authorizationStatus.rememberFailure(error) }
    }
    private func isCurrentAttempt(_ attempt: UUID) -> Bool {
        generation == attempt && connecting && credentialEpoch.map { Self.renewal.isCurrentConnectionChange($0) } == true
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}
