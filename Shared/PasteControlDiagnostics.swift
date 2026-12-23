import Foundation

/// Content-free trace of one explicit press of the keyboard toolbar Paste button.
struct KeyboardToolbarPasteTrace: Codable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case inserted, inactive, blockedEditingState, composing, fullAccessRequired
        case proxyUnavailable, documentUnavailable, documentChanged, caretUnavailable, positionChanged, recheckExpired
        case clipboardChanged, clipboardVersionUnavailable, clipboardUnavailable, invalidText, newlineOnly
        case superseded, localWriteFailed, writeUnverified
    }

    enum CompositionScope: String, Codable, Sendable {
        case none, currentOrUnverified, otherDocument
    }

    struct HostSample: Codable, Sendable {
        let extensionActive: Bool
        let stateVersion: UInt64
        let proxyAvailable: Bool
        let documentIdentified: Bool
        let documentBound: Bool
        let beforeAvailable: Bool
        let afterAvailable: Bool
        let caretConfirmed: Bool
        let hasSelection: Bool?
        let compositionScope: CompositionScope?

        init(active: Bool, version: UInt64, point: KeyboardInsertionPoint?, bound: UUID?,
             compositionScope: CompositionScope) {
            extensionActive = active
            stateVersion = version
            proxyAvailable = point != nil
            documentIdentified = point?.snapshot.documentID != nil
            documentBound = documentIdentified && point?.snapshot.documentID == bound
            beforeAvailable = point?.snapshot.before != nil
            afterAvailable = point?.snapshot.after != nil
            caretConfirmed = point?.canInsertWithoutReplacingSelection == true
            hasSelection = documentIdentified ? point?.snapshot.hasSelection : nil
            self.compositionScope = compositionScope
        }
    }

    let traceID: UUID
    let clickedAt: Date
    let atClick: HostSample
    let atEnd: HostSample
    let clipboardVersionChanged: Bool?
    let recheckMilliseconds: Double?
    let elapsedMilliseconds: Double
    let outcome: Outcome

    static func record(_ trace: Self) {
        Task.detached(priority: .utility) {
            try? SharedStore.live().recordKeyboardToolbarPaste(trace)
        }
    }
}

#if canImport(UIKit)
import UIKit

/// One short-lived, content-free sample of the local keyboard paste button.
/// These events cannot establish paste authorization or count system dialogs.
/// No pasteboard content, source text, error or credential is accepted.
@MainActor final class PasteControlDiagnostics {
    enum Phase: String, Codable {
        case touch, callback, providerStarted, completed, failed, cancelled, layout
    }

    struct ControlMetrics: Sendable, Equatable {
        let bounds: CGRect
        let isEnabled: Bool
        let windowAttached: Bool
        let contentSizeCategory: String
        let alpha: CGFloat
        let hidden: Bool
        let isUserInteractionEnabled: Bool

        init(
            bounds: CGRect,
            isEnabled: Bool,
            windowAttached: Bool,
            contentSizeCategory: String,
            alpha: CGFloat = 1,
            hidden: Bool = false,
            isUserInteractionEnabled: Bool? = nil
        ) {
            self.bounds = bounds
            self.isEnabled = isEnabled
            self.windowAttached = windowAttached
            self.contentSizeCategory = contentSizeCategory
            self.alpha = alpha
            self.hidden = hidden
            self.isUserInteractionEnabled = isUserInteractionEnabled ?? isEnabled
        }
    }

    struct DiagnosticSummary: Equatable {
        let phase: Phase
        let controlProvided: Bool
        let boundsWidth: Double?
        let boundsHeight: Double?
        let isEnabled: Bool?
        let windowAttached: Bool?
        let providerCount: Int?
    }

    private struct Size: Codable, Equatable {
        let width: Double?
        let height: Double?
        init(_ value: CGSize) {
            width = Self.finite(value.width); height = Self.finite(value.height)
        }
        static func finite(_ value: CGFloat) -> Double? {
            value.isFinite ? Double(value) : nil
        }
    }
    private struct Bounds: Codable, Equatable {
        let x: Double?
        let y: Double?
        let size: Size
        init(_ value: CGRect) {
            x = Size.finite(value.origin.x); y = Size.finite(value.origin.y)
            size = Size(value.size)
        }
    }
    private struct ControlSample: Codable, Equatable {
        let bounds: Bounds
        let intrinsicContentSize: Size
        let windowAttached: Bool
        let alpha: Double?
        let hidden: Bool
        let isEnabled: Bool
        let isUserInteractionEnabled: Bool
        let contentSizeCategory: String

        init(_ metrics: ControlMetrics) {
            bounds = Bounds(metrics.bounds)
            intrinsicContentSize = Size(metrics.bounds.size)
            windowAttached = metrics.windowAttached
            alpha = Size.finite(metrics.alpha)
            hidden = metrics.hidden
            isEnabled = metrics.isEnabled
            isUserInteractionEnabled = metrics.isUserInteractionEnabled
            contentSizeCategory = String(metrics.contentSizeCategory.prefix(128))
        }
    }
    private struct Event: Codable {
        let phase: Phase
        let relativeSeconds: TimeInterval
        let providerCount: Int?
        let controlProvided: Bool
        let control: ControlSample?
    }
    private struct Snapshot: Encodable {
        let schemaVersion = 1
        let controlID: UUID
        let capturedAt: Date
        let expiresAt: Date
        let lifetimeSeconds: Int
        let history = false
        let establishesAuthorization = false
        let countsSystemDialogs = false
        let events: [Event]
    }
    private struct Expiry: Decodable { let expiresAt: Date }

    private static let lifetime: TimeInterval = 120
    private static let maximumBytes = 8_192
    private static var latestRecord: UInt64 = 0
    private let controlID = UUID()
    private let startedAt = ProcessInfo.processInfo.systemUptime
    private var events: [Event] = []
    private var pendingWrite: Task<Void, Never>?

    var recordedSummaries: [DiagnosticSummary] {
        events.map {
            DiagnosticSummary(
                phase: $0.phase,
                controlProvided: $0.controlProvided,
                boundsWidth: $0.control?.bounds.size.width,
                boundsHeight: $0.control?.bounds.size.height,
                isEnabled: $0.control?.isEnabled,
                windowAttached: $0.control?.windowAttached,
                providerCount: $0.providerCount
            )
        }
    }

    /// Synchronously samples public UI layout metrics only. Encoding and disk
    /// I/O are deferred until a MainActor task yields.
    func record(phase: Phase, metrics: ControlMetrics? = nil, providerCount: Int? = nil) {
        let relative = max(0, ProcessInfo.processInfo.systemUptime - startedAt)
        events.removeAll { relative - $0.relativeSeconds >= Self.lifetime }
        let sample = metrics.map(ControlSample.init)
        let count = providerCount.map { min(1_000_000, max(0, $0)) }
        if phase == .layout, let previous = events.last(where: { $0.phase == .layout }),
           previous.control == sample, previous.providerCount == count { return }
        events.append(.init(phase: phase, relativeSeconds: relative,
                            providerCount: count, controlProvided: metrics != nil, control: sample))
        if events.count > 8 { events.removeFirst(events.count - 8) }

        Self.latestRecord &+= 1
        let version = Self.latestRecord
        let capturedAt = Date()
        pendingWrite?.cancel()
        pendingWrite = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, Self.latestRecord == version else { return }
            self.pendingWrite = nil
            self.writeLatest(capturedAt: capturedAt)
        }
    }

    private func writeLatest(capturedAt: Date) {
        let snapshot = Snapshot(controlID: controlID, capturedAt: capturedAt,
                                expiresAt: capturedAt.addingTimeInterval(Self.lifetime),
                                lifetimeSeconds: Int(Self.lifetime), events: events)
        do {
            let data = try JSONEncoder().encode(snapshot)
            guard data.count <= Self.maximumBytes else { return }
            let file = try SharedStore.live().directory.appendingPathComponent("paste-control-diagnostics.json")
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            try FileManager.default.setAttributes([.posixPermissions: 0o600,
                .protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            var excluded = file; try excluded.setResourceValues(values)
            // Best-effort physical removal while this process remains alive.
            // A later writer is protected by checking its own expiry, not by
            // assuming this instance still owns the one shared diagnostics file.
            Task { @MainActor in
                do { try await Task.sleep(for: .seconds(Self.lifetime)) } catch { return }
                guard let bytes = try? Data(contentsOf: file), bytes.count <= Self.maximumBytes,
                      let expiry = try? JSONDecoder().decode(Expiry.self, from: bytes),
                      expiry.expiresAt <= Date() else { return }
                try? FileManager.default.removeItem(at: file)
            }
        } catch {
            // Diagnostics are optional. Never log raw errors or disturb paste.
        }
    }
}
#endif
