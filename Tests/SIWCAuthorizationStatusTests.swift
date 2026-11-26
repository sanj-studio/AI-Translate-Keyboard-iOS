import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct SIWCAuthorizationStatusTests {
    @Test func reloadPreservesSpecificRecoveryFailureWithoutUsableAuthorization() {
        var state = SIWCAuthorizationStatus()
        let failure = state.rememberFailure(SIWCRefreshFailure.invalidClient)
        for present in [true, false, true] {
            #expect(state.reloaded(validCredentials: false, savedCredentialsPresent: present, current: "old generic status") == failure)
        }
        #expect(failure == SIWCRefreshFailure.invalidClient.errorDescription)
    }

    @Test func successfulAuthorizationClearsOldFailureAndExplicitResetKeepsDisconnectStatus() {
        var state = SIWCAuthorizationStatus()
        _ = state.rememberFailure(SIWCRefreshFailure.reauthenticationRequired)
        state.clearFailure() // Only a completed authorized recovery/sign-in clears this state.
        #expect(state.reloaded(validCredentials: true, savedCredentialsPresent: true, current: "old failure").contains("已官方授权"))
        #expect(state.failureMessage == nil)
        #expect(state.reloaded(validCredentials: false, savedCredentialsPresent: true, current: "success").contains("自动尝试续期"))
        _ = state.rememberFailure(SIWCFailure.authenticationRequired)
        state.clearFailure()
        #expect(state.reloaded(validCredentials: false, savedCredentialsPresent: false, current: "已移除本机凭据") == "已移除本机凭据")
    }

    @Test func synchronousReloadCannotHideAnUnfinishedRecoveryFailureBehindOldAccess() {
        var state = SIWCAuthorizationStatus()
        let failure = state.rememberFailure(URLError(.notConnectedToInternet))
        #expect(state.reloaded(validCredentials: true, savedCredentialsPresent: true, current: "old") == failure)
        #expect(state.failureMessage == failure)
        state.clearFailure()
        #expect(state.reloaded(validCredentials: true, savedCredentialsPresent: true, current: failure).contains("已官方授权"))
    }

    @Test func keychainLockOrInfrastructureFailureIsNotARevokedGrant() {
        let locked = SIWCKeychainAccess.failure(status: -25308) // errSecInteractionNotAllowed
        let unavailable = SIWCKeychainAccess.failure(status: -25291) // errSecNotAvailable
        #expect(SIWCAuthorizationStatus.safeFailureCategory(locked) == "storage.protected_data_unavailable")
        #expect(SIWCAuthorizationStatus.safeFailureCategory(unavailable) == "storage.keychain_unavailable.-25291")
        var state = SIWCAuthorizationStatus()
        #expect(state.rememberFailure(locked).contains("解锁"))
        #expect(!state.rememberFailure(unavailable).contains("重新连接"))
    }

    @Test func unknownErrorsCannotLeakDescriptionsOrUserInfoIntoStatusOrTrace() {
        struct UntrustedError: LocalizedError {
            var errorDescription: String? { "FAKE_SECRET_SENTINEL https://invalid.example/?token=FAKE_SECRET_SENTINEL" }
        }
        let unknown = UntrustedError()
        var state = SIWCAuthorizationStatus()
        #expect(!state.rememberFailure(unknown).contains("FAKE_SECRET_SENTINEL"))
        #expect(SIWCAuthorizationStatus.safeFailureCategory(unknown) == "unclassified_error")
        let network = URLError(.notConnectedToInternet, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://invalid.example/FAKE_SECRET_SENTINEL"])
        #expect(state.rememberFailure(network).contains("网络不可用"))
        #expect(!state.failureMessage!.contains("FAKE_SECRET_SENTINEL"))
        #expect(SIWCAuthorizationStatus.safeFailureCategory(network) == "url.transport.-1009")
    }
}
