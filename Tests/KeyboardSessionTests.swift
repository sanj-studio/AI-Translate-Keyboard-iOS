import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct KeyboardSessionTests {
    @Test func oldSettingsDoNotEnableCredentialSharing() throws {
        let bytes = Data(#"{"tone":"natural","source":{"code":"zh-Hans","name":"中文"},"target":{"code":"th","name":"泰语"}}"#.utf8)
        let old = try JSONDecoder().decode(TranslationSettings.self, from: bytes)
        #expect(!old.keyboardDirectTranslation)
        #expect(old.source == .chinese && old.target == .thai)
    }
    @Test func accessSessionExpiresBeforeNetworkUseAndContainsNoRefreshIdentity() throws {
        let now = Date()
        let expired = ChatGPTUsageSession(accessToken: "PUBLIC_TEST_MARKER", expiresAt: now)
        #expect(throws: SIWCRefreshFailure.temporarilyUnavailable) { try expired.validate(now: now) }
        let missing = ChatGPTUsageSession(accessToken: "", expiresAt: now.addingTimeInterval(120))
        #expect(throws: SIWCFailure.authenticationRequired) { try missing.validate(now: now) }
        let valid = ChatGPTUsageSession(accessToken: "PUBLIC_TEST_MARKER", expiresAt: now.addingTimeInterval(120))
        try valid.validate(now: now)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as? [String: Any])
        #expect(object["refreshToken"] == nil && object["idToken"] == nil && object["email"] == nil && object["subject"] == nil)
    }
}
