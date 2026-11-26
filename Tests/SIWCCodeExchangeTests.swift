import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct SIWCCodeExchangeTests {
    private let redirect = "http://127.0.0.1:4090/auth/callback"
    private let verifier = "fixture-verifier-abcdefghijklmnopqrstuvwxyz0123456789"
    private let state = "STATE_FIXTURE"

    private func authorizationURL(saved: SIWCCredentialRecord? = nil) throws -> URL {
        try #require(SIWCAccountRegistration(saved: saved).authorizationURL(redirect: redirect,
            hostID: "urn:uuid:FIXTURE", state: state, nonce: "NONCE", challenge: SIWCProtocol.challenge(verifier)))
    }

    @Test func newRegistrationUsesIssuedIDAndFormEncodesExactlyOnce() throws {
        let url = try authorizationURL()
        var exchange = try SIWCCodeExchange(authorizationURL: url, verifier: verifier)
        let callback = try #require(URL(string: redirect + "?state=" + state
            + "&client_id=oaiapp_TEST_FIXTURE&code=test%2B%25%26%3D%20%2F%E4%B8%AD~"))
        let result = try exchange.takeSubmission(callbackURL: callback)
        #expect(result.clientID == "oaiapp_TEST_FIXTURE")
        #expect(result.clientIDSource == .issuedByCallback)
        #expect(result.request.url?.absoluteString == "https://auth.openai.com/api/accounts/oauth/token")
        #expect(result.request.httpMethod == "POST")
        #expect(result.request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        let body = try #require(result.request.httpBody)
        #expect(String(decoding: body, as: UTF8.self) ==
            "grant_type=authorization_code&client_id=oaiapp_TEST_FIXTURE&code=test%2B%25%26%3D+%2F%E4%B8%AD%7E"
            + "&code_verifier=" + verifier
            + "&redirect_uri=http%3A%2F%2F127.0.0.1%3A4090%2Fauth%2Fcallback&resource=https%3A%2F%2Fapi.openai.com%2Fv1")
        #expect(throws: SIWCFailure.invalidCallback) {
            try exchange.takeSubmission(callbackURL: callback)
        }
    }

    @Test func fragmentedHTTPLineCannotSubmitAPartialAuthorizationCode() throws {
        var line = SIWCLoopbackRequestLine()
        let prefix = "GET /auth/callback?state=" + state + "&client_id=oaiapp_TEST_FIXTURE&code=PREFIX"
        #expect(try line.append(Data(prefix.utf8), isComplete: false) == nil)
        #expect(try line.append(Data("%2".utf8), isComplete: false) == nil)
        #expect(try line.append(Data("BTAIL HTTP/1.1\r".utf8), isComplete: false) == nil)
        let assembled = try line.append(Data("\nHost: 127.0.0.1\r\n\r\n".utf8), isComplete: false)
        let target = try #require(assembled)
        let callback = try #require(URL(string: "http://127.0.0.1:4090" + target))
        var exchange = try SIWCCodeExchange(authorizationURL: authorizationURL(), verifier: verifier)
        let result = try exchange.takeSubmission(callbackURL: callback)
        let body = try #require(result.request.httpBody)
        #expect(String(decoding: body, as: UTF8.self).contains("&code=PREFIX%2BTAIL&"))
    }

    @Test func rejectsTruncatedOrOversizedHTTPLineAndInvalidRequestTargets() throws {
        for text in ["GET /auth/callback?code=PART", "POST /auth/callback HTTP/1.1\r\n",
                     "GET //example.invalid/auth/callback HTTP/1.1\r\n",
                     "GET /auth/callback\r\n"] {
            var line = SIWCLoopbackRequestLine()
            #expect(throws: SIWCFailure.invalidCallback) {
                try line.append(Data(text.utf8), isComplete: true)
            }
        }
        var line = SIWCLoopbackRequestLine()
        let overlong = Data(repeating: 65, count: line.remainingCapacity)
        #expect(throws: SIWCFailure.invalidCallback) { try line.append(overlong, isComplete: false) }
    }

    @Test func rejectsPKCEOrCallbackMismatchAndNeverSubmitsPlaceholder() throws {
        let url = try authorizationURL()
        #expect(throws: SIWCFailure.invalidCallback) {
            try SIWCCodeExchange(authorizationURL: url, verifier: "different-verifier")
        }
        var exchange = try SIWCCodeExchange(authorizationURL: url, verifier: verifier)
        for suffix in ["&client_id=dynamic_agent_client", "", "&state=OTHER", "&client_id=oaiapp_A#fragment"] {
            let callback = try #require(URL(string: redirect + "?state=" + state + "&code=TEST" + suffix))
            #expect(throws: SIWCFailure.invalidCallback) {
                try exchange.takeSubmission(callbackURL: callback)
            }
        }
        let wrongPort = try #require(URL(string: redirect.replacingOccurrences(of: "4090", with: "4091")
            + "?state=" + state + "&code=TEST&client_id=oaiapp_A"))
        #expect(throws: SIWCFailure.invalidCallback) {
            try exchange.takeSubmission(callbackURL: wrongPort)
        }
        #expect(!exchange.submitted)
    }

    @Test func returningRegistrationMayUseItsPinnedIDWhenCallbackOmitsID() throws {
        let saved = SIWCCredentialRecord(clientID: "oaiapp_TEST_RETURNING", subject: "FIXTURE", email: nil,
            accessToken: "", refreshToken: nil, expiresAt: .distantPast, scopes: [])
        var exchange = try SIWCCodeExchange(authorizationURL: authorizationURL(saved: saved), verifier: verifier)
        let wrongID = try #require(URL(string: redirect + "?state=" + state + "&code=TEST&client_id=oaiapp_OTHER"))
        #expect(throws: SIWCFailure.invalidCallback) { try exchange.takeSubmission(callbackURL: wrongID) }
        let callback = try #require(URL(string: redirect + "?state=" + state + "&code=TEST"))
        let result = try exchange.takeSubmission(callbackURL: callback)
        #expect(result.clientID == "oaiapp_TEST_RETURNING")
        #expect(result.clientIDSource == .savedRegistration)
    }

    @Test func diagnosticsClassifiesErrorWithoutReturningProviderTextOrSensitiveHeaders() throws {
        let url = try #require(URL(string: "https://auth.openai.com/api/accounts/oauth/token"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: [
            "X-Request-ID": "req_0123456789abcdef0123456789abcdef",
            "Authorization": "Bearer FAKE_SECRET"
        ]))
        let error = Data(#"{"error":"invalid_grant","error_description":"PKCE verifier FAKE_SECRET for test@example.invalid did not match","access_token":"FAKE_SECRET"}"#.utf8)
        let safe = SIWCExchangeDiagnostic(data: error, response: response)
        #expect(safe.oauthError == "invalid_grant")
        #expect(safe.redactedDescription == "pkce_mentioned")
        #expect(safe.requestID == "req_0123456789abcdef0123456789abcdef")

        let unsafeResponse = try #require(HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil,
            headerFields: ["X-Request-ID": "test@example.invalid"]))
        let unknown = SIWCExchangeDiagnostic(data: Data(#"{"error":{"code":"FAKE_SECRET","message":"test@example.invalid FAKE_SECRET"}}"#.utf8),
            response: unsafeResponse)
        #expect(unknown.oauthError == "unrecognized_oauth_error")
        #expect(unknown.redactedDescription == "description_redacted")
        #expect(unknown.requestID == nil)

        let success = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let tokenResponse = SIWCExchangeDiagnostic(data: error, response: success)
        #expect(tokenResponse.oauthError == nil && tokenResponse.redactedDescription == nil)
    }
}
