import Foundation
import Security
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// Offline protocol tests only. Fixtures are never live translations or credentials.
private actor APIRequestProbe {
    private(set) var requests: [URLRequest] = []
    func record(_ request: URLRequest) { requests.append(request) }
    func count() -> Int { requests.count }
    func last() -> URLRequest? { requests.last }
}
private struct APIWireFixture: APIHTTPTransport {
    let probe: APIRequestProbe
    let status: Int
    let body: Data
    var type = "text/event-stream"
    var chunkSize = 1
    func perform(_ request: URLRequest, trace: TranslationTrace?,
                 onHeaders: @escaping @Sendable (HTTPURLResponse) async throws -> Void,
                 onChunk: @escaping @Sendable (Data) async throws -> Void) async throws {
        await probe.record(request)
        let response = HTTPURLResponse(url:request.url!, statusCode:status, httpVersion:"HTTP/1.1",
                                       headerFields:["Content-Type":type, "Location":"https://invalid.example/"])!
        try await onHeaders(response)
        var offset = 0
        while offset < body.count {
            try Task.checkCancellation()
            let end = min(body.count,offset+chunkSize)
            try await onChunk(body.subdata(in:offset..<end)); offset = end
        }
    }
}
struct APITranslationProviderTests {
    private let offlineKey = "offline-test-credential-not-a-real-key"
    private func request() throws -> TranslationRequest {
        var settings = TranslationSettings(); settings.target = .english
        return try TranslationRequest(source:"你好，明天9:30不见面好吗？🙂 https://example.com", settings:settings)
    }
    private func event(_ value: [String:Any]) throws -> Data {
        var data = Data("data: ".utf8); data.append(try JSONSerialization.data(withJSONObject:value));data.append(Data("\n\n".utf8));return data
    }
    private func gemini(_ text: String, reason: String = "STOP") throws -> Data {
        try event(["candidates":[["index":0,"content":["parts":[["text":text]]],"finishReason":reason]]])
    }
    @Test func outgoingAPIsUseOnlyOfficialHostsAndNeverPutCredentialsInURLs() throws {
        for provider in [AIProviderID.gemini,.grok,.doubao,.openAI] {
            let model = provider == .gemini ? "gemini-3.5-flash-lite" : provider == .grok ? "grok-4.7" :
                provider == .openAI ? APITranslationProvider.defaultOpenAIModelID : "doubao-seed-2-0-mini-260428"
            let api = APITranslationProvider(provider:provider, configuration:.init(modelID:model,reasoningEfforts:["low","high"]),
                                              fastMode:true, credential:offlineKey)
            let req = try api.makeRequest(request())
            #expect(req.url?.scheme == "https" && req.url?.port == nil)
            #expect(!req.url!.absoluteString.contains(offlineKey) && req.url?.user == nil && req.url?.password == nil)
            #expect(req.httpMethod == "POST" && req.timeoutInterval == 90)
            let body = try #require(JSONSerialization.jsonObject(with:req.httpBody!) as? [String:Any])
            #expect(body["tools"] == nil || (body["tools"] as? [Any])?.isEmpty == true)
            if provider == .gemini {
                #expect(req.url?.host == "generativelanguage.googleapis.com")
                #expect(req.value(forHTTPHeaderField:"x-goog-api-key") == offlineKey)
                #expect(req.value(forHTTPHeaderField:"Authorization") == nil)
                let generation = body["generationConfig"] as? [String:Any]
                #expect((generation?["thinkingConfig"] as? [String:String])?["thinkingLevel"] == "MINIMAL")
            } else {
                #expect(req.value(forHTTPHeaderField:"Authorization") == "Bearer " + offlineKey)
                #expect(body["tool_choice"] as? String == "none")
                #expect(body["stream"] as? Bool == true)
                if provider == .grok {
                    #expect(req.url?.host == "api.x.ai" && req.url?.path == "/v1/responses")
                    #expect(body["store"] as? Bool == false)
                    #expect((body["reasoning"] as? [String:String])?["effort"] == "low")
                } else if provider == .openAI {
                    #expect(req.url?.host == "api.openai.com" && req.url?.path == "/v1/responses")
                    #expect(body["store"] as? Bool == false)
                    #expect((body["reasoning"] as? [String:String])?["effort"] == "none")
                } else {
                    #expect(req.url?.host == "ark.cn-beijing.volces.com")
                    #expect((body["thinking"] as? [String:String])?["type"] == "disabled")
                }
            }
        }
        for bad in ["models/other", "x?key=bad", "x%2Fother", "x\nHeader", "", "https://invalid.example"] {
            #expect(throws: APIProviderFailure.modelUnavailable) {
                try APITranslationProvider(provider:.gemini, configuration:.init(modelID:bad),fastMode:true,credential:offlineKey).makeRequest(request())
            }
        }
    }
    @Test func keychainQueryNamespacesPreventPrivateSharedWildcardCollision() {
        // SecItem queries without an explicit access group can search all accessible groups.
        // Distinct service namespaces are therefore required even on main-App reads/deletes.
        for provider in [AIProviderID.gemini,.grok,.doubao,.openAI] {
            let privateQuery=APIProviderCredentials.query(provider,shared:false)
            let keyboardQuery=APIProviderCredentials.query(provider,shared:true)
            #expect(privateQuery[kSecAttrService] as? String != keyboardQuery[kSecAttrService] as? String)
            #expect((privateQuery[kSecAttrService] as? String)?.hasSuffix(".private") == true)
            #expect((keyboardQuery[kSecAttrService] as? String)?.hasSuffix(".keyboard") == true)
            #expect(privateQuery[kSecAttrAccessGroup] as? String == APIProviderCredentials.privateAccessGroup)
            #expect(keyboardQuery[kSecAttrAccessGroup] as? String == APIProviderCredentials.sharedAccessGroup)
            #expect(privateQuery[kSecAttrAccount] as? String == provider.rawValue)
            #expect(keyboardQuery[kSecAttrAccount] as? String == provider.rawValue)
            #expect(privateQuery[kSecAttrSynchronizable] as? Bool == false)
            #expect(keyboardQuery[kSecAttrSynchronizable] as? Bool == false)
            #expect(privateQuery[kSecValueData] == nil && keyboardQuery[kSecValueData] == nil)
        }
    }
    @Test func revokedKeyboardGrantCannotRegainOldRequestIdentityWhenReenabled() {
        // Pure policy only: no SecItem calls, real user keys, model or iPhone claim.
        let privateID=UUID(uuidString:"11111111-1111-1111-1111-111111111111")!
        let firstGrantID=UUID(uuidString:"22222222-2222-2222-2222-222222222222")!
        let reopenedGrantID=UUID(uuidString:"33333333-3333-3333-3333-333333333333")!
        let rotatedGrantID=UUID(uuidString:"44444444-4444-4444-4444-444444444444")!
        let privateUnchanged=APIProviderCredentialEpoch.next(existingID:privateID,credentialMatches:true,newID:{ reopenedGrantID })
        #expect(privateUnchanged == privateID)
        let firstGrant=APIProviderCredentialEpoch.next(existingID:nil,credentialMatches:false,newID:{ firstGrantID })
        #expect(firstGrant == firstGrantID && firstGrant != privateID)
        let catalogRefresh=APIProviderCredentialEpoch.next(existingID:firstGrant,credentialMatches:true,newID:{ reopenedGrantID })
        #expect(catalogRefresh == firstGrant) // Same key, mirror still exists.
        let reopened=APIProviderCredentialEpoch.next(existingID:nil,credentialMatches:true,newID:{ reopenedGrantID })
        #expect(reopened != firstGrant && reopened != privateID) // Revoked mirror was deleted.
        #expect(privateUnchanged == privateID) // Keyboard permission never rotates the private credential.
        let rotated=APIProviderCredentialEpoch.next(existingID:reopened,credentialMatches:false,newID:{ rotatedGrantID })
        #expect(rotated != reopened && rotated != firstGrant) // Key A→B is fenced too.
    }
    @Test func unknownModelsReceiveNoGuessedReasoningParameter() throws {
        for (provider,model) in [(AIProviderID.gemini,"gemini-future"),(.grok,"grok-future")] {
            let req = try APITranslationProvider(provider:provider,configuration:.init(modelID:model),fastMode:true,credential:offlineKey).makeRequest(request())
            let body = try #require(JSONSerialization.jsonObject(with:req.httpBody!) as? [String:Any])
            #expect(body["reasoning"] == nil)
            #expect((body["generationConfig"] as? [String:Any])?["thinkingConfig"] == nil)
        }
    }
    @Test func geminiUTF8StreamsMapOneRequestAndRecordFirstTextOnlyAfterRealText() async throws {
        let probe = APIRequestProbe(), input = try request()
        let trace = TranslationTrace(requestID:input.id,provider:.gemini)
        let wire = APIWireFixture(probe:probe,status:200,body:try gemini("Hello, shall we not meet tomorrow at 9:30? 🙂 https://example.com"))
        let result = try await APITranslationProvider(provider:.gemini,configuration:.init(modelID:"gemini-3.5-flash-lite"),
            fastMode:true,credential:offlineKey,trace:trace,transport:wire).translate(input)
        #expect(result.requestID == input.id)
        #expect(result.text.contains("9:30") && result.text.contains("🙂"))
        #expect(await probe.count() == 1)
        let timing = trace.finish(status:.succeeded)
        #expect(timing.firstTextMilliseconds != nil && timing.responseMilliseconds != nil)
        #expect(timing.elapsedMilliseconds["parsed"] != nil)
    }
    @Test func HTTPFailuresAreSafeAndNeverFallbackOrRetry() async throws {
        for (code,expected) in [(401,APIProviderFailure.invalidCredential),(403,.permissionDenied),(402,.quotaExceeded),(429,.quotaExceeded),(404,.modelUnavailable),(302,.http(302))] {
            let probe=APIRequestProbe(), input=try request(), trace=TranslationTrace(requestID:UUID(),provider:.gemini)
            let wire=APIWireFixture(probe:probe,status:code,body:Data("do not expose error body or secret".utf8))
            await #expect(throws:expected) {
                try await APITranslationProvider(provider:.gemini,configuration:.init(modelID:"gemini-3.5-flash-lite"),fastMode:true,credential:offlineKey,trace:trace,transport:wire).translate(input)
            }
            #expect(await probe.count() == 1)
            #expect(trace.finish(status:.failed).firstTextMilliseconds == nil)
            #expect(expected.errorDescription?.contains("secret") == false)
        }
    }
    @Test func boundedErrorCodeClassificationDoesNotLeakBodiesOrMislabelArkQuota() async throws {
        for (code,remoteCode,expected) in [(403,"QuotaExceeded.FreeTier",APIProviderFailure.quotaExceeded),(400,"API_KEY_INVALID",.invalidCredential)] {
            let probe=APIRequestProbe(), bytes=try JSONSerialization.data(withJSONObject:["error":["code":remoteCode,"message":"PRIVATE_ERROR_MUST_NOT_APPEAR"]])
            let wire=APIWireFixture(probe:probe,status:code,body:bytes,type:"application/json")
            await #expect(throws:expected) {
                try await APITranslationProvider(provider:.doubao,configuration:.init(modelID:"doubao-seed-2-0-mini-260428"),fastMode:true,credential:offlineKey,transport:wire).translate(request())
            }
            #expect(expected.errorDescription?.contains("PRIVATE_ERROR") == false)
            #expect(await probe.count() == 1)
        }
        var decoder=APIProviderSSEDecoder(provider:.doubao)
        #expect(throws:APIProviderFailure.quotaExceeded) {
            try decoder.append(event(["error":["code":"InsufficientBalance","message":"PRIVATE_ERROR_MUST_NOT_APPEAR"]]))
        }
    }
    @Test func refusalEmptyTruncatedAndToolEventsAreNeverAccepted() async throws {
        let fixtures: [(Data,APIProviderFailure?)] = [
            (try gemini("partial",reason:"MAX_TOKENS"),.incompleteResponse),
            (try gemini("blocked",reason:"SAFETY"),.refused),
            (try event(["candidates":[["content":["parts":[["functionCall":["name":"search"]]]],"finishReason":"STOP"]]]),.refused),
            (try event(["candidates":[["content":["parts":[["text":"unfinished"]]]]]]),.incompleteResponse)
        ]
        for (body,failure) in fixtures {
            var decoder=APIProviderSSEDecoder(provider:.gemini)
            #expect(throws:failure!) {try decoder.append(body);_ = try decoder.result()}
        }
        var empty=APIProviderSSEDecoder(provider:.gemini)
        try empty.append(gemini(" \n"))
        #expect(throws:TranslationFailure.emptyOutput) {try empty.result()}
        let oversized=Data(repeating:UInt8(ascii:"x"),count:2_000_001)
        var bounded=APIProviderSSEDecoder(provider:.gemini)
        #expect(throws:APIProviderFailure.malformedResponse) {try bounded.append(oversized)}
    }
    @Test func responsesRequireCompletedMatchingFinalOutputAndIgnoreThoughts() throws {
        var bytes=try event(["type":"response.reasoning_summary_text.delta","delta":"private thoughts"])
        bytes.append(try event(["type":"response.output_text.delta","delta":"Hello 🙂"]))
        let output:[[String:Any]]=[["type":"reasoning"],["type":"message","status":"completed","content":[["type":"output_text","text":"Hello 🙂"]]]]
        bytes.append(try event(["type":"response.completed","response":["status":"completed","output":output]]))
        var decoder=APIProviderSSEDecoder(provider:.grok)
        for byte in bytes {try decoder.append(Data([byte]))}
        #expect(try decoder.result() == "Hello 🙂")
        var mismatch=APIProviderSSEDecoder(provider:.grok)
        try mismatch.append(event(["type":"response.output_text.delta","delta":"wrong"]))
        #expect(throws:APIProviderFailure.incompleteResponse) {
            try mismatch.append(event(["type":"response.completed","response":["status":"completed","output":output]]))
        }
    }
    @Test func arkRequiresStopAndDoneDoesNotReturnReasoningOrTools() throws {
        var body=try event(["choices":[["index":0,"delta":["reasoning_content":"ignored thoughts"],"finish_reason":NSNull()]]])
        body.append(try event(["choices":[["index":0,"delta":["content":"你好"],"finish_reason":"stop"]]]))
        var missingDone=APIProviderSSEDecoder(provider:.doubao)
        try missingDone.append(body)
        #expect(throws:APIProviderFailure.incompleteResponse) {try missingDone.result()}
        body.append(Data("data: [DONE]\n\n".utf8))
        var complete=APIProviderSSEDecoder(provider:.doubao);try complete.append(body)
        #expect(try complete.result() == "你好")
        var tool=APIProviderSSEDecoder(provider:.doubao)
        #expect(throws:APIProviderFailure.refused) {
            try tool.append(event(["choices":[["delta":["tool_calls":[["id":"public-test"]]],"finish_reason":"tool_calls"]]]))
        }
    }
    @Test func catalogsAndArkTokenizationVerificationAreNotFakeTranslation() async throws {
        let models:[String:Any] = ["models":[["name":"models/gemini-3.5-flash-lite","supportedGenerationMethods":["generateContent"]],
            ["name":"models/image-model","supportedGenerationMethods":["generateContent"]],
            ["name":"models/embedding","supportedGenerationMethods":["embedContent"]]]]
        let probe=APIRequestProbe()
        let wire=APIWireFixture(probe:probe,status:200,body:try JSONSerialization.data(withJSONObject:models),type:"application/json")
        let catalog=try await APITranslationProvider.verifyConnection(provider:.gemini,credential:offlineKey,transport:wire)
        #expect(catalog.map(\.id) == ["gemini-3.5-flash-lite"])
        #expect(await probe.count() == 1)
        let arkProbe=APIRequestProbe()
        let tokenization:[String:Any] = ["object":"list","data":[["object":"tokenization","index":0,"total_tokens":4]]]
        let arkWire=APIWireFixture(probe:arkProbe,status:200,body:try JSONSerialization.data(withJSONObject:tokenization),type:"application/json")
        _ = try await APITranslationProvider.verifyConnection(provider:.doubao,credential:offlineKey,transport:arkWire)
        #expect(await arkProbe.count() == 1)
        let actual=try #require(await arkProbe.last())
        #expect(actual.url?.path == "/api/v3/tokenization")
        let payload=try #require(JSONSerialization.jsonObject(with:actual.httpBody!) as? [String:Any])
        #expect(payload["text"] as? String == "公开连接测试")
        #expect(payload["messages"] == nil && payload["stream"] == nil)
    }
    @Test func cancellationAndCredentialInjectionFailWithoutRequests() async throws {
        for secret in ["", "Bearer abcdefghi", "header\nkey", "https://example.com/key", "密钥"] {
            #expect(throws:(any Error).self) {try APITranslationProvider.validateCredential(secret)}
        }
        let probe=APIRequestProbe()
        let wire=APIWireFixture(probe:probe,status:200,body:try gemini("not used"))
        let task=Task {
            try Task.checkCancellation()
            return try await APITranslationProvider(provider:.gemini,configuration:.init(modelID:"gemini-3.5-flash-lite"),fastMode:true,credential:offlineKey,transport:wire).translate(request())
        }
        task.cancel()
        await #expect(throws:CancellationError.self) {try await task.value}
        #expect(await probe.count() == 0)
    }
}
