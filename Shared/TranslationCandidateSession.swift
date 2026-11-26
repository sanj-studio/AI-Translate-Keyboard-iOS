import Foundation
import Observation

enum TranslationCandidateEngine: String, Codable, Sendable, CaseIterable {
    case gemini, apple
    var title: String { self == .gemini ? "Gemini" : "Apple 本地翻译" }
}

/// A single in-memory run. The owner revalidates its source and scope at each
/// callback. Only the synchronous adopt closure can change the visible result.
@MainActor @Observable final class TranslationCandidateSession {
    private(set) var running = false
    private(set) var finishedTiming: TranslationTimingRecord?
    private(set) var offerVisible = false
    private(set) var choosing = false
    private(set) var warnings: [TranslationCandidateEngine: TranslationOutputValidation.LiteralWarning] = [:]
    private(set) var includesLocalCandidate = false
    private(set) var results: [TranslationCandidateEngine: TranslationResult] = [:]
    private(set) var errors: [TranslationCandidateEngine: String] = [:]

    @ObservationIgnored private var operation: Operation?
    @ObservationIgnored private var primaryTask: Task<Void, Never>?
    @ObservationIgnored private var localTask: Task<Void, Never>?
    @ObservationIgnored private var offerTask: Task<Void, Never>?

    typealias Validate = @MainActor () throws -> Void
    typealias Generate = @MainActor (TranslationRequest, TranslationTrace) async throws -> TranslationResult
    typealias Adopt = @MainActor (TranslationResult, Bool) throws -> Bool?
    typealias Finish = @MainActor (Result<TranslationResult, any Error>) -> Void

    private struct Operation {
        let request: TranslationRequest
        let trace: TranslationTrace
        let validate: Validate
        let validateLocalScope: Validate
        let local: Generate?
        let confirmBeforeApplying: Bool
        let adopt: Adopt
        let finish: Finish
        let describe: @MainActor (any Error) -> String
        let now: @MainActor () -> Date
        let geminiMode: GeminiCallMode?
        let persist: Bool
        var diagnostic = TranslationCandidateDiagnostic()
        var primaryFinished = false
        var localRequest: TranslationRequest?
        var localStarted: DispatchTime?
    }

    func start(_ request: TranslationRequest, startedAt: DispatchTime, offerLocal: Bool,
               surface: FirebaseGeminiTranslationProvider.Surface, persist: Bool = true,
               trace suppliedTrace: TranslationTrace? = nil,
               offerDelay: Duration? = nil, now: @escaping @MainActor () -> Date = Date.init,
               validate: @escaping Validate, validateLocalScope: @escaping Validate = {},
               primary: Generate? = nil, local: Generate? = nil,
               confirmBeforeApplying: Bool = false,
               describe: @escaping @MainActor (any Error) -> String,
               adopt: @escaping Adopt, finish: @escaping Finish) {
        precondition(operation == nil)
        finishedTiming = nil
        let trace = suppliedTrace ?? TranslationTrace(requestID: request.id, provider: request.settings.selectedProvider, startedAt: startedAt)
        if request.settings.selectedProvider == .openAI {
            let openAISurface: OpenAIPerformanceDiagnostic.Surface = switch surface {
            case .app: .appSend
            case .appReceive: .appReceive
            case .keyboardSend: .keyboardSend
            case .keyboardReceive: .keyboardReceive
            }
            trace.setOpenAISurface(openAISurface)
        }
        trace.mark(.requestPrepared)
        let localEnabled = offerLocal && request.settings.selectedProvider == .gemini
        let mode = localEnabled && primary == nil ? (try? SharedStore.live().geminiCallMode()) : nil
        let generate: Generate = primary ?? { request, trace in
            if request.settings.selectedProvider == .gemini {
                return try await FirebaseGeminiTranslationProvider().translate(request, trace: trace, surface: surface,
                                                                              diagnosticMode: mode)
            }
            return try await SelectedTranslationEngine.translate(request, trace: trace, surface: surface)
        }
        let generateLocal: Generate = local ?? { request, trace in
            try await SelectedTranslationEngine.translate(request, trace: trace, surface: surface)
        }
        operation = .init(request: request, trace: trace, validate: validate, validateLocalScope: validateLocalScope, local: localEnabled ? generateLocal : nil,
                          confirmBeforeApplying: confirmBeforeApplying, adopt: adopt, finish: finish, describe: describe, now: now, geminiMode: mode, persist: persist)
        running = true
        let id = request.id
        primaryTask = Task { [weak self] in
            do {
                try Task.checkCancellation()
                try validate()
                trace.markOpenAI(.inputSafetyChecked)
                let result = try await generate(request, trace)
                try Task.checkCancellation()
                self?.returnResult(.success(result), engine: .gemini, parent: id, request: request)
            } catch {
                self?.returnResult(.failure(error), engine: .gemini, parent: id, request: request)
            }
        }
        if localEnabled {
            let delay = offerDelay ?? .nanoseconds(max(0, 3_000_000_000 - Int64(DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds)))
            offerTask = Task { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                self?.showOffer(for: id)
            }
        }
    }

    private func showOffer(for id: UUID) {
        guard let current = operation, current.request.id == id, !current.primaryFinished, !choosing else { return }
        do {
            try validateChoice(current)
            operation?.diagnostic.offerMilliseconds = current.trace.elapsed()
            offerVisible = true
        } catch {
            offerVisible = false
        }
    }

    func openLocal() {
        guard offerVisible, !choosing, let current = operation, !current.primaryFinished, let local = current.local else { return }
        do { try validateChoice(current) } catch { end(.failure(error)); return }
        choosing = true
        includesLocalCandidate = true
        offerVisible = false
        operation?.diagnostic.openedMilliseconds = current.trace.elapsed()
        do {
            var settings = current.request.settings
            settings.selectedProvider = .appleLocal
            let child = try TranslationRequest(source: current.request.source, settings: settings, now: current.now(), sourceIsOCR: current.request.sourceIsOCR)
            let parent = current.request.id
            let started = DispatchTime.now()
            operation?.localRequest = child
            operation?.localStarted = started
            let trace = TranslationTrace(requestID: child.id, provider: .appleLocal, startedAt: started)
            localTask = Task { [weak self] in
                do {
                    try Task.checkCancellation()
                    if let self, self.operation?.localRequest?.id == child.id {
                        try self.validateChoice(current)
                    } else { return }
                    let result = try await local(child, trace)
                    try Task.checkCancellation()
                    self?.returnResult(.success(result), engine: .apple, parent: parent, request: child, localTrace: trace)
                } catch {
                    self?.returnResult(.failure(error), engine: .apple, parent: parent, request: child, localTrace: trace)
                }
            }
        } catch {
            operation?.diagnostic.appleStatus = .failed
            errors[.apple] = current.describe(error)
        }
    }

    func choose(_ engine: TranslationCandidateEngine) {
        guard choosing, let result = results[engine] else { return }
        end(.success(result), selected: engine)
    }

    func invalidateIfNeeded() {
        guard let operation else { return }
        do {
            if choosing { try validateChoice(operation) } else { try operation.validate() }
        } catch { end(.failure(error)) }
    }

    private func validateChoice(_ current: Operation) throws {
        try current.validate()
        try current.validateLocalScope()
        try current.request.validate(now: current.now())
        if let mode = current.geminiMode, try SharedStore.live().geminiCallMode() != mode {
            throw CancellationError()
        }
    }

    func cancel() { end(.failure(CancellationError())) }

    private func returnResult(_ response: Result<TranslationResult, any Error>, engine: TranslationCandidateEngine,
                              parent: UUID, request: TranslationRequest, localTrace: TranslationTrace? = nil) {
        guard let current = operation, current.request.id == parent else { return }
        let awaitingResult = engine == .gemini ? !current.primaryFinished : current.localRequest?.id == request.id
        guard awaitingResult else { return }
        if engine == .gemini {
            operation?.primaryFinished = true
            offerTask?.cancel()
            offerVisible = false
        }
        let checked = Result {
            let result = try response.get()
            let now = current.now()
            try request.validate(now: now)
            guard result.requestID == request.id, result.completedAt >= request.createdAt,
                  result.completedAt <= now.addingTimeInterval(30) else { throw TranslationFailure.wrongRequest }
            return try TranslationResult(requestID: result.requestID, text: result.text,
                                         completedAt: result.completedAt, provider: result.provider)
        }
        let status: TranslationTraceStatus = switch checked {
        case .success: .succeeded
        case .failure(let error): error is CancellationError ? .cancelled : .failed
        }
        let finished = current.trace.elapsed()
        if engine == .gemini, current.request.settings.selectedProvider == .gemini {
            operation?.diagnostic.geminiStatus = status
            operation?.diagnostic.geminiMilliseconds = finished
        } else if engine == .apple {
            operation?.diagnostic.appleStatus = status
            operation?.diagnostic.appleFinishedMilliseconds = finished
            operation?.diagnostic.appleMilliseconds = localTrace?.elapsed()
            operation?.diagnostic.appleFailure = localTrace?.finish(status: status).appleLocal?.failure
        }
        do {
            if choosing { try validateChoice(current) } else { try current.validate() }
        } catch { end(.failure(error)); return }
        switch checked {
        case .success(let result):
            let warning = TranslationOutputValidation.literalWarning(result.text, for: request)
            guard choosing || current.confirmBeforeApplying || warning != nil else {
                end(checked)
                return
            }
            warnings[engine] = warning
            results[engine] = result
            choosing = true
        case .failure(let error):
            if choosing { errors[engine] = current.describe(error) }
            else { end(checked) }
        }
    }

    private func end(_ result: Result<TranslationResult, any Error>, selected: TranslationCandidateEngine? = nil) {
        guard var current = operation else { return }
        let manual = choosing
        // Retire the operation before synchronous host writes or task cancellation.
        operation = nil
        let tasks = [offerTask, primaryTask, localTask]
        offerTask = nil; primaryTask = nil; localTask = nil
        offerVisible = false; choosing = false; includesLocalCandidate = false
        results = [:]; warnings = [:]; errors = [:]

        if current.request.settings.selectedProvider == .gemini, current.diagnostic.geminiStatus == nil {
            current.diagnostic.geminiStatus = .cancelled
            current.diagnostic.geminiMilliseconds = current.trace.elapsed()
        }
        if let started = current.localStarted, current.diagnostic.appleStatus == nil {
            current.diagnostic.appleStatus = .cancelled
            current.diagnostic.appleFinishedMilliseconds = current.trace.elapsed()
            current.diagnostic.appleMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        }
        current.diagnostic.selected = selected
        if selected != nil { current.diagnostic.selectedMilliseconds = current.trace.elapsed() }
        let adopted = Result {
            let value = try result.get()
            current.diagnostic.applied = false
            if manual { try validateChoice(current) } else { try current.validate() }
            if current.request.settings.selectedProvider == .openAI,
               current.trace.isOpenAIKeyboardResult {
                current.trace.markOpenAI(.keyboardDelivered)
            }
            current.diagnostic.applied = try current.adopt(value, manual)
            return value
        }
        let status: TranslationTraceStatus = switch adopted {
        case .success: current.diagnostic.applied == false ? .failed : .succeeded
        case .failure(let error): error is CancellationError ? .cancelled : .failed
        }
        if case .failure(let error) = adopted { current.trace.recordOpenAIFailure(error) }
        if status == .succeeded {
            current.trace.mark(.translationAvailable, at: selected == .apple ? current.diagnostic.appleFinishedMilliseconds : current.diagnostic.geminiMilliseconds)
        }
        if current.request.settings.selectedProvider == .gemini {
            current.trace.recordCandidate(current.diagnostic)
        }
        tasks.forEach { $0?.cancel() }
        if current.persist {
            let record = current.trace.finish(status: status)
            if record.provider == .openAI { finishedTiming = record }
            TranslationDiagnostics.persist(record, trace: current.trace)
        }
        running = false
        current.finish(adopted)
    }
}
