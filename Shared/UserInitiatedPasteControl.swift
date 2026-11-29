#if canImport(UIKit) && canImport(SwiftUI)
import UIKit
import SwiftUI

/// The visible Apple control is the manual incoming-message paste entry. This
/// control never reads UIPasteboard during appearance, updates or background work.
/// Its target is keyboard-owned and cannot write to the host input field.
@MainActor struct UserInitiatedPasteControl: View {
    typealias Delivery = @MainActor @Sendable ([String], UUID) -> Void
    let model: RecentReplyCoordinator
    let receivePanel: Bool
    let onDelivery: Delivery?
    @State private var receiver: Receiver
    @State private var presentationID = UUID()

    init(model: RecentReplyCoordinator, receiver: Receiver? = nil,
         receivePanel: Bool = false, onDelivery: Delivery? = nil) {
        self.model = model
        self.receivePanel = receivePanel
        self.onDelivery = onDelivery
        _receiver = State(initialValue: receiver ?? Receiver(model: model))
    }

    var body: some View {
        let scope = presentationID
        let epoch = model.nativePasteEpoch
        // SwiftUI owns the actual UIPasteControl and its native paste target.
        // No custom UIControl target, tap recognizer or clipboard getter is used.
        VStack(spacing: 0) {
            if receivePanel {
                pasteButton(scope: scope, epoch: epoch)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 7))
                    .controlSize(.regular)
                    // Reserve the manual action independently of the system
                    // control's asynchronous intrinsic-size/clipboard updates.
                    .frame(width: 100, height: 44)
                    .layoutPriority(1)
                    .accessibilityIdentifier("quickReceive.paste")
                    .accessibilityLabel("粘贴")
                    .accessibilityHint("粘贴并翻译成中文，结果显示在键盘内")
            } else {
                pasteButton(scope: scope, epoch: epoch)
                    .labelStyle(.titleAndIcon)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("recent.paste")
                    .accessibilityLabel("粘贴")
                    .accessibilityHint("把主动复制的文本粘贴到键盘内部，不改动聊天输入框")
            }

        }
        .onAppear {
            receiver.bind(model); receiver.present(scope)
            receiver.diagnostics.record(phase: .layout, control: nil)
        }
        .onDisappear {
            receiver.dismiss(scope)
            // Reappearing cannot revive a delivery from the previous surface.
            presentationID = UUID()
        }
        .onChange(of: ObjectIdentifier(model)) { _, _ in
            receiver.bind(model)
            let fresh = UUID(); presentationID = fresh; receiver.present(fresh)
        }
    }

    private func pasteButton(scope: UUID, epoch: UUID) -> some View {
        PasteButton(payloadType: ExplicitRecentPaste.self, onPaste: Self.systemItemCallback(
            receiver: receiver, presentationID: scope, epoch: epoch, onDelivery: onDelivery))
            .labelStyle(.titleAndIcon)
            .id(scope.uuidString + epoch.uuidString)
    }

    nonisolated private static func systemItemCallback(receiver: Receiver, presentationID: UUID, epoch: UUID,
                                                       onDelivery: Delivery?) -> @Sendable ([ExplicitRecentPaste]) -> Void {
        let receive = systemCallback(receiver: receiver, presentationID: presentationID, epoch: epoch,
                                     onDelivery: onDelivery)
        return { items in receive(items.map(\.text)) }
    }

    // SwiftUI on iOS 18 can invoke onPaste away from the main actor. Build the
    // closure outside main-actor isolation so Swift does not trap at its entry;
    // validate the presentation and host only after hopping to the main actor.
    nonisolated static func systemCallback(receiver: Receiver, presentationID: UUID, epoch: UUID,
                                           onDelivery: Delivery? = nil) -> @Sendable ([String]) -> Void {
        { strings in
            Task { @MainActor in
                receiver.receiveFromSystem(strings, presentationID: presentationID, epoch: epoch, onDelivery: onDelivery)
            }
        }
    }

    @MainActor final class Receiver {
        let diagnostics = PasteControlDiagnostics()
        private weak var model: RecentReplyCoordinator?
        private(set) var presentationID: UUID?

        init(model: RecentReplyCoordinator) { self.model = model }
        func bind(_ model: RecentReplyCoordinator) {
            guard self.model !== model else { return }
            presentationID = nil; self.model = model
        }
        func present(_ id: UUID) { presentationID = id }
        func dismiss(_ id: UUID) {
            guard presentationID == id else { return }
            presentationID = nil
            diagnostics.record(phase: .cancelled, control: nil)
        }
        func receiveFromSystem(_ strings: [String], presentationID id: UUID, epoch: UUID,
                               onDelivery: Delivery? = nil) {
            guard presentationID == id, let model, model.active,
                  model.nativePasteEpoch == epoch else { return }
            // The native PasteButton has already decoded text or a web URL.
            // No item-provider API or raw pasteboard access occurs in the App.
            diagnostics.record(phase: .callback, control: nil)
            if let onDelivery {
                let pasteboard = UIPasteboard.general
                guard UserInitiatedPasteControl.allowsReceivePayload(
                    numberOfItems: pasteboard.numberOfItems,
                    hasStrings: pasteboard.hasStrings,
                    hasImages: pasteboard.hasImages,
                    hasWebLink: pasteboard.hasURLs && strings.count == 1 && ExplicitRecentPaste.isWebLink(strings[0])
                ) else {
                    diagnostics.record(phase: .failed, control: nil)
                    model.notice = "复制内容包含图片或不是单一文本，未翻译。可重新复制纯文字后点粘贴。"
                    return
                }
                onDelivery(strings, epoch); return
            }
            guard let token = model.beginPaste() else { return }
            guard strings.count == 1 else {
                diagnostics.record(phase: .failed, control: nil)
                model.failPaste(token: token, failure: strings.isEmpty ? .emptyOrNonText : .multipleItems)
                return
            }
            model.acceptPaste(text: strings[0], token: token)
            // Representation delivered, not proof of authorization or AI success.
            diagnostics.record(phase: .completed, control: nil)
        }
    }

    nonisolated static func allowsReceivePayload(numberOfItems: Int, hasStrings: Bool,
                                                  hasImages: Bool, hasWebLink: Bool = false) -> Bool {
        numberOfItems == 1 && ((hasStrings && !hasImages) || hasWebLink)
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
