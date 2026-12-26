import XCTest
import UIKit
import UniformTypeIdentifiers

/// Actual Simulator Keyboard Extension keys and Apple's system paste control.
/// No injected proxy, draft, document ID, translation result or model request.
/// This case must never install a physical Runner or send a chat message.
@MainActor final class KeyboardV084UXUITests: XCTestCase {
    private let app = XCUIApplication()
    private let originalHost = "今天晚上一起吃饭吗？"
    private let publicMessage = "สวัสดี"
    private var originalFullAccess: Bool?
    private var wroteClipboardFixture = false
    private let letterFrameIDs = ["draft.key.q", "draft.key.a", "draft.key.z", "draft.backspace",
                                  "draft.mode", "draft.symbols", "draft.comma", "draft.space", "draft.openSymbols", "draft.return"]

    #if AICT_INLINE_HOST_FIXTURE
    func testBuild72ActualKeyboardReplacesWithOneTapWithoutPreview() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard(configureKeyboard: false, expectedMode: nil)
        try setEnglish(false)
        let select = app.buttons["lab.selectAll"]
        try waitForTap(select, name: "select the public lab text")
        select.tap()
        try tap("draft.backspace")
        XCTAssertEqual(host.value as? String ?? "", "")
        for letter in "nihao" { try tap("draft.key.\(letter)") }
        let candidate = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                          "draft.candidate.", "你好")).firstMatch
        try waitForTap(candidate, name: "confirmed Chinese word")
        candidate.tap()
        XCTAssertEqual(host.value as? String, "你好")

        // Exercise the actual host caret. The offline fixture deliberately
        // delays its result so this test can verify the original while waiting.
        host.coordinate(withNormalizedOffset: .init(dx: 0.045, dy: 0.08)).tap()
        try tap("draft.translate")
        XCTAssertEqual(host.value as? String, "你好")
        attach("build72-original-while-waiting")
        let replaced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "สวัสดี"), object: host)
        XCTAssertEqual(XCTWaiter.wait(for: [replaced], timeout: 15), .completed)
        XCTAssertFalse(element("inline.preview").exists)
        XCTAssertFalse(app.buttons["确认替换"].exists)
        XCTAssertTrue(app.buttons["draft.key.n"].exists)
        attach("build72-directly-replaced")
    }
    #endif

    func testBuild73ActualLongHoldsDeleteAcrossClippedContext() throws {
        app.launchArguments.append("--aict-qa-hold-fixtures")
        let host = try preparePublicKeyboard(configureKeyboard: false, expectedMode: nil)
        let fill = app.buttons["lab.holdFixture"], key = app.buttons["draft.backspace"]
        for (count, duration) in [(50, 5.0), (100, 8.0), (500, 31.0), (1000, 60.0)] {
            try waitForTap(fill, name: "load public held-delete text")
            fill.tap()
            let original = try XCTUnwrap(host.value as? String)
            XCTAssertEqual(original.count, count + 2)
            try waitForTap(key, name: "actual Backspace")
            key.press(forDuration: duration)
            XCTAssertEqual(host.value as? String, "保留")
            XCTAssertTrue(key.exists)
            print("BUILD73_REAL_HOLD_PUBLIC length=\(count) retainedSuffix=true")
        }
        fill.tap()
        key.press(forDuration: 1.1)
        let remaining = try XCTUnwrap(host.value as? String)
        XCTAssertLessThan(remaining.count, 1002)
        XCTAssertGreaterThan(remaining.count, 2)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(host.value as? String, remaining)
    }

    func testBuild73HeldBackspaceClearsOnlyPendingSpelling() throws {
        let host = try preparePublicKeyboard(configureKeyboard: false, expectedMode: nil)
        try setEnglish(false)
        for character in "nihao" { try tap("draft.key.\(character)") }
        XCTAssertTrue(app.buttons["draft.candidate.0"].exists)
        app.buttons["draft.backspace"].press(forDuration: 1.5)
        XCTAssertEqual(host.value as? String, originalHost)
        XCTAssertFalse(element("draft.composition").exists)
        XCTAssertTrue(app.buttons["draft.key.n"].exists)
    }

    func testBuild73ActualKeyboardRetainsLongSpellingAndStaysVisible() throws {
        let host = try preparePublicKeyboard(configureKeyboard: false, expectedMode: nil)
        try setEnglish(false)
        let select = app.buttons["lab.selectAll"]
        try waitForTap(select, name: "select public fixture")
        select.tap(); try tap("draft.backspace")
        let pattern = String(String(repeating: "zbbsnsnsnsjsjisnnshhshsbbb", count: 15).prefix(320))
        let keys = Dictionary(uniqueKeysWithValues: Set(pattern).map { ($0, app.buttons["draft.key.\($0)"]) })
        for (index, character) in pattern.enumerated() {
            try XCTUnwrap(keys[character]).tap()
            if [10, 20, 40, 80, 160, 320].contains(index + 1) {
                XCTAssertTrue(app.buttons["draft.key.n"].exists)
                print("BUILD73_REAL_PINYIN_PUBLIC length=\(index + 1) keyboardVisible=true")
            }
        }
        XCTAssertEqual(app.buttons["draft.return"].label, "原样")
        XCTAssertFalse(app.buttons["draft.candidate.0"].exists)
        try tap("draft.return")
        XCTAssertEqual(host.value as? String, pattern)
        XCTAssertTrue(app.buttons["draft.key.n"].exists)
        attach("build73-long-pinyin-retained")
    }

    func testBuild75ActualKeyboardCommitsNishisheiWithoutExiting() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard(expectedMode: nil)
        try setEnglish(false)
        let select = app.buttons["lab.selectAll"]
        try waitForTap(select, name: "select public fixture")
        select.tap()
        try tap("draft.backspace")
        for letter in "nishishei" { try tap("draft.key.\(letter)") }
        XCTAssertTrue(app.buttons["draft.key.n"].exists)
        let candidate = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                          "draft.candidate.", "你是谁")).firstMatch
        try waitForTap(candidate, name: "full Chinese candidate")
        candidate.tap()
        XCTAssertEqual(host.value as? String, "你是谁")
        XCTAssertTrue(app.buttons["draft.key.n"].exists)
    }

    func testBuild69ToolbarPasteWritesLiteralTextAndStaysInSendingKeyboard() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard(expectedMode: nil)
        host.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.8)).tap()
        writePublicClipboard("nihao")
        try tap("draft.paste")
        let allow = NSPredicate(format: "label IN %@", ["Allow Paste", "允许粘贴"])
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let systemAllow = springboard.buttons.matching(allow).firstMatch
        let hostAllow = app.alerts.buttons.matching(allow).firstMatch
        if systemAllow.waitForExistence(timeout: 2) { systemAllow.tap() }
        else if hostAllow.exists { hostAllow.tap() }

        let expected = NSPredicate(format: "value == %@", originalHost + "nihao")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expected, object: host)], timeout: 6), .completed)
        XCTAssertTrue(app.buttons["draft.key.n"].exists)
        XCTAssertFalse(element("quickReceive.panel").exists)
        XCTAssertFalse(element("draft.composition").exists)
        XCTAssertEqual(app.buttons["draft.translate"].label, "发送翻译")
        attach("build69-plain-paste-no-translation")
    }

    func testHostReturnAndTemporaryEditingThroughActualExtension() throws {
        defer { cleanUpOwnFixture() }
        app.launchArguments.append("--aict-qa-host-send-return")
        let host = try preparePublicKeyboard(knownRetryComposition: "nihao")
        try setEnglish(false)
        XCTAssertEqual(app.buttons["draft.return"].label, "发送")
        attach("build41-host-send-trait-simulator")
        try tap("draft.return")
        XCTAssertEqual(app.staticTexts["lab.returnCount"].label, "1")
        assertHostUnchanged(host)

        for letter in "nihao" { try tap("draft.key.\(letter)") }
        XCTAssertEqual(app.buttons["draft.return"].label, "换行")
        try pressAlternate("draft.hostDelete")
        let undo = app.buttons["draft.undoHostInsert"]
        XCTAssertTrue(undo.waitForExistence(timeout: 4))
        XCTAssertFalse(undo.isEnabled)
        attach("build41-host-edit-options-simulator")
        try tap("draft.startHostEdit")
        XCTAssertEqual(app.buttons["draft.return"].label, "发送")
        try tap("draft.comma")
        let edited = try XCTUnwrap(host.value as? String)
        XCTAssertEqual(edited.replacingOccurrences(of: "，", with: ""), originalHost)
        XCTAssertEqual(edited.filter { $0 == "，" }.count, 1)
        try tap("draft.backspace")
        assertHostUnchanged(host)
        try tap("draft.finishHostEdit")
        XCTAssertTrue(app.buttons["draft.hostMode"].exists)
        XCTAssertEqual(element("draft.composition").label, "nihao")
        XCTAssertEqual(app.staticTexts["lab.returnCount"].label, "1")
        for _ in "nihao" { try tap("draft.backspace") }
        XCTAssertFalse(element("draft.composition").exists)
    }

    func testSogouStyleKeysAndAlternateActionsInActualExtension() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard()
        try setEnglish(false)
        let baseline = try letterFrames()
        let footer = ["draft.openSymbols", "draft.symbols", "draft.comma", "draft.space", "draft.mode", "draft.return"]
        let footerFrames = footer.map { app.buttons[$0].frame }
        XCTAssertEqual(footerFrames, footerFrames.sorted { $0.minX < $1.minX })
        XCTAssertEqual(Set(footerFrames.map(\.minY)).count, 1)
        for (left, right) in zip(footerFrames, footerFrames.dropFirst()) {
            XCTAssertLessThanOrEqual(left.maxX, right.minX + 0.25)
        }
        XCTAssertEqual(footerFrames[3].width, footerFrames.map(\.width).max())
        attach("short-keycaps-simulator-ai-letters")

        for letter in "nihao" { try tap("draft.key.\(letter)") }
        try tap("draft.expandCandidates")
        XCTAssertTrue(element("draft.candidatesOverlay").exists)
        attach("build40-actual-simulator-expanded-pinyin")
        let candidate = app.buttons["draft.expandedCandidate.0"]
        XCTAssertEqual(candidate.label, "你好")
        candidate.tap()
        try assertDraft("你好")
        try pressAlternate("draft.key.q")
        try pressAlternate("draft.key.m")
        try assertDraft("你好1。")
        try setEnglish(true)
        try tap("draft.shift")
        XCTAssertEqual(app.buttons["draft.key.q"].label, "Q")
        try tap("draft.key.q")
        try pressAlternate("draft.key.q")
        try assertDraft("你好1。Q1")
        try tap("draft.shift")
        try tap("draft.emojiToolbar")
        XCTAssertTrue(element("draft.emojiPanel").exists)
        attach("build40-actual-simulator-emoji")
        try tap("draft.emoji.😊")
        try assertDraft("你好1。Q1😊")
        assertHostUnchanged(host)
        try tap("draft.closeEmoji")

        try tap("draft.openSymbols")
        XCTAssertTrue(app.buttons["draft.character.÷"].exists)
        XCTAssertFalse(app.buttons["draft.mode"].exists)
        attach("short-keycaps-simulator-symbols")
        try tap("draft.symbolPage")
        XCTAssertTrue(app.buttons["draft.character.0"].exists)
        XCTAssertFalse(app.buttons["draft.mode"].exists)
        attach("short-keycaps-simulator-numbers")
        XCTAssertEqual(app.buttons["draft.space"].label, "空格")
        try tap("draft.space")
        try assertDraft("你好1。Q1😊 ")
        try tap("draft.backspace")
        try assertDraft("你好1。Q1😊")
        try tap("draft.symbolPage")
        XCTAssertTrue(app.buttons["draft.character.÷"].exists)
        try tap("draft.symbols")
        try tap("draft.symbols")
        XCTAssertTrue(app.buttons["draft.character.0"].exists)
        XCTAssertFalse(app.buttons["draft.mode"].exists)
        try tap("draft.symbols")
        XCTAssertEqual(app.buttons["draft.mode"].value as? String, "英文")
        try assertLetterFrames(baseline, state: "letters-after-symbol-and-number-pages")

        try chooseMode("draft.chooseHostMode", label: "直接输入")
        try assertLetterFrames(baseline, state: "direct-shares-identical-keys")
        attach("build40-actual-simulator-direct-letters")
        try pressAlternate("draft.comma")
        let direct = try XCTUnwrap(host.value as? String)
        XCTAssertEqual(direct.replacingOccurrences(of: ".", with: ""), originalHost)
        XCTAssertEqual(direct.filter { $0 == "." }.count, 1)
        try tap("draft.backspace")
        assertHostUnchanged(host)
        try chooseMode("draft.chooseAIMode", label: "翻译输入")
        try assertDraft("你好1。Q1😊")
        try tap("draft.expandCandidates"); try tap("draft.clear")
        try assertDraft("")
    }

    /// Capture-only historical comparison. Success means that the OLD bug was
    /// observed; it must never count as the current fix's acceptance result.
    func testHistoricalV083NumericBaseline_PublicOnly() throws {
        guard ProcessInfo.processInfo.environment["AICT_V084_BASELINE"] == "v083-before" else {
            throw XCTSkip("Historical capture only; requires the explicit old-App baseline run, not normal acceptance.")
        }
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard()
        try tap("draft.symbols")
        XCTAssertEqual(app.buttons["draft.symbols"].label, "ABC")
        var frames: [String: CGRect] = [:]
        for digit in "1234567890" {
            let id = "draft.character.\(digit)", key = app.buttons["draft.character.\(digit)"]
            XCTAssertTrue(key.exists)
            let frame = key.frame
            guard frame.width > 0 && frame.height > 0 else { throw FixtureError.geometryUnavailable }
            frames[id] = frame
        }
        let one = try XCTUnwrap(frames["draft.character.1"])
        let eight = try XCTUnwrap(frames["draft.character.8"])
        let nine = try XCTUnwrap(frames["draft.character.9"])
        let zero = try XCTUnwrap(frames["draft.character.0"])
        XCTAssertEqual(one.minY, eight.minY, accuracy: 0.01)
        XCTAssertGreaterThan(nine.minY, one.minY, "This capture must show the historical eight-column bug, not the fixed current layout.")
        XCTAssertGreaterThan(zero.minY, one.minY)
        XCTAssertEqual(nine.minY, zero.minY, accuracy: 0.01)
        assertHostUnchanged(host)
        attach("v084-BEFORE-actual-v083-eight-column-number-bug-BASELINE_ONLY")
        let encoded = try JSONSerialization.data(withJSONObject: [
            "scope":"Historical 0.8.3 actual Simulator Extension; BASELINE_BUG_NOT_FIX_PASS NOT_PHONE NOT_MODEL",
            "frames":frames.mapValues { [Double($0.minX),Double($0.minY),Double($0.width),Double($0.height)] }
        ], options: [.sortedKeys])
        print("V084_HISTORICAL_NUMERIC_BASELINE_PUBLIC \(String(decoding: encoded, as: UTF8.self))")
        try tap("draft.symbols")
        XCTAssertTrue(app.buttons["draft.key.q"].exists)
        assertHostUnchanged(host)
    }

    func testManualPasteHostToolbarAndFixedNumericPagesInActualExtension() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard()
        let baseline = try letterFrames()
        try chooseMode("draft.chooseHostMode", label: "直接输入")
        XCTAssertTrue(app.buttons["draft.translate"].exists)
        XCTAssertTrue(element("draft.direction").exists)
        XCTAssertFalse(app.buttons["draft.languages"].exists)
        try assertLetterFrames(baseline, state: "explicit-host-hidden-translation-controls")
        attach("v084-actual-simulator-host-toolbar-hidden-NOT_MODEL")
        try setEnglish(true)
        for key in "japan" { try tap("draft.key.\(key)") }
        let hostEnglish = try XCTUnwrap(host.value as? String)
        XCTAssertEqual(hostEnglish.replacingOccurrences(of: "japan", with: ""), originalHost)
        XCTAssertEqual(hostEnglish.components(separatedBy: "japan").count - 1, 1)
        for _ in 0..<5 { try tap("draft.backspace") }
        assertHostUnchanged(host)
        XCTAssertTrue(app.buttons["draft.translate"].exists)
        XCTAssertFalse(app.buttons["draft.languages"].exists)

        try chooseMode("draft.chooseAIMode", label: "翻译输入")
        XCTAssertTrue(app.buttons["draft.translate"].exists)
        XCTAssertTrue(element("draft.direction").exists)
        try tap("draft.symbols")
        XCTAssertEqual(app.buttons["draft.symbols"].label, "ABC")
        let rowFrames = try assertTenDigitAndSecondSymbolRows(qwerty: baseline)
        for digit in ["1", "9", "0"] { try tap("draft.character.\(digit)") }
        try assertDraft("190")
        assertHostUnchanged(host)
        attach("v084-actual-simulator-complete-number-row-NOT_MODEL")

        XCTAssertEqual(app.buttons["draft.symbolPage"].label, "#+=")
        try tap("draft.symbolPage")
        XCTAssertEqual(app.buttons["draft.symbolPage"].label, "123")
        XCTAssertTrue(app.buttons["draft.character.["].exists)
        try tap("draft.character.÷"); try assertDraft("190÷")
        try tap("draft.backspace"); try assertDraft("190")
        XCTAssertEqual(app.buttons["draft.backspace"].frame.minY, try XCTUnwrap(baseline["draft.key.z"]).minY, accuracy: 0.01)
        XCTAssertEqual(app.buttons["draft.space"].frame.minY, try XCTUnwrap(baseline["draft.space"]).minY, accuracy: 0.01)
        attach("v084-actual-simulator-more-symbols-NOT_MODEL")
        try tap("draft.symbolPage")
        let returned = try assertTenDigitAndSecondSymbolRows(qwerty: baseline)
        for (id, prior) in rowFrames {
            XCTAssertEqual(try XCTUnwrap(returned[id]), prior, "Changing symbol pages must return to each key's original rectangle.")
        }
        for _ in 0..<3 { try tap("draft.backspace") }
        try tap("draft.symbols")
        try assertLetterFrames(baseline, state: "returned-from-number-and-symbol-pages")
        try assertDraft(""); assertHostUnchanged(host)

        writePublicClipboard()
        try chooseMode("draft.chooseRecentMode", label: "粘贴翻译")
        // A programmatic getter can block the extension while the system waits.
        // Inspect SpringBoard first and never accept an entry-triggered prompt.
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let entryPrompt = system.alerts.firstMatch.waitForExistence(timeout: 1.5)
        if entryPrompt { attach("v084-UNEXPECTED-entry-paste-permission-LEFT_VISIBLE") }
        XCTAssertFalse(entryPrompt, "Selecting Recent must not cause a programmatic paste permission prompt.")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(element("recent.original").exists, "Recent mode must remain empty until the visible system paste control is tapped.")
        XCTAssertFalse(element("recent.translation").exists)
        assertHostUnchanged(host)
        let paste = element("recent.paste")
        try waitForTap(paste, name: "visible Apple system PasteButton"); paste.tap()
        var entryPrompts = 0, pastePrompts = 0
        try requireNoPasteAlert(stage: "combined-native-paste", nativePaste: true,
                               entryPrompts: &entryPrompts, pastePrompts: &pastePrompts)
        let received = element("recent.original")
        let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@ OR value == %@", publicMessage, publicMessage), object: received)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 6), .completed)
        XCTAssertFalse(element("recent.translation").exists)
        assertHostUnchanged(host)
        attach("v084-actual-simulator-manual-system-paste-only-NOT_MODEL")
        XCTAssertFalse(element("recent.clear").exists, "Recent replies deliberately has no user-visible clear entry.")
        try chooseMode("draft.chooseAIMode", label: "翻译输入")
        try assertDraft(""); assertHostUnchanged(host)
        try assertLetterFrames(baseline, state: "returned-from-read-only-recent")
        print("V084_REAL_SIM_EXTENSION_PUBLIC hostTranslationControlsHidden=PASS hostEnglishJapan=PASS tenDigitsSameFirstRow=PASS firstTwentyCellsNonoverlap=PASS symbolPageRoundtrip=PASS independentBackspace=PASS AIOnlyNumericDraft=PASS modeEntryPastePrompts=0 modeEntryAutoPaste=false modeSelectionTaps=2 nativePasteTaps=1 nativePastePermissionPrompts=\(pastePrompts) permissionDecisions=0 recentClearEntry=ABSENT receiveHostUnchanged=PASS QWERTYFrameDeltaTolerancePt=0.01 modelRequests=0 NOT_PHONE NOT_CHAT_COPY_GESTURE NOT_TRANSLATION")
    }

    /// A focused regression for the already installed/enabled Simulator keyboard.
    /// Unlike the broader historical case, any system alert is a recorded failure:
    /// no permission is accepted, no Settings switch is changed and no model runs.
    func testRecentUsesTwoExplicitSystemPastesWithoutPromptsOrHostChanges() throws {
        var completed = false
        var modeMenuTaps = 0, pasteTaps = 0, entryPrompts = 0, pastePrompts = 0
        defer {
            print("V084_STRICT_MANUAL_PASTE_PUBLIC status=\(completed ? "PASS" : "NOT_COMPLETED") modeMenuTaps=\(modeMenuTaps) nativePasteTaps=\(pasteTaps) entryPermissionPrompts=\(entryPrompts) nativePermissionPrompts=\(pastePrompts) permissionDecisions=0 settingsChanges=0 sendingFixture=singlePublicPunctuation recentClearEntry=ABSENT secondSource=PUBLIC_LONG_THAI_SOURCE modelRequests=0 NOT_PHONE NOT_CHAT_COPY_GESTURE NOT_TRANSLATION")
            #if targetEnvironment(simulator)
            // On failure leave the public fixture and any alert intact for review.
            if completed { UIPasteboard.general.setItems([], options: [.localOnly: true]) }
            #endif
        }
        let host = try preparePublicKeyboard(configureKeyboard: false)
        let letterBaseline = try letterFrames()
        let regionBaseline = try fixedKeyboardRegionFrames()
        let modeBaseline = try activeModeFrame()
        attach("v084-recent-layout-AI-baseline-public-NOT_MODEL")
        let sending = app.buttons["draft.comma"].label
        XCTAssertTrue(sending == "," || sending == "，")
        try tap("draft.comma")
        try assertDraft(sending)
        let first = "สวัสดี"
        let second = (1...12).map {
            "ข้อความทดสอบสาธารณะลำดับ \($0): ขอบคุณมากนะ พรุ่งนี้เจอกันตอนเก้าโมง เวลา 09:30 🙂"
        }.joined(separator: "\n") + "\nจบข้อความทดสอบสาธารณะ PUBLIC-END-12"
        XCTAssertLessThan(second.count, 2_000, "The local fixture must remain safely within the existing supported text limit.")
        writePublicClipboard(first)
        try chooseMode("draft.chooseRecentMode", label: "粘贴翻译", onTap: { modeMenuTaps += 1 })
        try requireNoPasteAlert(stage: "initial-mode-entry", nativePaste: false,
                               entryPrompts: &entryPrompts, pastePrompts: &pastePrompts)
        XCTAssertFalse(element("recent.original").exists, "Mode entry must not read the public clipboard fixture.")
        XCTAssertFalse(element("recent.translation").exists)
        XCTAssertFalse(element("recent.clear").exists, "Removing the clear entry is an intentional presentation contract.")
        XCTAssertTrue(element("recent.empty").exists)
        XCTAssertTrue(element("recent.privacyFooter").exists)
        try assertFixedKeyboardRegions(regionBaseline, modeFrame: modeBaseline, state: "recent-empty")
        assertHostUnchanged(host)
        attach("v084-recent-layout-empty-system-paste-public-NOT_MODEL")

        let paste = element("recent.paste")
        try waitForTap(paste, name: "first visible Apple system PasteButton")
        paste.tap(); pasteTaps += 1
        try requireNoPasteAlert(stage: "first-native-paste", nativePaste: true,
                               entryPrompts: &entryPrompts, pastePrompts: &pastePrompts)
        try requirePastedSource(first, stage: "first-result", entryPrompts: &entryPrompts, pastePrompts: &pastePrompts)
        XCTAssertFalse(element("recent.translation").exists)
        XCTAssertTrue(element("recent.originalCard").exists)
        XCTAssertTrue(element("recent.translationCard").exists)
        XCTAssertEqual(element("recent.translationWaiting").label, "点击翻译查看译文",
                       "The translated card is a visible placeholder until the user requests translation; pasting alone must not call a model.")
        XCTAssertFalse(element("recent.empty").exists)
        try assertFixedKeyboardRegions(regionBaseline, modeFrame: modeBaseline, state: "recent-short-source")
        assertHostUnchanged(host)
        attach("v084-strict-manual-paste-first-public-source-NOT_MODEL")

        // Change the clipboard BEFORE reselecting the current mode. A silent
        // programmatic getter would wrongly replace first with second here.
        writePublicClipboard(second)
        try chooseMode("draft.chooseRecentMode", label: "粘贴翻译", onTap: { modeMenuTaps += 1 })
        try requireNoPasteAlert(stage: "same-mode-reselection", nativePaste: false,
                               entryPrompts: &entryPrompts, pastePrompts: &pastePrompts)
        let original = element("recent.original")
        XCTAssertTrue(original.exists)
        XCTAssertEqual(textValue(original), first, "Reselecting Recent must neither clear the original nor read the new clipboard.")
        XCTAssertFalse(element("recent.translation").exists)
        assertHostUnchanged(host)

        try waitForTap(paste, name: "second visible Apple system PasteButton")
        paste.tap(); pasteTaps += 1
        try requireNoPasteAlert(stage: "second-native-paste", nativePaste: true,
                               entryPrompts: &entryPrompts, pastePrompts: &pastePrompts)
        try requirePastedSource(second, stage: "second-result", entryPrompts: &entryPrompts, pastePrompts: &pastePrompts)
        XCTAssertNotEqual(textValue(original), first + second, "Repaste replaces the source; it must not append.")
        XCTAssertFalse(element("recent.translation").exists)
        XCTAssertFalse(element("recent.clear").exists)
        XCTAssertTrue(element("recent.originalCard").exists)
        XCTAssertTrue(element("recent.translationCard").exists)
        try assertFixedKeyboardRegions(regionBaseline, modeFrame: modeBaseline, state: "recent-long-source-before-scroll")
        assertHostUnchanged(host)
        attach("v084-strict-manual-repaste-different-public-source-NOT_MODEL")
        let content = element("recent.content")
        XCTAssertTrue(content.exists)
        let originalBeforeScroll = original.frame
        let viewport = content.frame
        XCTAssertGreaterThan(viewport.height, 40)
        XCTAssertGreaterThan(originalBeforeScroll.height, viewport.height,
                             "This fixture must genuinely overflow the visible recent-content area before testing scrolling.")
        let from = content.coordinate(withNormalizedOffset: .init(dx: 0.8, dy: 0.85))
        let to = content.coordinate(withNormalizedOffset: .init(dx: 0.8, dy: 0.2))
        from.press(forDuration: 0.1, thenDragTo: to)
        XCTAssertLessThan(original.frame.minY, originalBeforeScroll.minY - 4,
                          "A real drag inside the recent-content scroll view must reveal later parts of the long source.")
        XCTAssertEqual(textValue(original), second, "Scrolling must not truncate or mutate the complete pasted source.")
        try assertFixedKeyboardRegions(regionBaseline, modeFrame: modeBaseline, state: "recent-long-source-after-scroll")
        assertHostUnchanged(host)
        attach("v084-recent-layout-long-public-source-scrolled-NOT_MODEL")
        print("V084_RECENT_LONG_SCROLL_PUBLIC sourceCharacters=\(second.count) sourceUTF16=\(second.utf16.count) originalYBefore=\(originalBeforeScroll.minY) originalYAfter=\(original.frame.minY) viewportHeight=\(viewport.height) completeSourceRetained=true modelRequests=0 NOT_PHONE NOT_TRANSLATION")
        try chooseMode("draft.chooseAIMode", label: "翻译输入", onTap: { modeMenuTaps += 1 })
        try assertDraft(sending)
        assertHostUnchanged(host)
        try assertLetterFrames(letterBaseline, state: "recent-layout-return-AI")
        try assertFixedKeyboardRegions(regionBaseline, modeFrame: modeBaseline, state: "recent-layout-return-AI")
        XCTAssertTrue(app.buttons["draft.translate"].exists)
        XCTAssertTrue(element("draft.direction").exists)
        try chooseMode("draft.chooseHostMode", label: "直接输入", onTap: { modeMenuTaps += 1 })
        XCTAssertTrue(app.buttons["draft.translate"].exists)
        XCTAssertFalse(app.buttons["draft.languages"].exists)
        try assertLetterFrames(letterBaseline, state: "recent-layout-return-explicit-HOST")
        try assertFixedKeyboardRegions(regionBaseline, modeFrame: modeBaseline, state: "recent-layout-return-explicit-HOST")
        assertHostUnchanged(host)
        attach("v084-recent-layout-HOST-toolbar-preserved-public-NOT_MODEL")
        try chooseMode("draft.chooseAIMode", label: "翻译输入", onTap: { modeMenuTaps += 1 })
        try assertDraft(sending)
        try tap("draft.backspace") // Only this case's verified single-character fixture.
        try assertDraft("")
        XCTAssertEqual(modeMenuTaps, 12); XCTAssertEqual(pasteTaps, 2)
        XCTAssertEqual(entryPrompts, 0); XCTAssertEqual(pastePrompts, 0)
        completed = true
    }

    func testLongDraftViewportFollowsRealKeysAndMiddleTapWithoutLeavingHostFocus() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard()
        let originalEnglish = app.buttons["draft.mode"].label == "EN"
        let baseline = try letterFrames()
        try setEnglish(true)
        let fixture = "abcdefghijklmnopqrst"
        for key in fixture { try tap("draft.key.\(key)") }
        try assertDraft(fixture)
        let source = element("draft.source")
        let atEnd = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "cursorUTF16=20;lengthUTF16=20;caretVisible=1"), object: source)
        XCTAssertEqual(XCTWaiter.wait(for: [atEnd], timeout: 5), .completed,
                       "The actual fixed viewport must show the caret after the twentieth real key.")
        assertHostUnchanged(host)
        attach("v084-actual-simulator-20-real-keys-follow-tail-NOT_MODEL")

        let frame = source.frame
        XCTAssertGreaterThan(frame.width, 0); XCTAssertGreaterThan(frame.height, 0)
        source.coordinate(withNormalizedOffset: .init(dx: 0.25, dy: 0.5)).tap()
        let inMiddle = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value MATCHES %@", "cursorUTF16=([1-9]|1[0-9]);lengthUTF16=20;caretVisible=1"), object: source)
        XCTAssertEqual(XCTWaiter.wait(for: [inMiddle], timeout: 5), .completed,
                       "A real tap must select a visible middle caret, not focus another text responder or jump to the end.")
        let middle = try cursorMetadata(source).cursor
        XCTAssertGreaterThan(middle, 0); XCTAssertLessThan(middle, fixture.utf16.count)
        XCTAssertTrue(element("draft.keyboardRoot").exists)
        try tap("draft.key.x")
        let split = fixture.index(fixture.startIndex, offsetBy: middle)
        let expected = String(fixture[..<split]) + "x" + String(fixture[split...])
        try assertDraft(expected)
        let afterInsert = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "cursorUTF16=\(middle + 1);lengthUTF16=21;caretVisible=1"), object: source)
        XCTAssertEqual(XCTWaiter.wait(for: [afterInsert], timeout: 5), .completed)
        XCTAssertNotEqual(expected, fixture + "x")
        assertHostUnchanged(host)
        try assertLetterFrames(baseline, state: "20-real-key-draft-middle-insertion")
        attach("v084-actual-simulator-real-middle-caret-insertion-NOT_MODEL")

        // Clear only this exact known fixture with the existing visible action.
        // No file reset, whole-Chinese injection or unknown-draft deletion occurs.
        try assertDraft(expected)
        try tap("draft.expandCandidates"); try tap("draft.clear")
        try assertDraft(""); assertHostUnchanged(host)
        try setEnglish(originalEnglish)
        try assertLetterFrames(baseline, state: "known-public-draft-cleared")
        print("V084_REAL_EXTENSION_VIEWPORT_PUBLIC physicalKeyTaps=20 text=abcdefghijklmnopqrst endCursorUTF16=20 endCaretVisible=1 realMiddleTap=true middleCursorUTF16=\(middle) insertedLiteral=x finalText=\(expected) finalLengthUTF16=21 finalCaretVisible=1 hostUnchanged=PASS knownFixtureClearedThroughExistingAction=PASS originalInputLanguageRestored=PASS NOT_100_OR_500_REAL_KEYSTROKES NOT_PHONE NOT_MODEL")
    }

    func testAdjacentKeyEdgesEmojiAndPasteModeReopenInActualExtension() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard()
        try setEnglish(true)
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        attach("keyboard34-actual-simulator-keycaps")
        var frames: [String: [Double]] = [:]
        for row in rows {
            var prior: CGRect?
            for (index, letter) in row.enumerated() {
                let id = "draft.key.\(letter)"
                let key = app.buttons[id]
                try waitForTap(key, name: id)
                let frame = key.frame
                XCTAssertGreaterThan(frame.width, 0)
                XCTAssertGreaterThan(frame.height, 44)
                if let prior {
                    XCTAssertGreaterThanOrEqual(frame.minX + 0.25, prior.maxX, "Adjacent hit cells overlap.")
                }
                prior = frame
                frames[id] = [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
                key.coordinate(withNormalizedOffset: CGVector(dx: index.isMultiple(of: 2) ? 0.94 : 0.06,
                                                               dy: index.isMultiple(of: 2) ? 0.12 : 0.88)).tap()
            }
        }
        let letters = rows.joined()
        try assertDraft(letters)
        for (id, suffix) in [("draft.space", " "), ("draft.comma", ","), ("draft.key.m", ".")] {
            let key = app.buttons[id]
            try waitForTap(key, name: id)
            let frame = key.frame
            frames[id] = [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
            let edge = key.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.85))
            if suffix == "." { edge.press(forDuration: 0.65) } else { edge.tap() }
            if id != "draft.space" { XCTAssertTrue(textValue(element("draft.source")).hasSuffix(suffix)) }
        }
        try assertDraft(letters + " ,.")
        for id in ["draft.backspace", "draft.mode", "draft.hostMode", "draft.emojiToolbar"] {
            let frame = app.buttons[id].frame
            frames[id] = [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
        }
        let delete = app.buttons["draft.backspace"]
        delete.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.12)).tap()
        try assertDraft(letters + " ,")
        let keyboard = element("draft.keyboardRoot").frame
        let measurements = try JSONSerialization.data(withJSONObject: [
            "panelWidth": keyboard.width, "panelHeight": keyboard.height, "keyFrames": frames,
            "letterEdgeTaps": 26, "functionalEdgeTaps": 4
        ], options: [.sortedKeys])
        print("V084_KEYBOARD34_KEYS_PUBLIC " + String(decoding: measurements, as: UTF8.self))
        try tap("draft.emojiToolbar")
        XCTAssertTrue(element("draft.emojiPanel").exists)
        attach("keyboard34-actual-simulator-emoji-panel")
        try tap("draft.emoji.😊")
        try assertDraft(letters + " ,😊")
        assertHostUnchanged(host)
        try tap("draft.closeEmoji")
        try chooseMode("draft.chooseHostMode", label: "直接输入")
        try tap("draft.emojiToolbar"); try tap("draft.emoji.😊")
        let written = try XCTUnwrap(host.value as? String)
        XCTAssertEqual(written.replacingOccurrences(of: "😊", with: ""), originalHost)
        XCTAssertEqual(written.components(separatedBy: "😊").count, 2)
        try tap("draft.closeEmoji")
        // Rebuild the lab field below rather than deleting from the host to
        // clean this fixture. Backspace's edge is already exercised in AI mode.
        try chooseMode("draft.chooseRecentMode", label: "粘贴翻译")
        XCTAssertFalse(app.buttons["draft.emojiToolbar"].exists)
        // Rebuild the UIKit host field without submitting any clipboard content.
        let back = app.navigationBars["键盘测试输入框"].buttons.firstMatch
        try waitForTap(back, name: "返回测试页"); back.tap()
        let entry = app.buttons["send.keyboardLab"]
        try waitForTap(entry, name: "打开键盘测试输入框"); entry.tap()
        let rebuiltHost = app.textViews["lab.input"]
        rebuiltHost.tap()
        XCTAssertTrue(app.buttons["draft.recentMode"].waitForExistence(timeout: 6))
        XCTAssertFalse(element("recent.original").exists)
        assertHostUnchanged(rebuiltHost)
        let root = element("draft.keyboardRoot").frame
        let data = try JSONSerialization.data(withJSONObject: [
            "scope": "Simulator extension coordinate taps, no model or physical device",
            "panelWidth": root.width, "panelHeight": root.height,
            "keyFrames": frames, "letterEdgeTaps": 26,
            "directEmojiWrites": 1, "draftEmojiWrites": 1, "modeRestoredAfterHostRebuild": true
        ], options: [.sortedKeys])
        print("V084_KEYBOARD34_PUBLIC " + String(decoding: data, as: UTF8.self))
        attach("keyboard34-actual-simulator-mode-restored")
        try chooseMode("draft.chooseAIMode", label: "翻译输入")
        try assertDraft(letters + " ,😊")
        try tap("draft.expandCandidates"); try tap("draft.clear")
        try assertDraft("")
    }

    func testDefaultDirectInputReturnsAfterHostRebuildAndRelaunch() throws {
        defer { cleanUpOwnFixture() }
        _ = try preparePublicKeyboard(configureKeyboard: false, expectedMode: "draft.aiMode")
        func rebuildHost(expected: String) throws -> XCUIElement {
            let back = app.navigationBars["键盘测试输入框"].buttons.firstMatch
            try waitForTap(back, name: "返回测试页"); back.tap()
            let entry = app.buttons["send.keyboardLab"]
            try waitForTap(entry, name: "打开键盘测试输入框"); entry.tap()
            let host = app.textViews["lab.input"]
            host.tap()
            if !actualAIControlsExist() { try activateExistingKeyboard(allowSystemPreviewRecovery: true) }
            XCTAssertTrue(app.buttons[expected].waitForExistence(timeout: 6), "Expected restored mode \(expected)")
            return host
        }
        let rebuilt = try rebuildHost(expected: "draft.aiMode")
        try setEnglish(true)
        try tap("draft.key.j")
        XCTAssertEqual((rebuilt.value as? String)?.replacingOccurrences(of: "j", with: ""), originalHost)
        XCTAssertTrue((rebuilt.value as? String)?.contains("j") == true)
        app.terminate()
        _ = try preparePublicKeyboard(configureKeyboard: false, expectedMode: "draft.aiMode")
        try setEnglish(false)
        try chooseMode("draft.chooseAIMode", label: "翻译输入")
        let ai = try rebuildHost(expected: "draft.aiMode")
        assertHostUnchanged(ai)
        try chooseMode("draft.chooseRecentMode", label: "粘贴翻译")
        let recent = try rebuildHost(expected: "draft.recentMode")
        XCTAssertFalse(element("recent.original").exists)
        assertHostUnchanged(recent)
        try chooseMode("draft.chooseAIMode", label: "翻译输入")
    }

    func testSwitchingFromExpandedAICandidatesPreservesDraftAndHost() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard(configureKeyboard: false)
        try setEnglish(false)
        for key in "nihao" { try tap("draft.key.\(key)") }
        XCTAssertTrue(app.buttons["draft.candidate.0"].exists)
        try tap("draft.expandCandidates")
        try chooseMode("draft.chooseHostMode", label: "直接输入")
        assertHostUnchanged(host)
        try chooseMode("draft.chooseAIMode", label: "翻译输入")
        XCTAssertEqual(app.buttons["draft.candidate.0"].label, "你好")
        try tap("draft.expandCandidates"); try tap("draft.clear")
        assertHostUnchanged(host)
    }

    func testUpgradedChineseAndEnglishCandidatesInActualExtension() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard()
        try setEnglish(false)
        let frames = try letterFrames()
        for key in "huzhiming" { try tap("draft.key.\(key)") }
        XCTAssertEqual(app.buttons["draft.candidate.0"].label, "胡志明")
        attach("actual-extension-wanxiang-huzhiming")
        try tap("draft.candidate.0")
        try assertDraft("胡志明")
        for key in "xian" { try tap("draft.key.\(key)") }
        try tap("draft.expandCandidates")
        try tap("draft.pinyinSeparator")
        for key in "gang" { try tap("draft.key.\(key)") }
        XCTAssertEqual(app.buttons["draft.candidate.0"].label, "岘港")
        try tap("draft.candidate.0")
        try assertDraft("胡志明岘港")
        try setEnglish(true)
        try tap("draft.space")
        for key in "hel" { try tap("draft.key.\(key)") }
        let hello = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "draft.prediction.", "hello")).firstMatch
        if !hello.isHittable {
            try tap("draft.expandCandidates")
            let expanded = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "draft.expandedCandidate.", "hello")).firstMatch
            try waitForTap(expanded, name: "hello"); expanded.tap()
        } else { hello.tap() }
        try assertDraft("胡志明岘港 hello")
        assertHostUnchanged(host)
        XCTAssertEqual(try letterFrames(), frames)
        try chooseMode("draft.chooseHostMode", label: "直接输入")
        try tap("draft.space")
        for key in "teh" { try tap("draft.key.\(key)") }
        let correction = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "draft.prediction.", "the")).firstMatch
        try waitForTap(correction, name: "the")
        attach("actual-extension-english-correction-host")
        correction.tap()
        let written = try XCTUnwrap(host.value as? String)
        XCTAssertFalse(written.contains("teh"))
        XCTAssertEqual(written.replacingOccurrences(of: " the", with: ""), originalHost)
        try chooseMode("draft.chooseAIMode", label: "翻译输入")
        try assertDraft("胡志明岘港 hello")
        try tap("draft.expandCandidates")
        try tap("draft.clear")
        try assertDraft("")
    }

    func testPartialPinyinAndEnglishNextWordsInActualExtension() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard(configureKeyboard: false)
        try setEnglish(false)
        let frames = try letterFrames()
        for key in "huzhim" { try tap("draft.key.\(key)") }
        XCTAssertEqual(app.buttons["draft.candidate.0"].label, "胡志明")
        attach("prediction-extension-huzhim")
        try tap("draft.candidate.0")
        try assertDraft("胡志明")
        try setEnglish(true)
        try tap("draft.space")
        for key in "wher" { try tap("draft.key.\(key)") }
        try selectEnglishCandidate("where")
        try assertDraft("胡志明 where")
        XCTAssertFalse(englishCandidate("whereas").exists)
        try tap("draft.expandCandidates")
        XCTAssertTrue(element("draft.candidatesOverlay").exists)
        attach("prediction-extension-where-expanded")
        let are = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                   "draft.expandedCandidate.", "are")).firstMatch
        try waitForTap(are, name: "are"); are.tap()
        XCTAssertFalse(element("draft.candidatesOverlay").exists)
        try assertDraft("胡志明 where are")
        try selectEnglishCandidate("you")
        try assertDraft("胡志明 where are you")
        try tap("draft.backspace")
        try assertDraft("胡志明 where are yo")
        assertHostUnchanged(host)
        XCTAssertEqual(try letterFrames(), frames)

        try chooseMode("draft.chooseHostMode", label: "直接输入")
        var typed = ""
        for key in "where" {
            try tap("draft.key.\(key)")
            typed.append(key)
            let value = try XCTUnwrap(host.value as? String)
            XCTAssertEqual(value.replacingOccurrences(of: typed, with: ""), originalHost, "Host must receive every key before evaluating predictions.")
        }
        try tap("draft.space")
        try selectEnglishCandidate("are")
        try selectEnglishCandidate("you")
        let written = try XCTUnwrap(host.value as? String)
        XCTAssertEqual(written.replacingOccurrences(of: "where are you", with: ""), originalHost)
        XCTAssertFalse(written.contains("where  are"))
        attach("prediction-extension-host-continuous")
        try chooseMode("draft.chooseAIMode", label: "翻译输入")
        try assertDraft("胡志明 where are yo")
        try tap("draft.expandCandidates"); try tap("draft.clear")
        try assertDraft("")
    }

    func testOneTapTranslationToolbarKeepsDirectInputAndCompatibilityInActualExtension() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard(expectedMode: nil)
        try setEnglish(false)
        let frames = try letterFrames()
        for key in "nihao" { try tap("draft.key.\(key)") }
        try tap("draft.candidate.0")
        let before = try XCTUnwrap(host.value as? String)
        XCTAssertEqual(before.replacingOccurrences(of: "你好", with: ""), originalHost)
        XCTAssertTrue(app.buttons["draft.translate"].isEnabled)
        XCTAssertTrue(element("draft.direction").exists)
        try tap("draft.translate")
        XCTAssertEqual(host.value as? String, before)
        XCTAssertFalse(app.buttons["draft.aiMode"].exists)
        XCTAssertEqual(try letterFrames(), frames)
        attach("inline-translation-direct-input-NOT_MODEL")
    }

    func testV49TabsAndHeldBackspaceInActualExtension() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard(expectedMode: nil)
        XCTAssertFalse(app.buttons["draft.aiMode"].exists)
        XCTAssertFalse(app.buttons["draft.restartForeignComposition"].exists)
        XCTAssertGreaterThanOrEqual(app.buttons["draft.paste"].frame.minX, app.buttons["quickReceive.open"].frame.maxX)
        XCTAssertLessThanOrEqual(app.buttons["draft.emojiToolbar"].frame.maxX, app.buttons["draft.expandCandidates"].frame.minX)
        try tap("draft.direction")
        XCTAssertTrue(element("draft.otherLanguages").waitForExistence(timeout: 3))
        XCTAssertFalse(element("draft.languageField").exists)
        XCTAssertFalse(app.buttons["draft.closeLanguages"].exists)
        try tap("draft.direction")
        try setEnglish(true)
        let initial = try XCTUnwrap(host.value as? String)
        let letter = app.buttons["draft.key.q"]
        let key = app.buttons["draft.backspace"]
        try waitForTap(letter, name: "letter q")
        try waitForTap(key, name: "backspace")
        let originalFrame = key.frame
        for _ in 0..<8 { letter.tap() }
        let typed = try XCTUnwrap(host.value as? String)
        XCTAssertEqual(typed.count, initial.count + 8)
        key.tap()
        XCTAssertEqual((host.value as? String)?.count, typed.count - 1)
        key.press(forDuration: 0.78)
        let released = try XCTUnwrap(host.value as? String)
        XCTAssertLessThan(released.count, typed.count - 2)
        XCTAssertGreaterThanOrEqual(released.count, initial.count)
        Thread.sleep(forTimeInterval: 0.25)
        XCTAssertEqual(host.value as? String, released)

        writePublicClipboard()
        try tap("quickReceive.open")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allowedLabels = NSPredicate(format: "label IN %@", ["Allow Paste", "允许粘贴"])
        let systemAllow = springboard.buttons.matching(allowedLabels).firstMatch
        let hostAllow = app.alerts.buttons.matching(allowedLabels).firstMatch
        if systemAllow.waitForExistence(timeout: 2) {
            systemAllow.tap()
        } else if hostAllow.exists {
            hostAllow.tap()
        }
        XCTAssertTrue(element("quickReceive.panel").waitForExistence(timeout: 6))
        let quickDirection = element("quickReceive.direction")
        let quickPaste = element("quickReceive.paste")
        XCTAssertTrue(quickDirection.exists)
        XCTAssertTrue(quickPaste.exists && quickPaste.isHittable,
                      "The manual paste fallback must stay visible in the receive tab.")
        XCTAssertLessThanOrEqual(quickDirection.frame.maxX, quickPaste.frame.minX,
                                 "The manual paste target must not overlap 自动→中文.")
        XCTAssertTrue(app.buttons["draft.translate"].exists && app.buttons["quickReceive.open"].exists)
        XCTAssertFalse(letter.exists)
        XCTAssertFalse(key.exists)
        let original = element("recent.original")
        let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@ OR value == %@", publicMessage, publicMessage), object: original)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 6), .completed)
        XCTAssertTrue(quickPaste.exists && quickPaste.isHittable,
                      "Automatic success must not remove the manual paste fallback.")
        XCTAssertEqual(host.value as? String, released)
        XCTAssertFalse(element("recent.translation").exists, "The clean Simulator has no ChatGPT authorization.")
        attach("v57-one-tap-paste-real-simulator-keyboard-NOT_MODEL")
        try tap("draft.translate")
        XCTAssertTrue(letter.waitForExistence(timeout: 3))
        XCTAssertEqual(key.frame, originalFrame)
        XCTAssertEqual(host.value as? String, released)
        attach("v49-send-real-simulator-keyboard")

        try setEnglish(false)
        for letter in "nihao" { try tap("draft.key.\(letter)") }
        let spelling = element("draft.composition")
        if spelling.exists { XCTAssertEqual(spelling.label, "nihao") }
        else { XCTAssertEqual((host.value as? String)?.replacingOccurrences(of: "nihao", with: ""), released) }
        XCTAssertEqual(app.buttons["draft.candidate.0"].label, "你好")
        attach("v53-local-pinyin-real-simulator-keyboard")
        try tap("draft.candidate.0")
        let committed = try XCTUnwrap(host.value as? String)
        XCTAssertEqual(committed.replacingOccurrences(of: "你好", with: ""), released)
        XCTAssertEqual(committed.count, released.count + 2)

        // Only the Simulator lab's public fixture is selected and cleared.
        let select = app.buttons["lab.selectAll"]
        try waitForTap(select, name: "select the public lab text")
        select.tap(); key.tap()
        XCTAssertEqual(host.value as? String ?? "", "")
        let arrow = app.buttons["draft.expandCandidates"]
        XCTAssertEqual(arrow.label, "收起键盘")
        arrow.tap()
        XCTAssertTrue(letter.waitForNonExistence(timeout: 3))
    }

    func testBuild55HostPinyinAndThreeKeyboardsInActualExtension() throws {
        defer { cleanUpOwnFixture() }
        let host = try preparePublicKeyboard(expectedMode: nil)
        try setEnglish(false)
        let select = app.buttons["lab.selectAll"]
        try waitForTap(select, name: "select the public lab text")
        select.tap()
        try tap("draft.backspace")
        XCTAssertEqual(host.value as? String ?? "", "")
        try tap("draft.key.n")
        XCTAssertEqual(host.value as? String ?? "", "n")
        try tap("draft.backspace")
        XCTAssertEqual(host.value as? String ?? "", "")
        try tap("draft.key.n")
        try tap("draft.key.i")
        XCTAssertEqual(host.value as? String, "ni")
        XCTAssertTrue(app.buttons["draft.candidate.0"].exists)
        XCTAssertFalse(element("draft.composition").exists)
        for letter in "hao" { try tap("draft.key.\(letter)") }
        XCTAssertEqual(host.value as? String ?? "", "nihao")
        let emptyFieldChoice = app.buttons["draft.candidate.0"]
        try waitForTap(emptyFieldChoice, name: "candidate for pinyin in the empty field")
        XCTAssertEqual(emptyFieldChoice.label, "你好")
        emptyFieldChoice.tap()
        XCTAssertEqual(host.value as? String, "你好")
        attach("build55-letters")
        try tap("draft.emojiToolbar")
        try tap("draft.emojiCategory.faces")
        try tap("draft.emoji.🙂")
        XCTAssertEqual(host.value as? String, "你好🙂")
        try tap("draft.closeEmoji")

        try setEnglish(true)
        try tap("draft.key.a")
        attach("build56-letters-english")
        try tap("draft.symbols")
        let one = app.buttons["draft.character.1"], two = app.buttons["draft.character.2"]
        let four = app.buttons["draft.character.4"], seven = app.buttons["draft.character.7"]
        let zero = app.buttons["draft.character.0"]
        XCTAssertEqual(one.frame.midY, two.frame.midY, accuracy: 1)
        XCTAssertLessThan(one.frame.midY, four.frame.midY)
        XCTAssertLessThan(four.frame.midY, seven.frame.midY)
        XCTAssertEqual(zero.frame.midX, two.frame.midX, accuracy: 1)
        XCTAssertGreaterThan(zero.frame.midY, seven.frame.midY)
        XCTAssertTrue(app.buttons["draft.character.×"].exists && app.buttons["draft.character.@"].exists)
        attach("build55-nine-key-numbers")
        for id in ["draft.character.1", "draft.character.0", "draft.character..", "draft.character.@"] {
            try tap(id)
        }
        XCTAssertEqual(host.value as? String, "你好🙂a10.@")
        for id in ["draft.backspace", "draft.space", "draft.return"] { try tap(id) }
        XCTAssertEqual(host.value as? String, "你好🙂a10. \n")

        try tap("draft.openSymbols")
        XCTAssertEqual(app.buttons["draft.symbolWidth"].label, "全/半")
        XCTAssertEqual(app.buttons["draft.symbolWidth"].value as? String, "半角")
        attach("build56-symbols-half-width")
        let symbolOne = app.buttons["draft.character.1"], symbolZero = app.buttons["draft.character.0"]
        XCTAssertEqual(symbolOne.frame.midY, symbolZero.frame.midY, accuracy: 1)
        var expected = "你好🙂a10. \n"
        for value in [",", "!", "(", ")"] {
            let symbol = app.buttons["draft.character.\(value)"]
            try waitForTap(symbol, name: value)
            symbol.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            expected += value
            XCTAssertEqual(host.value as? String, expected)
        }
        try tap("draft.symbolWidth")
        XCTAssertEqual(app.buttons["draft.symbolWidth"].value as? String, "全角")
        attach("build55-symbols-full-width")
        for value in ["，", "！", "（", "）"] {
            try tap("draft.character.\(value)")
            expected += value
            XCTAssertEqual(host.value as? String, expected)
        }
        try tap("draft.symbolPeriod")
        XCTAssertEqual(host.value as? String, "你好🙂a10. \n,!()，！（）。")
        try tap("draft.symbolPage")
        XCTAssertTrue(app.buttons["draft.character.÷"].exists)
        attach("build55-more-symbols")
        try tap("draft.symbolPage")
        try tap("draft.openNumbers")
        try tap("draft.returnToLetters")
        XCTAssertEqual(app.buttons["draft.mode"].value as? String, "英文")
        try tap("draft.key.b")
        try tap("draft.openSymbols")
        try tap("draft.returnToLetters")
        try setEnglish(false)
        XCTAssertEqual(host.value as? String, "你好🙂a10. \n,!()，！（）。b")
    }

    private func englishCandidate(_ text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                         "draft.prediction.", text)).firstMatch
    }

    private func selectEnglishCandidate(_ text: String) throws {
        let candidate = englishCandidate(text)
        if candidate.exists && candidate.isHittable { candidate.tap(); return }
        try tap("draft.expandCandidates")
        let expanded = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                        "draft.expandedCandidate.", text)).firstMatch
        try waitForTap(expanded, name: text)
        expanded.tap()
    }

    private func preparePublicKeyboard(configureKeyboard: Bool = true, expectedMode: String? = "draft.hostMode",
                                       knownRetryComposition: String? = nil) throws -> XCUIElement {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        XCUIDevice.shared.orientation = .portrait
        #else
        throw XCTSkip("Simulator Extension only. Do not install a physical UI Runner or manipulate the iPhone clipboard.")
        #endif
        app.launch(); dismissOnlyKnownContainerWarning()
        if configureKeyboard {
            originalFullAccess = try registerSimulatorKeyboard()
            app.terminate(); app.launch(); dismissOnlyKnownContainerWarning()
        }
        let entry = app.buttons["send.keyboardLab"]
        if !entry.exists { XCTAssertTrue(entry.waitForExistence(timeout: 5)) }
        for _ in 0..<4 where !entry.isHittable { app.swipeUp() }
        try waitForTap(entry, name: "existing public keyboard lab"); entry.tap()
        let host = app.textViews["lab.input"]
        XCTAssertTrue(host.waitForExistence(timeout: 4)); assertHostUnchanged(host)
        host.tap(); try activateExistingKeyboard(allowSystemPreviewRecovery: true)
        for id in ["draft.ackClear", "draft.hostAckInserted", "draft.conflictKeep", "draft.hostRetry"] {
            guard !app.buttons[id].exists else { throw XCTSkip("Preserve an existing insertion/recovery fence; use an isolated Simulator.") }
        }
        for id in ["draft.source", "draft.composition"] {
            let e = element(id)
            if e.exists, !textValue(e).isEmpty {
                if id == "draft.composition", let knownRetryComposition, textValue(e) == knownRetryComposition,
                   app.buttons["draft.hostMode"].exists {
                    for _ in knownRetryComposition { try tap("draft.backspace") }
                    XCTAssertFalse(element(id).exists)
                } else {
                    throw XCTSkip("Preserve an existing draft/composition; do not clear unknown data to prepare this case.")
                }
            }
        }
        if expectedMode == "draft.hostMode", !app.buttons["draft.hostMode"].exists {
            try chooseMode("draft.chooseAIMode", label: "翻译输入")
        }
        if let expectedMode {
            XCTAssertTrue(app.buttons[expectedMode].exists, "Unexpected restored keyboard mode.")
        }
        return host
    }

    private func setEnglish(_ enabled: Bool) throws {
        let key = app.buttons["draft.mode"]
        try waitForTap(key, name: "local input-language key")
        XCTAssertEqual(key.label, "中/英")
        if (key.value as? String == "英文") != enabled { key.tap() }
        XCTAssertEqual(key.value as? String, enabled ? "英文" : "中文")
    }
    private func pressAlternate(_ id: String) throws {
        let key = app.buttons[id]
        try waitForTap(key, name: id)
        key.press(forDuration: 0.65)
    }
    private func tap(_ id: String) throws { let key = app.buttons[id]; try waitForTap(key, name: id); key.tap() }
    private func waitForTap(_ e: XCUIElement, name: String) throws {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"), object: e)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 4), .completed, "Actual control is unavailable: \(name)")
    }
    private func chooseMode(_ id: String, label: String, onTap: (() -> Void)? = nil) throws {
        let button = ["draft.hostMode", "draft.aiMode", "draft.recentMode"].map { app.buttons[$0] }.first { $0.exists && $0.isHittable }
        guard let button else { throw FixtureError.modeUnavailable }
        if id == "draft.chooseHostMode", button.identifier == "draft.aiMode" { return }
        button.tap(); onTap?()
        if id == "draft.chooseAIMode" {
            let compatibility = app.buttons["draft.compatibility"]
            let submenu = compatibility.waitForExistence(timeout: 2) ? compatibility : app.buttons["兼容功能"]
            try waitForTap(submenu, name: "兼容功能"); submenu.tap(); onTap?()
        }
        let identified = app.buttons[id]
        let choice = identified.waitForExistence(timeout: 2) ? identified : app.buttons.matching(NSPredicate(format: "label == %@", id == "draft.chooseAIMode" ? "翻译输入草稿" : label)).firstMatch
        try waitForTap(choice, name: label); choice.tap(); onTap?()
        let expectedID = id == "draft.chooseAIMode" ? "draft.hostMode" :
            (id == "draft.chooseHostMode" ? "draft.aiMode" : "draft.recentMode")
        let mode = app.buttons[expectedID]
        XCTAssertTrue(mode.exists || mode.waitForExistence(timeout: 4), "Mode menu did not finish selecting \(label)")
    }
    private func letterFrames() throws -> [String: CGRect] {
        var frames: [String: CGRect] = [:]
        for id in letterFrameIDs {
            let key = app.buttons[id]
            XCTAssertTrue(key.exists || key.waitForExistence(timeout: 4), "Actual key missing after the mode menu settles: \(id)")
            let frame = key.frame
            guard frame.width > 0 && frame.height > 0 else { throw FixtureError.geometryUnavailable }
            frames[id] = frame
        }
        return frames
    }
    private func fixedKeyboardRegionFrames() throws -> [String: CGRect] {
        var result: [String: CGRect] = [:]
        for id in ["draft.keyboardRoot", "draft.candidateRegion", "draft.toolbarRegion", "draft.keyGrid"] {
            let region = element(id)
            XCTAssertTrue(region.exists || region.waitForExistence(timeout: 4), "Actual fixed region unavailable: \(id)")
            let frame = region.frame
            guard frame.width > 0, frame.height > 0 else { throw FixtureError.geometryUnavailable }
            result[id] = frame
        }
        return result
    }
    private func activeModeFrame() throws -> CGRect {
        let modes = ["draft.hostMode", "draft.aiMode", "draft.recentMode"].map { app.buttons[$0] }
        let mode = try XCTUnwrap(modes.first { $0.exists && $0.isHittable }, "The actual currently visible mode menu must remain operable.")
        let frame = mode.frame
        guard frame.width > 0, frame.height > 0 else { throw FixtureError.geometryUnavailable }
        return frame
    }
    private func assertFixedKeyboardRegions(_ before: [String: CGRect], modeFrame: CGRect, state: String) throws {
        var after = try fixedKeyboardRegionFrames()
        after["activeModeControl"] = try activeModeFrame()
        var expected = before
        expected["activeModeControl"] = modeFrame
        for (id, old) in expected {
            let new = try XCTUnwrap(after[id])
            XCTAssertEqual(new.minX, old.minX, accuracy: 0.01, "Fixed-region X changed: \(state)/\(id)")
            XCTAssertEqual(new.minY, old.minY, accuracy: 0.01, "Fixed-region Y changed: \(state)/\(id)")
            XCTAssertEqual(new.width, old.width, accuracy: 0.01, "Fixed-region width changed: \(state)/\(id)")
            XCTAssertEqual(new.height, old.height, accuracy: 0.01, "Fixed-region height changed: \(state)/\(id)")
        }
        let encoded = try JSONSerialization.data(withJSONObject: [
            "scope": "Actual Simulator Extension geometry NOT_PHONE NOT_MODEL",
            "state": state,
            "frames": after.mapValues { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] }
        ], options: [.sortedKeys])
        print("V084_RECENT_FIXED_REGION_PUBLIC \(String(decoding: encoded, as: UTF8.self))")
    }
    private func assertLetterFrames(_ before: [String: CGRect], state: String) throws {
        let after = try letterFrames()
        for (id, old) in before {
            let new = try XCTUnwrap(after[id])
            XCTAssertEqual(new.minY, old.minY, accuracy: 0.01, "Y shift: \(state)/\(id)")
            XCTAssertEqual(new.width, old.width, accuracy: 0.01, "Width shift: \(state)/\(id)")
            XCTAssertEqual(new.height, old.height, accuracy: 0.01, "Height shift: \(state)/\(id)")
        }
        let encoded = try JSONSerialization.data(withJSONObject: ["scope":"Actual Simulator AX geometry NOT_KEY_HIT_PROOF NOT_PHONE", "state":state, "frames":after.mapValues { [Double($0.minX),Double($0.minY),Double($0.width),Double($0.height)] }], options: [.sortedKeys])
        print("V084_REAL_EXTENSION_FRAME_PUBLIC \(String(decoding: encoded, as: UTF8.self))")
    }
    private func assertTenDigitAndSecondSymbolRows(qwerty: [String: CGRect]) throws -> [String: CGRect] {
        let rows = [Array("1234567890").map(String.init), ["@", "#", "$", "%", "&", "-", "+", "(", ")", "/"]]
        var frames: [String: CGRect] = [:]
        for (rowIndex, values) in rows.enumerated() {
            let expectedY = try XCTUnwrap(qwerty[rowIndex == 0 ? "draft.key.q" : "draft.key.a"]).minY
            var previous: CGRect?
            for value in values {
                let id = "draft.character.\(value)", key = app.buttons["draft.character.\(value)"]
                XCTAssertTrue(key.exists)
                let frame = key.frame
                XCTAssertGreaterThan(frame.width, 0); XCTAssertGreaterThan(frame.height, 0)
                XCTAssertEqual(frame.minY, expectedY, accuracy: 0.01, "All ten digits must remain on the first row.")
                if let previous { XCTAssertGreaterThanOrEqual(frame.minX + 0.01, previous.maxX, "Adjacent key hit rectangles must not overlap.") }
                XCTAssertTrue(app.frame.contains(CGPoint(x: frame.minX, y: frame.minY)))
                XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX + 0.01)
                previous = frame; frames[id] = frame
            }
        }
        let encoded = try JSONSerialization.data(withJSONObject: frames.mapValues { [Double($0.minX),Double($0.minY),Double($0.width),Double($0.height)] }, options: [.sortedKeys])
        print("V084_REAL_EXTENSION_NUMERIC_FRAME_PUBLIC \(String(decoding: encoded, as: UTF8.self))")
        return frames
    }
    private func assertDraft(_ expected: String) throws {
        let source = element("draft.source")
        if expected.isEmpty {
            XCTAssertTrue(!source.exists || textValue(source).isEmpty)
        } else {
            let matches = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@ OR value == %@", expected, expected), object: source)
            XCTAssertEqual(XCTWaiter.wait(for: [matches], timeout: 4), .completed)
        }
    }
    private func textValue(_ e: XCUIElement) -> String {
        // The production fixed viewport exposes the complete text as its label;
        // its accessibility value may independently describe caret geometry.
        !e.label.isEmpty ? e.label : ((e.value as? String) ?? "")
    }
    private func cursorMetadata(_ source: XCUIElement) throws -> (cursor: Int, length: Int, visible: Bool) {
        let raw = try XCTUnwrap(source.value as? String)
        let fields = Dictionary(uniqueKeysWithValues: raw.split(separator: ";").compactMap { item -> (String, Int)? in
            let parts = item.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, let value = Int(parts[1]) else { return nil }
            return (String(parts[0]), value)
        })
        return (try XCTUnwrap(fields["cursorUTF16"]), try XCTUnwrap(fields["lengthUTF16"]), fields["caretVisible"] == 1)
    }
    private func assertHostUnchanged(_ host: XCUIElement) { XCTAssertEqual(host.value as? String, originalHost) }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func attach(_ name: String) { let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }

    private func writePublicClipboard(_ text: String? = nil) {
        #if targetEnvironment(simulator)
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text ?? publicMessage]], options: [.localOnly:true, .expirationDate:Date().addingTimeInterval(300)])
        wroteClipboardFixture = true
        #endif
    }
    private func requireNoPasteAlert(stage: String, nativePaste: Bool,
                                     entryPrompts: inout Int, pastePrompts: inout Int) throws {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert: XCUIElement?
        if system.alerts.firstMatch.waitForExistence(timeout: 2) { alert = system.alerts.firstMatch }
        else if app.alerts.firstMatch.exists { alert = app.alerts.firstMatch }
        else { alert = nil }
        guard alert != nil else { return }
        if nativePaste { pastePrompts += 1 } else { entryPrompts += 1 }
        print("V084_STRICT_MANUAL_PASTE_ALERT_PUBLIC stage=\(stage) entryPermissionPrompts=\(entryPrompts) nativePermissionPrompts=\(pastePrompts) decision=LEFT_VISIBLE_NO_PERMISSION_ACCEPTED")
        attach("v084-strict-UNEXPECTED-system-paste-alert-" + stage + "-LEFT_VISIBLE")
        XCTFail("A system alert appeared at \(stage). This strict no-prompt regression must fail and leave it visible, not accept it and report zero prompts.")
        throw FixtureError.unexpectedAlert
    }
    private func requirePastedSource(_ text: String, stage: String,
                                     entryPrompts: inout Int, pastePrompts: inout Int) throws {
        let source = element("recent.original")
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@ OR value == %@", text, text), object: source)
        let result = XCTWaiter.wait(for: [expected], timeout: 5)
        if result != .completed {
            // Catch and count a late system prompt before reporting missing text.
            try requireNoPasteAlert(stage: stage, nativePaste: true, entryPrompts: &entryPrompts, pastePrompts: &pastePrompts)
        }
        XCTAssertEqual(result, .completed)
    }
    private func activateExistingKeyboard(allowSystemPreviewRecovery: Bool = false) throws {
        if element("draft.keyboardRoot").waitForExistence(timeout: 2),
           !allowSystemPreviewRecovery || actualAIControlsExist() { return }
        let globe = ["keyboard.globe", "下一个键盘", "Next keyboard"].map { app.buttons[$0] }.first { $0.exists && $0.isHittable }
        guard let globe else { throw XCTSkip("Real system keyboard switcher unavailable; extension NOT_TESTED.") }
        globe.press(forDuration: 1)
        let ai = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "AI Translate")).firstMatch
        guard ai.waitForExistence(timeout: 4), ai.isHittable else { throw XCTSkip("Actual registered keyboard cannot be selected; no substitute used.") }
        ai.tap()
        if element("draft.keyboardRoot").waitForExistence(timeout: 8),
           !allowSystemPreviewRecovery || actualAIControlsExist() { return }
        guard allowSystemPreviewRecovery else {
            XCTFail("The registered AI keyboard did not expose its existing UI after selection.")
            throw FixtureError.keyboardSetupBlocked
        }
        // The first failed run's actual AX artifact showed Apple's
        // UIKeyboardLayoutStar Preview after selecting the real AI row. Recover
        // only that observed setup state, not arbitrary missing controls.
        guard element("UIKeyboardLayoutStar Preview").exists,
              app.keyboards.keys["q"].exists, systemNextKeyboardButton() != nil else {
            attach("v084-setup-keyboard-unavailable-BLOCKED-NOT_PASTE")
            print("V084_KEYBOARD_SETUP_PUBLIC status=BLOCKED reason=noConfirmedApplePreviewOrSwitcher clipboardActions=0 permissionChanges=0")
            XCTFail("SETUP_BLOCKED: the actual AI keyboard is unavailable and the observed Apple-preview recovery condition is absent.")
            throw FixtureError.keyboardSetupBlocked
        }
        attach("v084-setup-apple-preview-after-AI-selection-NOT_PASTE")
        print("V084_KEYBOARD_SETUP_PUBLIC applePreviewConfirmed=true selectedRealAIRow=true ownControlsVisible=false recovery=boundedExistingNextKeyboardOnly")
        for attempt in 1...3 {
            guard let next = systemNextKeyboardButton() else { break }
            next.tap()
            let root = element("draft.keyboardRoot")
            let loaded = root.waitForExistence(timeout: 3) && actualAIControlsExist()
            print("V084_KEYBOARD_SETUP_PUBLIC nextKeyboardTap=\(attempt) ownRootAndControlsVisible=\(loaded) clipboardActions=0 permissionChanges=0")
            if loaded { return }
        }
        attach("v084-setup-existing-keyboard-cycle-exhausted-BLOCKED-NOT_PASTE")
        print("V084_KEYBOARD_SETUP_PUBLIC status=BLOCKED reason=existingKeyboardCycleExhausted clipboardActions=0 permissionChanges=0")
        XCTFail("SETUP_BLOCKED: three bounded existing-keyboard switches did not load the actual AI keyboard; paste acceptance has not started.")
        throw FixtureError.keyboardSetupBlocked
    }
    private func actualAIControlsExist() -> Bool {
        ["draft.key.q", "draft.mode", "draft.hostMode", "draft.aiMode", "draft.recentMode"].contains { app.buttons[$0].exists }
    }
    private func systemNextKeyboardButton() -> XCUIElement? {
        ["下一个键盘", "Next keyboard"].map { app.buttons[$0] }.first { $0.exists && $0.isHittable }
    }
    private func registerSimulatorKeyboard() throws -> Bool {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences"); settings.launch()
        try keyboardList(settings)
        if !settings.cells["com.sanj.transkey.keyboard"].exists {
            try tapSettings(["添加新键盘…", "添加新键盘", "Add New Keyboard…", "Add New Keyboard..."], in: settings)
            try tapSettings(["译键", "TransKey", "AI翻译键盘", "AI Translator", "AI Chat Translator", "AI Translate"], in: settings)
        }
        try openKeyboard(settings)
        let access = fullAccess(settings)
        XCTAssertTrue(access.waitForExistence(timeout: 4))
        let before = access.value as? String == "1"
        if !before { try setAccess(true, access: access, settings: settings) }
        return before
    }
    private func keyboardList(_ settings: XCUIApplication) throws {
        for _ in 0..<6 {
            if settingsCell(["通用", "General"], in: settings) != nil { break }
            let back = settings.navigationBars.buttons.firstMatch
            guard back.exists && back.isHittable else { break }; back.tap()
        }
        try tapSettings(["通用", "General"], in: settings)
        try tapSettings(["键盘", "Keyboard"], in: settings)
        try tapSettings(["KEYBOARDS", "Keyboards", "键盘"], in: settings)
    }
    private func openKeyboard(_ settings: XCUIApplication) throws {
        try tapSettings(["AI翻译键盘 — 译键", "AI Translator — TransKey",
                         "com.sanj.transkey.keyboard", "AI翻译键盘", "AI Translator",
                         "译键", "TransKey", "AI Translate — AI Chat Translator",
                         "AI Translate", "AI Chat Translator"], in: settings)
    }
    private func fullAccess(_ settings: XCUIApplication) -> XCUIElement {
        settings.switches.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "完全访问", "Full Access")).firstMatch
    }
    private func setAccess(_ enabled: Bool, access: XCUIElement, settings: XCUIApplication) throws {
        guard access.exists && access.isHittable else { throw FixtureError.settingsUnavailable }
        access.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
        if enabled {
            let alert = settings.alerts.firstMatch
            if alert.waitForExistence(timeout: 2) {
                let text = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
                guard text.contains("完全访问") || text.localizedCaseInsensitiveContains("full access") else { throw FixtureError.unexpectedAlert }
                let allow = alert.buttons["允许"].exists ? alert.buttons["允许"] : alert.buttons["Allow"]
                XCTAssertTrue(allow.exists); allow.tap()
            }
        }
        XCTAssertEqual(access.value as? String, enabled ? "1" : "0")
    }
    private func settingsCell(_ labels: [String], in settings: XCUIApplication) -> XCUIElement? {
        for label in labels {
            let exact = settings.cells.matching(NSPredicate(format: "label == %@ OR identifier == %@ OR label BEGINSWITH %@", label, label, label + "、")).firstMatch
            let child = settings.cells.containing(.staticText, identifier: label).firstMatch
            for item in [exact, child] where item.exists {
                let frame = item.frame
                if frame.width > 0 && frame.height > 0 && frame.minX >= 0 && settings.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) { return item }
            }
        }
        return nil
    }
    private func tapSettings(_ labels: [String], in settings: XCUIApplication) throws {
        for _ in 0..<7 {
            if let cell = settingsCell(labels, in: settings) { cell.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap(); return }
            settings.swipeUp()
        }
        throw XCTSkip("Expected Simulator Settings keyboard item unavailable; no alternative fixture injection.")
    }
    private func dismissOnlyKnownContainerWarning() {
        let alert = app.alerts.firstMatch
        guard alert.waitForExistence(timeout: 2) else { return }
        let message = "共享容器不可用。请检查 App Group 签名；键盘需允许完全访问。"
        for _ in 0..<2 {
            guard alert.exists else { return }
            guard alert.staticTexts["操作提示"].exists, alert.staticTexts[message].exists,
                  alert.buttons["知道了"].exists, alert.buttons.count == 1 else { XCTFail("Unexpected startup alert, left visible."); return }
            alert.buttons["知道了"].tap()
        }
    }
    private func cleanUpOwnFixture() {
        #if targetEnvironment(simulator)
        if wroteClipboardFixture { UIPasteboard.general.setItems([], options: [.localOnly:true]) }
        if originalFullAccess == false {
            let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences"); settings.launch()
            do { try keyboardList(settings); try openKeyboard(settings); try setAccess(false, access: fullAccess(settings), settings: settings) }
            catch { print("V084_SIMULATOR_CLEANUP fullAccessRestore=NOT_COMPLETED") }
        }
        #endif
    }
    private enum FixtureError: Error { case modeUnavailable, geometryUnavailable, settingsUnavailable, unexpectedAlert, keyboardSetupBlocked }
}
