import Foundation

/// Presentation intent is independent of the translation pipeline and input
/// engine. Lifecycle changes never type, insert, translate or read a clipboard.
public enum KeyboardWorkspaceMode: String, Codable, CaseIterable, Sendable {
    case aiInput, hostEditing, recentReplies
}

/// The durable choice excludes the temporary paste workflow.
enum KeyboardInputPreference: String, Sendable {
    case aiInput, hostEditing

    var workspace: KeyboardWorkspaceMode { self == .hostEditing ? .hostEditing : .aiInput }
    var interaction: KeyboardInteractionState { self == .hostEditing ? .hostEditing : .aiComposing }
}

/// A short continuation of an explicit Recent choice, scoped to the public
/// document UUID. It contains no host text, app identifier or credential.
public struct RecentReplyResumeTicket: Codable, Equatable, Sendable, Identifiable {
    public enum Stage: String, Codable, Sendable {
        case activePending, suspendedCopy, activeCompleted, modeOnly
    }
    public static let lifetime: TimeInterval = 120
    public let id: UUID
    public let documentID: UUID?
    public let createdAt: Date
    public let expiresAt: Date
    public var baselinePasteboardChangeCount: Int?
    public var stage: Stage

    public init(documentID: UUID?, createdAt: Date = Date(),
                baselinePasteboardChangeCount: Int? = nil, stage: Stage = .activePending,
                id: UUID = UUID()) {
        self.id = id; self.documentID = documentID; self.createdAt = createdAt
        self.expiresAt = createdAt.addingTimeInterval(Self.lifetime)
        self.baselinePasteboardChangeCount = baselinePasteboardChangeCount
        self.stage = stage
    }

    public func isValid(documentID: UUID?, now: Date = Date()) -> Bool {
        documentID != nil && documentID == self.documentID && stage != .modeOnly && isCurrent(now: now)
    }

    public func isCurrent(now: Date = Date()) -> Bool {
        guard createdAt.timeIntervalSince1970.isFinite, expiresAt.timeIntervalSince1970.isFinite,
              now.timeIntervalSince1970.isFinite,
              createdAt <= now.addingTimeInterval(5), now < expiresAt,
              expiresAt > createdAt,
              expiresAt.timeIntervalSince(createdAt) <= Self.lifetime else { return false }
        return baselinePasteboardChangeCount.map { $0 >= 0 } ?? true
    }

    /// A rollback/unknown counter is not proof of a new copy. This reads only
    /// caller-provided metadata; UIKit payload access remains a separate action.
    public func hasNewCopy(currentChangeCount: Int?) -> Bool {
        guard let baselinePasteboardChangeCount, baselinePasteboardChangeCount >= 0,
              let currentChangeCount, currentChangeCount >= 0 else { return false }
        return currentChangeCount > baselinePasteboardChangeCount
    }
}

public struct KeyboardSessionLifecycle: Equatable, Sendable {
    public enum Activation: Equatable, Sendable {
        case sameSession, newAI, restoreHost, restoreRecent, restoreRecentModeOnly, awaitingDocument
    }
    private enum Visibility: Equatable, Sendable {
        case inactive, awaitingDocument, active(UUID)
    }
    public private(set) var mode: KeyboardWorkspaceMode
    private(set) var preferredInput: KeyboardInputPreference
    public private(set) var recentTicket: RecentReplyResumeTicket?
    private var visibility: Visibility = .inactive

    public init() { self.init(preferredInput: .hostEditing) }
    init(preferredInput: KeyboardInputPreference) {
        self.preferredInput = preferredInput
        mode = preferredInput.workspace
    }
    public var activeDocumentID: UUID? {
        if case .active(let id) = visibility { return id }
        return nil
    }
    public var isActive: Bool {
        if case .active = visibility { return true }
        return false
    }

    /// viewWillAppear and viewDidAppear may both arrive for one activation.
    /// Repeated activation in the same visible document never resets a choice.
    /// A fresh visibility session restores the preferred input unless a Recent
    /// ticket proves a bounded continuation. Changed document identity may restore the empty UI
    /// only: it must never grant access to its prior private payload or pasteboard.
    @discardableResult public mutating func activate(documentID: UUID?,
                                                     restoredTicket: RecentReplyResumeTicket? = nil,
                                                     now: Date = Date()) -> Activation {
        activate(documentID: documentID, restoredTicket: restoredTicket, storedInput: nil, now: now)
    }

    @discardableResult mutating func activate(documentID: UUID?, restoredTicket: RecentReplyResumeTicket?,
                                              storedInput: KeyboardInputPreference?, now: Date) -> Activation {
        if let documentID, visibility == .active(documentID) { return .sameSession }
        if let storedInput { preferredInput = storedInput }
        let candidate = restoredTicket ?? recentTicket
        visibility = documentID.map(Visibility.active) ?? .awaitingDocument
        if let candidate, candidate.isCurrent(now: now) {
            recentTicket = candidate; mode = .recentReplies
            // A missing or changed document can reopen the mode but cannot
            // expose the previous document's source or translation.
            return candidate.isValid(documentID: documentID, now: now) ? .restoreRecent : .restoreRecentModeOnly
        }
        recentTicket = nil; mode = preferredInput.workspace
        guard documentID != nil else { return .awaitingDocument }
        return preferredInput == .hostEditing ? .restoreHost : .newAI
    }

    /// Invoke only for an actual mode choice after coordinator safety guards.
    /// A new explicit Recent selection creates fresh intent and a new deadline.
    public mutating func select(mode: KeyboardWorkspaceMode, documentID: UUID?,
                                changeCount: Int? = nil, now: Date = Date()) {
        self.mode = mode
        if let preference = KeyboardInputPreference(rawValue: mode.rawValue) { preferredInput = preference }
        visibility = documentID.map(Visibility.active) ?? .awaitingDocument
        recentTicket = mode == .recentReplies
            ? RecentReplyResumeTicket(documentID: documentID, createdAt: now,
                                     baselinePasteboardChangeCount: changeCount,
                                     stage: documentID == nil ? .modeOnly : .activePending)
            : nil
    }

    /// Only call after the durable insertion fence and actual host write verify.
    /// Completing an AI send prepares the next AI draft without changing the
    /// translation target. Only an explicit select(.hostEditing) routes host keys.
    public mutating func insertionSucceeded(documentID: UUID? = nil) {
        if let documentID { visibility = .active(documentID) }
        recentTicket = nil; mode = .aiInput
        preferredInput = .aiInput
    }

    /// Mark before attempting a resumed getter, including a denied/unavailable
    /// attempt. Recreating the extension must not silently retry that same copy.
    public mutating func markRecentActive(changeCount: Int?) {
        guard mode == .recentReplies, var ticket = recentTicket, ticket.stage != .modeOnly else { return }
        ticket.stage = .activePending
        if let changeCount, changeCount >= 0 {
            // A reset/rollback is not evidence of a newer copy. Keep the high
            // watermark until explicit paste or a new user-selected flow.
            ticket.baselinePasteboardChangeCount = max(ticket.baselinePasteboardChangeCount ?? changeCount, changeCount)
        }
        recentTicket = ticket
    }

    /// Keep a result visible in the current session. A genuine disappearance
    /// terminates this completed flow; a process replacement without such a
    /// callback can still restore this exact document's bounded active result.
    public mutating func completeRecent() {
        guard mode == .recentReplies, var ticket = recentTicket, ticket.stage != .modeOnly else { return }
        ticket.stage = .activeCompleted; recentTicket = ticket
    }

    /// Clearing/cancelling can revoke continuation while retaining the person's
    /// visible Recent choice. A future activation resumes the preferred input.
    public mutating func invalidateRecentContinuation() { recentTicket = nil }

    public mutating func cancelRecent() {
        recentTicket = nil; mode = preferredInput.workspace
    }

    @discardableResult public mutating func deactivate(now: Date = Date()) -> RecentReplyResumeTicket? {
        visibility = .inactive
        guard mode == .recentReplies, var ticket = recentTicket,
              ticket.isCurrent(now: now) else {
            recentTicket = nil; return nil
        }
        // A completed result ends on dismissal. The mode remains resumable
        // until the same deadline, without retaining the result.
        ticket.stage = ticket.stage == .activeCompleted || ticket.stage == .modeOnly ? .modeOnly : .suspendedCopy
        recentTicket = ticket
        return ticket
    }
}
