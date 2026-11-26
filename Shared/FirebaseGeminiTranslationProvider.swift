import Foundation
#if os(iOS) && canImport(FirebaseAILogic)
import FirebaseAILogic
import FirebaseCore
import FirebaseAppCheck
#endif

/// Execute one model call and retain the exact text for the user to review.
@MainActor enum GeminiTranslationOutput {
    struct ModelOutput: Sendable {
        let text: String
        let modelVersion: String?
        let totalTokenCount: Int?
    }

    static func translate(_ request: TranslationRequest,
                          generate: (String) async throws -> ModelOutput) async throws -> ModelOutput {
        try Task.checkCancellation()
        let output = try await generate(request.cloudTranslationPrompt)
        try Task.checkCancellation()
        guard !output.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranslationFailure.emptyOutput
        }
        return output
    }
}

enum GeminiCallMode: String, Codable, CaseIterable, Sendable {
    case ordinary, streaming

    var title: String { self == .streaming ? "流式" : "普通" }
}

/// Uses the bundled Firebase app identity. The Gemini Developer API credential
/// stays with Firebase; no user key, Google sign-in or alternate provider is used.
@MainActor struct FirebaseGeminiTranslationProvider: TranslationProvider {
    nonisolated static let modelID = "gemini-3.5-flash-lite"
    nonisolated let displayName = "Gemini"

    nonisolated static var isConfigured: Bool {
        #if os(iOS) && canImport(FirebaseAILogic)
        firebaseOptions() != nil
        #else
        false
        #endif
    }

    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        try await translate(request, trace: TranslationTrace(requestID: request.id, provider: request.settings.selectedProvider), surface: .app)
    }

    enum Surface: String, Codable {
        case app, appReceive, keyboardSend, keyboardReceive
    }

    func translate(_ request: TranslationRequest, trace: TranslationTrace, surface: Surface,
                   diagnosticMode: GeminiCallMode? = nil) async throws -> TranslationResult {
        trace.recordGeminiSurface(surface)
        let mode = diagnosticMode ?? (try? SharedStore.live().geminiCallMode()) ?? .ordinary
        trace.recordGeminiCallMode(mode)
        guard request.settings.selectedProvider == .gemini else { throw TranslationFailure.wrongRequest }
        try request.validate()
        try Task.checkCancellation()
        #if os(iOS) && canImport(FirebaseAILogic)
        var responseModel: String?
        do {
            let app = try configuredApp()
            try Task.checkCancellation()
            let model = Self.model(for: app)
            trace.mark(.geminiClientReady)
            let output = try await GeminiTranslationOutput.translate(request) { prompt in
                trace.mark(.networkStarted)
                return try await Self.generate(prompt, with: model, mode: mode, trace: trace)
            }
            if let reported = output.modelVersion,
               reported.range(of: #"^gemini-[A-Za-z0-9._-]{1,100}$"#, options: .regularExpression) != nil {
                responseModel = reported
                trace.selectedModel(reported)
            }
            trace.mark(.parsed)
            let label = responseModel.map { "Gemini · " + $0 } ?? "Gemini · 模型版本未回报"
            let result = try TranslationResult(requestID: request.id, text: output.text, provider: label)
            return result
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError
            if cancelled { throw CancellationError() }
            let failure = Self.failure(error)
            if let status = failure.httpStatus {
                trace.http(status: status)
                trace.mark(.responseCompleted)
            }
            throw TranslationFailure.unavailable(failure.message)
        }
        #else
        throw TranslationFailure.unavailable("本版本未包含 Firebase Gemini 配置。原文已保留。")
        #endif
    }

    #if os(iOS) && canImport(FirebaseAILogic)
    private static var modelCache: (app: FirebaseApp, model: GenerativeModel)?

    private static func model(for app: FirebaseApp) -> GenerativeModel {
        if let modelCache, modelCache.app === app { return modelCache.model }
        let model = FirebaseAI.firebaseAI(app: app, backend: .googleAI()).generativeModel(modelName: modelID)
        modelCache = (app, model)
        return model
    }

    private static func generate(_ prompt: String, with model: GenerativeModel, mode: GeminiCallMode,
                                 trace: TranslationTrace) async throws -> GeminiTranslationOutput.ModelOutput {
        var text = ""
        var modelVersion: String?
        var usage: GenerateContentResponse.UsageMetadata?
        var finishReason: FinishReason?
        var markedFirstText = false
        var completeResponse = false

        func consume(_ response: GenerateContentResponse) {
            if response.modelVersion != "unknown-model-version" { modelVersion = response.modelVersion }
            if let latestUsage = response.usageMetadata { usage = latestUsage }
            if let reason = response.candidates.first?.finishReason { finishReason = reason }
            guard !response.candidates.isEmpty, let fragment = response.text else { return }
            if !markedFirstText, fragment.contains(where: { !$0.isWhitespace }) {
                markedFirstText = true
                trace.mark(.firstText)
            }
            // Firebase returns deltas. Keep whitespace at chunk boundaries.
            text += fragment
        }

        try Task.checkCancellation()
        trace.beginGeminiAttempt()
        // Keep the latest SDK usage even if the consumer abandons a partially received stream.
        defer {
            if let usage {
                trace.addGeminiUsage(prompt: usage.promptTokenCount, output: usage.candidatesTokenCount,
                                     thinking: usage.thoughtsTokenCount, total: usage.totalTokenCount,
                                     completeResponse: completeResponse)
            }
        }
        switch mode {
        case .ordinary:
            consume(try await model.generateContent(prompt))
        case .streaming:
            for try await response in try model.generateContentStream(prompt) {
                try Task.checkCancellation()
                consume(response)
            }
        }
        // AsyncThrowingStream can end normally when the consuming task is cancelled.
        try Task.checkCancellation()
        trace.mark(.responseCompleted)
        trace.http(status: 200)
        if finishReason != .stop, mode == .streaming || finishReason != nil {
            throw TranslationFailure.unavailable("Gemini 响应提前结束，未收到完整译文。原文保留。")
        }
        completeResponse = true
        trace.mark(.geminiFirstTextReady)
        return .init(text: text, modelVersion: modelVersion, totalTokenCount: usage?.totalTokenCount)
    }

    private nonisolated static func firebaseOptions() -> FirebaseOptions? {
        guard let bundle = Bundle.main.bundleIdentifier,
              let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
              let options = FirebaseOptions(contentsOfFile: path),
              options.bundleID == bundle,
              options.projectID?.isEmpty == false,
              options.apiKey?.isEmpty == false else { return nil }
        return options
    }

    private func configuredApp() throws -> FirebaseApp {
        if let existing = FirebaseApp.app(name: "TranslationGemini") { return existing }
        guard let options = Self.firebaseOptions() else {
            throw TranslationFailure.unavailable("Gemini 的 Firebase 配置缺失或与当前 App／键盘不匹配。")
        }
        #if DEBUG
        let usesDebugProvider = Bundle.main.object(forInfoDictionaryKey: "AICTFirebaseUseDebugProvider") as? String == "YES"
        if usesDebugProvider {
            AppCheck.setAppCheckProviderFactory(AppCheckDebugProviderFactory())
        } else {
            AppCheck.setAppCheckProviderFactory(DeviceCheckProviderFactory())
        }
        #else
        AppCheck.setAppCheckProviderFactory(DeviceCheckProviderFactory())
        #endif
        FirebaseApp.configure(name: "TranslationGemini", options: options)
        guard let app = FirebaseApp.app(name: "TranslationGemini") else {
            throw TranslationFailure.unavailable("Gemini Firebase 初始化失败。")
        }
        return app
    }

    private static func failure(_ error: any Error) -> (httpStatus: Int?, message: String) {
        if let known = error as? TranslationFailure {
            return (nil, known.errorDescription ?? "Gemini 未完成翻译。")
        }
        let underlying: NSError
        if case GenerateContentError.internalError(let cause) = error { underlying = cause as NSError }
        else { underlying = error as NSError }
        if case GenerateContentError.responseStoppedEarly = error {
            return (nil, "Gemini 提前结束了响应，译文不完整。原文保留。")
        }
        if underlying.domain == NSURLErrorDomain {
            return (nil, "Gemini 网络错误（\(underlying.code)）。原文保留。")
        }
        if underlying.domain == "com.google.firebase.firebaseai.BackendError", (100...599).contains(underlying.code) {
            let reason: String
            switch underlying.code {
            case 400: reason = "请求或 Firebase 项目配置被拒绝"
            case 401, 403: reason = "访问或 App Check 验证被拒绝"
            case 404: reason = "模型或服务不可用"
            case 429: reason = "免费额度用尽或达到频率上限"
            case 500...599: reason = "服务暂时不可用"
            default: reason = "请求失败"
            }
            return (underlying.code, "Gemini \(reason)（HTTP \(underlying.code)）。原文保留。")
        }
        return (nil, "Gemini 未返回可用译文（SDK \(underlying.code)）。原文保留。")
    }
    #endif
}
