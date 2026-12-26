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
                   surface: AppleTranslationDiagnostic.Surface,
                   providerLabel: String? = nil,
                   allowFallbackFromMissingKey: Bool = false) async throws -> TranslationResult {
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
            guard allowFallbackFromMissingKey || request.settings.selectedProvider == .appleLocal else { throw TranslationFailure.wrongRequest }
            try request.validate()
            try Task.checkCancellation()
            #if os(iOS) && canImport(Translation)
            if #available(iOS 26.0, *) {
                do {
                    let result = try await InstalledAppleTranslation.translate(request, trace: trace, diagnostic: &diagnostic)
                    if let providerLabel {
                        return try TranslationResult(requestID: result.requestID, text: result.text,
                                                     completedAt: result.completedAt, provider: providerLabel)
                    }
                    return result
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

/// Identifies the caller for diagnostics, Keychain access and receive review.
enum TranslationSurface: String {
    case app, appReceive, keyboardSend, keyboardReceive

    var isKeyboard: Bool { self == .keyboardSend || self == .keyboardReceive }
}

/// Resolved runtime translation engine after applying missing-key local fallback.
public struct EffectiveTranslationEngine: Equatable, Sendable {
    public let selectedProvider: AIProviderID
    public let effectiveProvider: AIProviderID
    public let fellBackToLocal: Bool

    public init(selectedProvider: AIProviderID, hasCredential: Bool) {
        self.selectedProvider = selectedProvider
        switch selectedProvider {
        case .appleLocal:
            self.effectiveProvider = .appleLocal
            self.fellBackToLocal = false
        case .gemini, .openAI:
            if hasCredential {
                self.effectiveProvider = selectedProvider
                self.fellBackToLocal = false
            } else {
                self.effectiveProvider = .appleLocal
                self.fellBackToLocal = true
            }
        default:
            self.effectiveProvider = .appleLocal
            self.fellBackToLocal = true
        }
    }

    public var isLocal: Bool { effectiveProvider == .appleLocal }

    public func needsThirdPartyAIConsent(hasAcceptedConsent: Bool) -> Bool {
        effectiveProvider.requiresThirdPartyAIConsent && !hasAcceptedConsent
    }

    public var appReceiveFooterText: String {
        if isLocal {
            return "使用 Apple 设备端本地翻译，原文不上传第三方云端，不写入聊天框。仅在你点击粘贴时读取剪贴板。"
        }
        return "发送原文给 \(effectiveProvider.displayName) 翻译，不写入聊天框。仅在你点击粘贴时读取剪贴板。"
    }

    public var keyboardReceiveFooterText: String {
        if isLocal {
            return "使用 Apple 设备端本地翻译，原文不上传第三方云端"
        }
        return "发送原文给 \(effectiveProvider.displayName) 翻译，不写入聊天框"
    }
}

@MainActor enum SelectedTranslationEngine {
    static func resolveProvider(selected: AIProviderID, hasCredential: Bool) -> (provider: AIProviderID, fellBackToLocal: Bool) {
        let resolved = EffectiveTranslationEngine(selectedProvider: selected, hasCredential: hasCredential)
        return (resolved.effectiveProvider, resolved.fellBackToLocal)
    }

    private static func localSurface(for surface: TranslationSurface) -> AppleTranslationDiagnostic.Surface {
        switch surface {
        case .app: .appSend
        case .appReceive: .appReceive
        case .keyboardSend: .keyboardSend
        case .keyboardReceive: .keyboardReceive
        }
    }

    static func translate(_ request: TranslationRequest, trace: TranslationTrace, surface: TranslationSurface,
                          cache: ShortPhraseTranslationCache? = .live) async throws -> TranslationResult {
        let provider = request.settings.selectedProvider
        switch provider {
        case .appleLocal:
            return try await AppleLocalTranslationProvider().translate(request, trace: trace, surface: localSurface(for: surface))
        case .gemini, .openAI:
            let key: (secret: String, id: UUID)
            do {
                key = try APIProviderCredentials.readWithIdentity(provider: provider, keyboardOnly: surface.isKeyboard)
            } catch APIProviderFailure.credentialMissing {
                // Gracefully fall back to Apple on-device translation when no cloud API key is configured
                // so first-time users and reviewers can complete basic translation without blocking.
                return try await AppleLocalTranslationProvider().translate(
                    request,
                    trace: trace,
                    surface: localSurface(for: surface),
                    providerLabel: "Apple 本地翻译（未配置 \(provider.displayName) Key，已自动使用本地翻译）",
                    allowFallbackFromMissingKey: true
                )
            }
            guard request.settings.hasAcceptedThirdPartyAIConsent else {
                throw TranslationFailure.unavailable("请先同意第三方 AI 数据传输提示后再发送；原文保留。")
            }
            if provider == .gemini { trace.recordGeminiSurface(surface) }
            let actualModel = APITranslationProvider.effectiveModel(for: request)
            let cacheKey = ShortPhraseTranslationCache.cacheKey(for: request, actualModel: actualModel)
            if let cache, let cacheKey, let cachedText = cache.lookup(key: cacheKey) {
                trace.selectedModel(actualModel)
                trace.mark(.requestPrepared)
                trace.mark(.firstText)
                trace.mark(.parsed)
                trace.markCloud(.translationValidated)
                return try TranslationResult(requestID: request.id, text: cachedText, provider: "\(provider.displayName) · \(actualModel)")
            }
            trace.mark(.authorizationReady)
            trace.markCloud(.credentialRead)
            let result = try await APITranslationProvider(provider: provider, credential: key.secret, trace: trace).translate(request)
            try Task.checkCancellation()
            guard (try? APIProviderCredentials.identity(provider: provider, keyboardOnly: surface.isKeyboard)) == key.id else {
                throw CancellationError()
            }
            if let cache, let cacheKey {
                cache.insert(key: cacheKey, translatedText: result.text)
            }
            return result
        default:
            return try await AppleLocalTranslationProvider().translate(
                request,
                trace: trace,
                surface: localSurface(for: surface),
                providerLabel: "Apple 本地翻译",
                allowFallbackFromMissingKey: true
            )
        }
    }
}
