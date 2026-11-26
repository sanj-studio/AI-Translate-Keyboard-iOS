import Foundation

/// A local cancellation fence. It contains request IDs only, never text or credentials.
/// Keep the fence if mailbox cancellation fails, so polling cannot revive the old result.
public struct KeyboardRequestLifecycle: Sendable {
    public private(set) var cancelledRequestID: UUID?
    public init() {}

    /// Clear local state before attempting fallible shared-container IO.
    /// Repeated cancellation can retry clearing the same mailbox entry.
    public mutating func cancelLocally(pending: inout PendingTranslation?) -> UUID? {
        if let id = pending?.request.id { cancelledRequestID = id }
        pending = nil
        return cancelledRequestID
    }

    public func visiblePending(_ pending: PendingTranslation?) -> PendingTranslation? {
        guard pending?.request.id != cancelledRequestID else { return nil }
        return pending
    }

    /// Call only after the user's new capture has been successfully enqueued.
    public mutating func didEnqueue(requestID: UUID) {
        if requestID != cancelledRequestID { cancelledRequestID = nil }
    }
}
