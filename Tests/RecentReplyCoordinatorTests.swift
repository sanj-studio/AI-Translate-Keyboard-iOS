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
        var now = Date()
        var access = true
        var hasCredential: ((AIProviderID) -> Bool)?
        init() {
            settings.keyboardDirectTranslation = true
        }
        func receiver(_ gate: Gate) -> RecentReplyCoordinator {
            .init(settings: { self.settings }, fullAccess: { self.access }, now: { self.now },
                  hasCredential: hasCredential,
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

    @Test func receiveTranslationDoesNotDisplayAnAddedSourceLanguageHeader() async throws {
        let fixture = Fixture(), gate = Gate()
        fixture.now = Date()
        fixture.settings.selectedProvider = .gemini
        let source = "พรุ่งนี้เธอจะไปไหน"
        let receiver = try prepared(fixture, gate, text: source)
        receiver.translate()
        await settle { gate.requests.count == 1 }
        try gate.reply("源语言：泰语\n明天你要去哪里？")
        await settle { !receiver.working }
        #expect(receiver.sourceText == source)
        #expect(receiver.translatedText == "明天你要去哪里？")
        #expect(receiver.requestID == gate.requests.first?.id && gate.requests.count == 1)
    }

    @Test func successiveThaiEnglishAndJapanesePastesAlwaysHaveFreshRequestIDsAndNoPreviousResult() async throws {
        let fixture = Fixture(), gate = Gate()
        fixture.now = Date()
        fixture.settings.selectedProvider = .openAI
        fixture.settings.providerConfigurations[AIProviderID.openAI.rawValue] = .init(allowKeyboard: true)
        let samples = [
            ("พรุ่งนี้เธอจะไปไหน", "源语言：泰语\r\n明天你要去哪里？", "明天你要去哪里？"),
            ("อย่าเพิ่งส่งนะ", "翻译结果：先别发哦。", "先别发哦。"),
            ("ฉันจะไปพรุ่งนี้\n\nแล้วโทรหานะ", "中文译文：\n我明天去。\n\n到时候给你打电话哦。", "我明天去。\n\n到时候给你打电话哦。"),
            ("Good morning", "Source language: English\nTranslation: 早上好。", "早上好。"),
            ("また明日", "译文：\n明天见。", "明天见。"),
            ("また明日", "明天见。", "明天见。")
        ]
        let receiver = fixture.receiver(gate)
        receiver.activate()
        var previousIDs = Set<UUID>()
        for (index, sample) in samples.enumerated() {
            #expect(receiver.receiveAndTranslate([sample.0], epoch: receiver.nativePasteEpoch))
            #expect(receiver.translatedText.isEmpty && receiver.sourceText == sample.0)
            await settle { gate.requests.count == index + 1 }
            let request = try #require(gate.requests.last)
            #expect(request.settings.source == .automatic && request.settings.target == .chinese)
            #expect(request.source == sample.0 && previousIDs.insert(request.id).inserted)
            try gate.reply(sample.1)
            await settle { !receiver.working }
            #expect(receiver.requestID == request.id && receiver.translatedText == sample.2)
        }
        #expect(gate.requests.count == samples.count)
    }

    @Test func aLateResultNeverOverridesNewPasteEvenIfTheCancelledProviderReturnsIt() async throws {
        let fixture = Fixture(), oldGate = Gate(), freshGate = Gate()
        fixture.now = Date()
        fixture.settings.selectedProvider = .gemini
        let first = "พรุ่งนี้เธอจะไปไหน", second = "วันนี้ฉันไม่ไป"
        let receiver = RecentReplyCoordinator(settings: { fixture.settings }, fullAccess: { true }, now: { fixture.now },
            translate: { request in
                let gate = request.source == first ? oldGate : freshGate
                return try await gate.wait(request)
            })
        receiver.activate()
        #expect(receiver.receiveAndTranslate([first], epoch: receiver.nativePasteEpoch))
        await settle { oldGate.requests.count == 1 }
        #expect(receiver.receiveAndTranslate([second], epoch: receiver.nativePasteEpoch))
        await settle { freshGate.requests.count == 1 }
        #expect(receiver.sourceText == second && receiver.translatedText.isEmpty)
        try freshGate.reply("源语言：泰语\n译文：我今天不去。")
        await settle { !receiver.working }
        let finalID = try #require(freshGate.requests.first?.id)
        try oldGate.reply("明天你要去哪里？")
        for _ in 0..<30 { await Task.yield() }
        #expect(receiver.sourceText == second && receiver.translatedText == "我今天不去。")
        #expect(receiver.requestID == finalID && oldGate.requests.count == 1 && freshGate.requests.count == 1)
    }

    @Test func metadataWithoutAnyTranslationFailsAndRetainsTheOriginal() async throws {
        let fixture = Fixture(), gate = Gate()
        fixture.now = Date()
        fixture.settings.selectedProvider = .gemini
        let receiver = try prepared(fixture, gate, text: "สวัสดีครับ")
        receiver.translate()
        await settle { gate.requests.count == 1 }
        try gate.reply("源语言：泰语\n中文译文：\n  ")
        await settle { !receiver.working }
        #expect(receiver.translatedText.isEmpty && receiver.requestID == nil)
        #expect(receiver.sourceText == "สวัสดีครับ" && receiver.notice.contains("未返回有效译文"))
        #expect(gate.requests.count == 1)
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
    @Test func missingGeminiKeyFallsBackToLocalAppleTranslationNotAnotherCloudProvider() async throws {
        let fixture = Fixture()
        fixture.settings.selectedProvider = .gemini
        fixture.now = Date()
        let model = RecentReplyCoordinator(settings: { fixture.settings }, fullAccess: { true }, now: { fixture.now })
        model.activate()
        try paste("สวัสดี", into: model)
        model.translate()
        await settle { !model.working }
        #expect(model.notice.contains("Apple 本地翻译") || model.notice.contains("未连接") || model.notice.contains("钥匙串") || model.notice.contains("凭证"))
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
        #expect(request.source == original && request.settings.source == .automatic && request.settings.target == .chinese)
        #expect(request.sourceIsOCR == false)
        try gate.reply("  你好\nLINE 9:30 🙂  "); await settle { !model.working }
        #expect(model.sourceText == original && model.translatedText.contains("你好") && !model.canTranslate)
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
        f.settings.receiveTone = .formal; model.applyReceiveSettings(f.settings)
        #expect(model.targetLanguageName == "中文" && model.sourceText == "สวัสดี" && model.translatedText.isEmpty)
        #expect(gate.requests.count == 1 && f.settings.target == sendTarget)
        model.translate(); await settle { gate.requests.count == 2 }
        #expect(gate.requests[1].settings.source == .automatic && gate.requests[1].settings.target == .chinese && gate.requests[1].settings.tone == .formal)
        try gate.reply("您好"); await settle { !model.working }
        #expect(model.translatedText == "您好")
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
        for event in ["tone", "access", "mode"] {
            let f = Fixture(), gate = Gate(); let model = try prepared(f, gate)
            model.translate(); await settle { gate.requests.count == 1 }
            switch event { case "tone": f.settings.receiveTone = .formal; case "access": f.access = false; default: model.deactivate() }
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
            let f = Fixture(), gate = Gate()
            f.settings.selectedProvider = .gemini
            let model = try prepared(f, gate)
            model.translate(); await settle { gate.requests.count == 1 }
            try gate.reply(wrongID ? "你好" : "源语言：泰语\n译文：   ", id: wrongID ? UUID() : nil); await settle { !model.working }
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

            try gate.reply("已翻译：" + source)
            await settle { !model.working }
            #expect(model.sourceText == source)
        }
    }
    @Test func refineWithGeminiUsesHydrogenOverrideAndReplacesTranslation() async throws {
        let f = Fixture(), gate = Gate()
        f.now = Date()
        f.settings.selectedProvider = .gemini
        f.hasCredential = { $0 == .gemini }
        let model = try prepared(f, gate, text: "สวัสดีครับ")
        #expect(model.showsGeminiRefine)
        #expect(model.canRefineWithGemini)
        model.translate()
        await settle { gate.requests.count == 1 }
        #expect(gate.requests[0].modelOverride == nil)
        try gate.reply("你好（初译）")
        await settle { !model.working }
        #expect(model.translatedText == "你好（初译）")

        model.refineWithGemini()
        await settle { gate.requests.count == 2 }
        #expect(model.refining)
        #expect(model.showsGeminiRefine)
        #expect(!model.canRefineWithGemini)
        #expect(gate.requests[1].modelOverride == RecentReplyCoordinator.refineModelID)
        #expect(gate.requests[1].settings.providerConfiguration.modelID == "gemini-3.5-flash-lite")
        try gate.reply("您好（精译）")
        await settle { !model.working }
        #expect(!model.refining)
        #expect(model.canRefineWithGemini)
        #expect(model.translatedText == "您好（精译）")
    }

    @Test func refineWithGeminiIsDisabledWhenGeminiKeyIsMissingEvenIfSelected() async throws {
        let f = Fixture(), gate = Gate()
        f.now = Date()
        f.settings.selectedProvider = .gemini
        var availableKeys: Set<AIProviderID> = []
        f.hasCredential = { availableKeys.contains($0) }

        let model = try prepared(f, gate, text: "สวัสดีครับ")
        #expect(model.canRetranslate)
        #expect(model.effectiveEngine.isLocal)
        #expect(model.effectiveEngine.fellBackToLocal)
        #expect(!model.showsGeminiRefine)
        #expect(!model.canRefineWithGemini)

        // Translate succeeds via fallback path, but refine must remain blocked without a Gemini key.
        model.translate()
        await settle { gate.requests.count == 1 }
        try gate.reply("你好（本地初译）")
        await settle { !model.working }
        #expect(model.translatedText == "你好（本地初译）")

        model.refineWithGemini()
        await Task.yield()
        #expect(gate.requests.count == 1)
        #expect(!model.refining)
        #expect(model.translatedText == "你好（本地初译）")

        // Having only an OpenAI key must still keep Gemini refine disabled.
        availableKeys = [.openAI]
        model.reload()
        #expect(model.effectiveEngine.isLocal)
        #expect(!model.showsGeminiRefine)
        #expect(!model.canRefineWithGemini)

        // Adding a Gemini key enables refine; revoking it later blocks refine without losing current translation.
        availableKeys = [.gemini]
        model.reload()
        #expect(!model.effectiveEngine.isLocal)
        #expect(model.effectiveEngine.effectiveProvider == .gemini)
        #expect(model.showsGeminiRefine)
        #expect(model.canRefineWithGemini)

        availableKeys = []
        model.refineWithGemini()
        await Task.yield()
        #expect(gate.requests.count == 1)
        #expect(!model.refining)
        #expect(!model.showsGeminiRefine)
        #expect(!model.canRefineWithGemini)
        #expect(model.translatedText == "你好（本地初译）")
    }

    @Test func refineWithGeminiIsDisabledForAppleLocalAndOpenAI() throws {
        for provider in [AIProviderID.appleLocal, .openAI] {
            let f = Fixture(), gate = Gate()
            f.now = Date()
            f.settings.selectedProvider = provider
            // Even if both Gemini and OpenAI keys exist, non-Gemini providers must not expose Gemini refine.
            f.hasCredential = { $0 == .gemini || $0 == .openAI }
            let model = try prepared(f, gate, text: "Good morning")
            #expect(model.canRetranslate)
            #expect(!model.showsGeminiRefine)
            #expect(!model.canRefineWithGemini)
            model.refineWithGemini()
            #expect(!model.refining)
            #expect(gate.requests.isEmpty)
        }
    }

    @Test func refineWithGeminiRequiresConfirmedSourceEvenWhenGeminiKeyIsConfigured() throws {
        let f = Fixture(), gate = Gate()
        f.now = Date()
        f.settings.selectedProvider = .gemini
        f.hasCredential = { $0 == .gemini }
        let model = f.receiver(gate)
        model.activate()
        #expect(model.effectiveEngine.effectiveProvider == .gemini)
        #expect(model.showsGeminiRefine)
        #expect(!model.canRetranslate)
        #expect(!model.canRefineWithGemini)
        model.refineWithGemini()
        #expect(!model.refining && gate.requests.isEmpty)
    }
}
