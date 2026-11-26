import Foundation

/// Shared provider and authorization checks for main-App sends and receives.
@MainActor final class AppTranslationService: TranslationProvider {
    nonisolated let displayName = "Gemini"
    func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        try await translate(request, startedAt: .now())
    }
    func translate(_ request: TranslationRequest, startedAt: DispatchTime) async throws -> TranslationResult {
        try await translate(request, geminiSurface: .app, startedAt: startedAt)
    }
    func translateReceived(_ request: TranslationRequest, startedAt: DispatchTime = .now()) async throws -> TranslationResult {
        try await translate(request, geminiSurface: .appReceive, startedAt: startedAt)
    }
    func translate(_ request: TranslationRequest, geminiSurface: FirebaseGeminiTranslationProvider.Surface,
                           startedAt: DispatchTime, diagnosticMode: GeminiCallMode? = nil) async throws -> TranslationResult {
        let trace = TranslationTrace(requestID: request.id, provider: request.settings.selectedProvider, startedAt: startedAt)
        trace.mark(.requestPrepared)
        do {
            let store = try SharedStore.live()
            try SelectedProviderSafety.validate(request, current: store.settings())
            let result = try await SelectedTranslationEngine.translate(request, trace: trace, surface: geminiSurface, diagnosticMode: diagnosticMode)
            try Task.checkCancellation()
            try SelectedProviderSafety.validate(request, current: store.settings())
            guard result.requestID == request.id else { throw TranslationFailure.wrongRequest }
            trace.mark(.translationAvailable)
            try? TranslationDiagnostics.save(trace.finish(status: .succeeded), store: store)
            return result
        } catch {
            try? TranslationDiagnostics.save(trace.finish(status: error is CancellationError ? .cancelled : .failed))
            throw error
        }
    }
}
