#if !SWIFT_PACKAGE && !targetEnvironment(simulator)
import Foundation
import UIKit
import Testing
@testable import AIChatTranslator

/// Explicit read-only physical diagnostics. No keyboard registration, input,
/// credential read, model request, proxy write or UI acceptance assertion.
@MainActor struct V072DeviceEnvironmentProbeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AICT_V072_ENVIRONMENT"] == "public-modes-and-foreground-no-input"))
    func currentPublicInputModesAndOwnForegroundState() throws {
        guard ProcessInfo.processInfo.environment["AICT_V072_ENVIRONMENT"] == "public-modes-and-foreground-no-input" else { return }
        let app = UIApplication.shared
        let data: [String: Any] = [
            "scope": "Read-only own App foreground and public input-mode language metadata; not keyboard UI acceptance",
            "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "unknown",
            "appBuild": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "unknown",
            "applicationState": app.applicationState.rawValue,
            "applicationStateMeaning": "0 active, 1 inactive, 2 background",
            "sceneActivationStates": app.connectedScenes.map { $0.activationState.rawValue },
            "protectedDataAvailable": app.isProtectedDataAvailable,
            "activeInputModeLanguages": UITextInputMode.activeInputModes.map { $0.primaryLanguage ?? "UNSPECIFIED" },
            "extensionFullAccess": "NOT_READABLE_FROM_MAIN_APP",
            "registeredKeyboardBundleIDs": "NOT_EXPOSED_BY_THIS_PUBLIC_API",
            "modelRequests": 0, "privateTextRead": false, "inputInserted": false,
            "observedAt": ISO8601DateFormatter().string(from: Date())
        ]
        try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys]).write(to:
            FileManager.default.temporaryDirectory.appendingPathComponent("v072-device-environment.public.json"), options: .atomic)
    }
}
#endif
