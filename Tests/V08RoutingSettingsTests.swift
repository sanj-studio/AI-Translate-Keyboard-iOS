import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct V08RoutingSettingsTests {
    @Test func oldSettingsMigrateWithoutChangingSendOrChatGPTPermission() throws {
        let original = Data(#"{"source":{"code":"zh-Hans","name":"中文"},"target":{"code":"vi","name":"越南语"},"tone":"polite","keyboardDirectTranslation":true,"recentTargetCodes":["vi","th"],"favoriteTargetCodes":["th","en","ja"]}"#.utf8)
        let value = try JSONDecoder().decode(TranslationSettings.self, from: original)
        #expect(value.source == .chinese && value.target == .vietnamese && value.tone == .polite)
        #expect(value.keyboardDirectTranslation && value.selectedProvider == .chatGPT)
        #expect(value.providerConfigurations.isEmpty)
        #expect(value.receiveSource == .automatic && value.receiveTarget == .chinese && value.receiveTone == .natural)
        #expect(try JSONDecoder().decode(TranslationSettings.self, from: JSONEncoder().encode(value)) == value)
    }
    @Test func serviceAndModelChangesFencePendingTranslationWithoutAffectingSource() throws {
        var settings = TranslationSettings()
        let request = try TranslationRequest(source: "明天 9:30 见。", settings: settings)
        settings.receiveTarget = .japanese
        #expect(!SelectedProviderSafety.sendConfigurationChanged(from: request.settings, to: settings))
        try SelectedProviderSafety.validate(request, current: settings)
        var sendChanged = settings; sendChanged.target = .english
        #expect(SelectedProviderSafety.sendConfigurationChanged(from: settings, to: sendChanged))
        settings.selectedProvider = .gemini
        #expect(throws: CancellationError.self) { try SelectedProviderSafety.validate(request, current: settings) }
        settings.selectedProvider = .chatGPT
        settings.providerConfigurations[AIProviderID.chatGPT.rawValue] = .init(modelID: "official-selected-model")
        #expect(throws: CancellationError.self) { try SelectedProviderSafety.validate(request, current: settings) }
        #expect(request.source == "明天 9:30 见。")
    }
    @Test func insertionFenceCoversProviderChangesAndKeepsDraft() throws {
        let draft = KeyboardDraftBuffer(committedText: "你好")
        var settings = TranslationSettings()
        let point = KeyboardInsertionPoint(snapshot: .init(documentID: UUID(), before: "原有文字", selected: nil, after: "后文"), hasText: true)
        var flow = try KeyboardDraftTranslation(draft: draft, settings: settings, point: point)
        try flow.receive(TranslationResult(requestID: flow.request.id, text: "public fixture", provider: "TEST_ONLY"))
        settings.selectedProvider = .grok
        #expect(flow.decision(draft: draft, settings: settings, point: point) != .allowed)
        #expect(draft.committedText == "你好")
    }
    @Test func diagnosticRecordsAreContentFreeAndAbsentTimesRemainUnknown() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aict-v08-timing-test-" + UUID().uuidString)
        let store = try SharedStore(directory: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID(), trace = TranslationTrace(requestID: id, provider: .gemini)
        trace.mark(.requestPrepared); trace.mark(.authorizationReady); trace.mark(.networkStarted)
        var value = trace.finish(status: .failed)
        #expect(value.firstTextMilliseconds == nil && value.responseMilliseconds == nil && value.connectionMilliseconds == nil)
        try TranslationDiagnostics.save(value, store: store)
        trace.mark(.headersReceived); trace.mark(.firstText); trace.mark(.responseCompleted); trace.mark(.parsed)
        trace.mark(.translationAvailable)
        trace.modelParameters(.init(reasoningEffort: "none", verbosity: "low"))
        value = trace.finish(status: .succeeded)
        try TranslationDiagnostics.save(value, store: store)
        let available = try #require(value.availableMilliseconds)
        let started = try #require(value.startedAt)
        try TranslationDiagnostics.markPreviewPresented(requestID: id, at: started.addingTimeInterval((available + 10) / 1000), store: store)
        try TranslationDiagnostics.markPreviewPresented(requestID: id, at: started.addingTimeInterval((available + 20) / 1000), store: store)
        try TranslationDiagnostics.markKeyboardFilled(requestID: id, insertionMilliseconds: 1.25, store: store)
        let records = try TranslationDiagnostics.recent(store: store)
        #expect(records.count == 1 && records[0].keyboardWriteMilliseconds == 1.25)
        let presented = try #require(records[0].elapsedMilliseconds["previewPresented"])
        #expect(abs(presented - available - 10) < 0.01)
        #expect(records[0].requestedParameters == .init(reasoningEffort: "none", verbosity: "low"))
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("translation-timings.json"))) as? [[String: Any]])
        #expect(!object[0].keys.contains("source") && !object[0].keys.contains("translation") && !object[0].keys.contains("credential"))
    }
    @Test func officialStreamDoesNotTreatFailedCompletionOrToolsAsTranslation() throws {
        var failed = ResponsesStream()
        #expect(throws: (any Error).self) { try failed.consume(json: #"{"type":"response.completed","response":{"status":"incomplete"}}"#) }
        var tools = ResponsesStream()
        #expect(throws: (any Error).self) { try tools.consume(json: #"{"type":"response.output_item.added","item":{"type":"web_search_call"}}"#) }
        #expect(!tools.completed)
    }
    @Test func diagnosticMetadataDoesNotPersistKeyPrefixesOrOpaqueKeys() {
        let opaque = "11111111-2222-4333-8444-555555555555"
        let trace = TranslationTrace(requestID: UUID(), provider: .grok)
        trace.protectCredential(opaque)
        trace.selectedModel("xai-public-fixture-not-a-credential")
        trace.http(status: 200, requestID: opaque)
        var result = trace.finish(status: .succeeded)
        #expect(result.modelID == nil && result.serviceRequestID == nil)
        trace.selectedModel("AQ.public-fixture-not-a-credential")
        trace.http(status: 200, requestID: "xai-public-fixture-not-a-credential")
        result = trace.finish(status: .succeeded)
        #expect(result.modelID == nil && result.serviceRequestID == nil)
    }
}
