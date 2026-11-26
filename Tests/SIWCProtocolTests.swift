import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct SIWCProtocolTests {
    @Test func intentFailuresExposeActionableLocalizedResources() {
        let cases: [SIWCFailure] = [.authenticationRequired, .invalidCallback, .invalidIdentity,
                                    .invalidResponse, .incompleteStream, .http(401)]
        for failure in cases {
            let error: any Error = failure
            let resource = error as? any CustomLocalizedStringResourceConvertible
            #expect(resource != nil, "App Intents must receive the specific error description, not the Swift error type.")
            if let resource {
                #expect(String(localized: resource.localizedStringResource) == failure.errorDescription)
            }
        }
    }
    @Test func pkceMatchesRFC7636Vector() {
        #expect(SIWCProtocol.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }
    @Test func callbackRequiresBoundStateAndIssuedClient() throws {
        let url = URL(string: "http://127.0.0.1:49152/auth/callback?code=ONE_TIME_TEST&state=expected&client_id=oaiapp_TEST")!
        #expect(try SIWCProtocol.callback(url, state: "expected", existingClientID: nil).clientID == "oaiapp_TEST")
        #expect(throws: (any Error).self) { try SIWCProtocol.callback(url, state: "wrong", existingClientID: nil) }
        #expect(throws: (any Error).self) { try SIWCProtocol.callback(url, state: "expected", existingClientID: "oaiapp_OTHER") }
        let duplicate = URL(string: url.absoluteString + "&state=expected")!
        #expect(throws: (any Error).self) { try SIWCProtocol.callback(duplicate, state: "expected", existingClientID: nil) }
    }
    @Test func localhostAndDynamicClientAreRejected() {
        for text in ["http://localhost:49152/auth/callback?code=TEST&state=s&client_id=oaiapp_TEST",
                     "http://127.0.0.1:49152/callback?code=TEST&state=s&client_id=oaiapp_TEST",
                     "http://127.0.0.1:49152/auth/callback?code=TEST&state=s&client_id=dynamic_agent_client"] {
            #expect(throws: (any Error).self) { try SIWCProtocol.callback(URL(string: text)!, state: "s", existingClientID: nil) }
        }
    }
    @Test func streamRequiresCompletedAndPreservesUnicode() throws {
        var stream = ResponsesStream()
        try stream.consume(json: #"{"type":"response.output_text.delta","delta":"สวัสดี🙂\n"}"#)
        #expect(throws: SIWCFailure.incompleteStream) { try stream.result() }
        try stream.consume(json: #"{"type":"response.completed"}"#)
        #expect(try stream.result() == "สวัสดี🙂\n")
    }
    @Test func failedOrIncompleteEventsNeverProduceTranslation() {
        for type in ["error", "response.failed", "response.incomplete"] {
            var stream = ResponsesStream()
            #expect(throws: SIWCFailure.incompleteStream) { try stream.consume(json: "{\"type\":\"\(type)\"}") }
        }
    }
    @Test func terminalOutputMustMatchAllVisibleDeltasAndReportsModelParameters() throws {
        var stream = ResponsesStream()
        try stream.consume(json: #"{"type":"response.reasoning_summary_text.delta","delta":"not a translation"}"#)
        try stream.consume(json: #"{"type":"response.output_text.delta","delta":" "}"#)
        #expect(!stream.hasVisibleText)
        try stream.consume(json: #"{"type":"response.output_text.delta","delta":"你好🙂"}"#)
        #expect(stream.hasVisibleText && !stream.completed)
        let complete = #"{"type":"response.completed","response":{"status":"completed","reasoning":{"effort":"none"},"text":{"verbosity":"low"},"output":[{"type":"message","status":"completed","content":[{"type":"output_text","text":" 你好🙂"}]}]}}"#
        var mismatch = stream
        #expect(throws: SIWCFailure.incompleteStream) { try mismatch.consume(json: complete.replacingOccurrences(of: "你好", with: "错误")) }
        #expect(throws: SIWCFailure.incompleteStream) { try mismatch.result() }
        try stream.consume(json: complete)
        #expect(try stream.result() == " 你好🙂")
        #expect(stream.reportedParameters == .init(reasoningEffort: "none", verbosity: "low"))
    }

    @Test func subscriptionLimitAfterTextCannotProduceTranslation() throws {
        var stream = ResponsesStream()
        try stream.consume(json: #"{"type":"response.output_text.delta","delta":"partial"}"#)
        #expect(throws: SIWCFailure.quotaExceeded) {
            try stream.consume(json: #"{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#)
        }
        #expect(throws: SIWCFailure.http(503)) {
            try stream.consume(json: #"{"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_unavailable"}}}"#)
        }
        #expect(throws: SIWCFailure.incompleteStream) { try stream.result() }
    }

    @Test func fastTranslationUsesOnlyVisibleQualifiedSlugsAndDoesNotCapOutput() throws {
        var settings = TranslationSettings()
        settings.fastMode = false
        settings.providerConfigurations[AIProviderID.chatGPT.rawValue] = .init(modelID: "gpt-6-astra")
        let profile = OfficialChatGPTTransport.RequestProfile.fast
        let visible = ["gpt-6-astra", "gpt-6.1-sol", "gpt-6-luna"]
        let short = try TranslationRequest(source: "你好", settings: settings)
        let choice = try profile.configuration(visible: visible, input: short)
        #expect(choice.model == "gpt-6-luna" && choice.parameters.reasoningEffort == "none")
        let fallback = try profile.configuration(visible: ["gpt-6-astra", "gpt-6.1-sol"], input: short)
        #expect(fallback.model == "gpt-6.1-sol" && fallback.parameters.reasoningEffort == "low")
        #expect(throws: SIWCFailure.translationModelUnavailable) { try profile.configuration(visible: ["gpt-6-astra"], input: short) }
        let source = "Mina，不是 8:30。\nhttps://example.com @public_test 🙂"
        let input = try TranslationRequest(source: source, settings: settings)
        for message in [input, try TranslationRequest(source: "https://example.com @public_test", settings: settings),
                        try TranslationRequest(source: "你好\n明天见", settings: settings)] {
            #expect(try profile.configuration(visible: visible, input: message).model == fallback.model)
            #expect(throws: SIWCFailure.translationModelUnavailable) { try profile.configuration(visible: ["gpt-6-luna"], input: message) }
        }
        let body = profile.body(for: input, model: fallback.model, parameters: fallback.parameters)
        #expect(body["stream"] as? Bool == true && body["store"] as? Bool == false)
        #expect(body["tools"] == nil && body["max_output_tokens"] == nil)
        #expect((body["text"] as? [String: String])?["verbosity"] == "low")
        let prompt = try #require((body["input"] as? [[String: String]])?.first?["content"])
        let literal = try #require(prompt.split(separator: "\n").last)
        #expect(try JSONDecoder().decode(String.self, from: Data(literal.utf8)) == source)
        #expect(prompt.count < input.prompt.count)
    }
    @Test func unsignedIdentityIsRejected() {
        let header = SIWCProtocol.base64URL(Data(#"{"alg":"none","kid":"TEST"}"#.utf8))
        let claims = SIWCProtocol.base64URL(Data(#"{"sub":"TEST","iss":"https://auth.openai.com"}"#.utf8))
        #expect(throws: (any Error).self) { try SIWCProtocol.verifyIDToken(header + "." + claims + ".AA", jwks: Data(#"{"keys":[]}"#.utf8), clientID: "oaiapp_TEST", nonce: "TEST") }
    }
    @Test func sseBlankLinesAndCRLFSeparateEvents() throws {
        for newline in ["\n", "\r\n"] {
            let events = [": heartbeat", "event: response.output_text.delta", #"data: {"type":"response.output_text.delta","delta":"สวัสดี🙂\n"}"#, "",
                          #"data: {"type":"response.output_text.delta","delta":"第二行"}"#, "",
                          #"data: {"type":"response.completed"}"#, "", "data: [DONE]", ""].joined(separator: newline) + newline
            var decoder = ResponsesSSEDecoder()
            for byte in events.utf8 { try decoder.consume(byte) }
            #expect(try decoder.result() == "สวัสดี🙂\n第二行")
        }
    }
    @Test func sseMultilineAndIncompleteOrMalformedData() throws {
        var decoder = ResponsesSSEDecoder()
        let events = "data: {\"type\":\"response.output_text.delta\",\ndata: \"delta\":\"ไทย\"}\n\ndata: {\"type\":\"response.completed\"}\n\n"
        for byte in events.utf8 { try decoder.consume(byte) }
        #expect(try decoder.result() == "ไทย")
        var incomplete = ResponsesSSEDecoder()
        for byte in "data: {\"type\":\"response.output_text.delta\",\"delta\":\"partial\"}\n\n".utf8 { try incomplete.consume(byte) }
        #expect(throws: SIWCFailure.incompleteStream) { try incomplete.result() }
        var malformed = ResponsesSSEDecoder()
        #expect(throws: SIWCFailure.invalidResponse) {
            for byte in "data: not-json\n\n".utf8 { try malformed.consume(byte) }
        }
    }
}
