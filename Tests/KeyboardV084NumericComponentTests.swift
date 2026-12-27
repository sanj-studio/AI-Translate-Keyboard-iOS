#if !SWIFT_PACKAGE && canImport(UIKit) && targetEnvironment(simulator)
import Foundation
import SwiftUI
import UIKit
import Testing
@testable import AIChatTranslator

/// Production panel rendered in the existing Simulator main App. State chooses
/// letter, numeric and symbol pages; no taps, proxy, clipboard or provider is used.
/// Actual SwiftUI layout frames are reported by the test build of each key.
@MainActor @Suite(.serialized) struct KeyboardV084NumericComponentTests {
    private final class KeyFrameProbe { var frames: [String: CGRect] = [:] }

    @Test func threeKeyboardPagesHaveMeasuredNonoverlappingBoundsAtRequestedWidths() async throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let relativeFolder = "build55-keyboard-components/" + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(relativeFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let drafts = folder.appendingPathComponent("isolated-drafts")
        defer { try? FileManager.default.removeItem(at: drafts) }
        var records: [[String: Any]] = []
        var measuredKeySamples = 0
        var unavailableSamples = 0
        var violations: [String] = []
        let proposals: [(width: CGFloat, compact: Bool, dark: Bool)] = [
            (320, false, false), (390, false, false), (402, false, false),
            (440, false, false), (844, true, false), (440, false, true)
        ]
        let pages: [(name: String, page: KeyboardSymbolPage?, english: Bool)] = [
            ("chinese", nil, false), ("english", nil, true), ("numeric", .numbers, false),
            ("symbols", .symbols, false), ("more", .more, false)
        ]
        for (width, compact, dark) in proposals {
            let size = CGSize(width: width, height: KeyboardKeyGridMetrics.preferredHeight(
                compact: compact, showsSwitcher: false))
            let store = try KeyboardDraftStore(directory: drafts.appendingPathComponent(UUID().uuidString))
            try store.saveInputPreference(.aiInput)
            let model = StandaloneKeyboardCoordinator(proxy: { nil }, fullAccess: { false },
                                                     localStore: store, dictionaryURL: dictionary)
            model.beginAIComposition()
            let probe = KeyFrameProbe()
            let panel = StandaloneKeyboardPanel(model: model)
                .frame(width: size.width, height: size.height).environment(\.colorScheme, dark ? .dark : .light)
                .coordinateSpace(name: KeyboardTestKeyFrames.coordinateSpace)
                .onPreferenceChange(KeyboardTestKeyFrames.self) { frames in
                    Task { @MainActor in probe.frames = frames }
                }
            let host = try await hostingCanvas(panel.ignoresSafeArea(), panelSize: size, dark: dark)
            defer { host.close() }
            var firstRowPositions: [CGFloat]?
            for (name, page, english) in pages {
                model.showLayout("letters")
                if model.english != english { model.toggleEnglish() }
                if english, model.letterShifted { model.toggleLetterShift() }
                let layout = page?.rawValue ?? "letters"
                model.showLayout(layout)
                #expect(model.layout == layout && model.state == .aiComposing)
                #expect(model.draft.committedText.isEmpty && model.compositionText.isEmpty)
                #expect(model.session == nil && model.hostPendingInput == nil && !model.recentMode)
                try await Task.sleep(for: .milliseconds(150))
                host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
                let image = snapshot(host.canvas)
                let theme = dark ? "dark" : "light"
                let filename = "\(Int(width))-\(name)-\(theme)-component.png"
                try #require(image.pngData()).write(to: folder.appendingPathComponent(filename), options: .atomic)

                let rowIDs: [[String]]
                let footerIDs: [String]
                var sideIDs: [String] = []
                if let page {
                    rowIDs = KeyboardSymbolLayout.rows(page: page, width: .full).map { keys in keys.map { key in
                        switch key {
                        case .text(let text): return "draft.character." + text
                        case .backspace: return "draft.backspace"
                        case .toggleMore: return "draft.symbolPage"
                        }
                    } }
                    if page == .numbers {
                        sideIDs = KeyboardSymbolLayout.numberLeft.map { "draft.character." + $0 } + ["draft.backspace", "draft.character..", "draft.character.@"]
                        footerIDs = ["draft.openSymbols", "draft.returnToLetters", "draft.character.0", "draft.space", "draft.return"]
                    } else {
                        footerIDs = ["draft.returnToLetters", "draft.openNumbers", "draft.symbolPeriod", "draft.space", "draft.symbolWidth", "draft.return"]
                    }
                } else {
                    rowIDs = KeyboardLetterRows.letters.map { $0.map { "draft.key." + String($0) } }
                    sideIDs = ["draft.shift", "draft.backspace"]
                    footerIDs = ["draft.openSymbols", "draft.symbols", english ? "draft.period" : "draft.comma", "draft.space", "draft.mode", "draft.return"]
                }
                let keyIDs = rowIDs.flatMap { $0 } + sideIDs + footerIDs
                let local = probe.frames.filter { keyIDs.contains($0.key) }
                let missing = keyIDs.filter { local[$0] == nil }
                let sample = "\(Int(width))/\(name)/\(theme)"
                var sampleViolations: [String] = []
                if missing.isEmpty {
                    for id in keyIDs {
                        let frame = try #require(local[id])
                        if frame.minX < -0.01 || frame.minY < -0.01 || frame.maxX > width + 0.01 || frame.maxY > size.height + 0.01 {
                            sampleViolations.append("out-of-panel:" + id)
                        }
                    }
                    for i in keyIDs.indices {
                        for j in keyIDs.indices where j > i {
                            let first = try #require(local[keyIDs[i]])
                            let second = try #require(local[keyIDs[j]])
                            let overlap = first.intersection(second)
                            if !overlap.isNull && overlap.width > 0.01 && overlap.height > 0.01 {
                                sampleViolations.append("overlap:" + keyIDs[i] + "/" + keyIDs[j])
                            }
                        }
                    }
                    let measuredRows = rowIDs + [footerIDs]
                    if page == .symbols,
                       let firstID = rowIDs[1].first, let lastID = rowIDs[1].last,
                       let first = local[firstID], let last = local[lastID] {
                        let expected = (width - 2 * KeyboardKeyGridMetrics.horizontalInset) / 10
                        if abs(first.minX - (width - last.maxX)) > 0.01 || abs(first.width - expected) > 0.01 {
                            sampleViolations.append("symbol-middle-row-not-centered")
                        }
                    }
                    let rowY = try measuredRows.map { ids -> CGFloat in
                        let first = try #require(ids.first.flatMap { local[$0] })
                        for id in ids {
                            let frame = try #require(local[id])
                            if abs(frame.minY - first.minY) > 0.01 { sampleViolations.append("row-Y:" + id) }
                        }
                        for pair in zip(ids, ids.dropFirst()) {
                            let before = try #require(local[pair.0]), after = try #require(local[pair.1])
                            if before.maxX > after.minX + 0.01 { sampleViolations.append("row-order:" + pair.0 + "/" + pair.1) }
                        }
                        return first.minY
                    }
                    if let firstRowPositions {
                        if zip(firstRowPositions, rowY).contains(where: { abs($0.0 - $0.1) > 0.01 }) {
                            sampleViolations.append("page-switch-row-Y")
                        }
                    } else { firstRowPositions = rowY }
                    measuredKeySamples += local.count
                } else { unavailableSamples += 1 }
                violations += sampleViolations.map { sample + ":" + $0 }
                records.append([
                    "file": filename, "page": name, "panelSizePoints": [width, size.height],
                    "theme": theme, "inputLanguage": english ? "English" : "Chinese", "componentSizeObserved": [host.hostView.frame.width, host.hostView.frame.height],
                    "firstTwentyExpectedKeyIDs": Array(rowIDs.prefix(2).flatMap { $0 }),
                    "requiredMeasuredKeyIDs": keyIDs, "missingKeyIDs": missing,
                    "observedFramesPoints": local.mapValues { [$0.minX, $0.minY, $0.width, $0.height] },
                    "geometryViolations": sampleViolations,
                    "measurementStatus": !missing.isEmpty ? "PARTIAL_FRAMES_UNAVAILABLE" : (sampleViolations.isEmpty ? "PASS_COMPONENT_BOUNDS_ONLY" : "FAIL_COMPONENT_BOUNDS"),
                    "modelRequests": 0, "proxySupplied": false,
                    "actualTouchesTested": false, "actualExtensionOperated": false, "physicalPhoneTested": false
                ])
            }
        }
        let manifest: [String: Any] = [
            "scope": "COMPONENT_NOT_EXTENSION_NOT_PHONE_NO_MODEL",
            "observedAtUTC": ISO8601DateFormatter().string(from: Date()),
            "artifactFolderUnderAppTmp": relativeFolder, "images": records,
            "status": unavailableSamples > 0 ? "PARTIAL_FRAMES_UNAVAILABLE" : (violations.isEmpty ? "PASS_COMPONENT_BOUNDS_ONLY" : "FAIL_COMPONENT_BOUNDS"),
            "measuredKeySamples": measuredKeySamples, "samplesMissingRequiredKeys": unavailableSamples,
            "geometryViolations": violations,
            "geometryMeaning": "Actual SwiftUI key frames in a proposed-width canvas; not physical hit regions, tap accuracy, iPhone safe area or real Keyboard Extension coordinates.",
            "renderer": "UIHostingController + drawHierarchy in existing Simulator main-App host; not screen capture",
            "privacy": "Test objects use only fresh temporary drafts, bundled dictionary, nil host proxy and fullAccess=false; no production settings, credentials, model or clipboard API called by the fixture. Host App lifecycle is outside this fixture's zero-call assertions.",
            "modelRequestsByFixture": 0, "clipboardReadsByFixture": 0, "privateDraftsReadByFixture": false
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: FileManager.default.temporaryDirectory.appendingPathComponent("build55-keyboard-component-manifest.public.json"), options: .atomic)
        print("V084_NUMERIC_COMPONENT_PUBLIC images=\(records.count) folder=\(relativeFolder) measuredKeySamples=\(measuredKeySamples) missingFrameSamples=\(unavailableSamples) violations=\(violations.count) COMPONENT_NOT_EXTENSION_NOT_PHONE_NO_MODEL")
        #expect(records.count == proposals.count * pages.count)
        #expect(unavailableSamples == 0, "Required key bounds were unavailable. Consult the PARTIAL manifest; do not claim geometry passed.")
        #expect(violations.isEmpty, "Observed component key bounds overlap, escape their panel or move between pages.")
    }

    @Test func emailRibbonLeavesCandidateAndKeyFramesUnchanged() async throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let draftRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: draftRoot) }
        let pages: [(String, Bool)] = [("letters", false), ("letters", true),
                                      (KeyboardSymbolPage.symbols.rawValue, false),
                                      (KeyboardSymbolPage.numbers.rawValue, false)]
        for width in [320.0, 440, 844] {
            let size = CGSize(width: width, height: KeyboardKeyGridMetrics.preferredHeight(
                compact: width > 600, showsSwitcher: false))
            let proxy = KeyboardV084InsertCoordinatorTests.HostProxy()
            proxy.text = "a"; proxy.cursor = 1
            let store = try KeyboardDraftStore(directory: draftRoot.appendingPathComponent(UUID().uuidString))
            let model = StandaloneKeyboardCoordinator(proxy: { proxy }, fullAccess: { false },
                                                       localStore: store, dictionaryURL: dictionary)
            model.activate()
            model.enterHostEditing()
            let probe = KeyFrameProbe()
            let panel = StandaloneKeyboardPanel(model: model)
                .frame(width: size.width, height: size.height)
                .coordinateSpace(name: KeyboardTestKeyFrames.coordinateSpace)
                .onPreferenceChange(KeyboardTestKeyFrames.self) { frames in
                    Task { @MainActor in probe.frames = frames }
                }
            let host = try await hostingCanvas(panel.ignoresSafeArea(), panelSize: size, dark: false)
            defer { host.close() }
            for (layout, english) in pages {
                proxy.text = "a"; proxy.cursor = 1
                model.hostChanged()
                if model.english != english { model.toggleEnglish() }
                model.showLayout(layout)
                try await Task.sleep(for: .milliseconds(150))
                host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
                let standard = probe.frames
                #expect(model.emailDomainOffer == nil)
                #expect(standard["draft.candidateRegion"] != nil && standard.count >= 20)
                proxy.text = "a@"; proxy.cursor = 2
                model.hostChanged()
                #expect(model.emailDomainOffer != nil)
                try await Task.sleep(for: .milliseconds(150))
                host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
                var withEmail = probe.frames
                let capturedList = withEmail.removeValue(forKey: "draft.emailDomains")
                let list = try #require(capturedList)
                #expect(list.height == standard["draft.candidateRegion"]?.height)
                #expect(withEmail == standard)
            }
        }
    }

    @Test func extreme850PointContainerKeepsAllFourKeyRowsBoundedAndOnScreen() async throws {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let draftRoot = FileManager.default.temporaryDirectory.appendingPathComponent("extreme-height-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: draftRoot) }
        let store = try KeyboardDraftStore(directory: draftRoot)
        try store.saveInputPreference(.aiInput)
        let model = StandaloneKeyboardCoordinator(proxy: { nil }, fullAccess: { false },
                                                 localStore: store, dictionaryURL: dictionary)
        model.beginAIComposition()
        let extremeSize = CGSize(width: 390, height: 850)
        let probe = KeyFrameProbe()
        let panel = StandaloneKeyboardPanel(model: model)
            .frame(width: extremeSize.width, height: extremeSize.height)
            .coordinateSpace(name: KeyboardTestKeyFrames.coordinateSpace)
            .onPreferenceChange(KeyboardTestKeyFrames.self) { frames in
                Task { @MainActor in probe.frames = frames }
            }
        let host = try await hostingCanvas(panel.ignoresSafeArea(), panelSize: extremeSize, dark: false)
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(150))
        host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()

        let keyIDs = KeyboardLetterRows.letters.flatMap { $0.map { "draft.key.\($0)" } } +
            ["draft.shift", "draft.backspace", "draft.openSymbols", "draft.symbols",
             "draft.comma", "draft.space", "draft.mode", "draft.return"]
        for id in keyIDs {
            let frame = try #require(probe.frames[id], "Missing key frame: \(id)")
            #expect((45.0...60.0).contains(frame.height),
                    "Key \(id) stretched to \(frame.height)pt inside 850pt container")
            #expect(frame.minY >= -0.01 && frame.maxY <= KeyboardKeyGridMetrics.maxPanelHeight + 0.01,
                    "Key \(id) escaped capped panel height: maxY=\(frame.maxY)")
        }
        let bottomRowFrame = try #require(probe.frames["draft.space"])
        let topRowFrame = try #require(probe.frames["draft.key.q"])
        #expect(bottomRowFrame.minY > topRowFrame.maxY)
        #expect(bottomRowFrame.maxY <= KeyboardKeyGridMetrics.maxPanelHeight + 0.01)
    }

    private struct HostingCanvas {
        let canvas: UIView
        let hostView: UIView
        let close: () -> Void
    }
    private func hostingCanvas<V: View>(_ content: V, panelSize: CGSize, dark: Bool) async throws -> HostingCanvas {
        func activeScene() -> UIWindowScene? {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        }
        var scene = activeScene()
        for _ in 0..<50 where scene == nil {
            try await Task.sleep(for: .milliseconds(100)); scene = activeScene()
        }
        let currentScene = try #require(scene, "The real main-App scene must reach foregroundActive; no scene is manufactured.")
        let priorKeyWindow = currentScene.windows.first { $0.isKeyWindow }
        let container = UIViewController()
        let host = UIHostingController(rootView: content)
        let window = UIWindow(windowScene: currentScene)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = container; window.windowLevel = .alert + 1
        let canvas = UIView(frame: .init(origin: .zero, size: .init(width: panelSize.width, height: panelSize.height + 20)))
        canvas.backgroundColor = .systemBackground; canvas.autoresizingMask = []
        container.view.addSubview(canvas)
        let marker = UILabel(frame: .init(x: 0, y: 0, width: panelSize.width, height: 20))
        marker.text = "COMPONENT NOT_EXTENSION NOT_PHONE NO_MODEL"
        marker.font = .systemFont(ofSize: 9, weight: .semibold); marker.textAlignment = .center
        canvas.addSubview(marker)
        container.addChild(host); host.view.frame = .init(x: 0, y: 20, width: panelSize.width, height: panelSize.height)
        host.view.autoresizingMask = []; canvas.addSubview(host.view); host.didMove(toParent: container)
        window.makeKeyAndVisible(); canvas.setNeedsLayout(); canvas.layoutIfNeeded(); host.view.layoutIfNeeded()
        return .init(canvas: canvas, hostView: host.view, close: {
            host.willMove(toParent: nil); host.view.removeFromSuperview(); host.removeFromParent()
            window.isHidden = true; window.rootViewController = nil; priorKeyWindow?.makeKey()
        })
    }
    private func snapshot(_ canvas: UIView) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 3; format.opaque = true
        var rendered = false
        let image = UIGraphicsImageRenderer(size: canvas.bounds.size, format: format).image { _ in
            rendered = canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true)
        }
        #expect(rendered, "UIKit must render the actual production hierarchy.")
        return image
    }
}
#endif
