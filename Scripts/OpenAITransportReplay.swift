import Foundation
@testable import TranslatorCore

private actor RequestCounter {
    var value = 0
    var drained = false
    func increment() { value += 1 }
    func reachedEnd() { drained = true }
}

private struct OpenAIWire: APIHTTPTransport {
    let frames: [Data]
    let chunkSize: Int
    let counter: RequestCounter
    var pauseAfterFirstEvent = false

    func perform(_ request: URLRequest, trace: TranslationTrace?,
                 onHeaders: @escaping @Sendable (HTTPURLResponse) async throws -> Void,
                 onChunk: @escaping @Sendable (Data) async throws -> Void) async throws {
        await counter.increment()
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/2",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        try await onHeaders(response)
        for (index, frame) in frames.enumerated() {
            var offset = 0
            while offset < frame.count {
                let end = min(frame.count, offset + chunkSize)
                try Task.checkCancellation()
                try await onChunk(frame.subdata(in: offset..<end))
                offset = end
            }
            if pauseAfterFirstEvent && index == 0 { try await Task.sleep(for: .milliseconds(10)) }
        }
        await counter.reachedEnd()
    }
}

@main private struct OpenAITransportReplay {
    static func event(_ body: [String: Any]) throws -> Data {
        Data("data: ".utf8) + (try JSONSerialization.data(withJSONObject: body)) + Data("\r\n\r\n".utf8)
    }

    static func main() async throws {
        var settings = TranslationSettings()
        settings.selectedProvider = .openAI
        settings.target = .thai
        settings.providerConfigurations["openAI"] = .init(modelID: "gpt-6-luna", allowKeyboard: true)
        let request = try TranslationRequest(source: "你好 😊", settings: settings)
        let text = " สวัสดี 🇹🇭 👩🏽‍💻"
        let complete = try event([
            "type": "response.completed",
            "response": ["status": "completed", "error": NSNull(), "incomplete_details": NSNull(),
                         "service_tier": "default",
                         "usage": ["input_tokens": 321, "output_tokens": 19,
                                   "input_tokens_details": ["cached_tokens": 0],
                                   "output_tokens_details": ["reasoning_tokens": 0]],
                         "output": [["type": "message", "status": "completed",
                                     "content": [["type": "output_text", "text": text]]]]]
        ])
        let frames = try [
            event(["type": "response.created"]),
            event(["type": "response.output_text.delta", "delta": " "]),
            event(["type": "response.output_text.delta", "delta": "สวัสดี 🇹🇭 "]),
            event(["type": "response.output_text.delta", "delta": "👩🏽‍💻"]),
            complete
        ]
        for size in [1, 2, 3, 11, 1024] {
            let counter = RequestCounter()
            let trace = TranslationTrace(requestID: request.id, provider: .openAI)
            let provider = APITranslationProvider(
                provider: .openAI, configuration: settings.providerConfiguration, fastMode: true,
                credential: "offline-fixture-not-a-real-key", trace: trace,
                transport: OpenAIWire(frames: frames, chunkSize: size, counter: counter, pauseAfterFirstEvent: true)
            )
            let outgoing = try provider.makeRequest(request)
            let body = try JSONSerialization.jsonObject(with: outgoing.httpBody!) as! [String: Any]
            precondition(body["model"] as? String == "gpt-6-luna")
            precondition(body["stream"] as? Bool == true && body["store"] as? Bool == false)
            precondition((body["reasoning"] as? [String: String])?["effort"] == "none")
            precondition(body["service_tier"] as? String == "default")
            precondition(body["max_output_tokens"] as? Int == 16384)
            let result = try await provider.translate(request)
            precondition(result.text == text)
            let calls = await counter.value
            precondition(calls == 1)
            let waitedForTransportEnd = await counter.drained
            precondition(!waitedForTransportEnd)
            let timing = trace.finish(status: .succeeded)
            let phases = timing.elapsedMilliseconds
            precondition(phases["headersReceived"]! <= phases["firstSSEEvent"]!)
            precondition(phases["firstSSEEvent"]! < phases["firstText"]!)
            precondition(phases["firstOpenAITextDelta"] == phases["firstText"])
            precondition(phases["firstText"]! <= phases["openAICompletionEvent"]!)
            precondition(phases["openAICompletionEvent"]! <= phases["responseCompleted"]!)
            precondition(timing.openAIResponse == .init(serviceTier: "default", inputTokens: 321,
                                                         cachedInputTokens: 0, outputTokens: 19, reasoningTokens: 0))
            precondition(timing.httpStatus == 200)
        }
        print("OpenAI SSE split UTF-8, flags/compound Emoji, exact completed text and single request PASS (5 chunk sizes)")
        print("HTTP headers / first SSE event / first meaningful text / verified completion before stream EOF PASS")

        let completionTrace = TranslationTrace(requestID: request.id, provider: .openAI)
        let completionOnly = APITranslationProvider(provider: .openAI, configuration: settings.providerConfiguration,
            fastMode: true, credential: "offline-fixture-not-a-real-key", trace: completionTrace,
            transport: OpenAIWire(frames: [complete], chunkSize: 3, counter: RequestCounter()))
        _ = try await completionOnly.translate(request)
        let completionTiming = completionTrace.finish(status: .succeeded)
        precondition(completionTiming.elapsedMilliseconds["firstOpenAITextDelta"] == nil)
        precondition(completionTiming.elapsedMilliseconds["openAICompletionEvent"] != nil)
        print("Completion-only text is never reported as a streamed delta PASS")

        var truncated = APIProviderSSEDecoder(provider: .openAI)
        try truncated.append(event(["type": "response.output_text.delta", "delta": "partial"]))
        do {
            _ = try truncated.result()
            preconditionFailure("Accepted a stream without response.completed")
        } catch APIProviderFailure.incompleteResponse {}
        var mismatched = APIProviderSSEDecoder(provider: .openAI)
        try mismatched.append(event(["type": "response.output_text.delta", "delta": "different"]))
        do {
            try mismatched.append(complete)
            preconditionFailure("Accepted mismatched final output")
        } catch APIProviderFailure.incompleteResponse {}
        print("Missing completion and mismatched final output rejected PASS")

        let counter = RequestCounter()
        let cancelTrace = TranslationTrace(requestID: request.id, provider: .openAI)
        let task = Task {
            try await APITranslationProvider(
                provider: .openAI, configuration: settings.providerConfiguration, fastMode: true,
                credential: "offline-fixture-not-a-real-key", trace: cancelTrace,
                transport: OpenAIWire(frames: frames, chunkSize: 3, counter: counter, pauseAfterFirstEvent: true)
            ).translate(request)
        }
        while await counter.value == 0 { await Task.yield() }
        task.cancel()
        do {
            _ = try await task.value
            preconditionFailure("Cancelled request produced a usable result")
        } catch is CancellationError {}
        let calls = await counter.value
        precondition(calls == 1)
        print("Cancellation preserves no usable result and performs no retry PASS")

        let now = Date()
        let metric = TranslationTrace(requestID: UUID(), provider: .openAI)
        metric.recordOpenAIHTTP(.init(connectionReused: true, transactionCount: 1,
                                     requestSentToResponseMilliseconds: 7000),
                               requestStarted: now, requestSent: now.addingTimeInterval(0.01),
                               responseStarted: now.addingTimeInterval(7.01))
        let record = metric.finish(status: .succeeded)
        let roundTrip = try JSONDecoder().decode(TranslationTimingRecord.self, from: JSONEncoder().encode(record))
        precondition(roundTrip.openAIHTTP?.connectionReused == true)
        precondition(roundTrip.openAIHTTP?.transactionCount == 1)
        precondition(roundTrip.openAIHTTP?.dnsMilliseconds == nil)
        let legacy = TranslationTrace(requestID: UUID(), provider: .openAI).finish(status: .succeeded)
        precondition(legacy.openAIHTTP == nil)
        print("Optional network metrics and unknown fields round-trip PASS")
        print("Offline replay only; no API request, Keychain read, XCTest, Runner or simulator used")
    }
}
