import Foundation

/// The keyboard's only enabled translation service. Authorization and request
/// validation stay in the existing official transport; this adapter adds no
/// credential persistence, refresh mechanism, fallback provider or retry.
public struct KeyboardOfficialTranslationProvider: TranslationProvider {
    public let displayName = "ChatGPT"
    private let session: ChatGPTUsageSession
    private let authorize: @Sendable () async throws -> Void
    private let event: @Sendable (String, String) -> Void
    private let trace: TranslationTrace?

    public init(session: ChatGPTUsageSession,
                authorize: @escaping @Sendable () async throws -> Void = {},
                event: @escaping @Sendable (String, String) -> Void = { _, _ in }, trace: TranslationTrace? = nil) {
        self.session = session
        self.authorize = authorize
        self.event = event
        self.trace = trace
    }

    public func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        try await OfficialChatGPTTransport.translate(request, session: session,
                                                     event: event, trace: trace, authorize: authorize)
    }
}
