import Foundation
@testable import TranslatorCore

// Standalone, no XCTest, Runner, UI target, device write or network access.
@MainActor private final class Host: KeyboardHostDocument {
    var id = UUID()
    var before = "", after = "", selected = ""
    var ignoredDeletes = 0
    var ignoredInserts = 0
    var writes = 0
    var deletes = 0
    var refusesMovement = false
    var clipsContextAtEdge = false
    var hidesLeading = ""
    var duringMove: (() -> Void)?
    var duringDelete: (() -> Void)?
    var point: KeyboardInsertionPoint {
        let cutPrefix = hidesLeading.isEmpty ? "" : String(before.prefix(hidesLeading.count))
        let exposedBefore = !hidesLeading.isEmpty && before.hasPrefix(hidesLeading) ? String(before.dropFirst(cutPrefix.count)) : before
        return .init(snapshot: .init(documentID: id, before: exposedBefore, selected: selected.isEmpty ? nil : selected,
                                     after: clipsContextAtEdge && before.isEmpty ? String(after.prefix(1)) : after),
                     hasText: !(before + selected + after).isEmpty)
    }
    func insertText(_ text: String) {
        writes += 1
        if ignoredInserts > 0 { ignoredInserts -= 1; return }
        before += text; selected = ""
    }
    func deleteBackward() {
        deletes += 1
        if ignoredDeletes > 0 { ignoredDeletes -= 1; return }
        if !selected.isEmpty { selected = "" }
        else if !before.isEmpty { before.removeLast() }
        duringDelete?()
    }
    func adjustTextPosition(byCharacterOffset offset: Int) {
        precondition(selected.isEmpty)
        if refusesMovement { return }
        if offset > 0 { let moved = String(after.prefix(offset)); before += moved; after.removeFirst(moved.count) }
        else { let moved = String(before.suffix(-offset)); before.removeLast(moved.count); after = moved + after }
        duringMove?()
    }
    func commit(_ text: String, continuing prior: HostTranslationRange? = nil) -> HostTranslationRange {
        let old = point
        insertText(text)
        return HostTranslationRange.recordingInsertion(text, from: old, to: point, continuing: prior)!
    }
}
private actor Counter { var calls = 0; func hit() { calls += 1 } }
private struct Wire: APIHTTPTransport {
    let output: String
    let counter: Counter
    func perform(_ request: URLRequest, trace: TranslationTrace?,
                 onHeaders: @escaping @Sendable (HTTPURLResponse) async throws -> Void,
                 onChunk: @escaping @Sendable (Data) async throws -> Void) async throws {
        await counter.hit()
        try Task.checkCancellation()
        try await onHeaders(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/2",
                                           headerFields: ["Content-Type": "text/event-stream"])!)
        let events: [[String: Any]] = [
            ["type": "response.output_text.delta", "delta": output],
            ["type": "response.completed", "response": ["status": "completed", "error": NSNull(),
                "incomplete_details": NSNull(), "output": [["type": "message", "status": "completed",
                "content": [["type": "output_text", "text": output]]]]]]
        ]
        for event in events {
            var data = Data("data: ".utf8)
            data.append(try JSONSerialization.data(withJSONObject: event))
            data.append(Data("\n\n".utf8))
            try await onChunk(data)
        }
    }
}
@MainActor private final class Run {
    let host: Host
    let target: HostTranslationRange
    let request: TranslationRequest
    let trace: TranslationTrace
    let session = TranslationCandidateSession()
    let count = Counter()
    var retained: RetainedInlineTranslation?
    var finished = false
    var applied = false
    init(host: Host, target: HostTranslationRange, settings: TranslationSettings) throws {
        self.host = host; self.target = target
        request = try TranslationRequest(source: target.source, settings: settings)
        trace = TranslationTrace(requestID: request.id, provider: .openAI)
    }
    func start(output: String, beforeReturn: (() -> Void)? = nil) {
        let provider = APITranslationProvider(provider: .openAI, configuration: request.settings.providerConfiguration,
            fastMode: true, credential: "offline-placeholder-not-a-key", trace: trace,
            transport: Wire(output: output, counter: count))
        session.start(request, startedAt: .now(), offerLocal: false, surface: .keyboardSend, persist: false, trace: trace,
            validate: { [self] in
                guard target.matches(host.point) else { throw HostReplacementError(reason: .cursorChanged) }
            }, primary: { request, _ in
                let result = try await provider.translate(request)
                beforeReturn?()
                return result
            }, describe: { $0.localizedDescription }, adopt: { [self] result, _ in
                retained = .init(request: request, result: result, target: target, trace: trace)
                return try apply()
            }, finish: { [self] _ in finished = true })
    }
    func apply() throws -> Bool {
        guard var receipt = retained, !receipt.writeUncertain else { return false }
        let fresh = try receipt.validatedTarget(at: host.point, settings: request.settings, now: Date())
        receipt.attempts += 1
        retained = receipt
        let text = receipt.insertionText
        let reason = fresh.writeRejection(text)
        if let reason {
            trace.recordHostReplacement(.init(stage: .replacement, reason: reason, attempts: receipt.attempts,
                reusedTranslation: receipt.attempts > 1, removedEdgeNewlines: text != receipt.result.text))
            return false
        }
        let write = fresh.replaceAfterRevalidation(with: text, using: host)
        retained?.attempts += write.attempts - 1
        let outcome = write.outcome
        if outcome == .uncertain { retained?.writeUncertain = true }
        applied = outcome == .replaced
        if applied { retained = nil }
        return applied
    }
    func wait() async {
        for _ in 0..<2000 { if finished { return }; try? await Task.sleep(for: .milliseconds(1)) }
        preconditionFailure("mock did not finish")
    }
}
private func require<T>(_ value: T?) throws -> T {
    guard let value else { throw HostReplacementError(reason: .unverifiedRange) }
    return value
}
@main struct Replay {
    @MainActor static func main() async throws {
        var settings = TranslationSettings()
        settings.selectedProvider = .openAI; settings.target = .thai
        settings.providerConfigurations["openAI"] = .init(modelID: "gpt-6-luna", allowKeyboard: true)
        var passed = 0
        func check(_ condition: @autoclosure () throws -> Bool, _ label: String) {
            precondition(try! condition(), label); passed += 1
        }
        // First click: commit Chinese (including immediate final candidate), exact field proof.
        for chunks in [["吃饭了吗"], ["吃饭", "了吗"], ["你"], ["明天下午三点见😊"], [String(repeating: "中", count: 100)], ["👨‍👩‍👧‍👦🇹🇭你好"]] {
            for edges in ["", "\n", "\r\n", "\u{2028}"] {
                let host = Host(); var range: HostTranslationRange?
                for chunk in chunks { range = host.commit(chunk, continuing: range) }
                let run = try Run(host: host, target: range!, settings: settings)
                let output = "กินข้าวหรือยัง😊" + edges
                run.start(output: output); await run.wait()
                let calls = await run.count.calls
                check(run.applied && host.before == "กินข้าวหรือยัง😊" && host.after.isEmpty, "first click/edge separators")
                check(calls == 1 && run.trace.finish(status: .succeeded).openAIRequestAttempts == 1, "one OpenAI transport call")
            }
        }
        // System dictation and host edits never pass through commit(). No
        // keyboard-owned receipt is supplied for those external snapshots.
        for (typed, dictated, edit, caret) in [
            ("", "你好", nil as String?, 0),
            ("", "明天下午三点在图书馆门口碰面，记得带上蓝色的书和公交卡。", nil, 0),
            ("请帮我确认，", "明天下午三点见", nil, 0),
            ("", "明天下午三点见", "明天下午四点见", 0),
            ("已有草稿：", "你好", nil, -1)
        ] {
            let host = Host()
            if !typed.isEmpty { _ = host.commit(typed) }
            host.before += dictated
            if let edit { host.before = edit }
            if caret != 0 { host.adjustTextPosition(byCharacterOffset: caret) }
            let original = host.point
            let visible = try HostTranslationRange.capture(at: original, verifiedField: nil)
            let target = try require(visible.confirmingWholeField(using: host))
            check(target.matches(original) && host.point == original && host.deletes == 0, "dictation preflight restores original caret without deletion")
            let run = try Run(host: host, target: target, settings: settings)
            run.start(output: "สวัสดี"); await run.wait()
            let calls = await run.count.calls
            check(run.applied && host.before == "สวัสดี" && host.after.isEmpty && calls == 1,
                  "dictation/host edit translates once and replaces safely")
        }
        for shape in 0..<4 {
            let host = Host(); host.before = "你好"
            if shape == 0 { host.refusesMovement = true }
            if shape == 1 { host.clipsContextAtEdge = true }
            if shape == 2 { host.before = "前你好"; host.hidesLeading = "前" }
            if shape == 3 { host.duringMove = { [weak host] in host?.id = UUID() } }
            let source = host.before
            let visible = try HostTranslationRange.capture(at: host.point, verifiedField: nil)
            check(visible.confirmingWholeField(using: host) == nil && host.deletes == 0 && host.writes == 0,
                  "hidden, clipped, immovable or changed host cannot establish replacement authority")
            check(host.before + host.after == source, "unverified fallback preserves all text")
        }
        do {
            let host = Host(); host.before = "你好"
            let visible = try HostTranslationRange.capture(at: host.point, verifiedField: nil)
            host.before += "吗"
            check(visible.confirmingWholeField(using: host) == nil && host.writes == 0 && host.deletes == 0,
                  "late dictation commit invalidates the snapshot captured by the tap")
        }
        do {
            let host = Host(); host.before = "你好"
            let visible = try HostTranslationRange.capture(at: host.point, verifiedField: nil)
            let target = try require(visible.confirmingWholeField(using: host))
            host.refusesMovement = true
            let run = try Run(host: host, target: target, settings: settings)
            run.start(output: "สวัสดี"); await run.wait()
            let calls = await run.count.calls
            check(!run.applied && host.before == "你好" && host.deletes == 0 &&
                  run.retained?.result.text == "สวัสดี" && calls == 1,
                  "lost proof protects the original and retains copyable result after one request")
        }
        // A transient rejection is revalidated and retried in the same action.
        do {
            let host = Host(); let target = host.commit("吃饭了吗"); host.ignoredDeletes = 1
            let run = try Run(host: host, target: target, settings: settings)
            run.start(output: "กินข้าวหรือยัง"); await run.wait()
            let calls = await run.count.calls
            check(run.applied && host.before == "กินข้าวหรือยัง", "same-click safe mutation retry")
            check(calls == 1, "same-click retry never calls OpenAI twice")
        }
        do {
            let host = Host(); let target = host.commit("吃饭了吗"); host.ignoredInserts = 1
            let run = try Run(host: host, target: target, settings: settings)
            run.start(output: "กินข้าวหรือยัง"); await run.wait()
            let calls = await run.count.calls
            check(run.applied && host.before == "กินข้าวหรือยัง", "verified restoration then same-click retry")
            check(calls == 1, "restoration never causes a second API call")
        }
        // A host rejecting the first mutation must retain the complete result.
        do {
            let host = Host(); let target = host.commit("吃饭了吗"); host.ignoredDeletes = 2
            let run = try Run(host: host, target: target, settings: settings)
            run.start(output: "กินข้าวหรือยัง"); await run.wait()
            check(!run.applied && host.before == "吃饭了吗" && run.retained != nil, "first mutation rejected without data loss")
            check(try run.apply(), "reuse completed translation")
            let calls = await run.count.calls
            check(calls == 1 && host.before == "กินข้าวหรือยัง", "no paid re-request")
        }
        // Internal line breaks/control characters still cannot invoke a host action.
        for output in ["甲\n乙", "甲\t乙", "甲\u{1B}乙"] {
            let host = Host(); let target = host.commit("吃饭了吗")
            let run = try Run(host: host, target: target, settings: settings)
            run.start(output: output); await run.wait()
            check(!run.applied && host.before == "吃饭了吗" && run.retained?.result.text == output, "copy preserves exact raw result")
            check(!(try run.apply()), "unsafe output still rejected on retry")
            let calls = await run.count.calls; check(calls == 1, "retry is local only")
        }
        // Edited source, caret movement while waiting, document switch: no adoption.
        for change in 0..<3 {
            let host = Host(); let target = host.commit("吃饭了吗")
            let run = try Run(host: host, target: target, settings: settings)
            run.start(output: "กินข้าวหรือยัง", beforeReturn: {
                if change == 0 { host.before += "😊" }
                else if change == 1 { host.adjustTextPosition(byCharacterOffset: -1) }
                else { host.id = UUID() }
            }); await run.wait()
            check(!run.applied && run.retained == nil, "late output cannot mutate changed host")
            let calls = await run.count.calls; check(calls == 1, "one original call")
        }
        // Same proven full field can be revalidated for a deliberate local retry;
        // selected ranges cannot jump to identical text elsewhere.
        do {
            let host = Host(); let target = host.commit("吃饭了吗")
            let request = try TranslationRequest(source: target.source, settings: settings)
            let result = try TranslationResult(requestID: request.id, text: "กินข้าวหรือยัง")
            let receipt = RetainedInlineTranslation(request: request, result: result, target: target,
                trace: TranslationTrace(requestID: request.id, provider: .openAI))
            host.adjustTextPosition(byCharacterOffset: -2)
            let rebound = try receipt.validatedTarget(at: host.point, settings: settings, now: Date())
            check(rebound.replace(with: receipt.insertionText, using: host) == .replaced, "exact full field local reanchor")
            host.before = "新文字"; host.after = ""
            do { _ = try receipt.validatedTarget(at: host.point, settings: settings, now: Date()); preconditionFailure("stale source") }
            catch let error as HostReplacementError { check(error.reason == .sourceChanged, "changed text rejected") }
        }
        do {
            let host = Host(); host.before = "前"; host.selected = "吃饭了吗"; host.after = "后"
            let target = HostTranslationRange.selected(at: host.point)!
            let run = try Run(host: host, target: target, settings: settings)
            run.start(output: "กินข้าวหรือยัง\n"); await run.wait()
            check(run.applied && host.before == "前กินข้าวหรือยัง" && host.after == "后", "selection preserves other text")
        }
        // Cancellation: source preserved and late completion is unusable.
        do {
            let host = Host(); let target = host.commit("吃饭了吗")
            let run = try Run(host: host, target: target, settings: settings)
            run.start(output: "กินข้าวหรือยัง"); run.session.cancel(); await run.wait()
            check(!run.applied && host.before == "吃饭了吗" && run.retained == nil, "cancel protects source")
        }
        // Document change during deletion stops immediately; never retry uncertain writes.
        do {
            let host = Host(); let target = host.commit("吃饭了吗")
            host.duringDelete = { host.id = UUID() }
            let run = try Run(host: host, target: target, settings: settings)
            run.start(output: "กินข้าวหรือยัง"); await run.wait()
            check(run.retained?.writeUncertain == true && !run.applied, "partial write fenced")
            let remaining = host.before; check(!(try run.apply()) && host.before == remaining, "uncertain write never repeated")
        }
        // Existing source limits and unverified proxy context remain enforced.
        do {
            let host = Host(); let target = host.commit(String(repeating: "中", count: 129))
            check(target.writeRejection("译文") == .sourceLimit, "bounded delete limit unchanged")
            let unknown = try HostTranslationRange.capture(at: host.point, verifiedField: nil)
            check(unknown.writeRejection("译文") == .unverifiedRange, "context is not proof of full field")
        }
        // Reuse requires matching request/settings/document and nonexpired identity.
        do {
            let host = Host(); let target = host.commit("吃饭了吗")
            let request = try TranslationRequest(source: target.source, settings: settings)
            let result = try TranslationResult(requestID: request.id, text: "กินข้าวหรือยัง")
            let trace = TranslationTrace(requestID: request.id, provider: .openAI)
            let receipt = RetainedInlineTranslation(request: request, result: result, target: target, trace: trace)
            var changed = settings; changed.target = .english
            for (point, currentSettings, date, expected) in [
                (host.point, changed, Date(), HostReplacementReason.settingsChanged),
                (host.point, settings, Date().addingTimeInterval(TranslationRequest.lifetime + 1), .requestInvalid),
                (KeyboardInsertionPoint(snapshot: .init(documentID: UUID(), before: host.before, selected: nil, after: ""), hasText: true), settings, Date(), .documentChanged)
            ] {
                do { _ = try receipt.validatedTarget(at: point, settings: currentSettings, now: date); preconditionFailure("invalid reuse accepted") }
                catch let error as HostReplacementError { check(error.reason == expected, "reuse rejection reason") }
            }
            let wrong = RetainedInlineTranslation(request: request,
                result: try TranslationResult(requestID: UUID(), text: "กินข้าวหรือยัง"), target: target, trace: trace)
            do { _ = try wrong.validatedTarget(at: host.point, settings: settings, now: Date()); preconditionFailure("wrong request") }
            catch let error as HostReplacementError { check(error.reason == .requestInvalid, "wrong result ID") }
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("AICT-Inline-Replay-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try SharedStore(directory: root)
            trace.beginOpenAIRequest()
            trace.recordHostReplacement(.init(stage: .replacement, reason: .writeUnchanged, attempts: 2, reusedTranslation: true, removedEdgeNewlines: false))
            try TranslationDiagnostics.save(trace.finish(status: .failed), store: store)
            trace.recordHostReplacement(.init(stage: .reuse, reason: nil, attempts: 3, reusedTranslation: true, removedEdgeNewlines: false))
            try TranslationDiagnostics.save(trace.finish(status: .succeeded), store: store)
            let records = try TranslationDiagnostics.recent(store: store)
            check(records.count == 1 && records[0].status == .succeeded && records[0].openAIRequestAttempts == 1, "reuse updates original record without another request or log row")
        }
        // Optional telemetry decodes old format; new fields contain enums/counters only.
        do {
            let trace = TranslationTrace(requestID: UUID(), provider: .openAI)
            trace.recordHostReplacement(.init(stage: .preflight, reason: .unverifiedRange, attempts: 0,
                reusedTranslation: false, removedEdgeNewlines: false))
            let encoded = try JSONEncoder().encode(trace.finish(status: .failed))
            var object = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
            let safe = object["hostReplacement"] as! [String: Any]
            check(Set(safe.keys) == Set(["stage", "reason", "attempts", "reusedTranslation", "removedEdgeNewlines"]), "no text or document metadata")
            object.removeValue(forKey: "hostReplacement"); object.removeValue(forKey: "openAIRequestAttempts")
            let legacy = try JSONDecoder().decode(TranslationTimingRecord.self, from: JSONSerialization.data(withJSONObject: object))
            check(legacy.hostReplacement == nil && legacy.openAIRequestAttempts == nil, "legacy format compatible")
        }
        print("PASS \(passed) assertions: first click, dictation and host edits, immediate candidate commit, Unicode, selected range, cached reuse/request counts, edited source, scope, cancel, uncertain writes and private telemetry. Real network requests: 0.")
    }
}
