import Foundation
@testable import TranslatorCore

private actor RequestCount {
    var value = 0
    func hit() { value += 1 }
}

private struct JSONWire: APIHTTPTransport {
    let body: Data
    let chunkSize: Int
    let requests: RequestCount

    func perform(_ request: URLRequest, trace: TranslationTrace?,
                 onHeaders: @escaping @Sendable (HTTPURLResponse) async throws -> Void,
                 onChunk: @escaping @Sendable (Data) async throws -> Void) async throws {
        await requests.hit()
        precondition(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        try await onHeaders(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/2",
                                           headerFields: ["Content-Type": "application/json"])!)
        for offset in stride(from: 0, to: body.count, by: chunkSize) {
            try Task.checkCancellation()
            try await onChunk(body.subdata(in: offset..<min(offset + chunkSize, body.count)))
        }
    }
}

@main private struct OpenAITransportReplay {
    static func main() async throws {
        var settings = TranslationSettings()
        settings.selectedProvider = .openAI
        settings.target = .thai
        let request = try TranslationRequest(source: "明天见。", settings: settings)
        let text = "เจอกันพรุ่งนี้ 🇹🇭 👩🏽‍💻"
        let response = try JSONSerialization.data(withJSONObject: [
            "status": "completed", "output": [["type": "message", "status": "completed",
                "content": [["type": "output_text", "text": text]]]]
        ])
        for size in [1, 2, 7, 1024, 8192] {
            let count = RequestCount()
            let trace = TranslationTrace(requestID: request.id, provider: .openAI)
            let api = APITranslationProvider(provider: .openAI, credential: "offline-fixture-not-a-real-key", trace: trace,
                transport: JSONWire(body: response, chunkSize: size, requests: count))
            let result = try await api.translate(request)
            let requests = await count.value
            precondition(result.text.utf8.elementsEqual(text.utf8) && requests == 1)
            let phases = trace.finish(status: .succeeded).elapsedMilliseconds
            precondition(phases["headersReceived"]! <= phases["responseCompleted"]!)
            precondition(phases["responseCompleted"]! <= phases["firstText"]!)
        }
        let truncated = APITranslationProvider(provider: .openAI, credential: "offline-fixture-not-a-real-key",
            transport: JSONWire(body: response.dropLast(), chunkSize: 2, requests: RequestCount()))
        do {
            _ = try await truncated.translate(request)
            preconditionFailure("Truncated JSON became a translation")
        } catch APIProviderFailure.malformedResponse {}
        print("PASS: ordinary OpenAI JSON, split UTF-8 and compound Emoji, single request, complete-text timing and truncation")
    }
}
