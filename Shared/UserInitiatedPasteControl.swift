#if canImport(UIKit) && canImport(SwiftUI)
import UIKit
import SwiftUI

/// Local SwiftUI manual incoming-message paste entry.
/// Never relies on cross-process `_UISlotView` / `UIPasteControl`, and never
/// reads `UIPasteboard` during appearance, updates, or background work.
/// Clipboard access happens only on explicit button tap after verifying active
/// scope, epoch, and Full Access.
@MainActor struct UserInitiatedPasteControl: View {
    typealias Delivery = @MainActor @Sendable ([String], UUID) -> Void
    typealias PasteboardProvider = @MainActor () -> UIPasteboard

    let model: RecentReplyCoordinator
    let receivePanel: Bool
    let onDelivery: Delivery?
    let pasteboard: PasteboardProvider
    @State private var receiver: Receiver
    @State private var presentationID = UUID()
    @State private var measuredFrame: CGRect = .zero
    @State private var isMounted = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let fullAccessNotice = "请在系统设置中开启「允许完全访问」（设置 → 通用 → 键盘），开启后再点粘贴。"
    private static let emptyClipboardNotice = "剪贴板为空，请先复制一条文字消息后再点粘贴。"
    private static let multipleItemsNotice = "复制内容包含多个项目，未翻译。请每次复制一条纯文字后再点粘贴。"
    private static let imageOrUnsupportedNotice = "复制内容包含图片或不是单一文本，未翻译。可重新复制纯文字后点粘贴。"
    private static let nonTextNotice = "剪贴板没有可粘贴的纯文字或网页链接，请重新复制后再点粘贴。"

    private var isInteractive: Bool { isEnabled && model.active }

    init(
        model: RecentReplyCoordinator,
        receiver: Receiver? = nil,
        receivePanel: Bool = false,
        onDelivery: Delivery? = nil,
        pasteboard: @escaping PasteboardProvider = { .general }
    ) {
        self.model = model
        self.receivePanel = receivePanel
        self.onDelivery = onDelivery
        self.pasteboard = pasteboard
        _receiver = State(initialValue: receiver ?? Receiver(model: model))
    }

    var body: some View {
        let scope = presentationID
        Button {
            receiver.triggerLocalPaste(
                presentationID: scope,
                epoch: model.nativePasteEpoch,
                isEnabled: isEnabled,
                onDelivery: onDelivery,
                pasteboard: pasteboard
            )
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "doc.on.clipboard")
                    .font(receivePanel ? .system(size: 13, weight: .semibold) : .subheadline.weight(.semibold))
                Text("粘贴")
                    .font(receivePanel ? .system(size: 14, weight: .semibold) : .subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, receivePanel ? 12 : 14)
            .padding(.vertical, receivePanel ? 7 : 8)
            .frame(minWidth: receivePanel ? 84 : 88, minHeight: receivePanel ? 34 : 36)
            .background {
                if receivePanel {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(uiColor: .systemBlue))
                } else {
                    Capsule()
                        .fill(Color(uiColor: .systemBlue))
                }
            }
            .contentShape(receivePanel ? AnyShape(RoundedRectangle(cornerRadius: 8, style: .continuous)) : AnyShape(Capsule()))
        }
        .buttonStyle(LocalPasteButtonStyle(isInteractive: isInteractive))
        .fixedSize()
        .layoutPriority(receivePanel ? 1 : 0)
        .accessibilityIdentifier(receivePanel ? "quickReceive.paste" : "recent.paste")
        .accessibilityLabel("粘贴")
        .accessibilityHint(
            receivePanel
                ? "粘贴并翻译成中文，结果显示在键盘内"
                : "把主动复制的文本粘贴到键盘内部，不改动聊天输入框"
        )
        .background {
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                Color.clear
                    .onAppear {
                        updateLayoutMetrics(frame)
                    }
                    .onChange(of: frame) { _, newFrame in
                        updateLayoutMetrics(newFrame)
                    }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onAppear {
            isMounted = true
            receiver.bind(model)
            receiver.present(scope)
            if measuredFrame.width > 0 && measuredFrame.height > 0 {
                recordLayoutMetrics(measuredFrame)
            }
        }
        .onDisappear {
            isMounted = false
            receiver.dismiss(scope)
            // Reappearing cannot revive a delivery from the previous surface.
            presentationID = UUID()
        }
        .onChange(of: ObjectIdentifier(model)) { _, _ in
            receiver.bind(model)
            let fresh = UUID()
            presentationID = fresh
            receiver.present(fresh)
            if measuredFrame.width > 0 && measuredFrame.height > 0 {
                recordLayoutMetrics(measuredFrame)
            }
        }
        .onChange(of: isInteractive) { _, _ in
            if measuredFrame.width > 0 && measuredFrame.height > 0 {
                recordLayoutMetrics(measuredFrame)
            }
        }
        .onChange(of: dynamicTypeSize) { _, _ in
            if measuredFrame.width > 0 && measuredFrame.height > 0 {
                recordLayoutMetrics(measuredFrame)
            }
        }
    }

    private func updateLayoutMetrics(_ frame: CGRect) {
        measuredFrame = frame
        guard frame.width > 0 && frame.height > 0 else { return }
        recordLayoutMetrics(frame)
    }

    private func recordLayoutMetrics(_ frame: CGRect) {
        receiver.recordLayout(
            PasteControlDiagnostics.ControlMetrics(
                bounds: frame,
                isEnabled: isInteractive,
                windowAttached: isMounted && frame.width > 0 && frame.height > 0,
                contentSizeCategory: UIContentSizeCategory(dynamicTypeSize).rawValue
            )
        )
    }

    struct PayloadMetadata: Sendable, Equatable {
        let numberOfItems: Int
        let hasStrings: Bool
        let hasImages: Bool
        let hasURLs: Bool
    }

    // Build callbacks outside main-actor isolation so Swift 6 does not trap if
    // invoked off the main actor; validate presentation and epoch only after
    // hopping to the main actor.
    nonisolated static func systemCallback(
        receiver: Receiver,
        presentationID: UUID,
        epoch: UUID,
        onDelivery: Delivery? = nil
    ) -> @Sendable ([String]) -> Void {
        { strings in
            Task { @MainActor in
                receiver.receiveFromSystem(strings, presentationID: presentationID, epoch: epoch, onDelivery: onDelivery)
            }
        }
    }

    @MainActor final class Receiver {
        let diagnostics = PasteControlDiagnostics()
        private weak var model: RecentReplyCoordinator?
        private(set) var latestMetrics: PasteControlDiagnostics.ControlMetrics?
        private(set) var presentationID: UUID?

        init(model: RecentReplyCoordinator) { self.model = model }

        func recordLayout(_ metrics: PasteControlDiagnostics.ControlMetrics) {
            latestMetrics = metrics
            diagnostics.record(phase: .layout, metrics: metrics)
        }

        func recordCurrentLayout() {
            diagnostics.record(phase: .layout, metrics: latestMetrics)
        }

        func bind(_ model: RecentReplyCoordinator) {
            guard self.model !== model else { return }
            presentationID = nil
            self.model = model
        }

        func present(_ id: UUID) { presentationID = id }

        func dismiss(_ id: UUID) {
            guard presentationID == id else { return }
            presentationID = nil
            diagnostics.record(phase: .cancelled, metrics: latestMetrics)
        }

        /// Handles an explicit tap on the local SwiftUI paste button.
        /// Validates presentation scope, active state, epoch, and Full Access
        /// before reading from `pasteboard()`.
        func triggerLocalPaste(
            presentationID id: UUID,
            epoch: UUID,
            isEnabled: Bool = true,
            onDelivery: Delivery? = nil,
            pasteboard: PasteboardProvider = { .general }
        ) {
            diagnostics.record(phase: .touch, metrics: latestMetrics)
            guard isEnabled,
                  presentationID == id,
                  let model,
                  model.active,
                  model.nativePasteEpoch == epoch,
                  model.scopeIsCurrent?() != false else {
                diagnostics.record(phase: .cancelled, metrics: latestMetrics)
                return
            }

            guard model.hasFullAccess else {
                diagnostics.record(phase: .failed, metrics: latestMetrics)
                model.notice = UserInitiatedPasteControl.fullAccessNotice
                return
            }

            let board = pasteboard()
            let numberOfItems = board.numberOfItems
            let hasStrings = board.hasStrings
            let hasImages = board.hasImages
            let hasURLs = board.hasURLs
            let metadata = PayloadMetadata(
                numberOfItems: numberOfItems,
                hasStrings: hasStrings,
                hasImages: hasImages,
                hasURLs: hasURLs
            )

            guard numberOfItems > 0 else {
                diagnostics.record(phase: .failed, metrics: latestMetrics, providerCount: 0)
                model.notice = UserInitiatedPasteControl.emptyClipboardNotice
                return
            }

            guard numberOfItems == 1 else {
                diagnostics.record(phase: .failed, metrics: latestMetrics, providerCount: numberOfItems)
                model.notice = UserInitiatedPasteControl.multipleItemsNotice
                return
            }

            guard let extracted = ExplicitRecentPaste.read(from: board) else {
                diagnostics.record(phase: .failed, metrics: latestMetrics, providerCount: numberOfItems)
                model.notice = hasImages
                    ? UserInitiatedPasteControl.imageOrUnsupportedNotice
                    : UserInitiatedPasteControl.nonTextNotice
                return
            }

            let trimmed = extracted.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                diagnostics.record(phase: .failed, metrics: latestMetrics, providerCount: numberOfItems)
                model.notice = UserInitiatedPasteControl.nonTextNotice
                return
            }

            let isWebLink = hasURLs && ExplicitRecentPaste.isWebLink(trimmed)
            guard UserInitiatedPasteControl.allowsReceivePayload(
                numberOfItems: numberOfItems,
                hasStrings: hasStrings,
                hasImages: hasImages,
                hasWebLink: isWebLink
            ) else {
                diagnostics.record(phase: .failed, metrics: latestMetrics, providerCount: numberOfItems)
                model.notice = UserInitiatedPasteControl.imageOrUnsupportedNotice
                return
            }

            receiveFromSystem(
                [extracted],
                presentationID: id,
                epoch: epoch,
                payloadMetadata: metadata,
                onDelivery: onDelivery
            )
        }

        func receiveFromSystem(
            _ strings: [String],
            presentationID id: UUID,
            epoch: UUID,
            payloadMetadata: PayloadMetadata? = nil,
            onDelivery: Delivery? = nil
        ) {
            guard presentationID == id,
                  let model,
                  model.active,
                  model.nativePasteEpoch == epoch else { return }
            diagnostics.record(phase: .callback, metrics: latestMetrics, providerCount: strings.count)
            if let onDelivery {
                let effective = Self.effectivePayloadMetadata(for: strings, providerMetadata: payloadMetadata)
                let isWebLink = effective.hasURLs && strings.count == 1 && ExplicitRecentPaste.isWebLink(strings[0])
                guard UserInitiatedPasteControl.allowsReceivePayload(
                    numberOfItems: effective.numberOfItems,
                    hasStrings: effective.hasStrings,
                    hasImages: effective.hasImages,
                    hasWebLink: isWebLink
                ) else {
                    diagnostics.record(phase: .failed, metrics: latestMetrics, providerCount: effective.numberOfItems)
                    model.notice = UserInitiatedPasteControl.imageOrUnsupportedNotice
                    return
                }
                onDelivery(strings, epoch)
                diagnostics.record(phase: .completed, metrics: latestMetrics, providerCount: strings.count)
                return
            }
            guard let token = model.beginPaste() else { return }
            guard strings.count == 1 else {
                diagnostics.record(phase: .failed, metrics: latestMetrics, providerCount: strings.count)
                model.failPaste(token: token, failure: strings.isEmpty ? .emptyOrNonText : .multipleItems)
                return
            }
            model.acceptPaste(text: strings[0], token: token)
            diagnostics.record(phase: .completed, metrics: latestMetrics, providerCount: 1)
        }

        private static func effectivePayloadMetadata(
            for strings: [String],
            providerMetadata: PayloadMetadata?
        ) -> PayloadMetadata {
            if let providerMetadata {
                return providerMetadata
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

    nonisolated static func allowsReceivePayload(
        numberOfItems: Int,
        hasStrings: Bool,
        hasImages: Bool,
        hasWebLink: Bool = false
    ) -> Bool {
        numberOfItems == 1 && ((hasStrings && !hasImages) || hasWebLink)
    }
}

private struct LocalPasteButtonStyle: ButtonStyle {
    let isInteractive: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.78 : (isInteractive ? 1 : 0.45))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Receiving-only space: adjacent labels/actions cannot crowd the paste button
/// as Dynamic Type changes. Occupies the existing overlay without altering the
/// sending keyboard's geometry.
@MainActor struct NativePasteControlRow: View {
    let model: RecentReplyCoordinator
    var receiver: UserInitiatedPasteControl.Receiver? = nil
    var contentAlignment: Alignment = .center
    var pasteboard: UserInitiatedPasteControl.PasteboardProvider = { .general }

    var body: some View {
        HStack(spacing: 0) {
            UserInitiatedPasteControl(model: model, receiver: receiver, pasteboard: pasteboard)
                .fixedSize()
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: contentAlignment)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recent.pasteSurface")
    }
}
#endif
