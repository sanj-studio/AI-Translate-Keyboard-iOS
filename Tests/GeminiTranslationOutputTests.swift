import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

@MainActor struct GeminiTranslationOutputTests {
    @Test func exactOutputIsReturnedFromOneCall() async throws {
        let input = "สวัสดี"
        var settings = TranslationSettings().receiveSettings
        settings.selectedProvider = .gemini
        let request = try TranslationRequest(source: input, settings: settings)
        var calls = 0
        let expected = " \nThai\n\n" + input + "  "
        let output = try await GeminiTranslationOutput.translate(request) { prompt in
            calls += 1
            #expect(prompt.contains("Simplified Chinese"))
            return .init(text: expected, modelVersion: nil, totalTokenCount: nil)
        }
        #expect(calls == 1)
        #expect(output.text.utf8.elementsEqual(expected.utf8))
    }
}
