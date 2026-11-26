import Foundation

/// An issued registration with no verified identity and no reusable OAuth secrets.
struct SIWCPendingRegistration: Codable, Equatable {
    let clientID: String
    let hostID: String

    fileprivate var isValid: Bool {
        !clientID.isEmpty && clientID != "dynamic_agent_client" && clientID.count <= 200
            && clientID.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
            && !hostID.isEmpty
    }
}

/// The app binds this store to one private, device-only Keychain item.
struct SIWCPendingRegistrationStore {
    let read: () throws -> Data?
    let write: (Data) throws -> Void

    func registrations(excluding confirmed: Set<String> = []) throws -> [SIWCPendingRegistration] {
        guard let bytes = try read() else { return [] }
        let pending = try JSONDecoder().decode([SIWCPendingRegistration].self, from: bytes)
        guard pending.allSatisfy(\.isValid) else { throw SIWCFailure.invalidIdentity }
        return pending.filter { !confirmed.contains($0.clientID) }
    }

    /// Called only with an issued ID from a validated new-registration callback, before exchanging the code.
    func retain(_ registration: SIWCPendingRegistration, confirmed: Set<String>) throws {
        var pending = try registrations()
        guard registration.isValid, !confirmed.contains(registration.clientID),
              !pending.contains(where: { $0.clientID == registration.clientID }) else {
            throw SIWCFailure.invalidIdentity
        }
        pending.append(registration)
        try write(JSONEncoder().encode(pending))
    }

    /// A failed exchange leaves this store untouched. Remove only the registration just activated.
    func complete(clientID: String) throws {
        let pending = try registrations()
        let remaining = pending.filter { $0.clientID != clientID }
        guard pending.count != remaining.count else { return }
        try write(JSONEncoder().encode(remaining))
    }
}

/// A browser attempt is pinned to a selected registration or explicitly requests a new one.
struct SIWCAccountRegistration {
    let clientID: String?
    let subject: String?
    let idTokenHint: String?
    let loginHint: String?
    let pendingHostID: String?

    init(saved: SIWCCredentialRecord?) {
        clientID = saved?.clientID
        subject = saved?.subject
        idTokenHint = saved?.idToken
        loginHint = saved?.email
        pendingHostID = nil
    }

    init(pending: SIWCPendingRegistration) {
        clientID = pending.clientID
        subject = nil
        idTokenHint = nil
        loginHint = nil
        pendingHostID = pending.hostID
    }

    var isNew: Bool { clientID == nil }
    var needsIsolatedBrowser: Bool { subject == nil }
    var containsPrivateHints: Bool { idTokenHint != nil || loginHint != nil }

    func authorizationURL(redirect: String, hostID: String, state: String, nonce: String, challenge: String) -> URL? {
        var components = URLComponents(string: SIWCProtocol.issuer + "/api/accounts/authorize")
        var fields = ["client_id": clientID ?? "dynamic_agent_client", "response_type": "code",
            "redirect_uri": redirect, "scope": SIWCProtocol.scopes, "resource": SIWCProtocol.resource,
            "state": state, "nonce": nonce, "code_challenge_method": "S256", "code_challenge": challenge,
            "ext_agent_host_id": hostID]
        if isNew { fields["agent_name_hint"] = "AI Chat Translator" }
        else {
            fields["id_token_hint"] = idTokenHint
            fields["login_hint"] = loginHint
        }
        components?.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components?.url
    }

    func validate(issuedClientID: String, verifiedSubject: String, savedClientIDs: Set<String>) throws {
        if let clientID, issuedClientID != clientID { throw SIWCFailure.invalidIdentity }
        if let subject {
            guard verifiedSubject == subject else { throw SIWCFailure.invalidIdentity }
        } else {
            guard !savedClientIDs.contains(issuedClientID) else { throw SIWCFailure.invalidIdentity }
        }
    }
}

enum SIWCAccountActivation {
    /// Archive the outgoing grant under its own registration before replacing the active slot.
    /// The caller serializes this operation with OAuth refresh and other account changes.
    static func commit(_ incoming: SIWCCredentialRecord, replacing outgoing: SIWCCredentialRecord?,
                       archive: (SIWCCredentialRecord) throws -> Void,
                       publish: (SIWCCredentialRecord) throws -> Void) throws {
        if let outgoing {
            if outgoing.clientID == incoming.clientID {
                guard outgoing.subject == incoming.subject else { throw SIWCFailure.invalidIdentity }
            } else { try archive(outgoing) }
        }
        var next = incoming
        next.grantID = UUID()
        try archive(next)
        try publish(next)
    }
}
