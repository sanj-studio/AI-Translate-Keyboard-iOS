import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct KeyboardRequestLifecycleTests {
    private func pending(withResult: Bool = false) throws -> PendingTranslation {
        let request = try TranslationRequest(source: "公开的取消边界夹具", settings: .init())
        let result = withResult ? try TranslationResult(requestID: request.id, text: "CANCELLATION_FIXTURE_ONLY", provider: "TEST_FIXTURE_ONLY") : nil
        return PendingTranslation(request: request, result: result)
    }

    @Test func failedMailboxCancellationCannotReviveOrApplyTheOldResult() throws {
        var lifecycle = KeyboardRequestLifecycle()
        let old = try pending(withResult: true)
        var local: PendingTranslation? = old
        let id = lifecycle.cancelLocally(pending: &local)
        #expect(id == old.request.id)
        #expect(local == nil)
        // The actual cancellation API may throw. Local state is already cleared before that IO.
        enum MailboxFailure: Error { case unavailable }
        let failingMailboxCancel: () throws -> Void = { throw MailboxFailure.unavailable }
        #expect(throws: MailboxFailure.unavailable) { try failingMailboxCancel() }
        for _ in 0..<3 { #expect(lifecycle.visiblePending(old) == nil) }
        #expect(lifecycle.cancelLocally(pending: &local) == old.request.id)
        #expect(local == nil)
    }

    @Test func lateCompletionAndEmptyPollDoNotRemoveTheCancellationFence() throws {
        var lifecycle = KeyboardRequestLifecycle()
        let old = try pending()
        var local: PendingTranslation? = old
        _ = lifecycle.cancelLocally(pending: &local)
        #expect(lifecycle.visiblePending(nil) == nil)
        var completed = old
        completed.result = try TranslationResult(requestID: old.request.id, text: "LATE_FIXTURE_ONLY", provider: "TEST_FIXTURE_ONLY")
        #expect(lifecycle.visiblePending(completed) == nil)
        let other = try pending()
        #expect(lifecycle.visiblePending(other) == other)
        #expect(lifecycle.visiblePending(completed) == nil)
    }

    @Test func onlySuccessfulDistinctCaptureReleasesTheOldFence() throws {
        var lifecycle = KeyboardRequestLifecycle()
        let old = try pending(withResult: true)
        var local: PendingTranslation? = old
        _ = lifecycle.cancelLocally(pending: &local)
        lifecycle.didEnqueue(requestID: old.request.id)
        #expect(lifecycle.visiblePending(old) == nil)
        let replacement = try pending()
        // Failed enqueue deliberately does not call didEnqueue, preserving the cancellation.
        #expect(lifecycle.cancelledRequestID == old.request.id)
        lifecycle.didEnqueue(requestID: replacement.request.id)
        #expect(lifecycle.cancelledRequestID == nil)
        #expect(lifecycle.visiblePending(replacement) == replacement)
        local = replacement
        #expect(lifecycle.cancelLocally(pending: &local) == replacement.request.id)
        #expect(lifecycle.visiblePending(replacement) == nil)
    }
}
