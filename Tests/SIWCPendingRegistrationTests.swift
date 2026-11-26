import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct SIWCPendingRegistrationTests {
    private let redirect = "http://127.0.0.1:4090/auth/callback"
    private let hostID = "urn:uuid:FIXTURE_HOST"
    private let freeClient = "oaiapp_FIXTURE_NEW"
    private let pro = SIWCCredentialRecord(clientID: "oaiapp_FIXTURE_PRO", subject: "PRO_SUBJECT", email: nil,
        accessToken: "PRO_ACCESS", refreshToken: "PRO_REFRESH", expiresAt: .distantFuture,
        scopes: [SIWCRefreshProtocol.sharingScope])

    private func store(at file: URL) -> SIWCPendingRegistrationStore {
        SIWCPendingRegistrationStore(read: {
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            return try Data(contentsOf: file)
        }, write: { try $0.write(to: file, options: .atomic) })
    }

    private func request(_ registration: SIWCAccountRegistration) throws -> (URL, verifier: String, state: String, nonce: String) {
        let state = try SIWCProtocol.randomValue()
        let nonce = try SIWCProtocol.randomValue()
        let verifier = try SIWCProtocol.randomValue()
        let url = try #require(registration.authorizationURL(redirect: redirect, hostID: hostID, state: state,
            nonce: nonce, challenge: SIWCProtocol.challenge(verifier)))
        return (url, verifier, state, nonce)
    }

    @Test func invalidGrantKeepsOnlyTheIssuedRegistrationAndFreshRetrySurvivesRestart() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }

        do {
            let initial = try request(SIWCAccountRegistration(saved: nil))
            var exchange = try SIWCCodeExchange(authorizationURL: initial.0, verifier: initial.verifier)
            let callback = try #require(URL(string: redirect + "?state=" + initial.state
                + "&client_id=" + freeClient + "&code=FIXTURE_REJECTED_CODE"))
            let submission = try exchange.takeSubmission(callbackURL: callback)
            try store(at: file).retain(.init(clientID: submission.clientID, hostID: hostID), confirmed: [pro.clientID])
            let endpoint = try #require(submission.request.url)
            let response = try #require(HTTPURLResponse(url: endpoint, statusCode: 400,
                httpVersion: nil, headerFields: nil))
            let diagnostic = SIWCExchangeDiagnostic(data: Data(#"{"error":"invalid_grant"}"#.utf8), response: response)
            #expect(diagnostic.oauthError == "invalid_grant")

            let records = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: String]])
            #expect(records == [["clientID": freeClient, "hostID": hostID]])

            // Reopen the persisted store with no dependency on the first OAuth attempt.
            let reopened = store(at: file)
            let pending = try #require(reopened.registrations().first)
            let resume = SIWCAccountRegistration(pending: pending)
            let fresh = try request(resume)
            #expect(fresh.state != initial.state)
            #expect(fresh.nonce != initial.nonce)
            #expect(fresh.verifier != initial.verifier)
            let query = try #require(URLComponents(url: fresh.0, resolvingAgainstBaseURL: false)?.queryItems)
            let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value) })
            #expect(fields["client_id"] == freeClient)
            #expect(fields["ext_agent_host_id"] == hostID)
            #expect(fields["agent_name_hint"] == nil && fields["id_token_hint"] == nil && fields["login_hint"] == nil)
            #expect(resume.subject == nil && resume.needsIsolatedBrowser)

            var retry = try SIWCCodeExchange(authorizationURL: fresh.0, verifier: fresh.verifier)
            #expect(throws: SIWCFailure.invalidCallback) { try retry.takeSubmission(callbackURL: callback) }
            let freshCallback = try #require(URL(string: redirect + "?state=" + fresh.state + "&code=FIXTURE_FRESH_CODE"))
            let freshSubmission = try retry.takeSubmission(callbackURL: freshCallback)
            #expect(freshSubmission.clientID == freeClient)
            #expect(freshSubmission.clientIDSource == .savedRegistration)
        }

        let restarted = try #require(store(at: file).registrations().first)
        #expect(restarted == SIWCPendingRegistration(clientID: freeClient, hostID: hostID))
    }

    @Test func pendingRegistrationsStaySeparateFromConfirmedAndFromNewAccountActions() throws {
        var bytes: Data?
        let storage = SIWCPendingRegistrationStore(read: { bytes }, write: { bytes = $0 })
        let pending = SIWCPendingRegistration(clientID: freeClient, hostID: hostID)
        let other = SIWCPendingRegistration(clientID: "oaiapp_FIXTURE_OTHER", hostID: hostID)
        try storage.retain(pending, confirmed: [pro.clientID])
        try storage.retain(other, confirmed: [pro.clientID])
        #expect(throws: SIWCFailure.invalidIdentity) { try storage.retain(pending, confirmed: [pro.clientID]) }
        #expect(throws: SIWCFailure.invalidIdentity) {
            try storage.retain(.init(clientID: pro.clientID, hostID: hostID), confirmed: [pro.clientID])
        }
        #expect(try storage.registrations() == [pending, other])
        #expect(try storage.registrations(excluding: [freeClient]) == [other])

        let resume = SIWCAccountRegistration(pending: pending)
        #expect(throws: SIWCFailure.invalidIdentity) {
            try resume.validate(issuedClientID: other.clientID, verifiedSubject: "VERIFIED", savedClientIDs: [pro.clientID])
        }
        #expect(throws: SIWCFailure.invalidIdentity) {
            try resume.validate(issuedClientID: freeClient, verifiedSubject: "VERIFIED", savedClientIDs: [freeClient])
        }
        try resume.validate(issuedClientID: freeClient, verifiedSubject: "VERIFIED", savedClientIDs: [pro.clientID])
        #expect(SIWCAccountRegistration(saved: pro).clientID == pro.clientID)
        #expect(SIWCAccountRegistration(saved: nil).isNew)
    }

    @Test func anInvalidPersistedClientCannotBecomeDynamicRegistration() throws {
        let bad = try JSONEncoder().encode([SIWCPendingRegistration(clientID: "dynamic_agent_client", hostID: hostID)])
        let storage = SIWCPendingRegistrationStore(read: { bad }, write: { _ in Issue.record("Unexpected write") })
        #expect(throws: SIWCFailure.invalidIdentity) { try storage.registrations() }
    }

    @Test func failedCommitPreservesTheActiveGrantAndPendingEntryUntilSuccessfulActivation() throws {
        var bytes: Data?
        let storage = SIWCPendingRegistrationStore(read: { bytes }, write: { bytes = $0 })
        let pending = SIWCPendingRegistration(clientID: freeClient, hostID: hostID)
        let other = SIWCPendingRegistration(clientID: "oaiapp_FIXTURE_OTHER", hostID: hostID)
        try storage.retain(pending, confirmed: [pro.clientID])
        try storage.retain(other, confirmed: [pro.clientID])
        let verified = SIWCCredentialRecord(clientID: freeClient, subject: "VERIFIED", email: nil,
            accessToken: "", refreshToken: nil, expiresAt: .distantPast, scopes: [], planUsageDenied: true)
        var active = pro
        var archive: [String: SIWCCredentialRecord] = [:]

        #expect(throws: SIWCRefreshFailure.busy) {
            try SIWCAccountActivation.commit(verified, replacing: active, archive: { _ in throw SIWCRefreshFailure.busy },
                publish: { active = $0 })
        }
        #expect(active == pro)
        #expect(try storage.registrations() == [pending, other])

        try SIWCAccountActivation.commit(verified, replacing: active, archive: { archive[$0.clientID] = $0 },
            publish: { active = $0 })
        try storage.complete(clientID: verified.clientID)
        #expect(active.clientID == freeClient && active.planUsageDenied == true)
        #expect(archive[pro.clientID] == pro)
        #expect(try storage.registrations() == [other])
    }
}
