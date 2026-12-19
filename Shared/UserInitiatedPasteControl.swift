#if canImport(UIKit) && canImport(SwiftUI)
import UIKit
import SwiftUI
import UniformTypeIdentifiers

/// The visible Apple `UIPasteControl` is the manual incoming-message paste entry.
/// This control never reads UIPasteboard during appearance, updates or background
/// work. Its `UIPasteConfigurationSupporting` target is keyboard-owned and cannot
/// write to the host input field.
@MainActor struct UserInitiatedPasteControl: View {
    typealias Delivery = @MainActor @Sendable ([String], UUID) -> Void
    let model: RecentReplyCoordinator
    let receivePanel: Bool
    let onDelivery: Delivery?
    @State private var receiver: Receiver
    @State private var presentationID = UUID()
    @State private var resolvedSize: CGSize
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static func minimumSize(receivePanel: Bool) -> CGSize {
        receivePanel ? CGSize(width: 92, height: 36) : CGSize(width: 88, height: 36)
    }

    init(model: RecentReplyCoordinator, receiver: Receiver? = nil,
         receivePanel: Bool = false, onDelivery: Delivery? = nil) {
        self.model = model
        self.receivePanel = receivePanel
        self.onDelivery = onDelivery
        _receiver = State(initialValue: receiver ?? Receiver(model: model))
        _resolvedSize = State(initialValue: Self.minimumSize(receivePanel: receivePanel))
    }

    var body: some View {
        let scope = presentationID
        // Keep one UIKit UIPasteControl mounted across nativePasteEpoch updates
        // so the keyboard extension's remote UISlotView is not torn down and
        // recreated after every paste or reset. Epoch and scope validation happen
        // inside PasteTarget and Receiver.
        NativeUIPasteControl(
            model: model,
            receiver: receiver,
            presentationID: scope,
            receivePanel: receivePanel,
            onDelivery: onDelivery,
            isEnabled: isEnabled,
            dynamicTypeSize: dynamicTypeSize,
            measuredSize: resolvedSize,
            onResolvedSizeChange: { newSize in
                if resolvedSize != newSize {
                    resolvedSize = newSize
                }
            }
        )
        .frame(width: resolvedSize.width, height: resolvedSize.height)
        .fixedSize()
        .layoutPriority(receivePanel ? 1 : 0)
        .onAppear {
            receiver.bind(model)
            receiver.present(scope)
            receiver.recordCurrentLayout()
        }
        .onDisappear {
            receiver.dismiss(scope)
            // Reappearing cannot revive a delivery from the previous surface.
            presentationID = UUID()
        }
        .onChange(of: ObjectIdentifier(model)) { _, _ in
            receiver.bind(model)
            let fresh = UUID()
            presentationID = fresh
            receiver.present(fresh)
        }
    }

    static func makeConfiguration(receivePanel: Bool) -> UIPasteControl.Configuration {
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconAndLabel
        if receivePanel {
            configuration.cornerStyle = .fixed
            configuration.cornerRadius = 7
        } else {
            configuration.cornerStyle = .capsule
        }
        configuration.baseBackgroundColor = .systemBlue
        configuration.baseForegroundColor = .white
        return configuration
    }

    static func makePasteConfiguration() -> UIPasteConfiguration {
        let configuration = UIPasteConfiguration(forAccepting: NSString.self)
        configuration.addTypeIdentifiers(forAccepting: NSURL.self)
        return configuration
    }

    struct PayloadMetadata: Sendable, Equatable {
        let numberOfItems: Int
        let hasStrings: Bool
        let hasImages: Bool
        let hasURLs: Bool
    }

    // Build provider/system callbacks outside main-actor isolation so Swift 6
    // does not trap if UIKit invokes a completion handler off the main actor;
    // validate presentation and epoch only after hopping to the main actor.
    nonisolated static func systemCallback(receiver: Receiver, presentationID: UUID, epoch: UUID,
                                           onDelivery: Delivery? = nil) -> @Sendable ([String]) -> Void {
        { strings in
            Task { @MainActor in
                receiver.receiveFromSystem(strings, presentationID: presentationID, epoch: epoch, onDelivery: onDelivery)
            }
        }
    }

    @MainActor final class PasteTarget: NSObject, UIPasteConfigurationSupporting {
        var pasteConfiguration: UIPasteConfiguration?
        weak var receiver: Receiver?
        weak var model: RecentReplyCoordinator?
        weak var control: UIPasteControl?
        var presentationID: UUID
        var onDelivery: Delivery?
        var acceptsInput: Bool = true
        private var decodeGeneration: UInt64 = 0

        init(receiver: Receiver, model: RecentReplyCoordinator, presentationID: UUID,
             onDelivery: Delivery?, acceptsInput: Bool) {
            self.receiver = receiver
            self.model = model
            self.presentationID = presentationID
            self.onDelivery = onDelivery
            self.acceptsInput = acceptsInput
            self.pasteConfiguration = UserInitiatedPasteControl.makePasteConfiguration()
            super.init()
        }

        func invalidatePendingDecode() {
            decodeGeneration &+= 1
        }

        func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
            guard acceptsInput, let model, model.active, !itemProviders.isEmpty else { return false }
            guard let acceptable = pasteConfiguration?.acceptableTypeIdentifiers else { return false }
            return itemProviders.contains { provider in
                acceptable.contains { provider.hasItemConformingToTypeIdentifier($0) }
            }
        }

        func paste(itemProviders: [NSItemProvider]) {
            guard acceptsInput, let receiver, let model, model.active else { return }
            let scope = presentationID
            let epoch = model.nativePasteEpoch
            let delivery = onDelivery
            receiver.diagnostics.record(phase: .providerStarted, control: control, providerCount: itemProviders.count)

            decodeGeneration &+= 1
            let generation = decodeGeneration

            let metadata = Self.metadata(for: itemProviders)

            guard !itemProviders.isEmpty else {
                receiver.receiveFromSystem([], presentationID: scope, epoch: epoch,
                                           payloadMetadata: metadata, onDelivery: delivery)
                return
            }

            if itemProviders.count > 1 {
                receiver.receiveFromSystem(Array(repeating: "", count: itemProviders.count),
                                           presentationID: scope, epoch: epoch,
                                           payloadMetadata: metadata, onDelivery: delivery)
                return
            }

            let provider = itemProviders[0]
            let finish = Self.makeProviderCompletion(
                target: self,
                receiver: receiver,
                generation: generation,
                presentationID: scope,
                epoch: epoch,
                payloadMetadata: metadata,
                onDelivery: delivery
            )
            _ = provider.loadTransferable(type: ExplicitRecentPaste.self) { result in
                switch result {
                case .success(let item):
                    finish([item.text])
                case .failure:
                    finish([])
                }
            }
        }

        private static func metadata(for itemProviders: [NSItemProvider]) -> PayloadMetadata {
            let hasStrings = itemProviders.contains { provider in
                provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) ||
                    provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
            }
            let hasImages = itemProviders.contains { provider in
                provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
            }
            let hasURLs = itemProviders.contains { provider in
                provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            }
            return PayloadMetadata(
                numberOfItems: itemProviders.count,
                hasStrings: hasStrings,
                hasImages: hasImages,
                hasURLs: hasURLs
            )
        }

        private func completeProviderDecode(_ strings: [String], receiver: Receiver, generation: UInt64,
                                            presentationID: UUID, epoch: UUID,
                                            payloadMetadata: PayloadMetadata, onDelivery: Delivery?) {
            guard decodeGeneration == generation else { return }
            receiver.receiveFromSystem(strings, presentationID: presentationID, epoch: epoch,
                                       payloadMetadata: payloadMetadata, onDelivery: onDelivery)
        }

        nonisolated private static func makeProviderCompletion(
            target: PasteTarget,
            receiver: Receiver,
            generation: UInt64,
            presentationID: UUID,
            epoch: UUID,
            payloadMetadata: PayloadMetadata,
            onDelivery: Delivery?
        ) -> @Sendable ([String]) -> Void {
            { [weak target] strings in
                Task { @MainActor in
                    target?.completeProviderDecode(
                        strings,
                        receiver: receiver,
                        generation: generation,
                        presentationID: presentationID,
                        epoch: epoch,
                        payloadMetadata: payloadMetadata,
                        onDelivery: onDelivery
                    )
                }
            }
        }
    }

    @MainActor final class Receiver {
        let diagnostics = PasteControlDiagnostics()
        private weak var model: RecentReplyCoordinator?
        private weak var control: UIPasteControl?
        private(set) var presentationID: UUID?

        init(model: RecentReplyCoordinator) { self.model = model }
        func attach(_ control: UIPasteControl?) { self.control = control }
        func recordCurrentLayout() {
            diagnostics.record(phase: .layout, control: control)
        }
        func recordLayout(_ control: UIPasteControl) {
            self.control = control
            diagnostics.record(phase: .layout, control: control)
        }
        func bind(_ model: RecentReplyCoordinator) {
            guard self.model !== model else { return }
            presentationID = nil; self.model = model
        }
        func present(_ id: UUID) { presentationID = id }
        func dismiss(_ id: UUID) {
            guard presentationID == id else { return }
            presentationID = nil
            diagnostics.record(phase: .cancelled, control: control)
        }
        func receiveFromSystem(_ strings: [String], presentationID id: UUID, epoch: UUID,
                               payloadMetadata: PayloadMetadata? = nil,
                               onDelivery: Delivery? = nil) {
            guard presentationID == id, let model, model.active,
                  model.nativePasteEpoch == epoch else { return }
            diagnostics.record(phase: .callback, control: control)
            if let onDelivery {
                let effective = Self.effectivePayloadMetadata(for: strings, providerMetadata: payloadMetadata)
                let isWebLink = effective.hasURLs && strings.count == 1 && ExplicitRecentPaste.isWebLink(strings[0])
                guard UserInitiatedPasteControl.allowsReceivePayload(
                    numberOfItems: effective.numberOfItems,
                    hasStrings: effective.hasStrings,
                    hasImages: effective.hasImages,
                    hasWebLink: isWebLink
                ) else {
                    diagnostics.record(phase: .failed, control: control)
                    model.notice = "复制内容包含图片或不是单一文本，未翻译。可重新复制纯文字后点粘贴。"
                    return
                }
                onDelivery(strings, epoch)
                diagnostics.record(phase: .completed, control: control)
                return
            }
            guard let token = model.beginPaste() else { return }
            guard strings.count == 1 else {
                diagnostics.record(phase: .failed, control: control)
                model.failPaste(token: token, failure: strings.isEmpty ? .emptyOrNonText : .multipleItems)
                return
            }
            model.acceptPaste(text: strings[0], token: token)
            // Representation delivered, not proof of authorization or AI success.
            diagnostics.record(phase: .completed, control: control)
        }

        private static func effectivePayloadMetadata(
            for strings: [String],
            providerMetadata: PayloadMetadata?
        ) -> PayloadMetadata {
            let pasteboard = UIPasteboard.general
            let boardCount = pasteboard.numberOfItems
            if let providerMetadata {
                guard boardCount > 0 else { return providerMetadata }
                return PayloadMetadata(
                    numberOfItems: max(providerMetadata.numberOfItems, boardCount),
                    hasStrings: providerMetadata.hasStrings || pasteboard.hasStrings,
                    hasImages: providerMetadata.hasImages || pasteboard.hasImages,
                    hasURLs: providerMetadata.hasURLs || pasteboard.hasURLs
                )
            }
            if boardCount > 0 {
                return PayloadMetadata(
                    numberOfItems: boardCount,
                    hasStrings: pasteboard.hasStrings,
                    hasImages: pasteboard.hasImages,
                    hasURLs: pasteboard.hasURLs
                )
            }
            let isLink = strings.count == 1 && ExplicitRecentPaste.isWebLink(strings[0])
            return PayloadMetadata(
                numberOfItems: strings.count,
                hasStrings: !strings.isEmpty,
                hasImages: false,
                hasURLs: isLink
            )
        }
    }

    nonisolated static func allowsReceivePayload(numberOfItems: Int, hasStrings: Bool,
                                                  hasImages: Bool, hasWebLink: Bool = false) -> Bool {
        numberOfItems == 1 && ((hasStrings && !hasImages) || hasWebLink)
    }
}

@MainActor private final class PasteControlContainerView: UIView {
    let pasteControl: UIPasteControl
    var onLayout: ((UIPasteControl) -> Void)?
    var onResolvedSizeChange: ((CGSize) -> Void)?
    private let minimumSize: CGSize
    private var lastReportedSize: CGSize = .zero

    init(configuration: UIPasteControl.Configuration, minimumSize: CGSize) {
        self.pasteControl = UIPasteControl(configuration: configuration)
        self.minimumSize = minimumSize
        super.init(frame: .zero)
        backgroundColor = .clear
        clipsToBounds = false
        isAccessibilityElement = false

        pasteControl.translatesAutoresizingMaskIntoConstraints = false
        pasteControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pasteControl.setContentHuggingPriority(.defaultLow, for: .vertical)
        pasteControl.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        pasteControl.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
        addSubview(pasteControl)
        NSLayoutConstraint.activate([
            pasteControl.leadingAnchor.constraint(equalTo: leadingAnchor),
            pasteControl.trailingAnchor.constraint(equalTo: trailingAnchor),
            pasteControl.topAnchor.constraint(equalTo: topAnchor),
            pasteControl.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        let scheduleSync: @MainActor (PasteControlContainerView) -> Void = { container in
            Task { @MainActor [weak container] in
                guard let container else { return }
                container.syncResolvedSizeIfNeeded(forceNotify: true)
                container.setNeedsLayout()
                container.onLayout?(container.pasteControl)
            }
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
            (self: PasteControlContainerView, _) in
            scheduleSync(self)
        }
        pasteControl.registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
            [weak self] (_: UIPasteControl, _) in
            guard let self else { return }
            scheduleSync(self)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize {
        resolvedContentSize()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        resolvedContentSize()
    }

    func resolvedContentSize() -> CGSize {
        let intrinsic = pasteControl.intrinsicContentSize
        let fitting = pasteControl.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                       height: CGFloat.greatestFiniteMagnitude))
        func positive(_ value: CGFloat) -> CGFloat {
            value.isFinite && value > 0 && value != UIView.noIntrinsicMetric ? value : 0
        }
        let width = max(positive(intrinsic.width), positive(fitting.width), minimumSize.width)
        let height = max(positive(intrinsic.height), positive(fitting.height), minimumSize.height)
        return CGSize(width: ceil(width), height: ceil(height))
    }

    func syncResolvedSizeIfNeeded(forceNotify: Bool = false) {
        let resolved = resolvedContentSize()
        guard forceNotify || resolved != lastReportedSize else { return }
        lastReportedSize = resolved
        invalidateIntrinsicContentSize()
        let callback = onResolvedSizeChange
        Task { @MainActor in
            callback?(resolved)
        }
    }

    override func updateConstraints() {
        super.updateConstraints()
        syncResolvedSizeIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncResolvedSizeIfNeeded()
        onLayout?(pasteControl)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncResolvedSizeIfNeeded(forceNotify: true)
                self.setNeedsLayout()
                self.onLayout?(self.pasteControl)
            }
        }
    }
}

@MainActor private struct NativeUIPasteControl: UIViewRepresentable {
    let model: RecentReplyCoordinator
    let receiver: UserInitiatedPasteControl.Receiver
    let presentationID: UUID
    let receivePanel: Bool
    let onDelivery: UserInitiatedPasteControl.Delivery?
    let isEnabled: Bool
    let dynamicTypeSize: DynamicTypeSize
    let measuredSize: CGSize
    let onResolvedSizeChange: @MainActor (CGSize) -> Void

    final class Coordinator {
        let target: UserInitiatedPasteControl.PasteTarget

        init(target: UserInitiatedPasteControl.PasteTarget) {
            self.target = target
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(target: UserInitiatedPasteControl.PasteTarget(
            receiver: receiver,
            model: model,
            presentationID: presentationID,
            onDelivery: onDelivery,
            acceptsInput: isEnabled && model.active
        ))
    }

    func makeUIView(context: Context) -> PasteControlContainerView {
        let minimumSize = receivePanel ? CGSize(width: 92, height: 36) : CGSize(width: 88, height: 36)
        let container = PasteControlContainerView(
            configuration: UserInitiatedPasteControl.makeConfiguration(receivePanel: receivePanel),
            minimumSize: minimumSize
        )
        let control = container.pasteControl
        control.target = context.coordinator.target
        context.coordinator.target.control = control
        applyAccessibility(to: control)
        control.isUserInteractionEnabled = isEnabled && model.active
        receiver.attach(control)
        container.onLayout = { [weak receiver] pasteControl in
            receiver?.recordLayout(pasteControl)
        }
        container.onResolvedSizeChange = onResolvedSizeChange
        return container
    }

    func updateUIView(_ uiView: PasteControlContainerView, context: Context) {
        let target = context.coordinator.target
        if target.model !== model || target.presentationID != presentationID {
            target.invalidatePendingDecode()
        }
        target.receiver = receiver
        target.model = model
        target.presentationID = presentationID
        target.onDelivery = onDelivery
        let interactive = isEnabled && model.active
        target.acceptsInput = interactive

        let control = uiView.pasteControl
        if (control.target as AnyObject?) !== target {
            control.target = target
        }
        target.control = control
        applyAccessibility(to: control)
        control.isUserInteractionEnabled = interactive
        receiver.attach(control)
        uiView.onLayout = { [weak receiver] pasteControl in
            receiver?.recordLayout(pasteControl)
        }
        uiView.onResolvedSizeChange = onResolvedSizeChange
        uiView.syncResolvedSizeIfNeeded()
    }

    static func dismantleUIView(_ uiView: PasteControlContainerView, coordinator: Coordinator) {
        coordinator.target.invalidatePendingDecode()
        uiView.onLayout = nil
        uiView.onResolvedSizeChange = nil
        uiView.pasteControl.target = nil
        coordinator.target.control = nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PasteControlContainerView, context: Context) -> CGSize? {
        uiView.resolvedContentSize()
    }

    private func applyAccessibility(to control: UIPasteControl) {
        if receivePanel {
            control.accessibilityIdentifier = "quickReceive.paste"
            control.accessibilityLabel = "粘贴"
            control.accessibilityHint = "粘贴并翻译成中文，结果显示在键盘内"
        } else {
            control.accessibilityIdentifier = "recent.paste"
            control.accessibilityLabel = "粘贴"
            control.accessibilityHint = "把主动复制的文本粘贴到键盘内部，不改动聊天输入框"
        }
    }
}

/// Receiving-only space: adjacent labels/actions cannot crowd the native paste
/// surface as its asynchronous intrinsic size or Dynamic Type changes. This
/// occupies the existing overlay, never changes the sending keyboard's geometry.
@MainActor struct NativePasteControlRow: View {
    let model: RecentReplyCoordinator
    var receiver: UserInitiatedPasteControl.Receiver? = nil
    var contentAlignment: Alignment = .center
    var body: some View {
        HStack(spacing: 0) {
            UserInitiatedPasteControl(model: model, receiver: receiver).fixedSize()
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: contentAlignment)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recent.pasteSurface")
    }
}
#endif
