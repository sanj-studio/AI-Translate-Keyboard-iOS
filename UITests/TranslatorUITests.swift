import XCTest

@MainActor final class TranslatorUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        XCUIDevice.shared.orientation = .portrait
        #endif
    }

    func testThreeTabMainAppRemovesLegacyTestTabs() {
        app.launch()
        dismissKnownContainerWarning()

        XCTAssertTrue(app.tabBars.buttons["界面设置"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.tabBars.buttons["键盘设置"].exists)
        XCTAssertTrue(app.tabBars.buttons["AI 设置"].exists)
        XCTAssertEqual(app.tabBars.buttons.count, 3)

        XCTAssertFalse(app.tabBars.buttons["发送翻译"].exists)
        XCTAssertFalse(app.tabBars.buttons["接收翻译"].exists)
        XCTAssertFalse(app.tabBars.buttons["设置中心"].exists)

        XCTAssertTrue(app.navigationBars["界面设置"].waitForExistence(timeout: 5))
        attach("tab1-interface-settings")

        app.tabBars.buttons["键盘设置"].tap()
        XCTAssertTrue(app.navigationBars["键盘设置"].waitForExistence(timeout: 5))
        attach("tab2-keyboard-settings")

        app.tabBars.buttons["AI 设置"].tap()
        XCTAssertTrue(app.navigationBars["AI 设置"].waitForExistence(timeout: 5))
        attach("tab3-ai-settings")
    }

    func testInterfaceTabLivePreviewReflectsButtonToggles() {
        app.launch()
        dismissKnownContainerWarning()
        XCTAssertTrue(app.navigationBars["界面设置"].waitForExistence(timeout: 10))

        let preview = element("interface.preview")
        XCTAssertTrue(preview.waitForExistence(timeout: 5))

        let pasteSwitch = visible("settings.showToolbarPasteButton")
        let emojiSwitch = visible("settings.showEmojiButton")
        let previewPaste = element("interface.preview.pasteButton")
        let previewEmoji = element("interface.preview.emojiButton")

        // Ensure both start ON for deterministic verification
        if !isSwitchOn(pasteSwitch) { tapSwitch(pasteSwitch) }
        if !isSwitchOn(emojiSwitch) { tapSwitch(emojiSwitch) }
        XCTAssertTrue(previewPaste.waitForExistence(timeout: 3))
        XCTAssertTrue(previewEmoji.waitForExistence(timeout: 3))

        // Toggle paste OFF -> preview paste icon disappears while emoji remains
        tapSwitch(pasteSwitch)
        XCTAssertTrue(waitForDisappearance(previewPaste, timeout: 3))
        XCTAssertTrue(previewEmoji.exists)

        // Toggle emoji OFF -> both preview buttons hidden
        tapSwitch(emojiSwitch)
        XCTAssertTrue(waitForDisappearance(previewEmoji, timeout: 3))
        XCTAssertFalse(previewPaste.exists)
        attach("tab1-preview-both-hidden")

        // Restore both ON -> both preview buttons reappear
        tapSwitch(pasteSwitch)
        tapSwitch(emojiSwitch)
        XCTAssertTrue(previewPaste.waitForExistence(timeout: 3))
        XCTAssertTrue(previewEmoji.waitForExistence(timeout: 3))
    }

    func testKeyboardSettingsTabLayoutLanguagesAndCacheWithoutDiagnostics() {
        app.launch()
        dismissKnownContainerWarning()

        app.tabBars.buttons["键盘设置"].tap()
        XCTAssertTrue(app.navigationBars["键盘设置"].waitForExistence(timeout: 5))

        XCTAssertTrue(visible("keyboard.status").exists)
        XCTAssertTrue(visible("keyboard.openSystemSettings").exists)
        let qwertyOption = visible("keyboard.inputLayout.qwerty26")
        let t9Option = visible("keyboard.inputLayout.t9NineKey")
        XCTAssertTrue(qwertyOption.exists)
        XCTAssertTrue(t9Option.exists)
        XCTAssertTrue(qwertyOption.label.contains("全键盘（26 键）"))
        XCTAssertTrue(t9Option.label.contains("九宫格（9 键）"))

        // Switch to T9 9-key layout and verify selection, then restore to 26-key.
        t9Option.tap()
        dismissKnownContainerWarning()
        XCTAssertTrue(t9Option.isSelected)
        attach("tab2-keyboard-settings-t9-selected")
        qwertyOption.tap()
        dismissKnownContainerWarning()
        XCTAssertTrue(qwertyOption.isSelected)

        XCTAssertTrue(visible("settings.sourceLanguage").exists)
        XCTAssertTrue(visible("settings.targetLanguage").exists)
        XCTAssertTrue(visible("settings.receiveSourceLanguage").exists)
        XCTAssertTrue(visible("settings.receiveTargetLanguage").exists)
        XCTAssertTrue(visible("settings.clearPinyinLearning").exists)
        XCTAssertTrue(visible("keyboard.phraseCacheCount").exists)
        XCTAssertTrue(visible("keyboard.clearPhraseCache").exists)

        // Diagnostics & Troubleshooting lives in AI Settings, not Keyboard Settings
        XCTAssertFalse(element("keyboard.diagnostics").exists)
        XCTAssertFalse(element("ai.diagnostics").exists)
        XCTAssertFalse(app.staticTexts["诊断与排障"].exists)
    }

    func testAISettingsTabGeminiGuideEngineSwitchingDiagnosticsAndPrivacyLinks() {
        app.launch()
        dismissKnownContainerWarning()

        app.tabBars.buttons["AI 设置"].tap()
        XCTAssertTrue(app.navigationBars["AI 设置"].waitForExistence(timeout: 5))

        // Collapsible 3-step Gemini guide card at top
        let guide = visible("ai.geminiGuide")
        let studioLink = element("ai.geminiGuide.openStudio")
        XCTAssertFalse(studioLink.exists, "Gemini guide card starts collapsed by default.")
        guide.tap()
        XCTAssertTrue(studioLink.waitForExistence(timeout: 4), "Expanding guide card reveals direct AI Studio link.")
        attach("tab3-gemini-guide-expanded")
        guide.tap()
        XCTAssertTrue(waitForDisappearance(studioLink, timeout: 4), "Tapping again collapses the guide card.")

        // Engine picker switches cleanly across Apple Local, Gemini AI, and OpenAI
        let providerPicker = visible("settings.aiProvider")
        providerPicker.tap()
        let geminiOption = app.buttons["Gemini AI"]
        XCTAssertTrue(geminiOption.waitForExistence(timeout: 4))
        geminiOption.tap()
        dismissKnownContainerWarning()
        XCTAssertTrue(visible("settings.geminiKey").exists)
        XCTAssertTrue(visible("ai.testConnection").exists)

        visible("settings.aiProvider").tap()
        let openAIOption = app.buttons["OpenAI"]
        XCTAssertTrue(openAIOption.waitForExistence(timeout: 4))
        openAIOption.tap()
        dismissKnownContainerWarning()
        XCTAssertTrue(visible("settings.openAIKey").exists)
        XCTAssertTrue(visible("ai.testConnection").exists)

        visible("settings.aiProvider").tap()
        let appleOption = app.buttons["Apple 本地翻译"]
        XCTAssertTrue(appleOption.waitForExistence(timeout: 4))
        appleOption.tap()
        dismissKnownContainerWarning()
        XCTAssertTrue(visible("settings.localLanguages").exists)
        XCTAssertTrue(visible("ai.testConnection").exists)

        // Diagnostics & Troubleshooting section below Connection Verification and above Privacy & Data
        let diagnostics = visible("ai.diagnostics")
        XCTAssertTrue(diagnostics.exists)

        // Bottom Privacy & Data section with policy & support links
        XCTAssertTrue(visible("ai.privacyPolicy").exists)
        XCTAssertTrue(visible("ai.supportLink").exists)

        // Open Diagnostics & Troubleshooting from AI Settings
        let diagnosticsLink = visible("ai.diagnostics")
        diagnosticsLink.tap()
        XCTAssertTrue(app.navigationBars["脱敏诊断日志"].waitForExistence(timeout: 5))
        XCTAssertTrue(element("diagnostics.gemini").waitForExistence(timeout: 3))
        XCTAssertTrue(element("settings.openAIDiagnostics").exists)
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult private func visible(_ id: String) -> XCUIElement {
        let item = element(id)
        if item.waitForExistence(timeout: 2), item.isHittable { return item }
        for _ in 0..<8 {
            app.swipeUp()
            if item.exists, item.isHittable { return item }
        }
        for _ in 0..<8 {
            app.swipeDown()
            if item.exists, item.isHittable { return item }
        }
        XCTFail("Expected element not reachable: \(id)")
        return item
    }

    private func isSwitchOn(_ item: XCUIElement) -> Bool {
        if let value = item.value as? String {
            return value == "1" || value == "true"
        }
        return false
    }

    private func tapSwitch(_ item: XCUIElement) {
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        dismissKnownContainerWarning()
    }

    private func waitForDisappearance(_ item: XCUIElement, timeout: TimeInterval) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: item)
        return XCTWaiter.wait(for: [gone], timeout: timeout) == .completed
    }

    private func dismissKnownContainerWarning() {
        let alert = app.alerts.firstMatch
        guard alert.waitForExistence(timeout: 1) else { return }
        let message = "共享容器不可用。请检查 App Group 签名；键盘需允许完全访问。"
        for _ in 0..<2 {
            guard alert.exists else { return }
            guard alert.staticTexts["操作提示"].exists, alert.staticTexts[message].exists,
                  alert.buttons["知道了"].exists, alert.buttons.count == 1 else {
                return
            }
            alert.buttons["知道了"].tap()
            _ = waitForDisappearance(alert, timeout: 2)
        }
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
