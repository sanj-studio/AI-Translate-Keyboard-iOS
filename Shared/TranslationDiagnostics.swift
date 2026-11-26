import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum TranslationTracePhase: String, Codable, Sendable {
    case requestPrepared, authorizationReady, networkStarted, headersReceived, firstText, responseCompleted, parsed, translationAvailable, previewPresented, keyboardFilled
    case geminiClientReady, geminiFirstTextReady, geminiCorrectionTextReady
    case appleReadinessStarted, appleReadinessCompleted, appleTranslationStarted, appleTranslationCompleted
    case geminiEchoCorrectionStarted, geminiEchoCorrectionCompleted
    case httpRequestStarted, httpRequestSent, httpResponseStarted, firstResponseByte, firstSSEEvent
    case firstOpenAITextDelta, openAICompletionEvent
    case userClicked, inputSafetyChecked, requestBodyReady, credentialRead
    case dnsStarted, dnsEnded, connectStarted, connectEnded, tcpStarted, tcpEnded, tlsStarted, tlsEnded
    case firstParserChunk, lastOpenAITextDelta, translationValidated, keyboardDelivered
    case replacementStarted, replacementEnded
}

struct OpenAIHTTPDiagnostic: Codable, Sendable, Equatable {
    var connectionReused: Bool?
    var transactionCount: Int
    var dnsMilliseconds: Double?
    var tlsMilliseconds: Double?
    /// Includes remote processing and network transit; never labeled inference time.
    var requestSentToResponseMilliseconds: Double?
}

struct OpenAIResponseDiagnostic: Codable, Sendable, Equatable {
    var serviceTier: String?
    var inputTokens: Int?
    var cachedInputTokens: Int?
    var outputTokens: Int?
    var reasoningTokens: Int?
}
/// Only typed, allowlisted values from the OpenAI request and response.
struct OpenAIPerformanceDiagnostic: Codable, Sendable, Equatable {
    enum Surface: String, Codable, Sendable {
        case appSend, appReceive, keyboardSend, keyboardInline, keyboardReceive
    }
    enum Network: String, Codable, Sendable { case wifi, cellular }
    var build: String?
    var surface: Surface?
    var requestedTier: String?
    var returnedModel: String?
    var responseStatus: String?
    var processingMilliseconds: Double?
    var serverTiming: [String: Double]?
    var network: Network?
    var networkSource: String?
    var httpProtocol: String?
    var sseEvents: Int?
    var failure: String?

    static func milliseconds(_ value: String?) -> Double? {
        guard let value, value.utf8.count <= 32, let ms = Double(value),
              ms.isFinite, (0...86_400_000).contains(ms) else { return nil }
        return ms
    }

    static func timingHeader(_ value: String?) -> [String: Double]? {
        guard let value, value.utf8.count <= 1024 else { return nil }
        // Do not store descriptions, arbitrary names, addresses or raw headers.
        let allowed = ["total", "processing", "openai", "request", "queue", "inference", "origin", "edge", "cfedge", "cforigin"]
        var metrics: [String: Double] = [:]
        // Honor quoted descriptions so embedded separators cannot become metric names.
        let unquoted = value.replacingOccurrences(of: #""(?:\\.|[^"\\])*""#, with: "", options: .regularExpression)
        for metric in unquoted.split(separator: ",") {
            let parts = metric.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let name = parts.first, allowed.contains(name),
                  let duration = parts.dropFirst().first(where: { $0.hasPrefix("dur=") }),
                  let ms = milliseconds(String(duration.dropFirst(4))) else { continue }
            metrics[name] = ms
        }
        return metrics.isEmpty ? nil : metrics
    }
}

public enum TranslationTraceStatus: String, Codable, Sendable {
    case succeeded, failed, cancelled
}
public struct TranslationModelParameters: Codable, Sendable, Equatable {
    public var reasoningEffort: String?
    public var verbosity: String?
}
public struct AppleTranslationDiagnostic: Codable, Sendable, Equatable {
    public enum Surface: String, Codable, Sendable {
        case appSend, appReceive, keyboardSend, keyboardReceive, publicProbe
    }
    public enum Failure: String, Codable, Sendable {
        case sourceUnidentified, unsupportedOS, unsupportedLanguage, languagePackMissing
        case emptyOutput, oversizedOutput, protectedLiterals, targetLanguageRejected
        case taskCancelled, systemSessionCancelled, systemError, requestRejected
    }
    public enum Readiness: String, Codable, Sendable {
        case ready, installedButNotReady, notInstalled, unsupported, unknown
    }
    public var surface: Surface
    public var failure: Failure?
    public var systemErrorCode: Int?
    public var firstSessionInProcess: Bool?
    public var readiness: Readiness?
    /// Process high-water mark since launch, in bytes on Darwin.
    public var peakResidentBytes: Int64?
}

/// Durations contain no prompt, output, URL, account identifier or credential.
public struct GeminiTokenUsage: Codable, Sendable, Equatable {
    public var prompt = 0
    public var output = 0
    public var thinking = 0
    public var total = 0
    public var responses = 0
}

struct GeminiUsageMetadata: Codable, Sendable, Equatable {
    var prompt: Int?
    var output: Int?
    var thinking: Int?
    var total: Int?
    var responses = 0
    var attempts: Int?
    var completeResponses: Int?
    var metadataComplete: Bool? {
        attempts.map { $0 > 0 && completeResponses == $0 }
    }
    var knownTotal: Int? {
        metadataComplete == true ? total : nil
    }
}

struct TranslationCandidateDiagnostic: Codable, Sendable, Equatable {
    var offerMilliseconds: Double?
    var openedMilliseconds: Double?
    var geminiStatus: TranslationTraceStatus?
    var geminiMilliseconds: Double?
    var appleStatus: TranslationTraceStatus?
    var appleMilliseconds: Double?
    var appleFinishedMilliseconds: Double?
    var appleFailure: AppleTranslationDiagnostic.Failure?
    var selected: TranslationCandidateEngine?
    var selectedMilliseconds: Double?
    var applied: Bool?
}

public struct TranslationTimingRecord: Codable, Sendable, Equatable {
    public let requestID: UUID
    public let provider: AIProviderID
    public let recordedAt: Date
    public let status: TranslationTraceStatus
    public fileprivate(set) var elapsedMilliseconds: [String: Double]
    public fileprivate(set) var connectionMilliseconds: Double?
    public let modelID: String?
    public fileprivate(set) var keyboardWriteMilliseconds: Double?
    public let httpStatus: Int?
    public let serviceRequestID: String?
    public let startedAt: Date?
    public let finishedMilliseconds: Double?
    public let requestedParameters: TranslationModelParameters?
    public let reportedParameters: TranslationModelParameters?
    public var appleLocal: AppleTranslationDiagnostic?
    // Preserve the Build 91 keys/types so a rollback can still decode the file.
    public var geminiUsage: GeminiTokenUsage?
    var geminiUsageMetadata: GeminiUsageMetadata?
    public var geminiSurface: String?
    var geminiCallMode: GeminiCallMode?
    var geminiCorrectionStatus: TranslationTraceStatus?
    var candidate: TranslationCandidateDiagnostic?
    var openAIHTTP: OpenAIHTTPDiagnostic?
    var openAIResponse: OpenAIResponseDiagnostic?
    var openAIPerformance: OpenAIPerformanceDiagnostic?
    var hostReplacement: HostReplacementDiagnostic?
    var openAIRequestAttempts: Int?
    public var availableMilliseconds: Double? { elapsedMilliseconds[TranslationTracePhase.translationAvailable.rawValue] }
    public var firstTextMilliseconds: Double? {
        guard let text = elapsedMilliseconds[TranslationTracePhase.firstText.rawValue],
              let start = elapsedMilliseconds[TranslationTracePhase.networkStarted.rawValue] else { return nil }
        return max(0, text - start)
    }
    /// Network/queue/generation/transfer wall time, never labeled model thinking time.
    public var responseMilliseconds: Double? {
        guard let done = elapsedMilliseconds[TranslationTracePhase.geminiEchoCorrectionCompleted.rawValue]
                ?? elapsedMilliseconds[TranslationTracePhase.responseCompleted.rawValue],
              let start = elapsedMilliseconds[TranslationTracePhase.networkStarted.rawValue] else { return nil }
        return max(0, done - start)
    }
}
public final class TranslationTrace: @unchecked Sendable {
    private let lock = NSLock()
    private let start: UInt64
    private let startedAt: Date
    private let requestID: UUID
    private let provider: AIProviderID
    private var phases: [String: Double] = [:]
    private var connectionDuration: Double?
    private var model: String?
    private var requested: TranslationModelParameters?
    private var reported: TranslationModelParameters?
    private var httpStatus: Int?
    private var serviceRequestID: String?
    private var protectedValues: [String] = []
    private var appleLocal: AppleTranslationDiagnostic?
    private var geminiUsageMetadata: GeminiUsageMetadata?
    private var geminiSurface: String?
    private var geminiCallMode: GeminiCallMode?
    private var geminiCorrectionStatus: TranslationTraceStatus?
    private var candidate: TranslationCandidateDiagnostic?
    private var openAIHTTP: OpenAIHTTPDiagnostic?
    private var openAIResponse: OpenAIResponseDiagnostic?
    private var openAIPerformance: OpenAIPerformanceDiagnostic?
    private var hostReplacement: HostReplacementDiagnostic?
    private var openAIRequestAttempts: Int?
    private var openAIMetricsReady = false
    private var openAIPersistedWithoutMetrics = false
    public init(requestID: UUID, provider: AIProviderID, startedAt: DispatchTime = .now()) {
        self.requestID = requestID; self.provider = provider
        openAIRequestAttempts = provider == .openAI ? 0 : nil
        if provider == .openAI {
            openAIPerformance = .init(build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
            phases[TranslationTracePhase.userClicked.rawValue] = 0
        }
        start = startedAt.uptimeNanoseconds
        self.startedAt = Date().addingTimeInterval(-Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000)
    }
    func elapsed() -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
    public func mark(_ phase: TranslationTracePhase) { mark(phase, at: nil) }
    func mark(_ phase: TranslationTracePhase, at timestamp: Double?) {
        let value = timestamp ?? elapsed()
        lock.lock(); defer { lock.unlock() }
        if phases[phase.rawValue] == nil { phases[phase.rawValue] = value }
    }
    public func connection(milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds >= 0 else { return }
        lock.lock(); defer { lock.unlock() }
        connectionDuration = (connectionDuration ?? 0) + milliseconds
    }
    public func selectedModel(_ modelID: String) {
        guard modelID.count <= 200,
              modelID.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:/-]*$"#, options: .regularExpression) != nil else { return }
        lock.lock(); defer { lock.unlock() }
        guard safeMetadata(modelID) else { return }; model = modelID
    }
    func modelParameters(_ parameters: TranslationModelParameters, reportedByService: Bool = false) {
        let effort = parameters.reasoningEffort.flatMap { ["none", "minimal", "low", "medium", "high", "xhigh", "max"].contains($0) ? $0 : nil }
        let verbosity = parameters.verbosity.flatMap { ["low", "medium", "high"].contains($0) ? $0 : nil }
        let safe = TranslationModelParameters(reasoningEffort: effort, verbosity: verbosity)
        lock.lock(); defer { lock.unlock() }
        if reportedByService { reported = safe } else { requested = safe }
    }
    /// Keep a transient deny-list in memory only, including opaque UUID-shaped
    /// API keys that cannot be detected by a prefix. Never included in records.
    public func protectCredential(_ credential: String) {
        guard credential.count >= 8, credential.count <= 65_536 else { return }
        lock.lock(); defer { lock.unlock() }
        if !protectedValues.contains(credential) { protectedValues.append(credential) }
    }
    private func safeMetadata(_ value: String) -> Bool {
        let lower = value.lowercased()
        guard !["sk-", "sk_", "xai-", "xai_", "aiza", "aq."].contains(where: lower.hasPrefix) else { return false }
        return !protectedValues.contains(where: value.contains)
    }
    public func http(status: Int, requestID: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        httpStatus = status
        if let requestID, requestID.count <= 150, safeMetadata(requestID),
           provider != .openAI || requestID.hasPrefix("req_"),
           requestID.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil { serviceRequestID = requestID }
    }
    func recordAppleTranslation(_ value: AppleTranslationDiagnostic) {
        lock.lock(); defer { lock.unlock() }
        appleLocal = value
    }
    func beginGeminiAttempt() {
        lock.lock(); defer { lock.unlock() }
        var usage = geminiUsageMetadata ?? GeminiUsageMetadata()
        usage.attempts = (usage.attempts ?? 0) + 1
        geminiUsageMetadata = usage
    }
    // The SDK decodes missing constituent fields as zero. A reported zero is
    // indistinguishable from an omitted field, so keep that field unknown.
    func addGeminiUsage(prompt: Int, output: Int, thinking: Int, total: Int, completeResponse: Bool) {
        lock.lock(); defer { lock.unlock() }
        var usage = geminiUsageMetadata ?? GeminiUsageMetadata()
        func aggregate(_ previous: Int?, _ current: Int) -> Int? {
            guard current > 0 else { return nil }
            if usage.responses == 0 { return current }
            guard let previous else { return nil }
            let (sum, overflowed) = previous.addingReportingOverflow(current)
            return overflowed ? nil : sum
        }
        usage.prompt = aggregate(usage.prompt, prompt)
        usage.output = aggregate(usage.output, output)
        usage.thinking = aggregate(usage.thinking, thinking)
        usage.total = aggregate(usage.total, total)
        usage.responses += 1
        if completeResponse { usage.completeResponses = (usage.completeResponses ?? 0) + 1 }
        geminiUsageMetadata = usage
    }
    func recordGeminiCorrection(_ status: TranslationTraceStatus) {
        lock.lock(); defer { lock.unlock() }
        geminiCorrectionStatus = status
    }
    func recordCandidate(_ value: TranslationCandidateDiagnostic) {
        lock.lock(); defer { lock.unlock() }
        candidate = value
    }
    func recordHostReplacement(_ value: HostReplacementDiagnostic) {
        lock.lock(); defer { lock.unlock() }
        hostReplacement = value
    }
    func beginOpenAIRequest() {
        guard provider == .openAI else { return }
        lock.lock(); defer { lock.unlock() }
        openAIRequestAttempts = (openAIRequestAttempts ?? 0) + 1
    }
    func setOpenAISurface(_ surface: OpenAIPerformanceDiagnostic.Surface) {
        lock.lock(); defer { lock.unlock() }
        if openAIPerformance?.surface == nil { openAIPerformance?.surface = surface }
    }
    var isOpenAIKeyboardResult: Bool {
        lock.lock(); defer { lock.unlock() }
        return switch openAIPerformance?.surface {
        case .keyboardSend, .keyboardInline, .keyboardReceive: true
        default: false
        }
    }
    func markOpenAI(_ phase: TranslationTracePhase) {
        if provider == .openAI { mark(phase) }
    }
    func recordOpenAIRequestTier(_ tier: String) {
        lock.lock(); defer { lock.unlock() }
        openAIPerformance?.requestedTier = tier
    }
    func recordOpenAIHeaders(processing: String?, serverTiming: String?) {
        guard provider == .openAI else { return }
        let numeric = OpenAIPerformanceDiagnostic.milliseconds(processing)
        let timing = OpenAIPerformanceDiagnostic.timingHeader(serverTiming)
        lock.lock(); defer { lock.unlock() }
        openAIPerformance?.processingMilliseconds = numeric
        openAIPerformance?.serverTiming = timing
    }
    func recordOpenAINetwork(_ network: OpenAIPerformanceDiagnostic.Network, source: String) {
        lock.lock(); defer { lock.unlock() }
        openAIPerformance?.network = network
        openAIPerformance?.networkSource = source
    }
    func recordOpenAIStream(events: Int, validDelta: Bool, at time: Double) {
        guard provider == .openAI else { return }
        lock.lock(); defer { lock.unlock() }
        openAIPerformance?.sseEvents = events
        if validDelta {
            phases[TranslationTracePhase.lastOpenAITextDelta.rawValue] = time
        }
    }
    func recordOpenAIReturnedModel(_ identifier: String?) {
        guard provider == .openAI, let identifier, identifier.utf8.count <= 100,
              identifier.range(of: #"^gpt-[a-zA-Z0-9._-]+$"#, options: .regularExpression) != nil else { return }
        lock.lock(); defer { lock.unlock() }
        if safeMetadata(identifier) { openAIPerformance?.returnedModel = identifier }
    }
    func recordOpenAIFailure(_ error: any Error) {
        guard provider == .openAI else { return }
        let type: String
        if error is CancellationError { type = "cancelled" }
        else if let typed = error as? APIProviderFailure { type = String(describing: typed) }
        else if let typed = error as? HostReplacementError { type = typed.reason.rawValue }
        else { type = "validation_or_delivery_failed" }
        lock.lock(); defer { lock.unlock() }
        if openAIPerformance?.failure == nil { openAIPerformance?.failure = type }
    }
    func recordOpenAITransportFailure(_ code: URLError.Code) {
        let type: String
        switch code {
        case .timedOut: type = "timeout"
        case .networkConnectionLost: type = "connection_lost"
        case .notConnectedToInternet: type = "offline"
        case .cannotFindHost, .dnsLookupFailed: type = "dns_failed"
        case .cannotConnectToHost: type = "connect_failed"
        case .secureConnectionFailed, .serverCertificateUntrusted: type = "tls_failed"
        case .cancelled: type = "cancelled"
        default: type = "network_error"
        }
        lock.lock(); defer { lock.unlock() }
        if openAIPerformance?.failure == nil { openAIPerformance?.failure = type }
    }
    func recordOpenAISystemPhases(_ timestamps: [TranslationTracePhase: Date], protocolName: String?) {
        guard provider == .openAI else { return }
        let upperBound = elapsed() + 100
        lock.lock(); defer { lock.unlock() }
        for (phase, date) in timestamps {
            // URLSession provides Date values. Use the trace's fixed wall-to-monotonic
            // anchor. Discard dates outside the trace rather than inventing zeroes.
            let offset = date.timeIntervalSince(startedAt) * 1000
            if offset.isFinite && offset >= 0 && offset <= upperBound { phases[phase.rawValue] = offset }
        }
        if let protocolName, ["h2", "h3", "http/1.1", "http/1.0", "h2c"].contains(protocolName) {
            openAIPerformance?.httpProtocol = protocolName
        }
    }
    func recordOpenAIHTTP(_ value: OpenAIHTTPDiagnostic, requestStarted: Date?,
                          requestSent: Date?, responseStarted: Date?) {
        guard provider == .openAI else { return }
        lock.lock(); defer { lock.unlock() }
        openAIHTTP = value
        for (phase, date) in [(TranslationTracePhase.httpRequestStarted, requestStarted),
                              (.httpRequestSent, requestSent), (.httpResponseStarted, responseStarted)] {
            if let date {
                let milliseconds = date.timeIntervalSince(startedAt) * 1000
                if milliseconds >= 0 { phases[phase.rawValue] = milliseconds }
            }
        }
    }
    func openAIMetricsCollected() {
        lock.lock()
        openAIMetricsReady = true
        lock.unlock()
        publishLateOpenAIMetrics()
    }

    func openAIPersistenceQueued(_ record: TranslationTimingRecord) {
        guard record.provider == .openAI, record.openAIHTTP == nil else { return }
        lock.lock()
        openAIPersistedWithoutMetrics = true
        lock.unlock()
        publishLateOpenAIMetrics()
    }

    private func publishLateOpenAIMetrics() {
        lock.lock()
        let shouldPublish = openAIMetricsReady && openAIPersistedWithoutMetrics
        if shouldPublish { openAIPersistedWithoutMetrics = false }
        lock.unlock()
        if shouldPublish { TranslationDiagnostics.mergeLateOpenAINetwork(finish(status: .succeeded)) }
    }

    func recordOpenAIResponse(_ value: OpenAIResponseDiagnostic, status: String? = nil) {
        guard provider == .openAI else { return }
        lock.lock(); defer { lock.unlock() }
        openAIResponse = value
        openAIPerformance?.responseStatus = status
    }
    func recordGeminiSurface(_ surface: FirebaseGeminiTranslationProvider.Surface) {
        lock.lock(); defer { lock.unlock() }
        geminiSurface = surface.rawValue
    }
    func recordGeminiCallMode(_ mode: GeminiCallMode) {
        lock.lock(); defer { lock.unlock() }
        geminiCallMode = mode
    }
    @discardableResult public func finish(status: TranslationTraceStatus) -> TranslationTimingRecord {
        lock.lock(); defer { lock.unlock() }
        let correction = geminiCorrectionStatus ??
            (phases[TranslationTracePhase.geminiEchoCorrectionStarted.rawValue] != nil && status == .cancelled ? .cancelled : nil)
        let legacyUsage: GeminiTokenUsage?
        if let usage = geminiUsageMetadata, usage.metadataComplete == true,
           let prompt = usage.prompt, let output = usage.output, let thinking = usage.thinking, let total = usage.total {
            legacyUsage = .init(prompt: prompt, output: output, thinking: thinking, total: total, responses: usage.responses)
        } else { legacyUsage = nil }
        return TranslationTimingRecord(requestID: requestID, provider: provider, recordedAt: Date(), status: status,
                                       elapsedMilliseconds: phases, connectionMilliseconds: connectionDuration, modelID: model, keyboardWriteMilliseconds: nil,
                                       httpStatus: httpStatus, serviceRequestID: serviceRequestID,
                                       startedAt: startedAt, finishedMilliseconds: elapsed(),
                                       requestedParameters: requested, reportedParameters: reported, appleLocal: appleLocal,
                                       geminiUsage: legacyUsage, geminiUsageMetadata: geminiUsageMetadata, geminiSurface: geminiSurface, geminiCallMode: geminiCallMode,
                                       geminiCorrectionStatus: correction, candidate: candidate, openAIHTTP: openAIHTTP,
                                       openAIResponse: openAIResponse, openAIPerformance: openAIPerformance,
                                       hostReplacement: hostReplacement, openAIRequestAttempts: openAIRequestAttempts)
    }
}
public enum TranslationDiagnostics {
    private static let openAIWrites = DispatchQueue(label: "aict.openai.diagnostics", qos: .utility)
    static func persist(_ record: TranslationTimingRecord, trace: TranslationTrace? = nil) {
        if record.provider == .openAI {
            openAIWrites.async { try? save(record) }
            trace?.openAIPersistenceQueued(record)
        } else { try? save(record) }
    }

    // URLSession can report transaction metrics after the stream already
    // produced a verified result. Merge only network fields, with no new row
    // and no changes to the terminal status or end-to-end measurement.
    static func mergeLateOpenAINetwork(_ metrics: TranslationTimingRecord) {
        openAIWrites.async {
            guard let store = try? SharedStore.live() else { return }
            try? mergeOpenAINetwork(metrics, store: store)
        }
    }

    static func mergeOpenAINetwork(_ metrics: TranslationTimingRecord, store: SharedStore) throws {
        let networkPhases: [TranslationTracePhase] = [
            .dnsStarted, .dnsEnded, .connectStarted, .connectEnded, .tcpStarted, .tcpEnded,
            .tlsStarted, .tlsEnded, .httpRequestStarted, .httpRequestSent, .httpResponseStarted
        ]
        try withLock(store: store) {
            var records = try loadUnlocked(store: store)
            guard let index = records.firstIndex(where: {
                $0.requestID == metrics.requestID && $0.provider == .openAI
            }) else { return }
            records[index].openAIHTTP = metrics.openAIHTTP
            records[index].connectionMilliseconds = metrics.connectionMilliseconds
            records[index].openAIPerformance?.httpProtocol = metrics.openAIPerformance?.httpProtocol
            records[index].openAIPerformance?.network = metrics.openAIPerformance?.network
            records[index].openAIPerformance?.networkSource = metrics.openAIPerformance?.networkSource
            for phase in networkPhases {
                records[index].elapsedMilliseconds[phase.rawValue] = metrics.elapsedMilliseconds[phase.rawValue]
            }
            try saveUnlocked(records, store: store)
        }
    }

    public static func save(_ record: TranslationTimingRecord, store: SharedStore? = nil) throws {
        let store = try store ?? SharedStore.live()
        try withLock(store: store) {
            if record.provider == .openAI, let cutoff = try? Data(contentsOf: clearURL(store)),
               let time = try? JSONDecoder().decode(Date.self, from: cutoff),
               (record.startedAt ?? record.recordedAt) <= time { return }
            var records = try loadUnlocked(store: store)
            records.removeAll { $0.requestID == record.requestID || Date().timeIntervalSince($0.recordedAt) > 86_400 }
            records.append(record)
            try saveUnlocked(Array(records.suffix(32)), store: store)
        }
    }
    public static func recent(store: SharedStore? = nil) throws -> [TranslationTimingRecord] {
        let store = try store ?? SharedStore.live()
        return try withLock(store: store) { try loadUnlocked(store: store).filter { Date().timeIntervalSince($0.recordedAt) <= 86_400 } }
    }
    private static func clearURL(_ store: SharedStore) -> URL {
        store.directory.appendingPathComponent("openai-diagnostics-cleared.json")
    }
    static func clearOpenAI(store: SharedStore? = nil) throws {
        let store = try store ?? SharedStore.live()
        try withLock(store: store) {
            let remaining = try loadUnlocked(store: store).filter { $0.provider != .openAI }
            let data = try JSONEncoder().encode(Date())
            try localWrite(data, to: clearURL(store))
            try saveUnlocked(remaining, store: store)
        }
    }
    static func markPreviewPresented(requestID: UUID, at: Date, store: SharedStore? = nil) throws {
        let store = try store ?? SharedStore.live()
        try withLock(store: store) {
            var records = try loadUnlocked(store: store)
            let phase = TranslationTracePhase.previewPresented.rawValue
            guard let index = records.firstIndex(where: { $0.requestID == requestID && $0.status == .succeeded }),
                  records[index].elapsedMilliseconds[phase] == nil,
                  let started = records[index].startedAt, let available = records[index].availableMilliseconds else { return }
            let presented = at.timeIntervalSince(started) * 1000
            guard presented >= available, presented - available <= 60_000 else { return }
            records[index].elapsedMilliseconds[phase] = presented
            try saveUnlocked(records, store: store)
        }
    }
    public static func markKeyboardFilled(requestID: UUID, insertionMilliseconds: Double, store: SharedStore? = nil) throws {
        let store = try store ?? SharedStore.live()
        try withLock(store: store) {
            var records = try loadUnlocked(store: store)
            guard let index = records.firstIndex(where: { $0.requestID == requestID }) else { return }
            let old = records[index]
            // Confirmation includes deliberate user review time; never call this network latency.
            if let finished = old.finishedMilliseconds {
                records[index].elapsedMilliseconds[TranslationTracePhase.keyboardFilled.rawValue] =
                    finished + max(0, Date().timeIntervalSince(old.recordedAt) * 1000)
            }
            records[index].keyboardWriteMilliseconds = insertionMilliseconds.isFinite && insertionMilliseconds >= 0 ? insertionMilliseconds : nil
            try saveUnlocked(records, store: store)
        }
    }
    private static func saveUnlocked(_ records: [TranslationTimingRecord], store: SharedStore) throws {
        let data = try JSONEncoder().encode(records)
        let url = store.directory.appendingPathComponent("translation-timings.json")
        guard data.count <= 200_000 else { throw TranslationFailure.unavailable("耗时记录暂不可用。") }
        try localWrite(data, to: url)
    }
    private static func localWrite(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
        var destination = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try destination.setResourceValues(values)
    }
    private static func loadUnlocked(store: SharedStore) throws -> [TranslationTimingRecord] {
        let url = store.directory.appendingPathComponent("translation-timings.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        guard data.count <= 200_000 else { throw TranslationFailure.unavailable("耗时记录暂不可用。") }
        return try JSONDecoder().decode([TranslationTimingRecord].self, from: data)
    }
    private static func withLock<T>(store: SharedStore, _ body: () throws -> T) throws -> T {
        let fd = open(store.directory.appendingPathComponent("timings.lock").path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw TranslationFailure.noSharedContainer }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw TranslationFailure.noSharedContainer }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}

enum OpenAIDiagnosticTimeline {
    struct Entry: Sendable, Identifiable {
        let phase: TranslationTracePhase
        let title: String
        var id: String { phase.rawValue }
    }

    static let entries: [Entry] = [
        .init(phase: .userClicked, title: "点击翻译"),
        .init(phase: .inputSafetyChecked, title: "读入原文与安全校验完成"),
        .init(phase: .credentialRead, title: "读取 API Key 完成"),
        .init(phase: .requestBodyReady, title: "Prompt 与请求体构造完成"),
        .init(phase: .networkStarted, title: "开始 URLSession 请求"),
        .init(phase: .dnsStarted, title: "DNS 开始"),
        .init(phase: .dnsEnded, title: "DNS 结束"),
        .init(phase: .connectStarted, title: "建连开始（系统范围）"),
        .init(phase: .connectEnded, title: "建连结束（系统范围）"),
        .init(phase: .tcpStarted, title: "TCP 开始"),
        .init(phase: .tcpEnded, title: "TCP 结束（TLS 开始或连接就绪）"),
        .init(phase: .tlsStarted, title: "TLS 开始"),
        .init(phase: .tlsEnded, title: "TLS 结束"),
        .init(phase: .httpRequestStarted, title: "HTTP 开始上传"),
        .init(phase: .httpRequestSent, title: "HTTP 上传完成"),
        .init(phase: .httpResponseStarted, title: "HTTP 首字节（系统）"),
        .init(phase: .headersReceived, title: "HTTP 头交给 App"),
        .init(phase: .firstResponseByte, title: "首批正文到达（AsyncBytes 首字节）"),
        .init(phase: .firstParserChunk, title: "首个数据块交给 SSE 解析器"),
        .init(phase: .firstSSEEvent, title: "首个完整 SSE 事件"),
        .init(phase: .firstOpenAITextDelta, title: "首个非空译文 delta"),
        .init(phase: .lastOpenAITextDelta, title: "最后一个非空译文 delta"),
        .init(phase: .openAICompletionEvent, title: "response.completed"),
        .init(phase: .translationValidated, title: "完整译文校验完成"),
        .init(phase: .keyboardDelivered, title: "交给键盘"),
        .init(phase: .replacementStarted, title: "开始原位替换"),
        .init(phase: .replacementEnded, title: "原位替换结束"),
        .init(phase: .translationAvailable, title: "完整译文可用")
    ]

    struct Interval: Identifiable {
        let title: String
        let start: TranslationTracePhase
        let end: TranslationTracePhase
        var id: String { end.rawValue + start.rawValue }
        func duration(_ record: TranslationTimingRecord) -> Double? {
            guard let a = record.elapsedMilliseconds[start.rawValue],
                  let b = record.elapsedMilliseconds[end.rawValue], b >= a else { return nil }
            return b - a
        }
    }

    static let intervals: [Interval] = [
        .init(title: "DNS", start: .dnsStarted, end: .dnsEnded),
        .init(title: "TCP", start: .tcpStarted, end: .tcpEnded),
        .init(title: "TLS", start: .tlsStarted, end: .tlsEnded),
        .init(title: "系统建连（含 TLS）", start: .connectStarted, end: .connectEnded),
        .init(title: "请求上传", start: .httpRequestStarted, end: .httpRequestSent),
        .init(title: "上传完成 → 等待 HTTP 首字节", start: .httpRequestSent, end: .httpResponseStarted),
        .init(title: "HTTP 首字节 → 首段译文", start: .httpResponseStarted, end: .firstOpenAITextDelta),
        .init(title: "响应头后等待首个 SSE", start: .headersReceived, end: .firstSSEEvent),
        .init(title: "SSE 开始后等待有效译文", start: .firstSSEEvent, end: .firstOpenAITextDelta),
        .init(title: "译文流式输出", start: .firstOpenAITextDelta, end: .lastOpenAITextDelta),
        .init(title: "最后译文后等待完成事件", start: .lastOpenAITextDelta, end: .openAICompletionEvent),
        .init(title: "首段译文 → 完成事件", start: .firstOpenAITextDelta, end: .openAICompletionEvent),
        .init(title: "完成事件 → 完整译文校验", start: .openAICompletionEvent, end: .translationValidated),
        .init(title: "本地输入与凭证准备", start: .userClicked, end: .networkStarted),
        .init(title: "校验结束 → 交给键盘", start: .translationValidated, end: .keyboardDelivered),
        .init(title: "原位替换", start: .replacementStarted, end: .replacementEnded)
    ]

    static func longest(_ record: TranslationTimingRecord) -> (title: String, ms: Double)? {
        intervals.filter {
            $0.start != .httpResponseStarted && $0.start != .tcpStarted && $0.start != .tlsStarted &&
            !($0.start == .firstOpenAITextDelta && $0.end == .openAICompletionEvent)
        }.compactMap { interval in interval.duration(record).map { (interval.title, $0) } }
            .max { $0.1 < $1.1 }
    }

    static func failureStage(_ record: TranslationTimingRecord) -> String? {
        guard record.status != .succeeded else { return nil }
        let reached = Set(record.elapsedMilliseconds.keys)
        if reached.contains("replacementEnded") || reached.contains("replacementStarted") { return "原位替换" }
        if reached.contains("translationValidated") { return "结果交付／范围复核" }
        if reached.contains("openAICompletionEvent") { return "完整译文校验" }
        if reached.contains("firstOpenAITextDelta") { return "译文流／完成事件" }
        if reached.contains("firstSSEEvent") { return "等待有效译文" }
        if reached.contains("headersReceived") {
            if let code = record.httpStatus, !(200..<300).contains(code) { return "HTTP 响应" }
            return "等待首个 SSE"
        }
        if reached.contains("httpResponseStarted") { return "HTTP 首字节后等待响应头交付" }
        if reached.contains("httpRequestSent") { return "等待 HTTP 首字节或响应头" }
        if reached.contains("httpRequestStarted") { return "请求上传" }
        if reached.contains("networkStarted") { return "网络准备／建连（具体阶段未知）" }
        if reached.contains("credentialRead") { return "请求体构造" }
        return "输入校验／凭证准备"
    }

    static func export(_ records: [TranslationTimingRecord]) throws -> Data {
        let result = records.filter { $0.provider == .openAI }.suffix(20).map { record -> [String: Any] in
            let info = record.openAIPerformance
            let response = record.openAIResponse
            let http = record.openAIHTTP
            let notProvided = "NOT_PROVIDED"
            let na = "N/A"
            func provided(_ value: Any?) -> Any { value ?? notProvided }
            func system(_ value: Any?) -> Any { value ?? na }
            let phases = Dictionary(uniqueKeysWithValues: entries.map { entry in
                let value: Any = record.elapsedMilliseconds[entry.id].map { $0 as Any } ?? na
                return (entry.id, value)
            })
            let elapsed = Dictionary(uniqueKeysWithValues: intervals.map { interval in
                let value: Any = interval.duration(record).map { $0 as Any } ?? na
                return (interval.id, value)
            })
            let requestID = record.serviceRequestID.flatMap {
                $0.range(of: #"^req_[A-Za-z0-9_-]{1,100}$"#, options: .regularExpression) != nil ? $0 : nil
            }
            let diagnostics: [String: Any] = [
                "requestedModel": provided(record.modelID),
                "returnedModel": provided(info?.returnedModel),
                "responseStatus": provided(info?.responseStatus),
                "requestedServiceTier": provided(info?.requestedTier),
                "returnedServiceTier": provided(response?.serviceTier),
                "inputTokens": provided(response?.inputTokens),
                "outputTokens": provided(response?.outputTokens),
                "reasoningTokens": provided(response?.reasoningTokens),
                "sseEvents": provided(info?.sseEvents),
                "openai-processing-ms": provided(info?.processingMilliseconds),
                "server-timing-ms": provided(info?.serverTiming),
                "httpStatus": provided(record.httpStatus),
                "x-request-id": provided(requestID)
            ]
            return [
                "build": provided(info?.build), "traceID": record.requestID.uuidString,
                "timestamp": ISO8601DateFormatter().string(from: record.startedAt ?? record.recordedAt),
                "surface": provided(info?.surface?.rawValue), "status": record.status.rawValue,
                "networkType": system(info?.network?.rawValue), "networkSource": system(info?.networkSource),
                "httpProtocol": system(info?.httpProtocol), "connectionReused": system(http?.connectionReused),
                "httpTransactions": system(http?.transactionCount), "apiAttempts": provided(record.openAIRequestAttempts),
                "hostReplacementAttempts": provided(record.hostReplacement?.attempts),
                "hostReplacementFailure": provided(record.hostReplacement?.reason?.rawValue),
                "errorType": provided(info?.failure), "failureStage": provided(failureStage(record)),
                "longestObservedStage": provided(longest(record)?.title),
                "longestObservedStageMs": system(longest(record)?.ms),
                "phasesMs": phases, "intervalsMs": elapsed, "response": diagnostics,
                "totalMs": provided(record.finishedMilliseconds)
            ]
        }
        return try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "records": result], options: [.prettyPrinted, .sortedKeys])
    }
}
