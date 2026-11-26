import Foundation
import Security
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

@MainActor private final class RefreshMemoryStore {
    var record: SIWCCredentialRecord?
    init(_ record: SIWCCredentialRecord) { self.record = record }
}
@MainActor private final class RefreshGate {
    var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async { entered = true; await withCheckedContinuation { continuation = $0 } }
    func waitUntilEntered() async { while !entered { await Task.yield() } }
    func release() { continuation?.resume(); continuation = nil }
}
@MainActor private final class RefreshEpochHarness {
    var coordinator: SIWCRefreshCoordinator?
    var sharedAccessMarker: String?
}

/// All credentials and identity data below are explicit fixtures in memory. These tests never access Keychain/network.
@MainActor struct SIWCRefreshTests {
    private let now = Date(timeIntervalSince1970: 10_000)
    private func original() -> SIWCCredentialRecord {
        SIWCCredentialRecord(clientID: "oaiapp_TEST_ONLY", subject: "TEST_SUBJECT", email: nil,
            accessToken: "EXPIRED_ACCESS_FIXTURE", refreshToken: "OLD_REFRESH_FIXTURE", expiresAt: now.addingTimeInterval(-10),
            scopes: ["offline_access", SIWCRefreshProtocol.sharingScope])
    }
    private func rotation(scopes: [String]? = nil) -> SIWCPendingRefresh {
        SIWCPendingRefresh(accessToken: "NEW_ACCESS_FIXTURE", refreshToken: "NEW_REFRESH_FIXTURE",
            expiresAt: now.addingTimeInterval(3600), scopes: scopes ?? original().scopes,
            earliestRefreshAt: nil, idToken: "SIGNED_ID_FIXTURE_ONLY", receivedAt: now)
    }
    @Test func independentOwnersRereadLatestRotationAfterTakingTheFileLease() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var old = original()
        old.grantID = UUID()
        let store = RefreshMemoryStore(old)
        let gate = RefreshGate()
        var posts = 0
        let app = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { saved in
            posts += 1
            #expect(saved.refreshToken == old.refreshToken)
            await gate.wait()
            return rotation()
        }, verify: { _, _, _ in nil }, now: { now }, acquireLease: {
            try await SIWCSessionLease.acquire(in: directory)
        })
        let keyboard = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { _ in
            posts += 1
            return rotation()
        }, verify: { _, _, _ in nil }, now: { now }, acquireLease: {
            try await SIWCSessionLease.acquire(in: directory)
        })
        let first = Task { try await app.credentials() }
        await gate.waitUntilEntered()
        #expect(try SIWCSessionLease.tryAcquire(in: directory) == nil)
        let second = Task { try await keyboard.credentials() }
        await Task.yield()
        gate.release()
        let a = try await first.value
        let b = try await second.value
        #expect(posts == 1)
        #expect(a == b)
        #expect(b.refreshToken == rotation().refreshToken)
        #expect(b.grantID == old.grantID)
    }

    @Test func restartAfterFailedVerificationUsesPersistedReplacementAndStorageRecovers() async throws {
        let old = original()
        let store = RefreshMemoryStore(old)
        var posts = 0
        let first = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { _ in
            posts += 1
            return rotation()
        }, verify: { _, _, _ in throw URLError(.notConnectedToInternet) }, now: { now })
        await #expect(throws: URLError.self) { try await first.credentials() }
        #expect(store.record?.pendingRefresh?.refreshToken == rotation().refreshToken)
        var keychainLocked = true
        let relaunched = SIWCRefreshCoordinator(read: {
            if keychainLocked { throw SIWCKeychainAccess.failure(status: errSecInteractionNotAllowed) }
            return store.record
        }, write: { store.record = $0 }, refresh: { _ in
            posts += 1
            return rotation()
        }, verify: { _, _, _ in nil }, now: { now })
        await #expect(throws: SIWCRefreshFailure.protectedDataUnavailable) { try await relaunched.credentials() }
        #expect(store.record?.pendingRefresh?.refreshToken == rotation().refreshToken)
        keychainLocked = false
        #expect(try await relaunched.credentials().refreshToken == rotation().refreshToken)
        #expect(posts == 1)
        #expect(store.record?.pendingRefresh == nil)
        #expect(try await first.credentials().refreshToken == rotation().refreshToken)
        #expect(posts == 1)
    }

    @Test func expiredNetworkFailureRetainsGrantAndPreExpiryFailureCanUseCurrentAccess() async throws {
        for remaining in [-10.0, 45.0] {
            let old = SIWCCredentialRecord(clientID: original().clientID, subject: original().subject, email: nil,
                accessToken: original().accessToken, refreshToken: original().refreshToken,
                expiresAt: now.addingTimeInterval(remaining), scopes: original().scopes)
            let store = RefreshMemoryStore(old)
            var posts = 0
            let owner = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { _ in
                posts += 1
                if posts == 1 { throw URLError(.notConnectedToInternet) }
                return rotation()
            }, verify: { _, _, _ in nil }, now: { now })
            if remaining < 0 { await #expect(throws: URLError.self) { try await owner.credentials() } }
            else { #expect(try await owner.credentials() == old) }
            #expect(store.record == old)
            #expect(try await owner.credentials().refreshToken == rotation().refreshToken)
            #expect(posts == 2)
        }
    }

    @Test func missingOrShortLivedAccessDoesNotDiscardRenewableAuthorization() async throws {
        let old = original()
        let store = RefreshMemoryStore(SIWCCredentialRecord(clientID: old.clientID, subject: old.subject, email: nil,
            accessToken: "", refreshToken: old.refreshToken, expiresAt: now.addingTimeInterval(3600), scopes: old.scopes))
        var posts = 0
        let owner = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { saved in
            posts += 1
            if posts == 1 {
                return SIWCPendingRefresh(accessToken: "SHORT_ACCESS_FIXTURE", refreshToken: "SHORT_REFRESH_FIXTURE",
                    expiresAt: now.addingTimeInterval(15), scopes: old.scopes, earliestRefreshAt: nil, idToken: nil, receivedAt: now)
            }
            #expect(saved.refreshToken == "SHORT_REFRESH_FIXTURE")
            return rotation()
        }, verify: { _, _, _ in nil }, now: { now })
        await #expect(throws: SIWCRefreshFailure.temporarilyUnavailable) { try await owner.credentials() }
        #expect(store.record?.refreshToken == "SHORT_REFRESH_FIXTURE")
        #expect(try await owner.credentials().refreshToken == rotation().refreshToken)
        #expect(posts == 2)
    }

    @Test func quotaResponsesStayDistinctFromInvalidGrants() throws {
        let ordinary = Data(#"{"error":{"code":"rate_limit_exceeded"}}"#.utf8)
        #expect(SIWCRefreshProtocol.endpointFailure(data: ordinary, status: 429) == .quotaExceeded)
        #expect(SIWCFailure.http(429).errorDescription?.contains("额度") == true)
        #expect(SIWCFailure.http(429).errorDescription?.contains("重新连接") == false)
        var stream = ResponsesSSEDecoder()
        let event = "data: " + #"{"type":"response.failed","response":{"error":{"code":"insufficient_quota"}}}"# + "\n\n"
        #expect(throws: SIWCFailure.quotaExceeded) {
            for byte in event.utf8 { try stream.consume(byte) }
        }
    }

    @Test func invalidStoredRecordRequiresReconnectWithoutNetworkOrMutation() async throws {
        let invalid = SIWCCredentialRecord(clientID: original().clientID, subject: original().subject, email: nil,
            accessToken: "", refreshToken: nil, expiresAt: .distantPast, scopes: [])
        let store = RefreshMemoryStore(invalid); var requests = 0; var writes = 0
        let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { writes += 1; store.record = $0 },
            refresh: { _ in requests += 1; return rotation() }, verify: { _, _, _ in nil }, now: { now })
        await #expect(throws: SIWCRefreshFailure.reauthenticationRequired) { try await coordinator.credentials() }
        #expect(store.record == invalid); #expect(requests == 0); #expect(writes == 0)
    }
    @Test func malformedNonterminalRefreshResponseDoesNotPermanentlyEraseTheGrant() async throws {
        let old = original(); let store = RefreshMemoryStore(old); var requests = 0
        let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { _ in
            requests += 1
            if requests == 1 { throw SIWCFailure.invalidResponse }
            return rotation()
        }, verify: { _, _, _ in nil }, now: { now })
        await #expect(throws: SIWCFailure.invalidResponse) { try await coordinator.credentials() }
        #expect(store.record == old)
        #expect(try await coordinator.credentials().accessToken == "NEW_ACCESS_FIXTURE")
        #expect(requests == 2)
    }
    @Test func receivedRotationSurvivesAProtectedCheckpointWriteFailureInThisProcess() async throws {
        let store = RefreshMemoryStore(original()); let expected = rotation()
        var requests = 0; var writes = 0; var checks = 0
        let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { record in
            writes += 1
            if writes == 1 { throw SIWCRefreshFailure.temporarilyUnavailable }
            store.record = record
        }, refresh: { _ in requests += 1; return expected }, verify: { pending, _, _ in
            checks += 1
            #expect(store.record?.pendingRefresh == pending) // Must persist before identity verification.
            return nil
        }, now: { now })
        await #expect(throws: SIWCRefreshFailure.temporarilyUnavailable) { try await coordinator.credentials() }
        #expect(checks == 0)
        let recovered = try await coordinator.credentials()
        #expect(recovered.refreshToken == expected.refreshToken)
        #expect(requests == 1); #expect(checks == 1)
        #expect(store.record?.pendingRefresh == nil)
    }
    @Test func unpersistedCheckpointCannotSurviveDisconnectOrReplaceANewerConnection() async throws {
        for newConnection in [false, true] {
            let store = RefreshMemoryStore(original()); var requests = 0; var failWrite = true
            let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { record in
                if failWrite { throw SIWCRefreshFailure.temporarilyUnavailable }
                store.record = record
            }, refresh: { _ in requests += 1; return rotation() }, verify: { _, _, _ in nil }, now: { now })
            await #expect(throws: SIWCRefreshFailure.temporarilyUnavailable) { try await coordinator.credentials() }
            failWrite = false
            if newConnection {
                let epoch = coordinator.beginConnectionChange()
                let newer = SIWCCredentialRecord(clientID: original().clientID, subject: original().subject, email: nil,
                    accessToken: "NEW_LOGIN_ACCESS_FIXTURE", refreshToken: "NEW_LOGIN_REFRESH_FIXTURE",
                    expiresAt: now.addingTimeInterval(3600), scopes: original().scopes)
                store.record = newer; coordinator.finishConnectionChange(epoch)
                #expect(try await coordinator.credentials() == newer)
            } else {
                coordinator.invalidate(); store.record = nil
                await #expect(throws: SIWCFailure.authenticationRequired) { try await coordinator.credentials() }
                #expect(store.record == nil)
            }
            #expect(requests == 1)
        }
    }
    @Test func transientVerificationResponseKeepsTheReceivedCheckpointAndBlocksInference() async throws {
        let store = RefreshMemoryStore(original()); var requests = 0; var verifications = 0
        let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { _ in
            requests += 1; return rotation()
        }, verify: { _, _, _ in
            verifications += 1
            if verifications == 1 { throw SIWCFailure.invalidResponse }
            return nil
        }, now: { now })
        await #expect(throws: SIWCFailure.invalidResponse) { try await coordinator.credentials() }
        #expect(store.record?.pendingRefresh != nil)
        let verified = try await coordinator.credentials()
        #expect(requests == 1); #expect(verifications == 2)
        #expect(verified.pendingRefresh == nil)
    }
    @Test func transportInterruptionsPreserveTheGrantUntilTheNextExplicitRecovery() async throws {
        for code in [URLError.Code.notConnectedToInternet, .networkConnectionLost, .timedOut] {
            let old = original(); let store = RefreshMemoryStore(old); var requests = 0
            let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { _ in
                requests += 1
                if requests == 1 { throw URLError(code) }
                return rotation()
            }, verify: { _, _, _ in nil }, now: { now })
            await #expect(throws: URLError.self) { try await coordinator.credentials() }
            #expect(store.record == old); #expect(requests == 1)
            #expect(try await coordinator.credentials().refreshToken == "NEW_REFRESH_FIXTURE")
            #expect(requests == 2)
        }
    }
    @Test func concurrentClientsConsumeRotatingGrantOnlyOnce() async throws {
        let store = RefreshMemoryStore(original()); let gate = RefreshGate(); var calls = 0
        let expected = rotation()
        let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { _ in
            calls += 1; await gate.wait(); return expected
        }, verify: { _, _, _ in nil }, now: { now })
        let first = Task { try await coordinator.credentials() }
        await gate.waitUntilEntered()
        let second = Task { try await coordinator.credentials() }
        await Task.yield(); gate.release()
        let a = try await first.value; let b = try await second.value
        #expect(calls == 1); #expect(a == b)
        #expect(store.record?.refreshToken == "NEW_REFRESH_FIXTURE")
        #expect(store.record?.pendingRefresh == nil)
    }
    @Test func keyServiceFailureRecoversCheckpointWithoutReusingOldGrant() async throws {
        let store = RefreshMemoryStore(original()); var calls = 0; var checks = 0
        let expected = rotation()
        let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { _ in
            calls += 1; return expected
        }, verify: { pending, client, subject in
            checks += 1
            #expect(pending.receivedAt == now); #expect(client == "oaiapp_TEST_ONLY"); #expect(subject == "TEST_SUBJECT")
            if checks == 1 { throw SIWCRefreshFailure.temporarilyUnavailable }; return nil
        }, now: { now })
        await #expect(throws: SIWCRefreshFailure.temporarilyUnavailable) { try await coordinator.credentials() }
        #expect(store.record?.pendingRefresh?.refreshToken == "NEW_REFRESH_FIXTURE")
        #expect(store.record?.accessToken == "EXPIRED_ACCESS_FIXTURE")
        let recovered = try await coordinator.credentials()
        #expect(calls == 1); #expect(checks == 2)
        #expect(recovered.pendingRefresh == nil); #expect(recovered.refreshToken == "NEW_REFRESH_FIXTURE")
    }
    @Test func cancellingTranslationStillPersistsTheSoleReplacementToken() async throws {
        let store = RefreshMemoryStore(original()); let gate = RefreshGate(); let expected = rotation()
        let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { _ in
            await gate.wait(); return expected
        }, verify: { _, _, _ in nil }, now: { now })
        let request = Task { try await coordinator.credentials() }
        await gate.waitUntilEntered(); request.cancel(); gate.release()
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(store.record?.pendingRefresh == nil)
        #expect(store.record?.refreshToken == "NEW_REFRESH_FIXTURE")
        #expect(try await coordinator.credentials().accessToken == "NEW_ACCESS_FIXTURE")
    }
    @Test func disconnectOrNewSignInPreventsLateRefreshFromResurrectingCredentials() async throws {
        for beginSignIn in [false, true] {
            let store = RefreshMemoryStore(original()); let gate = RefreshGate(); let expected = rotation()
            let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { _ in
                await gate.wait(); return expected
            }, verify: { _, _, _ in nil }, now: { now })
            let oldEpoch = coordinator.authorizationEpoch
            let request = Task { try await coordinator.credentials() }
            await gate.waitUntilEntered()
            if beginSignIn { _ = coordinator.beginConnectionChange() }
            else { coordinator.invalidate() }
            store.record = nil; gate.release()
            await #expect(throws: CancellationError.self) { try await request.value }
            #expect(store.record == nil)
            #expect(throws: CancellationError.self) { try coordinator.assertAuthorization(epoch: oldEpoch) }
        }
    }
    @Test func lateTerminalFailureCannotRevokeANewerGrantOrItsSharedSession() async throws {
        let store = RefreshMemoryStore(original()); let gate = RefreshGate(); let harness = RefreshEpochHarness()
        let newer = SIWCCredentialRecord(clientID: original().clientID, subject: original().subject, email: nil,
            accessToken: "NEWLY_AUTHORIZED_ACCESS_FIXTURE", refreshToken: "NEWLY_AUTHORIZED_REFRESH_FIXTURE",
            expiresAt: now.addingTimeInterval(3600), scopes: original().scopes)
        let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { record in
            store.record = record
            if record.refreshToken == nil {
                // Deterministically install the new grant after the old terminal-failure check but before
                // that failed task's waiter resumes, the exact epoch boundary under regression.
                let owner = try #require(harness.coordinator)
                let newEpoch = owner.beginConnectionChange()
                store.record = newer
                harness.sharedAccessMarker = "NEW_ACCESS_ONLY_SESSION_FIXTURE"
                owner.finishConnectionChange(newEpoch)
            }
        }, refresh: { _ in
            await gate.wait()
            throw SIWCRefreshFailure.reauthenticationRequired
        }, verify: { _, _, _ in nil }, now: { now })
        harness.coordinator = coordinator
        let request = Task {
            do { return try await coordinator.credentials() }
            catch {
                // Simulate the consumer's terminal-error cleanup; a stale waiter must receive cancellation.
                if error as? SIWCRefreshFailure == .reauthenticationRequired { harness.sharedAccessMarker = nil }
                throw error
            }
        }
        await gate.waitUntilEntered(); gate.release()
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(store.record == newer)
        #expect(harness.sharedAccessMarker == "NEW_ACCESS_ONLY_SESSION_FIXTURE")
        #expect(try await coordinator.credentials() == newer)
    }
    @Test func temporaryFailuresPreserveTokensWhileTerminalRefreshRequiresReauthorization() async throws {
        for failure in [SIWCRefreshFailure.temporarilyUnavailable, .http(401), .http(503), .reauthenticationRequired] {
            let old = original(); let store = RefreshMemoryStore(old)
            let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 },
                refresh: { _ in throw failure }, verify: { _, _, _ in nil }, now: { now })
            await #expect(throws: failure) { try await coordinator.credentials() }
            if failure == .reauthenticationRequired {
                #expect(store.record?.refreshToken == nil); #expect(store.record?.accessToken == "")
                #expect(store.record?.clientID == old.clientID); #expect(store.record?.subject == old.subject)
            } else { #expect(store.record == old) }
        }
    }
    @Test func earliestRefreshAndReducedScopesNeverAuthorizePrematureOrUnconsentedInference() async throws {
        var old = original(); old.earliestRefreshAt = now.addingTimeInterval(60)
        let store = RefreshMemoryStore(old); var calls = 0; let downgraded = rotation(scopes: ["openid"])
        let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 },
            refresh: { _ in calls += 1; return downgraded }, verify: { _, _, _ in nil }, now: { now })
        await #expect(throws: SIWCRefreshFailure.temporarilyUnavailable) { try await coordinator.credentials() }
        #expect(calls == 0); store.record?.earliestRefreshAt = nil
        await #expect(throws: SIWCRefreshFailure.reauthenticationRequired) { try await coordinator.credentials() }
        #expect(calls == 1); #expect(store.record?.refreshToken == "NEW_REFRESH_FIXTURE")
        await #expect(throws: SIWCRefreshFailure.reauthenticationRequired) { try await coordinator.credentials() }
        #expect(calls == 1)
    }
    @Test func refreshProtocolRequiresRotationAndPreservesOmittedScope() throws {
        let data = Data(#"{"access_token":"NEW_ACCESS_FIXTURE","refresh_token":"NEW_REFRESH_FIXTURE","token_type":"Bearer","expires_in":3600,"earliest_refresh_at":10100}"#.utf8)
        let next = try SIWCRefreshProtocol.rotation(data: data, previous: original(), receivedAt: now)
        #expect(next.scopes == original().scopes); #expect(next.idToken == nil)
        #expect(next.earliestRefreshAt == Date(timeIntervalSince1970: 10100))
        let missingRotation = Data(#"{"access_token":"NEW_ACCESS_FIXTURE","token_type":"Bearer","expires_in":3600}"#.utf8)
        #expect(throws: SIWCFailure.invalidResponse) { try SIWCRefreshProtocol.rotation(data: missingRotation, previous: original(), receivedAt: now) }
        #expect(SIWCRefreshProtocol.endpointFailure(data: Data(#"{"error":"invalid_grant"}"#.utf8), status: 400) == .reauthenticationRequired)
        #expect(SIWCRefreshProtocol.endpointFailure(data: Data(#"{"error":{"code":"refresh_token_reused"}}"#.utf8), status: 401) == .reauthenticationRequired)
        #expect(SIWCRefreshProtocol.endpointFailure(data: Data(), status: 401) == .http(401))
    }
    private func signedIdentity(subject: String = "TEST_SUBJECT") throws -> (token: String, jwks: Data) {
        let key = try #require(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil))
        let publicKey = try #require(SecKeyCopyPublicKey(key))
        let der = try #require(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data
        var offset = 0
        func item(_ tag: UInt8) throws -> Data {
            #expect(der[offset] == tag); offset += 1
            var count = Int(der[offset]); offset += 1
            if count & 0x80 != 0 {
                let bytes = count & 0x7f; count = 0
                for _ in 0..<bytes { count = count * 256 + Int(der[offset]); offset += 1 }
            }
            let value = der.subdata(in: offset..<offset + count)
            if tag != 0x30 { offset += count }
            return value
        }
        _ = try item(0x30)
        var n = try item(0x02); while n.count > 1 && n.first == 0 { n.removeFirst() }
        let e = try item(0x02)
        let jwks = try JSONSerialization.data(withJSONObject: ["keys": [["kid": "TEST_ONLY", "kty": "RSA", "alg": "RS256",
            "n": SIWCProtocol.base64URL(n), "e": SIWCProtocol.base64URL(e)]]])
        let header = SIWCProtocol.base64URL(Data(#"{"alg":"RS256","kid":"TEST_ONLY"}"#.utf8))
        let claims = SIWCProtocol.base64URL(try JSONSerialization.data(withJSONObject: ["iss": SIWCProtocol.issuer,
            "aud": "oaiapp_TEST_ONLY", "sub": subject, "exp": now.addingTimeInterval(3600).timeIntervalSince1970,
            "iat": now.timeIntervalSince1970]))
        let input = header + "." + claims
        let signature = try #require(SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(input.utf8) as CFData, nil)) as Data
        return (input + "." + SIWCProtocol.base64URL(signature), jwks)
    }
    @Test func refreshedIdentityRequiresSignedSameAccountButNoOldAuthorizationNonce() throws {
        let (token, jwks) = try signedIdentity()
        #expect(try SIWCProtocol.verifyRefreshedIDToken(token, jwks: jwks, clientID: "oaiapp_TEST_ONLY", subject: "TEST_SUBJECT", receivedAt: now).subject == "TEST_SUBJECT")
        #expect(throws: SIWCFailure.invalidIdentity) { try SIWCProtocol.verifyRefreshedIDToken(token, jwks: jwks, clientID: "oaiapp_TEST_ONLY", subject: "OTHER_TEST_SUBJECT", receivedAt: now) }
        #expect(throws: SIWCFailure.invalidIdentity) { try SIWCProtocol.verifyIDToken(token, jwks: jwks, clientID: "oaiapp_TEST_ONLY", nonce: "REQUIRED_LOGIN_NONCE", now: now) }
    }
    @Test func missingOrUnavailableSigningKeysPreserveRotationAndRetrySameCheckpoint() async throws {
        let identity = try signedIdentity()
        var stale = try #require(JSONSerialization.jsonObject(with: identity.jwks) as? [String: Any])
        var staleKeys = try #require(stale["keys"] as? [[String: Any]])
        staleKeys[0]["kid"] = "OTHER_TEST_KEY"; stale["keys"] = staleKeys
        let unavailableSets = [Data(#"{"keys":[]}"#.utf8), try JSONSerialization.data(withJSONObject: stale),
            Data(#"{"keys":"TEMPORARILY_INVALID_PROVIDER_FORMAT"}"#.utf8),
            Data(#"{"keys":[{"kid":"TEST_ONLY","kty":"RSA","n":"INVALID*","e":"AQAB"}]}"#.utf8)]
        for firstKeys in unavailableSets {
            let store = RefreshMemoryStore(original()); var requests = 0; var checks = 0; var keys = firstKeys
            let replacement = SIWCPendingRefresh(accessToken: "NEW_ACCESS_FIXTURE", refreshToken: "NEW_REFRESH_FIXTURE",
                expiresAt: now.addingTimeInterval(3600), scopes: original().scopes,
                earliestRefreshAt: nil, idToken: identity.token, receivedAt: now)
            let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 }, refresh: { _ in
                requests += 1; return replacement
            }, verify: { pending, client, subject in
                checks += 1
                return try SIWCProtocol.verifyRefreshedIDToken(try #require(pending.idToken), jwks: keys,
                    clientID: client, subject: subject, receivedAt: pending.receivedAt).email
            }, now: { now })
            await #expect(throws: SIWCRefreshFailure.temporarilyUnavailable) { try await coordinator.credentials() }
            #expect(store.record?.pendingRefresh == replacement)
            #expect(store.record?.accessToken == "EXPIRED_ACCESS_FIXTURE")
            keys = identity.jwks
            let recovered = try await coordinator.credentials()
            #expect(requests == 1); #expect(checks == 2)
            #expect(recovered.pendingRefresh == nil); #expect(recovered.refreshToken == replacement.refreshToken)
        }
    }
    @Test func availableKeyWithBadSignatureOrChangedAccountRejectsAndClearsRotation() async throws {
        let identity = try signedIdentity()
        let parts = identity.token.split(separator: ".").map(String.init)
        var badSignature = try SIWCProtocol.decode(parts[2]); badSignature[0] ^= 1
        let tampered = parts[0] + "." + parts[1] + "." + SIWCProtocol.base64URL(badSignature)
        let wrongAccount = try signedIdentity(subject: "OTHER_SIGNED_TEST_SUBJECT")
        for candidate in [(tampered, identity.jwks), (wrongAccount.token, wrongAccount.jwks)] {
            let store = RefreshMemoryStore(original())
            let replacement = SIWCPendingRefresh(accessToken: "UNVERIFIED_ACCESS_FIXTURE", refreshToken: "UNVERIFIED_REFRESH_FIXTURE",
                expiresAt: now.addingTimeInterval(3600), scopes: original().scopes,
                earliestRefreshAt: nil, idToken: candidate.0, receivedAt: now)
            let coordinator = SIWCRefreshCoordinator(read: { store.record }, write: { store.record = $0 },
                refresh: { _ in replacement }, verify: { pending, client, subject in
                    try SIWCProtocol.verifyRefreshedIDToken(try #require(pending.idToken), jwks: candidate.1,
                        clientID: client, subject: subject, receivedAt: pending.receivedAt).email
                }, now: { now })
            await #expect(throws: SIWCFailure.invalidIdentity) { try await coordinator.credentials() }
            #expect(store.record?.pendingRefresh == nil)
            #expect(store.record?.refreshToken == nil); #expect(store.record?.accessToken == "")
            #expect(store.record?.clientID == original().clientID); #expect(store.record?.subject == original().subject)
        }
    }
}
