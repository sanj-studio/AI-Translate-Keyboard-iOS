#if !SWIFT_PACKAGE && !targetEnvironment(simulator)
import Foundation
import Testing
@testable import AIChatTranslator

@Suite(.serialized) struct V071CatalogProbeTests {
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["AICT_V071_PROBE"] == "existing-catalog-no-inference"))
    func currentOfficialCatalogWithoutInference() async throws {
        guard ProcessInfo.processInfo.environment["AICT_V071_PROBE"] == "existing-catalog-no-inference" else { return }
        let client = NativeChatGPTClient()
        await client.restoreConnectionIfNeeded()
        await client.checkModelCatalog()
        let ready = client.connected && client.modelCatalogStatus.hasPrefix("PASS")
        let record: [String: Any] = ["scope":"Current physical hosted official catalog; no inference or keyboard UI", "authorizationReady":client.connected,
            "authorizationStatus":client.status,"catalogStatus":client.modelCatalogStatus,"modelRequests":0,"credentialsExported":false]
        try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted,.sortedKeys]).write(to:
            FileManager.default.temporaryDirectory.appendingPathComponent("v071-catalog-public.json"),options:.atomic)
        #expect(ready)
    }
}
#endif
