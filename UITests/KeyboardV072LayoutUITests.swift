import XCTest
import UIKit

/// Actual Simulator Keyboard Extension UI, with full access disabled.
/// These tests never invoke translation, inject a result or send a message.
/// Explicit HOST_EDITING entry does not prove the post-real-translation transition.
@MainActor final class KeyboardV072LayoutUITests: XCTestCase {
    private let originalHost = "今天晚上一起吃饭吗？"

    override func setUpWithError() throws {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        XCUIDevice.shared.orientation = .portrait
        #endif
    }

    func testBuild70SemanticEmojiAppendsOnceAfterChineseConfirmationInActualKeyboard() throws {
        try simulatorOnly()
        let app = XCUIApplication()
        app.launch()
        dismissKnownSimulatorContainerWarning(in: app)
        registerSimulatorKeyboardWithoutFullAccess()
        app.terminate()
        app.launch()
        dismissKnownSimulatorContainerWarning(in: app)

        let lab = app.buttons["send.keyboardLab"]
        for _ in 0..<4 where !lab.isHittable { app.swipeUp() }
        lab.tap()
        let input = app.textViews["lab.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.8)).tap()
        let q = app.buttons["draft.key.q"]
        let globe = app.coordinate(withNormalizedOffset: .init(dx: 0.105, dy: 0.955))
        for _ in 0..<6 {
            if q.waitForExistence(timeout: 2), q.isHittable { break }
            globe.tap()
        }
        XCTAssertTrue(q.waitForExistence(timeout: 5) && q.isHittable)
        if app.buttons["draft.mode"].value as? String == "英文" { tap("draft.mode", in: app) }
        let original = try XCTUnwrap(input.value as? String)
        let flag = app.buttons["draft.semanticEmoji.🇨🇳"]
        typePinyin("zhongguo", in: app)
        XCTAssertFalse(flag.exists)
        let china = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                      "draft.candidate.", "中国")).firstMatch
        XCTAssertTrue(china.waitForExistence(timeout: 4) && china.isHittable)
        attach(app, name: "build70-01-chinese-candidates")
        china.tap()
        assertValue(original + "中国", in: input)
        XCTAssertTrue(flag.waitForExistence(timeout: 4) && flag.isHittable)
        attach(app, name: "build70-02-confirmed-chinese-with-emoji")
        flag.tap()
        assertValue(original + "中国🇨🇳", in: input)
        XCTAssertEqual((input.value as? String)?.unicodeScalars.map(\.value),
                       (original + "中国🇨🇳").unicodeScalars.map(\.value))
        XCTAssertFalse(flag.exists)
        attach(app, name: "build70-03-emoji-appended")
        typePinyin("ni", in: app)
        XCTAssertTrue(app.buttons["draft.candidate.0"].waitForExistence(timeout: 4))
        XCTAssertFalse(flag.exists)
        // Clear this test's own spelling so the next test can use the same
        // keyboard without inheriting a paste-blocking composition.
        tap("draft.backspace", in: app)
        tap("draft.backspace", in: app)
        assertValue(original + "中国🇨🇳", in: input)
        XCTAssertFalse(app.buttons["draft.candidate.0"].exists)
    }

    func testBuild68SendStaysAvailableWithEmojiOpenInActualKeyboard() throws {
        try simulatorOnly()
        let app = XCUIApplication()
        app.launch()
        dismissKnownSimulatorContainerWarning(in: app)
        registerSimulatorKeyboardWithoutFullAccess()
        app.terminate()
        app.launch()
        dismissKnownSimulatorContainerWarning(in: app)

        let lab = app.buttons["send.keyboardLab"]
        for _ in 0..<4 where !lab.isHittable { app.swipeUp() }
        lab.tap()
        let input = app.textViews["lab.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.8)).tap()
        let q = app.buttons["draft.key.q"]
        let globe = app.coordinate(withNormalizedOffset: .init(dx: 0.105, dy: 0.955))
        for _ in 0..<6 {
            if q.waitForExistence(timeout: 2), q.isHittable { break }
            globe.tap()
        }
        XCTAssertTrue(q.waitForExistence(timeout: 5) && q.isHittable)
        if app.buttons["draft.mode"].value as? String != "英文" { tap("draft.mode", in: app) }
        let original = try XCTUnwrap(input.value as? String)
        tap("draft.key.q", in: app)
        assertValue(original + "q", in: input)

        let send = app.buttons["draft.translate"]
        let emoji = app.buttons["draft.emojiToolbar"]
        let paste = app.buttons["draft.paste"]
        let disclosure = app.buttons["draft.expandCandidates"]
        XCTAssertTrue(send.isEnabled)
        XCTAssertEqual(paste.label, "粘贴")
        XCTAssertGreaterThanOrEqual(paste.frame.width, 43)
        XCTAssertGreaterThanOrEqual(emoji.frame.width, 43)
        XCTAssertLessThanOrEqual(emoji.frame.maxX, disclosure.frame.minX + 0.5)
        XCTAssertEqual(emoji.frame.midY, disclosure.frame.midY, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(paste.frame.minX, app.buttons["quickReceive.open"].frame.maxX - 0.5)
        XCTAssertEqual(paste.frame.midY, send.frame.midY, accuracy: 0.5)
        attach(app, name: "build68-clipboard-toolbar-and-emoji-candidate-row")

        emoji.tap()
        XCTAssertTrue(app.buttons["draft.closeEmoji"].waitForExistence(timeout: 4))
        assertValue(original + "q", in: input)
        XCTAssertTrue(send.isEnabled, "Opening the emoji panel must not disable sending for the same host text.")
        attach(app, name: "build68-emoji-open-send-available")
        send.tap()
        // Full Access is disabled by setup. The real action closes the panel
        // and reaches the existing access guard without starting a model.
        XCTAssertTrue(q.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["draft.closeEmoji"].exists)
        assertValue(original + "q", in: input)

        paste.tap()
        let receive = app.descendants(matching: .any).matching(identifier: "quickReceive.panel").firstMatch
        XCTAssertFalse(receive.exists)
        assertValue(original + "q", in: input)
        XCTAssertTrue(q.exists && send.isEnabled)

        tap("draft.mode", in: app)
        typePinyin("ni", in: app)
        XCTAssertFalse(send.isEnabled, "An unconfirmed pinyin composition still blocks sending.")
        tap("draft.emojiToolbar", in: app)
        XCTAssertFalse(send.isEnabled)
        tap("draft.emojiToolbar", in: app)
        let candidate = app.buttons["draft.candidate.0"]
        XCTAssertTrue(candidate.waitForExistence(timeout: 4))
        let committed = candidate.label
        candidate.tap()
        assertValue(original + "q" + committed, in: input)
        XCTAssertTrue(send.isEnabled)
    }

    func testBuild65EmojiTabsInsertContinuouslyAndRestoreKeyboard() throws {
        try simulatorOnly()
        let app = XCUIApplication()
        app.launch()
        dismissKnownSimulatorContainerWarning(in: app)
        registerSimulatorKeyboardWithoutFullAccess()
        app.terminate()
        app.launch()
        dismissKnownSimulatorContainerWarning(in: app)
        let lab = app.buttons["send.keyboardLab"]
        for _ in 0..<4 where !lab.isHittable { app.swipeUp() }
        lab.tap()
        let input = app.textViews["lab.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.8)).tap()
        let emoji = app.buttons["draft.emojiToolbar"]
        if !emoji.waitForExistence(timeout: 3) { activateKeyboard(in: app) }
        let original = try XCTUnwrap(input.value as? String)
        emoji.tap()
        tap("draft.emojiCategory.people", in: app)
        tap("draft.emoji.👋", in: app)
        tap("draft.emoji.🤚", in: app)
        assertValue(original + "👋🤚", in: input)
        tap("draft.emojiCategory.recent", in: app)
        XCTAssertTrue(app.buttons["draft.emoji.👋"].exists && app.buttons["draft.emoji.🤚"].exists)
        tap("draft.closeEmoji", in: app)
        XCTAssertTrue(app.buttons["draft.key.n"].exists)
        assertValue(original + "👋🤚", in: input)
    }

    func testBuild63SendTextEditorShowsPinyinOnlyInHostAcrossCandidates() throws {
        try simulatorOnly()
        let app = XCUIApplication()
        app.launch()
        dismissKnownSimulatorContainerWarning(in: app)
        registerSimulatorKeyboardWithoutFullAccess()
        app.terminate()
        app.launch()
        dismissKnownSimulatorContainerWarning(in: app)

        let source = app.textViews["send.source"]
        XCTAssertTrue(source.waitForExistence(timeout: 6))
        source.tap()
        let letter = app.buttons["draft.key.x"]
        // SpringBoard's keyboard switch control can be visible in Simulator
        // without a hittable accessibility element, particularly in Emoji.
        let globe = app.coordinate(withNormalizedOffset: .init(dx: 0.105, dy: 0.955))
        for _ in 0..<6 where !letter.waitForExistence(timeout: 2) {
            globe.tap()
        }
        XCTAssertTrue(letter.waitForExistence(timeout: 8))
        let mode = app.buttons["draft.mode"]
        if mode.value as? String == "英文" { mode.tap() }
        let ribbonSpelling = app.staticTexts["draft.composition"]
        func compose(_ spelling: String, committed: String) {
            typePinyin(spelling, in: app)
            assertValue(committed + spelling, in: source)
            XCTAssertFalse(ribbonSpelling.exists, "Marked spelling is already visible in the TextEditor")
        }
        func candidate(_ value: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                            "draft.candidate.", value)).firstMatch
        }

        compose("xue", committed: "")
        candidate("学").tap()
        assertValue("学", in: source)
        compose("bu", committed: "学")
        XCTAssertTrue(candidate("不").exists && candidate("部").exists)
        let chevron = app.buttons["draft.expandCandidates"]
        let overlay = app.otherElements["draft.candidatesOverlay"]
        chevron.tap()
        XCTAssertTrue(overlay.waitForExistence(timeout: 4))
        XCTAssertFalse(ribbonSpelling.exists)
        chevron.tap()
        XCTAssertFalse(overlay.exists)
        candidate("部").tap()
        assertValue("学部", in: source)
        app.buttons["draft.backspace"].tap()
        assertValue("学", in: source)
        compose("bu", committed: "学")
        candidate("不").tap()
        compose("hui", committed: "学不")
        candidate("会").tap()
        compose("xue", committed: "学不会")
        candidate("学").tap()
        assertValue("学不会学", in: source)
        XCTAssertFalse(ribbonSpelling.exists)
    }

    func testBuild61ChevronOpensCurrentCandidatesThenDismissesAfterDeletion() throws {
        try simulatorOnly()
        let app = XCUIApplication()
        app.launch()
        dismissKnownSimulatorContainerWarning(in: app)
        registerSimulatorKeyboardWithoutFullAccess()
        app.terminate()
        app.launch()
        dismissKnownSimulatorContainerWarning(in: app)
        let lab = app.buttons["send.keyboardLab"]
        for _ in 0..<4 where !lab.isHittable { app.swipeUp() }
        lab.tap()
        let input = app.textViews["lab.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        let endOfInput = input.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.8))
        endOfInput.tap()
        let chevron = app.buttons["draft.expandCandidates"]
        if !chevron.waitForExistence(timeout: 2) { activateKeyboard(in: app) }
        XCTAssertTrue(chevron.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["keyboard.translationEngine"].exists)
        XCTAssertTrue(app.buttons["quickReceive.open"].exists && app.buttons["draft.translate"].exists)
        let original = try XCTUnwrap(input.value as? String)
        let mode = app.buttons["draft.mode"]
        if mode.value as? String == "英文" { mode.tap() }
        for letter in "nihao" { app.buttons["draft.key.\(letter)"].tap() }

        let overlay = app.otherElements["draft.candidatesOverlay"]
        XCTAssertTrue(app.buttons["draft.candidate.0"].waitForExistence(timeout: 4))
        chevron.tap()
        XCTAssertTrue(overlay.waitForExistence(timeout: 4))
        XCTAssertEqual(chevron.label, "收起候选词")
        chevron.tap()
        XCTAssertFalse(overlay.exists)

        let first = app.buttons["draft.candidate.0"]
        XCTAssertEqual(first.label, "你好")
        first.tap()
        assertValue(original + "你好", in: input)
        app.buttons["draft.backspace"].tap()
        assertValue(original + "你", in: input)
        XCTAssertEqual(chevron.label, "收起键盘")
        chevron.tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: chevron)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        XCTAssertFalse(overlay.exists)
        assertValue(original + "你", in: input)
    }

    /// V0.7.4 red-capable baseline: measure the actual existing toolbar button,
    /// without depending on any new layout IDs or injecting a model result.
    func testToolbarRemainsFixedFromIdleThroughPinyin() throws {
        try simulatorOnly()
        let app = startKeyboard()
        // V0.7.6 genuine before/after probe uses only existing real key IDs.
        let bottomIDs = ["draft.mode","draft.symbols","draft.comma","draft.space","draft.period","draft.return"]
        func bottomRect(_ f:CGRect) -> [Double] { [Double(f.minX),Double(f.minY),Double(f.width),Double(f.height)] }
        var bottomFrames:[String:[Double]] = [:]
        for id in bottomIDs {
            XCTAssertTrue(app.buttons[id].exists,"An actual existing bottom key is required: \(id)")
            bottomFrames[id] = bottomRect(app.buttons[id].frame)
        }
        let existingEmoji = app.buttons["draft.emoji"]
        let emojiExists = existingEmoji.exists
        let commaWidth = app.buttons["draft.comma"].frame.width
        let periodWidth = app.buttons["draft.period"].frame.width
        let bottomRecord:[String:Any] = ["scope":"Actual existing compact Simulator Keyboard Extension letter bottom row; no new-ID red, model, iPhone or send",
            "bottomKeyAXFrames":bottomFrames,"commaAXWidth":Double(commaWidth),"periodAXWidth":Double(periodWidth),
            "emojiExists":emojiExists,"emojiAXFrame":emojiExists ? bottomRect(existingEmoji.frame) : [],
            "requiredPunctuationCellMinimumPoints":52,"keyboardRoot":bottomRect(app.otherElements["draft.keyboardRoot"].frame)]
        let bottomData = try JSONSerialization.data(withJSONObject:bottomRecord,options:[.sortedKeys])
        print("V076_BOTTOM_BASELINE_PUBLIC \(String(decoding:bottomData,as:UTF8.self))")
        attach(app,name:"v076-bottom-before-letter-row-no-model")
        let beforeToolbar = app.buttons["draft.languages"].frame
        let beforeQ = app.buttons["draft.key.q"].frame
        attach(app, name: "v074-baseline-toolbar-idle-before-no-model")
        tap("draft.key.n", in: app)
        XCTAssertEqual(app.staticTexts["draft.composition"].label, "n")
        let afterToolbar = app.buttons["draft.languages"].frame
        let afterQ = app.buttons["draft.key.q"].frame
        attach(app, name: "v074-baseline-toolbar-n-after-no-model")
        func rect(_ value: CGRect) -> [Double] {
            [Double(value.minX), Double(value.minY), Double(value.width), Double(value.height)]
        }
        let record: [String: Any] = [
            "scope":"Actual baseline Simulator Keyboard Extension; no new IDs, model, phone or send",
            "from":"idle", "to":"n", "toolbarElement":"draft.languages",
            "beforeToolbar":rect(beforeToolbar), "afterToolbar":rect(afterToolbar),
            "toolbarDeltaYPoints":Double(afterToolbar.minY - beforeToolbar.minY),
            "beforeQ":rect(beforeQ), "afterQ":rect(afterQ),
            "qDeltaYPoints":Double(afterQ.minY - beforeQ.minY), "tolerancePoints":0.01
        ]
        let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        print("V074_BASELINE_TOOLBAR_PUBLIC \(String(decoding: data, as: UTF8.self))")
        XCTAssertLessThanOrEqual(abs(afterQ.minY - beforeQ.minY), 0.01,
            "The narrow regression distinguishes existing stable keys from the moving toolbar.")
        XCTAssertLessThanOrEqual(abs(afterToolbar.minY - beforeToolbar.minY), 0.01,
            "Toolbar must not move between empty input and the first unconfirmed pinyin letter.")

        // V0.7.5 red-capable baseline: measure an actual existing candidate,
        // without depending on newly proposed expansion/composition-slot IDs.
        let firstCandidate = app.buttons["draft.candidate.0"]
        XCTAssertTrue(firstCandidate.waitForExistence(timeout: 5),
            "Only measure a real candidate returned by the local pinyin engine.")
        guard firstCandidate.exists else { return }
        let rootFrame = app.otherElements["draft.keyboardRoot"].frame
        let rowFrame = app.otherElements["draft.candidateRegion"].frame
        let hitFrame = firstCandidate.frame
        let text = firstCandidate.staticTexts.firstMatch
        let textExists = text.exists
        let textFrame = textExists ? text.frame : nil
        let leftRecord: [String: Any] = [
            "scope":"Actual existing compact Simulator Keyboard Extension; local n candidate; no model/iPhone/send",
            "state":"n", "candidateLabel":firstCandidate.label,
            "keyboardRoot":rect(rootFrame), "candidateRegion":rect(rowFrame),
            "candidateHitFrame":rect(hitFrame),
            "candidateTextFrame":textFrame.map(rect) ?? [],
            "candidateTextAXExposed":textExists,
            "candidateHitLeftFromRootPoints":Double(hitFrame.minX - rootFrame.minX),
            "candidateTextLeftFromRootPoints":NSNull(),
            "candidateIsHittable":firstCandidate.isHittable,
            "targetLeftRangePoints":[8,12], "toolbarAfter":rect(afterToolbar), "qAfter":rect(afterQ)
        ]
        // Optional text frames are represented explicitly when absent, rather
        // than fabricated as a zero-width visual measurement.
        var serializableRecord = leftRecord
        if let textFrame {
            serializableRecord["candidateTextLeftFromRootPoints"] = Double(textFrame.minX - rootFrame.minX)
        }
        let leftData = try JSONSerialization.data(withJSONObject: serializableRecord, options: [.sortedKeys])
        print("V075_CANDIDATE_LEFT_BASELINE_PUBLIC \(String(decoding: leftData, as: UTF8.self))")
        attach(app, name: "v075-candidate-left-baseline-n-real-candidate-no-model")
        XCTAssertGreaterThanOrEqual(hitFrame.minX - rootFrame.minX, 8,
            "The first candidate hit target must begin near the keyboard leading edge.")
        XCTAssertLessThanOrEqual(hitFrame.minX - rootFrame.minX, 12,
            "A reserved composition or paging slot must not push the first candidate far right.")
        tap("draft.backspace", in: app)
        assertEmptyAI(in: app)
        XCTAssertTrue(commaWidth >= 52 && periodWidth >= 52 && !emojiExists,
            "Bottom row requires comma/period AX widths≥52 and no standalone Emoji. Actual comma=\(commaWidth), period=\(periodWidth), Emoji exists=\(emojiExists).")
    }

    func testAIPinyinCandidatesAndClearStayInsideDraft() throws {
        print("V075_FIXED_SEQUENCE_SOURCE_REVISION_PUBLIC full-row-final-measured-paging-20261105")
        try simulatorOnly()
        let app = startKeyboard()
        let host = app.textViews["lab.input"]
        let idleFrames = editingKeyFrames(in: app)
        recordAndAssertLayout(idleFrames, in: app, state: "A-idle")
        assertNoCoaching(in: app)
        assertValue(originalHost, in: host)
        XCTAssertFalse(app.segmentedControls["keyboard.mode"].exists)
        XCTAssertFalse(app.buttons["选区替换（兼容）"].exists)
        XCTAssertFalse(app.staticTexts["键盘内中文草稿"].exists)
        XCTAssertEqual(app.buttons["draft.translate"].label, "翻译")
        XCTAssertFalse(app.buttons["draft.translate"].isEnabled)
        XCTAssertFalse(app.buttons["draft.cancel"].exists)
        XCTAssertFalse(app.buttons["draft.clear"].exists)
        XCTAssertFalse(app.staticTexts["draft.source"].exists)
        assertCandidateRowHasNoActions(in: app)
        attach(app, name: "v075-A-idle-full-candidate-row-no-model")

        tap("draft.key.n", in: app)
        XCTAssertEqual(app.staticTexts["draft.composition"].label, "n")
        recordAndAssertLayout(idleFrames, in: app, state: "B-n")
        recordCandidateLeading(in: app, state: "B-n")
        let nSlotFrame = assertCompositionInToolbar(in: app, state:"B-n")
        attach(app, name: "v075-B-n-pinyin-in-fixed-toolbar-no-model")
        tap("draft.key.i", in: app)
        XCTAssertEqual(app.staticTexts["draft.composition"].label, "ni")
        recordAndAssertLayout(idleFrames, in: app, state: "C-ni")
        recordCandidateLeading(in: app, state: "C-ni")
        assertCompositionInToolbar(in: app, state:"C-ni", baseline:nSlotFrame)
        typePinyin("hao", in: app)
        XCTAssertEqual(app.staticTexts["draft.composition"].label, "nihao")
        XCTAssertEqual(app.buttons["draft.candidate.0"].label, "你好")
        recordAndAssertLayout(idleFrames, in: app, state: "D-nihao")
        recordCandidateLeading(in: app, state: "D-nihao")
        assertCompositionInToolbar(in: app, state:"D-nihao", baseline:nSlotFrame)
        assertCandidateRowHasNoActions(in: app)
        attach(app, name: "v075-D-nihao-left-aligned-candidates-no-model")
        XCTAssertFalse(app.buttons["draft.translate"].isEnabled)
        assertValue(originalHost, in: host)

        let inlineScroll = app.scrollViews["draft.candidatesScroll"]
        XCTAssertTrue(inlineScroll.exists)
        let row = app.otherElements["draft.candidateRegion"].frame
        let arrow = app.buttons["draft.expandCandidates"].frame
        let inlineViewport = CGRect(x:row.minX,y:row.minY,width:arrow.minX-row.minX,height:row.height)
        let inlineFrom = CGPoint(x:arrow.minX-24,y:row.midY)
        let inlineTo = CGPoint(x:row.minX+24,y:row.midY)
        XCTAssertTrue(inlineViewport.contains(inlineFrom) && inlineViewport.contains(inlineTo))
        let probeIDs = ["draft.candidate.0"] + (7...23).map { "draft.candidate.\($0)" }
        let beforeHorizontal = visibleCandidates(ids:probeIDs,inside:inlineViewport,in:app)
        let originalFirstFrame = app.buttons["draft.candidate.0"].frame
        XCTAssertTrue(beforeHorizontal.contains { $0.identifier == "draft.candidate.0" })
        XCTAssertFalse(beforeHorizontal.contains { $0.identifier != "draft.candidate.0" })
        recordVisibleGesture(scrollAXFrame:inlineScroll.frame,container:row,visibleViewport:inlineViewport,
            from:inlineFrom,to:inlineTo,state:"E-inline-horizontal")
        drag(from:inlineFrom,to:inlineTo,in:app)
        let afterHorizontal = visibleCandidates(ids:probeIDs,inside:inlineViewport,in:app)
        recordCandidateScroll(before:beforeHorizontal,after:afterHorizontal,state:"E-inline-horizontal")
        XCTAssertTrue(afterHorizontal.contains { $0.identifier != "draft.candidate.0" },
            "Actual visible-region dragging must reveal a fixed global candidate index beyond the original six-item page.")
        XCTAssertEqual(app.staticTexts["draft.composition"].label,"nihao")
        assertValue(originalHost,in:host)
        recordAndAssertLayout(idleFrames,in:app,state:"E-inline-horizontal-scroll")
        for _ in 0..<4 {
            let first = app.buttons["draft.candidate.0"]
            if first.exists && abs(first.frame.minX-originalFirstFrame.minX) <= 0.01 && first.isHittable { break }
            drag(from:inlineTo,to:inlineFrom,in:app)
        }
        XCTAssertTrue(app.buttons["draft.candidate.0"].exists && app.buttons["draft.candidate.0"].isHittable)
        recordCandidateLeading(in:app,state:"E-inline-returned-leading")

        tap("draft.mode", in: app)
        XCTAssertEqual(app.buttons["draft.mode"].label, "EN")
        assertLabel("nihao", at: "draft.source", in: app)
        XCTAssertFalse(app.staticTexts["draft.composition"].exists)
        recordAndAssertLayout(idleFrames, in: app, state: "composition-mode-English-preserves-raw-spelling")
        assertValue(originalHost, in: host)
        // Remove only this case's known public literal, then prove that the
        // same real keyboard can still compose and choose the Chinese word.
        for _ in "nihao" { tap("draft.backspace", in: app) }
        XCTAssertFalse(app.staticTexts["draft.source"].exists)
        XCTAssertFalse(app.staticTexts["draft.composition"].exists)
        assertValue(originalHost, in: host)
        setEnglish(false, in: app)
        typePinyin("nihao", in: app)
        XCTAssertEqual(app.staticTexts["draft.composition"].label, "nihao")
        XCTAssertEqual(app.buttons["draft.candidate.0"].label, "你好")
        XCTAssertTrue(app.buttons["draft.candidate.0"].isHittable)
        tap("draft.candidate.0", in: app)
        assertLabel("你好", at: "draft.source", in: app)
        recordAndAssertLayout(idleFrames, in: app, state: "F-confirmed-Chinese")
        XCTAssertFalse(app.staticTexts["draft.composition"].exists)
        XCTAssertFalse(app.buttons["draft.clear"].exists, "Clear belongs in the expansion panel, not the candidate row.")
        assertCandidateRowHasNoActions(in: app)
        assertValue(originalHost, in: host)
        attach(app, name: "v075-F-selected-nihao-fixed-toolbar-no-model")

        // Existing engine semantics delete Characters, not an entire candidate.
        tap("draft.backspace", in: app)
        assertLabel("你", at: "draft.source", in: app)
        recordAndAssertLayout(idleFrames, in: app, state: "G1-delete-last-character")
        tap("draft.backspace", in: app)
        assertEmptyAI(in: app)
        recordAndAssertLayout(idleFrames, in: app, state: "G-empty-after-two-deletes")
        tap("draft.hostMode", in: app)
        XCTAssertTrue(app.buttons["draft.aiMode"].exists)
        recordAndAssertLayout(idleFrames, in: app, state: "H-host-editing")
        assertCandidateRowHasNoActions(in: app)
        tap("draft.aiMode", in: app)
        assertEmptyAI(in: app)
        recordAndAssertLayout(idleFrames, in: app, state: "H-return-AI")

        tap("draft.languages", in: app)
        XCTAssertTrue(app.buttons["draft.language.常用收藏.en"].waitForExistence(timeout: 5))
        recordAndAssertLayout(idleFrames, in: app, state: "I-language-overlay", includeKeys: false)
        recordCoveredKey(in: app, state: "I-language-overlay")
        assertValue(originalHost, in: host)
        tap("draft.language.常用收藏.en", in: app)
        XCTAssertTrue(app.buttons["draft.languages"].label.contains("英语"))
        recordAndAssertLayout(idleFrames, in: app, state: "I-English-returned-keys")
        tap("draft.languages", in: app)
        tap("draft.language.常用收藏.th", in: app)
        XCTAssertTrue(app.buttons["draft.languages"].label.contains("泰语"))
        recordAndAssertLayout(idleFrames, in: app, state: "I-restored-Thai-returned-keys")
        assertValue(originalHost, in: host)

        try exerciseDeepCandidates(in:app,host:host,idleFrames:idleFrames)
    }

    func testExplicitHostEditingRoutesKeysCursorAndCandidatesToHost() throws {
        print("V076_BOTTOM_SOURCE_REVISION_PUBLIC six-key-punctuation-route-20261106")
        try simulatorOnly()
        let app = startKeyboard()
        let host = app.textViews["lab.input"]
        let idleFrames = editingKeyFrames(in: app)
        XCTAssertFalse(app.buttons["draft.emoji"].exists)
        XCTAssertGreaterThanOrEqual(app.buttons["draft.comma"].frame.width,52)
        XCTAssertGreaterThanOrEqual(app.buttons["draft.period"].frame.width,52)
        var currentBottom:[String:[Double]] = [:]
        for id in ["draft.mode","draft.symbols","draft.comma","draft.space","draft.period","draft.return","draft.bottomRow"] {
            let f = idleFrames[id]!
            currentBottom[id] = [Double(f.minX),Double(f.minY),Double(f.width),Double(f.height)]
        }
        let currentBottomData = try JSONSerialization.data(withJSONObject:["scope":"Actual final Simulator letter bottom row; no model or iPhone acceptance","frames":currentBottom,"emojiExists":app.buttons["draft.emoji"].exists],options:[.sortedKeys])
        print("V076_BOTTOM_CURRENT_PUBLIC \(String(decoding:currentBottomData,as:UTF8.self))")
        attach(app,name:"v076-bottom-after-idle-no-model")
        typePinyin("n",in:app)
        assertStableKeys(idleFrames,in:app,state:"V076-AI-pending-n")
        typePinyin("ihao",in:app)
        XCTAssertEqual(app.buttons["draft.space"].label,"选词")
        tap("draft.space",in:app)
        assertLabel("你好",at:"draft.source",in:app)
        assertValue(originalHost,in:host)
        assertStableKeys(idleFrames,in:app,state:"V076-AI-space-confirms-nihao")
        attach(app,name:"v076-bottom-selected-Chinese-no-model")

        tap("draft.symbols",in:app)
        XCTAssertEqual(app.buttons["draft.symbols"].label,"ABC")
        XCTAssertFalse(app.buttons["draft.period"].exists)
        assertSymbolBottomSlots(idleFrames,in:app)
        tap("draft.character.1",in:app)
        assertLabel("你好1",at:"draft.source",in:app)
        tap("draft.backspace",in:app)
        assertLabel("你好",at:"draft.source",in:app)
        tap("draft.symbols",in:app)
        assertStableKeys(idleFrames,in:app,state:"V076-ABC-returned-six-keys")
        for id in ["draft.comma","draft.period","draft.space","draft.return"] { tap(id,in:app) }
        setEnglish(true,in:app)
        tap("draft.key.a",in:app)
        assertLabel("你好，。 \na",at:"draft.source",in:app)
        XCTAssertEqual(app.buttons["draft.comma"].label,",")
        XCTAssertEqual(app.buttons["draft.period"].label,".")
        for id in ["draft.comma","draft.period","draft.space","draft.return"] { tap(id,in:app) }
        tap("draft.key.b",in:app)
        let publicDraft = "你好，。 \na,. \nb"
        assertLabel(publicDraft,at:"draft.source",in:app)
        assertValue(originalHost,in:host)
        assertStableKeys(idleFrames,in:app,state:"V076-AI-fullwidth-halfwidth-space-newline")
        print("V076_AI_DRAFT_PUBLIC \(app.staticTexts["draft.source"].label.debugDescription)")
        tap("draft.languages",in:app)
        tap("draft.language.常用收藏.en",in:app)
        assertStableKeys(idleFrames,in:app,state:"V076-language-English-return")
        tap("draft.languages",in:app)
        tap("draft.language.常用收藏.th",in:app)
        assertLabel(publicDraft,at:"draft.source",in:app)
        assertStableKeys(idleFrames,in:app,state:"V076-language-Thai-return")
        clearOwnedPublicDraftUsingPanel(in:app)
        assertEmptyAI(in:app)
        tap("draft.hostMode", in: app)
        XCTAssertTrue(app.buttons["draft.aiMode"].exists)
        assertStableKeys(idleFrames, in: app, state: "hostEditing")
        assertNoCoaching(in: app)
        XCTAssertFalse(app.buttons["draft.cancel"].exists)
        XCTAssertFalse(app.buttons["draft.clear"].exists)
        assertHostTranslationControlsHidden(in: app)
        setEnglish(true, in: app)

        let before = host.value as? String ?? ""
        tap("draft.key.x", in: app)
        let withX = host.value as? String ?? ""
        assertSingleInsertion("x", after: withX, before: before)
        tap("draft.backspace", in: app)
        assertValue(before, in: host)

        tap("draft.space", in: app)
        let withSpace = host.value as? String ?? ""
        assertSingleInsertion(" ", after: withSpace, before: before)
        tap("draft.period", in: app)
        let withPeriod = host.value as? String ?? ""
        assertSingleInsertion(".", after: withPeriod, before: withSpace)
        tap("draft.comma",in:app)
        tap("draft.return",in:app)
        let hostEnglishPunctuation = host.value as? String ?? ""
        assertSingleInsertion(",\n",after:hostEnglishPunctuation,before:withPeriod)
        assertStableKeys(idleFrames,in:app,state:"V076-HOST-English-punctuation-newline")
        print("V076_HOST_ENGLISH_PUBLIC \(hostEnglishPunctuation.debugDescription)")
        tap("draft.backspace",in:app); tap("draft.backspace",in:app)
        assertValue(withPeriod,in:host)
        openCandidatePanel(in: app)
        tap("draft.cursorLeft", in: app)
        XCTAssertFalse(app.otherElements["draft.candidatesOverlay"].exists)
        tap("draft.key.y", in: app)
        let inMiddle = host.value as? String ?? ""
        XCTAssertTrue(inMiddle.contains("y."), "Cursor-left insertion must precede the period just inserted.")
        assertSingleInsertion("y", after: inMiddle, before: withPeriod)
        tap("draft.backspace", in: app)
        assertValue(withPeriod, in: host)
        openCandidatePanel(in: app)
        tap("draft.cursorRight", in: app)
        XCTAssertFalse(app.otherElements["draft.candidatesOverlay"].exists)

        setEnglish(false, in: app)
        typePinyin("nihao", in: app)
        XCTAssertEqual(app.buttons["draft.candidate.0"].label, "你好")
        assertValue(withPeriod, in: host) // Unconfirmed pinyin must remain local.
        tap("draft.candidate.0", in: app)
        let withChinese = host.value as? String ?? ""
        assertSingleInsertion("你好", after: withChinese, before: withPeriod)
        XCTAssertEqual(app.buttons["draft.comma"].label,"，")
        XCTAssertEqual(app.buttons["draft.period"].label,"。")
        for id in ["draft.comma","draft.period","draft.space","draft.return"] { tap(id,in:app) }
        let hostChinesePunctuation = host.value as? String ?? ""
        assertSingleInsertion("，。 \n",after:hostChinesePunctuation,before:withChinese)
        assertStableKeys(idleFrames,in:app,state:"V076-HOST-Chinese-punctuation-space-newline")
        print("V076_HOST_CHINESE_PUBLIC \(hostChinesePunctuation.debugDescription)")
        for _ in 0..<4 { tap("draft.backspace",in:app) }
        assertValue(withChinese,in:host)
        XCTAssertFalse(app.staticTexts["draft.composition"].exists)
        XCTAssertFalse(app.buttons["draft.candidate.0"].exists)
        XCTAssertTrue(app.buttons["draft.aiMode"].exists)
        assertStableKeys(idleFrames, in: app, state: "hostChineseConfirmed")
        attach(app, name: "v076-host-bottom-punctuation-proxy-no-model")

        tap("draft.aiMode", in: app)
        XCTAssertTrue(app.buttons["draft.hostMode"].exists)
        assertEmptyAI(in: app)
        typePinyin("nihao", in: app)
        tap("draft.candidate.0", in: app)
        assertLabel("你好", at: "draft.source", in: app)
        assertValue(withChinese, in: host)
        clearOwnedPublicDraftUsingPanel(in: app)
        assertEmptyAI(in: app)
        assertValue(withChinese, in: host)
        XCTAssertFalse(app.buttons["draft.cancel"].exists)
        XCTAssertFalse(app.staticTexts["draft.result"].exists)
    }

    func testPortraitAndLandscapeFramesStayInsideAssignedKeyboardArea() throws {
        try simulatorOnly()
        let app = startKeyboard()
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            // Device orientation changes asynchronously. Observe the actual
            // application aspect before labeling any screenshot as landscape.
            let expectedAspect = NSPredicate { object,_ in
                guard let application = object as? XCUIApplication else { return false }
                let f = application.frame
                return orientation == .portrait ? f.width < f.height : f.width > f.height
            }
            let rotationOutcome = XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:expectedAspect,object:app)],timeout:8)
            let actualDeviceOrientation = XCUIDevice.shared.orientation.rawValue
            let shot = XCUIScreen.main.screenshot() // Full screen; app.screenshot may clip a rotated Simulator capture.
            let qExists = app.buttons["draft.key.q"].waitForExistence(timeout: 5)
            let bounds = app.frame
            let ids = Array("qwertyuiopasdfghjklzxcvbnm").map { "draft.key.\($0)" } +
                ["draft.shift", "draft.backspace", "draft.mode", "draft.symbols",
                 "draft.comma", "draft.period", "draft.space", "draft.return"]
            func actualFrame(_ element: XCUIElement) -> CGRect { element.exists ? element.frame : .zero }
            func rect(_ value: CGRect) -> [Double] { [Double(value.minX), Double(value.minY), Double(value.width), Double(value.height)] }
            let fixedFrames = Dictionary(uniqueKeysWithValues: fixedRegionIDs.map {
                ($0, rect(actualFrame(app.otherElements[$0])))
            })
            let q = actualFrame(app.buttons["draft.key.q"])
            let a = actualFrame(app.buttons["draft.key.a"])
            let z = actualFrame(app.buttons["draft.key.z"])
            let space = actualFrame(app.buttons["draft.space"])
            let globes = ["keyboard.globe", "下一个键盘", "Next keyboard"].map { app.buttons[$0] }
            let globe = globes.first { $0.exists && $0.isHittable }
            var keyFrames: [String: [Double]] = [:]
            for id in ids { keyFrames[id] = rect(actualFrame(app.buttons[id])) }
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "v076-layout-\(orientation == .portrait ? "portrait" : "landscape")-\(Int(bounds.width))x\(Int(bounds.height))-no-model"
            attachment.lifetime = .keepAlways; add(attachment)
            // Persist original system and owned-control coordinates BEFORE any
            // geometry assertion, so a failed system-frame check keeps evidence.
            let record: [String: Any] = ["scope":"Actual Simulator Keyboard Extension; no model/physical-device acceptance",
                "orientation":bounds.width < bounds.height ? "portrait" : "landscape",
                "requestedOrientation":orientation == .portrait ? "portrait" : "landscape",
                "actualDeviceOrientationRawValue":actualDeviceOrientation,"rotationFramePredicateOutcome":rotationOutcome.rawValue,
                "screen":rect(bounds),
                "q":rect(q), "a":rect(a), "z":rect(z), "space":rect(space), "fixedRegionFrames":fixedFrames,
                "expandButtonAXFrame":rect(actualFrame(app.buttons["draft.expandCandidates"])),
                "compositionSlotRawAXFrame":rect(actualFrame(app.descendants(matching:.any).matching(identifier:"draft.compositionSlot").firstMatch)),
                "globe":globe.map { rect($0.frame) } ?? [], "ownedKeyFrames":keyFrames,
                "qExists":qExists, "globeHittable":globe?.isHittable ?? false,
                "globeIdentifier":globe?.identifier ?? "", "globeLabel":globe?.label ?? "",
                "switcherFrameOwnership":globe?.identifier == "keyboard.globe" ? "extension" : "system",
                "screenshotImageSize":[Double(shot.image.size.width), Double(shot.image.size.height)],
                "screenshotImageOrientation":shot.image.imageOrientation.rawValue,
                "switcherOverlapTolerancePoints":1,
                "safeAreaBoundary":"Original observed coordinates, no transform. All owned controls require full containment; system switcher requires finite positive frame, visible intersection, onscreen center and hittability. All keys avoid the entire raw switcher frame. Not a numeric safeAreaInsets measurement."]
            let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
            print("V076_LAYOUT_PUBLIC \(String(decoding: data, as: UTF8.self))")
            XCTAssertEqual(rotationOutcome,.completed,"Actual application did not reach the requested aspect within8 seconds; no landscape acceptance may be inferred.")
            XCTAssertTrue(qExists)
            XCTAssertFalse(app.buttons["draft.emoji"].exists)
            XCTAssertGreaterThanOrEqual(app.buttons["draft.comma"].frame.width,52)
            XCTAssertGreaterThanOrEqual(app.buttons["draft.period"].frame.width,52)
            if orientation == .portrait {
                let punctuationExpected:CGFloat = bounds.width < 400 ? 52 : 56
                XCTAssertEqual(app.buttons["draft.comma"].frame.width,punctuationExpected,accuracy:0.01)
                XCTAssertEqual(app.buttons["draft.period"].frame.width,punctuationExpected,accuracy:0.01)
            }
            XCTAssertGreaterThan(app.buttons["draft.space"].frame.width,app.buttons["draft.comma"].frame.width)
            XCTAssertGreaterThan(bounds.width, 0)
            if orientation == .portrait { XCTAssertLessThan(bounds.width, bounds.height) }
            else { XCTAssertGreaterThan(bounds.width, bounds.height) }
            for id in ids {
                let key = app.buttons[id]
                XCTAssertTrue(key.exists && key.isHittable, "Key must be visible and tappable: \(id)")
                XCTAssertGreaterThan(key.frame.width, 0)
                XCTAssertGreaterThan(key.frame.height, 0)
                XCTAssertTrue(bounds.insetBy(dx: -1, dy: -1).contains(key.frame), "Key is outside app/screen bounds: \(id)")
                XCTAssertGreaterThanOrEqual(key.frame.height, orientation == .portrait ? 40 : 28,
                    "Record a layout failure rather than declaring undersized targets acceptable: \(id)")
            }
            for gap in [a.minY - q.maxY, z.minY - a.maxY, space.minY - z.maxY] {
                XCTAssertGreaterThanOrEqual(gap, -1)
                XCTAssertLessThanOrEqual(gap, 12, "Key rows must not contain large blank gaps.")
            }
            if let globe {
                // iOS may put the switcher beside the keys in landscape rather
                // than below them. Compare actual rectangles in both axes, not
                // a portrait-only vertical ordering. Up to one point of shared
                // boundary is tolerated for native frame rounding.
                for id in ids {
                    let overlap = app.buttons[id].frame.intersection(globe.frame)
                    let materiallyOverlaps = !overlap.isNull && overlap.width > 1 && overlap.height > 1
                    XCTAssertFalse(materiallyOverlaps,
                        "Key \(id) must not cover the visible input-mode switcher; intersection=\(overlap).")
                }
                let switcherFrame = globe.frame
                XCTAssertTrue(globe.isHittable, "The input-mode switcher must remain tappable.")
                XCTAssertTrue([switcherFrame.minX, switcherFrame.minY, switcherFrame.width, switcherFrame.height].allSatisfy { $0.isFinite })
                XCTAssertGreaterThan(switcherFrame.width, 0)
                XCTAssertGreaterThan(switcherFrame.height, 0)
                if globe.identifier == "keyboard.globe" {
                    // This control belongs to our extension, so the same full
                    // frame containment rule as every owned key still applies.
                    XCTAssertTrue(bounds.insetBy(dx: -1, dy: -1).contains(switcherFrame),
                        "Owned switcher outside screen; screen=\(bounds), switcher=\(switcherFrame).")
                } else {
                    // iOS owns this AX hit rectangle. Actual iOS26.3.1 evidence
                    // in compact-geometry-diagnostic records landscape x=-3.434
                    // with isHittable=true and an onscreen glyph. Do not rotate,
                    // trim or demand full containment of that native hit rect.
                    // Require a visible portion and onscreen center; all owned
                    // keys above still avoid the ENTIRE original switcher rect.
                    let visibleSwitcher = bounds.intersection(switcherFrame)
                    XCTAssertFalse(visibleSwitcher.isNull || visibleSwitcher.isEmpty,
                        "Native switcher has no visible screen intersection; screen=\(bounds), rawSystemGlobe=\(switcherFrame).")
                    XCTAssertTrue(bounds.contains(CGPoint(x: switcherFrame.midX, y: switcherFrame.midY)),
                        "Native switcher center is offscreen; screen=\(bounds), rawSystemGlobe=\(switcherFrame).")
                }
            }
            let root = app.otherElements["draft.keyboardRoot"]
            let candidate = app.otherElements["draft.candidateRegion"]
            let toolbar = app.otherElements["draft.toolbarRegion"]
            let grid = app.otherElements["draft.keyGrid"]
            for region in [root, candidate, toolbar, grid] {
                XCTAssertTrue(region.exists && region.frame.width > 0 && region.frame.height > 0,
                    "Fixed regions must expose actual positive frames in either orientation.")
                XCTAssertTrue(bounds.insetBy(dx: -0.01, dy: -0.01).contains(region.frame))
            }
            XCTAssertEqual(candidate.frame.height, orientation == .portrait ? 44 : 40, accuracy: 0.01)
            XCTAssertEqual(toolbar.frame.height, orientation == .portrait ? 36 : 28, accuracy: 0.01)
            XCTAssertEqual(candidate.frame.maxY, toolbar.frame.minY, accuracy: 0.01)
            XCTAssertEqual(toolbar.frame.maxY + 2, grid.frame.minY, accuracy: 0.01)
            let expansionButton = app.buttons["draft.expandCandidates"]
            XCTAssertTrue(expansionButton.exists)
            XCTAssertTrue(candidate.frame.insetBy(dx: -0.01, dy: -0.01).contains(expansionButton.frame))
            XCTAssertEqual(expansionButton.frame.width, 44, accuracy: 0.01)
            XCTAssertEqual(expansionButton.frame.height, candidate.frame.height, accuracy: 0.01)
            assertCandidateRowHasNoActions(in: app)
            for id in ids {
                XCTAssertTrue(grid.frame.insetBy(dx: -0.01, dy: -0.01).contains(app.buttons[id].frame),
                    "Every owned key must stay inside the fixed key area: \(id)")
            }
            XCTAssertEqual(app.buttons["draft.translate"].label, "翻译")
            XCTAssertFalse(app.buttons["draft.cancel"].exists)
            assertNoCoaching(in: app)
            // Rotation establishes its own baseline. Only input-state changes
            // within that same orientation are compared to the 0pt target.
            let sameOrientationIdle = editingKeyFrames(in: app)
            tap("draft.key.n", in: app)
            XCTAssertEqual(app.staticTexts["draft.composition"].label, "n")
            recordCandidateLeading(in: app, state: "geometry-\(orientation == .portrait ? "portrait" : "landscape")-n")
            assertCompositionInToolbar(in: app)
            recordAndAssertLayout(sameOrientationIdle, in: app,
                state: "geometry-\(orientation == .portrait ? "portrait" : "landscape")-n")
            tap("draft.backspace", in: app)
            assertEmptyAI(in: app)
            recordAndAssertLayout(sameOrientationIdle, in: app,
                state: "geometry-\(orientation == .portrait ? "portrait" : "landscape")-returned-idle")
        }
        XCUIDevice.shared.orientation = .portrait
    }

    private func exerciseDeepCandidates(in app:XCUIApplication,host:XCUIElement,
                                        idleFrames:[String:CGRect]) throws {
        // A single-syllable composition allows the actual scrolled global-index
        // candidate label to be checked directly against its committed Chinese.
        var deepComposition = "shi"
        typePinyin(deepComposition, in: app)
        recordAndAssertLayout(idleFrames, in: app, state: "J-before-expansion")
        openCandidatePanel(in: app)
        var expandedScroll = app.scrollViews["draft.expandedCandidatesScroll"]
        var totalValue = expandedScroll.value as? String ?? ""
        var actualTotal = Int(totalValue.filter(\.isNumber)) ?? 0
        if actualTotal <= 88 {
            // Select a second real single-syllable query only if the actual
            // decoder count is too small to exercise the repaired >88 boundary.
            tap("draft.expandCandidates", in: app)
            for _ in deepComposition { tap("draft.backspace", in: app) }
            assertEmptyAI(in: app)
            deepComposition = "yi"
            typePinyin(deepComposition, in: app)
            openCandidatePanel(in: app)
            expandedScroll = app.scrollViews["draft.expandedCandidatesScroll"]
            totalValue = expandedScroll.value as? String ?? ""
            actualTotal = Int(totalValue.filter(\.isNumber)) ?? 0
        }
        XCTAssertGreaterThan(actualTotal, 88, "Actual decoder data must exceed88 to prove the repaired loader boundary.")
        let overlay = app.otherElements["draft.candidatesOverlay"]
        let grid = app.otherElements["draft.keyGrid"]
        for delta in [overlay.frame.minX - grid.frame.minX, overlay.frame.minY - grid.frame.minY,
                      overlay.frame.width - grid.frame.width, overlay.frame.height - grid.frame.height] {
            XCTAssertLessThanOrEqual(abs(delta), 0.01, "Expanded candidates must cover only the existing fixed key grid.")
        }
        recordAndAssertLayout(idleFrames, in: app, state: "J-expanded-candidates", includeKeys: false)
        attach(app,name:"v075-J-expanded-before-deep-scrolling-no-model")
        recordCoveredKey(in: app, state: "J-expanded-candidates")
        assertValue(originalHost, in: host)
        XCTAssertTrue(expandedScroll.exists)
        let rawExpandedScrollAXFrame = expandedScroll.frame
        let expandedVisibleArea = CGRect(x:grid.frame.minX,y:grid.frame.minY+38,
            width:grid.frame.width,height:grid.frame.height-38)
        let verticalFrom = CGPoint(x:grid.frame.midX,y:grid.frame.maxY-16)
        let verticalTo = CGPoint(x:grid.frame.midX,y:grid.frame.minY+54)
        XCTAssertTrue(expandedVisibleArea.contains(verticalFrom) && expandedVisibleArea.contains(verticalTo))
        let deepIDs = (88..<actualTotal).map { "draft.expandedCandidate.\($0)" }
        let beforeVertical = visibleCandidates(ids:deepIDs,inside:expandedVisibleArea,in:app)
        recordVisibleGesture(scrollAXFrame:rawExpandedScrollAXFrame,container:grid.frame,visibleViewport:expandedVisibleArea,
            from:verticalFrom,to:verticalTo,state:"J-expanded-vertical")
        var visibleDeep = beforeVertical
        var steps: [[String:Any]] = []
        for step in 1...18 {
            if !visibleDeep.isEmpty { break }
            drag(from:verticalFrom,to:verticalTo,in:app)
            visibleDeep = visibleCandidates(ids:deepIDs,inside:expandedVisibleArea,in:app)
            steps.append(["gesture":step,"checkedGlobalRange":[88,actualTotal-1],
                "actuallyVisibleIDs":visibleDeep.map(\.identifier)])
        }
        let afterVertical = visibleDeep
        recordCandidateScroll(before:beforeVertical,after:afterVertical,state:"J-expanded-vertical-beyond88")
        let deepRecord: [String:Any] = ["scope":"Actual Simulator Extension typed pinyin and repeated measured vertical gestures; fixed global identifiers beyond first88, not exact scrollbar stop88; no model/phone acceptance",
            "typedComposition":deepComposition,"actualCandidateCountAXValue":totalValue,"actualCandidateCount":actualTotal,
            "checkedGlobalRange":[88,actualTotal-1],"gestures":steps,
            "actuallyVisibleIDsBeyondFirst88":afterVertical.map(\.identifier)]
        let deepData = try JSONSerialization.data(withJSONObject:deepRecord,options:[.sortedKeys])
        print("V075_DEEP_CANDIDATES_PUBLIC \(String(decoding:deepData,as:UTF8.self))")
        XCTAssertFalse(steps.isEmpty,"A real scroll gesture must be performed.")
        XCTAssertFalse(afterVertical.isEmpty,"A visible global index>=88 proves candidates beyond the first24+64 are loaded and reachable.")
        // Prefer the most recently sampled lower visible item while user-scroll
        // deceleration settles; its stable global identifier remains authoritative.
        guard let selected = afterVertical.last else { return }
        let selectedLabel = selected.label
        let selectionRecord:[String:Any] = ["scope":"Actual public Simulator candidate chosen by global stable ID using a real tap",
            "selectedGlobalID":selected.identifier,"selectedLabel":selectedLabel,
            "candidateCount":actualTotal,"expectedCommittedDraft":selectedLabel,"hostExpectedUnchanged":originalHost]
        let selectionData = try JSONSerialization.data(withJSONObject:selectionRecord,options:[.sortedKeys])
        print("V075_DEEP_SELECTION_PUBLIC \(String(decoding:selectionData,as:UTF8.self))")
        XCTAssertFalse(selectedLabel.isEmpty)
        attach(app, name: "v075-J-expanded-scrolled-real-candidates-no-model")
        tap(selected.identifier, in: app)
        XCTAssertFalse(app.otherElements["draft.candidatesOverlay"].exists)
        assertLabel(selectedLabel, at: "draft.source", in: app)
        XCTAssertFalse(app.staticTexts["draft.composition"].exists)
        recordAndAssertLayout(idleFrames, in: app, state: "K-expanded-selection-returned-keys")
        assertValue(originalHost, in: host)
        attach(app, name: "v075-K-expanded-selection-restores-key-coordinates-no-model")
        clearOwnedPublicDraftUsingPanel(in: app)
        assertEmptyAI(in: app)
        XCTAssertFalse(app.buttons["draft.clear"].exists)
        XCTAssertFalse(app.buttons["draft.cancel"].exists)
        XCTAssertFalse(app.buttons["draft.translate"].isEnabled)
        XCTAssertFalse(app.buttons["draft.insert"].exists)
        recordAndAssertLayout(idleFrames, in: app, state: "L-owned-public-draft-cleared")
        assertValue(originalHost, in: host)
    }

    private func assertSymbolBottomSlots(_ baseline:[String:CGRect],in app:XCUIApplication) {
        let footerIDs = ["draft.mode", "draft.symbols", "draft.symbolPage", "draft.space", "draft.return"]
        let row = layoutElement("draft.bottomRow", in: app)
        let numericRow = app.descendants(matching: .any).matching(identifier: "draft.numericRow.2").firstMatch
        let digitRow = app.descendants(matching: .any).matching(identifier: "draft.numericRow.0").firstMatch
        XCTAssertTrue(row.exists && numericRow.exists && digitRow.exists)
        guard let baselineRow = baseline["draft.bottomRow"], let baselineBackspace = baseline["draft.backspace"] else {
            XCTFail("Missing original fixed key-area baseline"); return
        }
        for delta in [row.frame.minX-baselineRow.minX, row.frame.minY-baselineRow.minY,
                      row.frame.width-baselineRow.width, row.frame.height-baselineRow.height] {
            XCTAssertLessThanOrEqual(abs(delta), 0.01, "The numeric footer keeps the existing fourth-row bounds.")
        }
        var actual:[String:[Double]] = [:]
        var previous: CGRect?
        for id in footerIDs {
            let key = app.buttons[id]
            XCTAssertTrue(key.exists && key.isHittable, "Missing visible numeric footer control: \(id)")
            let f = key.frame
            actual[id] = [Double(f.minX), Double(f.minY), Double(f.width), Double(f.height)]
            XCTAssertGreaterThan(f.width, 0); XCTAssertGreaterThan(f.height, 0)
            XCTAssertTrue(row.frame.insetBy(dx: -0.01, dy: -0.01).contains(f))
            XCTAssertEqual(f.minY, baselineRow.minY, accuracy: 0.01)
            XCTAssertEqual(f.height, baselineRow.height, accuracy: 0.01)
            if let previous { XCTAssertGreaterThanOrEqual(f.minX + 0.01, previous.maxX, "Numeric footer cells overlap.") }
            previous = f
        }
        XCTAssertEqual(app.buttons["draft.symbols"].label, "ABC")
        XCTAssertEqual(app.buttons["draft.symbolPage"].label, "#+=")
        XCTAssertGreaterThanOrEqual(app.buttons["draft.symbolPage"].frame.width, 44)
        XCTAssertTrue(footerIDs.filter { $0 != "draft.space" }.allSatisfy {
            app.buttons["draft.space"].frame.width > app.buttons[$0].frame.width
        }, "Space remains the widest numeric footer control.")
        XCTAssertFalse(app.buttons["draft.comma"].exists)
        XCTAssertFalse(app.buttons["draft.period"].exists)
        XCTAssertFalse(app.buttons["draft.emoji"].exists)

        let backspace = app.buttons["draft.backspace"]
        XCTAssertTrue(backspace.exists && backspace.isHittable)
        XCTAssertTrue(numericRow.frame.insetBy(dx: -0.01, dy: -0.01).contains(backspace.frame))
        XCTAssertEqual(backspace.frame.minY, baselineBackspace.minY, accuracy: 0.01)
        XCTAssertEqual(backspace.frame.height, baselineBackspace.height, accuracy: 0.01)
        XCTAssertLessThanOrEqual(backspace.frame.maxY, row.frame.minY + 0.01,
                                 "Independent Backspace belongs to the third row, never the footer punctuation slot.")
        actual["draft.backspace"] = [Double(backspace.frame.minX), Double(backspace.frame.minY),
                                     Double(backspace.frame.width), Double(backspace.frame.height)]
        previous = nil
        for digit in "1234567890" {
            let key = app.buttons["draft.character.\(digit)"]
            XCTAssertTrue(key.exists && key.isHittable)
            XCTAssertTrue(digitRow.frame.insetBy(dx: -0.01, dy: -0.01).contains(key.frame))
            if let previous { XCTAssertGreaterThanOrEqual(key.frame.minX + 0.01, previous.maxX) }
            previous = key.frame
        }
        if let data = try? JSONSerialization.data(withJSONObject:[
            "scope":"Actual Simulator numeric footer and independent third-row Backspace; numeric widths intentionally differ from letter punctuation slots; hidden QWERTY keys NOT_MEASURED",
            "footerControlIDs":footerIDs, "frames":actual], options:[.sortedKeys]) {
            print("V084_NUMERIC_BOTTOM_PUBLIC \(String(decoding:data,as:UTF8.self))")
        }
    }

    private let stableKeyIDs = ["draft.key.q", "draft.key.a", "draft.key.z", "draft.space", "draft.backspace",
                                "draft.mode","draft.symbols","draft.comma","draft.period","draft.return","draft.bottomRow"]
    private let fixedRegionIDs = ["draft.keyboardRoot", "draft.candidateRegion", "draft.toolbarRegion", "draft.keyGrid"]
    private let toolbarControlIDs = ["draft.modeControl", "draft.languages", "draft.tone", "draft.translate"]
    private let translationControlIDs = ["draft.languages", "draft.tone", "draft.translate"]
    private func isHostEditing(in app: XCUIApplication) -> Bool { app.buttons["draft.aiMode"].exists }
    private func assertHostTranslationControlsHidden(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["draft.aiMode"].exists, "This check requires an explicit Host mode choice.")
        for id in translationControlIDs {
            XCTAssertFalse(app.buttons[id].exists, "Direct editing must hide translation controls: \(id)")
        }
    }
    private func visibleToolbarControlIDs(in app: XCUIApplication) -> [String] {
        isHostEditing(in: app) ? ["draft.modeControl"] : toolbarControlIDs
    }
    private func layoutElement(_ id: String, in app: XCUIApplication) -> XCUIElement {
        if id == "draft.modeControl" {
            return app.buttons["draft.hostMode"].exists ? app.buttons["draft.hostMode"] : app.buttons["draft.aiMode"]
        }
        if id == "draft.bottomRow" { return app.descendants(matching:.any).matching(identifier:id).firstMatch }
        if fixedRegionIDs.contains(id) || id == "draft.compositionSlot" { return app.otherElements[id] }
        return app.buttons[id]
    }
    private func editingKeyFrames(in app: XCUIApplication) -> [String: CGRect] {
        Dictionary(uniqueKeysWithValues: (fixedRegionIDs + visibleToolbarControlIDs(in: app) + stableKeyIDs).map { id in
            let element = layoutElement(id, in: app)
            if !element.exists {
                let alternatives = app.descendants(matching:.any).matching(identifier:id)
                print("V075_MISSING_REGION_AX_DIAGNOSTIC_PUBLIC id=\(id) anyTypeCount=\(alternatives.count) app=\(app.debugDescription)")
                attach(app,name:"v075-missing-region-AX-public-fixture-no-model")
            }
            XCTAssertTrue(element.exists, "Actual fixed-layout region/control is missing: \(id)")
            XCTAssertGreaterThan(element.frame.width, 0, "Actual frame must be measurable: \(id)")
            XCTAssertGreaterThan(element.frame.height, 0, "Actual frame must be measurable: \(id)")
            return (id, element.frame)
        })
    }
    private func assertStableKeys(_ original: [String: CGRect], in app: XCUIApplication, state: String) {
        recordAndAssertLayout(original, in: app, state: state)
    }
    private func recordAndAssertLayout(_ original: [String: CGRect], in app: XCUIApplication,
                                      state: String, includeKeys: Bool = true) {
        let hostEditing = isHostEditing(in: app)
        if hostEditing { assertHostTranslationControlsHidden(in: app) }
        let ids = fixedRegionIDs + visibleToolbarControlIDs(in: app) + (includeKeys ? stableKeyIDs : [])
        var measured: [String: [Double]] = [:]
        var baseline: [String: [Double]] = [:]
        var deltas: [String: [Double]] = [:]
        var largestDelta: CGFloat = 0
        var missing: [String] = []
        func rect(_ frame: CGRect) -> [Double] { [Double(frame.minX), Double(frame.minY), Double(frame.width), Double(frame.height)] }
        for id in ids {
            guard let before = original[id] else { XCTFail("Missing baseline frame: \(id)"); continue }
            let element = layoutElement(id, in: app)
            guard element.exists else { missing.append(id); continue }
            let after = element.frame
            baseline[id] = rect(before); measured[id] = rect(after)
            let differences = [after.minX - before.minX, after.minY - before.minY,
                               after.width - before.width, after.height - before.height]
            deltas[id] = differences.map(Double.init)
            for delta in differences { largestDelta = max(largestDelta, abs(delta)) }
        }
        let toolbarButton = app.buttons["draft.languages"]
        let record: [String: Any] = [
            "scope":"Actual Simulator Keyboard Extension; public local input; no model/physical-device acceptance",
            "state":state, "baseline":baseline, "measured":measured, "deltasXYWidthHeightPoints":deltas,
            "maxDeltaPoints":Double(largestDelta), "tolerancePoints":0.01, "missing":missing,
            "actualToolbarButton":toolbarButton.exists ? rect(toolbarButton.frame) : [],
            "translationControlMeasurement":hostEditing ? "HIDDEN_BY_HOST_MODE_NOT_MEASURED" : "ACTUAL_VISIBLE_AI_TOOLBAR_CONTROLS",
            "toolbarFrameMeasurement":"ACTUAL_FIXED_TOOLBAR_REGION_IN_EVERY_MODE",
            "keyMeasurement":includeKeys ? "actual visible key frames" : "NOT_MEASURED_OVERLAY_KEYS_ARE_HIDDEN"
        ]
        if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
            print("V076_FIXED_LAYOUT_PUBLIC \(String(decoding: data, as: UTF8.self))")
        }
        XCTAssertTrue(missing.isEmpty, "Fixed regions/visible controls cannot silently disappear: \(missing)")
        for (id, differences) in deltas {
            for delta in differences {
                XCTAssertLessThanOrEqual(abs(delta), 0.01, "Actual geometry changed in \(state): \(id), baseline=\(baseline[id] ?? []), measured=\(measured[id] ?? [])")
            }
        }
        if let root = original["draft.keyboardRoot"], let candidate = original["draft.candidateRegion"],
           let toolbar = original["draft.toolbarRegion"], let grid = original["draft.keyGrid"] {
            XCTAssertLessThan(candidate.minY, toolbar.minY, "Candidate region must precede toolbar.")
            XCTAssertLessThanOrEqual(candidate.maxY, toolbar.minY + 0.01)
            XCTAssertLessThanOrEqual(toolbar.maxY, grid.minY + 0.01)
            XCTAssertTrue(root.insetBy(dx: -0.01, dy: -0.01).contains(candidate))
            XCTAssertTrue(root.insetBy(dx: -0.01, dy: -0.01).contains(toolbar))
            XCTAssertTrue(root.insetBy(dx: -0.01, dy: -0.01).contains(grid))
        }
    }
    private func assertCandidateRowHasNoActions(in app: XCUIApplication) {
        let row = app.otherElements["draft.candidateRegion"]
        for id in ["draft.previousCandidates", "draft.nextCandidates", "draft.clear", "draft.cursorLeft",
                   "draft.cursorRight", "draft.hostRebind", "draft.undoCandidate"] {
            XCTAssertFalse(row.buttons[id].exists, "Only candidates and the expansion control belong in the top row: \(id)")
        }
        XCTAssertFalse(row.staticTexts["draft.composition"].exists, "Pinyin belongs in the fixed toolbar slot.")
        XCTAssertTrue(row.buttons["draft.expandCandidates"].exists)
    }
    @discardableResult private func assertCompositionInToolbar(in app: XCUIApplication, state:String = "geometry",
                                                              baseline:CGRect? = nil) -> CGRect? {
        let slot = app.descendants(matching:.any).matching(identifier:"draft.compositionSlot").firstMatch
        let toolbar = app.otherElements["draft.toolbarRegion"].frame
        let composition = app.staticTexts["draft.composition"]
        XCTAssertTrue(composition.exists)
        XCTAssertGreaterThanOrEqual(composition.frame.midY,toolbar.minY)
        XCTAssertLessThanOrEqual(composition.frame.midY,toolbar.maxY)
        let rawSlot = slot.exists ? slot.frame : nil
        let measurable = rawSlot.map { $0.width > 0 && $0.height > 0 &&
            toolbar.insetBy(dx:-0.01,dy:-0.01).contains($0) } ?? false
        func rect(_ f:CGRect) -> [Double] { [Double(f.minX),Double(f.minY),Double(f.width),Double(f.height)] }
        let differences = measurable && baseline != nil ? [rawSlot!.minX-baseline!.minX,rawSlot!.minY-baseline!.minY,
            rawSlot!.width-baseline!.width,rawSlot!.height-baseline!.height] : []
        let record:[String:Any] = ["scope":"Actual Simulator composition AX content. Empty containers may expose a zero-height ScrollView, not the fixed SwiftUI slot bounds.",
            "state":state,"slotAXExists":slot.exists,"slotAXRole":slot.exists ? Int(slot.elementType.rawValue) : -1,
            "slotRawAXFrame":rawSlot.map(rect) ?? [],"pinyinActualAXFrame":rect(composition.frame),
            "toolbar":rect(toolbar),"slotMeasurement":measurable ? "ACTUAL_POSITIVE_FRAME_INSIDE_TOOLBAR" : "NOT_MEASURED_FIXED_SLOT_NOT_AX_EXPOSED",
            "baseline":baseline.map(rect) ?? [],"deltasXYWidthHeightPoints":differences.map(Double.init)]
        if let data = try? JSONSerialization.data(withJSONObject:record,options:[.sortedKeys]) {
            print("V075_COMPOSITION_AX_PUBLIC \(String(decoding:data,as:UTF8.self))")
        }
        for delta in differences { XCTAssertLessThanOrEqual(abs(delta),0.01) }
        return measurable ? rawSlot : nil
    }
    private func recordCandidateLeading(in app: XCUIApplication, state: String) {
        let candidate = app.buttons["draft.candidate.0"]
        XCTAssertTrue(candidate.exists && candidate.isHittable)
        guard candidate.exists else { return }
        let root = app.otherElements["draft.keyboardRoot"].frame
        let row = app.otherElements["draft.candidateRegion"].frame
        let frame = candidate.frame
        func rect(_ f: CGRect) -> [Double] { [Double(f.minX),Double(f.minY),Double(f.width),Double(f.height)] }
        let record: [String: Any] = ["scope":"Actual Simulator Extension visible first candidate; AX frame, not a numeric touch-area proof",
            "state":state, "candidateLabel":candidate.label, "candidateButtonAXFrame":rect(frame),
            "root":rect(root), "row":rect(row), "leftFromRootPoints":Double(frame.minX-root.minX),
            "targetLeftRangePoints":[8,12], "actualCandidateHittable":candidate.isHittable]
        if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
            print("V075_CANDIDATE_LEADING_PUBLIC \(String(decoding:data,as:UTF8.self))")
        }
        XCTAssertGreaterThanOrEqual(frame.minX-root.minX,8)
        XCTAssertLessThanOrEqual(frame.minX-root.minX,12)
        XCTAssertTrue(row.insetBy(dx: -0.01, dy: -0.01).contains(frame))
    }
    private struct VisibleCandidateSnapshot {
        let identifier: String
        let label: String
        let frame: CGRect
    }
    private func visibleCandidates(ids:[String], inside viewportFrame:CGRect, in app:XCUIApplication) -> [VisibleCandidateSnapshot] {
        return ids.compactMap { id in
            let element = app.buttons[id]
            guard element.exists else { return nil }
            let f = element.frame
            guard f.width > 0 && f.height > 0 && viewportFrame.contains(CGPoint(x:f.midX,y:f.midY)) && element.isHittable else { return nil }
            // Bind by original global identifier, never dynamic LazyHStack AX
            // index. Copy values before the next real scroll gesture.
            return VisibleCandidateSnapshot(identifier:id,label:element.label,frame:f)
        }
    }
    private func drag(from:CGPoint,to:CGPoint,in app:XCUIApplication) {
        let origin = app.coordinate(withNormalizedOffset:.init(dx:0,dy:0))
        let start = origin.withOffset(.init(dx:from.x-app.frame.minX,dy:from.y-app.frame.minY))
        let finish = origin.withOffset(.init(dx:to.x-app.frame.minX,dy:to.y-app.frame.minY))
        start.press(forDuration:0.05,thenDragTo:finish)
    }
    private func recordVisibleGesture(scrollAXFrame:CGRect,container:CGRect,visibleViewport:CGRect,
                                      from:CGPoint,to:CGPoint,state:String) {
        func rect(_ f:CGRect) -> [Double] { [Double(f.minX),Double(f.minY),Double(f.width),Double(f.height)] }
        let record:[String:Any] = ["scope":"Actual Simulator Extension measured fixed container and real gesture endpoints; ScrollView AX content bounds are recorded but not trusted as the visible viewport",
            "state":state,"scrollViewRawAXFrame":rect(scrollAXFrame),"actualFixedContainer":rect(container),
            "visibleGestureArea":rect(visibleViewport),"from":[Double(from.x),Double(from.y)],"to":[Double(to.x),Double(to.y)]]
        if let data = try? JSONSerialization.data(withJSONObject:record,options:[.sortedKeys]) {
            print("V075_ACTUAL_GESTURE_PUBLIC \(String(decoding:data,as:UTF8.self))")
        }
    }
    private func recordCandidateScroll(before: [VisibleCandidateSnapshot], after: [VisibleCandidateSnapshot], state: String) {
        func snapshot(_ item: VisibleCandidateSnapshot) -> [String:Any] {
            ["identifier":item.identifier,"label":item.label,
             "AXFrame":[Double(item.frame.minX),Double(item.frame.minY),Double(item.frame.width),Double(item.frame.height)]]
        }
        let record: [String: Any] = ["scope":"Actual Simulator Extension gesture and immutable targeted visible global candidate snapshots, not enumeration of the entire row; no model/phone acceptance",
            "state":state,"before":before.map(snapshot),"after":after.map(snapshot),
            "beforeVisibleIDs":before.map(\.identifier), "afterVisibleIDs":after.map(\.identifier)]
        if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
            print("V075_CANDIDATE_SCROLL_PUBLIC \(String(decoding:data,as:UTF8.self))")
        }
    }
    private func openCandidatePanel(in app: XCUIApplication) {
        if !app.otherElements["draft.candidatesOverlay"].exists { tap("draft.expandCandidates",in:app) }
        XCTAssertTrue(app.otherElements["draft.candidatesOverlay"].waitForExistence(timeout:5))
        XCTAssertEqual(app.buttons["draft.expandCandidates"].value as? String,"收起")
        assertCandidateRowHasNoActions(in:app)
    }
    private func clearOwnedPublicDraftUsingPanel(in app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["draft.source"].exists || app.staticTexts["draft.composition"].exists,
            "This helper only acts on the public draft just created by its test.")
        openCandidatePanel(in:app)
        tap("draft.clear",in:app)
        XCTAssertFalse(app.otherElements["draft.candidatesOverlay"].exists)
    }
    private func recordCoveredKey(in app: XCUIApplication, state: String) {
        let q = app.buttons["draft.key.q"]
        let exists = q.exists
        let enabled = exists && q.isEnabled
        let record: [String: Any] = ["scope":"Actual Simulator Extension covered key; enumeration/hittability alone is not proof of ability to type",
            "state":state, "qExistsInAccessibilityEnumeration":exists,
            "qIsEnabled":enabled, "qIsHittable":exists && q.isHittable,
            "hiddenKeyFrameMeasurement":"NOT_MEASURED_NOT_A_VISIBLE_LAYOUT_CONTROL"]
        if let data = try? JSONSerialization.data(withJSONObject:record,options:[.sortedKeys]) {
            print("V075_OVERLAY_INTERACTION_PUBLIC \(String(decoding:data,as:UTF8.self))")
        }
        XCTAssertFalse(enabled,"Covered QWERTY keys must remain disabled.")
    }

    private func assertNoCoaching(in app: XCUIApplication) {
        for text in ["直接输入拼音并选择中文候选；翻译前不会改动聊天输入框。",
                     "翻译输入 输入拼音，选词后翻译", "输入拼音，选词后翻译", "中文候选词"] {
            XCTAssertFalse(app.staticTexts[text].exists, "Routine coaching/placeholder must not remain visible: \(text)")
        }
        XCTAssertFalse(app.staticTexts["draft.state"].exists)
        XCTAssertFalse(app.staticTexts["draft.notice"].exists, "This public happy-path flow has no important warning to display.")
    }
    private func assertEmptyAI(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["draft.hostMode"].exists)
        XCTAssertFalse(app.staticTexts["draft.source"].exists)
        XCTAssertFalse(app.staticTexts["draft.composition"].exists)
        if app.buttons["draft.clear"].exists {
            print("V075_IDLE_CLEAR_AX_DIAGNOSTIC_PUBLIC \(app.debugDescription)")
            attach(app, name: "v075-idle-clear-AX-regression-public-no-model")
        }
        XCTAssertFalse(app.buttons["draft.clear"].exists)
        assertNoCoaching(in: app)
    }

    private func simulatorOnly() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Simulator local Keyboard Extension checks only; never install a physical UI Runner for this suite.")
        #endif
    }
    private func startKeyboard() -> XCUIApplication {
        let app = XCUIApplication(); app.launch()
        dismissKnownSimulatorContainerWarning(in: app)
        registerSimulatorKeyboardWithoutFullAccess()
        app.terminate(); app.launch()
        dismissKnownSimulatorContainerWarning(in: app)
        let lab = app.buttons["send.keyboardLab"]
        XCTAssertTrue(lab.waitForExistence(timeout: 5))
        for _ in 0..<4 {
            if lab.isHittable { break }
            app.swipeUp()
        }
        tap("send.keyboardLab", in: app)
        let host = app.textViews["lab.input"]
        XCTAssertTrue(host.waitForExistence(timeout: 5)); assertValue(originalHost, in: host); host.tap()
        activateKeyboard(in: app)
        XCTAssertFalse(app.buttons["draft.ackClear"].exists, "Do not discard an unverified insertion fence.")
        XCTAssertFalse(app.buttons["draft.hostAckInserted"].exists, "Do not discard an unverified host write.")
        XCTAssertFalse(app.buttons["draft.conflictKeep"].exists, "Do not resolve draft conflicts by deleting data.")
        if app.buttons["draft.aiMode"].exists { tap("draft.aiMode", in: app) }
        if app.buttons["draft.closeLanguages"].exists { tap("draft.closeLanguages", in: app) }
        if app.staticTexts["draft.composition"].exists &&
            ["n","nihao","shi"].contains(app.staticTexts["draft.composition"].label) &&
            !app.staticTexts["draft.source"].exists && host.value as? String == originalHost {
            let ownPublicComposition = app.staticTexts["draft.composition"].label
            print("V075_UNDO_ONLY_OWN_PUBLIC_COMPOSITION_WITH_REAL_BACKSPACE_NO_DATA_CLEAR \(ownPublicComposition)")
            for _ in ownPublicComposition { tap("draft.backspace", in: app) }
        }
        // Any other existing draft remains untouched and fails assertEmptyAI.
        if app.buttons["draft.symbols"].label == "ABC" { tap("draft.symbols", in: app) }
        setEnglish(false, in: app)
        XCTAssertTrue(app.buttons["draft.hostMode"].exists)
        assertEmptyAI(in: app)
        return app
    }
    /// An unsigned Simulator build cannot resolve the production App Group.
    /// This exact startup warning is expected for the local/no-Full-Access route;
    /// any other alert remains visible and fails the test instead of being hidden.
    private func dismissKnownSimulatorContainerWarning(in app: XCUIApplication) {
        #if targetEnvironment(simulator)
        guard app.alerts.firstMatch.waitForExistence(timeout: 3) else { return }
        let knownMessage = "共享容器不可用。请检查 App Group 签名；键盘需允许完全访问。"
        func isExactlyKnownWarning(_ alert: XCUIElement) -> Bool {
            alert.exists && alert.staticTexts["操作提示"].exists && alert.staticTexts[knownMessage].exists &&
                alert.buttons["知道了"].exists && alert.buttons.count == 1
        }
        // The previous large-device recording shows this exact warning gone
        // after the tap while the 3s keyed-alert expectation still timed out.
        // Re-query the current alert and allow 8s for snapshot/animation settling.
        // At most one identical reappearance may be dismissed; never any other
        // permission, account, container or product error dialog.
        let dismissalDeadline = Date().addingTimeInterval(8)
        for attempt in 0..<2 {
            let alert = app.alerts.firstMatch
            guard alert.exists else {
                print("V072_UNSIGNED_SIMULATOR_EXPECTED_APP_GROUP_WARNING_DISMISSED_LOCAL_ONLY")
                return
            }
            guard isExactlyKnownWarning(alert) else {
                XCTFail("Unexpected startup alert; only the exact unsigned-Simulator App Group warning may be dismissed.")
                return
            }
            alert.buttons["知道了"].tap()
            let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.alerts.firstMatch)
            let outcome = XCTWaiter.wait(for: [hidden], timeout: max(0, dismissalDeadline.timeIntervalSinceNow))
            let current = app.alerts.firstMatch
            if !current.exists {
                print("V072_UNSIGNED_SIMULATOR_EXPECTED_APP_GROUP_WARNING_DISMISSED_LOCAL_ONLY attempt=\(attempt + 1) waiter=\(outcome.rawValue)")
                return
            }
            guard isExactlyKnownWarning(current) else {
                XCTFail("A different alert appeared; it must remain visible rather than being dismissed by the Simulator helper.")
                return
            }
        }
        XCTFail("The exact unsigned-Simulator warning did not stay dismissed after two bounded attempts.")
        #endif
    }
    private func tap(_ id: String, in app: XCUIApplication) {
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 5) && button.isHittable, "Missing or clipped real control: \(id)")
        button.tap()
        let modeAction: String?
        switch id {
        case "draft.hostMode": modeAction = "draft.chooseHostMode"
        case "draft.aiMode": modeAction = "draft.chooseAIMode"
        default: modeAction = nil
        }
        if let modeAction {
            let choice = app.buttons[modeAction]
            XCTAssertTrue(choice.waitForExistence(timeout: 5) && choice.isHittable, "Missing or clipped real mode action: \(modeAction)")
            choice.tap()
        }
    }
    private func typePinyin(_ value: String, in app: XCUIApplication) {
        for character in value { tap("draft.key.\(character)", in: app) }
    }
    private func setEnglish(_ value: Bool, in app: XCUIApplication) {
        if (app.buttons["draft.mode"].label == "EN") != value { tap("draft.mode", in: app) }
        XCTAssertEqual(app.buttons["draft.mode"].label, value ? "EN" : "中")
    }
    private func assertLabel(_ expected: String, at id: String, in app: XCUIApplication) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", expected), object: app.staticTexts[id])
        XCTAssertEqual(XCTWaiter.wait(for: [e], timeout: 5), .completed)
    }
    private func assertValue(_ expected: String, in element: XCUIElement) {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [e], timeout: 5), .completed)
    }
    private func assertSingleInsertion(_ fragment: String, after: String, before: String) {
        XCTAssertEqual(after.count, before.count + fragment.count)
        XCTAssertTrue(after.contains(fragment))
        guard let range = after.range(of: fragment) else { return }
        var removed = after; removed.removeSubrange(range)
        XCTAssertEqual(removed, before, "Insertion must preserve all pre-existing host content.")
    }
    private func attach(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func activateKeyboard(in app: XCUIApplication) {
        if app.buttons["draft.languages"].waitForExistence(timeout: 2) { return }
        let globe = ["keyboard.globe", "下一个键盘", "Next keyboard"].map { app.buttons[$0] }.first { $0.exists && $0.isHittable }
        XCTAssertNotNil(globe)
        globe?.press(forDuration: 1)
        let ai = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "AI Translate")).firstMatch
        XCTAssertTrue(ai.waitForExistence(timeout: 5)); ai.tap()
        XCTAssertTrue(app.buttons["draft.key.n"].waitForExistence(timeout: 10))
    }
    private func registerSimulatorKeyboardWithoutFullAccess() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences"); settings.launch()
        func cell(_ labels: [String]) -> XCUIElement? {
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
        func tapCell(_ labels: [String]) {
            for _ in 0..<7 {
                if let item = cell(labels) { item.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap(); return }
                settings.swipeUp()
            }
            XCTFail("Simulator Settings cell unavailable: \(labels.joined(separator: "/"))")
        }
        for _ in 0..<6 {
            if cell(["通用", "General"]) != nil { break }
            let back = settings.navigationBars.buttons.firstMatch
            if !back.exists || !back.isHittable { break }
            back.tap()
        }
        tapCell(["通用", "General"])
        tapCell(["键盘", "Keyboard"])
        tapCell(["KEYBOARDS", "Keyboards", "键盘"])
        let installedLabels = ["译键 - AI翻译键盘 — 译键", "TransKey Keyboard — TransKey",
                               "com.sanj.transkey.keyboard", "译键 - AI翻译键盘", "TransKey Keyboard",
                               "译键", "TransKey", "AI Translate — AI Chat Translator",
                               "AI Translate", "AI Chat Translator"]
        if cell(installedLabels) == nil {
            tapCell(["添加新键盘…", "添加新键盘", "Add New Keyboard…", "Add New Keyboard..."])
            tapCell(["译键", "TransKey", "译键 - AI翻译键盘", "TransKey Keyboard", "AI Chat Translator", "AI Translate"])
        }
        tapCell(installedLabels)
        let access = settings.switches.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "完全访问", "Full Access")).firstMatch
        XCTAssertTrue(access.waitForExistence(timeout: 4))
        if access.value as? String == "1" { access.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap() }
        XCTAssertEqual(access.value as? String, "0", "No model/network access is needed for these local UI checks.")
    }
}
