#if !SWIFT_PACKAGE && canImport(UIKit)
import Foundation
import SwiftUI
import UIKit
import Vision
import Testing
@testable import AIChatTranslator

/// Historical test identifier retained so existing CoreTests selection is stable.
/// Renders the production panel inside the existing main App: NOT_EXTENSION,
/// NOT_MODEL, NOT_INPUT_FLOW. No keyboard extension or host proxy is operated.
@MainActor @Suite(.serialized) struct KeyboardAppearanceV073Tests {
    @Test func alphabeticRowsKeepContiguousTouchFramesInBothLanguages() async throws {
        #if targetEnvironment(simulator)
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alphabetic-key-widths")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rows = KeyboardLetterRows.letters.enumerated().map { index, letters in
            let keys = letters.map { "draft.key.\($0)" }
            return index == 2 ? ["draft.shift"] + keys + ["draft.backspace"] : keys
        }
        let footer = ["draft.openSymbols", "draft.symbols", "draft.space", "draft.mode", "draft.return"]
        var records: [String: [String: [CGFloat]]] = [:]
        for width: CGFloat in [320, 390, 440, 844] {
            let size = CGSize(width: width, height: width == 844 ? 218 : KeyboardLetterKeyLayout.portraitHeight)
            let drafts = folder.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: drafts) }
            let store = try KeyboardDraftStore(directory: drafts)
            try store.saveInputPreference(.aiInput)
            let model = StandaloneKeyboardCoordinator(proxy: { nil }, fullAccess: { false },
                                                     localStore: store, dictionaryURL: dictionary)
            model.beginAIComposition()
            let probe = AlphabeticFrameProbe()
            let content = StandaloneKeyboardPanel(model: model)
                .frame(width: width, height: size.height)
                .coordinateSpace(name: KeyboardTestKeyFrames.coordinateSpace)
                .onPreferenceChange(KeyboardTestKeyFrames.self) { frames in
                    Task { @MainActor in probe.frames = frames }
                }
            let host = try await hostingCanvas(content.ignoresSafeArea(), panelSize: size,
                                               caption: "iOS SIMULATOR · PRODUCTION KEYBOARD COMPONENT", dark: false)
            defer { host.close() }
            var chinese: [String: CGRect] = [:]
            for language in ["zh", "en"] {
                if language == "en" {
                    model.toggleEnglish()
                    model.toggleLetterShift()
                }
                #expect(model.english == (language == "en") && !model.letterShifted)
                try await Task.sleep(for: .milliseconds(150))
                host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
                let punctuation = language == "en" ? "draft.period" : "draft.comma"
                let ids = rows.flatMap { $0 } + footer + [punctuation]
                let frames = try Dictionary(uniqueKeysWithValues: ids.map { id in
                    (id, try #require(probe.frames[id], "Missing key frame: \(id)"))
                })
                for row in rows {
                    let keys = try row.map { try #require(frames[$0]) }
                    for key in keys {
                        #expect(key.width > 0 && key.minX >= -0.01 && key.maxX <= width + 0.01)
                        #expect(key.minY >= -0.01 && key.maxY <= size.height + 0.01)
                        if let first = keys.first { #expect(abs(key.minY - first.minY) < 0.01) }
                    }
                    for (left, right) in zip(keys, keys.dropFirst()) {
                        #expect(abs(left.maxX - right.minX) < 0.01)
                    }
                }
                if language == "zh" { chinese = frames }
                else {
                    for id in rows.flatMap({ $0 }) + footer { #expect(chinese[id] == frames[id]) }
                    #expect(chinese["draft.comma"] == frames[punctuation])
                }
                records["\(Int(width))-\(language)"] = frames.mapValues { [$0.minX, $0.minY, $0.width, $0.height] }
                if width == 440 {
                    try #require(snapshot(host.canvas).pngData()).write(
                        to: folder.appendingPathComponent("\(language).png"), options: .atomic)
                }
            }
        }
        let data = try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: folder.appendingPathComponent("frames.json"), options: .atomic)
        #endif
    }

    private final class AlphabeticFrameProbe {
        var frames: [String: CGRect] = [:]
    }

    @Test func build40RendersProductionKeycapsAtCompactAndWideWidths() async throws {
        #if targetEnvironment(simulator)
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("build40-keyboard-renders")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for width: CGFloat in [320, 390, 440] {
            let directory = folder.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = try KeyboardDraftStore(directory: directory)
            try store.saveInputPreference(.aiInput)
            let model = StandaloneKeyboardCoordinator(proxy: { nil }, fullAccess: { false },
                                                     localStore: store, dictionaryURL: dictionary)
            model.beginAIComposition()
            let size = CGSize(width: width, height: KeyboardLetterKeyLayout.portraitHeight)
            let content = StandaloneKeyboardPanel(model: model).frame(width: width, height: size.height)
            let host = try await hostingCanvas(content.ignoresSafeArea(), panelSize: size,
                                               caption: "SIMULATOR · PRODUCTION PANEL COMPONENT", dark: false)
            defer { host.close() }
            for layout in ["letters", "symbols", "moreSymbols"] {
                model.showLayout(layout)
                try await Task.sleep(for: .milliseconds(150))
                let rendered = snapshot(host.canvas)
                let output = folder.appendingPathComponent("component-\(Int(width))-\(layout).png")
                try #require(rendered.pngData()).write(to: output, options: .atomic)
                #expect(rendered.size == CGSize(width: width, height: size.height + 20))
            }
        }
        #endif
    }

    @Test func candidateRowsRenderAt320390And440Points() async throws {
        #if targetEnvironment(simulator)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("upgraded-candidate-renders")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for width: CGFloat in [320, 390, 440] {
            let directory = folder.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = try KeyboardDraftStore(directory: directory)
            try store.saveInputPreference(.aiInput)
            let model = StandaloneKeyboardCoordinator(proxy: { nil }, fullAccess: { false }, localStore: store)
            model.beginAIComposition()
            let size = CGSize(width: width, height: KeyboardLetterKeyLayout.portraitHeight)
            let content = StandaloneKeyboardPanel(model: model).frame(width: width, height: size.height)
            let host = try await hostingCanvas(content.ignoresSafeArea(), panelSize: size,
                                               caption: "SIMULATOR · PRODUCTION PANEL COMPONENT", dark: false)
            defer { host.close() }
            for key in "huzhim" { model.type(String(key)) }
            #expect(model.candidates.first?.text == "胡志明")
            for language in ["zh", "en", "next"] {
                if language == "en" {
                    model.clearDraft()
                    model.toggleEnglish()
                    for key in "hel" { model.type(String(key)) }
                    #expect(model.predictions.contains("hello") && model.predictions.contains("help"))
                } else if language == "next" {
                    model.clearDraft()
                    for key in "hello where" { model.type(String(key)) }
                    #expect(model.predictions.contains("are") && model.predictions.contains("is"))
                }
                try await Task.sleep(for: .milliseconds(150))
                host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
                let rendered = snapshot(host.canvas)
                #expect(rendered.size == CGSize(width: width, height: size.height + 20))
                let filename = "candidate-panel-\(Int(width))-\(language).png"
                try #require(rendered.pngData()).write(to: folder.appendingPathComponent(filename), options: .atomic)
                let regions = accessibilityFrames(in: host.canvas).frames
                print("PUBLIC_CANDIDATE_PANEL width=\(width) language=\(language) axRegions=\(regions.count)")
            }
        }
        #endif
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["AICT_V081_COMPONENTS"] == "recent-read-only"))
    func recentReplyReadOnlyPanelPreservesDraftAndFixedRegionsWithoutModel() async throws {
        guard ProcessInfo.processInfo.environment["AICT_V081_COMPONENTS"] == "recent-read-only" else { return }
        #if !targetEnvironment(simulator)
        print("V081_COMPONENT_NOT_RUN simulator_only_no_physical_acceptance")
        return
        #endif
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let relativeFolder = "v082-clipboard-component-renders/" + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(relativeFolder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var records: [[String: Any]] = []
        var measuredComparisons = 0
        var unavailableComparisons = 0
        let fixedIDs = ["draft.candidateRegion", "draft.toolbarRegion", "draft.keyGrid"]
        let proposals: [(String, CGSize)] = [
            ("portrait-320", .init(width: 320, height: 308)),
            ("portrait-390", .init(width: 390, height: 308)),
            ("portrait-440", .init(width: 440, height: 308)),
            ("landscape-component-844", .init(width: 844, height: 238))
        ]
        for (proposal, size) in proposals {
            for dark in [false, true] {
                let isolated = folder.appendingPathComponent("fixture-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: isolated) }
                let settings = TranslationSettings()
                let receiver = RecentReplyCoordinator(settings: { settings }, fullAccess: { true })
                let store = try KeyboardDraftStore(directory: isolated.appendingPathComponent("draft"))
                try store.saveInputPreference(.aiInput)
                let model = StandaloneKeyboardCoordinator(proxy: { nil }, fullAccess: { false },
                    localStore: store, dictionaryURL: dictionary, recentCoordinator: receiver)
                model.beginAIComposition()
                let content = StandaloneKeyboardPanel(model: model)
                    .frame(width: size.width, height: size.height)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let host = try await hostingCanvas(content.ignoresSafeArea(), panelSize: size,
                    caption: "COMPONENT_NOT_EXTENSION · NOT_SYSTEM_PASTE · NO_MODEL", dark: dark)
                defer { host.close() }
                var baseline: [String: CGRect] = [:]
                for state in ["idle", "nihao", "recent-unselected", "recent-selected", "back-ai"] {
                    switch state {
                    case "nihao":
                        for letter in "nihao" { model.type(String(letter)) }
                        #expect(model.compositionText == "nihao" && model.candidates.first?.text == "你好")
                    case "recent-unselected":
                        model.enterRecentReplies()
                        #expect(model.recentMode && receiver.sourceText.isEmpty && !receiver.canTranslate)
                    case "recent-selected":
                        let token = try #require(receiver.beginPaste()); receiver.acceptPaste(text: "พรุ่งนี้เจอกันตอนเก้าโมง", token: token)
                        #expect(receiver.sourceText == "พรุ่งนี้เจอกันตอนเก้าโมง" && receiver.translatedText.isEmpty)
                    case "back-ai":
                        model.leaveRecentReplies()
                        #expect(!model.recentMode && model.compositionText == "nihao" && model.candidates.first?.text == "你好")
                    default: break
                    }
                    #expect(model.session == nil && model.hostPendingInput == nil && receiver.requestID == nil)
                    #expect(model.draft.committedText.isEmpty && model.state == .aiComposing)
                    try await Task.sleep(for: .milliseconds(120))
                    host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
                    let image = snapshot(host.canvas)
                    let configuration = proposal + "-" + (dark ? "dark" : "light")
                    let filename = "v082-" + configuration + "-" + state + "-COMPONENT_NOT_EXTENSION.png"
                    try #require(image.pngData()).write(to: folder.appendingPathComponent(filename), options: .atomic)
                    let observed = accessibilityFrames(in: host.canvas)
                    if state == "idle" { baseline = observed.frames }
                    var deltas: [String: [CGFloat]] = [:]
                    if state != "idle" {
                        for id in fixedIDs {
                            if let before = baseline[id], let after = observed.frames[id] {
                                let values = [after.minX - before.minX, after.minY - before.minY,
                                              after.width - before.width, after.height - before.height]
                                deltas[id] = values; measuredComparisons += 1
                                #expect(values.allSatisfy { abs($0) <= 0.01 }, "Observed fixed component region moved: \(id)")
                            } else { unavailableComparisons += 1 }
                        }
                    }
                    records.append([
                        "file": filename, "configuration": configuration, "state": state,
                        "panelSizePoints": [size.width, size.height],
                        "observedHostingViewFramePoints": [host.hostView.frame.minX, host.hostView.frame.minY,
                                                           host.hostView.frame.width, host.hostView.frame.height],
                        "observedAXFramesPoints": observed.frames.mapValues { [$0.minX, $0.minY - 20, $0.width, $0.height] },
                        "fixedRegionDeltasPoints": deltas,
                        "missingFixedRegionAXIdentifiers": fixedIDs.filter { observed.frames[$0] == nil },
                        "rootAXFrame": "UNAVAILABLE_NOT_REQUESTED_BY_EXISTING_HELPER; hosting UIView frame separately observed",
                        "unconfirmedPublicPinyin": model.compositionText,
                        "recentMode": model.recentMode, "recentSelected": !receiver.sourceText.isEmpty,
                        "modelRequests": 0, "realHostProxySupplied": false,
                        "actualExtensionOperated": false, "contextMenuPhysicalInteractionTested": false
                    ])
                }
            }
        }
        #expect(records.count == 40)
        let manifest: [String: Any] = [
            "scope": "Simulator existing main-App-hosted production SwiftUI panel only; COMPONENT_NOT_EXTENSION; NO_MODEL; NO_HOST_PROXY",
            "observedAtUTC": ISO8601DateFormatter().string(from: Date()),
            "artifactFolderUnderAppTmp": relativeFolder, "images": records,
            "actualAXFixedRegionComparisons": measuredComparisons,
            "unavailableAXFixedRegionComparisons": unavailableComparisons,
            "zeroDisplacementCoverage": measuredComparisons > 0 ? "ONLY_OBSERVED_COMPONENT_AX_REGIONS" : "UNAVAILABLE_NO_COORDINATES_INVENTED",
            "compositionRestored": "nihao remains unconfirmed after recent-mode round trip",
            "privacy": "New isolated temporary stores and injected public Thai text only; no production cache, settings, draft, Keychain or provider read by test objects",
            "renderMeaning": "Proposed widths/themes and landscape-sized component inside one Simulator; not actual device rotation, keyboard extension or phone screenshots",
            "contextMenuMeaning": "Mode state is driven through production coordinator; context-menu touch selection is NOT_TESTED by this component case",
            "modelRequests": 0, "hostWrites": 0, "physicalAcceptance": false
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            .write(to: FileManager.default.temporaryDirectory.appendingPathComponent("v082-clipboard-component-manifest.public.json"), options: .atomic)
        print("V081_COMPONENT_PUBLIC images=\(records.count) folder=\(relativeFolder) observedFixedComparisons=\(measuredComparisons) unavailableFixedComparisons=\(unavailableComparisons) COMPONENT_NOT_EXTENSION NO_MODEL")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["AICT_V076_COMPONENTS"] == "public-render-no-model"))
    func productionPanelFourStatesInLightAndDarkWithoutModelOrHostWrites() async throws {
        guard ProcessInfo.processInfo.environment["AICT_V076_COMPONENTS"] == "public-render-no-model" else { return }
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let relativeFolder = "v076-component-renders/" + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(relativeFolder)
        let drafts = folder.appendingPathComponent("isolated-drafts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: drafts) }
        var records: [[String: Any]] = []
        var measuredBottomRowFrames = 0
        var samplesWithMissingBottomRowElements = 0
        // Widths are component proposals on the same phone, not separate devices.
        for width: CGFloat in [320, 390, 440] {
            for dark in [false, true] {
                let size = CGSize(width: width, height: 308)
                let theme = dark ? "dark" : "light"
                let configuration = "portrait-\(Int(width))-\(theme)"
                let store = try KeyboardDraftStore(directory: drafts.appendingPathComponent(UUID().uuidString))
                try store.saveInputPreference(.aiInput)
                let model = StandaloneKeyboardCoordinator(proxy: { nil }, fullAccess: { false },
                                                         localStore: store, dictionaryURL: dictionary)
                model.beginAIComposition()
                let caption = "COMPONENT ONLY · NOT_EXTENSION · NOT_MODEL"
                let content = StandaloneKeyboardPanel(model: model)
                    .frame(width: size.width, height: size.height)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let host = try await hostingCanvas(content.ignoresSafeArea(), panelSize: size,
                                                  caption: caption, dark: dark)
                defer { host.close() }
                for layout in ["letters", "symbols"] {
                    // Exercise the existing local layout setter only. No host,
                    // private draft, provider, pending composition or preview.
                    model.showLayout(layout)
                    #expect(model.layout == layout && model.state == .aiComposing)
                    #expect(model.compositionText.isEmpty && model.draft.committedText.isEmpty)
                    #expect(model.session == nil && model.hostPendingInput == nil)
                    try await Task.sleep(for: .milliseconds(100))
                    host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
                    let rendered = snapshot(host.canvas)
                    let filename = "v076-bottom-row-\(configuration)-\(layout)-NOT_EXTENSION.png"
                    try #require(rendered.pngData()).write(to: folder.appendingPathComponent(filename), options: .atomic)
                    let recognized = try recognize(rendered)
                    let compact = recognized.components(separatedBy: .whitespacesAndNewlines).joined()
                    #expect(compact.contains("NOT_EXTENSION") || compact.contains("NOTEXTENSION"))
                    #expect(rendered.size == CGSize(width: size.width, height: size.height + 20))
                    let geometry = accessibilityFrames(in: host.canvas)
                    let requiredBottomIDs = ["draft.mode", "draft.symbols", "draft.comma", "draft.space", "draft.return",
                                             layout == "letters" ? "draft.period" : "draft.backspace"]
                    #expect(geometry.frames["draft.emoji"] == nil, "The independent Emoji button must remain absent.")
                    let missing = requiredBottomIDs.filter { geometry.frames[$0] == nil }
                    let bottomFrames = geometry.frames.filter { requiredBottomIDs.contains($0.key) }
                    measuredBottomRowFrames += bottomFrames.count
                    if !missing.isEmpty { samplesWithMissingBottomRowElements += 1 }
                    records.append([
                        "file": filename, "layout": layout, "configuration": configuration, "theme": theme,
                        "panelSizePoints": [size.width, size.height],
                        "imagePixels": [rendered.cgImage?.width ?? 0, rendered.cgImage?.height ?? 0],
                        "caption": caption, "localVisionText": recognized,
                        "sameHostingHierarchyPerConfiguration": true,
                        "proxySupplied": false, "proxyWrites": 0, "modelRequests": 0,
                        "publicDraft": model.draft.committedText, "composition": model.compositionText,
                        "previewFixtureUsed": false,
                        "geometrySource": "Observed public UIKit AX frames only; coordinates relative to the component panel, not the physical Extension screen",
                        "measuredFramesPoints": geometry.frames.mapValues { [$0.minX, $0.minY - 20, $0.width, $0.height] },
                        "missingBottomRowIdentifiers": missing, "objectsInspected": geometry.objects,
                        "geometryCoverage": missing.isEmpty ? "MEASURED_COMPONENT_BOTTOM_ROW_ONLY" : "PARTIAL_AX_UNAVAILABLE",
                        "physicalTouchInteractionTested": false
                    ])
                }
            }
        }
        #expect(records.count == 12)
        let manifest: [String: Any] = [
            "scope": "Physical iPhone existing main-App-hosted production component only; NOT_EXTENSION, NOT_MODEL, NOT_INPUT_FLOW",
            "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") ?? "unknown",
            "appBuild": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "unknown",
            "observedAtUTC": ISO8601DateFormatter().string(from: Date()),
            "artifactFolderUnderAppTmp": relativeFolder, "images": records,
            "renderer": "UIHostingController + UIKit drawHierarchy of production StandaloneKeyboardView.swift compiled only into existing CoreTests with KEYBOARD_VISUAL_TEST; not screen capture",
            "purpose": "Twelve minimal bottom-row appearance renders: widths 320/390/440, light/dark, letters/symbols. This run does not repeat prior coordinator or translation tests.",
            "previewMeaning": "No preview fixture used; no provider, model request, confirmation or insertion. Host proxy is nil.",
            "geometryMeaning": "Only observed public AX frames are recorded. Missing nodes are explicitly unavailable, never derived from layout formulas. Component pictures do not establish physical key touch bounds, system safe area or zero displacement.",
            "geometryFrameComparisons": 0, "zeroPointDisplacementAcceptance": false,
            "measuredBottomRowFrameSamples": measuredBottomRowFrames,
            "samplesWithMissingBottomRowElements": samplesWithMissingBottomRowElements,
            "localVisionMeaning": "Local OCR of these public component PNGs only, used to check the evidence caption; not translation or receive OCR acceptance.",
            "drafts": "New isolated empty temporary stores per width/theme, removed after rendering; existing user drafts are never read or cleared.",
            "modelRequests": 0, "privateTextRead": false, "sharedStoreRead": false, "credentialsRead": false,
            "zeroClaimsScope": "The component test objects only. The host App starts normally and may restore its official connection; these fixture flags do not assert zero whole-process credentials or network access.",
            "realHostProxyUsed": false, "extensionLoadedOrOperated": false,
            "physicalScreenSafeAreaAcceptance": false, "physicalRotationAcceptance": false,
            "physicalTouchInteractionTested": false,
            "note": "All widths are component proposals inside one physical own-App host; not a second iPhone, actual orientation change or actual Keyboard Extension interaction."
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("v076-component-manifest.public.json"), options: .atomic)
        print("V076_COMPONENT_PUBLIC images=\(records.count) folder=\(relativeFolder) observedBottomFrames=\(measuredBottomRowFrames) NOT_EXTENSION NOT_MODEL noHostWrites")
    }

    private struct HostingCanvas {
        let canvas: UIView
        let hostView: UIView
        let close: () -> Void
    }

    private func hostingCanvas<V: View>(_ content: V, panelSize: CGSize,
                                       caption: String, dark: Bool) async throws -> HostingCanvas {
        // A hosted Swift Testing case may start before the real App scene has
        // become active. Yield the main actor for at most five seconds; never
        // substitute a background scene or manufacture one for the fixture.
        func activeScene() -> UIWindowScene? {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
        }
        var observedScene = activeScene()
        for _ in 0..<50 {
            if observedScene != nil { break }
            try await Task.sleep(for: .milliseconds(100))
            observedScene = activeScene()
        }
        let scene = try #require(observedScene, "The real main App must reach foregroundActive within five seconds.")
        let priorKeyWindow = scene.windows.first { $0.isKeyWindow }
        let size = CGSize(width: panelSize.width, height: panelSize.height + 20)
        let container = UIViewController()
        container.overrideUserInterfaceStyle = dark ? .dark : .light
        let host = UIHostingController(rootView: content)
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = container
        window.windowLevel = .alert + 1
        let canvas = UIView(frame: CGRect(origin: .zero, size: size))
        canvas.backgroundColor = .systemBackground; canvas.autoresizingMask = []
        container.view.addSubview(canvas)
        let marker = UILabel(frame: CGRect(x: 0, y: 0, width: panelSize.width, height: 20))
        marker.text = caption; marker.font = .systemFont(ofSize: 9, weight: .semibold)
        marker.textAlignment = .center; marker.textColor = .label
        canvas.addSubview(marker)
        container.addChild(host)
        host.view.frame = CGRect(x: 0, y: 20, width: panelSize.width, height: panelSize.height)
        host.view.autoresizingMask = []
        canvas.addSubview(host.view); host.didMove(toParent: container)
        window.makeKeyAndVisible()
        canvas.setNeedsLayout(); canvas.layoutIfNeeded(); host.view.layoutIfNeeded()
        return HostingCanvas(canvas: canvas, hostView: host.view, close: {
            host.willMove(toParent: nil); host.view.removeFromSuperview(); host.removeFromParent()
            window.isHidden = true; window.rootViewController = nil; priorKeyWindow?.makeKey()
        })
    }

    private func snapshot(_ canvas: UIView) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 3; format.opaque = true
        var didDraw = false
        let image = UIGraphicsImageRenderer(size: canvas.bounds.size, format: format).image { _ in
            didDraw = canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true)
        }
        #expect(didDraw, "UIKit hierarchy rendering must succeed.")
        return image
    }

    private func accessibilityFrames(in canvas: UIView) -> (frames: [String: CGRect], objects: Int) {
        let identifiers: Set<String> = ["draft.candidateRegion", "draft.toolbarRegion", "draft.keyGrid", "draft.compositionSlot",
            "draft.key.q", "draft.key.a", "draft.key.z", "draft.shift", "draft.backspace", "draft.mode", "draft.symbols", "draft.emoji", "draft.comma", "draft.space", "draft.period", "draft.return"]
        var frames: [String: CGRect] = [:]
        var seen: Set<ObjectIdentifier> = []
        func visit(_ object: NSObject) {
            guard seen.count < 4000, seen.insert(ObjectIdentifier(object)).inserted else { return }
            if let item = object as? any UIAccessibilityIdentification,
               let identifier = item.accessibilityIdentifier, identifiers.contains(identifier) {
                let frame = canvas.convert(object.accessibilityFrame, from: canvas.window?.screen.coordinateSpace ?? canvas)
                if frame.minX.isFinite && frame.minY.isFinite && frame.width.isFinite && frame.height.isFinite && frame.width > 0 && frame.height > 0 {
                    frames[identifier] = frame
                }
            }
            if let view = object as? UIView { view.subviews.forEach(visit) }
            if let children = object.accessibilityElements { children.compactMap { $0 as? NSObject }.forEach(visit) }
            if let children = object.automationElements { children.compactMap { $0 as? NSObject }.forEach(visit) }
            let count = object.accessibilityElementCount()
            if count > 0 && count <= 300 {
                for index in 0..<count { if let child = object.accessibilityElement(at: index) as? NSObject { visit(child) } }
            }
        }
        visit(canvas)
        return (frames, seen.count)
    }

    private func recognize(_ image: UIImage) throws -> String {
        let cg = try #require(image.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: cg).perform([request])
        return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
    }
}
#endif
