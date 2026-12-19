#if !SWIFT_PACKAGE && canImport(UIKit)
import CoreTransferable
import Foundation
import UIKit
import UniformTypeIdentifiers
import SwiftUI
import Testing
@testable import AIChatTranslator

/// Actual production String callback and native SwiftUI backing-control checks.
/// NOT_SYSTEM_PASTE, NOT_PERMISSION, NOT_KEYBOARD_TOUCH, NOT_MODEL. SwiftUI has
/// already decoded the text before this seam; no provider API, pasteboard,
/// production settings, credential, host proxy or network is used by the fixture.
@MainActor @Suite(.serialized) struct UserInitiatedPasteControlTests {
    private func model() -> RecentReplyCoordinator {
        let value = RecentReplyCoordinator(settings: { TranslationSettings() }, fullAccess: { false })
        value.activate()
        return value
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
        // Non-text data and provider errors are not parameters of the String
        // callback. This is not a claimed real image/paste-permission test.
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

    /// The production UIKit UIPasteControl owns a keyboard-side UIPasteConfigurationSupporting
    /// target separate from the data Receiver, and stays mounted across deliveries and epoch changes.
    @Test func decodedDeliveryKeepsTheVisibleSystemControlInteractiveAndMounted() async throws {
        let value = model()
        let host = try await visibleHost(model: value, dynamicType: .large, category: .large)
        defer { host.close() }
        let control = try #require(findPasteControl(in: host.view), "NOT_MEASURED: production UIPasteControl was not hosted")
        let receiver = host.receiver
        #expect(control.target != nil, "Production UIPasteControl must bind a UIPasteConfigurationSupporting target")
        #expect((control.target as AnyObject?) !== receiver,
                "The UIPasteConfigurationSupporting target must remain separate from the injected data receiver")
        #expect(control.configuration.displayMode == .iconAndLabel)
        #expect(control.configuration.cornerStyle == .capsule)
        #expect(control.configuration.baseBackgroundColor == .systemBlue)
        #expect(control.configuration.baseForegroundColor == .white)
        let acceptable = Set(control.target?.pasteConfiguration?.acceptableTypeIdentifiers ?? [])
        #expect(acceptable.contains("public.plain-text") || acceptable.contains("public.utf8-plain-text"))
        #expect(acceptable.contains("public.url"))
        #expect(control.window != nil && control.isUserInteractionEnabled)
        let scope = try #require(receiver.presentationID, "The real production onAppear must present its receiver")
        receiver.receiveFromSystem(["PUBLIC_NATIVE_DECODED_STRING"], presentationID: scope, epoch: value.nativePasteEpoch)
        receiver.receiveFromSystem(["PUBLIC_NATIVE_DECODED_STRING"], presentationID: scope, epoch: value.nativePasteEpoch)
        try await Task.sleep(for: .milliseconds(200))
        host.view.setNeedsLayout(); host.view.layoutIfNeeded()
        let stillVisible = findPasteControl(in: host.view)
        #expect(stillVisible === control, "The same native control must remain mounted after an accepted decoded String")
        #expect(control.isUserInteractionEnabled && !value.pasting)
        #expect(value.sourceText == "PUBLIC_NATIVE_DECODED_STRING")
        #expect(value.translatedText.isEmpty && value.requestID == nil && !value.working)
        let layoutEvents = receiver.diagnostics.recordedSummaries.filter { $0.phase == .layout && $0.controlProvided }
        #expect(layoutEvents.contains { ($0.boundsWidth ?? 0) > 0 && ($0.boundsHeight ?? 0) > 0 && $0.windowAttached == true && $0.isEnabled != nil })
        record(control: control, host: host.view, stage: "after-decoded-delivery", dynamicType: "large")
    }

    @Test func receivePanelPasteControlConfiguresUIKitTargetDecodesProvidersAndSurvivesEpochChanges() async throws {
        let value = model()
        let host = try await visibleHost(model: value, dynamicType: .large, category: .large, receivePanel: true)
        defer { host.close() }
        let control = try #require(findPasteControl(in: host.view), "NOT_MEASURED: production UIPasteControl was not hosted")
        let target = try #require(control.target, "Production UIPasteControl must have a target")
        #expect(control.accessibilityIdentifier == "quickReceive.paste")
        #expect(control.configuration.displayMode == .iconAndLabel)
        #expect(control.configuration.cornerStyle == .fixed)
        #expect(control.configuration.cornerRadius == 7)
        #expect(control.configuration.baseBackgroundColor == .systemBlue)
        #expect(control.configuration.baseForegroundColor == .white)
        #expect(control.bounds.width >= 92 && control.bounds.height >= 36)
        #expect(control.bounds.width + 0.5 >= control.intrinsicContentSize.width)
        #expect(control.bounds.height + 0.5 >= control.intrinsicContentSize.height)

        target.paste?(itemProviders: [NSItemProvider(object: "PUBLIC_UIKIT_TEXT สวัสดี" as NSString)])
        for _ in 0..<50 where value.sourceText != "PUBLIC_UIKIT_TEXT สวัสดี" {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(value.sourceText == "PUBLIC_UIKIT_TEXT สวัสดี")

        let link = "https://example.com/chat?id=42"
        let webURL = try #require(URL(string: link))
        target.paste?(itemProviders: [NSItemProvider(object: webURL as NSURL)])
        for _ in 0..<50 where value.sourceText != link {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(value.sourceText == link)

        let fileURL = try #require(URL(string: "file:///tmp/not-a-web-link.txt"))
        target.paste?(itemProviders: [NSItemProvider(object: fileURL as NSURL)])
        try await Task.sleep(for: .milliseconds(80))
        #expect(value.sourceText == link && value.notice.contains("没有可粘贴"))

        target.paste?(itemProviders: [
            NSItemProvider(object: "PUBLIC_FIRST" as NSString),
            NSItemProvider(object: "PUBLIC_SECOND" as NSString)
        ])
        try await Task.sleep(for: .milliseconds(50))
        #expect(value.sourceText == link && value.notice.contains("多个项目"))

        // Changing nativePasteEpoch must keep the exact same UIPasteControl mounted
        // so the remote UISlotView is not destroyed/recreated, while still accepting a fresh tap.
        let beforeEpoch = value.nativePasteEpoch
        value.clear()
        value.resetForSessionChange()
        #expect(value.nativePasteEpoch != beforeEpoch)
        try await Task.sleep(for: .milliseconds(100))
        host.view.setNeedsLayout(); host.view.layoutIfNeeded()
        #expect(findPasteControl(in: host.view) === control)

        target.paste?(itemProviders: [NSItemProvider(object: "PUBLIC_AFTER_EPOCH_RESET" as NSString)])
        for _ in 0..<50 where value.sourceText != "PUBLIC_AFTER_EPOCH_RESET" {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(value.sourceText == "PUBLIC_AFTER_EPOCH_RESET")

        let summaries = host.receiver.diagnostics.recordedSummaries
        #expect(summaries.contains { $0.phase == .providerStarted && $0.controlProvided && $0.providerCount == 1 })
        #expect(summaries.contains { $0.phase == .completed && $0.controlProvided && ($0.boundsWidth ?? 0) >= 92 })
    }

    @Test func receivePanelDeliveryRejectsMixedImageTextAndAllowsWebLinkWithPreviewImage() async throws {
        let value = model()
        var delivered: [[String]] = []
        let host = try await visibleHost(model: value, dynamicType: .large, category: .large, receivePanel: true) { strings, _ in
            delivered.append(strings)
        }
        defer { host.close() }
        let control = try #require(findPasteControl(in: host.view))
        let target = try #require(control.target)

        let mixedProvider = NSItemProvider(object: "Caption with photo" as NSString)
        mixedProvider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            completion(Data([0x89, 0x50, 0x4E, 0x47]), nil)
            return nil
        }
        target.paste?(itemProviders: [mixedProvider])
        try await Task.sleep(for: .milliseconds(80))
        #expect(delivered.isEmpty)
        #expect(value.notice.contains("图片"))

        let link = "https://example.com/share/123"
        let linkURL = try #require(URL(string: link))
        let linkWithPreview = NSItemProvider(object: linkURL as NSURL)
        linkWithPreview.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            completion(Data([0x89, 0x50, 0x4E, 0x47]), nil)
            return nil
        }
        target.paste?(itemProviders: [linkWithPreview])
        for _ in 0..<50 where delivered.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(delivered == [[link]])
    }

    /// Measures the real production adaptive row after UIKit has resolved its
    /// native label/content size. The test-only background probe measures the
    /// allocated row without defining its layout or replacing native content.
    @Test func productionNativePasteControlFitsItsIntrinsicSizeAtDefaultAndAccessibilityType() async throws {
        let cases: [(DynamicTypeSize, UIContentSizeCategory, String)] = [
            (.large, .large, "large"),
            (.accessibility3, .accessibilityExtraLarge, "accessibility3")
        ]
        for (dynamicType, category, name) in cases {
            let host = try await visibleHost(model: model(), dynamicType: dynamicType, category: category)
            defer { host.close() }
            let control = try #require(findPasteControl(in: host.view), "NOT_MEASURED: production UIPasteControl was not hosted")
            for stage in ["after-layout", "after-native-settle"] {
                try await Task.sleep(for: .milliseconds(stage == "after-layout" ? 100 : 300))
                host.view.setNeedsLayout(); host.view.layoutIfNeeded()
                record(control: control, host: host.view, stage: stage, dynamicType: name)
            }
            let intrinsic = control.intrinsicContentSize
            let measured = control.window != nil && control.bounds.width > 0 && control.bounds.height > 0 &&
                intrinsic.width > 0 && intrinsic.height > 0
            #expect(measured, "NOT_MEASURED: a mounted native control and positive intrinsic metrics are required")
            if measured {
                #expect(control.bounds.width + 0.5 >= intrinsic.width,
                        "The adaptive production row must not compress the native paste label horizontally")
                #expect(control.bounds.height + 0.5 >= intrinsic.height,
                        "The adaptive production row must not compress native paste content vertically")
                let row = try #require(findRowProbe(in: host.view), "NOT_MEASURED: allocated production row bounds unavailable")
                let nativeGlobal = control.convert(control.bounds, to: nil)
                let rowGlobal = row.convert(row.bounds, to: nil)
                let hostGlobal = host.view.convert(host.view.bounds, to: nil)
                #expect(hostGlobal.contains(nativeGlobal), "Native paste control must be completely inside the actual host")
                #expect(rowGlobal.contains(nativeGlobal), "Native paste control must be completely inside its allocated row")
                #expect(edgeMargins(content: nativeGlobal, container: hostGlobal).allSatisfy { $0 + 0.01 >= 8 },
                        "Actual host must preserve at least 8 pt around every native control edge")
                let margins = edgeMargins(content: nativeGlobal, container: rowGlobal)
                #expect(margins.allSatisfy { $0 + 0.01 >= 8 },
                        "Actual production row must leave at least 8 pt around every native control edge")
            }
        }
    }

    private struct VisibleHost {
        let view: UIView
        let receiver: UserInitiatedPasteControl.Receiver
        let close: () -> Void
    }

    private func visibleHost(model: RecentReplyCoordinator, dynamicType: DynamicTypeSize,
                             category: UIContentSizeCategory, receivePanel: Bool = false,
                             onDelivery: UserInitiatedPasteControl.Delivery? = nil) async throws -> VisibleHost {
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
        // Render the real production row. The background measures its allocated
        // bounds and cannot supply a size or alter its padding/native control.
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
        let container = UIViewController()
        let controller = UIHostingController(rootView: content)
        let window = UIWindow(windowScene: currentScene)
        window.rootViewController = container; window.windowLevel = .alert + 1
        container.addChild(controller)
        controller.view.frame = CGRect(x: 20, y: 100, width: 300, height: 160)
        container.view.addSubview(controller.view); controller.didMove(toParent: container)
        container.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: category), forChild: controller)
        window.makeKeyAndVisible(); container.view.layoutIfNeeded(); controller.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        return .init(view: controller.view, receiver: receiver, close: {
            controller.willMove(toParent: nil); controller.view.removeFromSuperview(); controller.removeFromParent()
            window.isHidden = true; window.rootViewController = nil; priorKeyWindow?.makeKey()
        })
    }

    private func findPasteControl(in view: UIView) -> UIPasteControl? {
        if let paste = view as? UIPasteControl { return paste }
        return view.subviews.lazy.compactMap { findPasteControl(in: $0) }.first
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

    private func record(control: UIPasteControl, host: UIView, stage: String, dynamicType: String) {
        let intrinsic = control.intrinsicContentSize
        let fitting = control.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                 height: CGFloat.greatestFiniteMagnitude))
        let nativeGlobal = control.convert(control.bounds, to: nil)
        let hostGlobal = host.convert(host.bounds, to: nil)
        let rowGlobal = findRowProbe(in: host).map { $0.convert($0.bounds, to: nil) }
        func components(_ rect: CGRect) -> [CGFloat] { [rect.minX, rect.minY, rect.width, rect.height] }
        let row: [String: Any] = [
            "scope": "NATIVE_COMPONENT_NOT_SYSTEM_PASTE_NOT_PERMISSION_NOT_EXTENSION_NOT_PHONE_NO_MODEL",
            "stage": stage, "dynamicType": dynamicType,
            "actualContentSizeCategory": control.traitCollection.preferredContentSizeCategory.rawValue,
            "productionComponent": "NativePasteControlRow",
            "hostBoundsGlobalPoints": components(hostGlobal),
            "allocatedRowBoundsGlobalPoints": rowGlobal.map(components) ?? [],
            "nativeBoundsGlobalPoints": components(nativeGlobal),
            "nativeMarginsInsideRowLeftTopRightBottomPoints": rowGlobal.map { edgeMargins(content: nativeGlobal, container: $0) } ?? [],
            "nativeMarginsInsideHostLeftTopRightBottomPoints": edgeMargins(content: nativeGlobal, container: hostGlobal),
            "nativeFullyContainedInHost": hostGlobal.contains(nativeGlobal),
            "allocatedRowMeasurementStatus": rowGlobal == nil ? "NOT_MEASURED" : "MEASURED",
            "boundsPoints": [control.bounds.minX, control.bounds.minY, control.bounds.width, control.bounds.height],
            "intrinsicPoints": [intrinsic.width, intrinsic.height], "fittingPoints": [fitting.width, fitting.height],
            "attachedToWindow": control.window != nil, "userInteractionEnabled": control.isUserInteractionEnabled,
            "systemEnabled": control.isEnabled, "hidden": control.isHidden, "alpha": control.alpha,
            "payloadBoundary": "framework-decoded-[String]", "providerAPICallsByFixture": 0, "clipboardReadsByFixture": 0, "modelRequestsByFixture": 0
        ]
        if let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) { print("NATIVE_PASTE_CONTROL_PUBLIC " + json) }
    }
}
#endif
