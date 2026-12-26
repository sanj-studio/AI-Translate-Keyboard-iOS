import XCTest
import UIKit
import UniformTypeIdentifiers

/// Actual installed Keyboard Extension UI in an isolated Simulator. The only
/// direct pasteboard operations are writes of these public fixtures/cleanup.
/// The harness has no pasteboard getter, provider fixture, proxy stand-in, model or chat send.
/// Historical V082 test identifier, current manual-only paste contract: choosing
/// Recent never reads; UIKit delivers text only after its visible paste tap.
@MainActor final class ClipboardKeyboardV082UITests: XCTestCase {
    private let app = XCUIApplication()
    private let originalHost = "今天晚上一起吃饭吗？"
    private let firstMessage = "สวัสดี"
    private let secondMessage = "พรุ่งนี้เจอกันตอนเก้าโมง"
    private var wrotePublicClipboardFixture = false
    private var nativePasteTaps = 0
    private var nativePastePermissionDialogs = 0
    private var prematurePastePermissionDialogs = 0

    func testRealKeyboardSystemPasteReplacesClearsAndLeavesHostAndSendingDraftUntouched() throws {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        XCUIDevice.shared.orientation = .portrait
        #else
        throw XCTSkip("Simulator real Keyboard Extension only. Never install a physical UI Runner or write the iPhone clipboard.")
        #endif
        app.launch(); dismissOnlyKnownUnsignedContainerWarning()
        let accessBefore = try registerSimulatorKeyboardWithFullAccess()
        defer {
            // Do not read/restore the previous clipboard, which could be private.
            // Only this Simulator's newly written public fixture is cleared.
            #if targetEnvironment(simulator)
            if wrotePublicClipboardFixture { UIPasteboard.general.setItems([], options: [.localOnly: true]) }
            #endif
            if !accessBefore { try? setSimulatorFullAccess(false) }
        }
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
            throw XCTSkip("Existing draft recovery/insertion fence must be preserved; this case cannot discard it to prepare a fixture.")
        }
        if app.buttons["draft.aiMode"].exists { try chooseMode(menuID: "draft.chooseAIMode", label: "翻译输入") }
        if app.buttons["draft.recentMode"].exists {
            guard !app.staticTexts["recent.original"].exists else {
                throw XCTSkip("Preserve an existing received original; do not clear an unknown message to prepare this fixture.")
            }
            try chooseMode(menuID: "draft.chooseAIMode", label: "翻译输入")
        }
        if app.buttons["draft.closeLanguages"].exists { app.buttons["draft.closeLanguages"].tap() }
        guard !app.staticTexts["draft.source"].exists, !app.staticTexts["draft.composition"].exists else {
            throw XCTSkip("Existing AI source/composition is present. Preserve it; use an isolated Simulator for this state-mutating regression.")
        }
        let originallyEnglish = app.buttons["draft.mode"].label == "EN"
        let sendDirectionBefore = app.buttons["draft.languages"].label

        // Seed before the mode choice. Entering Recent must not read this
        // fixture or ask permission; only the real system paste action may load it.
        writePublicClipboard(firstMessage)
        try chooseMode(menuID: "draft.chooseRecentMode", label: "粘贴翻译")
        try assertNoPastePermissionOnModeEntry()
        XCTAssertTrue(app.buttons["draft.recentMode"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["recent.original"].exists, "A mode choice must not load the clipboard or show an old original as the new message.")
        XCTAssertFalse(app.staticTexts["recent.translation"].exists)
        assertHostUnchanged(host)
        attach("v084-actual-simulator-extension-mode-before-native-paste-NOT_MODEL")
        try tapRealSystemPaste()
        assertOriginal(firstMessage)
        assertHostUnchanged(host)
        XCTAssertFalse(app.staticTexts["recent.translation"].exists)
        attach("v084-actual-simulator-extension-first-native-paste-NOT_MODEL")

        writePublicClipboard(secondMessage)
        try tapRealSystemPaste()
        assertOriginal(secondMessage)
        XCTAssertFalse(app.staticTexts[firstMessage].exists, "Repaste must replace, not append the previous message.")
        assertHostUnchanged(host)
        XCTAssertFalse(app.staticTexts["recent.translation"].exists)
        attach("v084-actual-simulator-extension-native-repaste-NOT_MODEL")

        try chooseReceiveTarget(code: "en", name: "英语")
        assertOriginal(secondMessage); assertHostUnchanged(host)
        XCTAssertFalse(app.staticTexts["recent.translation"].exists)
        try chooseReceiveTarget(code: "zh-Hans", name: "中文")
        assertOriginal(secondMessage); assertHostUnchanged(host)
        attach("v084-actual-simulator-extension-receive-target-Chinese-NOT_MODEL")

        let clear = app.buttons["recent.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 4) && clear.isHittable); clear.tap()
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.staticTexts["recent.original"])
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 5), .completed)
        XCTAssertFalse(app.staticTexts["recent.translation"].exists)
        assertHostUnchanged(host)

        try chooseMode(menuID: "draft.chooseAIMode", label: "翻译输入")
        XCTAssertTrue(app.buttons["draft.key.n"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["draft.languages"].label, sendDirectionBefore,
                       "Changing the receive target must preserve the independent sending direction.")
        if app.buttons["draft.symbols"].label == "ABC" { app.buttons["draft.symbols"].tap() }
        if app.buttons["draft.mode"].label == "EN" { app.buttons["draft.mode"].tap() }
        for letter in "nihao" {
            let key = app.buttons["draft.key.\(letter)"]
            XCTAssertTrue(key.waitForExistence(timeout: 3) && key.isHittable); key.tap()
        }
        XCTAssertEqual(app.staticTexts["draft.composition"].label, "nihao")
        let candidate = app.buttons["draft.candidate.0"]
        XCTAssertTrue(candidate.waitForExistence(timeout: 4)); XCTAssertEqual(candidate.label, "你好"); candidate.tap()
        assertText("你好", id: "draft.source")
        assertHostUnchanged(host)
        attach("v084-actual-simulator-extension-pinyin-after-recent-NOT_MODEL")
        // Remove only the two explicitly created public characters. No clear-
        // data path, pre-existing draft, host text or insertion fence is touched.
        app.buttons["draft.backspace"].tap(); app.buttons["draft.backspace"].tap()
        XCTAssertFalse(app.staticTexts["draft.source"].exists)
        if originallyEnglish { app.buttons["draft.mode"].tap() }
        assertHostUnchanged(host)
        XCTAssertEqual(nativePasteTaps, 2, "Each of the two public copied messages must require one native paste tap.")
        print("V084_REAL_SIM_EXTENSION_CLIPBOARD_PUBLIC legacyTestID=V082 explicitModeAutoPaste=false noOriginalBeforeNativeTap=PASS repasteReplaced=PASS receiveEnglishThenChinese=PASS sendDirectionUnchanged=PASS clear=PASS hostUnchanged=PASS pinyinAfterRecent=PASS firstModeChoiceTaps=2 firstNativePasteTaps=1 repasteTaps=1 nativePasteTaps=\(nativePasteTaps) prematurePastePermissionDialogs=\(prematurePastePermissionDialogs) nativePastePermissionDialogs=\(nativePastePermissionDialogs) testClipboardGetter=false modelRequests=0 NOT_PHONE NOT_TELEGRAM NOT_TRANSLATION")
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

    private func assertNoPastePermissionOnModeEntry() throws {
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
        XCTFail("Entering Recent must not trigger clipboard authorization. The unexpected alert was left visible.")
        throw FixtureSetupFailure.unexpectedPasteAlert
    }

    /// The test may authorize only the exact Apple paste alert for this own App
    /// and public fixture in a Simulator. Unknown permissions stay visible and fail.
    private func handleExactPastePermissionIfPresent(stage: String) throws {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert: XCUIElement
        // Permissions after an actual native paste tap are counted separately;
        // no pre-tap permission may be accepted by this helper.
        if springboard.alerts.firstMatch.waitForExistence(timeout: 2) { alert = springboard.alerts.firstMatch }
        else if app.alerts.firstMatch.exists { alert = app.alerts.firstMatch }
        else { return }
        let text = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        let ownApp = text.contains("AI Chat Translator") || text.contains("AI Translate")
        let pastePrompt = text.localizedCaseInsensitiveContains("paste") || text.contains("粘贴")
        let pairs = [("允许粘贴", "不允许粘贴"), ("Allow Paste", "Don't Allow Paste"), ("Allow Paste", "Don’t Allow Paste")]
        guard wrotePublicClipboardFixture && nativePasteTaps > 0 && ownApp && pastePrompt && alert.buttons.count == 2,
              let allowedPair = pairs.first(where: { alert.buttons[$0.0].exists && alert.buttons[$0.1].exists }) else {
            attach("v084-unrecognized-paste-permission-LEFT_VISIBLE")
            XCTFail("An unknown alert interrupted paste; no broad Allow/OK handler may dismiss it.")
            throw FixtureSetupFailure.unexpectedPasteAlert
        }
        nativePastePermissionDialogs += 1
        attach("v084-exact-system-paste-permission-" + stage + "-SIMULATOR")
        print("V084_SIMULATOR_PASTE_PERMISSION_PUBLIC stage=\(stage) ownAppMatched=true exactPasteButtons=true decision=allowPublicFixtureOnly")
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
            throw XCTSkip("Actual extension mode control is unavailable; no stand-in UI will be used.")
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
    private enum FixtureSetupFailure: Error { case settingsUnavailable, unexpectedPasteAlert, languageUnavailable }
}
