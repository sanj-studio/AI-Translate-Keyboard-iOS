import XCTest

@MainActor final class TranslatorUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    func testTwoTabsAndSafeEmptySend() {
        let app = XCUIApplication(); app.launch()
        XCTAssertTrue(app.navigationBars["发送翻译"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["send.translate"].isEnabled)
        XCTAssertFalse(app.tabBars.buttons["接收翻译"].exists)
        app.tabBars.buttons["设置中心"].tap()
        XCTAssertTrue(app.navigationBars["设置中心"].exists)
        XCTAssertTrue(app.staticTexts["Gemini"].exists)
        XCTAssertFalse(app.buttons["settings.aiProvider"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "settings"; shot.lifetime = .keepAlways; add(shot)
    }
    func testCleanCheckoutLaunchesWithoutCloudCredentials() {
        let app = XCUIApplication()
        app.launch()
        let settings = app.tabBars.buttons["设置中心"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["send.translate"].isEnabled)
        settings.tap()
        XCTAssertTrue(app.navigationBars["设置中心"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["settings.aiProvider"].firstMatch.exists)
    }
    func testRealUIKitInputAndLongText() {
        let app = XCUIApplication(); app.launch()
        app.buttons["send.keyboardLab"].tap()
        let input = app.textViews["lab.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap()
        let original = input.value as? String ?? ""
        let englishLabels = ["English (UK)", "English (US)", "英语（英国）", "英语（美国）"]
        func assertInsertion(_ fragment: String, after: String, before: String) {
            XCTAssertTrue(after.contains(fragment), "The public fragment must actually be inserted.")
            XCTAssertEqual(after.count, before.count + fragment.count)
            XCTAssertEqual(after.replacingOccurrences(of: fragment, with: ""), before)
        }
        #if targetEnvironment(simulator)
        // Keep the original generic simulator contract; no Sogou/Pinyin/AI registration required.
        if app.buttons["keyboard.globe"].exists {
            app.buttons["keyboard.globe"].press(forDuration: 1)
            let english = app.descendants(matching: .any).matching(NSPredicate(
                format: "label BEGINSWITH %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
                englishLabels[0], englishLabels[1], englishLabels[2], englishLabels[3])).firstMatch
            XCTAssertTrue(english.waitForExistence(timeout: 5)); english.tap()
        }
        input.typeText(" Hello")
        assertInsertion(" Hello", after: input.value as? String ?? "", before: original)
        #else
        XCTAssertEqual(original, "今天晚上一起吃饭吗？")
        func openExistingList() -> Bool {
            let globe = app.buttons["keyboard.globe"].exists ? app.buttons["keyboard.globe"] :
                (app.buttons["下一个键盘"].exists ? app.buttons["下一个键盘"] : app.buttons["Next keyboard"])
            guard globe.waitForExistence(timeout: 3) else { return false }
            globe.press(forDuration: 1)
            return true
        }
        if openExistingList() {
            let english = englishLabels.lazy.map { app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", $0)).firstMatch }
                .first { $0.exists }
            let pinyin = app.cells["简体拼音"]
            let sogou = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "搜狗输入法")).firstMatch
            print("V05_EXISTING_KEYBOARD_PICKER", ["appleUK":app.cells["English (UK)"].exists, "pinyin":pinyin.exists, "sogou":sogou.exists])
            let picker = XCTAttachment(screenshot: app.screenshot()); picker.name = "v05-existing-keyboard-picker-no-settings-changed"; picker.lifetime = .keepAlways; add(picker)
            var currentDraft = original
            if let english {
                english.tap()
                XCTAssertTrue((input.value as? String) == currentDraft)
                input.typeText(" Hello")
                let afterEnglish = input.value as? String ?? ""
                assertInsertion(" Hello", after: afterEnglish, before: currentDraft)
                currentDraft = afterEnglish
                print("V05_APPLE_ENGLISH_INPUT_PRESERVED true")
                XCTAssertTrue(openExistingList())
                XCTAssertTrue(english.isSelected, "Apple English must be the active mode, not only an installed option.")
            } else {
                print("V05_APPLE_ENGLISH NOT_TESTED: no existing UK/US or localized option; settings unchanged")
            }
            if pinyin.exists {
                pinyin.tap()
                XCTAssertTrue((input.value as? String) == currentDraft)
                print("V05_APPLE_PINYIN_SWITCH_PRESERVED true; Chinese composition not tested")
                XCTAssertTrue(openExistingList())
                XCTAssertTrue(pinyin.isSelected, "Apple Pinyin must be the active mode.")
            } else {
                print("V05_APPLE_PINYIN NOT_TESTED: not in the existing picker; settings unchanged")
            }
            if sogou.exists {
                sogou.tap()
                XCTAssertTrue((input.value as? String) == currentDraft)
                input.typeText(" 123")
                let afterSogou = input.value as? String ?? ""
                assertInsertion(" 123", after: afterSogou, before: currentDraft)
                currentDraft = afterSogou
                print("V05_SOGOU_PUBLIC_DIGITS_PRESERVED true; Chinese composition not tested")
                XCTAssertTrue(openExistingList())
                XCTAssertTrue(sogou.isSelected, "Sogou must be the active mode, not a system-keyboard fallback.")
            } else {
                print("V05_SOGOU NOT_TESTED: not in the existing picker; settings unchanged")
            }
            let ai = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "AI Translate")).firstMatch
            if ai.exists {
                ai.tap()
                XCTAssertTrue(app.buttons["draft.key.q"].waitForExistence(timeout: 8))
                XCTAssertTrue((input.value as? String) == currentDraft)
                print("V05_RETURN_TO_AI_PRESERVED true; no Capture/Apply/Send")
            } else {
                print("V05_RETURN_TO_AI NOT_TESTED: not in the existing picker; settings unchanged")
                input.tap() // Dismiss the picker without adding/registering a keyboard.
            }
        } else {
            print("V05_KEYBOARD_MODES NOT_TESTED: no existing switcher; generic public input only")
            input.typeText(" Hello")
            assertInsertion(" Hello", after: input.value as? String ?? "", before: original)
        }
        #endif
        app.buttons["lab.longText"].tap()
        XCTAssertGreaterThan((input.value as? String)?.count ?? 0, 900)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "long-text-input"; shot.lifetime = .keepAlways; add(shot)
    }
    func testSecureFieldUsesSystemKeyboard() {
        let app = XCUIApplication(); app.launch()
        app.buttons["send.keyboardLab"].tap()
        app.buttons["lab.secureEntry"].tap()
        let secure = app.secureTextFields["lab.secure"]
        XCTAssertTrue(secure.waitForExistence(timeout: 5)); secure.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["keyboard.capture"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "secure-system-keyboard"; shot.lifetime = .keepAlways; add(shot)
    }
    func testNativeOAuthLoopbackTransport() {
        let app = XCUIApplication(); app.launch()
        app.tabBars.buttons["设置中心"].tap()
        app.swipeUp()
        app.buttons["settings.oauthProbe"].tap()
        app.buttons["oauth.probe.start"].tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["继续", "Continue"] {
            let button = springboard.alerts.buttons[label]
            if button.waitForExistence(timeout: 2) { button.tap(); break }
        }
        let link = app.webViews.links["完成本地回调测试"]
        XCTAssertTrue(link.waitForExistence(timeout: 10), app.debugDescription)
        link.tap()
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "PASS："), object: app.staticTexts["oauth.probe.status"])
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 8), .completed, app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "native-oauth-transport-only"; shot.lifetime = .keepAlways; add(shot)
    }
    /// Physical-device pending-request safety only; never generates or injects a translation.
    /// V0.4 changed capture behavior: an unselected long draft must remain local even
    /// when the user has enabled direct ChatGPT access. No translation fixture is injected.
    /// V0.7 defaults to independent input; legacy proxy tests explicitly exercise the retained mode.
}
