import UIKit
import SwiftUI

@MainActor final class KeyboardViewController: UIInputViewController {
    private final class ObservingInputView: UIInputView {
        var onWindowAttach: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onWindowAttach?() }
        }
    }

    private var timer: Timer?
    private var standalone: StandaloneKeyboardCoordinator!
    private var hostLifecycle = KeyboardHostActivationState()
    private var hostIsActive: Bool { hostLifecycle.hostIsActive }
    private var hasAttachedWindow: Bool { isViewLoaded && view.window != nil }
    private var keyboardHeight: NSLayoutConstraint?
    private var keyboardMaxHeight: NSLayoutConstraint?
    private var hostViewMaxHeight: NSLayoutConstraint?
    private var inputModeButton: UIButton?
    private var inputModeButtonHeight: NSLayoutConstraint?
    private var isInLayoutPass = false
    private var appearingTransitionDeadline: ContinuousClock.Instant?
    private var isInLayoutTransition: Bool {
        if isInLayoutPass { return true }
        guard let deadline = appearingTransitionDeadline else { return false }
        if ContinuousClock.now >= deadline {
            appearingTransitionDeadline = nil
            return false
        }
        return true
    }

    override func loadView() {
        let keyboardView = ObservingInputView(frame: .zero, inputViewStyle: .keyboard)
        keyboardView.allowsSelfSizing = true
        keyboardView.onWindowAttach = { [weak self] in
            self?.handleWindowAttachmentIfNeeded()
        }
        inputView = keyboardView
        view = keyboardView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        standalone = StandaloneKeyboardCoordinator(proxy: { [weak self] in
            guard let self, self.hostIsActive, self.hasAttachedWindow else { return nil }
            return self.textDocumentProxy
        }, fullAccess: { [weak self] in self?.hasFullAccess ?? false }, nativeHostComposition: true, readClipboardForExplicitEntry: {
            ExplicitRecentPaste.read(from: .general)
        }, pasteboardChangeCount: { UIPasteboard.general.changeCount }, isInLayoutTransition: { [weak self] in
            self?.isInLayoutTransition ?? false
        })
        NotificationCenter.default.addObserver(self, selector: #selector(hostDidEnterBackground(_:)),
                                              name: .NSExtensionHostDidEnterBackground, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(hostWillEnterForeground(_:)),
                                              name: .NSExtensionHostWillEnterForeground, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(hostDidBecomeActive(_:)),
                                              name: .NSExtensionHostDidBecomeActive, object: nil)
        let host = UIHostingController(rootView: KeyboardModeShell(standalone: standalone, dismissKeyboard: { [weak self] in
            self?.dismissKeyboard()
        }))
        addChild(host); view.addSubview(host.view); host.didMove(toParent: self)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        host.view.clipsToBounds = true
        host.view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        host.view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.backgroundColor = .secondarySystemBackground

        let globe = UIButton(type: .system)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.accessibilityLabel = "切换输入法"
        globe.accessibilityIdentifier = "keyboard.globe"
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        view.addSubview(globe); globe.translatesAutoresizingMaskIntoConstraints = false
        inputModeButton = globe

        // Width always belongs to iOS. Keep outer height strongly preferred (999)
        // so it yields cleanly to any required OS encapsulated constraint while
        // preventing host.view from stretching if a system alert expands the window.
        let height = view.heightAnchor.constraint(equalToConstant: KeyboardKeyGridMetrics.portraitHeight)
        height.priority = UILayoutPriority(999)
        keyboardHeight = height
        let maxHeight = view.heightAnchor.constraint(lessThanOrEqualToConstant: KeyboardKeyGridMetrics.portraitHeight)
        maxHeight.priority = UILayoutPriority(999)
        keyboardMaxHeight = maxHeight
        let hostMaxHeight = host.view.heightAnchor.constraint(lessThanOrEqualToConstant: KeyboardKeyGridMetrics.portraitHeight)
        hostMaxHeight.priority = .required
        hostViewMaxHeight = hostMaxHeight
        let hostBottomPreferred = host.view.bottomAnchor.constraint(equalTo: globe.topAnchor)
        hostBottomPreferred.priority = .defaultHigh
        let globeHeight = globe.heightAnchor.constraint(equalToConstant: 0)
        inputModeButtonHeight = globeHeight
        NSLayoutConstraint.activate([
            height,
            maxHeight,
            hostMaxHeight,
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            host.view.bottomAnchor.constraint(lessThanOrEqualTo: globe.topAnchor),
            hostBottomPreferred,
            globe.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: KeyboardKeyGridMetrics.switcherLeadingInset),
            globe.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor),
            globe.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            globe.widthAnchor.constraint(equalToConstant: KeyboardKeyGridMetrics.switcherWidth),
            globeHeight
        ])
        updateKeyboardGeometry()
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        appearingTransitionDeadline = ContinuousClock.now.advanced(by: .milliseconds(200))
        updateKeyboardGeometry()
        _ = applyLifecycleTransition { $0.viewWillAppear() }
    }
    private func startRefreshTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.hostIsActive else { return }
                self.refresh()
            }
        }
    }
    @objc private func hostDidEnterBackground(_ notification: Notification) {
        let matches = KeyboardHostActivationState.matchesExtensionHost(notification.object as AnyObject?,
                                                                       ownContext: extensionContext)
        _ = applyLifecycleTransition { $0.hostDidEnterBackground(matchesOwnHost: matches) }
    }
    @objc private func hostWillEnterForeground(_ notification: Notification) {
        let matches = KeyboardHostActivationState.matchesExtensionHost(notification.object as AnyObject?,
                                                                       ownContext: extensionContext)
        _ = applyLifecycleTransition {
            $0.hostWillEnterForeground(matchesOwnHost: matches, isViewLoaded: isViewLoaded, hasWindow: hasAttachedWindow)
        }
    }
    @objc private func hostDidBecomeActive(_ notification: Notification) {
        let matches = KeyboardHostActivationState.matchesExtensionHost(notification.object as AnyObject?,
                                                                       ownContext: extensionContext)
        _ = applyLifecycleTransition {
            $0.hostDidBecomeActive(matchesOwnHost: matches, isViewLoaded: isViewLoaded, hasWindow: hasAttachedWindow)
        }
    }
    private func handleWindowAttachmentIfNeeded() {
        let effect = applyLifecycleTransition { $0.windowDidAttach(isViewLoaded: isViewLoaded, hasWindow: hasAttachedWindow) }
        if hostIsActive && hasAttachedWindow && !effect.shouldRefresh {
            standalone?.refreshHostControls()
        }
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appearingTransitionDeadline = nil
        updateKeyboardGeometry()
        // The window may only be attached after viewWillAppear. Restore now,
        // while the proxy closure can establish a current host identity.
        _ = applyLifecycleTransition { $0.viewDidAppear() }
        standalone?.notifyLayoutTransitionSettled()
    }
    override func viewWillDisappear(_ animated: Bool) {
        appearingTransitionDeadline = nil
        standalone?.stopSpeaking()
        // Invalidate proxy availability before cancellation/persistence and before
        // UIKit removes the extension's window; queued keys cannot edit a host.
        _ = applyLifecycleTransition { $0.viewWillDisappear() }
        super.viewWillDisappear(animated)
    }
    override func viewDidDisappear(_ animated: Bool) {
        appearingTransitionDeadline = nil
        super.viewDidDisappear(animated)
        _ = applyLifecycleTransition { $0.viewDidDisappear() }
    }
    override func textWillChange(_ textInput: (any UITextInput)?) {
        let effect = applyLifecycleTransition {
            $0.hostInputCallback(isViewLoaded: isViewLoaded, hasWindow: hasAttachedWindow)
        }
        if effect.forwardHostCallback { standalone?.hostWillChange() }
    }
    override func selectionWillChange(_ textInput: (any UITextInput)?) {
        let effect = applyLifecycleTransition {
            $0.hostInputCallback(isViewLoaded: isViewLoaded, hasWindow: hasAttachedWindow)
        }
        if effect.forwardHostCallback { standalone?.hostWillChange() }
    }
    override func textDidChange(_ textInput: (any UITextInput)?) {
        let effect = applyLifecycleTransition {
            $0.hostInputCallback(isViewLoaded: isViewLoaded, hasWindow: hasAttachedWindow)
        }
        if effect.forwardHostCallback { standalone?.hostChanged() }
    }
    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        let effect = applyLifecycleTransition {
            $0.hostInputCallback(isViewLoaded: isViewLoaded, hasWindow: hasAttachedWindow)
        }
        if effect.forwardHostCallback { standalone?.hostChanged(selectionChanged: true) }
    }
    override func viewWillLayoutSubviews() {
        isInLayoutPass = true
        defer { isInLayoutPass = false }
        super.viewWillLayoutSubviews()
        handleWindowAttachmentIfNeeded()
        updateKeyboardGeometry()
    }
    override func viewSafeAreaInsetsDidChange() {
        isInLayoutPass = true
        defer { isInLayoutPass = false }
        super.viewSafeAreaInsetsDidChange()
        updateKeyboardGeometry()
    }
    private func applyLifecycleTransition(
        _ transition: (inout KeyboardHostActivationState) -> KeyboardHostActivationState.Effect
    ) -> KeyboardHostActivationState.Effect {
        var next = hostLifecycle
        let effect = transition(&next)
        if effect.shouldPrepareDisappearance {
            standalone?.prepareForHostDisappearance()
        }
        hostLifecycle = next
        if effect.shouldStopTimer {
            timer?.invalidate(); timer = nil
        }
        if effect.shouldDeactivate {
            standalone?.deactivate()
        }
        if effect.shouldActivate {
            standalone?.activate()
        }
        if effect.shouldRefresh {
            refresh()
        } else if hostIsActive && hasAttachedWindow && effect.diagnosticEvent != nil {
            standalone?.refreshHostControls()
        }
        if effect.shouldStartTimer {
            startRefreshTimer()
        }
        if let diagnostic = effect.diagnosticEvent {
            recordLifecycle(diagnostic)
        }
        return effect
    }
    private func recordLifecycle(_ event: KeyboardLifecycleEvent.Event) {
        let hasWindow = hasAttachedWindow
        let hasDocumentID = hasWindow && UIKitHostDocument.identifier(of: textDocumentProxy) != nil
        let blockReason: KeyboardLifecycleEvent.EditBlockReason =
            hostIsActive ? (standalone?.editBlockReason ?? .none) : .hostInactive
        KeyboardLifecycleDiagnostics.record(.init(
            timestamp: Date(),
            event: event,
            hostIsActive: hostIsActive,
            hasWindow: hasWindow,
            hasDocumentID: hasDocumentID,
            editBlockReason: blockReason
        ))
    }
    private func updateKeyboardGeometry() {
        guard isViewLoaded else { return }
        let compact = traitCollection.verticalSizeClass == .compact ||
            view.window?.windowScene?.interfaceOrientation.isLandscape == true
        let needsOwnSwitcher = needsInputModeSwitchKey
        let preferredHeight: CGFloat = KeyboardKeyGridMetrics.preferredHeight(compact: compact, showsSwitcher: needsOwnSwitcher)
        let maxOuterHeight: CGFloat = KeyboardKeyGridMetrics.maxOuterHeight(compact: compact, showsSwitcher: needsOwnSwitcher)
        let switcherHeight: CGFloat = needsOwnSwitcher ? KeyboardKeyGridMetrics.switcherHeight(compact: compact) : 0
        let maxHostHeight: CGFloat = KeyboardKeyGridMetrics.maxPanelHeight(compact: compact, showsSwitcher: needsOwnSwitcher)
        if keyboardHeight?.constant != preferredHeight { keyboardHeight?.constant = preferredHeight }
        if keyboardMaxHeight?.constant != maxOuterHeight { keyboardMaxHeight?.constant = maxOuterHeight }
        if hostViewMaxHeight?.constant != maxHostHeight { hostViewMaxHeight?.constant = maxHostHeight }
        let targetPreferredSize = CGSize(width: 0, height: preferredHeight)
        if preferredContentSize != targetPreferredSize {
            preferredContentSize = targetPreferredSize
        }
        inputModeButton?.isHidden = !needsOwnSwitcher
        inputModeButton?.accessibilityElementsHidden = !needsOwnSwitcher
        inputModeButton?.setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: compact ? 19 : 25, weight: .regular), forImageIn: .normal)
        if inputModeButtonHeight?.constant != switcherHeight { inputModeButtonHeight?.constant = switcherHeight }
    }
    private func refresh() { standalone?.refresh() }
}
