import Foundation
@testable import TranslatorCore

private let fixtureKey = "sk-" + String(repeating: "f", count: 32)
private let fixtureInput = "PRIVATE_FIXTURE_INPUT_你好"
private let fixtureOutput = "PRIVATE_FIXTURE_OUTPUT_สวัสดี"

private enum ReplayError: Error { case assertion(String) }

private func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw ReplayError.assertion(message) }
}

private func sse(_ value: [String: Any]) throws -> Data {
    Data("data: ".utf8) + (try JSONSerialization.data(withJSONObject: value)) + Data("\r\n\r\n".utf8)
}

private struct DiagnosticWire: APIHTTPTransport {
    var mode: Mode
    enum Mode { case success, truncated, timeout, limited }
    func perform(_ request: URLRequest, trace: TranslationTrace?,
                 onHeaders: @escaping @Sendable (HTTPURLResponse) async throws -> Void,
                 onChunk: @escaping @Sendable (Data) async throws -> Void) async throws {
        guard let trace else { throw ReplayError.assertion("missing trace") }
        let anchor = trace.finish(status: .succeeded).startedAt!
        let networkStart = trace.elapsed()
        func at(_ ms: Double) -> Date { anchor.addingTimeInterval((networkStart + ms) / 1000) }
        trace.recordOpenAISystemPhases([
            .dnsStarted: at(3), .dnsEnded: at(10), .connectStarted: at(11), .tcpStarted: at(11),
            .tcpEnded: at(18), .tlsStarted: at(18), .tlsEnded: at(25), .connectEnded: at(25)
        ], protocolName: "h2")
        try await Task.sleep(for: .milliseconds(80))
        let received = mode == .timeout ? nil : at(trace.elapsed() - networkStart - 2)
        trace.recordOpenAIHTTP(.init(connectionReused: false, transactionCount: 1, dnsMilliseconds: 7,
            tlsMilliseconds: 7, requestSentToResponseMilliseconds: received.map { $0.timeIntervalSince(at(30)) * 1000 }),
            requestStarted: at(27), requestSent: at(30), responseStarted: received)
        trace.recordOpenAINetwork(.wifi, source: "system_path_snapshot")
        if mode == .timeout {
            trace.recordOpenAITransportFailure(.timedOut)
            throw APIProviderFailure.timeout
        }
        try await onHeaders(HTTPURLResponse(url: request.url!, statusCode: mode == .limited ? 429 : 200,
            httpVersion: "HTTP/2", headerFields: [
                "Content-Type": "text/event-stream",
                "x-request-id": "req_offline_replay",
                "openai-processing-ms": "25.5",
                "server-timing": "edge;dur=3;desc=\"private-header,queue;dur=999\", private-metric;dur=2"
            ])!)
        if mode == .limited { return }
        try await Task.sleep(for: .milliseconds(16))
        trace.mark(.firstResponseByte)
        let first = try sse(["type": "response.created", "response": ["model": "gpt-6-luna-fixture", "status": "in_progress"]])
        try await onChunk(first.prefix(8))
        try await Task.sleep(for: .milliseconds(12))
        try await onChunk(first.dropFirst(8))
        try await onChunk(try sse(["type": "response.output_text.delta", "delta": " "]))
        try await Task.sleep(for: .milliseconds(25))
        try await onChunk(try sse(["type": "response.output_text.delta", "delta": "PRIVATE_FIXTURE_OUTPUT_"]))
        try await Task.sleep(for: .milliseconds(14))
        try await onChunk(try sse(["type": "response.output_text.delta", "delta": "สวัสดี"]))
        if mode == .truncated { return }
        try await Task.sleep(for: .milliseconds(18))
        try await onChunk(try sse([
            "type": "response.completed", "response": [
                "status": "completed", "model": "gpt-6-luna-fixture", "service_tier": "default",
                "usage": ["input_tokens": 97, "output_tokens": 5],
                "output": [["type": "message", "status": "completed",
                    "content": [["type": "output_text", "text": " " + fixtureOutput]]]]
            ]
        ]))
    }
}

@main private struct DiagnosticsReplay {
    static func main() async throws {
        var settings = TranslationSettings()
        settings.selectedProvider = .openAI
        settings.target = .thai
        settings.providerConfigurations["openAI"] = .init(modelID: "gpt-6-luna", allowKeyboard: true)
        func run(_ mode: DiagnosticWire.Mode) async throws -> TranslationTimingRecord {
            let input = try TranslationRequest(source: fixtureInput, settings: settings)
            let trace = TranslationTrace(requestID: input.id, provider: .openAI)
            trace.setOpenAISurface(.keyboardInline)
            trace.markOpenAI(.inputSafetyChecked)
            trace.markOpenAI(.credentialRead)
            let provider = APITranslationProvider(provider: .openAI, configuration: settings.providerConfiguration,
                fastMode: true, credential: fixtureKey, trace: trace, transport: DiagnosticWire(mode: mode))
            do {
                let result = try await provider.translate(input)
                try check(mode == .success && result.text == " " + fixtureOutput, "full text mismatch")
                trace.markOpenAI(.keyboardDelivered)
                trace.markOpenAI(.replacementStarted)
                trace.markOpenAI(.replacementEnded)
                trace.mark(.translationAvailable)
                return trace.finish(status: .succeeded)
            } catch let error as APIProviderFailure {
                let expected: APIProviderFailure? = switch mode {
                case .success: nil
                case .truncated: .incompleteResponse
                case .timeout: .timeout
                case .limited: .quotaExceeded
                }
                try check(error == expected, "wrong transport failure")
                trace.recordOpenAIFailure(error)
                return trace.finish(status: .failed)
            }
        }

        let completed = try await run(.success)
        let points = completed.elapsedMilliseconds
        let ordered = ["networkStarted", "dnsStarted", "dnsEnded", "tcpStarted", "tcpEnded", "tlsEnded",
                       "httpRequestStarted", "httpRequestSent", "httpResponseStarted", "headersReceived",
                       "firstResponseByte", "firstParserChunk", "firstSSEEvent", "firstOpenAITextDelta",
                       "lastOpenAITextDelta", "openAICompletionEvent", "translationValidated",
                       "keyboardDelivered", "replacementStarted", "replacementEnded", "translationAvailable"]
        try check(ordered.allSatisfy { points[$0] != nil }, "missing checkpoint")
        for (left, right) in zip(ordered, ordered.dropFirst()) {
            try check(points[left]! <= points[right]!, "checkpoint out of sequence: \(left), \(right)")
        }
        for (start, end, minimum) in [
            ("headersReceived", "firstResponseByte", 13.0), ("firstResponseByte", "firstSSEEvent", 9.0),
            ("firstSSEEvent", "firstOpenAITextDelta", 20.0), ("firstOpenAITextDelta", "lastOpenAITextDelta", 11.0),
            ("lastOpenAITextDelta", "openAICompletionEvent", 15.0)
        ] {
            try check(points[end]! - points[start]! >= minimum, "delays merged between \(start) and \(end)")
        }
        try check(completed.openAIRequestAttempts == 1 && completed.openAIPerformance?.sseEvents == 5, "counts")
        try check(completed.openAIPerformance?.serverTiming == ["edge": 3], "header sanitization")
        try check(completed.openAIPerformance?.returnedModel == "gpt-6-luna-fixture", "returned model")
        let json = try OpenAIDiagnosticTimeline.export([completed])
        let exported = String(decoding: json, as: UTF8.self)
        for value in [fixtureKey, fixtureInput, fixtureOutput, "private-header", "private-metric", "Authorization"] {
            try check(!exported.contains(value), "private data in export")
        }
        try check(exported.contains("\"reasoningTokens\" : \"NOT_PROVIDED\""), "absent token")
        try check(exported.contains("req_offline_replay"), "request ID")
        print("PASS: controlled DNS/connection/upload, separate header, data, SSE, delta and completion clocks; redacted metadata")

        let truncated = try await run(.truncated)
        try check(truncated.openAIRequestAttempts == 1 && truncated.openAIPerformance?.failure == "incompleteResponse", "truncation")
        try check(truncated.elapsedMilliseconds["openAICompletionEvent"] == nil, "invented completion")
        try check(truncated.openAIPerformance?.returnedModel == "gpt-6-luna-fixture" &&
                  truncated.openAIPerformance?.responseStatus == "in_progress", "missing metadata from partial stream")
        let timeout = try await run(.timeout)
        try check(timeout.openAIPerformance?.failure == "timeout", "timeout code")
        try check(OpenAIDiagnosticTimeline.failureStage(timeout) == "等待 HTTP 首字节或响应头", "timeout stage")
        let limited = try await run(.limited)
        try check(limited.httpStatus == 429 && limited.openAIRequestAttempts == 1, "429 no retry")
        print("PASS: incomplete response, timeout and HTTP 429 remain distinguishable, with one API attempt")

        let artificial = TranslationTrace(requestID: UUID(), provider: .openAI, startedAt: .now() - .seconds(6))
        let anchor = artificial.finish(status: .succeeded).startedAt!
        artificial.mark(.networkStarted, at: 25)
        artificial.mark(.headersReceived, at: 5520)
        artificial.mark(.firstSSEEvent, at: 5540)
        artificial.mark(.firstOpenAITextDelta, at: 5585)
        artificial.mark(.lastOpenAITextDelta, at: 5591)
        artificial.mark(.openAICompletionEvent, at: 5600)
        let before = artificial.finish(status: .failed)
        artificial.recordOpenAIHTTP(.init(connectionReused: true, transactionCount: 1, dnsMilliseconds: nil,
            tlsMilliseconds: nil, requestSentToResponseMilliseconds: 5460),
            requestStarted: anchor.addingTimeInterval(0.03), requestSent: anchor.addingTimeInterval(0.045),
            responseStarted: anchor.addingTimeInterval(5.505))
        let after = artificial.finish(status: .succeeded)
        let dominant = OpenAIDiagnosticTimeline.longest(after)
        try check(dominant?.title == "上传完成 → 等待 HTTP 首字节" && abs((dominant?.ms ?? 0) - 5460) < 0.1,
                  "synthetic long-tail classification")
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try SharedStore(directory: path)
        defer { try? FileManager.default.removeItem(at: path) }
        try TranslationDiagnostics.save(before, store: store)
        try TranslationDiagnostics.mergeOpenAINetwork(after, store: store)
        let merged = try TranslationDiagnostics.recent(store: store)[0]
        try check(merged.status == .failed && merged.finishedMilliseconds == before.finishedMilliseconds &&
                  merged.elapsedMilliseconds["httpResponseStarted"] != nil, "late metrics changed terminal result")
        let mergedJSON = try JSONSerialization.jsonObject(with: OpenAIDiagnosticTimeline.export([merged])) as? [String: Any]
        let mergedRow = (mergedJSON?["records"] as? [[String: Any]])?.first
        let exportedPhases = mergedRow?["phasesMs"] as? [String: Any]
        try check(exportedPhases?["dnsStarted"] as? String == "N/A" && mergedRow?["connectionReused"] as? Bool == true,
                  "missing DNS")
        print("PASS: 5.6s synthetic long tail, reused connection N/A and late network metrics without affecting result timing")

        let legacy = TranslationTrace(requestID: UUID(), provider: .gemini).finish(status: .succeeded)
        for _ in 0..<36 {
            let run = TranslationTrace(requestID: UUID(), provider: .openAI)
            try TranslationDiagnostics.save(run.finish(status: .succeeded), store: store)
        }
        try TranslationDiagnostics.save(legacy, store: store)
        let recent = try TranslationDiagnostics.recent(store: store)
        try check(recent.count == 32, "bounded shared log")
        let two = try JSONSerialization.jsonObject(with: OpenAIDiagnosticTimeline.export(recent)) as? [String: Any]
        try check((two?["records"] as? [Any])?.count == 20, "bounded export")
        try TranslationDiagnostics.clearOpenAI(store: store)
        try TranslationDiagnostics.save(before, store: store)
        try TranslationDiagnostics.mergeOpenAINetwork(after, store: store)
        let cleared = try TranslationDiagnostics.recent(store: store)
        try check(cleared == [legacy], "clear isolates OpenAI and rejects late writes")
        print("PASS: old-format record compatible, App Group cap 32, export cap 20, clear safe against delayed writes")
    }
}
