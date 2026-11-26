import XCTest

/// Real existing Simulator App UI only. Never enters a key, invokes a provider,
/// opens a draft, clears data, authorizes an account or controls the iPhone.
@MainActor final class V081OfficialAccountSettingsUITests: XCTestCase {
    private var knownContainerWarnings = 0
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        XCUIDevice.shared.orientation = .portrait
        #endif
    }

    func testBuild61MainAppOffersGeminiAndChatGPT() throws {
        #if targetEnvironment(simulator)
        app.launch()
        dismissOnlyKnownContainerWarning()
        app.tabBars.buttons["设置中心"].tap()
        let selector = app.buttons["settings.aiProvider"]
        XCTAssertTrue(selector.waitForExistence(timeout: 5))
        selector.tap()
        XCTAssertTrue(app.buttons["ChatGPT"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Gemini"].exists)
        app.buttons["ChatGPT"].tap()
        dismissOnlyKnownContainerWarning()
        XCTAssertEqual(try pickerValue("settings.aiProvider"), "ChatGPT")
        selector.tap()
        app.buttons["Gemini"].tap()
        dismissOnlyKnownContainerWarning()
        XCTAssertEqual(try pickerValue("settings.aiProvider"), "Gemini")
        #else
        throw XCTSkip("Simulator settings UI; no provider request.")
        #endif
    }

    func testOfficialAccountOnlyAndIndependentReceiveSettingsWithoutModel() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Existing Simulator settings UI only; no physical UI Runner may be installed.")
        #endif
        app.launch()
        dismissOnlyKnownContainerWarning()
        let tab = app.tabBars.buttons["设置中心"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        XCTAssertTrue(app.navigationBars["设置中心"].waitForExistence(timeout: 5))

        let service = visible("settings.aiProvider")
        let actualLabels = ([service.label] + service.staticTexts.allElementsBoundByIndex.map(\.label)).joined(separator: " ")
        XCTAssertTrue(actualLabels.contains("ChatGPT"), "The sole usable official account service must remain visible.")
        XCTAssertFalse(app.buttons["settings.aiProvider"].exists,
                       "The unavailable provider selector must not remain a selectable button.")
        assertNoUnavailableProviderControls()
        attach("v081-official-account-only-settings-no-api-entry")

        let initialSendTarget = try pickerValue("settings.targetLanguage")
        let initialReceiveTarget = try pickerValue("settings.receiveTargetLanguage")
        let initialReceiveSource = try pickerValue("settings.receiveSourceLanguage")
        XCTAssertEqual(initialReceiveSource, "自动识别")
        XCTAssertFalse(app.buttons["settings.receiveSourceLanguage"].exists,
                       "Receiving source language remains automatic rather than a user-selectable source picker.")
        let publicReceiveTarget = initialReceiveTarget == "英语" ? "法语" : "英语"
        choose("settings.receiveTargetLanguage", option: publicReceiveTarget)
        XCTAssertEqual(try pickerValue("settings.receiveTargetLanguage"), publicReceiveTarget)
        XCTAssertEqual(try pickerValue("settings.targetLanguage"), initialSendTarget)
        XCTAssertEqual(try pickerValue("settings.receiveSourceLanguage"), initialReceiveSource)
        choose("settings.receiveTargetLanguage", option: initialReceiveTarget)
        XCTAssertEqual(try pickerValue("settings.receiveTargetLanguage"), initialReceiveTarget)

        XCTAssertTrue(visible("account.connect").exists,
                      "The existing official authorization entry must remain reachable; do not tap it.")
        assertNoUnavailableProviderControls()
        attach("v081-existing-chatgpt-account-preserved-no-auth-request")
        XCTAssertFalse(element("settings.shortcuts").exists)
        let guidance = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "原有模式按钮", "粘贴翻译")).firstMatch
        for _ in 0..<8 where !(guidance.exists && guidance.isHittable) { app.swipeUp() }
        XCTAssertTrue(guidance.exists && guidance.isHittable)
        XCTAssertTrue(guidance.label.contains("再点系统“粘贴”") && guidance.label.contains("修改接收目标"))
        XCTAssertFalse(guidance.label.contains("自动粘贴一次"))
        assertNoUnavailableProviderControls()

        let report: [String: Any] = [
            "scope": "Actual existing Simulator main-App settings UI; NOT_TRANSLATION, NOT_EXTENSION, NOT_PHYSICAL_DEVICE",
            "officialAccountOnly": true, "unavailableProviderEntriesHidden": true,
            "receiveTargetDuringTest": publicReceiveTarget, "initialSendTarget": initialSendTarget,
            "initialReceiveTarget": initialReceiveTarget, "initialReceiveSource": initialReceiveSource,
            "receiveTargetRestored": true, "sendTargetUnchanged": true,
            "existingChatGPTConnectEntryPresentNotTapped": true,
            "knownUnsignedSimulatorContainerWarnings": knownContainerWarnings,
            "persistenceCoverage": knownContainerWarnings == 0 ? "UI_CONTROLS_ONLY_NOT_CROSS_PROCESS_PERSISTENCE" : "IN_PROCESS_UI_ONLY_APP_GROUP_UNAVAILABLE",
            "keyEntered": false, "keychainExportedOrCleared": false, "draftOpenedReadOrCleared": false,
            "translationOrCaptureActionTapped": false, "modelRequestsTriggeredByThisCase": 0
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
        print("V081_OFFICIAL_ACCOUNT_SETTINGS_UI_PUBLIC \(String(decoding: data, as: UTF8.self))")
    }

    func testAccountSwitchMenuHasIndependentRegistrationEntry() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator account menu only.")
        #endif
        app.launch()
        dismissOnlyKnownContainerWarning()
        let tab = app.tabBars.buttons["设置中心"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        XCTAssertTrue(app.navigationBars["设置中心"].waitForExistence(timeout: 5))
        XCTAssertTrue(visible("account.connect").exists)
        let switchAccount = visible("account.switch")
        // Keep the row clear of both floating bars before tapping it.
        let relativeY = (switchAccount.frame.midY - app.frame.minY) / app.frame.height
        if relativeY < 0.25 || relativeY > 0.75 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: relativeY < 0.25 ? 0.74 : 0.26))
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(switchAccount.isHittable)
        // The menu's tappable label is narrower than its accessibility row.
        let label = switchAccount.staticTexts["切换 ChatGPT 账号"]
        XCTAssertTrue(label.exists)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: label.frame.midX - app.frame.minX,
                                   dy: label.frame.midY - app.frame.minY)).tap()
        let newAccount = app.descendants(matching: .any).matching(NSPredicate(format:
            "identifier == %@ OR label == %@", "account.connectDifferent", "连接其他 ChatGPT 账号")).firstMatch
        if !newAccount.waitForExistence(timeout: 5) {
            attach("account-switch-menu-state")
            XCTFail("The independent account registration action was not exposed.")
        }
        print("ACCOUNT_SWITCH_MENU_PUBLIC simulator=PASS returningEntry=present independentRegistrationEntry=present loginRequests=0 modelRequests=0")
    }

    func testReceiveShowsClipboardFlowWithoutLegacyCaptureEntryOrPasteboardAccess() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator instructions UI only; no physical UI Runner, clipboard read or real translation.")
        #endif
        app.launch(); dismissOnlyKnownContainerWarning()
        app.tabBars.buttons["接收翻译"].tap()
        XCTAssertTrue(app.navigationBars["接收翻译"].waitForExistence(timeout: 5))
        XCTAssertTrue(element("receive.clipboardEntry").exists)
        XCTAssertTrue(element("receive.targetLanguage").exists)
        XCTAssertFalse(element("capture.startEntry").exists)
        XCTAssertFalse(element("capture.systemPicker").exists)
        XCTAssertFalse(app.buttons["运行接收翻译快捷指令"].exists)
        XCTAssertFalse(app.buttons["配置背面轻点与快捷指令"].exists)
        XCTAssertFalse(app.buttons["开启聊天识别"].exists)
        let explicitEntryPaste = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "点“接收翻译”", "点一次即可")).firstMatch
        XCTAssertTrue(explicitEntryPaste.exists)
        let privacy = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "只有主动点", "恢复键盘时不会再次读取")).firstMatch
        XCTAssertTrue(privacy.exists)
        let repaste = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "复制错了", "可点系统“粘贴”")).firstMatch
        XCTAssertTrue(repaste.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "源语言自动识别", "发送语言可在键盘工具栏选择")).firstMatch.exists)
        attach("v084-manual-clipboard-receive-instructions-SIMULATOR-NOT-PASTE")
        print("V084_CLIPBOARD_UI_PUBLIC explicitEntryPasteInstructions=PASS fallbackPasteInstructions=PASS legacyEntryAbsent=true pasteboardRead=false NOT_EXTENSION NOT_DEVICE NOT_MODEL")
    }

    private func assertNoUnavailableProviderControls() {
        XCTAssertFalse(element("settings.providerConnection").exists)
        XCTAssertFalse(element("settings.selectedProviderStatus").exists)
        for provider in ["gemini", "grok", "doubao"] {
            XCTAssertFalse(app.secureTextFields["provider.key.\(provider)"].exists)
            XCTAssertFalse(app.buttons["provider.connect.\(provider)"].exists)
        }
        XCTAssertFalse(app.staticTexts["高级 API 连接与模型设置"].exists)
        XCTAssertFalse(app.buttons["Gemini"].exists)
        XCTAssertFalse(app.buttons["Grok"].exists)
        XCTAssertFalse(app.buttons["豆包 · 火山方舟"].exists)
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult private func visible(_ id: String) -> XCUIElement {
        let item = element(id)
        if item.waitForExistence(timeout: 2), item.isHittable { return item }
        let topControls = ["settings.aiProvider"]
        let seekUpContent = topControls.contains(id) || (item.exists && item.frame.maxY < 100)
        for _ in 0..<8 {
            if seekUpContent { app.swipeDown() } else { app.swipeUp() }
            if item.exists, item.isHittable { return item }
        }
        for _ in 0..<8 {
            if seekUpContent { app.swipeUp() } else { app.swipeDown() }
            if item.exists, item.isHittable { return item }
        }
        XCTFail("Required settings control is not reachable: \(id)")
        return item
    }

    private func pickerValue(_ id: String) throws -> String {
        let item = visible(id)
        if let value = item.value as? String, !value.isEmpty { return value }
        let labels = item.staticTexts.allElementsBoundByIndex.map(\.label)
            .filter { !["当前服务", "原文语言", "译文语言"].contains($0) && !$0.isEmpty }
        guard labels.count == 1, let value = labels.first else {
            XCTFail("Picker must expose its actual selected value: \(id)")
            throw NSError(domain: "V081SettingsUI", code: 1)
        }
        return value
    }

    private func switchValue(_ id: String) throws -> Bool {
        let item = visible(id)
        if let value = item.value as? String {
            if ["1", "true"].contains(value) { return true }
            if ["0", "false"].contains(value) { return false }
        }
        XCTFail("Switch must expose an actual on/off value: \(id)")
        throw NSError(domain: "V081SettingsUI", code: 2)
    }

    private func tapSwitchControl(_ id: String) {
        let item = visible(id)
        let frame = item.frame
        let before = item.value as? String ?? "unavailable"
        print("V081_SETTINGS_SWITCH_HIT_PUBLIC id=\(id) frame=\(frame) before=\(before) normalizedOffset=0.94,0.5")
        // SwiftUI exposes the label and thumb as one wide AX Switch. The row
        // center can hit its label without toggling; use the observed right end.
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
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
            alert.buttons["知道了"].tap(); knownContainerWarnings += 1
            let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.alerts.firstMatch)
            if XCTWaiter.wait(for: [hidden], timeout: 3) == .completed { return }
        }
        XCTAssertFalse(app.alerts.firstMatch.exists, "The exact known startup warning must dismiss within a bounded wait.")
    }

    private func attach(_ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
    }
}
