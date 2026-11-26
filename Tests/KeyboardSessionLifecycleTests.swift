import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

/// Pure lifecycle and private temporary-file contracts. These public fixtures
/// are NOT system paste permission, physical keyboard, ChatGPT or host UI tests.
struct KeyboardSessionLifecycleTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func normalColdStartDefaultsHostAndDuplicateAppearanceRespectsExplicitChoice() {
        let document = UUID(); var state = KeyboardSessionLifecycle()
        #expect(state.mode == .hostEditing)
        #expect(state.activate(documentID: document, now: now) == .restoreHost)
        state.select(mode: .hostEditing, documentID: document, now: now)
        #expect(state.activate(documentID: document, now: now) == .sameSession)
        #expect(state.mode == .hostEditing && state.activeDocumentID == document)
        state.select(mode: .aiInput, documentID: document, now: now)
        #expect(state.activate(documentID: document, now: now) == .sameSession)
        #expect(state.mode == .aiInput)
    }

    @Test func successfulInsertionKeepsAIInputAcrossCurrentAndNewVisibleSessions() {
        let document = UUID(); var state = KeyboardSessionLifecycle(preferredInput: .aiInput)
        state.activate(documentID: document, now: now)
        state.insertionSucceeded(documentID: document)
        #expect(state.mode == .aiInput)
        #expect(state.activate(documentID: document, now: now) == .sameSession)
        #expect(state.mode == .aiInput)
        #expect(state.deactivate(now: now) == nil)
        #expect(state.activate(documentID: document, now: now) == .newAI)
        #expect(state.mode == .aiInput)
        state.insertionSucceeded(documentID: document)
        #expect(state.activate(documentID: UUID(), now: now) == .newAI)
        #expect(state.mode == .aiInput)
    }

    @Test func storedHostModeSurvivesUnknownFocusAndOutlivesRecentTicket() {
        let document = UUID()
        let ticket = RecentReplyResumeTicket(documentID: document, createdAt: now)
        var reopened = KeyboardSessionLifecycle(preferredInput: .aiInput)
        #expect(reopened.activate(documentID: nil, restoredTicket: nil, storedInput: .hostEditing, now: now) == .awaitingDocument)
        #expect(reopened.mode == .hostEditing)
        #expect(reopened.activate(documentID: document, now: now) == .restoreHost)
        #expect(reopened.activate(documentID: UUID(), restoredTicket: ticket, now: now) == .restoreRecentModeOnly)
        #expect(reopened.mode == .recentReplies && reopened.preferredInput == .hostEditing)
        _ = reopened.deactivate(now: ticket.expiresAt)
        #expect(reopened.activate(documentID: document, now: ticket.expiresAt) == .restoreHost)
        #expect(reopened.mode == .hostEditing && reopened.recentTicket == nil)
    }

    @Test func explicitRecentRestoresAfterCopyInterruptionWithoutBecomingDefaultMode() throws {
        let document = UUID(); var state = KeyboardSessionLifecycle(preferredInput: .aiInput)
        state.activate(documentID: document, now: now)
        state.select(mode: .recentReplies, documentID: document, changeCount: 40, now: now)
        let original = try #require(state.recentTicket)
        #expect(state.activate(documentID: document, now: now) == .sameSession)
        #expect(state.mode == .recentReplies)
        let suspended = state.deactivate(now: now.addingTimeInterval(10))
        let ticket = try #require(suspended)
        #expect(ticket.id == original.id && ticket.stage == .suspendedCopy)
        #expect(state.activate(documentID: document, now: now.addingTimeInterval(12)) == .restoreRecent)
        #expect(state.mode == .recentReplies && state.recentTicket?.id == original.id)
        state.markRecentActive(changeCount: 41)
        #expect(state.recentTicket?.stage == .activePending)
        #expect(state.recentTicket?.expiresAt == original.expiresAt,
                "Appearance or metadata updates cannot silently extend the privacy deadline")
    }

    @Test func freshProcessRestoresOnlyEmptyRecentModeWhenDocumentIdentityChanges() {
        let document = UUID(), other = UUID()
        let ticket = RecentReplyResumeTicket(documentID: document, createdAt: now, baselinePasteboardChangeCount: 2, stage: .suspendedCopy)
        var restarted = KeyboardSessionLifecycle(preferredInput: .aiInput)
        #expect(restarted.activate(documentID: other, restoredTicket: ticket, now: now) == .restoreRecentModeOnly)
        #expect(restarted.mode == .recentReplies && restarted.recentTicket == ticket)
        #expect(restarted.activeDocumentID == other && restarted.recentTicket?.documentID == document,
                "Presentation continuation must not rebind the private cache owner")
        var matching = KeyboardSessionLifecycle(preferredInput: .aiInput)
        #expect(matching.activate(documentID: document, restoredTicket: ticket, now: now.addingTimeInterval(20)) == .restoreRecent)
        #expect(matching.mode == .recentReplies)
        var expired = KeyboardSessionLifecycle(preferredInput: .aiInput)
        #expect(expired.activate(documentID: document, restoredTicket: ticket,
                                 now: now.addingTimeInterval(RecentReplyResumeTicket.lifetime)) == .newAI)
        #expect(expired.mode == .aiInput)
    }

    @Test func modeOnlyContinuationKeepsOriginalScopeAndDeadlineAcrossFurtherInterruptions() throws {
        let originalDocument = UUID(), newDocument = UUID()
        let ticket = RecentReplyResumeTicket(documentID: originalDocument, createdAt: now,
                                            baselinePasteboardChangeCount: 4, stage: .suspendedCopy)
        var state = KeyboardSessionLifecycle(preferredInput: .aiInput)
        #expect(state.activate(documentID: newDocument, restoredTicket: ticket,
                               now: now.addingTimeInterval(15)) == .restoreRecentModeOnly)
        #expect(state.activate(documentID: newDocument, now: now.addingTimeInterval(16)) == .sameSession)
        let suspendedValue = state.deactivate(now: now.addingTimeInterval(20))
        let suspended = try #require(suspendedValue)
        #expect(suspended.id == ticket.id && suspended.documentID == originalDocument)
        #expect(suspended.createdAt == ticket.createdAt && suspended.expiresAt == ticket.expiresAt)
        #expect(state.activate(documentID: UUID(), now: now.addingTimeInterval(119)) == .restoreRecentModeOnly)
        _ = state.deactivate(now: now.addingTimeInterval(120))
        #expect(state.activate(documentID: newDocument, now: now.addingTimeInterval(120)) == .newAI)
    }

    @Test func completedAndUnknownDocumentsRestoreModeOnlyWhileCancelledDoesNot() {
        let document = UUID(), other = UUID()
        let completed = RecentReplyResumeTicket(documentID: document, createdAt: now, stage: .activeCompleted)
        var fresh = KeyboardSessionLifecycle(preferredInput: .aiInput)
        #expect(fresh.activate(documentID: other, restoredTicket: completed, now: now) == .restoreRecentModeOnly)
        #expect(fresh.mode == .recentReplies && fresh.recentTicket == completed)
        let pending = RecentReplyResumeTicket(documentID: document, createdAt: now, stage: .activePending)
        var unknown = KeyboardSessionLifecycle(preferredInput: .aiInput)
        #expect(unknown.activate(documentID: nil, restoredTicket: pending, now: now) == .restoreRecentModeOnly)
        #expect(unknown.mode == .recentReplies && unknown.activeDocumentID == nil)
        var cancelled = KeyboardSessionLifecycle(preferredInput: .aiInput)
        cancelled.activate(documentID: other, restoredTicket: pending, now: now)
        cancelled.cancelRecent(); _ = cancelled.deactivate(now: now)
        #expect(cancelled.activate(documentID: other, now: now) == .newAI)
    }

    @Test func missingDocumentRestoresEmptyModeWithoutExtendingDeadline() {
        let document = UUID()
        let ticket = RecentReplyResumeTicket(documentID: document, createdAt: now, stage: .suspendedCopy)
        var state = KeyboardSessionLifecycle(preferredInput: .aiInput)
        #expect(state.activate(documentID: nil, restoredTicket: ticket, now: now) == .restoreRecentModeOnly)
        #expect(state.mode == .recentReplies && !state.isActive && state.activeDocumentID == nil)
        #expect(state.activate(documentID: document, restoredTicket: ticket, now: now) == .restoreRecent)
        state.select(mode: .recentReplies, documentID: nil, changeCount: 3, now: now)
        #expect(state.mode == .recentReplies && state.recentTicket?.stage == .modeOnly)
        #expect(state.deactivate(now: now)?.stage == .modeOnly)
        #expect(state.activate(documentID: document, now: now.addingTimeInterval(119)) == .restoreRecentModeOnly)
        _ = state.deactivate(now: now.addingTimeInterval(120))
        #expect(state.activate(documentID: document, now: now.addingTimeInterval(120)) == .newAI)
    }

    @Test func completedRecentResultStaysVisibleButDoesNotResumeAfterExplicitDisappearance() {
        let document = UUID(); var state = KeyboardSessionLifecycle(preferredInput: .aiInput)
        state.select(mode: .recentReplies, documentID: document, now: now)
        state.completeRecent()
        #expect(state.mode == .recentReplies && state.recentTicket?.stage == .activeCompleted)
        #expect(state.activate(documentID: document, now: now) == .sameSession)
        // A process replacement without a disappearance callback can restore the
        // same active result; a real hide preserves only the mode.
        var replacement = KeyboardSessionLifecycle(preferredInput: .aiInput)
        #expect(replacement.activate(documentID: document, restoredTicket: state.recentTicket, now: now) == .restoreRecent)
        #expect(replacement.deactivate(now: now)?.stage == .modeOnly)
        #expect(replacement.activate(documentID: document, now: now) == .restoreRecentModeOnly)
    }

    @Test func clearCancelExplicitExitAndTimeoutCannotReviveRecentOnNextOpen() {
        for event in ["clear", "cancel", "AI", "host", "expiry"] {
            let document = UUID(); var state = KeyboardSessionLifecycle(preferredInput: .aiInput)
            state.select(mode: .recentReplies, documentID: document, now: now)
            var reopen = now
            switch event {
            case "clear": state.invalidateRecentContinuation()
            case "cancel": state.cancelRecent()
            case "AI": state.select(mode: .aiInput, documentID: document, now: now)
            case "host": state.select(mode: .hostEditing, documentID: document, now: now)
            default: reopen = now.addingTimeInterval(RecentReplyResumeTicket.lifetime)
            }
            #expect(state.deactivate(now: reopen) == nil)
            #expect(state.activate(documentID: document, now: reopen) == (event == "host" ? .restoreHost : .newAI))
            #expect(state.mode == (event == "host" ? .hostEditing : .aiInput) && state.recentTicket == nil)
        }
    }

    @Test func clipboardChangeMetadataRequiresStrictForwardChangeAndDoesNotReadPayload() {
        let ticket = RecentReplyResumeTicket(documentID: UUID(), createdAt: now, baselinePasteboardChangeCount: 9)
        #expect(!ticket.hasNewCopy(currentChangeCount: nil))
        #expect(!ticket.hasNewCopy(currentChangeCount: -1))
        #expect(!ticket.hasNewCopy(currentChangeCount: 0))
        #expect(!ticket.hasNewCopy(currentChangeCount: 9))
        #expect(ticket.hasNewCopy(currentChangeCount: 10))
        let unknown = RecentReplyResumeTicket(documentID: UUID(), createdAt: now)
        #expect(!unknown.hasNewCopy(currentChangeCount: 10))
    }
}

struct KeyboardTransientStoreTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private struct Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("v083-private-recent-" + UUID().uuidString)
        let store: KeyboardTransientStore
        init() throws { store = try KeyboardTransientStore(directory: directory) }
        var file: URL { directory.appendingPathComponent("recent-flow-v083.json") }
        func clean() { try? FileManager.default.removeItem(at: directory) }
    }
    private func payload() -> KeyboardRecentPayload {
        var direction = TranslationSettings(); direction.source = .automatic; direction.target = .chinese
        return .init(original: "PUBLIC_TRANSIENT_FIXTURE\nสวัสดี 🙂 9:30", translated: "PUBLIC_MODEL_FIXTURE_ONLY\n你好 🙂 9:30",
                     pastedAt: now, direction: direction, requestID: UUID())
    }

    @Test func oneBoundedPrivateMessageRoundTripsWithoutHostContextOrCredentials() throws {
        let f = try Fixture(); defer { f.clean() }
        let document = UUID(), ticket = RecentReplyResumeTicket(documentID: document, createdAt: now, baselinePasteboardChangeCount: 4)
        let value = payload()
        try f.store.save(ticket: ticket, payload: value, now: now)
        let loaded = try f.store.load(documentID: document, now: now)
        let recovered = try #require(loaded)
        let canonicalValue = KeyboardRecentPayload(original: value.original, translated: value.translated,
            pastedAt: value.pastedAt, direction: try value.direction.validated(), requestID: value.requestID)
        #expect(recovered.ticket == ticket && recovered.payload == canonicalValue)
        let jsonObject = try JSONSerialization.jsonObject(with: Data(contentsOf: f.file))
        let object = try #require(jsonObject as? [String: Any])
        #expect(Set(object.keys) == ["schemaVersion", "ticket", "payload"])
        let content = try #require(object["payload"] as? [String: Any])
        #expect(Set(content.keys) == ["original", "translated", "pastedAt", "direction", "requestID"])
        let attributes = try FileManager.default.attributesOfItem(atPath: f.file.path)
        let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
        #expect(permissions.intValue & 0o777 == 0o600)
        #expect(try f.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: f.directory.path)) == ["recent-flow-v083.json", "recent-flow-v083.lock", "AccessV083"])
    }

    @Test func unknownOrDifferentDocumentCannotLoadPayloadAndDoesNotEraseOriginalOwner() throws {
        let f = try Fixture(); defer { f.clean() }
        let document = UUID(), ticket = RecentReplyResumeTicket(documentID: document, createdAt: now)
        try f.store.save(ticket: ticket, payload: payload(), now: now)
        #expect(try f.store.load(documentID: nil, now: now) == nil)
        #expect(try f.store.load(documentID: UUID(), now: now) == nil)
        #expect(FileManager.default.fileExists(atPath: f.file.path))
        #expect(try f.store.load(documentID: document, now: now)?.payload?.original == payload().original)
    }

    @Test func modeMetadataSurvivesMissingPayloadAndRevocationBlocksStaleWriters() throws {
        let f = try Fixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let document = UUID()
        var ticket = RecentReplyResumeTicket(documentID: document, createdAt: now)
        try f.store.save(ticket: ticket, payload: payload(), now: now)
        try FileManager.default.removeItem(at: f.directory.appendingPathComponent("recent-flow-v083.json"))
        let reopened = try KeyboardTransientStore(directory: f.directory)
        #expect(try reopened.loadContinuationTicket(now: now) == ticket)
        #expect(try reopened.load(documentID: document, now: now) == nil)
        let previous = ticket
        ticket.stage = .modeOnly
        try reopened.save(ticket: ticket, payload: nil, expectedTicketID: ticket.id, now: now)
        #expect(try reopened.loadContinuationTicket(now: now) == ticket)
        #expect(throws: (any Error).self) {
            try reopened.save(ticket: previous, payload: payload(), expectedTicketID: ticket.id, now: now)
        }
        try reopened.clear(expectedTicketID: ticket.id)
        #expect(try reopened.loadContinuationTicket(now: now) == nil)
    }

    @Test func continuationTicketCanRestoreEmptyModeButNeverForeignPrivatePayload() throws {
        let f = try Fixture(); defer { f.clean() }
        let document = UUID(), other = UUID()
        let ticket = RecentReplyResumeTicket(documentID: document, createdAt: now,
                                            baselinePasteboardChangeCount: 12, stage: .suspendedCopy)
        try f.store.save(ticket: ticket, payload: payload(), now: now)
        let restoredValue = try f.store.loadContinuationTicket(now: now.addingTimeInterval(30))
        let restored = try #require(restoredValue)
        #expect(restored == ticket && restored.expiresAt == now.addingTimeInterval(120))
        var state = KeyboardSessionLifecycle(preferredInput: .aiInput)
        #expect(state.activate(documentID: other, restoredTicket: restored,
                               now: now.addingTimeInterval(30)) == .restoreRecentModeOnly)
        #expect(try f.store.load(documentID: other, now: now.addingTimeInterval(30)) == nil)
        #expect(try f.store.load(documentID: nil, now: now.addingTimeInterval(30)) == nil)
        #expect(try f.store.load(documentID: document, now: now.addingTimeInterval(30))?.payload?.original == payload().original)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(restored))
        let fields = try #require(json as? [String: Any])
        #expect(Set(fields.keys) == ["id", "documentID", "createdAt", "expiresAt", "baselinePasteboardChangeCount", "stage"],
                "The cross-document API exposes intent metadata only, with no source or result")
        try f.store.clear(expectedTicketID: ticket.id)
        #expect(try f.store.loadContinuationTicket(now: now.addingTimeInterval(31)) == nil)
    }

    @Test func expiryAndMalformedSchemaPurgeOnlyTransientFile() throws {
        let f = try Fixture(); defer { f.clean() }
        let document = UUID(), ticket = RecentReplyResumeTicket(documentID: document, createdAt: now)
        let ownedDraft = f.directory.appendingPathComponent("draft.json")
        try Data("PUBLIC_OWNED_SEND_DRAFT".utf8).write(to: ownedDraft)
        try f.store.save(ticket: ticket, payload: payload(), now: now)
        #expect(try f.store.load(documentID: document, now: now.addingTimeInterval(120)) == nil)
        #expect(!FileManager.default.fileExists(atPath: f.file.path))
        try Data("not-json-public-corruption".utf8).write(to: f.file)
        #expect(try f.store.load(documentID: document, now: now) == nil)
        #expect(!FileManager.default.fileExists(atPath: f.file.path))
        try f.store.save(ticket: ticket, payload: payload(), now: now)
        let malformedObject = try JSONSerialization.jsonObject(with: Data(contentsOf: f.file))
        var object = try #require(malformedObject as? [String: Any])
        object["schemaVersion"] = 99
        try JSONSerialization.data(withJSONObject: object).write(to: f.file)
        #expect(try f.store.load(documentID: document, now: now) == nil)
        #expect(!FileManager.default.fileExists(atPath: f.file.path))
        #expect(try String(contentsOf: ownedDraft, encoding: .utf8) == "PUBLIC_OWNED_SEND_DRAFT")
    }

    @Test func oldCallbacksAndOldClearCannotReplaceOrDeleteNewExplicitFlow() throws {
        let f = try Fixture(); defer { f.clean() }
        let document = UUID(), first = RecentReplyResumeTicket(documentID: document, createdAt: now)
        let second = RecentReplyResumeTicket(documentID: document, createdAt: now)
        try f.store.save(ticket: first, payload: payload(), now: now)
        try f.store.save(ticket: second, payload: nil, now: now)
        #expect(throws: (any Error).self) {
            try f.store.save(ticket: first, payload: payload(), expectedTicketID: first.id, now: now)
        }
        try f.store.clear(expectedTicketID: first.id)
        #expect(try f.store.load(documentID: document, now: now)?.ticket == second)
        #expect(try f.store.load(documentID: document, now: now)?.payload == nil)
        try f.store.save(ticket: second, payload: payload(), expectedTicketID: second.id, now: now)
        #expect(try f.store.load(documentID: document, now: now)?.payload?.original == payload().original)
        try f.store.clear(expectedTicketID: second.id)
        #expect(try f.store.load(documentID: document, now: now) == nil)
        let metadata = f.directory.appendingPathComponent("AccessV083/current-owner.json")
        #expect(FileManager.default.fileExists(atPath: metadata.path))
        #expect(try f.store.load(documentID: document, now: now.addingTimeInterval(120)) == nil)
        #expect(!FileManager.default.fileExists(atPath: metadata.path), "The content-free fence expires with its one current flow")
    }

    @Test func cancellationPersistsRevocationBeforeFailedPayloadDeletion() throws {
        let f = try Fixture(); defer { f.clean() }
        let document = UUID(), ticket = RecentReplyResumeTicket(documentID: document, createdAt: now)
        try f.store.save(ticket: ticket, payload: payload(), now: now)
        let failing = try KeyboardTransientStore(directory: f.directory, removePayload: { _ in
            throw CocoaError(.fileWriteNoPermission)
        })
        #expect(throws: (any Error).self) { try failing.clear(expectedTicketID: ticket.id) }
        #expect(FileManager.default.fileExists(atPath: f.file.path), "The targeted failure really left the old protected payload on disk")
        let metadata = f.directory.appendingPathComponent("AccessV083/current-owner.json")
        let value = try JSONSerialization.jsonObject(with: Data(contentsOf: metadata))
        let object = try #require(value as? [String: Any])
        #expect(Set(object.keys) == ["ticketID", "expiresAt", "revoked"])
        #expect(object["revoked"] as? Bool == true)
        #expect(try failing.load(documentID: document, now: now) == nil,
                "Revocation prevents getters even when the same unlink keeps failing")
        #expect(try failing.loadContinuationTicket(now: now) == nil,
                "A revoked flow cannot restore even the empty mode")
        #expect(throws: (any Error).self) {
            try failing.save(ticket: ticket, payload: payload(), expectedTicketID: ticket.id, now: now)
        }
        #expect(throws: (any Error).self) {
            try failing.save(ticket: ticket, payload: payload(), now: now)
        }
        let restarted = try KeyboardTransientStore(directory: f.directory)
        #expect(try restarted.load(documentID: document, now: now) == nil,
                "Process recreation cannot resurrect the cancelled original")
        let next = RecentReplyResumeTicket(documentID: document, createdAt: now)
        try restarted.save(ticket: next, payload: payload(), now: now)
        try restarted.clear(expectedTicketID: ticket.id)
        #expect(try restarted.load(documentID: document, now: now)?.ticket.id == next.id,
                "An old owner cannot revoke the next explicitly chosen flow")
    }

    @Test func metadataMismatchAndMissingFenceNeverGrantOldPayloadAccess() throws {
        let f = try Fixture(); defer { f.clean() }
        let document = UUID(), old = RecentReplyResumeTicket(documentID: document, createdAt: now)
        let next = RecentReplyResumeTicket(documentID: document, createdAt: now)
        try f.store.save(ticket: old, payload: payload(), now: now)
        let previousPayload = try Data(contentsOf: f.file)
        try f.store.save(ticket: next, payload: nil, now: now)
        try previousPayload.write(to: f.file)
        #expect(try f.store.load(documentID: document, now: now) == nil,
                "A crash between metadata and payload replacement must not expose an older owner")
        try f.store.save(ticket: next, payload: payload(), now: now)
        try FileManager.default.removeItem(at: f.directory.appendingPathComponent("AccessV083/current-owner.json"))
        #expect(try f.store.load(documentID: document, now: now) == nil)
    }

    @Test func invalidCountersOversizeAndFutureTicketsNeverPersist() throws {
        let f = try Fixture(); defer { f.clean() }
        let document = UUID()
        for ticket in [RecentReplyResumeTicket(documentID: document, createdAt: now, baselinePasteboardChangeCount: -1),
                       RecentReplyResumeTicket(documentID: document, createdAt: now.addingTimeInterval(10))] {
            #expect(throws: (any Error).self) { try f.store.save(ticket: ticket, payload: payload(), now: now) }
            #expect(!FileManager.default.fileExists(atPath: f.file.path))
        }
        let ticket = RecentReplyResumeTicket(documentID: document, createdAt: now)
        let oversized = KeyboardRecentPayload(original: String(repeating: "x", count: 100_001), pastedAt: now, direction: .init())
        #expect(throws: (any Error).self) { try f.store.save(ticket: ticket, payload: oversized, now: now) }
        #expect(!FileManager.default.fileExists(atPath: f.file.path))
    }

    @Test func anUpdateCannotChangeTicketIdentityOrExtendItsOriginalDeadline() throws {
        let f = try Fixture(); defer { f.clean() }
        let document = UUID(), first = RecentReplyResumeTicket(documentID: document, createdAt: now)
        try f.store.save(ticket: first, payload: payload(), now: now)
        let wrongID = RecentReplyResumeTicket(documentID: document, createdAt: now)
        #expect(throws: (any Error).self) {
            try f.store.save(ticket: wrongID, payload: payload(), expectedTicketID: first.id, now: now)
        }
        let extended = RecentReplyResumeTicket(documentID: document, createdAt: now.addingTimeInterval(1), id: first.id)
        #expect(throws: (any Error).self) {
            try f.store.save(ticket: extended, payload: payload(), expectedTicketID: first.id, now: now.addingTimeInterval(1))
        }
        #expect(try f.store.load(documentID: document, now: now)?.ticket == first)
    }
}
