import XCTest
import UIKit
import UniformTypeIdentifiers

/// Actual installed Simulator Keyboard Extension and public system pasteboard.
/// No proxy fixture, provider, fake document ID, model request or chat send.
/// Physical phone, third-party chat copying and model quality remain separate.
@MainActor final class KeyboardV083FlowUITests: XCTestCase {
    private let app = XCUIApplication()
    private let originalHost = "今天晚上一起吃饭吗？"
    private let firstMessage = "สวัสดี"
    private let secondMessage = "พรุ่งนี้เจอกันตอนเก้าโมง"
    private var wrotePublicClipboardFixture = false
    private var nativePasteTaps = 0
    private var nativePastePermissionDialogs = 0
    private var prematurePastePermissionDialogs = 0
    private var initialFullAccess: Bool?

    private func cleanUpPublicFixture() {
        #if targetEnvironment(simulator)
        if wrotePublicClipboardFixture { UIPasteboard.general.setItems([], options: [.localOnly: true]) }
        if initialFullAccess == false { try? setSimulatorFullAccess(false) }
        #endif
    }

    func testEnglishHostAndAIDraftChineseCandidatesAndIndependentLanguageOverlay() throws {
        defer { cleanUpPublicFixture() }
        let host = try preparePublicKeyboard()
        XCTAssertTrue(app.buttons["draft.hostMode"].exists,
                      "A normal new session must show AI input before any explicit mode choice.")
        let frames = try actualVisibleFrames()
        let initialDirection = app.buttons["draft.languages"].label
        let originalLanguages = try supportedSendingLanguages(from: initialDirection)

        try chooseMode(menuID: "draft.chooseHostMode", label: "直接输入")
        try setEnglish(true)
        try typeKeys("japan")
        let typedHost = try XCTUnwrap(host.value as? String)
        XCTAssertEqual(typedHost.components(separatedBy: "japan").count - 1, 1)
        XCTAssertEqual(typedHost.replacingOccurrences(of: "japan", with: ""), originalHost,
                       "Literal English must reach the current host cursor without replacing its existing text.")
        XCTAssertFalse(app.staticTexts["draft.composition"].exists)
        XCTAssertFalse(app.staticTexts["draft.source"].exists)
        try assertFrames(frames, state: "host-English-japan")
        attach("v083-actual-simulator-HOST-English-japan-NOT_MODEL")
        for _ in 0..<5 { try tapKey("draft.backspace") }
        assertHostUnchanged(host)

        try chooseMode(menuID: "draft.chooseAIMode", label: "翻译输入")
        try setEnglish(true)
        try typeKeys("japan")
        assertText("japan", id: "draft.source")
        XCTAssertFalse(app.staticTexts["draft.composition"].exists)
        assertHostUnchanged(host)

        // A copied public fixture must not be read merely by entering the mode.
        writePublicClipboard(firstMessage)
        try chooseMode(menuID: "draft.chooseRecentMode", label: "粘贴翻译")
        try assertNoPastePermissionBeforeUserAction(stage: "explicit-mode-selection")
        XCTAssertFalse(app.staticTexts["recent.original"].exists)
        XCTAssertFalse(app.staticTexts["recent.translation"].exists)
        XCTAssertTrue(element("recent.paste").exists)
        let initialReceiveDirection = app.buttons["draft.languages"].label
        XCTAssertTrue(initialReceiveDirection.hasPrefix("接收译文语言："))
        assertHostUnchanged(host)
        try chooseMode(menuID: "draft.chooseAIMode", label: "翻译输入")
        assertText("japan", id: "draft.source")

        try chooseSendingLanguage(.source, code: "auto", name: "自动识别")
        assertText("japan", id: "draft.source")
        try chooseSendingLanguage(.target, code: "th", name: "泰语")
        try chooseSendingLanguage(.source, code: "en", name: "英语")
        XCTAssertTrue(app.buttons["draft.languages"].label.hasPrefix("英语到泰语"))
        assertText("japan", id: "draft.source")
        try chooseSendingLanguage(.source, code: "ja", name: "日语")
        XCTAssertTrue(app.buttons["draft.languages"].label.hasPrefix("日语到泰语"))
        XCTAssertEqual(app.buttons["draft.mode"].label, "EN", "Translation source selection must not change the keyboard's input engine.")
        assertText("japan", id: "draft.source")
        try chooseSendingLanguage(.source, code: "auto", name: "自动识别")
        try chooseSendingLanguage(.target, code: "en", name: "英语")
        XCTAssertTrue(app.buttons["draft.languages"].label.hasPrefix("自动识别到英语"))
        assertText("japan", id: "draft.source"); assertHostUnchanged(host)
        try assertFrames(frames, state: "target-English-source-auto")
        attach("v083-actual-simulator-independent-source-target-English-NOT_MODEL")

        writePublicClipboard(firstMessage)
        try chooseMode(menuID: "draft.chooseRecentMode", label: "粘贴翻译")
        try assertNoPastePermissionBeforeUserAction(stage: "explicit-mode-selection")
        XCTAssertFalse(app.staticTexts["recent.original"].exists)
        XCTAssertEqual(app.buttons["draft.languages"].label, initialReceiveDirection,
                       "Sending source and target changes must not change the receiving target.")
        assertHostUnchanged(host)
        try chooseMode(menuID: "draft.chooseAIMode", label: "翻译输入")
        try chooseSendingLanguage(.source, code: originalLanguages.source.code, name: originalLanguages.source.name)
        try chooseSendingLanguage(.target, code: originalLanguages.target.code, name: originalLanguages.target.name)
        XCTAssertEqual(app.buttons["draft.languages"].label, initialDirection)
        assertText("japan", id: "draft.source")
        for _ in 0..<5 { try tapKey("draft.backspace") }
        XCTAssertFalse(app.staticTexts["draft.source"].exists)

        try setEnglish(false)
        try typeKeys("nihao")
        assertText("nihao", id: "draft.composition")
        let candidate = app.buttons["draft.candidate.0"]
        XCTAssertTrue(candidate.waitForExistence(timeout: 4)); XCTAssertEqual(candidate.label, "你好"); candidate.tap()
        assertText("你好", id: "draft.source")
        try assertFrames(frames, state: "Chinese-nihao-selected")
        assertHostUnchanged(host)
        attach("v083-actual-simulator-Chinese-candidate-after-English-NOT_MODEL")
        for _ in 0..<2 { try tapKey("draft.backspace") }
        XCTAssertFalse(app.staticTexts["draft.source"].exists)
        assertHostUnchanged(host)
        print("V083_REAL_SIM_EXTENSION_ROUTING_PUBLIC normalDefaultAI=PASS hostEnglishJapan=PASS hostTranslationControlsHidden=PASS aiEnglishJapan=PASS nihaoCandidate=PASS independentSourceTarget=PASS receiveTargetUnchanged=PASS originalHostPreserved=PASS sendingDraftPreservedDuringLanguageChoice=PASS frameDeltaTolerancePt=0.01 recentAutomaticPaste=false prematurePastePermissionDialogs=\(prematurePastePermissionDialogs) modelRequests=0 NOT_PHONE NOT_INSTAGRAM NOT_TRANSLATION")
    }

    func testNewSessionDefaultsAIAndRecentReturnsAfterRealHostFocusInterruption() throws {
        defer { cleanUpPublicFixture() }
        let host = try preparePublicKeyboard()
        XCTAssertTrue(app.buttons["draft.hostMode"].exists)
        let frames = try actualVisibleFrames()
        try chooseMode(menuID: "draft.chooseHostMode", label: "直接输入")
        try visitPublicSecurePageAndReturn(to: host)
        XCTAssertTrue(app.buttons["draft.hostMode"].waitForExistence(timeout: 5),
                      "A new independent keyboard activation must default to AI, not persist host-editing mode.")
        try assertFrames(frames, state: "new-ordinary-session-AI")

        writePublicClipboard(firstMessage)
        try chooseMode(menuID: "draft.chooseRecentMode", label: "粘贴翻译")
        try assertNoPastePermissionBeforeUserAction(stage: "explicit-mode-selection")
        XCTAssertFalse(app.staticTexts["recent.original"].exists)
        try tapRealSystemPaste()
        assertOriginal(firstMessage); assertHostUnchanged(host)
        let toolbarBefore = app.buttons["draft.languages"].frame
        // The public test page's existing navigation actually removes the host
        // view/keyboard, then returns. No fake lifecycle notification or document
        // identifier is injected. This is not a third-party chat copy gesture.
        try visitPublicSecurePageAndReturn(to: host) { self.writePublicClipboard(self.secondMessage) }
        try assertNoPastePermissionBeforeUserAction(stage: "resumed-recent-copy")
        XCTAssertTrue(app.buttons["draft.recentMode"].waitForExistence(timeout: 5),
                      "Return to the same real host must not require selecting recent mode again. A changed platform document identity must be reported as a limitation, not fabricated here.")
        let original = app.staticTexts["recent.original"]
        let automaticallyUpdated = original.exists && original.label == secondMessage
        XCTAssertFalse(automaticallyUpdated, "Reopening Recent must not read the newly copied text before a native paste tap.")
        // UIKit may reissue the document identity on real focus return. Do not
        // infer or inject it. Empty mode-only restore is valid; any retained
        // exact-scope source must stay clearly old and untranslatable.
        if original.exists {
            XCTAssertEqual(original.label, firstMessage, "Only this isolated test's public prior source may be visible before the new paste.")
            let status = app.staticTexts["recent.notice"]
            XCTAssertTrue(status.exists && (status.label.contains("上一条原文") || status.label.contains("尚未确认新复制内容")),
                          "A retained previous source must be visibly identified as old/unconfirmed.")
            XCTAssertFalse(app.buttons["draft.translate"].isEnabled,
                           "A retained unconfirmed source must not be translated as the new copy.")
        }
        let tapsBeforeResume = nativePasteTaps
        try tapRealSystemPaste()
        XCTAssertEqual(nativePasteTaps - tapsBeforeResume, 1)
        assertOriginal(secondMessage)
        XCTAssertFalse(app.staticTexts["recent.translation"].exists)
        assertHostUnchanged(host)
        let toolbarAfter = app.buttons["draft.languages"].frame
        XCTAssertEqual(toolbarAfter.minY, toolbarBefore.minY, accuracy: 0.01)
        XCTAssertEqual(toolbarAfter.height, toolbarBefore.height, accuracy: 0.01)
        attach("v083-actual-simulator-recent-after-real-refocus-NOT_MODEL-NOT_CHAT_COPY")

        let clear = app.buttons["recent.clear"]
        XCTAssertTrue(clear.isHittable); clear.tap()
        XCTAssertFalse(app.staticTexts["recent.original"].exists)
        try chooseMode(menuID: "draft.chooseAIMode", label: "翻译输入")
        try visitPublicSecurePageAndReturn(to: host)
        XCTAssertTrue(app.buttons["draft.hostMode"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["draft.recentMode"].exists)
        assertHostUnchanged(host)
        try assertFrames(frames, state: "recent-exited-new-session-AI")
        print("V083_REAL_SIM_EXTENSION_REFOCUS_PUBLIC ordinaryNewSessionAI=PASS recentModeRestoredWithoutReselection=PASS newPublicClipboardShown=PASS automaticUpdated=\(automaticallyUpdated) firstMessageModeSelectionTaps=2 firstPasteTaps=1 resumedModeSelectionTaps=0 resumedPasteTaps=1 totalNativePasteTaps=\(nativePasteTaps) nativePastePermissionDialogs=\(nativePastePermissionDialogs) prematurePastePermissionDialogs=\(prematurePastePermissionDialogs) oldPayloadNotPresentedAsNew=PASS clearedRecentThenDefaultAI=PASS hostUnchanged=PASS modelRequests=0 NOT_PHONE NOT_CHAT_COPY_GESTURE NOT_TRANSLATION")
    }

    private func preparePublicKeyboard() throws -> XCUIElement {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        XCUIDevice.shared.orientation = .portrait
        #else
        throw XCTSkip("Simulator extension UI only. Do not install a physical UI Runner or manipulate the iPhone clipboard.")
        #endif
        app.launch(); dismissOnlyKnownUnsignedContainerWarning()
        initialFullAccess = try registerSimulatorKeyboardWithFullAccess()
        app.terminate(); app.launch(); dismissOnlyKnownUnsignedContainerWarning()
        let lab = app.buttons["send.keyboardLab"]
        XCTAssertTrue(lab.waitForExistence(timeout: 6))
        for _ in 0..<4 where !lab.isHittable { app.swipeUp() }
        XCTAssertTrue(lab.isHittable); lab.tap()
        let host = app.textViews["lab.input"]
        XCTAssertTrue(host.waitForExistence(timeout: 5)); assertHostUnchanged(host)
        host.tap(); try activateExistingAIKeyboard()
        guard !app.buttons["draft.ackClear"].exists, !app.buttons["draft.hostAckInserted"].exists,
              !app.buttons["draft.conflictKeep"].exists else {
            throw XCTSkip("Preserve any existing recovery or insertion fence; this case needs an isolated Simulator.")
        }
        // A prior interrupted run in this isolated Simulator can leave only
        // this exact public fixture. Remove it through real keys, never a store
        // reset or direct draft injection. Unknown drafts still skip below.
        let source = app.staticTexts["draft.source"]
        if source.exists, source.label == "japan", !app.staticTexts["draft.composition"].exists {
            for _ in 0..<5 { try tapKey("draft.backspace") }
            XCTAssertFalse(app.staticTexts["draft.source"].exists)
            assertHostUnchanged(host)
            print("V083_ISOLATED_SIM_PUBLIC_FIXTURE_CLEANUP exact=japan realBackspaceTaps=5 hostUnchanged=true")
        }
        guard !app.staticTexts["draft.source"].exists, !app.staticTexts["draft.composition"].exists else {
            throw XCTSkip("Preserve an existing AI draft/composition; do not prepare by clearing user data.")
        }
        if app.buttons["draft.closeLanguages"].exists { app.buttons["draft.closeLanguages"].tap() }
        return host
    }

    private func visitPublicSecurePageAndReturn(to host: XCUIElement, whileAway: () -> Void = {}) throws {
        let entry = app.buttons["lab.secureEntry"]
        guard entry.exists && entry.isHittable else {
            throw XCTSkip("The existing public host's navigation could not be reached with the real keyboard open; focus interruption NOT_TESTED, no synthetic resign or document ID used.")
        }
        entry.tap()
        let navigation = app.navigationBars["安全输入测试"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 5))
        let keyboard = element("draft.keyboardRoot")
        XCTAssertTrue(!keyboard.exists || !keyboard.isHittable, "The real extension must be hidden before the copy fixture changes.")
        whileAway()
        let back = navigation.buttons.firstMatch
        XCTAssertTrue(back.exists && back.isHittable); back.tap()
        // A refocus must not inspect the general pasteboard or show permission.
        try assertNoPastePermissionBeforeUserAction(stage: "resumed-after-navigation")
        XCTAssertTrue(host.waitForExistence(timeout: 5)); host.tap()
        try assertNoPastePermissionBeforeUserAction(stage: "resumed-after-focus")
        try activateExistingAIKeyboard()
        assertHostUnchanged(host)
    }

    private func setEnglish(_ enabled: Bool) throws {
        let mode = app.buttons["draft.mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 4))
        if (mode.label == "EN") != enabled { mode.tap() }
        XCTAssertEqual(mode.label, enabled ? "EN" : "中")
    }
    private func typeKeys(_ text: String) throws {
        for c in text { try tapKey("draft.key.\(c)") }
    }
    private func tapKey(_ id: String) throws {
        let key = app.buttons[id]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"), object: key)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 4), .completed, "Actual key must be hittable before tapping: \(id)")
        key.tap()
    }

    private enum LanguageField: String { case source = "原文语言", target = "目标语言" }
    private func chooseSendingLanguage(_ field: LanguageField, code: String, name: String) throws {
        let languages = app.buttons["draft.languages"]
        XCTAssertTrue(languages.isHittable); languages.tap()
        let selector = app.segmentedControls["draft.languageField"]
        XCTAssertTrue(selector.waitForExistence(timeout: 4))
        let choice = selector.buttons[field.rawValue]
        XCTAssertTrue(choice.exists && choice.isHittable); choice.tap()
        let ids = field == .source ? ["draft.language.原文语言.\(code)"] :
            ["draft.language.常用收藏.\(code)", "draft.language.最近使用.\(code)", "draft.language.目标语言.\(code)"]
        let region = element("draft.keyGrid")
        for _ in 0..<3 {
            if ids.contains(where: { app.buttons[$0].exists && app.buttons[$0].isHittable }) { break }
            guard region.exists && region.isHittable else { break }; region.swipeDown()
        }
        for _ in 0..<7 {
            if let target = ids.map({ app.buttons[$0] }).first(where: { $0.exists && $0.isHittable }) {
                target.tap()
                let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", name), object: languages)
                XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed)
                XCTAssertFalse(app.buttons["draft.closeLanguages"].exists, "A successful choice must close the existing overlay.")
                return
            }
            guard region.exists && region.isHittable else { break }; region.swipeUp()
        }
        XCTFail("Actual keyboard language choice unavailable: \(field.rawValue) \(name)")
        throw FixtureSetupFailure.languageUnavailable
    }

    private func supportedSendingLanguages(from label: String) throws -> (source: (code: String, name: String), target: (code: String, name: String)) {
        let parts = label.components(separatedBy: "到")
        guard parts.count == 2 else { throw XCTSkip("Current source/target label is not safely parseable for restoring test-only settings.") }
        let sourceName = parts[0], targetName = parts[1].components(separatedBy: "，")[0]
        let codes = ["自动识别":"auto", "自动检测":"auto", "中文":"zh-Hans", "泰语":"th", "英语":"en", "日语":"ja", "韩语":"ko", "越南语":"vi", "印尼语":"id", "法语":"fr", "德语":"de", "西班牙语":"es", "意大利语":"it", "葡萄牙语":"pt"]
        guard let source = codes[sourceName], let target = codes[targetName] else {
            throw XCTSkip("Preserve a non-first-release language selection instead of replacing settings this test cannot restore.")
        }
        return ((source, sourceName), (target, targetName))
    }

    private struct ActualGeometry {
        let frames: [String: CGRect]
        let reportedHittability: [String: Bool]
    }
    private func actualVisibleFrames(state: String = "baseline") throws -> ActualGeometry {
        let translationIDs = ["draft.languages", "draft.tone", "draft.translate"]
        let isHost = app.buttons["draft.aiMode"].exists
        if isHost {
            for id in translationIDs { XCTAssertFalse(app.buttons[id].exists, "Direct editing must hide translation controls: \(id)") }
        }
        let ids = (isHost ? [] : translationIDs) + ["draft.toolbarRegion", "draft.key.q", "draft.key.a", "draft.key.z", "draft.backspace", "draft.mode", "draft.symbols", "draft.comma", "draft.space", "draft.period", "draft.return"]
        var result: [String: CGRect] = [:]
        var reportedHittability: [String: Bool] = [:]
        for id in ids {
            let e = id == "draft.toolbarRegion" ? element(id) : app.buttons[id]
            if !e.exists { XCTAssertTrue(e.waitForExistence(timeout: 3), "Missing actual frame element: \(id)") }
            let frame = e.frame
            guard frame.width > 0 && frame.height > 0 else {
                throw XCTSkip("Actual extension geometry unavailable; do not fill missing AX with zero coordinates.")
            }
            result[id] = frame
            // AX hittability can lag after the language overlay disappears.
            // Record it separately; a nonzero frame proves geometry, not touch.
            reportedHittability[id] = e.isHittable
        }
        let mode = ["draft.recentMode", "draft.hostMode", "draft.aiMode"].map { app.buttons[$0] }.first { $0.exists }
        let actualMode = try XCTUnwrap(mode, "The existing mode switcher must remain visible in every mode.")
        let modeFrame = actualMode.frame
        guard modeFrame.width > 0 && modeFrame.height > 0 else {
            throw XCTSkip("Actual mode-switcher frame unavailable; do not fill missing AX coordinates with zero.")
        }
        result["draft.workspaceMode"] = modeFrame
        reportedHittability["draft.workspaceMode"] = actualMode.isHittable
        let report = result.mapValues { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] }
        let data = try JSONSerialization.data(withJSONObject: ["scope": "Actual Simulator Extension AX geometry only; NOT_KEY_HIT_PROOF NOT_PHONE NOT_MODEL", "state": state, "frames": report, "reportedHittability": reportedHittability], options: [.sortedKeys])
        print("V083_REAL_EXTENSION_FRAME_PUBLIC \(String(decoding: data, as: UTF8.self))")
        return .init(frames: result, reportedHittability: reportedHittability)
    }
    private func assertFrames(_ baseline: ActualGeometry, state: String) throws {
        let current = try actualVisibleFrames(state: state)
        // Host deliberately removes translation controls from accessibility.
        // Compare every currently visible key, fixed toolbar and mode switcher,
        // rather than fabricating coordinates for hidden controls.
        for (id, new) in current.frames {
            let old = try XCTUnwrap(baseline.frames[id])
            XCTAssertEqual(new.minY, old.minY, accuracy: 0.01, "Unexpected key/toolbar Y shift in \(state): \(id)")
            XCTAssertEqual(new.width, old.width, accuracy: 0.01, "Key/control frame width changed in \(state): \(id)")
            XCTAssertEqual(new.height, old.height, accuracy: 0.01, "Key/control frame height changed in \(state): \(id)")
        }
    }

    private func writePublicClipboard(_ value: String) {
        #if targetEnvironment(simulator)
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: value]],
                                     options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
        wrotePublicClipboardFixture = true
        #endif
    }

    private func tapRealSystemPaste() throws {
        let paste = element("recent.paste")
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "The actual extension must expose the real Apple UIPasteControl.")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: paste)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed,
                       "A public text fixture must enable the visible system paste control. No fallback pasteboard read is allowed.")
        paste.tap()
        nativePasteTaps += 1
        try handleExactPastePermissionIfPresent(stage: "native-manual-paste")
    }

    private func assertNoPastePermissionBeforeUserAction(stage: String) throws {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert: XCUIElement
        if springboard.alerts.firstMatch.waitForExistence(timeout: 1) { alert = springboard.alerts.firstMatch }
        else if app.alerts.firstMatch.exists { alert = app.alerts.firstMatch }
        else { return }
        let text = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        if (text.contains("AI Chat Translator") || text.contains("AI Translate")) &&
            (text.localizedCaseInsensitiveContains("paste") || text.contains("粘贴")) {
            prematurePastePermissionDialogs += 1
        }
        attach("v084-unexpected-alert-before-native-paste-LEFT_VISIBLE-" + stage)
        XCTFail("Mode selection/refocus must not trigger a paste permission request; no alert was dismissed. Stage: \(stage)")
        throw FixtureSetupFailure.unexpectedPasteAlert
    }

    /// The test may authorize only the exact Apple paste alert for this own App
    /// and public fixture in a Simulator. Unknown permissions stay visible and fail.
    private func handleExactPastePermissionIfPresent(stage: String) throws {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert: XCUIElement
        // Any permission after a real system-control tap is counted separately.
        if springboard.alerts.firstMatch.waitForExistence(timeout: 2) { alert = springboard.alerts.firstMatch }
        else if app.alerts.firstMatch.exists { alert = app.alerts.firstMatch }
        else { return }
        let text = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        let ownApp = text.contains("AI Chat Translator") || text.contains("AI Translate")
        let pastePrompt = text.localizedCaseInsensitiveContains("paste") || text.contains("粘贴")
        let pairs = [("允许粘贴", "不允许粘贴"), ("Allow Paste", "Don't Allow Paste"), ("Allow Paste", "Don’t Allow Paste")]
        guard wrotePublicClipboardFixture && ownApp && pastePrompt && alert.buttons.count == 2,
              let allowedPair = pairs.first(where: { alert.buttons[$0.0].exists && alert.buttons[$0.1].exists }) else {
            attach("v083-unrecognized-paste-permission-LEFT_VISIBLE")
            XCTFail("An unknown alert interrupted paste; no broad Allow/OK handler may dismiss it.")
            throw FixtureSetupFailure.unexpectedPasteAlert
        }
        nativePastePermissionDialogs += 1
        attach("v083-exact-system-paste-permission-" + stage + "-SIMULATOR")
        print("V083_SIMULATOR_PASTE_PERMISSION_PUBLIC stage=\(stage) ownAppMatched=true exactPasteButtons=true decision=allowPublicFixtureOnly")
        alert.buttons[allowedPair.0].tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: alert)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
    }

    private func chooseReceiveTarget(code: String, name: String) throws {
        let languages = app.buttons["draft.languages"]
        XCTAssertTrue(languages.waitForExistence(timeout: 4) && languages.isHittable); languages.tap()
        let ids = ["draft.language.常用收藏.\(code)", "draft.language.目标语言.\(code)"]
        for _ in 0..<6 {
            if let choice = ids.map({ app.buttons[$0] }).first(where: { $0.exists && $0.isHittable }) {
                choice.tap()
                let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", name), object: languages)
                XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed,
                               "The actual receiving language must be changed and saved, not merely a tapped row.")
                XCTAssertTrue(element("recent.paste").exists, "Language selection must return to the receiving panel.")
                return
            }
            let region = element("draft.keyGrid")
            guard region.exists && region.isHittable else { break }
            region.swipeUp()
        }
        XCTFail("The receiving target \(name) was not reachable in the existing keyboard language panel.")
        throw FixtureSetupFailure.languageUnavailable
    }

    private func chooseMode(menuID: String, label: String) throws {
        let ids = ["draft.recentMode", "draft.hostMode", "draft.aiMode"]
        guard let mode = ids.map({ app.buttons[$0] }).first(where: { $0.exists && $0.isHittable }) else {
            XCTFail("An already loaded real extension lost its mode control."); throw FixtureSetupFailure.modeUnavailable
        }
        mode.tap()
        let named = app.buttons[menuID]
        let choice = named.waitForExistence(timeout: 3) ? named : app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 4) && choice.isHittable, "Existing mode menu must contain \(label)")
        choice.tap()
    }

    private func activateExistingAIKeyboard() throws {
        if ["draft.hostMode", "draft.aiMode", "draft.recentMode"].contains(where: { app.buttons[$0].exists }) { return }
        let globe = ["keyboard.globe", "下一个键盘", "Next keyboard"].map { app.buttons[$0] }.first { $0.exists && $0.isHittable }
        guard let globe else { throw XCTSkip("The real system keyboard switcher was unavailable; extension activation was NOT_TESTED.") }
        globe.press(forDuration: 1)
        let ai = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "AI Translate")).firstMatch
        guard ai.waitForExistence(timeout: 5), ai.isHittable else {
            throw XCTSkip("Registered AI Translate could not be selected in the real system picker. No substitute keyboard was used.")
        }
        ai.tap()
        let actualMode = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["draft.hostMode", "draft.aiMode", "draft.recentMode"])).firstMatch
        XCTAssertTrue(actualMode.waitForExistence(timeout: 10), "The installed Keyboard Extension did not load.")
    }

    private func registerSimulatorKeyboardWithFullAccess() throws -> Bool {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences"); settings.launch()
        try navigateToKeyboardList(in: settings)
        if !settings.cells["com.sanj.transkey.keyboard"].exists {
            try tapSettingsCell(["添加新键盘…", "添加新键盘", "Add New Keyboard…", "Add New Keyboard..."], in: settings)
            try tapSettingsCell(["译键", "TransKey", "AI翻译键盘", "AI Translator", "AI Chat Translator", "AI Translate"], in: settings)
        }
        try openAIKeyboardSettings(in: settings)
        let access = fullAccessSwitch(in: settings)
        XCTAssertTrue(access.waitForExistence(timeout: 4))
        let before = access.value as? String == "1"
        if !before { try applyAccess(true, switch: access, in: settings) }
        return before
    }

    private func setSimulatorFullAccess(_ enabled: Bool) throws {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences"); settings.launch()
        try navigateToKeyboardList(in: settings); try openAIKeyboardSettings(in: settings)
        let access = fullAccessSwitch(in: settings)
        guard access.waitForExistence(timeout: 4) else { throw FixtureSetupFailure.settingsUnavailable }
        if (access.value as? String == "1") != enabled { try applyAccess(enabled, switch: access, in: settings) }
    }

    private func navigateToKeyboardList(in settings: XCUIApplication) throws {
        for _ in 0..<6 {
            if settingsCell(["通用", "General"], in: settings) != nil { break }
            let back = settings.navigationBars.buttons.firstMatch
            guard back.exists && back.isHittable else { break }; back.tap()
        }
        try tapSettingsCell(["通用", "General"], in: settings)
        try tapSettingsCell(["键盘", "Keyboard"], in: settings)
        try tapSettingsCell(["KEYBOARDS", "Keyboards", "键盘"], in: settings)
    }

    private func openAIKeyboardSettings(in settings: XCUIApplication) throws {
        let installed = settings.cells["com.sanj.transkey.keyboard"]
        if installed.exists && installed.isHittable { installed.tap() }
        else { try tapSettingsCell(["AI翻译键盘 — 译键", "AI Translator — TransKey", "AI翻译键盘", "AI Translator", "译键", "TransKey", "AI Translate", "AI Chat Translator"], in: settings) }
    }

    private func fullAccessSwitch(in settings: XCUIApplication) -> XCUIElement {
        settings.switches.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "完全访问", "Full Access")).firstMatch
    }

    private func applyAccess(_ enabled: Bool, switch access: XCUIElement, in settings: XCUIApplication) throws {
        guard access.exists && access.isHittable else { throw FixtureSetupFailure.settingsUnavailable }
        access.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        if enabled {
            let allowed = settings.alerts.buttons["允许"]
            if allowed.waitForExistence(timeout: 2) { allowed.tap() }
            else if settings.alerts.buttons["Allow"].exists { settings.alerts.buttons["Allow"].tap() }
        }
        XCTAssertEqual(access.value as? String, enabled ? "1" : "0")
    }

    private func settingsCell(_ labels: [String], in settings: XCUIApplication) -> XCUIElement? {
        for label in labels {
            let exact = settings.cells.matching(NSPredicate(format: "label == %@ OR identifier == %@ OR label BEGINSWITH %@", label, label, label + "、")).firstMatch
            let child = settings.cells.containing(.staticText, identifier: label).firstMatch
            for item in [exact, child] where item.exists {
                let f = item.frame
                if f.width > 0 && f.height > 0 && f.minX >= 0 && settings.frame.contains(CGPoint(x: f.midX, y: f.midY)) { return item }
            }
        }
        return nil
    }

    private func tapSettingsCell(_ labels: [String], in settings: XCUIApplication) throws {
        for _ in 0..<7 {
            if let item = settingsCell(labels, in: settings) { item.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap(); return }
            settings.swipeUp()
        }
        throw XCTSkip("Actual Simulator Settings did not expose the expected keyboard entry: \(labels.joined(separator: "/")); extension paste NOT_TESTED.")
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func assertOriginal(_ value: String) { assertText(value, id: "recent.original") }
    private func assertText(_ value: String, id: String) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", value), object: app.staticTexts[id])
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 6), .completed)
    }
    private func assertHostUnchanged(_ host: XCUIElement) {
        XCTAssertEqual(host.value as? String, originalHost, "Native paste must reach only the receiver inside the keyboard, never this host UITextView.")
    }
    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
    private func dismissOnlyKnownUnsignedContainerWarning() {
        let alert = app.alerts.firstMatch
        guard alert.waitForExistence(timeout: 2) else { return }
        let message = "共享容器不可用。请检查 App Group 签名；键盘需允许完全访问。"
        for _ in 0..<2 {
            guard alert.exists else { return }
            guard alert.staticTexts["操作提示"].exists, alert.staticTexts[message].exists,
                  alert.buttons["知道了"].exists, alert.buttons.count == 1 else {
                XCTFail("Unexpected alert; do not dismiss system permissions, account failures or unknown dialogs."); return
            }
            alert.buttons["知道了"].tap()
        }
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }
    private enum FixtureSetupFailure: Error { case settingsUnavailable, unexpectedPasteAlert, languageUnavailable, modeUnavailable }
}
