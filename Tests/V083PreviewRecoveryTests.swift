import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// Current private preview persistence and insertion-safety boundaries only.
/// All translated strings are explicit fixtures, not model/device evidence.
struct V083PreviewRecoveryTests {
    private let now = Date(timeIntervalSince1970: 80_000)
    private func point(_ id: UUID? = UUID(), before: String = "PRIVATE_HOST_PREFIX_FIXTURE",
                       after: String = "PRIVATE_HOST_SUFFIX_FIXTURE") -> KeyboardInsertionPoint {
        .init(snapshot: .init(documentID: id, before: before, selected: nil, after: after), hasText: true)
    }
    private func preview(at host: KeyboardInsertionPoint, time: Date? = nil) throws -> (KeyboardDraftBuffer, KeyboardDraftTranslation, SavedKeyboardPreview) {
        let time = time ?? now
        let draft = KeyboardDraftBuffer(committedText: "PUBLIC_OWNED_SOURCE 9:30 🙂")
        var session = try KeyboardDraftTranslation(draft: draft, settings: .init(), point: host, now: time)
        try session.receive(.init(requestID: session.request.id, text: "PUBLIC_PREVIEW_FIXTURE_ONLY 9:30 🙂",
                                  completedAt: time, provider: "OFFLINE_FIXTURE_NOT_A_MODEL"), now: time)
        return (draft, session, try .init(session: session, now: time))
    }
    private func withStore(_ action: (KeyboardPreviewStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("v083-preview-fixture-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try action(KeyboardPreviewStore(directory: directory))
    }

    @Test func recordContainsOnlyOwnedPayloadAndNeverHostContext() throws {
        let host = point(), (draft, session, saved) = try preview(at: host)
        let bytes = try JSONEncoder().encode(saved), json = String(decoding: bytes, as: UTF8.self)
        #expect(saved.request == session.request && saved.request.capture == nil)
        #expect(saved.documentID == host.snapshot.documentID && saved.draftRevision == draft.revision)
        #expect(saved.expiresAt == now.addingTimeInterval(TranslationRequest.lifetime))
        #expect(!json.contains("PRIVATE_HOST_PREFIX_FIXTURE") && !json.contains("PRIVATE_HOST_SUFFIX_FIXTURE"))
        let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(Set(object.keys) == ["request", "result", "draftRevision", "documentID", "expiresAt"])
        #expect(!(object["request"] as? [String: Any] ?? [:]).keys.contains("capture"))
    }

    @Test func privateStoreSurvivesReconstructionButNeverReturnsOtherDocumentPayload() throws {
        try withStore { store in
            let host = point(), (_, _, saved) = try preview(at: host)
            try store.save(saved, now: now)
            let freshStore = try KeyboardPreviewStore(directory: store.directory.deletingLastPathComponent())
            let unknown = try freshStore.load(documentID: nil, now: now)
            let other = try freshStore.load(documentID: UUID(), now: now)
            let original = try freshStore.load(documentID: host.snapshot.documentID, now: now)
            #expect(unknown == nil && other == nil && original == saved)
            let names = try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
            #expect(names.filter { $0.hasSuffix(".json") } == [KeyboardPreviewStore.fileName])
        }
    }

    @Test func restoredPreviewRequiresExplicitSameDocumentCursorRebinding() throws {
        let host = point(), (draft, original, saved) = try preview(at: host)
        var recovered = try KeyboardDraftTranslation(restoring: saved, draft: draft, settings: .init(), point: host, now: now)
        #expect(recovered.request.id == original.request.id && recovered.result == original.result)
        #expect(recovered.phase == .preview && recovered.hostInvalidated)
        #expect(recovered.decision(draft: draft, settings: .init(), point: host, now: now) != .allowed)
        let foreign = point()
        #expect(throws: (any Error).self) { try recovered.rebind(to: foreign) }
        let cursorMoved = point(host.snapshot.documentID, before: "NEW_EXPLICIT_CURSOR", after: "SUFFIX")
        try recovered.rebind(to: cursorMoved)
        #expect(recovered.decision(draft: draft, settings: .init(), point: cursorMoved, now: now) == .allowed)
    }

    @Test func recoveredPreviewCannotDuplicateInsertionOrBypassDurableFence() throws {
        let host = point(), (originalDraft, _, saved) = try preview(at: host)
        var draft = originalDraft
        var recovered = try KeyboardDraftTranslation(restoring: saved, draft: draft, settings: .init(), point: host, now: now)
        try recovered.rebind(to: host)
        let text = try recovered.reserveInsertion(draft: &draft, settings: .init(), point: host, now: now)
        #expect(throws: (any Error).self) {
            try KeyboardDraftTranslation(restoring: saved, draft: draft, settings: .init(), point: host, now: now)
        }
        try recovered.markProxyInvocation(draft: draft, settings: .init(), point: host, now: now)
        let after = point(host.snapshot.documentID, before: (host.snapshot.before ?? "") + text,
                          after: host.snapshot.after ?? "")
        let verified = try recovered.finishInsertion(draft: &draft, after: after)
        #expect(verified && draft.committedText.isEmpty && recovered.phase == .inserted)
        #expect(throws: (any Error).self) {
            try recovered.reserveInsertion(draft: &draft, settings: .init(), point: after, now: now)
        }
        #expect(throws: (any Error).self) {
            try KeyboardDraftTranslation(restoring: saved, draft: draft, settings: .init(), point: after, now: now)
        }
    }

    @Test func changedDraftCompositionConfigurationOrDocumentCannotInheritPreview() throws {
        let host = point(), (draft, _, saved) = try preview(at: host)
        var changed = draft
        try changed.appendCommitted("x"); changed.deleteBackward()
        #expect(changed.committedText == draft.committedText && changed.revision != draft.revision)
        #expect(throws: (any Error).self) {
            try KeyboardDraftTranslation(restoring: saved, draft: changed, settings: .init(), point: host, now: now)
        }
        changed = draft; try changed.setComposition("ni")
        #expect(throws: (any Error).self) {
            try KeyboardDraftTranslation(restoring: saved, draft: changed, settings: .init(), point: host, now: now)
        }
        var targetChanged = TranslationSettings(); targetChanged.target = .english
        #expect(throws: (any Error).self) {
            try KeyboardDraftTranslation(restoring: saved, draft: draft, settings: targetChanged, point: host, now: now)
        }
        #expect(throws: (any Error).self) {
            try KeyboardDraftTranslation(restoring: saved, draft: draft, settings: .init(), point: point(), now: now)
        }
    }

    @Test func expirationIsBoundedByOriginalRequestAndPurgesCurrentCache() throws {
        try withStore { store in
            let host = point(), (_, _, saved) = try preview(at: host)
            try store.save(saved, now: now)
            let lastValid = try store.load(documentID: host.snapshot.documentID,
                                          now: now.addingTimeInterval(TranslationRequest.lifetime - 1))
            #expect(lastValid == saved)
            let expired = try store.load(documentID: host.snapshot.documentID, now: saved.expiresAt)
            #expect(expired == nil)
            #expect(!FileManager.default.fileExists(atPath: store.directory.appendingPathComponent(KeyboardPreviewStore.fileName).path))
            #expect(throws: (any Error).self) { try store.save(saved, now: saved.expiresAt) }
        }
    }

    @Test func lateOldRequestCannotOverwriteOrClearNewerPreview() throws {
        try withStore { store in
            let host = point(), (_, _, older) = try preview(at: host)
            let (_, _, newer) = try preview(at: host, time: now.addingTimeInterval(1))
            try store.save(newer, now: now.addingTimeInterval(1))
            #expect(throws: (any Error).self) { try store.save(older, now: now.addingTimeInterval(1)) }
            try store.clear(requestID: older.request.id)
            let retained = try store.load(documentID: host.snapshot.documentID, now: now.addingTimeInterval(1))
            #expect(retained == newer)
            try store.clear(requestID: newer.request.id)
            let cleared = try store.load(documentID: host.snapshot.documentID, now: now.addingTimeInterval(1))
            #expect(cleared == nil)
        }
    }

    @Test func waitingCancelledAndConsumedSessionsCannotBecomeSavedPreviews() throws {
        let host = point(), (draft, session, _) = try preview(at: host)
        let waiting = try KeyboardDraftTranslation(draft: draft, settings: .init(), point: host, now: now)
        #expect(throws: (any Error).self) { try SavedKeyboardPreview(session: waiting, now: now) }
        var cancelled = session; cancelled.cancel()
        #expect(throws: (any Error).self) { try SavedKeyboardPreview(session: cancelled, now: now) }
        var consumed = session, fenced = draft
        _ = try consumed.reserveInsertion(draft: &fenced, settings: .init(), point: host, now: now)
        #expect(throws: (any Error).self) { try SavedKeyboardPreview(session: consumed, now: now) }
    }

    @Test func malformedOversizedOrHostCaptureContainingFilesFailClosed() throws {
        try withStore { store in
            let host = point(), (_, _, saved) = try preview(at: host)
            let file = store.directory.appendingPathComponent(KeyboardPreviewStore.fileName)
            var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
            var request = try #require(object["request"] as? [String: Any])
            request["capture"] = ["documentID": UUID().uuidString, "before": "HOST_MUST_NOT_BE_CACHED", "after": "HOST_SUFFIX"]
            object["request"] = request
            let captured = try JSONSerialization.data(withJSONObject: object)
            for bytes in [Data("not valid json".utf8), Data(repeating: 0x61, count: KeyboardPreviewStore.maximumBytes + 1), captured] {
                try bytes.write(to: file)
                let result = try store.load(documentID: host.snapshot.documentID, now: now)
                #expect(result == nil && !FileManager.default.fileExists(atPath: file.path))
            }
            try store.save(saved, now: now)
            var extended = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
            extended["expiresAt"] = saved.expiresAt.timeIntervalSinceReferenceDate + 1
            try JSONSerialization.data(withJSONObject: extended).write(to: file)
            let invalid = try store.load(documentID: host.snapshot.documentID, now: now)
            #expect(invalid == nil)
            try Data("corrupt private cache".utf8).write(to: file)
            try store.clear(requestID: saved.request.id)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }
}
