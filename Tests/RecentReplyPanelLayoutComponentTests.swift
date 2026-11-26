#if !SWIFT_PACKAGE && canImport(UIKit) && targetEnvironment(simulator)
import Foundation
import SwiftUI
import UIKit
import Testing
@testable import AIChatTranslator

/// Real production panel, rendered in the existing Simulator main-App host.
/// PUBLIC_LAYOUT_FIXTURE_NOT_MODEL_NOT_EXTENSION_NOT_PHONE. Received translations
/// are explicitly restored layout fixtures, never provider output or paste grants.
@MainActor @Suite(.serialized) struct RecentReplyPanelLayoutComponentTests {
    @MainActor private final class HostBoundary: NSObject, UITextDocumentProxy {
        let documentIdentifier = UUID()
        var writes = 0, deletes = 0, moves = 0
        var hasText: Bool { true }
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var documentContextBeforeInput: String? { "PUBLIC_HOST_PREFIX" }
        var documentContextAfterInput: String? { "PUBLIC_HOST_SUFFIX" }
        func insertText(_ text: String) { writes += 1 }
        func deleteBackward() { deletes += 1 }
        func adjustTextPosition(byCharacterOffset offset: Int) { moves += 1 }
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
        func unmarkText() {}
    }

    @Test func quickReceiveRendersOnThreeWidthsWithoutWritingOrLeakingIntoNextHost() async throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("quick-receive-layout-v49")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for width: CGFloat in [320, 390, 440] {
            let originalHost = HostBoundary()
            var boundary = originalHost
            let local = folder.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: local) }
            let store = try KeyboardDraftStore(directory: local)
            let reply = RecentReplyCoordinator(settings: {
                var settings = TranslationSettings(); settings.keyboardDirectTranslation = true
                return settings
            }, fullAccess: { true }, translate: { request in
                try TranslationResult(requestID: request.id, text: "你好 😊\n早上好", provider: "PUBLIC_LAYOUT_FIXTURE_NOT_MODEL")
            })
            let model = StandaloneKeyboardCoordinator(proxy: { boundary }, fullAccess: { false }, localStore: store,
                dictionaryURL: dictionary, quickReceiveCoordinator: reply)
            model.activate(); model.enterHostEditing(); model.refresh()
            model.draft = .init(committedText: "PUBLIC_AI_DRAFT_KEEP")
            let size = CGSize(width: width, height: 308)
            let panel = StandaloneKeyboardPanel(model: model).frame(width: width, height: size.height)
                .environment(\.colorScheme, .light)
            let host = try await hostingCanvas(panel.ignoresSafeArea(), panelSize: size)
            defer { host.close() }
            func capture(_ state: String) async throws {
                try await Task.sleep(for: .milliseconds(150))
                host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
                try #require(snapshot(host.canvas).pngData()).write(to: folder.appendingPathComponent("\(Int(width))-\(state).png"))
            }
            #expect(reply.active && reply.sourceText.isEmpty && model.state == .hostEditing)
            try await capture("toolbar")
            model.openQuickReceive()
            #expect(model.quickReceivePresented && reply.sourceText.isEmpty && !reply.working)
            try await capture("receive-empty")
            let text = "สวัสดี 😊\nGood morning"
            let epoch = reply.nativePasteEpoch
            // Inject at the already-decoded String boundary; not an OS paste or permission test.
            model.receiveFromToolbar([text], epoch: epoch)
            for _ in 0..<50 where reply.working { try await Task.sleep(for: .milliseconds(10)) }
            #expect(model.quickReceivePresented && reply.sourceText == text && reply.translatedText == "你好 😊\n早上好")
            try await capture("receive")
            model.closeQuickReceive()
            #expect(!model.quickReceivePresented && reply.sourceText.isEmpty)
            model.openQuickReceive()
            boundary = HostBoundary(); model.hostChanged()
            #expect(model.quickReceivePresented && reply.sourceText.isEmpty && reply.translatedText.isEmpty)
            model.receiveFromToolbar([text], epoch: epoch)
            #expect(model.quickReceivePresented && reply.sourceText.isEmpty)
            #expect(model.draft.committedText == "PUBLIC_AI_DRAFT_KEEP")
            #expect(originalHost.writes == 0 && originalHost.deletes == 0 && originalHost.moves == 0)
            #expect(boundary.writes == 0 && boundary.deletes == 0 && boundary.moves == 0)
        }
    }

    @Test func recentContentStatesFitMeasuredWidthsAndPreserveSendingGeometry() async throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let relativeFolder = "recent-layout-components-" + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(relativeFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let draftFolder = folder.appendingPathComponent("isolated-drafts")
        defer { try? FileManager.default.removeItem(at: draftFolder) }
        var records: [[String: Any]] = [], missingMeasurements: [String] = [], violations: [String] = []
        let regionIDs = ["draft.keyboardRoot", "draft.candidateRegion", "draft.toolbarRegion", "draft.keyGrid"]
        let keyIDs = ["draft.character.q", "draft.character.a", "draft.character.z", "draft.shift", "draft.backspace",
                      "draft.mode", "draft.symbols", "draft.comma", "draft.space", "draft.period", "draft.return"]
        let receiveIDs = ["recent.panel", "recent.content", "recent.originalCard", "recent.translationCard",
                          "recent.original", "recent.translation", "recent.empty", "recent.translationWaiting",
                          "recent.privacyFooter", "recent.operationRow", "recent.pasteSurface", "recent.paste",
                          "recent.clear", "recent.notice"]
        let observedIDs = Set(regionIDs + keyIDs + receiveIDs + ["draft.languages", "draft.tone", "draft.translate"])

        for width: CGFloat in [320, 390, 440] {
            let size = CGSize(width: width, height: 308)
            let boundary = HostBoundary()
            let store = try KeyboardDraftStore(directory: draftFolder.appendingPathComponent(UUID().uuidString))
            let recent = RecentReplyCoordinator(settings: { TranslationSettings() }, fullAccess: { false })
            let model = StandaloneKeyboardCoordinator(proxy: { boundary }, fullAccess: { false }, localStore: store,
                                                     dictionaryURL: dictionary, recentCoordinator: recent)
            model.activate()
            model.draft = .init(committedText: "PUBLIC_AI_DRAFT_KEEP")
            let savedDraft = model.draft
            let savedSettings = model.settings
            let panel = StandaloneKeyboardPanel(model: model)
                .frame(width: size.width, height: size.height).environment(\.colorScheme, .light)
            let host = try await hostingCanvas(panel.ignoresSafeArea(), panelSize: size)
            defer { host.close() }
            var baselineRegions: [String: CGRect] = [:], baselineKeys: [String: CGRect] = [:]

            func capture(_ state: String, required: [String], saveImage: Bool = true) async throws -> [String: CGRect] {
                // Ask the public accessibility system to refresh this newly
                // visible hierarchy. If no AX client materializes SwiftUI's
                // virtual elements, keep that absence as NOT_MEASURED.
                UIAccessibility.post(notification: .layoutChanged, argument: host.hostView)
                try await Task.sleep(for: .milliseconds(180))
                host.canvas.setNeedsLayout(); host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
                let observed = accessibilityFrames(in: host.canvas, identifiers: observedIDs)
                // Only convert measured screen/canvas coordinates. Never derive
                // any required frame from the keyboard's layout formula.
                let local = observed.frames.mapValues { $0.offsetBy(dx: 0, dy: -20) }
                let missing = required.filter { local[$0] == nil }
                let sample = "\(Int(width))/\(state)"
                missingMeasurements += missing.map { sample + ":" + $0 }
                var sampleViolations: [String] = []
                for id in regionIDs {
                    if let before = baselineRegions[id], let after = local[id], !sameFrame(before, after) {
                        sampleViolations.append("fixed-region-moved:" + id)
                    }
                }
                if !model.recentMode {
                    for id in keyIDs {
                        if let before = baselineKeys[id], let after = local[id], !sameFrame(before, after) {
                            sampleViolations.append("sending-key-moved:" + id)
                        }
                    }
                }
                if local["recent.clear"] != nil { sampleViolations.append("removed-clear-entry-visible") }
                if model.recentMode, let panelFrame = local["recent.panel"] {
                    for id in ["recent.content", "recent.pasteSurface"] {
                        if let frame = local[id], !contains(panelFrame, frame) { sampleViolations.append("outside-receive-panel:" + id) }
                    }
                    if let content = local["recent.content"], content.height <= 1 { sampleViolations.append("receive-content-has-no-viewport") }
                }
                let filename = saveImage ? "recent-\(Int(width))-\(state)-PUBLIC_LAYOUT_FIXTURE_NOT_MODEL_NOT_PHONE.png" : ""
                if saveImage { try #require(snapshot(host.canvas).pngData()).write(to: folder.appendingPathComponent(filename), options: .atomic) }
                violations += sampleViolations.map { sample + ":" + $0 }
                records.append([
                    "widthPoints": width, "panelHeightPoints": size.height, "state": state, "file": filename,
                    "actualHostSizePoints": [host.hostView.bounds.width, host.hostView.bounds.height],
                    "requiredAXIDs": required, "missingAXIDs": missing,
                    "observedAXFramesPoints": local.mapValues { [$0.minX, $0.minY, $0.width, $0.height] },
                    "publicAXTraversalCensus": observed.census,
                    "objectsInspected": observed.objects, "geometryViolations": sampleViolations,
                    "measurementStatus": !missing.isEmpty ? "PARTIAL_AX_UNAVAILABLE" : (sampleViolations.isEmpty ? "PASS_COMPONENT_AX_ONLY" : "FAIL_COMPONENT_LAYOUT"),
                    "hostWritesByFixture": boundary.writes, "hostDeletesByFixture": boundary.deletes,
                    "modelRequestsByFixture": 0, "clipboardReadsByFixture": 0,
                    "translationDataOrigin": "EXPLICIT_PUBLIC_LAYOUT_FIXTURE_RESTORED_NOT_MODEL"
                ])
                return local
            }

            let initialAI = try await capture("ai-before", required: regionIDs + keyIDs)
            baselineRegions = initialAI.filter { regionIDs.contains($0.key) }
            baselineKeys = initialAI.filter { keyIDs.contains($0.key) }
            model.enterHostEditing()
            #expect(model.state == .hostEditing && !model.recentMode)
            let initialHost = try await capture("host-before", required: regionIDs + keyIDs)
            #expect(initialHost["draft.languages"] == nil && initialHost["draft.tone"] == nil && initialHost["draft.translate"] == nil)

            model.beginAIComposition(); model.enterRecentReplies()
            #expect(model.recentMode && recent.active)
            let recentBase = regionIDs + ["recent.panel", "recent.content", "recent.pasteSurface", "recent.paste", "recent.privacyFooter"]
            _ = try await capture("empty", required: recentBase + ["recent.empty"])

            func restore(_ original: String, translated: String = "") {
                recent.restorePayload(.init(original: original, translated: translated, pastedAt: Date(),
                                            direction: recent.direction, requestID: nil, confirmed: true),
                                      requiresPasteConfirmation: false)
            }
            let original = "PUBLIC_LAYOUT_FIXTURE · ขอบคุณมาก แล้วพบกันพรุ่งนี้ 9:30 🙂"
            let translation = "PUBLIC_LAYOUT_FIXTURE · 非模型译文：谢谢，明天 9:30 见 🙂"
            restore(original)
            _ = try await capture("original", required: recentBase + ["recent.originalCard", "recent.original", "recent.translationWaiting"])
            #expect(recent.sourceText == original && recent.translatedText.isEmpty)
            restore(original, translated: translation)
            _ = try await capture("translated", required: recentBase + ["recent.originalCard", "recent.original", "recent.translationCard", "recent.translation"])
            #expect(recent.sourceText == original && recent.translatedText == translation)

            let longOriginal = String(repeating: original + "\n", count: 25) + "PUBLIC_ORIGINAL_END"
            let longTranslation = String(repeating: translation + "\n", count: 25) + "PUBLIC_TRANSLATION_END"
            restore(longOriginal, translated: longTranslation)
            let longFrames = try await capture("long-top", required: recentBase + ["recent.originalCard", "recent.original"])
            let contentFrame = longFrames["recent.content"]
            let scrollers = descendants(host.hostView).compactMap { $0 as? UIScrollView }.filter { scroll in
                let frame = host.canvas.convert(scroll.bounds, from: scroll).offsetBy(dx: 0, dy: -20)
                var visible = scroll.window === host.canvas.window
                var parent: UIView? = scroll
                while let view = parent, view !== host.canvas {
                    if view.isHidden || view.alpha <= 0 { visible = false }
                    parent = view.superview
                }
                // A native scroller is independently measurable even if the
                // virtual SwiftUI AX container is unavailable. Its frame is
                // actual UIKit geometry, never the keyboard's layout formula.
                let insideHost = contains(CGRect(origin: .zero, size: host.hostView.bounds.size), frame)
                return visible && insideHost && scroll.bounds.height > 0 && scroll.contentSize.height > scroll.bounds.height + 2 &&
                    (contentFrame.map { $0.intersects(frame) } ?? true)
            }
            if let scroll = scrollers.max(by: { $0.contentSize.height < $1.contentSize.height }) {
                let maximum = max(-scroll.adjustedContentInset.top,
                                  scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: maximum), animated: false)
                try await Task.sleep(for: .milliseconds(100))
                #expect(scroll.contentOffset.y >= maximum - 1, "The actual native long-content scroller must reveal its end")
                _ = try await capture("long-bottom", required: regionIDs + ["recent.panel", "recent.content", "recent.pasteSurface", "recent.translationCard", "recent.translation"], saveImage: true)
                records.append(["widthPoints": width, "state": "long-scroll-measurement", "measurementStatus": "MEASURED_NATIVE_UISCROLLVIEW",
                                "contentSizePoints": [scroll.contentSize.width, scroll.contentSize.height],
                                "viewportSizePoints": [scroll.bounds.width, scroll.bounds.height],
                                "offsetPoints": [scroll.contentOffset.x, scroll.contentOffset.y]])
            } else { missingMeasurements.append("\(Int(width))/long:native-scroll-viewport") }
            #expect(recent.sourceText == longOriginal && recent.translatedText == longTranslation,
                    "UI scrolling must not truncate either restored public fixture")

            model.leaveRecentReplies(); model.beginAIComposition()
            #expect(!model.recentMode && model.state == .aiComposing)
            _ = try await capture("ai-after", required: regionIDs + keyIDs, saveImage: false)
            model.enterHostEditing()
            _ = try await capture("host-after", required: regionIDs + keyIDs, saveImage: false)
            #expect(model.draft == savedDraft && model.settings == savedSettings)
            #expect(boundary.writes == 0 && boundary.deletes == 0 && boundary.moves == 0)
            #expect(recent.requestID == nil && !recent.working)
        }
        let manifest: [String: Any] = [
            "scope": "PUBLIC_LAYOUT_FIXTURE_NOT_MODEL_NOT_EXTENSION_NOT_PHONE",
            "observedAtUTC": ISO8601DateFormatter().string(from: Date()), "artifactFolderUnderAppTmp": relativeFolder,
            "status": !missingMeasurements.isEmpty ? "PARTIAL_AX_UNAVAILABLE" : (violations.isEmpty ? "PASS_COMPONENT_LAYOUT_ONLY" : "FAIL_COMPONENT_LAYOUT"),
            "samples": records, "missingMeasurements": missingMeasurements, "geometryViolations": violations,
            "actualTouchesTested": false, "actualKeyboardExtensionOperated": false, "physicalPhoneTested": false,
            "modelRequestsByFixture": 0, "clipboardReadsByFixture": 0,
            "privacy": "Only public fixture text, an isolated temporary draft store, bundled decoder and a counted local host boundary are used. Production settings, Keychain and translation services are not called by the fixture. The production native paste control may record its own content-free diagnostics."
        ]
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("recent-reply-layout-component-manifest.public.json")
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic)
        print("RECENT_REPLY_LAYOUT_COMPONENT_PUBLIC folder=\(relativeFolder) samples=\(records.count) missing=\(missingMeasurements.count) violations=\(violations.count) NOT_MODEL NOT_EXTENSION NOT_PHONE")
        #expect(missingMeasurements.isEmpty, "PARTIAL_AX_UNAVAILABLE: consult public manifest; no formula substitutes missing measurements")
        #expect(violations.isEmpty, "Actual production receive geometry or unchanged sending geometry failed")
    }

    private struct HostingCanvas { let canvas: UIView; let hostView: UIView; let close: () -> Void }
    private func hostingCanvas<V: View>(_ content: V, panelSize: CGSize) async throws -> HostingCanvas {
        func scene() -> UIWindowScene? {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        }
        var available = scene()
        for _ in 0..<50 where available == nil { try await Task.sleep(for: .milliseconds(100)); available = scene() }
        let active = try #require(available, "NOT_MEASURED: an existing foreground main-App scene is required")
        let prior = active.windows.first { $0.isKeyWindow }
        let container = UIViewController(), host = UIHostingController(rootView: content)
        let window = UIWindow(windowScene: active)
        window.overrideUserInterfaceStyle = .light; window.rootViewController = container; window.windowLevel = .alert + 1
        let canvas = UIView(frame: CGRect(origin: .zero, size: CGSize(width: panelSize.width, height: panelSize.height + 20)))
        canvas.backgroundColor = .systemBackground; container.view.addSubview(canvas)
        let marker = UILabel(frame: CGRect(x: 0, y: 0, width: panelSize.width, height: 20))
        marker.text = "PUBLIC LAYOUT FIXTURE · NOT MODEL / EXTENSION / PHONE"
        marker.font = .systemFont(ofSize: 9, weight: .semibold); marker.textAlignment = .center; canvas.addSubview(marker)
        container.addChild(host); host.view.frame = CGRect(x: 0, y: 20, width: panelSize.width, height: panelSize.height)
        host.view.autoresizingMask = []; canvas.addSubview(host.view); host.didMove(toParent: container)
        window.makeKeyAndVisible(); canvas.layoutIfNeeded(); host.view.layoutIfNeeded()
        return .init(canvas: canvas, hostView: host.view, close: {
            host.willMove(toParent: nil); host.view.removeFromSuperview(); host.removeFromParent()
            window.isHidden = true; window.rootViewController = nil; prior?.makeKey()
        })
    }
    private func sameFrame(_ first: CGRect, _ second: CGRect) -> Bool {
        abs(first.minX - second.minX) < 0.1 && abs(first.minY - second.minY) < 0.1 &&
        abs(first.width - second.width) < 0.1 && abs(first.height - second.height) < 0.1
    }
    private func contains(_ container: CGRect, _ frame: CGRect) -> Bool { container.insetBy(dx: -0.1, dy: -0.1).contains(frame) }
    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap { descendants($0) } }
    private func snapshot(_ canvas: UIView) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 3; format.opaque = true
        var rendered = false
        let image = UIGraphicsImageRenderer(size: canvas.bounds.size, format: format).image { _ in
            rendered = canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true)
        }
        #expect(rendered, "The actual production SwiftUI hierarchy must render")
        return image
    }
    private func accessibilityFrames(in canvas: UIView, identifiers: Set<String>) -> (frames: [String: CGRect], objects: Int, census: [String: Any]) {
        var frames: [String: CGRect] = [:], seen: Set<ObjectIdentifier> = []
        var types: [String: Int] = [:], foundIdentifiers: [String] = []
        var entryCounts = ["UIKitSubviews": 0, "accessibilityElements": 0, "automationElements": 0, "containerEnumeration": 0]
        var nonNSObjectTypes: [String: Int] = [:]
        func visitValues(_ values: [Any], entry: String) {
            entryCounts[entry, default: 0] += values.count
            for value in values {
                if let object = value as? NSObject { visit(object) }
                else { nonNSObjectTypes[String(reflecting: type(of: value)), default: 0] += 1 }
            }
        }
        func visit(_ object: NSObject) {
            guard seen.count < 4000, seen.insert(ObjectIdentifier(object)).inserted else { return }
            types[String(reflecting: type(of: object)), default: 0] += 1
            if let identified = object as? any UIAccessibilityIdentification, let id = identified.accessibilityIdentifier {
                if foundIdentifiers.count < 128 { foundIdentifiers.append(id) }
                if identifiers.contains(id) {
                    let frame = canvas.convert(object.accessibilityFrame, from: canvas.window?.screen.coordinateSpace ?? canvas)
                    if frame.minX.isFinite && frame.minY.isFinite && frame.width > 0 && frame.height > 0 { frames[id] = frame }
                }
            }
            if let view = object as? UIView { visitValues(view.subviews, entry: "UIKitSubviews") }
            if let elements = object.accessibilityElements { visitValues(elements, entry: "accessibilityElements") }
            if let elements = object.automationElements { visitValues(elements, entry: "automationElements") }
            let count = object.accessibilityElementCount()
            if count > 0 && count <= 300 {
                for index in 0..<count {
                    if let child = object.accessibilityElement(at: index) { visitValues([child], entry: "containerEnumeration") }
                }
            }
        }
        visit(canvas)
        return (frames, seen.count, [
            "publicEntryElementCounts": entryCounts, "visitedNSObjectTypes": types,
            "nonNSObjectElementTypes": nonNSObjectTypes, "observedIdentifiers": foundIdentifiers,
            "voiceOverRunning": UIAccessibility.isVoiceOverRunning,
            "method": "UIKit hierarchy + public accessibilityElements/automationElements/UIAccessibilityContainer after layoutChanged notification",
            "missingAXFramesAreNotInferred": true
        ])
    }
}
#endif
