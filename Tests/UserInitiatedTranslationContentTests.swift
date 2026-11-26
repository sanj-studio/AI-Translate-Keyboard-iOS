import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// Shared synthetic fixtures for user-initiated translation content regressions.
/// No value is a live credential or personal identifier.
enum UserInitiatedTranslationFixtures {
    static let globeESIM = """
    To convert your Globe physical SIM to eSIM, open the GlobeOne app and follow the on-screen instructions. When prompted, enter the OTP sent to your number. Via QR Code, scan the QR code sent to your registered email address and continue with eSIM activation.
    """

    static let credentialShapedSources = [
        globeESIM,
        "OTP sent to your number",
        "验证码：123456",
        "123456",
        "OTP: 123456",
        "PIN: 1234",
        "password: public_fixture_only",
        "mật khẩu: public_fixture_only",
        "xai-" + String(repeating: "offline", count: 5),
        "Bearer " + String(repeating: "fixture", count: 5),
        "https://example.com/?access_token=public_fixture_only",
        "-----" + "BEGIN PRIVATE KEY-----\nPUBLIC_FIXTURE_ONLY\n-----END PRIVATE KEY-----",
        "4111 1111 1111 1111",
        "Passport number: P1234567",
        "Phone +63 917 123 4567, account 000123456",
        "Via QR Code, scan the QR code sent to your registered email address.",
        "The code review starts tomorrow at 9:30."
    ]
}

/// Offline input-boundary contracts. No provider or paid API is contacted.
struct UserInitiatedTranslationContentTests {
    private let sources = UserInitiatedTranslationFixtures.credentialShapedSources

    @Test func requestsForAllCurrentEnginesPreserveCredentialShapedInputExactly() throws {
        for provider: AIProviderID in [.gemini, .appleLocal, .openAI] {
            var settings = TranslationSettings()
            settings.selectedProvider = provider
            if provider == .openAI {
                settings.providerConfigurations[provider.rawValue] = .init(
                    modelID: APITranslationProvider.defaultOpenAIModelID,
                    allowKeyboard: true
                )
            }

            for source in sources {
                let send = try TranslationRequest(source: source, settings: settings)
                let receive = try TranslationRequest(source: source, settings: settings.receiveSettings, sourceIsOCR: false)
                #expect(send.source == source)
                #expect(receive.source == source)
                #expect(send.settings.selectedProvider == provider)
                #expect(receive.settings.selectedProvider == provider)
            }
        }
    }

    @Test func keyboardSendPreparationPreservesCredentialShapedInputExactly() throws {
        let point = KeyboardInsertionPoint(
            snapshot: .init(documentID: UUID(), before: "", selected: nil, after: ""),
            hasText: false
        )
        for source in sources {
            let draft = KeyboardDraftBuffer(committedText: source)
            let translation = try KeyboardDraftTranslation(draft: draft, settings: .init(), point: point)
            #expect(translation.request.source == source)
            #expect(draft.committedText == source)
        }
    }
}
