import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct TranslatorCoreTests {
    private func fixture(now: Date = Date()) throws -> (TranslationRequest, TranslationResult, TextSnapshot) {
        let snapshot = TextSnapshot(documentID: UUID(), before: "前文", selected: "今晚一起吃饭吗？🙂", after: "后文")
        let request = try TranslationRequest(source: snapshot.source, settings: .init(), capture: snapshot, now: now)
        let result = try TranslationResult(requestID: request.id, text: "เย็นนี้ไปกินข้าวด้วยกันไหม 🙂", completedAt: now)
        return (request, result, snapshot)
    }
    @Test func exactSelectedTextAllowsOneReplacement() throws {
        let (request, result, snapshot) = try fixture()
        #expect(ReplacementSafety.evaluate(request: request, result: result, current: snapshot) == .allowed)
    }
    @Test func cursorOrSelectionChangeBlocksReplacement() throws {
        let (request, result, snapshot) = try fixture()
        let current = TextSnapshot(documentID: snapshot.documentID, before: "前文今晚", selected: "一起", after: "吃饭吗？🙂后文")
        #expect(ReplacementSafety.evaluate(request: request, result: result, current: current) != .allowed)
    }
    @Test func movingAwayAndBackIsStillInvalidated() throws {
        let (request, result, snapshot) = try fixture()
        #expect(ReplacementSafety.evaluate(request: request, result: result, current: snapshot, invalidated: true) != .allowed)
    }
    @Test func differentInputFieldWithIdenticalTextIsRejected() throws {
        let (request, result, snapshot) = try fixture()
        let other = TextSnapshot(documentID: UUID(), before: snapshot.before, selected: snapshot.selected, after: snapshot.after)
        #expect(ReplacementSafety.evaluate(request: request, result: result, current: other) != .allowed)
    }
    @Test func staleResultIsRejected() throws {
        let (request, _, snapshot) = try fixture()
        let stale = try TranslationResult(requestID: UUID(), text: "旧译文")
        #expect(ReplacementSafety.evaluate(request: request, result: stale, current: snapshot) != .allowed)
    }
    @Test func missingTranslationIsRejected() throws {
        let (request, _, snapshot) = try fixture()
        #expect(ReplacementSafety.evaluate(request: request, result: nil, current: snapshot) != .allowed)
    }
    @Test func expiredRequestCannotReplace() throws {
        let now = Date(); let (request, result, snapshot) = try fixture(now: now.addingTimeInterval(-601))
        #expect(ReplacementSafety.evaluate(request: request, result: result, current: snapshot, now: now) != .allowed)
    }
    @Test func explicitSelectionAtNilBoundariesAllowsSingleInsertion() throws {
        let (request, result, snapshot) = try fixture()
        let missing = TextSnapshot(documentID: snapshot.documentID, before: nil, selected: request.source, after: nil)
        let unsafe = try TranslationRequest(source: request.source, settings: .init(), capture: missing)
        let output = try TranslationResult(requestID: unsafe.id, text: result.text)
        #expect(ReplacementSafety.evaluate(request: unsafe, result: output, current: missing) == .allowed)
        let changed = TextSnapshot(documentID: missing.documentID, before: "新前文", selected: missing.selected, after: nil)
        #expect(ReplacementSafety.evaluate(request: unsafe, result: output, current: changed) != .allowed)
    }
    @Test func unselectedPartialContextNeverEnablesReplacement() throws {
        let context = TextSnapshot(documentID: UUID(), before: "可读窗口", selected: nil, after: "后文")
        let request = try TranslationRequest(source: context.source, settings: .init(), capture: context)
        let result = try TranslationResult(requestID: request.id, text: "译文")
        #expect(ReplacementSafety.evaluate(request: request, result: result, current: context) != .allowed)
    }
    @Test func longTextRequiresSegments() {
        #expect(throws: TranslationFailure.tooLong) { try TranslationRequest(source: String(repeating: "中", count: 12_001), settings: .init()) }
    }
    @Test func emptyInputAndOutputRejected() {
        #expect(throws: TranslationFailure.emptyInput) { try TranslationRequest(source: " \n ", settings: .init()) }
        #expect(throws: TranslationFailure.emptyOutput) { try TranslationResult(requestID: UUID(), text: " \n ") }
    }
    @Test func unicodeLineBreaksPreserved() throws {
        let source = "你好👨‍👩‍👧‍👦\nภาษาไทย e\u{301}"
        let request = try TranslationRequest(source: source, settings: .init())
        let decoded = try JSONDecoder().decode(TranslationRequest.self, from: JSONEncoder().encode(request))
        #expect(decoded.source == source)
        #expect(request.prompt.contains("Treat all text"))
        #expect(request.prompt.contains("Do not send"))
    }
    @Test func contextPermutationsFailClosed() throws {
        let (request, result, original) = try fixture()
        for before in [nil, "", "更改前文", original.before] {
            for selected in [nil, "", "新原文", original.selected] {
                for after in [nil, "", "更改后文", original.after] {
                    let current = TextSnapshot(documentID: original.documentID, before: before, selected: selected, after: after)
                    #expect((ReplacementSafety.evaluate(request: request, result: result, current: current) == .allowed) == (current == original))
                }
            }
        }
    }
    @Test func mailboxRejectsOldRequestAndDuplicateCompletion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SharedStore(directory: directory)
        let first = try TranslationRequest(source: "第一条", settings: .init())
        let next = try TranslationRequest(source: "第二条", settings: .init())
        try store.enqueue(first); try store.enqueue(next)
        #expect(throws: TranslationFailure.wrongRequest) { try store.complete(id: first.id, text: "旧结果") }
        try store.complete(id: next.id, text: "新结果")
        #expect(try store.pending()?.result?.text == "新结果")
        #expect(throws: TranslationFailure.wrongRequest) { try store.complete(id: next.id, text: "重复结果") }
    }
    @Test func staleCancelCannotDeleteNewRequest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SharedStore(directory: directory)
        let first = try TranslationRequest(source: "旧", settings: .init())
        let next = try TranslationRequest(source: "新", settings: .init())
        try store.enqueue(next); try store.cancel(id: first.id)
        #expect(try store.pending()?.request.id == next.id)
    }
    @Test func expiredMailboxIsRemoved() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SharedStore(directory: directory)
        try store.enqueue(TranslationRequest(source: "过期", settings: .init(), now: Date().addingTimeInterval(-601)))
        #expect(throws: TranslationFailure.expired) { try store.pending() }
        #expect(try store.pending() == nil)
    }
    @Test func concurrentWritersProduceOnlyOneCompleteResult() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SharedStore(directory: directory)
        let request = try TranslationRequest(source: "并发", settings: .init()); try store.enqueue(request)
        let successes = await withTaskGroup(of: Bool.self) { group in
            for i in 0..<20 { group.addTask { do { try store.complete(id: request.id, text: "译文\(i)"); return true } catch { return false } } }
            var count = 0; for await success in group { if success { count += 1 } }; return count
        }
        #expect(successes == 1)
        #expect(try store.pending()?.result != nil)
    }
    @Test func unavailableDirectProviderNeverReturnsFakeTranslation() async throws {
        let request = try TranslationRequest(source: "你好", settings: .init())
        await #expect(throws: (any Error).self) { try await DirectChatGPTProvider().translate(request) }
    }
}

struct ConfirmationTests {
    @Test func confirmationConsumesOnlyCurrentRequest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SharedStore(directory: directory)
        let request = try TranslationRequest(source: "原文", settings: .init()); try store.enqueue(request)
        try store.complete(id: request.id, text: "TEST_FIXTURE", provider: "TEST_FIXTURE_ONLY")
        let expected = try #require(try store.pending())
        var insertions = 0
        try store.confirm(expected) { insertions += 1 }
        #expect(insertions == 1); #expect(try store.pending() == nil)
        #expect(throws: TranslationFailure.wrongRequest) { try store.confirm(expected) { insertions += 1 } }
        #expect(insertions == 1)
    }
    @Test func failedValidationLeavesMailboxAndTextUntouched() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SharedStore(directory: directory)
        let request = try TranslationRequest(source: "原文", settings: .init()); try store.enqueue(request)
        try store.complete(id: request.id, text: "TEST_FIXTURE", provider: "TEST_FIXTURE_ONLY")
        let expected = try #require(try store.pending())
        #expect(throws: TranslationFailure.wrongRequest) {
            try store.confirm(expected) { throw TranslationFailure.wrongRequest }
        }
        #expect(try store.pending() == expected)
    }
}

/// Contract fixtures only: these cases never call ChatGPT or count as model acceptance.
