import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Content-free diagnostic event for keyboard extension lifecycle and input
/// availability transitions. Never accepts host text, user input, document
/// identifiers, bundle identifiers, or credentials.
public struct KeyboardLifecycleEvent: Codable, Equatable, Sendable {
    public enum Event: String, Codable, Sendable {
        case viewWillAppear
        case viewDidAppear
        case viewWillDisappear
        case viewDidDisappear
        case hostDidEnterBackground
        case hostDidEnterBackgroundIgnoredOtherHost
        case hostWillEnterForeground
        case hostWillEnterForegroundDeferredWindow
        case hostWillEnterForegroundIgnoredOtherHost
        case hostDidBecomeActive
        case hostDidBecomeActiveDeferredWindow
        case hostDidBecomeActiveIgnoredOtherHost
        case reactivatedOnWindowAttach
        case reactivatedOnHostCallback
        case opaqueContextCompositionFallback
        case opaqueContextWriteFallback
        case nativeMarkDisabledAfterCorruption
        case inputBlocked
    }

    public enum EditBlockReason: String, Codable, Sendable {
        case none
        case recentMode
        case draftConflict
        case unverifiedDraftInsertion
        case hostPendingInput
        case unsupportedInteractionState
        case temporaryHostMismatch
        case hostInactive
        case proxyUnavailable
        case opaqueContext
    }

    public let timestamp: Date
    public let event: Event
    public let hostIsActive: Bool
    public let hasWindow: Bool
    public let hasDocumentID: Bool
    public let editBlockReason: EditBlockReason

    public init(timestamp: Date = Date(), event: Event, hostIsActive: Bool, hasWindow: Bool,
                hasDocumentID: Bool, editBlockReason: EditBlockReason) {
        self.timestamp = timestamp
        self.event = event
        self.hostIsActive = hostIsActive
        self.hasWindow = hasWindow
        self.hasDocumentID = hasDocumentID
        self.editBlockReason = editBlockReason
    }
}

/// Process-locked bounded JSON ring stored in the shared App Group directory.
/// Uses its own lock file so diagnostic appends never contend with translation
/// settings or mailbox operations.
public struct KeyboardLifecycleDiagnosticStore: Sendable {
    public static let fileName = "keyboard-lifecycle-diagnostics.json"
    public static let lockFileName = "lifecycle-diagnostics.lock"
    public static let maxEntries = 64
    public static let retention: TimeInterval = 24 * 60 * 60

    public let directory: URL

    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static func live() throws -> Self {
        try Self(directory: SharedStore.live().directory)
    }

    public func append(_ event: KeyboardLifecycleEvent, now: Date? = nil) throws {
        try locked {
            let referenceNow = now ?? event.timestamp
            let cutoff = referenceNow.addingTimeInterval(-Self.retention)
            let existing = (try? readAllUnlocked()) ?? []
            let retained = (existing + [event])
                .filter { $0.timestamp >= cutoff }
                .suffix(Self.maxEntries)
            try writeUnlocked(Array(retained))
        }
    }

    public func load() throws -> [KeyboardLifecycleEvent] {
        try locked { try readAllUnlocked() }
    }

    private func locked<T>(_ action: () throws -> T) throws -> T {
        let fd = open(directory.appendingPathComponent(Self.lockFileName).path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw TranslationFailure.noSharedContainer }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw TranslationFailure.noSharedContainer }
        defer { _ = flock(fd, LOCK_UN) }
        return try action()
    }

    private func readAllUnlocked() throws -> [KeyboardLifecycleEvent] {
        let path = directory.appendingPathComponent(Self.fileName)
        guard FileManager.default.fileExists(atPath: path.path) else { return [] }
        let data = try Data(contentsOf: path)
        return try JSONDecoder().decode([KeyboardLifecycleEvent].self, from: data)
    }

    private func writeUnlocked(_ events: [KeyboardLifecycleEvent]) throws {
        let path = directory.appendingPathComponent(Self.fileName)
        let data = try JSONEncoder().encode(events)
        try data.write(to: path, options: .atomic)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: path.path)
        #endif
        var resource = URLResourceValues()
        resource.isExcludedFromBackup = true
        var excluded = path
        try excluded.setResourceValues(resource)
    }
}

public enum KeyboardLifecycleDiagnostics {
    private actor SerialWriter {
        func append(_ event: KeyboardLifecycleEvent) {
            try? KeyboardLifecycleDiagnosticStore.live().append(event)
        }
    }

    private static let writer = SerialWriter()

    public static func record(_ event: KeyboardLifecycleEvent) {
        Task.detached(priority: .utility) {
            await writer.append(event)
        }
    }
}

/// Pure, testable controller lifecycle state machine for `UIInputViewController`.
/// Prevents cross-host background notifications from deactivating an active
/// instance, preserves foreground activation across transient nil-window states,
/// and allows safe reactivation when UIKit delivers host callbacks to a mounted
/// view outside dismissal.
public struct KeyboardHostActivationState: Equatable, Sendable {
    public struct Effect: Equatable, Sendable {
        public var shouldActivate = false
        public var shouldRefresh = false
        public var shouldStartTimer = false
        public var shouldStopTimer = false
        public var shouldPrepareDisappearance = false
        public var shouldDeactivate = false
        public var forwardHostCallback = false
        public var diagnosticEvent: KeyboardLifecycleEvent.Event?

        public init(shouldActivate: Bool = false, shouldRefresh: Bool = false, shouldStartTimer: Bool = false,
                    shouldStopTimer: Bool = false, shouldPrepareDisappearance: Bool = false,
                    shouldDeactivate: Bool = false, forwardHostCallback: Bool = false,
                    diagnosticEvent: KeyboardLifecycleEvent.Event? = nil) {
            self.shouldActivate = shouldActivate
            self.shouldRefresh = shouldRefresh
            self.shouldStartTimer = shouldStartTimer
            self.shouldStopTimer = shouldStopTimer
            self.shouldPrepareDisappearance = shouldPrepareDisappearance
            self.shouldDeactivate = shouldDeactivate
            self.forwardHostCallback = forwardHostCallback
            self.diagnosticEvent = diagnosticEvent
        }
    }

    public private(set) var hostIsActive = false
    public private(set) var pendingForegroundActivation = false
    public private(set) var isDisappearing = false

    public init() {}

    /// `NSExtensionHost*` notifications carry their owning `NSExtensionContext`
    /// as `notification.object`. When this controller has an `extensionContext`,
    /// ignore notifications posted by any other host instance in the same
    /// extension process.
    public static func matchesExtensionHost(_ notificationObject: AnyObject?, ownContext: AnyObject?) -> Bool {
        guard let ownContext else { return true }
        guard let notificationObject else { return false }
        return notificationObject === ownContext
    }

    public mutating func viewWillAppear() -> Effect {
        isDisappearing = false
        pendingForegroundActivation = false
        hostIsActive = true
        return Effect(shouldActivate: true, shouldRefresh: true, shouldStartTimer: true,
                      diagnosticEvent: .viewWillAppear)
    }

    public mutating func viewDidAppear() -> Effect {
        isDisappearing = false
        pendingForegroundActivation = false
        hostIsActive = true
        return Effect(shouldActivate: true, shouldRefresh: true, shouldStartTimer: true,
                      diagnosticEvent: .viewDidAppear)
    }

    public mutating func viewWillDisappear() -> Effect {
        let wasActive = hostIsActive
        isDisappearing = true
        pendingForegroundActivation = false
        hostIsActive = false
        return Effect(shouldStopTimer: true,
                      shouldPrepareDisappearance: wasActive,
                      shouldDeactivate: wasActive,
                      diagnosticEvent: .viewWillDisappear)
    }

    public mutating func viewDidDisappear() -> Effect {
        isDisappearing = false
        return Effect(diagnosticEvent: .viewDidDisappear)
    }

    public mutating func hostDidEnterBackground(matchesOwnHost: Bool) -> Effect {
        guard matchesOwnHost else {
            return Effect(diagnosticEvent: .hostDidEnterBackgroundIgnoredOtherHost)
        }
        pendingForegroundActivation = false
        guard hostIsActive else {
            return Effect(diagnosticEvent: .hostDidEnterBackground)
        }
        hostIsActive = false
        return Effect(shouldStopTimer: true,
                      shouldPrepareDisappearance: true,
                      shouldDeactivate: true,
                      diagnosticEvent: .hostDidEnterBackground)
    }

    public mutating func hostWillEnterForeground(matchesOwnHost: Bool, isViewLoaded: Bool, hasWindow: Bool) -> Effect {
        guard matchesOwnHost else {
            return Effect(diagnosticEvent: .hostWillEnterForegroundIgnoredOtherHost)
        }
        isDisappearing = false
        guard isViewLoaded, hasWindow else {
            pendingForegroundActivation = true
            return Effect(diagnosticEvent: .hostWillEnterForegroundDeferredWindow)
        }
        pendingForegroundActivation = false
        hostIsActive = true
        return Effect(shouldActivate: true, shouldRefresh: true, shouldStartTimer: true,
                      diagnosticEvent: .hostWillEnterForeground)
    }

    public mutating func hostDidBecomeActive(matchesOwnHost: Bool, isViewLoaded: Bool, hasWindow: Bool) -> Effect {
        guard matchesOwnHost else {
            return Effect(diagnosticEvent: .hostDidBecomeActiveIgnoredOtherHost)
        }
        isDisappearing = false
        guard isViewLoaded, hasWindow else {
            pendingForegroundActivation = true
            return Effect(diagnosticEvent: .hostDidBecomeActiveDeferredWindow)
        }
        if !hostIsActive || pendingForegroundActivation {
            pendingForegroundActivation = false
            hostIsActive = true
            return Effect(shouldActivate: true, shouldRefresh: true, shouldStartTimer: true,
                          diagnosticEvent: .hostDidBecomeActive)
        }
        return Effect()
    }

    public mutating func windowDidAttach(isViewLoaded: Bool, hasWindow: Bool) -> Effect {
        guard isViewLoaded, hasWindow, pendingForegroundActivation, !hostIsActive, !isDisappearing else {
            return Effect()
        }
        pendingForegroundActivation = false
        hostIsActive = true
        return Effect(shouldActivate: true, shouldRefresh: true, shouldStartTimer: true,
                      diagnosticEvent: .reactivatedOnWindowAttach)
    }

    public mutating func hostInputCallback(isViewLoaded: Bool, hasWindow: Bool) -> Effect {
        if hostIsActive {
            return Effect(forwardHostCallback: true)
        }
        guard isViewLoaded, hasWindow, !isDisappearing else {
            return Effect()
        }
        pendingForegroundActivation = false
        hostIsActive = true
        return Effect(shouldActivate: true, shouldRefresh: true, shouldStartTimer: true,
                      forwardHostCallback: true,
                      diagnosticEvent: .reactivatedOnHostCallback)
    }
}
