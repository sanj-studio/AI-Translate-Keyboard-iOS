#if !SWIFT_PACKAGE
import Foundation
import Testing
@testable import AIChatTranslator

@Suite(.serialized) struct V061AutomaticAcceptanceTests {
    /// Explicitly gated physical verification; default suites never spend model quota.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AICT_V061_AUTH"] == "existing-grant-only")) func gatedExistingOfficialRecoveryWithoutInferenceV061() async throws {
        guard ProcessInfo.processInfo.environment["AICT_V061_AUTH"] == "existing-grant-only" else {
            return
        }
        let client = NativeChatGPTClient()
        await client.restoreConnectionIfNeeded()
        let passed = client.connected && client.status.hasPrefix("已官方授权")
        let record: [String: Any] = ["scope": "Existing official grant recovery on physical iPhone; no inference", "passed": passed,
                                      "status": client.status, "modelInvoked": false]
        try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]).write(
            to: FileManager.default.temporaryDirectory.appendingPathComponent("v061-automatic-auth.json"), options: .atomic)
        #expect(passed)
    }
}
#endif
