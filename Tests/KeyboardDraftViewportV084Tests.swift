#if !SWIFT_PACKAGE && canImport(UIKit)
import Foundation
import SwiftUI
import UIKit
import Testing
@testable import AIChatTranslator

/// Actual production panel rendered in the main App's Simulator test host.
/// NOT_EXTENSION, NOT_PHONE, NO_MODEL. No production draft or Keychain is read.
@MainActor @Suite(.serialized) struct KeyboardDraftViewportV084Tests {
    @Test func visibleDraftCaretBlinksAndStopsWhenHidden() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = UIViewController()
        let viewport = DraftCaretScrollView(frame: CGRect(x: 20, y: 80, width: 180, height: 30))
        viewport.update(.init(composition: "ni"))
        controller.view.addSubview(viewport)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        let caret = try #require(viewport.subviews.lazy.flatMap { $0.layer.sublayers ?? [] }
            .first { $0.animation(forKey: "caret.blink") != nil })
        var sawVisible = false, sawHidden = false
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(120))
            guard let opacity = caret.presentation()?.opacity else { continue }
            sawVisible = sawVisible || opacity > 0.9
            sawHidden = sawHidden || opacity < 0.1
            if sawVisible && sawHidden { break }
        }
        #expect(sawVisible && sawHidden)
        viewport.showsCaret = false
        #expect(caret.isHidden && caret.animation(forKey: "caret.blink") == nil)
    }

    @Test func productionLongDraftFollowsItsTailWithoutChangingTheFullSource() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        for count in [20, 100, 500] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("v084-tail-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let store = try KeyboardDraftStore(directory: folder)
            try store.saveInputPreference(.aiInput)
            let model = StandaloneKeyboardCoordinator(proxy: { nil }, fullAccess: { false }, localStore: store, dictionaryURL: dictionary)
            model.beginAIComposition()
            let source = String(repeating: "中", count: count) + " END🙂"
            model.draft = .init(committedText: source)
            let host = UIHostingController(rootView: StandaloneKeyboardPanel(model: model).frame(width: 390, height: 308))
            let window = UIWindow(windowScene: scene); window.frame = CGRect(x: 0, y: 0, width: 390, height: 308)
            window.rootViewController = host; window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            try await Task.sleep(for: .milliseconds(180)); host.view.layoutIfNeeded()
            let scrollers = descendants(host.view).compactMap { $0 as? UIScrollView }
            let viewport = try #require(scrollers.max(by: { $0.contentSize.width < $1.contentSize.width }))
            #expect(viewport.contentSize.width > viewport.bounds.width)
            #expect(viewport.contentOffset.x + viewport.bounds.width >= viewport.contentSize.width - 8,
                    "Long source must reveal its current end, not remain at the first characters")
            #expect(try model.draft.translationSource() == source)
        }
    }
    @Test func middleCursorEditsAndPinyinSelectionRemainVisibleInTheFixedViewport() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("v084-middle-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try KeyboardDraftStore(directory: folder)
        try store.saveInputPreference(.aiInput)
        let model = StandaloneKeyboardCoordinator(proxy: { nil }, fullAccess: { false }, localStore: store, dictionaryURL: dictionary)
        model.beginAIComposition()
        let original = String(repeating: "中英文 LINE🙂 ", count: 50) + " END"
        model.draft = .init(committedText: original)
        let host = UIHostingController(rootView: StandaloneKeyboardPanel(model: model).frame(width: 390, height: 308))
        let window = UIWindow(windowScene: scene); window.frame = CGRect(x: 0, y: 0, width: 390, height: 308)
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(150)); host.view.layoutIfNeeded()
        let viewport = try #require(descendants(host.view).compactMap { $0 as? DraftCaretScrollView }.first)
        let frame = viewport.frame
        #expect(!viewport.canBecomeFirstResponder)
        for offset in [0, (original as NSString).length / 2, (original as NSString).length] {
            model.moveDraftCursor(toUTF16: offset)
            try await Task.sleep(for: .milliseconds(100)); host.view.layoutIfNeeded()
            #expect(viewport.caretRect.minX >= viewport.contentOffset.x - 0.5)
            #expect(viewport.caretRect.maxX <= viewport.contentOffset.x + viewport.bounds.width + 0.5)
            #expect(viewport.frame == frame && model.draft.committedText == original)
        }
        model.moveDraftCursor(toUTF16: (original as NSString).length / 2)
        let at = model.draft.insertionOffsetUTF16
        for letter in "nihao" { model.type(String(letter)) }
        #expect(model.candidates.first?.text == "你好")
        model.choose(0, generation: model.candidateGeneration)
        let inserted = (original as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: "你好")
        #expect(model.draft.committedText == inserted)
        model.backspace(); model.type("XYZ")
        let expected = (original as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: "你XYZ")
        try await Task.sleep(for: .milliseconds(100)); host.view.layoutIfNeeded()
        #expect(try model.draft.translationSource() == expected)
        #expect(try store.load()?.buffer.committedText == expected)
        #expect(viewport.caretRect.minX >= viewport.contentOffset.x - 0.5)
        #expect(viewport.caretRect.maxX <= viewport.contentOffset.x + viewport.bounds.width + 0.5)
        #expect(viewport.frame == frame && model.session == nil)
        let artifact = FileManager.default.temporaryDirectory.appendingPathComponent("v084-cursor-COMPONENT-NOT-EXTENSION.png")
        let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true) }
        try #require(image.pngData()).write(to: artifact)
        print("V084_CURSOR_COMPONENT_PUBLIC file=\(artifact.lastPathComponent) fixedViewport=PASS modelRequests=0 hostProxySupplied=false NOT_EXTENSION NOT_PHONE")
    }
    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap { descendants($0) } }
}
#endif
