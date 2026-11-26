import Foundation
import Security

/// The legacy access-only item is used solely to distinguish a pending upgrade from a missing connection.
@MainActor enum KeyboardChatGPTSession {
    static let diagnostics = SIWCAuthDiagnostics(origin: .keyboard)

    private static var legacyQuery: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: SharedStore.appBundleID + ".keyboard-access.v04",
         kSecAttrAccount: "access-only", kSecAttrAccessGroup: SharedStore.sharedKeychainGroup, kSecAttrSynchronizable: false]
    }

    private static let renewal = makeRenewal()

    private static func makeRenewal() -> SIWCRefreshCoordinator {
        SIWCRefreshCoordinator(read: {
            try enabledGrant()
        }, write: { saved in
            // The App serializes permission changes with this same refresh lease. Persist a
            // received rotation even if sharing was turned off while the network was in flight.
            try SIWCSharedGrant.write(saved)
        }, refresh: { saved in
            try await SIWCOAuthRenewal.refresh(saved, diagnostics: diagnostics)
        }, verify: { pending, client, subject in
            try await SIWCOAuthRenewal.verify(pending, clientID: client, subject: subject)
        }, now: { Date() }, acquireLease: { try await SIWCSessionLease.acquire() }, diagnostic: SIWCAuthDiagnostics(origin: .keyboard))
    }

    private static func enabledGrant() throws -> SIWCCredentialRecord {
        guard try SharedStore.live().settings().keyboardDirectTranslation else { throw CancellationError() }
        if let grant = try SIWCSharedGrant.read() { return grant }
        let legacy = SecItemCopyMatching(legacyQuery as CFDictionary, nil)
        if legacy == errSecSuccess { throw SIWCRefreshFailure.migrationRequired }
        if legacy != errSecItemNotFound { throw SIWCKeychainAccess.failure(status: legacy) }
        throw SIWCFailure.authenticationRequired
    }

    static func checkConnection() throws {
        let grant = try enabledGrant()
        if grant.planUsageDenied == true { throw SIWCFailure.planUsageNotGranted }
        guard grant.scopes.contains(SIWCRefreshProtocol.sharingScope) else { throw SIWCRefreshFailure.reauthenticationRequired }
        if grant.pendingRefresh == nil && (grant.accessToken.isEmpty || grant.expiresAt <= Date()),
           grant.refreshToken?.isEmpty != false { throw SIWCRefreshFailure.reauthenticationRequired }
    }

    static func session() async throws -> ChatGPTUsageSession {
        let grant: SIWCCredentialRecord
        do { grant = try await renewal.credentials() }
        catch SIWCRefreshFailure.migrationRequired {
            diagnostics.record(.legacyAccessOnly)
            throw SIWCRefreshFailure.migrationRequired
        }
        guard let id = grant.grantID else { throw SIWCRefreshFailure.busy }
        try assertAuthorized(id: id)
        return ChatGPTUsageSession(accessToken: grant.accessToken, expiresAt: grant.expiresAt, id: id)
    }

    static func assertAuthorized(id: UUID) throws {
        let grant = try enabledGrant()
        guard grant.grantID == id, grant.scopes.contains(SIWCRefreshProtocol.sharingScope),
              !grant.accessToken.isEmpty else { throw CancellationError() }
    }

    static func removeLegacy() { SecItemDelete(legacyQuery as CFDictionary) }
}
