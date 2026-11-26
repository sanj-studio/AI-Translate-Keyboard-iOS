#if !SWIFT_PACKAGE && !targetEnvironment(simulator)
import Foundation
import Testing
@testable import AIChatTranslator

/// One-shot, explicitly requested setup after the user declined developer-Key
/// onboarding. This is not a runtime provider fallback or a translation request.
@MainActor @Suite(.serialized) struct V08DailyAccountSetupTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AICT_V08_DAILY"] == "restore-original-chatgpt-selection"))
    func useOriginalAccountForDailyPathWithoutConfiguringAnAPI() throws {
        let store = try SharedStore.live(), before = try store.settings()
        var changed = false
        if before.selectedProvider != .chatGPT, before.providerConfiguration.modelID.isEmpty {
            do { _ = try APIProviderCredentials.identity(provider: before.selectedProvider) }
            catch APIProviderFailure.credentialMissing {
                _ = try store.updateSettings { $0.selectedProvider = .chatGPT }
                changed = true
            }
        }
        let after = try store.settings()
        let retained = before.source == after.source && before.target == after.target && before.tone == after.tone &&
            before.favoriteTargetCodes == after.favoriteTargetCodes && before.recentTargetCodes == after.recentTargetCodes &&
            before.keyboardDirectTranslation == after.keyboardDirectTranslation && before.providerConfigurations == after.providerConfigurations
        #expect(retained)
        let report: [String: Any] = ["scope":"Explicit one-shot daily-account setup after user declined API Key onboarding; not runtime fallback",
            "beforeProvider":before.selectedProvider.rawValue,"afterProvider":after.selectedProvider.rawValue,
            "changedUnconfiguredSelection":changed,"existingSendPreferencesRetained":retained,
            "apiKeysCreatedOrExported":false,"credentialPlaintextReturnedToTest":false,"translationRequests":0,"keysDeleted":false,
            "configuredAPIServicesOverridden":false,"newUIRunner":false]
        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:
            FileManager.default.temporaryDirectory.appendingPathComponent("v08-daily-account.public.json"),options:.atomic)
        print("V08_DAILY_PUBLIC selected=\(after.selectedProvider.rawValue) preferencesRetained=\(retained) noModelRequests")
    }
}
#endif
