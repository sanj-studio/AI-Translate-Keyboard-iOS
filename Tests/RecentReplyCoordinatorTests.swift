import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// Memory-only receiver contracts. Public injected text/model boundary fixtures;
/// NOT system clipboard permission, actual keyboard touch or real translation.
@MainActor struct RecentReplyCoordinatorTests {
    @MainActor private final class Fixture {
        var settings = TranslationSettings()
        var now = Date(timeIntervalSince1970: 40_000)
        var access = true
        init() { settings.keyboardDirectTranslation = true }
        func receiver(_ gate: Gate) -> RecentReplyCoordinator {
            .init(settings: { self.settings }, fullAccess: { self.access }, now: { self.now },
                  translate: { try await gate.wait($0) })
        }
    }
    @MainActor private final class Gate {
        var requests: [TranslationRequest] = []
        var continuation: CheckedContinuation<TranslationResult, any Error>?
        func wait(_ request: TranslationRequest) async throws -> TranslationResult {
            requests.append(request)
            return try await withCheckedThrowingContinuation { continuation = $0 }
        }
        func reply(_ text: String = "你好", id: UUID? = nil) throws {
            let request = try #require(requests.last)
            let value = try TranslationResult(requestID: id ?? request.id, text: text, provider: "OFFLINE_BOUNDARY_FIXTURE_ONLY")
            continuation?.resume(returning: value); continuation = nil
        }
        func fail(_ error: any Error) { continuation?.resume(throwing: error); continuation = nil }
    }
    private func settle(_ predicate: () -> Bool) async {
        for _ in 0..<10_000 { if predicate() { return }; await Task.yield() }
        #expect(predicate(), "Deterministic task did not reach expected state")
    }
    private func paste(_ text: String, into model: RecentReplyCoordinator) throws {
        let token = try #require(model.beginPaste()); model.acceptPaste(text: text, token: token)
    }
    private func prepared(_ f: Fixture, _ gate: Gate, text: String = "สวัสดี") throws -> RecentReplyCoordinator {
        let model = f.receiver(gate); model.activate(); try paste(text, into: model); return model
    }

    @Test func enteringAndReloadingNeverLoadOldOCRCacheOrSubmitTranslation() async throws {
        let f = Fixture(), gate = Gate()
        let model = f.receiver(gate)
        model.activate(); model.reload(); model.reload(); model.translate()
        #expect(model.sourceText.isEmpty && model.translatedText.isEmpty && !model.canTranslate)
        #expect(model.notice.contains("粘贴") && gate.requests.isEmpty)
        model.deactivate(); #expect(model.beginPaste() == nil)
    }
    @Test func oneNativeDeliveryStartsOneRequestAndNewDeliveryReplacesBothCards() async throws {
        let f = Fixture(), gate = Gate()
        let model = f.receiver(gate); model.activate()
        let thai = "สวัสดี 😊\nGood morning"
        let first = model.nativePasteEpoch
        #expect(model.receiveAndTranslate([thai], epoch: first))
        #expect(!model.receiveAndTranslate([thai], epoch: first))
        await settle { gate.requests.count == 1 }
        #expect(gate.requests.first?.source == thai)
        #expect(gate.requests.first?.settings.source == .automatic && gate.requests.first?.settings.target == .chinese)
        try gate.reply("你好 😊\n早上好"); await settle { !model.working }
        #expect(model.sourceText == thai && model.translatedText == "你好 😊\n早上好")

        #expect(model.receiveAndTranslate(["Good morning"], epoch: model.nativePasteEpoch))
        #expect(model.sourceText == "Good morning" && model.translatedText.isEmpty)
        await settle { gate.requests.count == 2 }
        try gate.reply("早上好"); await settle { !model.working }
        #expect(model.sourceText == "Good morning" && model.translatedText == "早上好")
    }
    @Test func quickReceiveRejectsEmptyOversizeAndChangedHostBeforeSubmitting() async throws {
        let f = Fixture(), gate = Gate()
        let model = f.receiver(gate); model.activate()
        var isCurrent = true
        model.scopeIsCurrent = { isCurrent }
        #expect(model.receiveAndTranslate([], epoch: model.nativePasteEpoch))
        #expect(model.receiveAndTranslate([" \n "], epoch: model.nativePasteEpoch))
        #expect(model.receiveAndTranslate([String(repeating: "ก", count: TranslationRequest.maxCharacters + 1)], epoch: model.nativePasteEpoch))
        #expect(model.tooLong && model.translatedText.isEmpty && gate.requests.isEmpty)
        let oldEpoch = model.nativePasteEpoch
        isCurrent = false
        #expect(!model.receiveAndTranslate(["Hello"], epoch: oldEpoch))
        model.resetForSessionChange(); isCurrent = true
        #expect(!model.receiveAndTranslate(["Hello"], epoch: oldEpoch))
        #expect(model.sourceText.isEmpty && gate.requests.isEmpty)

        #expect(model.receiveAndTranslate(["Hello"], epoch: model.nativePasteEpoch))
        await settle { gate.requests.count == 1 }
        isCurrent = false
        model.resetForSessionChange()
        try gate.reply(); for _ in 0..<20 { await Task.yield() }
        #expect(model.sourceText.isEmpty && model.translatedText.isEmpty && !model.working)
    }
    #if SWIFT_PACKAGE
    @Test func unavailableGeminiDoesNotFallBackToChatGPT() async throws {
        let fixture = Fixture()
        fixture.settings.selectedProvider = .gemini
        fixture.now = Date()
        let model = RecentReplyCoordinator(settings: { fixture.settings }, fullAccess: { true }, now: { fixture.now })
        model.activate()
        try paste("สวัสดี", into: model)
        model.translate()
        await settle { !model.working }
        #expect(model.notice.contains("Firebase Gemini 配置"))
        #expect(model.sourceText == "สวัสดี" && model.translatedText.isEmpty)
    }
    #endif

    @Test func explicitPasteKeepsExactTextAndOnlyTranslateTapSubmitsAutoReceiveDirection() async throws {
        let f = Fixture(), gate = Gate(); f.settings.receiveTarget = .english; f.settings.receiveSource = .thai
        let original = "  สวัสดี\nLINE 9:30 🙂  "
        let model = try prepared(f, gate, text: original)
        #expect(model.sourceText == original && model.canTranslate && gate.requests.isEmpty)
        model.translate(); model.translate(); await settle { gate.requests.count == 1 }
        let request = try #require(gate.requests.first)
        #expect(request.source == original && request.settings.source == .automatic && request.settings.target == .english)
        #expect(request.sourceIsOCR == false)
        try gate.reply("  Hello\nLINE 9:30 🙂  "); await settle { !model.working }
        #expect(model.sourceText == original && model.translatedText.contains("Hello") && !model.canTranslate)
        model.translate(); await Task.yield(); #expect(gate.requests.count == 1)
    }
    @Test func explicitRetranslateRunsOneFreshRequestAndDoubleTapDoesNotDuplicate() async throws {
        let f = Fixture(), gate = Gate(); let model = try prepared(f, gate)
        model.translate(); await settle { gate.requests.count == 1 }; try gate.reply(); await settle { !model.working }
        model.retranslate(); model.retranslate(); await settle { gate.requests.count == 2 }
        #expect(gate.requests[0].id != gate.requests[1].id && model.translatedText.isEmpty)
        try gate.reply("您好"); await settle { !model.working }; #expect(model.translatedText == "您好")
    }
    @Test func receivingTargetSwitchPreservesOriginalInvalidatesOldResultAndNeedsExplicitTranslate() async throws {
        let f = Fixture(), gate = Gate(); let model = try prepared(f, gate)
        model.translate(); await settle { gate.requests.count == 1 }; try gate.reply(); await settle { !model.working }
        let sendTarget = f.settings.target
        f.settings.receiveTarget = .japanese; model.applyReceiveSettings(f.settings)
        #expect(model.targetLanguageName == "日语" && model.sourceText == "สวัสดี" && model.translatedText.isEmpty)
        #expect(gate.requests.count == 1 && f.settings.target == sendTarget)
        model.translate(); await settle { gate.requests.count == 2 }
        #expect(gate.requests[1].settings.source == .automatic && gate.requests[1].settings.target == .japanese)
        try gate.reply("こんにちは"); await settle { !model.working }
        #expect(model.translatedText == "こんにちは")
    }
    @Test func clearAndRePasteInvalidateLateResultsEvenWhenCredentialShapedOriginalIsIdentical() async throws {
        for clear in [false, true] {
            let f = Fixture(), gate = Gate(); let model = try prepared(f, gate, text: "PIN: 1234")
            model.translate(); await settle { gate.requests.count == 1 }
            if clear { model.clear() } else { try paste("PIN: 1234", into: model) }
            try gate.reply(); for _ in 0..<20 { await Task.yield() }
            #expect(model.translatedText.isEmpty && !model.working)
            #expect(model.sourceText == (clear ? "" : "PIN: 1234"))
        }
    }
    @Test func cancelledPasteAndModeExitRejectLateProviderCallbacksWithoutLosingCredentialShapedOriginal() throws {
        let f = Fixture(), gate = Gate(); let model = try prepared(f, gate, text: "验证码：123456")
        let cancelled = try #require(model.beginPaste()); model.cancelPaste(token: cancelled)
        model.acceptPaste(text: "SHOULD_NOT_APPEAR", token: cancelled)
        #expect(model.sourceText == "验证码：123456")
        let left = try #require(model.beginPaste()); model.deactivate(); model.acceptPaste(text: "SHOULD_NOT_APPEAR", token: left)
        model.activate(); #expect(model.sourceText == "验证码：123456" && model.translatedText.isEmpty)
    }
    @Test func rejectedEmptyNonTextAndDeniedOrFailedPasteKeepPreviousOriginalClearlyLabelled() throws {
        let f = Fixture(), gate = Gate(); let model = try prepared(f, gate)
        for failure: RecentPasteFailure in [.emptyOrNonText, .multipleItems, .unavailable, .tooLong, .timedOut] {
            let token = try #require(model.beginPaste()); model.failPaste(token: token, failure: failure)
            #expect(model.sourceText == "สวัสดี" && model.translatedText.isEmpty && !model.pasting)
            #expect(model.notice.contains("上一条原文"))
        }
        let token = try #require(model.beginPaste()); model.acceptPaste(text: " \n ", token: token)
        #expect(model.sourceText == "สวัสดี" && model.notice.contains("没有可粘贴"))
    }
    @Test func overTranslationLimitDisplaysWholeTextWithoutTruncationAndBlocksRequests() throws {
        let f = Fixture(), gate = Gate(); let model = f.receiver(gate); model.activate()
        let tooLong = String(repeating: "ก", count: TranslationRequest.maxCharacters + 1)
        try paste(tooLong, into: model)
        #expect(model.sourceText == tooLong && model.tooLong && !model.canTranslate && !model.canRetranslate)
        model.translate(); #expect(gate.requests.isEmpty && model.notice.contains("未截断"))
        try paste(String(repeating: "ก", count: RecentReplyCoordinator.maximumDisplayCharacters + 1), into: model)
        #expect(model.sourceText == tooLong && model.notice.contains("未载入或截断"))
    }
    @Test func expiringPreviousMessageDoesNotDiscardANewInFlightPaste() throws {
        let f = Fixture(), gate = Gate(), model = try prepared(f, gate, text: "PUBLIC_PREVIOUS")
        f.now = f.now.addingTimeInterval(RecentReplyCoordinator.lifetime - 1)
        let token = try #require(model.beginPaste())
        f.now = f.now.addingTimeInterval(2)
        model.reload()
        #expect(model.sourceText.isEmpty && model.translatedText.isEmpty && model.pasting)
        model.acceptPaste(text: "PUBLIC_FRESH\nพรุ่งนี้เจอกัน", token: token)
        #expect(model.sourceText == "PUBLIC_FRESH\nพรุ่งนี้เจอกัน" && !model.pasting)
        #expect(model.canTranslate && gate.requests.isEmpty)
    }
    @Test func expiryDuringRequestRemovesOriginalAndRejectsSuccess() async throws {
        let f = Fixture(), gate = Gate(); let model = try prepared(f, gate)
        model.translate(); await settle { gate.requests.count == 1 }
        f.now = f.now.addingTimeInterval(RecentReplyCoordinator.lifetime + 1)
        try gate.reply(); await settle { !model.working }
        #expect(model.sourceText.isEmpty && model.translatedText.isEmpty && model.notice.contains("过期"))
    }
    @Test func targetChangePermissionRevocationAndModeExitFencePendingModelResponse() async throws {
        for event in ["target", "access", "mode"] {
            let f = Fixture(), gate = Gate(); let model = try prepared(f, gate)
            model.translate(); await settle { gate.requests.count == 1 }
            switch event { case "target": f.settings.receiveTarget = .english; case "access": f.access = false; default: model.deactivate() }
            try gate.reply(); for _ in 0..<20 { await Task.yield() }
            #expect(model.translatedText.isEmpty && model.sourceText == "สวัสดี")
        }
    }
    @Test func authenticationNetworkAndUnknownFailureNeverLoseSourceOrReflectUntrustedText() async throws {
        struct Unknown: LocalizedError { var errorDescription: String? { "PRIVATE_URL_CREDENTIAL_FIXTURE" } }
        let errors: [any Error] = [SIWCFailure.authenticationRequired, URLError(.notConnectedToInternet), Unknown()]
        for error in errors {
            let f = Fixture(), gate = Gate(); let model = try prepared(f, gate)
            model.translate(); await settle { gate.requests.count == 1 }; gate.fail(error); await settle { !model.working }
            #expect(model.sourceText == "สวัสดี" && model.translatedText.isEmpty && model.canTranslate)
            #expect(!model.notice.contains("PRIVATE_URL") && model.notice.contains("原文保留"))
        }
    }
    @Test func wrongIDAndForeignEchoDoNotBecomeSuccessfulChinese() async throws {
        for wrongID in [false, true] {
            let f = Fixture(), gate = Gate(); let model = try prepared(f, gate)
            model.translate(); await settle { gate.requests.count == 1 }
            try gate.reply(wrongID ? "你好" : "สวัสดี", id: wrongID ? UUID() : nil); await settle { !model.working }
            #expect(model.translatedText.isEmpty && model.sourceText == "สวัสดี")
        }
    }
    @Test func userInitiatedTranslationSubmitsCredentialShapedTextWithoutChangingTheOriginal() async throws {
        let sources = UserInitiatedTranslationFixtures.credentialShapedSources + ["普通文本"]

        for source in sources {
            let f = Fixture(), gate = Gate()
            let model = try prepared(f, gate, text: source)
            #expect(model.sourceText == source && gate.requests.isEmpty)

            model.translate()
            await settle { gate.requests.count == 1 }
            #expect(gate.requests.first?.source == source)
            #expect(model.sourceText == source)

            try gate.reply("OFFLINE_TRANSLATION_RESULT")
            await settle { !model.working }
            #expect(model.sourceText == source)
        }
    }
}
