#if !SWIFT_PACKAGE && canImport(UIKit)
import CoreTransferable
import Foundation
import UIKit
import UniformTypeIdentifiers
import SwiftUI
import Testing
@testable import AIChatTranslator

/// Pure-local SwiftUI paste button, explicit pasteboard reading, and layout checks.
/// Uses isolated named pasteboards (`UIPasteboard.withUniqueName()`) so tests
/// never touch the simulator's system clipboard, production settings, or network.
@MainActor @Suite(.serialized) struct UserInitiatedPasteControlTests {
    private func model(fullAccess: Bool = false) -> RecentReplyCoordinator {
        let value = RecentReplyCoordinator(settings: { TranslationSettings() }, fullAccess: { fullAccess })
        value.activate()
        return value
    }

    private func withIsolatedPasteboard(_ body: (UIPasteboard) throws -> Void) rethrows {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        try body(board)
    }

    @Test func nativeURLItemDecodesForReceiveWithoutOpeningTheLink() async throws {
        let link = "https://example.com/reel/sample/?token=abc%2Bdef=="
        let url = try #require(URL(string: link))
        let provider = NSItemProvider(object: url as NSURL)
        let item: ExplicitRecentPaste = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadTransferable(type: ExplicitRecentPaste.self) { result in
                continuation.resume(with: result)
            }
        }
        #expect(item.text == link)
        #expect(UserInitiatedPasteControl.allowsReceivePayload(
            numberOfItems: 1, hasStrings: false, hasImages: true, hasWebLink: true))
        #expect(!UserInitiatedPasteControl.allowsReceivePayload(
            numberOfItems: 2, hasStrings: false, hasImages: false, hasWebLink: true))
        let value = model(), receiver = UserInitiatedPasteControl.Receiver(model: value)
        let scope = UUID(); receiver.present(scope)
        receiver.receiveFromSystem([item.text], presentationID: scope, epoch: value.nativePasteEpoch)
        #expect(value.sourceText == link && value.translatedText.isEmpty && value.requestID == nil)
    }

    @Test func noDecodedCallbackMeansNoTextReadOrTranslation() {
        let value = model(), receiver = UserInitiatedPasteControl.Receiver(model: value)
        receiver.present(UUID())
        #expect(value.sourceText.isEmpty && value.translatedText.isEmpty && !value.pasting)
        #expect(value.requestID == nil && !value.working && !value.canTranslate)
    }

    @Test func systemCallbackCanEnterOffMainAndFencesARevokedDelivery() async throws {
        let value = model(), receiver = UserInitiatedPasteControl.Receiver(model: value)
        let scope = UUID(); receiver.present(scope)
        let epoch = value.nativePasteEpoch
        var deliveries: [[String]] = []
        let callback = UserInitiatedPasteControl.systemCallback(receiver: receiver, presentationID: scope, epoch: epoch) { strings, callbackEpoch in
            MainActor.assertIsolated()
            #expect(callbackEpoch == epoch)
            deliveries.append(strings)
        }
        let enteredOffMain = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                callback(["PUBLIC_PASTE_FROM_BACKGROUND"])
                continuation.resume(returning: !Thread.isMainThread)
            }
        }
        #expect(enteredOffMain)
        for _ in 0..<50 where deliveries.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(deliveries == [["PUBLIC_PASTE_FROM_BACKGROUND"]])

        value.resetForSessionChange()
        await Task.detached { callback(["PUBLIC_LATE_DECODE"]) }.value
        try await Task.sleep(for: .milliseconds(20))
        #expect(deliveries == [["PUBLIC_PASTE_FROM_BACKGROUND"]])
        #expect(value.sourceText.isEmpty && !value.working)
    }

    @Test func emptyWhitespaceMultipleAndOversizedDecodedTextKeepPreviousOriginalWithoutMerging() {
        let cases: [([String], String)] = [
            ([], "没有可粘贴"), ([" \n\t"], "没有可粘贴"),
            (["PUBLIC_A", "PUBLIC_B"], "多个项目"),
            ([String(repeating: "长", count: RecentReplyCoordinator.maximumDisplayCharacters + 1)], "过大")
        ]
        for (strings, notice) in cases {
            let value = model(), receiver = UserInitiatedPasteControl.Receiver(model: value)
            let scope = UUID(); receiver.present(scope)
            receiver.receiveFromSystem(["PUBLIC_PREVIOUS_ORIGINAL"], presentationID: scope, epoch: value.nativePasteEpoch)
            receiver.receiveFromSystem(strings, presentationID: scope, epoch: value.nativePasteEpoch)
            #expect(value.sourceText == "PUBLIC_PREVIOUS_ORIGINAL" && !value.pasting)
            #expect(value.notice.contains(notice) && value.notice.contains("上一条原文"))
            #expect(value.translatedText.isEmpty && value.requestID == nil && !value.working)
        }
    }

    @Test func decodedMixedStringIsCompleteAndRepeatedDeliveryReplacesRatherThanAppends() {
        let value = model(), receiver = UserInitiatedPasteControl.Receiver(model: value)
        let scope = UUID(); receiver.present(scope)
        let original = "PUBLIC_DECODED_STRING\nสวัสดี 🙂\n明天 9:30 在 LINE 联系。"
        receiver.receiveFromSystem([original], presentationID: scope, epoch: value.nativePasteEpoch)
        receiver.receiveFromSystem([original], presentationID: scope, epoch: value.nativePasteEpoch)
        #expect(value.sourceText == original && !value.pasting)
        #expect(value.translatedText.isEmpty && value.requestID == nil && !value.working)
        #expect(!value.canTranslate, "The fixture denies full access and never starts a model")
        receiver.receiveFromSystem(["PUBLIC_SECOND_DIFFERENT_STRING"], presentationID: scope, epoch: value.nativePasteEpoch)
        #expect(value.sourceText == "PUBLIC_SECOND_DIFFERENT_STRING")
    }

    @Test func currentPresentationAcceptsButUnpresentedSupersededDismissedAndInactiveScopesDoNot() {
        let value = model(), receiver = UserInitiatedPasteControl.Receiver(model: value)
        let old = UUID(), current = UUID()
        let epoch = value.nativePasteEpoch
        receiver.receiveFromSystem(["PUBLIC_UNPRESENTED"], presentationID: old, epoch: epoch)
        #expect(value.sourceText.isEmpty && !value.pasting)
        receiver.present(old); receiver.present(current)
        receiver.receiveFromSystem(["PUBLIC_SUPERSEDED"], presentationID: old, epoch: epoch)
        #expect(value.sourceText.isEmpty)
        receiver.dismiss(old)
        receiver.receiveFromSystem(["PUBLIC_CURRENT"], presentationID: current, epoch: epoch)
        #expect(value.sourceText == "PUBLIC_CURRENT" && !value.pasting)
        receiver.dismiss(current)
        receiver.receiveFromSystem(["PUBLIC_DISMISSED"], presentationID: current, epoch: epoch)
        #expect(value.sourceText == "PUBLIC_CURRENT")
        receiver.present(current); value.deactivate()
        receiver.receiveFromSystem(["PUBLIC_INACTIVE"], presentationID: current, epoch: value.nativePasteEpoch)
        #expect(value.sourceText == "PUBLIC_CURRENT" && !value.pasting)
        #expect(value.translatedText.isEmpty && value.requestID == nil && !value.working)
    }

    @Test func clearResetAndDeactivateReappearRejectOldEpochEvenWhenPresentationIDMatches() {
        for action in 0..<3 {
            let value = model(), receiver = UserInitiatedPasteControl.Receiver(model: value)
            let scope = UUID(); receiver.present(scope)
            let oldEpoch = value.nativePasteEpoch
            receiver.receiveFromSystem(["PUBLIC_BEFORE_INVALIDATION"], presentationID: scope, epoch: oldEpoch)
            if action == 0 { value.clear() }
            else if action == 1 { value.resetForSessionChange() }
            else { value.deactivate(); value.activate() }
            let afterInvalidation = value.sourceText
            #expect(value.nativePasteEpoch != oldEpoch)
            receiver.present(scope)
            receiver.receiveFromSystem(["PUBLIC_LATE_SYSTEM_DECODE"], presentationID: scope, epoch: oldEpoch)
            #expect(value.sourceText == afterInvalidation && !value.pasting)
            receiver.receiveFromSystem(["PUBLIC_FRESH_DECODE"], presentationID: scope, epoch: value.nativePasteEpoch)
            #expect(value.sourceText == "PUBLIC_FRESH_DECODE" && !value.pasting)
            #expect(value.translatedText.isEmpty && value.requestID == nil && !value.working)
        }
    }

    @Test func bindingAnotherModelRevokesThePreviousPresentation() {
        let old = model(), current = model()
        let receiver = UserInitiatedPasteControl.Receiver(model: old)
        let scope = UUID(); receiver.present(scope)
        receiver.bind(current)
        #expect(receiver.presentationID == nil)
        receiver.receiveFromSystem(["PUBLIC_PREVIOUS_SURFACE"], presentationID: scope, epoch: current.nativePasteEpoch)
        #expect(old.sourceText.isEmpty && current.sourceText.isEmpty)
        receiver.present(scope)
        receiver.receiveFromSystem(["PUBLIC_CURRENT_MODEL"], presentationID: scope, epoch: current.nativePasteEpoch)
        #expect(old.sourceText.isEmpty && current.sourceText == "PUBLIC_CURRENT_MODEL")
        #expect(current.translatedText.isEmpty && current.requestID == nil && !current.working)
    }

    @Test func localPasteTapReadsPlainTextAndWebURLWithFullAccess() throws {
        try withIsolatedPasteboard { board in
            let value = model(fullAccess: true)
            let receiver = UserInitiatedPasteControl.Receiver(model: value)
            let scope = UUID()
            receiver.present(scope)

            var deliveries: [([String], UUID)] = []
            let plainText = "PUBLIC_LOCAL_TEXT สวัสดี\n明天 9:30"
            board.string = plainText
            let firstEpoch = value.nativePasteEpoch
            receiver.triggerLocalPaste(
                presentationID: scope,
                epoch: firstEpoch,
                onDelivery: { strings, epoch in deliveries.append((strings, epoch)) },
                pasteboard: { board }
            )
            #expect(deliveries.count == 1)
            #expect(deliveries[0].0 == [plainText])
            #expect(deliveries[0].1 == firstEpoch)

            let link = "https://example.com/chat?id=42"
            let webURL = try #require(URL(string: link))
            board.items = [[UTType.url.identifier: webURL]]
            let secondEpoch = value.nativePasteEpoch
            receiver.triggerLocalPaste(
                presentationID: scope,
                epoch: secondEpoch,
                onDelivery: { strings, epoch in deliveries.append((strings, epoch)) },
                pasteboard: { board }
            )
            #expect(deliveries.count == 2)
            #expect(deliveries[1].0 == [link])

            // Link preview with thumbnail image is still allowed as a single web link.
            let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            let shareLink = "https://example.com/share/123"
            let shareURL = try #require(URL(string: shareLink))
            board.items = [[UTType.url.identifier: shareURL, UTType.png.identifier: png]]
            receiver.triggerLocalPaste(
                presentationID: scope,
                epoch: value.nativePasteEpoch,
                onDelivery: { strings, epoch in deliveries.append((strings, epoch)) },
                pasteboard: { board }
            )
            #expect(deliveries.count == 3)
            #expect(deliveries[2].0 == [shareLink])

            // Recent panel path (without onDelivery) stores source text without starting translation.
            board.string = "PUBLIC_RECENT_PANEL_TEXT"
            receiver.triggerLocalPaste(
                presentationID: scope,
                epoch: value.nativePasteEpoch,
                onDelivery: nil,
                pasteboard: { board }
            )
            #expect(value.sourceText == "PUBLIC_RECENT_PANEL_TEXT")
            #expect(value.translatedText.isEmpty && !value.working)

            let phases = receiver.diagnostics.recordedSummaries.map(\.phase)
            #expect(phases.contains(.touch))
            #expect(phases.contains(.callback))
            #expect(phases.contains(.completed))
        }
    }

    @Test func localPasteTapShowsClearNoticesForEmptyImageMixedAndMultipleItems() throws {
        try withIsolatedPasteboard { board in
            let value = model(fullAccess: true)
            let receiver = UserInitiatedPasteControl.Receiver(model: value)
            let scope = UUID()
            receiver.present(scope)

            var delivered: [[String]] = []
            let onDelivery: UserInitiatedPasteControl.Delivery = { strings, _ in delivered.append(strings) }

            // Seed a prior original to verify failures do not clobber it.
            receiver.receiveFromSystem(["PUBLIC_KEEP_ORIGINAL"], presentationID: scope, epoch: value.nativePasteEpoch)
            #expect(value.sourceText == "PUBLIC_KEEP_ORIGINAL")

            // 1. Empty clipboard
            board.items = []
            receiver.triggerLocalPaste(presentationID: scope, epoch: value.nativePasteEpoch,
                                       onDelivery: onDelivery, pasteboard: { board })
            #expect(delivered.isEmpty)
            #expect(value.notice.contains("剪贴板为空"))
            #expect(value.sourceText == "PUBLIC_KEEP_ORIGINAL")

            // 2. Whitespace-only text
            board.string = "  \n\t "
            receiver.triggerLocalPaste(presentationID: scope, epoch: value.nativePasteEpoch,
                                       onDelivery: onDelivery, pasteboard: { board })
            #expect(delivered.isEmpty)
            #expect(value.notice.contains("纯文字") || value.notice.contains("没有可粘贴"))

            // 3. Image only
            board.image = UIImage(systemName: "star")
            receiver.triggerLocalPaste(presentationID: scope, epoch: value.nativePasteEpoch,
                                       onDelivery: onDelivery, pasteboard: { board })
            #expect(delivered.isEmpty)
            #expect(value.notice.contains("图片"))

            // 4. Mixed text + image (not a web link)
            let imageData = try #require(UIImage(systemName: "star")?.pngData())
            board.items = [[
                UTType.utf8PlainText.identifier: "Caption with photo",
                UTType.png.identifier: imageData
            ]]
            receiver.triggerLocalPaste(presentationID: scope, epoch: value.nativePasteEpoch,
                                       onDelivery: onDelivery, pasteboard: { board })
            #expect(delivered.isEmpty)
            #expect(value.notice.contains("图片"))

            // 5. File URL (not http/https)
            let fileURL = try #require(URL(string: "file:///tmp/not-a-web-link.txt"))
            board.items = [[UTType.url.identifier: fileURL]]
            receiver.triggerLocalPaste(presentationID: scope, epoch: value.nativePasteEpoch,
                                       onDelivery: onDelivery, pasteboard: { board })
            #expect(delivered.isEmpty)
            #expect(value.notice.contains("纯文字") || value.notice.contains("没有可粘贴"))

            // 6. Multiple items
            board.items = [
                [UTType.utf8PlainText.identifier: "PUBLIC_FIRST"],
                [UTType.utf8PlainText.identifier: "PUBLIC_SECOND"]
            ]
            receiver.triggerLocalPaste(presentationID: scope, epoch: value.nativePasteEpoch,
                                       onDelivery: onDelivery, pasteboard: { board })
            #expect(delivered.isEmpty)
            #expect(value.notice.contains("多个项目"))
            #expect(value.sourceText == "PUBLIC_KEEP_ORIGINAL")

            #expect(receiver.diagnostics.recordedSummaries.contains { $0.phase == .failed })
        }
    }

    @Test func localPasteTapWithoutFullAccessPromptsSettingsWithoutReadingPasteboard() {
        withIsolatedPasteboard { board in
            board.string = "SHOULD_NOT_BE_READ"
            let value = model(fullAccess: false)
            let receiver = UserInitiatedPasteControl.Receiver(model: value)
            let scope = UUID()
            receiver.present(scope)

            var boardReads = 0
            var deliveries: [[String]] = []
            receiver.triggerLocalPaste(
                presentationID: scope,
                epoch: value.nativePasteEpoch,
                onDelivery: { strings, _ in deliveries.append(strings) },
                pasteboard: {
                    boardReads += 1
                    return board
                }
            )
            #expect(boardReads == 0, "Must never touch UIPasteboard when Full Access is disabled")
            #expect(deliveries.isEmpty)
            #expect(value.sourceText.isEmpty)
            #expect(value.notice.contains("允许完全访问") && value.notice.contains("设置"))
            #expect(receiver.diagnostics.recordedSummaries.contains { $0.phase == .failed })
        }
    }

    @Test func localPasteTapRespectsInactiveEpochScopeAndDisabledGuardrails() {
        withIsolatedPasteboard { board in
            board.string = "GUARDED_TEXT"
            let value = model(fullAccess: true)
            let receiver = UserInitiatedPasteControl.Receiver(model: value)
            let scope = UUID()
            receiver.present(scope)

            var boardReads = 0
            var deliveries: [[String]] = []
            let provider: UserInitiatedPasteControl.PasteboardProvider = {
                boardReads += 1
                return board
            }
            let deliver: UserInitiatedPasteControl.Delivery = { strings, _ in deliveries.append(strings) }

            // Disabled
            receiver.triggerLocalPaste(presentationID: scope, epoch: value.nativePasteEpoch,
                                       isEnabled: false, onDelivery: deliver, pasteboard: provider)
            #expect(boardReads == 0 && deliveries.isEmpty)

            // Stale epoch
            let staleEpoch = value.nativePasteEpoch
            value.resetForSessionChange()
            receiver.triggerLocalPaste(presentationID: scope, epoch: staleEpoch,
                                       onDelivery: deliver, pasteboard: provider)
            #expect(boardReads == 0 && deliveries.isEmpty)

            // scopeIsCurrent == false
            var isCurrent = false
            value.scopeIsCurrent = { isCurrent }
            receiver.triggerLocalPaste(presentationID: scope, epoch: value.nativePasteEpoch,
                                       onDelivery: deliver, pasteboard: provider)
            #expect(boardReads == 0 && deliveries.isEmpty)

            // Inactive model
            isCurrent = true
            value.deactivate()
            receiver.triggerLocalPaste(presentationID: scope, epoch: value.nativePasteEpoch,
                                       onDelivery: deliver, pasteboard: provider)
            #expect(boardReads == 0 && deliveries.isEmpty)

            // Reactivated and valid -> succeeds
            value.activate()
            receiver.triggerLocalPaste(presentationID: scope, epoch: value.nativePasteEpoch,
                                       onDelivery: deliver, pasteboard: provider)
            #expect(boardReads == 1 && deliveries == [["GUARDED_TEXT"]])
        }
    }

    @Test func localSwiftUIButtonRendersWithoutRemotePasteControlInLightAndDarkModes() async throws {
        for (scheme, schemeName) in [(ColorScheme.light, "light"), (ColorScheme.dark, "dark")] {
            let value = model(fullAccess: true)
            let host = try await visibleHost(
                model: value,
                dynamicType: .large,
                category: .large,
                colorScheme: scheme,
                receivePanel: true
            )
            defer { host.close() }

            #expect(findRemotePasteControl(in: host.view) == nil,
                    "Pure local SwiftUI paste button must never host UIPasteControl or _UISlotView (\(schemeName))")
            let metrics = try #require(
                host.receiver.latestMetrics,
                "quickReceive.paste button must report live layout metrics (\(schemeName))"
            )
            let buttonFrame = metrics.bounds
            #expect(metrics.windowAttached && metrics.isEnabled)
            #expect(buttonFrame.width >= 84 && buttonFrame.height >= 34,
                    "quickReceive.paste button must keep stable visible geometry (\(schemeName))")

            let layoutEvents = host.receiver.diagnostics.recordedSummaries.filter { $0.phase == .layout && $0.controlProvided }
            #expect(layoutEvents.contains {
                ($0.boundsWidth ?? 0) >= 84 && ($0.boundsHeight ?? 0) >= 34 &&
                $0.windowAttached == true && $0.isEnabled == true
            })

            // Epoch invalidation keeps the local button mounted with stable geometry.
            let beforeEpoch = value.nativePasteEpoch
            value.clear()
            value.resetForSessionChange()
            #expect(value.nativePasteEpoch != beforeEpoch)
            try await Task.sleep(for: .milliseconds(80))
            host.view.setNeedsLayout(); host.view.layoutIfNeeded()
            let afterFrame = try #require(host.receiver.latestMetrics?.bounds)
            #expect(abs(afterFrame.width - buttonFrame.width) < 0.5 && abs(afterFrame.height - buttonFrame.height) < 0.5)
        }
    }

    @Test func productionLocalPasteRowFitsAtDefaultAndAccessibilityDynamicType() async throws {
        let cases: [(DynamicTypeSize, UIContentSizeCategory, String)] = [
            (.large, .large, "large"),
            (.accessibility3, .accessibilityExtraLarge, "accessibility3")
        ]
        var measuredWidths: [String: CGFloat] = [:]
        for (dynamicType, category, name) in cases {
            let host = try await visibleHost(model: model(), dynamicType: dynamicType, category: category)
            defer { host.close() }
            #expect(findRemotePasteControl(in: host.view) == nil,
                    "NativePasteControlRow must never mount UIPasteControl or _UISlotView (\(name))")
            try await Task.sleep(for: .milliseconds(150))
            host.view.setNeedsLayout(); host.view.layoutIfNeeded()

            let metrics = try #require(
                host.receiver.latestMetrics,
                "recent.paste button must report live layout metrics (\(name))"
            )
            let buttonFrame = metrics.bounds
            measuredWidths[name] = buttonFrame.width
            #expect(metrics.windowAttached && metrics.isEnabled)
            #expect(buttonFrame.width >= 88 && buttonFrame.height >= 36)

            let row = try #require(findRowProbe(in: host.view), "Allocated row bounds unavailable")
            let rowGlobal = row.convert(row.bounds, to: nil)
            let hostGlobal = host.view.convert(host.view.bounds, to: nil)
            #expect(hostGlobal.insetBy(dx: -0.5, dy: -0.5).contains(buttonFrame),
                    "Local paste button must remain completely inside the host (\(name))")
            #expect(rowGlobal.insetBy(dx: -0.5, dy: -0.5).contains(buttonFrame),
                    "Local paste button must remain completely inside its row (\(name))")
            #expect(edgeMargins(content: buttonFrame, container: rowGlobal).allSatisfy { $0 + 0.5 >= 8 },
                    "Row must keep at least 8 pt around the local paste button (\(name))")

            let layoutEvents = host.receiver.diagnostics.recordedSummaries.filter { $0.phase == .layout && $0.controlProvided }
            #expect(layoutEvents.contains {
                ($0.boundsWidth ?? 0) >= 88 && ($0.boundsHeight ?? 0) >= 36 && $0.windowAttached == true
            })
        }
        if let largeWidth = measuredWidths["large"], let accessibilityWidth = measuredWidths["accessibility3"] {
            #expect(accessibilityWidth >= largeWidth,
                    "Accessibility Dynamic Type should scale without compressing the local paste button")
        }
    }

    private struct VisibleHost {
        let view: UIView
        let receiver: UserInitiatedPasteControl.Receiver
        let close: () -> Void
    }

    private func visibleHost(
        model: RecentReplyCoordinator,
        dynamicType: DynamicTypeSize,
        category: UIContentSizeCategory,
        colorScheme: ColorScheme = .light,
        receivePanel: Bool = false,
        onDelivery: UserInitiatedPasteControl.Delivery? = nil
    ) async throws -> VisibleHost {
        func activeScene() -> UIWindowScene? {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
        }
        var scene = activeScene()
        for _ in 0..<50 where scene == nil {
            try await Task.sleep(for: .milliseconds(100)); scene = activeScene()
        }
        let currentScene = try #require(scene, "NOT_MEASURED: existing main-App scene must be foreground active")
        let priorKeyWindow = currentScene.windows.first { $0.isKeyWindow }
        let receiver = UserInitiatedPasteControl.Receiver(model: model)
        let content = Group {
            if receivePanel {
                UserInitiatedPasteControl(model: model, receiver: receiver, receivePanel: true, onDelivery: onDelivery)
            } else {
                NativePasteControlRow(model: model, receiver: receiver)
            }
        }
            .background(RowBoundsProbe())
            .environment(\.dynamicTypeSize, dynamicType)
            .environment(\.colorScheme, colorScheme)
        let container = UIViewController()
        let controller = UIHostingController(rootView: content)
        let window = UIWindow(windowScene: currentScene)
        window.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        window.rootViewController = container; window.windowLevel = .alert + 1
        container.addChild(controller)
        controller.view.frame = CGRect(x: 20, y: 100, width: 300, height: 160)
        container.view.addSubview(controller.view); controller.didMove(toParent: container)
        controller.traitOverrides.preferredContentSizeCategory = category
        window.makeKeyAndVisible(); container.view.layoutIfNeeded(); controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        return .init(view: controller.view, receiver: receiver, close: {
            controller.willMove(toParent: nil); controller.view.removeFromSuperview(); controller.removeFromParent()
            window.isHidden = true; window.rootViewController = nil; priorKeyWindow?.makeKey()
        })
    }

    private func findRemotePasteControl(in view: UIView) -> UIView? {
        if view is UIPasteControl || String(describing: type(of: view)).contains("SlotView") {
            return view
        }
        return view.subviews.lazy.compactMap { findRemotePasteControl(in: $0) }.first
    }

    private struct RowBoundsProbe: UIViewRepresentable {
        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            view.accessibilityIdentifier = "fixture.nativePasteRowBounds"
            return view
        }
        func updateUIView(_ view: UIView, context: Context) {}
    }

    private func findRowProbe(in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == "fixture.nativePasteRowBounds" { return view }
        return view.subviews.lazy.compactMap { findRowProbe(in: $0) }.first
    }

    private func edgeMargins(content: CGRect, container: CGRect) -> [CGFloat] {
        [content.minX - container.minX, content.minY - container.minY,
         container.maxX - content.maxX, container.maxY - content.maxY]
    }
}
#endif
