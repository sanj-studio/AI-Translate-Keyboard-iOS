import XCTest

/// Main-App settings UI regression covering Tab 2 (键盘设置) and Tab 3 (AI 设置).
/// Never enters a real key, invokes a remote provider, or mutates system keyboard settings.
@MainActor final class V081OfficialAccountSettingsUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        XCUIDevice.shared.orientation = .portrait
        #endif
    }

    func testAISettingsOffersAppleLocalGeminiAndOpenAI() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator settings UI; no provider request.")
        #endif
        app.launch()
        dismissOnlyKnownContainerWarning()
        app.tabBars.buttons["AI 设置"].tap()
        XCTAssertTrue(app.navigationBars["AI 设置"].waitForExistence(timeout: 5))

        let selector = visible("settings.aiProvider")
        selector.tap()
        XCTAssertTrue(app.buttons["Apple 本地翻译"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Gemini AI"].exists)
        XCTAssertTrue(app.buttons["OpenAI"].exists)
        app.buttons["Gemini AI"].tap()
        dismissOnlyKnownContainerWarning()
        XCTAssertTrue(visible("settings.geminiKey").exists)

        visible("settings.aiProvider").tap()
        app.buttons["OpenAI"].tap()
        dismissOnlyKnownContainerWarning()
        XCTAssertTrue(visible("settings.openAIKey").exists)

        visible("settings.aiProvider").tap()
        app.buttons["Apple 本地翻译"].tap()
        dismissOnlyKnownContainerWarning()
        XCTAssertTrue(visible("settings.localLanguages").exists)
    }

    func testKeyboardSettingsMaintainsFixedChineseSourceAndIndependentReceivePreferences() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator settings UI only.")
        #endif
        app.launch()
        dismissOnlyKnownContainerWarning()
        app.tabBars.buttons["键盘设置"].tap()
        XCTAssertTrue(app.navigationBars["键盘设置"].waitForExistence(timeout: 5))

        let sendSource = visible("settings.sourceLanguage")
        XCTAssertTrue(sendSource.label.contains("中文") || sendSource.staticTexts["中文"].exists)
        XCTAssertFalse(app.buttons["settings.sourceLanguage"].exists, "Send source language is fixed to Chinese.")

        let receiveSource = visible("settings.receiveSourceLanguage")
        XCTAssertTrue(receiveSource.label.contains("自动识别") || receiveSource.staticTexts["自动识别"].exists)
        let receiveTarget = visible("settings.receiveTargetLanguage")
        XCTAssertTrue(receiveTarget.label.contains("中文") || receiveTarget.staticTexts["中文"].exists)

        // Switching sending target language preserves receive direction
        let initialTarget = try pickerValue("settings.targetLanguage")
        let nextTarget = initialTarget == "英语" ? "日语" : "英语"
        choose("settings.targetLanguage", option: nextTarget)
        XCTAssertEqual(try pickerValue("settings.targetLanguage"), nextTarget)
        choose("settings.targetLanguage", option: initialTarget)
        XCTAssertEqual(try pickerValue("settings.targetLanguage"), initialTarget)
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
        XCTFail("Required settings control is not reachable: \(id)")
        return item
    }

    private func pickerValue(_ id: String) throws -> String {
        let item = visible(id)
        if let value = item.value as? String, !value.isEmpty { return value }
        let labels = item.staticTexts.allElementsBoundByIndex.map(\.label)
            .filter { !["目标语言", "源语言", "原文语言", "译文语言"].contains($0) && !$0.isEmpty }
        guard labels.count == 1, let value = labels.first else {
            XCTFail("Picker must expose its actual selected value: \(id)")
            throw NSError(domain: "V081SettingsUI", code: 1)
        }
        return value
    }

    private func choose(_ id: String, option: String) {
        let picker = visible(id)
        picker.tap()
        let choice = app.buttons.matching(NSPredicate(format: "label == %@", option)).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 4), "The actual choice must be available: \(option)")
        choice.tap()
        dismissOnlyKnownContainerWarning()
    }

    private func dismissOnlyKnownContainerWarning() {
        let alert = app.alerts.firstMatch
        guard alert.waitForExistence(timeout: 1) else { return }
        let message = "共享容器不可用。请检查 App Group 签名；键盘需允许完全访问。"
        for _ in 0..<2 {
            guard alert.exists else { return }
            guard alert.staticTexts["操作提示"].exists, alert.staticTexts[message].exists,
                  alert.buttons["知道了"].exists, alert.buttons.count == 1 else {
                XCTFail("Unexpected alert; do not hide permissions, account errors or any other dialog.")
                return
            }
            alert.buttons["知道了"].tap()
            let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.alerts.firstMatch)
            if XCTWaiter.wait(for: [hidden], timeout: 3) == .completed { return }
        }
    }
}
