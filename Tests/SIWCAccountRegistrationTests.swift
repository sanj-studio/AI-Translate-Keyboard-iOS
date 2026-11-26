import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct SIWCAccountRegistrationTests {
    private let first = SIWCCredentialRecord(clientID: "oaiapp_FIXTURE_A", subject: "FIXTURE_A", email: "test@example.invalid",
        accessToken: "ACCESS_FIXTURE_A", refreshToken: "REFRESH_FIXTURE_A", expiresAt: .distantFuture,
        scopes: [SIWCRefreshProtocol.sharingScope], idToken: "IDENTITY_FIXTURE_A")

    private func parameters(_ attempt: SIWCAccountRegistration) throws -> [String: String] {
        let url = try #require(attempt.authorizationURL(redirect: "http://127.0.0.1:4090/auth/callback",
            hostID: "urn:uuid:FIXTURE", state: "STATE", nonce: "NONCE", challenge: "CHALLENGE"))
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return Dictionary(uniqueKeysWithValues: query.compactMap { item in item.value.map { (item.name, $0) } })
    }

    @Test func addingAnAccountUsesDynamicRegistrationWithoutTheCurrentAccountsHints() throws {
        let returning = try parameters(SIWCAccountRegistration(saved: first))
        let adding = try parameters(SIWCAccountRegistration(saved: nil))
        #expect(returning["client_id"] == first.clientID)
        #expect(returning["id_token_hint"] == first.idToken)
        #expect(returning["login_hint"] == first.email)
        #expect(returning["agent_name_hint"] == nil)
        #expect(adding["client_id"] == "dynamic_agent_client")
        #expect(adding["id_token_hint"] == nil && adding["login_hint"] == nil)
        #expect(adding["agent_name_hint"] == "AI Chat Translator")
        #expect(adding["ext_agent_host_id"] == returning["ext_agent_host_id"])
        #expect(adding["code_challenge_method"] == "S256")
    }

    @Test func sameAccountAuthorizationMustKeepBothIssuedClientAndVerifiedSubject() throws {
        let attempt = SIWCAccountRegistration(saved: first)
        try attempt.validate(issuedClientID: first.clientID, verifiedSubject: first.subject, savedClientIDs: [first.clientID])
        #expect(throws: SIWCFailure.invalidIdentity) {
            try attempt.validate(issuedClientID: first.clientID, verifiedSubject: "FIXTURE_B", savedClientIDs: [first.clientID])
        }
        #expect(throws: SIWCFailure.invalidIdentity) {
            try attempt.validate(issuedClientID: "oaiapp_FIXTURE_B", verifiedSubject: first.subject, savedClientIDs: [first.clientID])
        }
    }

    @Test func newRegistrationCannotReplaceAnExistingClientEvenWithAValidIdentity() throws {
        let adding = SIWCAccountRegistration(saved: nil)
        try adding.validate(issuedClientID: "oaiapp_FIXTURE_B", verifiedSubject: "FIXTURE_B", savedClientIDs: [first.clientID])
        #expect(throws: SIWCFailure.invalidIdentity) {
            try adding.validate(issuedClientID: first.clientID, verifiedSubject: first.subject, savedClientIDs: [first.clientID])
        }
    }

    @Test func workspaceDenialIsAStateBoundAuthorizationFailure() throws {
        let url = try #require(URL(string: "http://127.0.0.1:4090/auth/callback?state=STATE&error=3p_login_workspace_scope_denied"))
        #expect(throws: SIWCFailure.workspaceScopeDenied) {
            try SIWCProtocol.callback(url, state: "STATE", existingClientID: nil)
        }
        #expect(throws: SIWCFailure.invalidCallback) {
            try SIWCProtocol.callback(url, state: "WRONG", existingClientID: nil)
        }
        #expect(SIWCAuthorizationStatus.safeFailureCategory(SIWCFailure.workspaceScopeDenied) == "3p_login_workspace_scope_denied")
    }

    @Test func accountSwitchPreservesLatestSeparateGrantsAndFencesOldRequests() throws {
        let second = SIWCCredentialRecord(clientID: "oaiapp_FIXTURE_B", subject: "FIXTURE_B", email: first.email,
            accessToken: "ACCESS_FIXTURE_B", refreshToken: "REFRESH_FIXTURE_B", expiresAt: .distantFuture,
            scopes: first.scopes, grantID: UUID(), idToken: "IDENTITY_FIXTURE_B")
        var current = first
        current.grantID = UUID()
        let previousID = current.grantID
        var archived: [String: SIWCCredentialRecord] = [:]
        try SIWCAccountActivation.commit(second, replacing: current, archive: { archived[$0.clientID] = $0 }) {
            current = $0
        }
        #expect(current.clientID == second.clientID && current.refreshToken == second.refreshToken)
        #expect(archived[first.clientID]?.refreshToken == first.refreshToken)
        #expect(archived[second.clientID]?.subject == second.subject)
        let restored = try #require(archived[first.clientID])
        try SIWCAccountActivation.commit(restored, replacing: current, archive: { archived[$0.clientID] = $0 }) {
            current = $0
        }
        #expect(current.clientID == first.clientID && current.idToken == first.idToken)
        #expect(current.grantID != previousID)
        #expect(archived[second.clientID]?.refreshToken == second.refreshToken)
    }

    @Test func failedStorageKeepsThePreviousActiveGrant() throws {
        var active = first
        let second = SIWCCredentialRecord(clientID: "oaiapp_FIXTURE_B", subject: "FIXTURE_B", email: nil,
            accessToken: "", refreshToken: nil, expiresAt: .distantPast, scopes: [], planUsageDenied: true)
        #expect(throws: SIWCRefreshFailure.busy) {
            try SIWCAccountActivation.commit(second, replacing: active, archive: { _ in throw SIWCRefreshFailure.busy }) {
                active = $0
            }
        }
        #expect(active == first)
        var saved: [String: SIWCCredentialRecord] = [:]
        #expect(throws: SIWCRefreshFailure.busy) {
            try SIWCAccountActivation.commit(second, replacing: active, archive: { saved[$0.clientID] = $0 }) { _ in
                throw SIWCRefreshFailure.busy
            }
        }
        #expect(active == first)
        #expect(saved[first.clientID] == first)
        #expect(saved[second.clientID]?.subject == second.subject)
    }

    @Test @MainActor func verifiedIdentityWithoutPlanPermissionStopsBeforeRefreshOrInference() async throws {
        var identityOnly = first
        identityOnly.planUsageDenied = true
        let coordinator = SIWCRefreshCoordinator(read: { identityOnly }, write: { _ in Issue.record("Unexpected credential write") },
            refresh: { _ in Issue.record("Unexpected OAuth refresh"); throw SIWCFailure.invalidResponse },
            verify: { _, _, _ in nil })
        await #expect(throws: SIWCFailure.planUsageNotGranted) { try await coordinator.credentials() }
    }
}
