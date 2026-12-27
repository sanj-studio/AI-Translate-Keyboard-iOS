#if !SWIFT_PACKAGE && canImport(UIKit) && targetEnvironment(simulator)
import Foundation
import SwiftUI
import UIKit
import Testing
@testable import AIChatTranslator

@MainActor @Suite(.serialized) struct KeyboardT9ComponentTests {
    private final class MockT9Proxy: NSObject, UITextDocumentProxy {
        var documentContextBeforeInput: String?
        var documentContextAfterInput: String?
        var selectedText: String?
        var documentInputMode: UITextInputMode?
        var documentIdentifier: UUID = UUID()
        var returnKeyType: UIReturnKeyType = .send
        var markedText: String?

        var hasText: Bool {
            !(documentContextBeforeInput ?? "").isEmpty || !(documentContextAfterInput ?? "").isEmpty || !(markedText ?? "").isEmpty
        }

        func insertText(_ text: String) {
            documentContextBeforeInput = (documentContextBeforeInput ?? "") + text
        }

        func deleteBackward() {
            if var before = documentContextBeforeInput, !before.isEmpty {
                before.removeLast()
                documentContextBeforeInput = before
            }
        }

        func adjustTextPosition(byCharacterOffset offset: Int) {}

        func setMarkedText(_ markedText: String, selectedRange: NSRange) {
            self.markedText = markedText.isEmpty ? nil : markedText
        }

        func unmarkText() {
            markedText = nil
        }
    }

    private final class KeyFrameProbe { var frames: [String: CGRect] = [:] }

    private func makeCoordinator(
        proxy: MockT9Proxy,
        sharedStore: SharedStore,
        draftDir: URL
    ) throws -> StandaloneKeyboardCoordinator {
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let lexicon = try #require(Bundle.main.url(forResource: "wanxiang-pinyin", withExtension: "sqlite"))
        let t9Lexicon = try #require(Bundle.main.url(forResource: "wanxiang-t9", withExtension: "sqlite"))
        let draftStore = try KeyboardDraftStore(directory: draftDir)
        let coordinator = StandaloneKeyboardCoordinator(
            proxy: { proxy },
            fullAccess: { true },
            localStore: draftStore,
            dictionaryURL: dictionary,
            lexiconURL: lexicon,
            t9LexiconURL: t9Lexicon,
            nativeHostComposition: true,
            readSendSettings: { try sharedStore.settings() }
        )
        coordinator.activate()
        return coordinator
    }

    @Test func t9FullFlowDecodeLockSplitResetConfirmAndModeSwitches() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("t9-coord-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = try SharedStore(directory: root.appendingPathComponent("shared"))
        let proxy = MockT9Proxy()
        let coordinator = try makeCoordinator(proxy: proxy, sharedStore: shared, draftDir: root.appendingPathComponent("draft"))

        // Starts in 26-key mode by default, then syncs live to T9 via settings.json.
        #expect(coordinator.settings.inputLayout == .qwerty26)
        #expect(!coordinator.usesT9ChineseLayout)

        try shared.updateSettings { $0.inputLayout = .t9NineKey }
        coordinator.refresh()
        #expect(coordinator.settings.inputLayout == .t9NineKey)
        #expect(coordinator.usesT9ChineseLayout)

        // 1) Type 64426 -> 你好, left-column syllables include ni & mi, return switches to 确定.
        for d in "64426" { #expect(coordinator.typeT9Digit(String(d))) }
        #expect(coordinator.isT9Composing)
        #expect(coordinator.candidates.first?.text == "你好")
        #expect(coordinator.t9Syllables.map(\.text).contains("ni"))
        #expect(coordinator.t9Syllables.map(\.text).contains("mi"))
        #expect(coordinator.returnAction == .t9Confirm)
        #expect(coordinator.returnAction.title == "确定")
        #expect(coordinator.displayCompositionText.contains("ni"))

        // 2) Lock syllable "mi" on left column -> filters to 米糕, updates displayed pinyin.
        coordinator.selectT9Syllable("mi")
        let miTexts = coordinator.candidatePresentationPage(offset: 0, limit: 12, generation: coordinator.candidateGeneration).map(\.text)
        #expect(miTexts.contains("米糕"))
        #expect(!miTexts.contains("你好"))
        #expect(coordinator.displayCompositionText.hasPrefix("mi"))

        // 3) Tap 重输 -> clears T9 composition and returns to idle state.
        coordinator.resetT9Composition()
        #expect(!coordinator.isT9Composing)
        #expect(coordinator.compositionText.isEmpty)
        #expect(coordinator.t9Syllables.isEmpty)
        #expect(proxy.markedText == nil)
        #expect(coordinator.returnAction == .hostAction(.send))

        // 4) Type 64426 and tap 确定 -> commits raw pinyin letters "nihao" directly.
        for d in "64426" { #expect(coordinator.typeT9Digit(String(d))) }
        coordinator.pressReturn(.t9Confirm)
        #expect(!coordinator.isT9Composing)
        #expect(proxy.documentContextBeforeInput == "nihao")

        // 5) Separator (分词) splits 94'26 -> 西安, select candidate commits Chinese to host.
        #expect(coordinator.typeT9Digit("9"))
        #expect(coordinator.typeT9Digit("4"))
        coordinator.typeT9Separator()
        #expect(coordinator.typeT9Digit("2"))
        #expect(coordinator.typeT9Digit("6"))
        #expect(coordinator.compositionText == "94'26")
        coordinator.selectT9Syllable("xi")
        let allSplit = coordinator.candidatePresentationPage(offset: 0, limit: 12, generation: coordinator.candidateGeneration)
        let xian = try #require(allSplit.first { $0.text == "西安" })
        coordinator.choose(xian.index, generation: coordinator.candidateGeneration)
        #expect(proxy.documentContextBeforeInput == "nihao西安")

        // 6) 中/英 switches to English 26-key and back to Chinese T9.
        coordinator.toggleEnglish()
        #expect(coordinator.english)
        #expect(!coordinator.usesT9ChineseLayout)
        coordinator.toggleEnglish()
        #expect(!coordinator.english)
        #expect(coordinator.usesT9ChineseLayout)

        // 7) 123 opens number 9-key pad, 返回 returns to Chinese T9; 符 opens symbols, 返回 returns to Chinese T9.
        coordinator.showLayout(KeyboardSymbolPage.numbers.rawValue)
        #expect(coordinator.layout == KeyboardSymbolPage.numbers.rawValue)
        #expect(!coordinator.usesT9ChineseLayout)
        coordinator.showLayout("letters")
        #expect(coordinator.usesT9ChineseLayout)

        coordinator.showLayout(KeyboardSymbolPage.symbols.rawValue)
        #expect(coordinator.layout == KeyboardSymbolPage.symbols.rawValue)
        coordinator.showLayout("letters")
        #expect(coordinator.usesT9ChineseLayout)
    }

    @Test func hostedT9PanelKeepsHeightLockAndNonOverlappingKeysInIdleComposingAndEnglish() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("t9-visual-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let shared = try SharedStore(directory: root.appendingPathComponent("shared"))
        try shared.updateSettings {
            $0.inputLayout = .t9NineKey
            $0.showToolbarPasteButton = true
            $0.showEmojiButton = true
        }
        let proxy = MockT9Proxy()
        let model = try makeCoordinator(proxy: proxy, sharedStore: shared, draftDir: root.appendingPathComponent("draft"))

        let probe = KeyFrameProbe()
        // Intentionally propose an oversized 420pt height to verify the 312pt / 58.5pt lock holds in T9 too.
        let proposedSize = CGSize(width: 390, height: 420)
        let panel = StandaloneKeyboardPanel(model: model)
            .frame(width: proposedSize.width, height: proposedSize.height)
            .coordinateSpace(name: KeyboardTestKeyFrames.coordinateSpace)
            .onPreferenceChange(KeyboardTestKeyFrames.self) { frames in
                Task { @MainActor in probe.frames = frames }
            }
        let host = try await hostingCanvas(panel.ignoresSafeArea(), size: proposedSize)
        defer { host.close() }

        // Idle T9 state
        try await Task.sleep(for: .milliseconds(160))
        host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
        let requiredT9IDs = [
            "draft.t9.leftColumn", "draft.t9.reset", "draft.backspace",
            "draft.t9.key.1", "draft.t9.key.2", "draft.t9.key.3",
            "draft.t9.key.4", "draft.t9.key.5", "draft.t9.key.6",
            "draft.t9.key.7", "draft.t9.key.8", "draft.t9.key.9",
            "draft.openSymbols", "draft.symbols", "draft.space", "draft.mode", "draft.return",
            "draft.translate", "quickReceive.open", "draft.paste", "draft.emojiToolbar"
        ]
        for id in requiredT9IDs {
            let frame = try #require(probe.frames[id], "Missing T9 idle frame for \(id)")
            #expect(frame.width > 0 && frame.height > 0)
            #expect(frame.maxY <= 312.5, "Frame \(id) exceeded 312pt height lock: maxY=\(frame.maxY)")
        }
        let digit2Frame = try #require(probe.frames["draft.t9.key.2"])
        #expect(digit2Frame.height <= 58.6, "T9 key row exceeded 58.5pt cap: \(digit2Frame.height)")
        // Verify no layout quick-switch button exists on the keyboard.
        #expect(probe.frames["draft.layoutSwitch"] == nil)

        // Composing T9 state
        for d in "64426" { #expect(model.typeT9Digit(String(d))) }
        try await Task.sleep(for: .milliseconds(160))
        host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
        let composingReturn = try #require(probe.frames["draft.return"])
        #expect(composingReturn.maxY <= 312.5)
        let composingLeft = try #require(probe.frames["draft.t9.leftColumn"])
        #expect(composingLeft.maxY <= 312.5)

        // Switch to English -> shows 26-key letters (e.g. draft.key.q, draft.key.p)
        model.resetT9Composition()
        model.toggleEnglish()
        try await Task.sleep(for: .milliseconds(160))
        host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
        #expect(probe.frames["draft.key.q"] != nil)
        #expect(probe.frames["draft.key.p"] != nil)

        // Toggle paste & emoji off -> buttons hide while T9 remains intact
        model.toggleEnglish()
        try shared.updateSettings {
            $0.showToolbarPasteButton = false
            $0.showEmojiButton = false
        }
        model.refresh()
        try await Task.sleep(for: .milliseconds(160))
        host.canvas.layoutIfNeeded(); host.hostView.layoutIfNeeded()
        #expect(model.usesT9ChineseLayout)
        #expect(probe.frames["draft.paste"] == nil)
        #expect(probe.frames["draft.emojiToolbar"] == nil)
    }

    private struct HostedCanvas {
        let window: UIWindow
        let canvas: UIView
        let hostView: UIView
        let controller: UIViewController
        @MainActor func close() {
            controller.willMove(toParent: nil)
            hostView.removeFromSuperview()
            controller.removeFromParent()
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    private func hostingCanvas<Content: View>(_ view: Content, size: CGSize) async throws -> HostedCanvas {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: CGSize(width: max(size.width, 400), height: max(size.height, 440)))
        let rootVC = UIViewController()
        let canvas = UIView(frame: CGRect(origin: .zero, size: size))
        rootVC.view.addSubview(canvas)
        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(origin: .zero, size: size)
        rootVC.addChild(host)
        canvas.addSubview(host.view)
        host.didMove(toParent: rootVC)
        window.rootViewController = rootVC
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(100))
        return HostedCanvas(window: window, canvas: canvas, hostView: host.view, controller: host)
    }
}
#endif
