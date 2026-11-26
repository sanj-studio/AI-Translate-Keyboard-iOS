import UIKit
import SwiftUI

@MainActor final class KeyboardViewController: UIInputViewController {
    private var timer: Timer?
    private var standalone: StandaloneKeyboardCoordinator!
    private var hostIsActive = false
    private var keyboardHeight: NSLayoutConstraint?
    private var inputModeButton: UIButton?
    private var inputModeButtonHeight: NSLayoutConstraint?

    override func loadView() {
        let keyboardView = UIInputView(frame: .zero, inputViewStyle: .keyboard)
        keyboardView.allowsSelfSizing = true
        inputView = keyboardView
        view = keyboardView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        standalone = StandaloneKeyboardCoordinator(proxy: { [weak self] in
            guard let self, self.hostIsActive, self.isViewLoaded,
                  self.view.window != nil else { return nil }
            return self.textDocumentProxy
        }, fullAccess: { [weak self] in self?.hasFullAccess ?? false }, nativeHostComposition: true, readClipboardForExplicitEntry: {
            let pasteboard = UIPasteboard.general
            // Reject mixed image+text and image-only clipboards before asking
            // iOS for any payload. The subsequent String read remains subject
            // to the system's paste consent and permission behavior.
            guard pasteboard.numberOfItems == 1, pasteboard.hasStrings,
                  !pasteboard.hasImages else { return nil }
            return pasteboard.string
        }, pasteboardChangeCount: { UIPasteboard.general.changeCount })
        NotificationCenter.default.addObserver(self, selector: #selector(hostDidEnterBackground),
                                              name: .NSExtensionHostDidEnterBackground, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(hostWillEnterForeground),
                                              name: .NSExtensionHostWillEnterForeground, object: nil)
        let host = UIHostingController(rootView: KeyboardModeShell(standalone: standalone, dismissKeyboard: { [weak self] in
            self?.dismissKeyboard()
        }))
        addChild(host); view.addSubview(host.view); host.didMove(toParent: self)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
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

        // Width always belongs to iOS. This is a preference, not an override of
        // system-required geometry; the panel uses the height actually assigned.
        let height = view.heightAnchor.constraint(equalToConstant: KeyboardKeyGridMetrics.portraitHeight)
        height.priority = .defaultHigh
        keyboardHeight = height
        let globeHeight = globe.heightAnchor.constraint(equalToConstant: 0)
        inputModeButtonHeight = globeHeight
        NSLayoutConstraint.activate([
            height,
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: globe.topAnchor),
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
        hostIsActive = true
        standalone.activate()
        refresh()
        startRefreshTimer()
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
    @objc private func hostDidEnterBackground() {
        guard hostIsActive else { return }
        standalone?.prepareForHostDisappearance()
        hostIsActive = false; timer?.invalidate(); standalone?.deactivate()
    }
    @objc private func hostWillEnterForeground() {
        guard isViewLoaded, view.window != nil else { return }
        hostIsActive = true; standalone.activate(); refresh(); startRefreshTimer()
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hostIsActive = true
        // The window may only be attached after viewWillAppear. Restore now,
        // while the proxy closure can establish a current host identity.
        standalone.activate()
        refresh()
    }
    override func viewWillDisappear(_ animated: Bool) {
        // Invalidate proxy availability before cancellation/persistence and before
        // UIKit removes the extension's window; queued keys cannot edit a host.
        let wasActive = hostIsActive
        if wasActive { standalone?.prepareForHostDisappearance() }
        hostIsActive = false
        timer?.invalidate(); timer = nil
        if wasActive { standalone?.deactivate() }
        super.viewWillDisappear(animated)
    }
    override func textWillChange(_ textInput: (any UITextInput)?) { if hostIsActive { standalone?.hostWillChange() } }
    override func selectionWillChange(_ textInput: (any UITextInput)?) { if hostIsActive { standalone?.hostWillChange() } }
    override func textDidChange(_ textInput: (any UITextInput)?) { if hostIsActive { standalone?.hostChanged() } }
    override func selectionDidChange(_ textInput: (any UITextInput)?) { if hostIsActive { standalone?.hostChanged(selectionChanged: true) } }
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateKeyboardGeometry()
    }
    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateKeyboardGeometry()
    }
    private func updateKeyboardGeometry() {
        guard isViewLoaded else { return }
        let compact = traitCollection.verticalSizeClass == .compact ||
            view.window?.windowScene?.interfaceOrientation.isLandscape == true
        let needsOwnSwitcher = needsInputModeSwitchKey
        let preferredHeight: CGFloat = KeyboardKeyGridMetrics.preferredHeight(compact: compact, showsSwitcher: needsOwnSwitcher)
        if keyboardHeight?.constant != preferredHeight { keyboardHeight?.constant = preferredHeight }
        inputModeButton?.isHidden = !needsOwnSwitcher
        inputModeButton?.accessibilityElementsHidden = !needsOwnSwitcher
        inputModeButton?.setPreferredSymbolConfiguration(
            UIImage.SymbolConfiguration(pointSize: compact ? 19 : 25, weight: .regular), forImageIn: .normal)
        let switcherHeight: CGFloat = needsOwnSwitcher ? KeyboardKeyGridMetrics.switcherHeight(compact: compact) : 0
        if inputModeButtonHeight?.constant != switcherHeight { inputModeButtonHeight?.constant = switcherHeight }
    }
    private func refresh() { standalone?.refresh() }
}
