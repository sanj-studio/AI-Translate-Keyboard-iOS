import Foundation

#if os(iOS) && canImport(Translation)
import Darwin
import NaturalLanguage
import Translation
import os

@available(iOS 26.0, *)
private enum InstalledAppleTranslation {
    static let usedSession = OSAllocatedUnfairLock(initialState: false)

    static func source(for request: TranslationRequest) throws -> TranslationLanguage {
        if request.settings.source != .automatic { return request.settings.source }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(request.source)
        guard let language = recognizer.dominantLanguage,
              let source = try? TranslationLanguage.resolve(code: language.rawValue) else {
            throw LocalTranslationError(.sourceUnidentified, "无法识别原文语言。")
        }
        return source
    }

    static func translate(_ request: TranslationRequest, trace: TranslationTrace,
                          diagnostic: inout AppleTranslationDiagnostic) async throws -> TranslationResult {
        let source = try source(for: request)
        let target = request.settings.target
        if source == target {
            return try TranslationResult(requestID: request.id, text: request.source, provider: "Apple 本地翻译")
        }
        let from = Locale.Language(identifier: source.code)
        let to = Locale.Language(identifier: target.code)
        // TranslationSession accepts languages and source text. The saved
        // cloud tone remains available when switching back to a cloud engine.
        let session = TranslationSession(installedSource: from, target: to)
        diagnostic.firstSessionInProcess = usedSession.withLock {
            let first = !$0
            $0 = true
            return first
        }
        trace.mark(.appleReadinessStarted)
        if await session.isReady {
            diagnostic.readiness = .ready
        } else {
            try Task.checkCancellation()
            switch await LanguageAvailability().status(from: from, to: to) {
            case .installed: diagnostic.readiness = .installedButNotReady
            case .supported: diagnostic.readiness = .notInstalled
            case .unsupported: diagnostic.readiness = .unsupported
            @unknown default: diagnostic.readiness = .unknown
            }
        }
        trace.mark(.appleReadinessCompleted)
        try Task.checkCancellation()
        switch diagnostic.readiness {
        case .notInstalled: throw LocalTranslationError(.languagePackMissing, "语言包未下载，请在本地语言管理中准备。")
        case .unsupported: throw LocalTranslationError(.unsupportedLanguage, "系统不支持当前语言组合。")
        default: break
        }
        trace.mark(.appleTranslationStarted)
        let response = try await session.translate(request.source)
        trace.mark(.appleTranslationCompleted)
        try Task.checkCancellation()
        let result: TranslationResult
        do {
            result = try TranslationResult(requestID: request.id, text: response.targetText, provider: "Apple 本地翻译")
        } catch TranslationFailure.emptyOutput {
            throw LocalTranslationError(.emptyOutput, "系统返回空译文。")
        } catch TranslationFailure.tooLong {
            throw LocalTranslationError(.oversizedOutput, "系统返回的译文过长。")
        }
        trace.mark(.parsed)
        return result
    }

    static func classify(_ error: any Error) -> LocalTranslationError {
        switch error {
        case TranslationError.notInstalled:
            .init(.languagePackMissing, "语言包未下载，请在本地语言管理中准备。")
        case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage,
             TranslationError.unsupportedLanguagePairing:
            .init(.unsupportedLanguage, "系统不支持当前语言组合。")
        case TranslationError.unableToIdentifyLanguage:
            .init(.sourceUnidentified, "系统无法识别原文语言。")
        case TranslationError.alreadyCancelled:
            .init(.systemSessionCancelled, "系统翻译会话已取消，请重试。")
        default:
            .init(.systemError, "系统翻译执行失败（\((error as NSError).code)）。")
        }
    }
}
#endif

private struct LocalTranslationError: Error {
    let category: AppleTranslationDiagnostic.Failure
    let detail: String

    init(_ category: AppleTranslationDiagnostic.Failure, _ detail: String) {
        self.category = category
        self.detail = detail
    }
}

struct AppleLocalTranslationProvider {
    func translate(_ request: TranslationRequest, trace: TranslationTrace,
                   surface: AppleTranslationDiagnostic.Surface) async throws -> TranslationResult {
        var diagnostic = AppleTranslationDiagnostic(surface: surface)
        defer {
            #if os(iOS) && canImport(Translation)
            var usage = rusage()
            if getrusage(RUSAGE_SELF, &usage) == 0 {
                diagnostic.peakResidentBytes = Int64(usage.ru_maxrss)
            }
            #endif
            trace.recordAppleTranslation(diagnostic)
        }
        do {
            guard request.settings.selectedProvider == .appleLocal else { throw TranslationFailure.wrongRequest }
            try request.validate()
            try Task.checkCancellation()
            #if os(iOS) && canImport(Translation)
            if #available(iOS 26.0, *) {
                do {
                    return try await InstalledAppleTranslation.translate(request, trace: trace, diagnostic: &diagnostic)
                } catch let error as LocalTranslationError {
                    throw error
                } catch let error as TranslationFailure {
                    throw error
                } catch {
                    if Task.isCancelled || error is CancellationError { throw CancellationError() }
                    diagnostic.systemErrorCode = (error as NSError).code
                    throw InstalledAppleTranslation.classify(error)
                }
            }
            #endif
            throw LocalTranslationError(.unsupportedOS, "需要 iOS 26 或更新版本。")
        } catch {
            if Task.isCancelled || error is CancellationError {
                diagnostic.failure = .taskCancelled
                throw CancellationError()
            }
            if let error = error as? LocalTranslationError {
                diagnostic.failure = error.category
                throw TranslationFailure.unavailable("Apple 本地翻译：\(error.detail) 原文已保留。")
            }
            diagnostic.failure = .requestRejected
            throw error
        }
    }
}

@MainActor enum SelectedTranslationEngine {
    static func translate(_ request: TranslationRequest, trace: TranslationTrace,
                          surface: FirebaseGeminiTranslationProvider.Surface, diagnosticMode: GeminiCallMode? = nil) async throws -> TranslationResult {
        switch request.settings.selectedProvider {
        case .appleLocal:
            let localSurface: AppleTranslationDiagnostic.Surface = switch surface {
            case .app: .appSend
            case .appReceive: .appReceive
            case .keyboardSend: .keyboardSend
            case .keyboardReceive: .keyboardReceive
            }
            return try await AppleLocalTranslationProvider().translate(request, trace: trace, surface: localSurface)
        case .gemini:
            return try await FirebaseGeminiTranslationProvider().translate(request, trace: trace, surface: surface, diagnosticMode: diagnosticMode)
        case .openAI:
            let keyboardOnly = surface == .keyboardSend || surface == .keyboardReceive
            let credentialID = try APIProviderCredentials.identity(provider: .openAI, keyboardOnly: keyboardOnly)
            let credential = try APIProviderCredentials.read(provider: .openAI, keyboardOnly: keyboardOnly)
            trace.markOpenAI(.credentialRead)
            let result = try await APITranslationProvider(provider: .openAI,
                configuration: request.settings.providerConfiguration,
                fastMode: request.settings.fastMode, credential: credential, trace: trace).translate(request)
            guard try APIProviderCredentials.identity(provider: .openAI, keyboardOnly: keyboardOnly) == credentialID else {
                throw CancellationError()
            }
            return result
        default:
            throw TranslationFailure.wrongRequest
        }
    }
}
