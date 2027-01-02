#if !SWIFT_PACKAGE && canImport(UIKit)
import ObjectiveC
import Testing
import UIKit
@testable import AIChatTranslator

@MainActor @Suite(.serialized) struct KeyboardHostIdentityTests {
    private final class Host: NSObject, UITextDocumentProxy {
        // This Swift property would trap if the system's Objective-C getter
        // returned nil. Replace its selector on this fixture class only.
        let documentIdentifier = UUID()
        @objc var rawIdentifier: NSObject? = NSUUID()
        var text = ""
        var selection: String?
        var caret: Int?
        var selectionRange: Range<Int>?
        var contextLimit: Int?
        var delayedPostWriteContextReads = 0
        private var staleBeforeContext: String?
        var changesDocumentOnWrite = false
        var hideBeforeAtPunctuation = false
        var deletes = 0
        var writes = 0
        var acceptsMarks = false
        var acceptsWrites = true
        var marked = ""
        var markedContextLimit: Int?
        var delayNextMark = false
        var deferredMark: String?
        var markReportedAsSelection = false
        var exposesExplicitMarkSelection = false
        var markSelection = NSRange(location: 0, length: 0)
        var markSelectionProbes = 0
        var markWrites = 0
        var onMarkSelectionProbe: (() -> Void)?
        var opaqueMarkInEmptyHost = false
        var omitMarkFromContextAfterCommit = false
        var frozenReadback: (before: String?, after: String?, hasText: Bool)?
        var multiCharDeleteTokens: [String] = []
        var onDeleteBackward: (() -> Void)?
        var hasText: Bool {
            if let frozenReadback { return frozenReadback.hasText }
            return !text.isEmpty || selection != nil || (opaqueMarkInEmptyHost && !marked.isEmpty)
        }
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? {
            if let selectionRange {
                return String(text.dropFirst(selectionRange.lowerBound).prefix(selectionRange.count))
            }
            let explicitlySelected = exposesExplicitMarkSelection &&
                markSelection == NSRange(location: 0, length: marked.utf16.count)
            return !marked.isEmpty && (markReportedAsSelection || explicitlySelected) ? marked : selection
        }
        var documentContextBeforeInput: String? {
            if let frozenReadback { return frozenReadback.before }
            if opaqueMarkInEmptyHost && text.isEmpty { return nil }
            if omitMarkFromContextAfterCommit && writes > 0 { return text }
            if markReportedAsSelection { return text }
            if !marked.isEmpty, let markedContextLimit { return String((text + marked).suffix(markedContextLimit)) }
            let left: Substring
            if delayedPostWriteContextReads > 0, let staleBeforeContext {
                delayedPostWriteContextReads -= 1
                left = staleBeforeContext[...]
            } else {
                left = text.prefix(selectionRange?.lowerBound ?? caret ?? text.count)
            }
            if hideBeforeAtPunctuation && left.last == "!" { return nil }
            return String(contextLimit.map { left.suffix($0) } ?? left) + marked
        }
        var documentContextAfterInput: String? {
            if let frozenReadback { return frozenReadback.after }
            if opaqueMarkInEmptyHost && text.isEmpty { return nil }
            let right = text.dropFirst(selectionRange?.upperBound ?? caret ?? text.count)
            return String(contextLimit.map { right.prefix($0) } ?? right)
        }
        func insertText(_ value: String) {
            writes += 1
            guard acceptsWrites else { return }
            if delayedPostWriteContextReads > 0 {
                staleBeforeContext = String(text.prefix(selectionRange?.lowerBound ?? caret ?? text.count))
            }
            let offset = caret ?? text.count
            let range = selectionRange ?? offset..<offset
            text = String(text.prefix(range.lowerBound)) + value + text.dropFirst(range.upperBound)
            if caret != nil || selectionRange != nil { caret = range.lowerBound + value.count }
            selection = nil; selectionRange = nil
            if changesDocumentOnWrite { rawIdentifier = NSUUID() }
        }
        func deleteBackward() {
            deletes += 1
            let offset = caret ?? text.count
            let range: Range<Int>
            if let selectionRange {
                range = selectionRange
            } else {
                let left = String(text.prefix(offset))
                if let token = multiCharDeleteTokens.first(where: { left.hasSuffix($0) }) {
                    range = max(0, offset - token.count)..<offset
                } else {
                    range = max(0, offset - 1)..<offset
                }
            }
            text = String(text.prefix(range.lowerBound)) + text.dropFirst(range.upperBound)
            if caret != nil || selectionRange != nil { caret = range.lowerBound }
            selectionRange = nil
            onDeleteBackward?()
        }
        func adjustTextPosition(byCharacterOffset offset: Int) {
            caret = max(0, min(text.count, (caret ?? text.count) + offset))
        }
        func setMarkedText(_ markedText: String, selectedRange: NSRange) {
            markWrites += 1
            if delayNextMark {
                deferredMark = markedText; delayNextMark = false
                return
            }
            if acceptsMarks { marked = markedText; markSelection = selectedRange }
            if selectedRange.length > 0 {
                markSelectionProbes += 1
                onMarkSelectionProbe?()
            }
        }
        func unmarkText() { text += marked; marked = "" }

        static func installObjectiveCGetter() throws {
            let selector = #selector(getter: UITextDocumentProxy.documentIdentifier)
            let raw = try #require(class_getInstanceMethod(Self.self, #selector(getter: rawIdentifier)))
            class_replaceMethod(Self.self, selector, method_getImplementation(raw), method_getTypeEncoding(raw))
        }
    }

    @Test(arguments: [
        ("unchanged", "你好"), ("start", "你好"), ("middle", "你好"),
        ("insert", "你们好"), ("delete", "你"), ("replace", "您好")
    ])
    func sendUsesCurrentTextAndDirectlyReplacesVerifiedRange(_ example: (String, String)) async throws {
        try Host.installObjectiveCGetter()
        let (edit, expected) = example
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let gate = SendGate()
        let model = makeSendModel(proxy: { host }, store: local, gate: gate)
        model.type("你好")
        switch edit {
        case "start": model.moveCursor(-1); model.moveCursor(-1)
        case "middle": model.moveCursor(-1)
        case "insert": model.moveCursor(-1); model.type("们")
        case "delete": model.backspace()
        case "replace": host.text = "您好"; host.caret = 1; model.hostChanged()
        default: break
        }
        let writes = host.writes, deletes = host.deletes
        model.translate()
        if edit == "replace" {
            #expect(gate.request == nil && !model.inlineWorking)
            #expect(model.inlineSendNotice?.contains("无法确认全文") == true)
            #expect(host.text == expected && host.writes == writes && host.deletes == deletes)
        } else {
            await waitForSend { gate.request != nil }
            #expect(gate.request?.source == expected)
            #expect(host.text == expected && host.writes == writes && host.deletes == deletes)
            try gate.finish()
            await waitForSend { model.sendCandidates.choosing }
            #expect(host.text == expected && host.writes == writes)
            model.sendCandidates.choose(.gemini)
            await waitForSend { !model.inlineWorking }
            #expect(host.text == "สวัสดี" && model.inlineSendNotice == nil && host.writes == writes + 1)
        }
    }

    @Test func userInitiatedKeyboardSendSubmitsCredentialShapedTextToSelectedProvider() async throws {
        try Host.installObjectiveCGetter()
        // Multiline host replacement remains intentionally preview-only because
        // Return/control characters can be interpreted as host actions.
        for source in UserInitiatedTranslationFixtures.credentialShapedSources
            .filter({ !$0.contains("\n") && !$0.contains("\r") }) {
            let host = Host(), local = try store()
            defer { try? FileManager.default.removeItem(at: local.directory) }
            host.text = source
            host.selectionRange = 0..<source.count
            let gate = SendGate()
            let model = makeSendModel(proxy: { host }, store: local, gate: gate)
            model.enterHostEditing()

            model.translate()
            await waitForSend { gate.request != nil }
            #expect(gate.request?.source == source)
            #expect(gate.request?.settings.selectedProvider == .gemini)
            #expect(host.text == source)

            try gate.cancel()
            await waitForSend { !model.inlineWorking }
            #expect(host.text == source)
        }
    }

    @Test func sendReadsAppleKeyboardEditsPasteAndExplicitSelectionAfterReactivation() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let gate = SendGate()
        let first = makeSendModel(proxy: { host }, store: local, gate: gate)
        first.type("你好")
        first.prepareForHostDisappearance(); first.deactivate()
        host.caret = 1; host.insertText("们") // External keyboard between instances.
        let model = makeSendModel(proxy: { host }, store: local, gate: gate, clipboard: { "！" })
        model.translate()
        #expect(gate.request == nil && model.inlineSendNotice?.contains("无法确认全文") == true)
        host.caret = nil
        model.pasteText()
        #expect(host.text == "你们好！")
        model.translate()
        #expect(gate.request == nil && host.text == "你们好！")
        host.selectionRange = 1..<3
        model.hostChanged(selectionChanged: true)
        model.translate()
        await waitForSend { gate.request != nil }
        #expect(gate.request?.source == "们好" && host.text == "你们好！")
        let deletes = host.deletes
        try gate.finish()
        await waitForSend { model.sendCandidates.choosing }
        #expect(host.text == "你们好！")
        model.sendCandidates.choose(.gemini)
        await waitForSend { !model.inlineWorking }
        #expect(host.text == "你สวัสดี！" && host.deletes == deletes)
        host.text = ""; host.caret = nil; model.hostChanged()
        #expect(!model.canTranslate)
    }

    @Test func sendRejectsEditsAndLateChangesAcrossDocuments() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), other = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let gate = SendGate()
        var current = host
        let model = makeSendModel(proxy: { current }, store: local, gate: gate)
        model.type("你好")
        model.translate()
        await waitForSend { gate.request != nil }
        host.text = "您好"; model.hostChanged()
        try gate.finish()
        await waitForSend { !model.inlineWorking }
        #expect(model.inlineSendNotice?.contains("重新翻译") == true)
        #expect(host.text == "您好" && host.deletes == 0)

        host.selectionRange = 0..<2; model.hostChanged(selectionChanged: true)
        model.translate()
        await waitForSend { gate.request != nil }
        other.text = "另一个输入框"
        current = other; model.hostChanged(selectionChanged: true)
        try gate.finish()
        await waitForSend { !model.inlineWorking }
        #expect(other.text == "另一个输入框" && other.writes == 0)

        current = host; model.hostChanged()
        host.selectionRange = 0..<2; model.hostChanged(selectionChanged: true)
        model.translate()
        await waitForSend { gate.request != nil }
        host.selectionRange = 1..<2 // No callback: final proxy readback must detect it.
        try gate.finish()
        await waitForSend { !model.inlineWorking }
        #expect(model.inlineSendNotice?.contains("重新翻译") == true && host.text == "您好")
    }

    @Test func clippedOrUnreadableContextDoesNotStartTranslationOrModifyHost() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let gate = SendGate()
        host.text = String(repeating: "长", count: 300); host.caret = 150; host.contextLimit = 6
        let model = makeSendModel(proxy: { host }, store: local, gate: gate)
        model.translate()
        #expect(gate.request == nil && model.inlineSendNotice?.contains("无法确认全文") == true)
        #expect(host.text.count == 300 && host.deletes == 0 && host.writes == 0)
        host.contextLimit = 0
        model.translate()
        #expect(gate.request == nil && model.notice.contains("iOS 未提供当前文字"))
        host.rawIdentifier = nil
        model.translate()
        #expect(gate.request == nil && model.notice.contains("无法确认当前输入框"))
    }

    @MainActor private final class SendGate {
        var request: TranslationRequest?
        var completion: CheckedContinuation<TranslationResult, any Error>?
        func translate(_ request: TranslationRequest) async throws -> TranslationResult {
            self.request = request
            return try await withCheckedThrowingContinuation { completion = $0 }
        }
        func finish() throws {
            let request = try #require(request)
            let completion = try #require(completion)
            self.request = nil; self.completion = nil
            completion.resume(returning: try TranslationResult(requestID: request.id, text: "สวัสดี", provider: "HOST_TEST_ONLY"))
        }
        func cancel() throws {
            let completion = try #require(completion)
            request = nil; self.completion = nil
            completion.resume(throwing: CancellationError())
        }
    }

    private func makeSendModel(proxy: @escaping () -> (any UITextDocumentProxy)?, store: KeyboardDraftStore,
                               gate: SendGate, clipboard: @escaping () -> String? = { nil }) -> StandaloneKeyboardCoordinator {
        var settings = TranslationSettings()
        settings.selectedProvider = .gemini
        let model = StandaloneKeyboardCoordinator(proxy: proxy, fullAccess: { true }, localStore: store,
            readClipboardForExplicitEntry: clipboard, readSendSettings: { settings }, inlineTranslator: gate.translate)
        model.activate()
        return model
    }

    private func waitForSend(_ predicate: () -> Bool) async {
        for _ in 0..<1000 {
            if predicate() { return }
            await Task.yield()
        }
        #expect(predicate())
    }

    @Test(arguments: [
        ("zhongguo", "中国", "🇨🇳"), ("ai", "爱", "❤️"),
        ("gou", "狗", "🐶"), ("mao", "猫", "🐱"),
        ("shengri", "生日", "🎂"), ("jiating", "家庭", "👨‍👩‍👧‍👦")
    ])
    func semanticEmojiAppearsOnlyAfterAConfirmedCandidate(_ example: (String, String, String)) throws {
        let (spelling, word, emoji) = example
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        host.acceptsMarks = true
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let model = try numberPrefixKeyboard(proxy: { host }, store: local)
        try selectSemanticWord(word, spelled: spelling, in: model)
        let offer = try #require(model.semanticEmojiOffer)
        #expect(offer.values.first == emoji)
        #expect(host.text == word && host.writes == 1)
        model.hostChanged(selectionChanged: true)
        #expect(model.semanticEmojiOffer?.id == offer.id, "An unchanged UIKit echo preserves the offer.")
        let candidateGeneration = model.candidateGeneration
        model.chooseSemanticEmoji(emoji, offerID: offer.id)
        model.chooseSemanticEmoji(emoji, offerID: offer.id)
        #expect(host.text.unicodeScalars.map(\.value) == (word + emoji).unicodeScalars.map(\.value))
        #expect(host.writes == 2 && model.semanticEmojiOffer == nil)
        #expect(model.candidateGeneration != candidateGeneration)
        #expect(model.recentEmoji.contains(emoji))
    }

    @Test func semanticEmojiScopeInvalidatesAndSpaceLearningStaysSeparate() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), second = Host(), local = try store()
        host.acceptsMarks = true
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let learning = PinyinSelectionCounts(file: local.directory.appendingPathComponent("semantic-learning.json"))
        var current = host
        let model = StandaloneKeyboardCoordinator(proxy: { current }, fullAccess: { false }, localStore: local,
            dictionaryURL: try #require(LocalPinyinEngine.bundledDictionaryURL),
            lexiconURL: try #require(PinyinLexicon.bundled), pinyinLearning: learning, nativeHostComposition: true)
        model.activate()
        for letter in "zhongguo" { model.type(String(letter)) }
        #expect(model.candidates.first?.text == "中国")
        model.space()
        let offer = try #require(model.semanticEmojiOffer)
        let selected = PinyinSelectionCounts.digest("zhongguo")
        let chosen = PinyinSelectionCounts.digest("中国")
        #expect(try learning.load().bySpelling[selected]?[chosen]?.count == 1)
        model.chooseSemanticEmoji("🇨🇳", offerID: offer.id)
        #expect(try learning.load().bySpelling[selected]?[chosen]?.count == 1)

        try selectSemanticWord("中国", spelled: "zhongguo", in: model)
        let cursorOffer = try #require(model.semanticEmojiOffer)
        host.selection = "国"
        model.hostChanged(selectionChanged: true)
        #expect(model.semanticEmojiOffer == nil)
        model.chooseSemanticEmoji("🇨🇳", offerID: cursorOffer.id)
        #expect(host.text == "中国🇨🇳中国")
        host.selection = nil

        try selectSemanticWord("中国", spelled: "zhongguo", in: model)
        model.type("n")
        #expect(model.semanticEmojiOffer == nil && model.compositionText == "n")
        model.backspace()
        try selectSemanticWord("中国", spelled: "zhongguo", in: model)
        model.backspace()
        #expect(model.semanticEmojiOffer == nil)
        try selectSemanticWord("中国", spelled: "zhongguo", in: model)
        let old = try #require(model.semanticEmojiOffer)
        current = second
        // A queued button cannot write into a new document even before UIKit's callback.
        model.chooseSemanticEmoji("🇨🇳", offerID: old.id)
        #expect(second.writes == 0)
        model.hostChanged()
        #expect(model.semanticEmojiOffer == nil)

        current = host
        model.hostChanged()
        try selectSemanticWord("中国", spelled: "zhongguo", in: model)
        model.prepareForHostDisappearance()
        model.deactivate()
        model.activate()
        #expect(model.semanticEmojiOffer == nil)
        try selectSemanticWord("帐", spelled: "zhang", in: model)
        #expect(model.semanticEmojiOffer == nil)
    }

    @Test func semanticEmojiUsesDraftRevisionAndRequiresVerifiedHostWrite() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        host.acceptsMarks = true
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let model = try numberPrefixKeyboard(proxy: { host }, store: local)
        model.beginAIComposition()
        try selectSemanticWord("中国", spelled: "zhongguo", in: model)
        let offer = try #require(model.semanticEmojiOffer)
        model.chooseSemanticEmoji("🇨🇳", offerID: offer.id)
        #expect(model.committedText == "中国🇨🇳" && host.text.isEmpty)
        try selectSemanticWord("爱", spelled: "ai", in: model)
        model.moveDraftCursor(toUTF16: 0)
        #expect(model.semanticEmojiOffer == nil)

        model.enterHostEditing()
        host.acceptsWrites = false
        try selectSemanticWord("中国", spelled: "zhongguo", in: model)
        #expect(host.writes == 1 && host.text.isEmpty && model.semanticEmojiOffer == nil)
    }

    private func selectSemanticWord(_ word: String, spelled spelling: String,
                                    in model: StandaloneKeyboardCoordinator) throws {
        for letter in spelling { model.type(String(letter)) }
        #expect(model.semanticEmojiOffer == nil)
        let generation = model.candidateGeneration
        let candidates = stride(from: 0, to: model.candidateCount, by: 64).lazy.flatMap {
            model.candidatePresentationPage(offset: $0, limit: 64, generation: generation)
        }
        let target = try #require(candidates.first { $0.text == word })
        model.choose(target.index, generation: generation)
    }

    @Test func confirmedNativeCandidatePromotesAcrossModesAndFailedWritesDoNotLearn() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        host.acceptsMarks = true
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let learning = PinyinSelectionCounts(file: local.directory.appendingPathComponent("learning.json"))
        let dictionary = try #require(LocalPinyinEngine.bundledDictionaryURL)
        let lexicon = try #require(PinyinLexicon.bundled)
        func makeKeyboard(for host: Host) -> StandaloneKeyboardCoordinator {
            let keyboard = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local,
                dictionaryURL: dictionary, lexiconURL: lexicon, pinyinLearning: learning, nativeHostComposition: true)
            keyboard.activate()
            return keyboard
        }
        func typeZhang(in keyboard: StandaloneKeyboardCoordinator) {
            for letter in "zhang" { keyboard.type(String(letter)) }
        }
        func choice(_ text: String, in keyboard: StandaloneKeyboardCoordinator) throws -> PinyinCandidate {
            let generation = keyboard.candidateGeneration
            return try #require(stride(from: 0, to: keyboard.candidateCount, by: 24).lazy.flatMap {
                keyboard.candidatePresentationPage(offset: $0, limit: 24, generation: generation)
            }.first { $0.text == text })
        }
        let hostKeyboard = makeKeyboard(for: host)
        typeZhang(in: hostKeyboard)
        let target = try choice("帐", in: hostKeyboard)
        #expect(target.index > 0)
        hostKeyboard.choose(target.index, generation: UUID())
        #expect(host.writes == 0)
        #expect(try learning.load().bySpelling.isEmpty)
        hostKeyboard.choose(target.index, generation: hostKeyboard.candidateGeneration)
        #expect(host.text == "帐" && host.writes == 1)
        hostKeyboard.prepareForHostDisappearance()
        hostKeyboard.deactivate()

        let restarted = makeKeyboard(for: host)
        typeZhang(in: restarted)
        #expect(restarted.candidates.first?.text == "帐")
        restarted.nextCandidate()
        restarted.space()
        #expect(host.text == "帐帐" && host.writes == 2)
        restarted.beginAIComposition()
        typeZhang(in: restarted)
        let other = try choice("章", in: restarted)
        for _ in 0..<3 {
            let chapter = try choice("章", in: restarted)
            restarted.choose(chapter.index, generation: restarted.candidateGeneration)
            typeZhang(in: restarted)
        }
        #expect(other.index > 0 && restarted.candidates.first?.text == "章")
        #expect(restarted.draft.committedText == "章章章" && host.text == "帐帐")
        let chapterUsage = try learning.load().bySpelling[PinyinSelectionCounts.digest("zhang")]?[PinyinSelectionCounts.digest("章")]?.count
        #expect(chapterUsage == 3)

        let rejected = Host()
        rejected.acceptsWrites = false
        restarted.prepareForHostDisappearance()
        restarted.deactivate()
        let otherKeyboard = makeKeyboard(for: rejected)
        otherKeyboard.enterHostEditing()
        typeZhang(in: otherKeyboard)
        let reject = try choice("涨", in: otherKeyboard)
        otherKeyboard.choose(reject.index, generation: otherKeyboard.candidateGeneration)
        #expect(rejected.text.isEmpty)
        #expect(try learning.load().bySpelling[PinyinSelectionCounts.digest("zhang")]?[PinyinSelectionCounts.digest("涨")] == nil)
    }

    @Test func shiCandidateLearnsFromBoundedAndDelayedHostReadbackAcrossEditors() async throws {
        try Host.installObjectiveCGetter()
        let local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let learning = PinyinSelectionCounts(file: local.directory.appendingPathComponent("shi-learning.json"))
        let date = Date()
        let frequencyOnly = PinyinLearningSelection(pinyin: "shi", isExplicit: false)
        for _ in 0..<44 { _ = learning.record(frequencyOnly, word: "是", at: date) }
        for _ in 0..<8 { _ = learning.record(frequencyOnly, word: "事", at: date) }
        let dictionary = try #require(LocalPinyinEngine.bundledDictionaryURL)
        let lexicon = try #require(PinyinLexicon.bundled)
        func open(_ host: Host) -> StandaloneKeyboardCoordinator {
            let keyboard = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local,
                dictionaryURL: dictionary, lexiconURL: lexicon, pinyinLearning: learning)
            keyboard.activate()
            return keyboard
        }
        func typeShi(_ keyboard: StandaloneKeyboardCoordinator) {
            for key in "shi" { keyboard.type(String(key)) }
        }
        func order(_ keyboard: StandaloneKeyboardCoordinator) -> [String] {
            Array(keyboard.candidates.prefix(2)).map(\.text)
        }
        let first = Host()
        first.text = "岁月静好"
        first.contextLimit = 4
        let keyboard = open(first)
        typeShi(keyboard)
        #expect(order(keyboard) == ["是", "事"])
        let target = try #require(keyboard.candidates.first { $0.text == "事" })
        keyboard.choose(target.index, generation: keyboard.candidateGeneration)
        #expect(first.text == "岁月静好事" && first.writes == 1 && keyboard.hostPendingInput == nil)
        keyboard.prepareForHostDisappearance()
        keyboard.deactivate()

        let second = Host()
        second.text = "新草稿"
        let reopened = open(second)
        typeShi(reopened)
        #expect(order(reopened) == ["事", "是"])
        second.delayedPostWriteContextReads = 4
        let preferred = try #require(reopened.candidates.first { $0.text == "是" })
        reopened.choose(preferred.index, generation: reopened.candidateGeneration)
        for _ in 0..<24 {
            if reopened.hostPendingInput == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(second.text == "新草稿是" && second.writes == 1 && reopened.hostPendingInput == nil)
        typeShi(reopened)
        #expect(order(reopened) == ["是", "事"])
    }

    @Test func confirmedEmojiUpdatesRecentsAcrossRecreationAndKeepsComposedGraphemes() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let dictionary = try #require(LocalPinyinEngine.bundledDictionaryURL)
        let keyboard = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local, dictionaryURL: dictionary)
        keyboard.activate()
        keyboard.insertEmoji("👍🏽")
        keyboard.insertEmoji("🇹🇭")
        #expect(host.text == "👍🏽🇹🇭" && host.text.count == 2)
        #expect(keyboard.recentEmoji == ["🇹🇭", "👍🏽"])
        keyboard.prepareForHostDisappearance()
        keyboard.deactivate()
        let restarted = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local, dictionaryURL: dictionary)
        restarted.activate()
        #expect(restarted.recentEmoji == ["🇹🇭", "👍🏽"])
        restarted.beginAIComposition()
        restarted.insertEmoji("👨‍👩‍👧‍👦")
        #expect(restarted.draft.committedText == "👨‍👩‍👧‍👦" && restarted.draft.committedText.count == 1)
        #expect(host.text == "👍🏽🇹🇭" && restarted.recentEmoji.first == "👨‍👩‍👧‍👦")
    }

    private func store() throws -> KeyboardDraftStore {
        try .init(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    @Test func bridgeAcceptsExactUUIDBytesAndRejectsNilAndUnexpectedObject() throws {
        try Host.installObjectiveCGetter()
        let host = Host()
        let expected = try #require(UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF"))
        host.rawIdentifier = expected as NSUUID
        #expect(UIKitHostDocument.identifier(of: host) == expected)
        host.rawIdentifier = nil
        #expect(UIKitHostDocument.identifier(of: host) == nil)
        host.rawIdentifier = NSString(string: expected.uuidString)
        #expect(UIKitHostDocument.identifier(of: host) == nil)
        #expect(UIKitHostDocument.identifier(of: NSObject()) == nil)
    }

    @Test func thirtyHostTransitionsFenceLatePasteAndKeepOrdinaryKeysWorking() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let reply = RecentReplyCoordinator(settings: { .init() }, fullAccess: { false })
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
                                                   dictionaryURL: dictionary, quickReceiveCoordinator: reply)
        let publicText = "สวัสดีครับ 😊\nพรุ่งนี้เจอกัน 🙏"
        for _ in 0..<30 {
            let known = UUID()
            host.rawIdentifier = known as NSUUID
            model.activate()
            #expect(model.lifecycle.activeDocumentID == known)
            let staleEpoch = reply.nativePasteEpoch
            model.receiveFromToolbar([publicText], epoch: staleEpoch)
            #expect(model.quickReceivePresented && reply.sourceText == publicText)
            let staleAfterPaste = reply.nativePasteEpoch

            model.hostWillChange()
            host.rawIdentifier = nil
            model.hostChanged(); model.hostChanged(selectionChanged: true); model.refresh()
            #expect(model.lifecycle.activeDocumentID == nil && !model.quickReceivePresented)
            #expect(reply.sourceText.isEmpty && reply.translatedText.isEmpty && !model.canUndoHostInsertion)
            model.receiveFromToolbar([publicText], epoch: staleAfterPaste)
            #expect(reply.sourceText.isEmpty)

            let before = host.text
            model.insertEmoji("😊"); model.backspace()
            #expect(host.text == before)
            let deletions = host.deletes
            model.undoHostInsertion()
            #expect(host.deletes == deletions)
            for letter in "nihao" { model.type(String(letter)) }
            let choice = try #require(model.candidates.first(where: { $0.text == "你好" }))
            model.choose(choice.index, generation: model.candidateGeneration)
            #expect(host.text == before + "你好")
            #expect(try store.load()?.hostDocumentID != nil || store.load()?.hostPinyin == nil)

            let next = UUID()
            host.rawIdentifier = next as NSUUID
            model.hostChanged()
            #expect(model.lifecycle.activeDocumentID == next && reply.sourceText.isEmpty)
            model.deactivate()
        }
    }

    @Test func unknownHostCanPreviewAnOwnedDraftButCannotReplaceOrUndo() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.rawIdentifier = nil
        host.selection = "สวัสดีครับ 😊\nพรุ่งนี้เจอกัน 🙏"
        let document = UIKitHostDocument(host)
        let selection = try #require(HostTranslationRange.selected(at: document.point))
        #expect(selection.replace(with: "你好", using: document) == .unchanged)
        #expect(host.writes == 0 && host.deletes == 0)
        host.selection = nil
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store)
        model.activate(); model.beginAIComposition()
        model.draft = .init(committedText: "你好")
        var preview = try KeyboardDraftTranslation(draft: model.draft, settings: model.requestSettings, point: document.point)
        try preview.receive(.init(requestID: preview.request.id, text: "สวัสดี", provider: "UNIT_FIXTURE_ONLY"))
        model.session = preview
        try model.interaction.beginTranslation(); try model.interaction.showPreview()
        model.insert()
        #expect(model.session?.result?.text == "สวัสดี" && model.draft.committedText == "你好")
        #expect(host.writes == 0 && host.deletes == 0 && !model.canUndoHostInsertion)
    }

    @Test func foregroundPasteRecoversOnTheOriginalTapWhenDocumentAppearsLate() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.text = "公开前文后文"; host.caret = 4
        var clipboard = "A"
        var generation = 1
        var reads = 0
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
            readClipboardForExplicitEntry: { reads += 1; return clipboard },
            pasteboardChangeCount: { generation })
        model.activate(); model.pasteText()
        #expect(host.text == "公开前文A后文" && host.writes == 1)
        model.deactivate()
        clipboard = "B"; generation += 1
        host.rawIdentifier = nil
        model.activate()
        model.pasteText()
        #expect(host.writes == 1)
        host.rawIdentifier = NSUUID()
        model.hostChanged(selectionChanged: true)
        try await Task.sleep(for: .milliseconds(140))
        #expect(host.text == "公开前文AB后文" && host.writes == 2 && host.deletes == 0)
        #expect(reads == 2 && model.canTranslate)
    }

    @Test func foregroundPasteSurvivesMissingIdentityAtTheFirstRecheck() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.text = "前后"; host.caret = 1; host.rawIdentifier = nil
        var reads = 0
        var traces: [KeyboardToolbarPasteTrace] = []
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
            readClipboardForExplicitEntry: { reads += 1; return "A" },
            pasteboardChangeCount: { 1 }, recordToolbarPaste: { traces.append($0) })
        model.activate(); model.pasteText()
        try await Task.sleep(for: .milliseconds(90))
        #expect(reads == 0 && host.writes == 0)
        host.rawIdentifier = NSUUID(); model.hostChanged(selectionChanged: true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(host.text == "前A后" && host.writes == 1 && host.deletes == 0)
        #expect(reads == 1 && traces.map(\.outcome) == [.inserted])
        #expect(!model.quickReceivePresented && model.quickReceive.requestID == nil && model.canTranslate)
    }

    @Test func rapidForegroundPasteUsesExactlyOneSnapshotPerTapAcrossTenResumes() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.text = "前后"; host.caret = 1
        var clipboard = "", generation = 0, reads = 0
        var traces: [KeyboardToolbarPasteTrace] = []
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
            readClipboardForExplicitEntry: { reads += 1; return clipboard },
            pasteboardChangeCount: { generation }, recordToolbarPaste: { traces.append($0) })
        for index in 0..<10 {
            generation += 1; clipboard = "样例\(index)🙂"
            host.rawIdentifier = nil
            model.activate(); model.pasteText()
            host.rawIdentifier = NSUUID()
            model.hostChanged(selectionChanged: true)
            try await Task.sleep(for: .milliseconds(110))
            #expect(host.writes == index + 1)
            #expect(model.hostPendingInput == nil && model.canTranslate)
            model.deactivate()
        }
        let middle = (0..<10).map { "样例\($0)🙂" }.joined()
        #expect(host.text == "前" + middle + "后" && reads == 10 && host.deletes == 0)
        #expect(Set(traces.map(\.traceID)).count == 10)
        #expect(traces.allSatisfy { $0.outcome == .inserted && !$0.atClick.documentIdentified &&
            $0.atEnd.documentBound && $0.recheckMilliseconds != nil && $0.clipboardVersionChanged == false })
    }

    @Test func clipboardChangeDuringWaitOrSystemReadNeverWritesAndTheNextTapRecovers() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        var generation = 1, reads = 0
        var clipboard = "A"
        var changeInGetter = false
        var traces: [KeyboardToolbarPasteTrace] = []
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
            readClipboardForExplicitEntry: {
                reads += 1
                if changeInGetter { generation += 1 }
                return clipboard
            }, pasteboardChangeCount: { generation }, recordToolbarPaste: { traces.append($0) })
        host.rawIdentifier = nil
        model.activate(); model.pasteText()
        generation += 1; clipboard = "B"
        host.rawIdentifier = NSUUID(); model.hostChanged()
        try await Task.sleep(for: .milliseconds(110))
        #expect(host.writes == 0 && reads == 0 && model.hostPendingInput == nil)
        changeInGetter = true
        model.pasteText()
        #expect(host.writes == 0 && reads == 1 && model.hostPendingInput == nil)
        changeInGetter = false
        model.pasteText()
        #expect(host.text == "B" && host.writes == 1 && reads == 2)
        #expect(traces.map(\.outcome) == [.clipboardChanged, .clipboardChanged, .inserted])
    }

    @Test func supersededOrHiddenToolbarPasteCannotWriteAfterAReopen() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        var generation = 1
        var clipboard = "A"
        var reads = 0
        var traces: [KeyboardToolbarPasteTrace] = []
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
            readClipboardForExplicitEntry: { reads += 1; return clipboard },
            pasteboardChangeCount: { generation }, recordToolbarPaste: { traces.append($0) })
        host.rawIdentifier = nil
        model.activate(); model.pasteText()
        generation += 1; clipboard = "B"
        model.pasteText()
        model.deactivate()
        host.rawIdentifier = NSUUID(); model.activate()
        try await Task.sleep(for: .milliseconds(110))
        #expect(reads == 0 && host.writes == 0)
        model.pasteText()
        #expect(host.text == "B" && reads == 1 && host.writes == 1)
        #expect(traces.map(\.outcome) == [.superseded, .inactive, .inserted])
    }

    @Test func aSecondCaretOrFieldDuringRecheckCannotInheritAnEarlierPaste() async throws {
        try Host.installObjectiveCGetter()
        let first = Host(), second = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        var host = first
        first.text = "公开前后"; first.caret = 2
        second.text = first.text; second.caret = 2
        var reads = 0
        var traces: [KeyboardToolbarPasteTrace] = []
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
            readClipboardForExplicitEntry: { reads += 1; return "样例" },
            pasteboardChangeCount: { 1 }, recordToolbarPaste: { traces.append($0) })
        first.rawIdentifier = nil
        model.activate(); model.pasteText()
        first.rawIdentifier = NSUUID(); model.hostChanged(selectionChanged: true)
        host = second; model.hostChanged(selectionChanged: true)
        try await Task.sleep(for: .milliseconds(110))
        #expect(first.writes == 0 && second.writes == 0 && reads == 0)
        #expect(traces.map(\.outcome) == [.positionChanged])
        model.pasteText()
        #expect(second.text == "公开样例前后" && second.writes == 1 && reads == 1)
    }

    @Test func unavailableCaretAndUnconfirmedPinyinRemainProtected() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let dict = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        var reads = 0
        var traces: [KeyboardToolbarPasteTrace] = []
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
            dictionaryURL: dict, readClipboardForExplicitEntry: { reads += 1; return "普通粘贴" },
            pasteboardChangeCount: { 1 }, recordToolbarPaste: { traces.append($0) })
        host.rawIdentifier = nil
        model.activate(); model.pasteText()
        try await Task.sleep(for: .milliseconds(310))
        #expect(model.notice == "输入框位置无法确认，未粘贴。" && reads == 0 && host.writes == 0)
        host.rawIdentifier = NSUUID(); model.hostChanged()
        #expect(reads == 0 && host.writes == 0)
        model.type("n")
        model.pasteText()
        #expect(model.compositionText == "n" && reads == 0 && host.writes == 0)
        model.deactivate(); model.activate()
        #expect(model.compositionText.isEmpty && !model.hostNeedsRebind && !model.foreignHostComposition && model.candidates.isEmpty)
        model.pasteText()
        #expect(host.text == "普通粘贴" && reads == 1 && host.writes == 1)
        #expect(traces.map(\.outcome) == [.documentUnavailable, .composing, .inserted])
    }

    @Test func pasteInAnotherDocumentPreservesTheOriginalPinyinAndUnblocksSend() throws {
        try Host.installObjectiveCGetter()
        let original = Host(), destination = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        original.text = "旧"; original.acceptsMarks = true
        destination.text = "前后"; destination.caret = 1
        var focused = original
        var reads = 0
        var traces: [KeyboardToolbarPasteTrace] = []
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { focused }, fullAccess: { true }, localStore: local,
            dictionaryURL: dictionary, nativeHostComposition: true,
            readClipboardForExplicitEntry: { reads += 1; return "https://example.com/" },
            pasteboardChangeCount: { 1 }, recordToolbarPaste: { traces.append($0) })
        model.activate()
        for key in "ni" { model.type(String(key)) }
        #expect(original.marked == "ni")
        #expect(try local.load()?.hostPinyin == nil)
        focused = destination
        model.hostChanged(selectionChanged: true)
        #expect(!model.foreignHostComposition && !model.hostNeedsRebind && model.compositionText.isEmpty && model.candidates.isEmpty)
        #expect(model.canTranslate)
        model.pasteText()
        #expect(traces.map(\.outcome) == [.inserted])
        #expect(traces.last?.atClick.compositionScope == KeyboardToolbarPasteTrace.CompositionScope.none)
        #expect(destination.text == "前https://example.com/后" && destination.writes == 1 && destination.deletes == 0)
        #expect(original.text == "旧" && original.marked.isEmpty && original.writes == 0 && reads == 1)
        #expect(try local.load()?.hostPinyin == nil)
        focused = original
        model.hostChanged(selectionChanged: true)
        #expect(!model.foreignHostComposition && !model.hostNeedsRebind && model.compositionText.isEmpty)
        #expect(model.canTranslate)
    }

    @Test func webURLPasteKeepsQueryAndInsertsOnceAtTheVerifiedCaret() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let link = "https://example.com/reel/sample/?token=abc%2Bdef=="
        board.url = try #require(URL(string: link))
        #expect(board.numberOfItems == 1 && board.hasURLs)
        host.text = "前后"; host.caret = 1
        var reads = 0
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
            readClipboardForExplicitEntry: { reads += 1; return ExplicitRecentPaste.read(from: board) },
            pasteboardChangeCount: { board.changeCount })
        model.activate(); model.pasteText()
        #expect(host.text == "前" + link + "后" && host.writes == 1 && host.deletes == 0 && reads == 1)
        #expect(model.quickReceive.requestID == nil && !model.quickReceivePresented)

        board.items = [["public.url": try #require(URL(string: link))], ["public.utf8-plain-text": "B"]]
        #expect(ExplicitRecentPaste.read(from: board) == nil)
        board.image = UIImage(systemName: "star")
        #expect(ExplicitRecentPaste.read(from: board) == nil)
    }

    @Test func plainPasteCommitsLiteralTextToTheActiveEditorWithoutReceiving() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        var clipboard = "你好\nhello🙂"
        var reads = 0
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
            readClipboardForExplicitEntry: { reads += 1; return clipboard })
        model.activate()
        #expect(reads == 0)
        try local.saveToolbarPreference(.init(receiveSelected: true, pasteboardChangeCount: 1))
        model.pasteText()
        #expect(host.text == clipboard && host.writes == 1 && host.deletes == 0)
        #expect(model.canTranslate && model.compositionText.isEmpty)
        #expect(!model.quickReceivePresented && model.quickReceive.requestID == nil && !model.inlineWorking)

        model.beginAIComposition()
        clipboard = "nihao"
        model.pasteText()
        #expect(reads == 2 && model.draft.committedText.isEmpty && model.compositionText.isEmpty)
        #expect(host.text == "你好\nhello🙂nihao" && host.writes == 2 && model.state == .hostEditing)
    }

    @Test func pasteFromAICompositionStillTargetsChatEditorAndPreservesIndependentDraft() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.text = "聊天输入框已有文字"
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
            readClipboardForExplicitEntry: { "粘贴内容🙂" })
        model.activate(); model.beginAIComposition()
        model.draft = .init(committedText: "原有AI草稿")
        model.pasteText()
        #expect(host.text == "聊天输入框已有文字粘贴内容🙂" && host.writes == 1)
        #expect(model.draft.committedText == "原有AI草稿")
        #expect(model.state == .hostEditing && model.hostPendingInput == nil)
    }

    @Test(arguments: ["start", "middle", "end", "delayed"])
    func longMultilineToolbarPasteUsesOneProxyWriteAndLeavesDirectInputUsable(_ position: String) throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let pasted = String(repeating: "长段中文聊天，含标点、emoji🙂和换行。\n", count: 110) +
            "最后一行：这是受限回读确认的唯一新尾部。✅"
        #expect((1500...4000).contains(pasted.count))
        let left = "输入框前文"
        let right = "输入框后文"
        host.text = left + right
        switch position {
        case "start": host.caret = 0
        case "middle": host.caret = left.count
        case "delayed":
            host.caret = left.count
            host.delayedPostWriteContextReads = 1
        default: host.caret = host.text.count
        }
        host.contextLimit = 96
        let expected = String(host.text.prefix(host.caret ?? 0)) + pasted + String(host.text.dropFirst(host.caret ?? 0))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
            readClipboardForExplicitEntry: { pasted })
        model.activate()
        model.pasteText()

        #expect(host.text == expected && host.writes == 1 && host.deletes == 0)
        #expect(model.hostPendingInput == nil && model.state == .hostEditing)
        #expect(model.notice.isEmpty)
        // The bounded observation must not leave the keyboard blocked. Return
        // to a full readback only to prove the next ordinary key still uses its
        // unchanged exact-verification path.
        host.contextLimit = nil
        let caretAfterPaste = host.caret ?? expected.count
        let expectedAfterTyping = String(expected.prefix(caretAfterPaste)) + "！" +
            String(expected.dropFirst(caretAfterPaste))
        model.type("！")
        #expect(host.writes == 2 && host.text == expectedAfterTyping && model.hostPendingInput == nil)
    }

    @Test func unverifiedLongToolbarPasteNeverLocksKeyboardOrIssuesAutomaticSecondWrite() throws {
        try Host.installObjectiveCGetter()
        let pasted = String(repeating: "失败路径中文多行🙂。\n", count: 160) + "最后一行：不锁死键盘。"
        for mode in ["rejected", "changedDocument"] {
            let host = Host(), local = try store()
            defer { try? FileManager.default.removeItem(at: local.directory) }
            host.text = "原聊天内容"; host.caret = host.text.count; host.contextLimit = 96
            if mode == "rejected" { host.acceptsWrites = false }
            else { host.changesDocumentOnWrite = true }
            var traces: [KeyboardToolbarPasteTrace] = []
            let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
                readClipboardForExplicitEntry: { pasted }, recordToolbarPaste: { traces.append($0) })
            model.activate(); model.pasteText()
            #expect(model.hostPendingInput == nil && model.activeHostPendingInput == nil)
            #expect(model.notice.isEmpty)
            #expect(host.writes == 1 && host.deletes == 0)
            #expect(traces.map(\.outcome) == [.writeUnverified])
            host.acceptsWrites = true
            host.changesDocumentOnWrite = false
            host.contextLimit = nil
            model.type("！")
            #expect(host.writes == 2 && host.deletes == 0 && model.hostPendingInput == nil)
        }
    }

    @Test func repeatedSingleLineAndDelayedLongToolbarPasteNeverLocksKeyboard() throws {
        try Host.installObjectiveCGetter()
        // 1. Repeatedly pasting the exact same long multiline text causes
        // boundedTail on the first paste and unknown readback on subsequent
        // pastes (because the previous tail already matches). Keyboard must
        // never lock into hostPendingInput.
        do {
            let host = Host(), local = try store()
            defer { try? FileManager.default.removeItem(at: local.directory) }
            let pasted = String(repeating: "重复粘贴长段中文聊天，包含标点和🙂。\n", count: 90) +
                "末尾标识：重复粘贴测试-END-01。"
            host.text = "前缀"; host.caret = host.text.count; host.contextLimit = 96
            var traces: [KeyboardToolbarPasteTrace] = []
            let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
                readClipboardForExplicitEntry: { pasted }, recordToolbarPaste: { traces.append($0) })
            model.activate()

            model.pasteText()
            model.pasteText()
            model.pasteText()

            #expect(host.writes == 3 && host.deletes == 0)
            #expect(host.text == "前缀" + pasted + pasted + pasted)
            #expect(model.hostPendingInput == nil && model.activeHostPendingInput == nil)
            #expect(model.notice.isEmpty)
            #expect(traces.map(\.outcome) == [.inserted, .writeUnverified, .writeUnverified])
            #expect(model.canTranslate)

            model.openQuickReceive()
            #expect(model.quickReceivePresented)
            model.selectSendToolbar()
            #expect(!model.quickReceivePresented)

            host.contextLimit = nil
            model.type("！")
            #expect(host.writes == 4 && host.text.hasSuffix("！") && model.hostPendingInput == nil)
        }

        // 2. Single-line long text (no newlines) and async delayed readback
        // both return .unknown readback and must stay unlocked and silent.
        for mode in ["singleLine", "asyncDelayed"] {
            let host = Host(), local = try store()
            defer { try? FileManager.default.removeItem(at: local.directory) }
            let pasted = mode == "singleLine"
                ? String(repeating: "无换行长文本内容测试🙂", count: 160)
                : (String(repeating: "异步延迟回读多行测试🙂。\n", count: 110) + "末尾异步测试。")
            host.text = "开场"; host.caret = host.text.count; host.contextLimit = 96
            if mode == "asyncDelayed" { host.delayedPostWriteContextReads = 4 }
            var traces: [KeyboardToolbarPasteTrace] = []
            let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { true }, localStore: local,
                readClipboardForExplicitEntry: { pasted }, recordToolbarPaste: { traces.append($0) })
            model.activate()
            model.pasteText()

            #expect(host.writes == 1 && host.deletes == 0 && host.text == "开场" + pasted)
            #expect(model.hostPendingInput == nil && model.activeHostPendingInput == nil)
            #expect(model.notice.isEmpty)
            #expect(traces.map(\.outcome) == [.writeUnverified])
            #expect(model.canTranslate)
            model.pasteText()
            #expect(host.writes == 2 && model.hostPendingInput == nil && model.notice.isEmpty)
        }
    }

    @Test func toolbarPasteFailureNoticeAutoDismissesWhileSuccessStaysSilent() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        var clipboard: String? = nil
        var permitted = true
        let model = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { permitted },
            localStore: local,
            readClipboardForExplicitEntry: { clipboard },
            transientNoticeDuration: .milliseconds(60)
        )
        model.activate()

        // Empty clipboard / denied paste shows a brief notice that auto-dismisses.
        model.pasteText()
        #expect(model.notice == "没有可粘贴的文字，或未允许粘贴。")
        try await Task.sleep(for: .milliseconds(140))
        #expect(model.notice.isEmpty)

        // Missing Full Access also auto-dismisses.
        permitted = false
        model.pasteText()
        #expect(model.notice == "请先允许键盘完全访问，再粘贴。")
        try await Task.sleep(for: .milliseconds(140))
        #expect(model.notice.isEmpty)

        // Successful exact and boundedTail pastes stay completely silent.
        permitted = true
        clipboard = "短粘贴"
        model.pasteText()
        #expect(host.text == "短粘贴" && model.notice.isEmpty && model.hostPendingInput == nil)

        host.contextLimit = 96
        let longText = String(repeating: "静默长粘贴多行测试。\n", count: 120) + "静默末尾确认。"
        clipboard = longText
        model.pasteText()
        #expect(host.text == "短粘贴" + longText && model.notice.isEmpty && model.hostPendingInput == nil)
        #expect(!model.notice.contains("受限回读") && !model.notice.contains("已尝试粘贴"))
    }

    @Test func hostPendingReviewAllowsReceiveDoesNotCrossLockDocumentsAndRetryPreservesFlags() throws {
        try Host.installObjectiveCGetter()
        let first = Host(), second = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        first.text = "框A"; second.text = "框B"
        var current = first
        var clipboard = "粘贴到框B"
        let model = StandaloneKeyboardCoordinator(
            proxy: { current },
            fullAccess: { true },
            localStore: local,
            readClipboardForExplicitEntry: { clipboard }
        )
        model.activate()
        model.toggleEnglish()

        // Non-toolbar write rejected in field A enters hostPendingInput for field A.
        first.acceptsWrites = false
        model.type("X")
        let pendingA = try #require(model.hostPendingInput)
        #expect(pendingA.documentID == first.rawIdentifier as? UUID)
        #expect(model.activeHostPendingInput == pendingA)

        // Read-only 接收翻译 remains available even while field A awaits review.
        model.openQuickReceive()
        #expect(model.quickReceivePresented)
        model.selectSendToolbar()
        #expect(!model.quickReceivePresented && model.activeHostPendingInput == pendingA)

        // Switching to field B (different documentID) must not cross-lock field B.
        current = second
        model.hostChanged(selectionChanged: true)
        #expect(model.activeHostPendingInput == nil && !model.hasActiveHostPendingInput)
        #expect(model.canTranslate)
        model.type("Y")
        #expect(second.text == "框BY" && second.writes == 1)
        model.pasteText()
        #expect(second.text == "框BY粘贴到框B" && second.writes == 2)
        // Field A's pending review is preserved when returning to field A.
        current = first
        model.hostChanged(selectionChanged: true)
        #expect(model.activeHostPendingInput == pendingA)
        model.acknowledgeHostInput(wasInserted: true, token: pendingA.token)
        #expect(model.hostPendingInput == nil)

        // Persisted hostPendingInput on disk must never be restored across background.
        let longPaste = String(repeating: "重试保留标志长文本🙂。\n", count: 120) + "重试末尾验证。"
        first.acceptsWrites = true
        first.contextLimit = 96
        let docID = try #require(UIKitHostDocument.identifier(of: first))
        let persisted = SavedHostInput(text: longPaste, documentID: docID, invoked: false, isExplicitToolbarPaste: true)
        try local.save(.init(buffer: .init(), pinyin: nil, englishMode: true,
                             interactionState: .hostEditing, hostDocumentID: docID,
                             hostPendingInput: persisted))
        let reopened = StandaloneKeyboardCoordinator(proxy: { first }, fullAccess: { true }, localStore: local,
            readClipboardForExplicitEntry: { clipboard })
        reopened.activate()
        #expect(reopened.hostPendingInput == nil && reopened.activeHostPendingInput == nil)
        // Explicit paste on reopened coordinator writes once and never re-enters a hostPendingInput loop.
        let writesBefore = first.writes
        clipboard = longPaste
        reopened.pasteText()
        #expect(first.writes == writesBefore + 1)
        #expect(reopened.hostPendingInput == nil && reopened.activeHostPendingInput == nil)
        #expect(try local.load()?.hostPendingInput == nil)
        #expect(reopened.notice.isEmpty)
        reopened.pasteText()
        #expect(first.writes == writesBefore + 2 && reopened.hostPendingInput == nil && reopened.notice.isEmpty)
    }

    @Test func plainPasteRespectsFullAccessAndTheOriginalDocument() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        var permitted = false
        var changeDocument = false
        var clipboard: String? = "\n"
        var reads = 0
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { permitted }, localStore: local,
            readClipboardForExplicitEntry: {
                reads += 1
                if changeDocument { host.rawIdentifier = NSUUID() }
                return clipboard
            })
        model.activate()
        model.pasteText()
        #expect(reads == 0)
        permitted = true
        model.pasteText()
        #expect(reads == 1 && host.writes == 0)
        clipboard = nil
        model.pasteText()
        #expect(reads == 2 && host.writes == 0)
        clipboard = "公开样例"
        changeDocument = true
        model.pasteText()
        #expect(reads == 3 && host.writes == 0 && host.deletes == 0)
        #expect(!model.quickReceivePresented && model.quickReceive.requestID == nil)
    }

    @Test func quickReceiveReadsOnceWithoutOptInAndTranslatesWithoutEditingTheHost() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.text = "保留原草稿"
        var settings = TranslationSettings()
        settings.keyboardDirectTranslation = true
        var reads = 0
        var clipboard: String?
        let receiver = RecentReplyCoordinator(settings: { settings }, fullAccess: { true }, translate: { request in
            try TranslationResult(requestID: request.id, text: "你好", provider: "OFFLINE_BOUNDARY_FIXTURE_ONLY")
        })
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            quickReceiveCoordinator: receiver, readClipboardForExplicitEntry: {
                reads += 1
                return clipboard
            })
        #expect(!settings.pasteOnEnteringReceiveMode)
        model.activate()
        model.refresh()
        #expect(reads == 0 && receiver.requestID == nil)
        model.openQuickReceive()
        // Clipboard read is deferred asynchronously so it never blocks the panel transition.
        #expect(model.quickReceivePresented && reads == 0 && receiver.requestID == nil)
        for _ in 0..<20 where reads == 0 { await Task.yield() }
        #expect(model.quickReceivePresented && reads == 1 && receiver.requestID == nil)
        model.closeQuickReceive()
        clipboard = "สวัสดี"
        model.openQuickReceive()
        model.openQuickReceive()
        model.refresh()
        for _ in 0..<20 where reads < 2 { await Task.yield() }
        #expect(reads == 2 && receiver.sourceText == "สวัสดี" && receiver.requestID != nil)
        for _ in 0..<1000 {
            if !receiver.working { break }
            await Task.yield()
        }
        #expect(receiver.translatedText == "你好")
        #expect(host.text == "保留原草稿" && host.writes == 0 && host.deletes == 0)
    }

    @Test func quickReceiveTopTabPersistsAndConsumesOneNewClipboardGenerationOnRecreation() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.text = "PUBLIC_HOST_DRAFT_PRESERVED"
        var settings = TranslationSettings(); settings.keyboardDirectTranslation = true
        var count = 10, reads = 0
        var clipboard: String?
        func reply() -> RecentReplyCoordinator {
            RecentReplyCoordinator(settings: { settings }, fullAccess: { true }, translate: { request in
                try TranslationResult(requestID: request.id, text: "你好", provider: "OFFLINE_BOUNDARY_FIXTURE_ONLY")
            })
        }
        let firstReply = reply()
        let first = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            quickReceiveCoordinator: firstReply, readClipboardForExplicitEntry: {
                reads += 1; return clipboard
            }, pasteboardChangeCount: { count })
        first.activate(); first.openQuickReceive()
        #expect(first.quickReceivePresented && reads == 0)
        for _ in 0..<20 where reads == 0 { await Task.yield() }
        #expect(first.quickReceivePresented && reads == 1)
        #expect(try store.loadToolbarPreference() == .init(receiveSelected: true, pasteboardChangeCount: 10))
        first.deactivate()

        count = 11; clipboard = "สวัสดี"
        let reopenedReply = reply()
        let reopened = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            quickReceiveCoordinator: reopenedReply, readClipboardForExplicitEntry: {
                reads += 1; return clipboard
            }, pasteboardChangeCount: { count })
        reopened.activate()
        #expect(reopened.quickReceivePresented, "The selected top tab must restore as 接收翻译")
        #expect(reads == 1, "activate() must not block synchronously reading UIPasteboard")
        for _ in 0..<20 where reads < 2 { await Task.yield() }
        #expect(reads == 2 && reopenedReply.sourceText == "สวัสดี")
        #expect(reopenedReply.requestID != nil)
        reopened.activate(); reopened.refresh()
        for _ in 0..<10 { await Task.yield() }
        #expect(reads == 2, "Duplicate appearance/refresh must not reread the same clipboard generation")
        for _ in 0..<1000 where reopenedReply.working { await Task.yield() }
        #expect(reopenedReply.translatedText == "你好")
        #expect(host.text == "PUBLIC_HOST_DRAFT_PRESERVED" && host.writes == 0 && host.deletes == 0)

        reopened.selectSendToolbar(); reopened.deactivate()
        let sent = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            quickReceiveCoordinator: reply(), readClipboardForExplicitEntry: { reads += 1; return clipboard },
            pasteboardChangeCount: { count })
        sent.activate()
        for _ in 0..<10 { await Task.yield() }
        #expect(!sent.quickReceivePresented && reads == 2)
        #expect(try store.loadToolbarPreference()?.receiveSelected == false)
    }

    @Test func quickReceiveImageOrMixedClipboardGenerationIsConsumedWithoutModelOrHostWrite() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.text = "PUBLIC_HOST_DRAFT_PRESERVED"
        var count = 20, reads = 0
        let firstReply = RecentReplyCoordinator(fullAccess: { true })
        let first = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            quickReceiveCoordinator: firstReply,
            readClipboardForExplicitEntry: { reads += 1; return nil }, pasteboardChangeCount: { count })
        first.activate(); first.openQuickReceive()
        for _ in 0..<20 where reads < 1 { await Task.yield() }
        #expect(reads == 1)
        first.deactivate()
        count = 21
        let imageReply = RecentReplyCoordinator(fullAccess: { true })
        let imageReopen = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            quickReceiveCoordinator: imageReply,
            readClipboardForExplicitEntry: { reads += 1; return nil }, pasteboardChangeCount: { count })
        imageReopen.activate(); imageReopen.activate(); imageReopen.refresh()
        for _ in 0..<20 where reads < 2 { await Task.yield() }
        #expect(imageReopen.quickReceivePresented && reads == 2)
        #expect(imageReply.sourceText.isEmpty)
        #expect(imageReply.requestID == nil && !imageReply.working)
        #expect(try store.loadToolbarPreference() == .init(receiveSelected: true, pasteboardChangeCount: 21))
        #expect(host.text == "PUBLIC_HOST_DRAFT_PRESERVED" && host.writes == 0 && host.deletes == 0)
        #expect(UserInitiatedPasteControl.allowsReceivePayload(numberOfItems: 1, hasStrings: true, hasImages: false))
        #expect(!UserInitiatedPasteControl.allowsReceivePayload(numberOfItems: 1, hasStrings: false, hasImages: true))
        #expect(!UserInitiatedPasteControl.allowsReceivePayload(numberOfItems: 1, hasStrings: true, hasImages: true))
        #expect(!UserInitiatedPasteControl.allowsReceivePayload(numberOfItems: 2, hasStrings: true, hasImages: false))
    }

    @Test func clipboardReadsDeferDuringLayoutTransitionAndSettleImmediatelyAfterward() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.text = "前后"; host.caret = 1
        var transitioning = true
        var reads = 0
        var generation = 1
        let model = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { true },
            localStore: local,
            readClipboardForExplicitEntry: { reads += 1; return "安全粘贴" },
            pasteboardChangeCount: { generation },
            isInLayoutTransition: { transitioning }
        )
        model.activate()
        model.pasteText()
        // Must not synchronously read UIPasteboard while a lifecycle/layout transition is active.
        #expect(reads == 0 && host.writes == 0)
        transitioning = false
        model.notifyLayoutTransitionSettled()
        #expect(reads == 1 && host.writes == 1 && host.text == "前安全粘贴后")

        // Steady-state tap continues to respond synchronously.
        generation += 1
        model.pasteText()
        #expect(reads == 2 && host.writes == 2 && host.text == "前安全粘贴安全粘贴后")

        // Quick-receive clipboard read cancels cleanly if closed before layout settles.
        transitioning = true
        model.openQuickReceive()
        #expect(model.quickReceivePresented && reads == 2)
        model.selectSendToolbar()
        transitioning = false
        try await Task.sleep(for: .milliseconds(40))
        #expect(!model.quickReceivePresented && reads == 2)
    }

    @Test func markedPinyinAppearsInTheHostAndCandidateCommitsOnlyOnce() throws {
        try Host.installObjectiveCGetter()
        for supportsMark in [true, false] {
            let host = Host(), store = try store()
            defer { try? FileManager.default.removeItem(at: store.directory) }
            host.acceptsMarks = supportsMark; host.text = "公开 "
            let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
            let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
                dictionaryURL: dictionary, nativeHostComposition: true)
            model.activate()
            for key in "nihao" {
                model.type(String(key))
                // Late callbacks from our own marked text must not invalidate it.
                model.hostChanged()
            }
            #expect(host.marked == (supportsMark ? "nihao" : ""))
            #expect(model.showsHostCompositionInRibbon == !supportsMark)
            #expect(host.text == "公开 " && host.writes == 0)
            let choice = try #require(model.candidates.first(where: { $0.text == "你好" }))
            model.choose(choice.index, generation: model.candidateGeneration)
            #expect(host.text == "公开 你好" && host.marked.isEmpty && host.writes == 1)
        }
    }

    @Test func secondSyllableShownByHostIsNotDuplicatedInCandidateRibbon() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.acceptsMarks = true
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()

        for key in "xue" { model.type(String(key)); model.hostChanged() }
        let first = try #require(model.candidates.first(where: { $0.text == "学" }))
        model.choose(first.index, generation: model.candidateGeneration)
        #expect(host.text == "学" && host.marked.isEmpty && host.writes == 1)

        // SwiftUI's TextEditor may expose only the active marked range through
        // UITextDocumentProxy after committed text, omitting that committed prefix.
        host.markedContextLimit = 2
        for key in "bu" { model.type(String(key)); model.hostChanged() }
        #expect(host.text == "学" && host.marked == "bu")
        #expect(!model.showsHostCompositionInRibbon,
                "Pinyin already visible as the host mark must not be repeated in the candidate ribbon")

        let second = try #require(model.candidates.first(where: { $0.text == "不" }))
        model.choose(second.index, generation: model.candidateGeneration)
        #expect(host.text == "学不" && host.marked.isEmpty && host.writes == 2,
                "The second candidate must replace the native mark exactly once")

        model.backspace()
        #expect(host.text == "学" && host.deletes == 1)
        for key in "bu" { model.type(String(key)); model.hostChanged() }
        let continued = try #require(model.candidates.first(where: { $0.text == "不" }))
        model.choose(continued.index, generation: model.candidateGeneration)
        #expect(host.text == "学不" && host.marked.isEmpty && host.writes == 3,
                "Backspace must leave the host ready for another marked syllable")
    }

    @Test func verifiedNativeMarkCapabilitySurvivesKeyboardSwitchOnTheSameHostOnly() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.acceptsMarks = true
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let first = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        first.activate()
        for key in "xue" { first.type(String(key)); first.hostChanged() }
        #expect(host.marked == "xue" && !first.showsHostCompositionInRibbon)
        let xue = try #require(first.candidates.first(where: { $0.text == "学" }))
        first.choose(xue.index, generation: first.candidateGeneration)
        #expect(host.text == "学" && host.marked.isEmpty)

        // Telegram-like proxies can stop exposing a new mark in surrounding
        // context after a committed character. A keyboard switch recreates the
        // coordinator, so only prior direct evidence for this exact document can
        // suppress the duplicate ribbon spelling.
        host.omitMarkFromContextAfterCommit = true
        first.prepareForHostDisappearance(); first.deactivate()
        let reopened = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        reopened.activate()
        for key in "ai" { reopened.type(String(key)); reopened.hostChanged() }
        #expect(host.text == "学" && !reopened.showsHostCompositionInRibbon)
        let ai = try #require(reopened.candidates.first(where: { $0.text == "爱" }))
        reopened.choose(ai.index, generation: reopened.candidateGeneration)
        #expect(host.text == "学爱" && host.writes == 2 && host.marked.isEmpty)

        // The persisted observation cannot bless an unrelated document, even
        // when that other proxy reports the same limited context shape.
        let other = Host(); other.acceptsMarks = false; other.text = "外部"
        let foreign = StandaloneKeyboardCoordinator(proxy: { other }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        foreign.activate()
        for key in "ai" { foreign.type(String(key)); foreign.hostChanged() }
        #expect(foreign.showsHostCompositionInRibbon && other.marked.isEmpty && other.writes == 0)
    }

    @Test func nilInitialActivationDefersSameHostNativeMarkCapabilityRevocation() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.acceptsMarks = true
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let first = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        first.activate()
        for key in "xue" { first.type(String(key)); first.hostChanged() }
        let xue = try #require(first.candidates.first(where: { $0.text == "学" }))
        first.choose(xue.index, generation: first.candidateGeneration)
        #expect(host.text == "学" && host.writes == 1)

        host.omitMarkFromContextAfterCommit = true
        first.prepareForHostDisappearance(); first.deactivate()

        // KeyboardViewController.viewWillAppear can run before its window has
        // attached a document proxy; viewDidAppear then sees this same host.
        var activeProxy: (any UITextDocumentProxy)? = nil
        let reopened = StandaloneKeyboardCoordinator(proxy: { activeProxy }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        reopened.activate()
        activeProxy = host
        reopened.activate()
        for key in "ai" { reopened.type(String(key)); reopened.hostChanged() }
        #expect(!reopened.showsHostCompositionInRibbon && host.marked == "ai" && host.writes == 1)
        let ai = try #require(reopened.candidates.first(where: { $0.text == "爱" }))
        reopened.choose(ai.index, generation: reopened.candidateGeneration)
        #expect(host.text == "学爱" && host.marked.isEmpty && host.writes == 2)
    }

    @Test func nilInitialActivationDoesNotCarryNativeMarkCapabilityToDifferentHost() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), other = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.acceptsMarks = true
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let first = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        first.activate()
        for key in "xue" { first.type(String(key)); first.hostChanged() }
        let xue = try #require(first.candidates.first(where: { $0.text == "学" }))
        first.choose(xue.index, generation: first.candidateGeneration)
        host.omitMarkFromContextAfterCommit = true
        first.prepareForHostDisappearance(); first.deactivate()

        var activeProxy: (any UITextDocumentProxy)? = nil
        let reopened = StandaloneKeyboardCoordinator(proxy: { activeProxy }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        reopened.activate()
        other.acceptsMarks = false
        other.text = "外部"
        activeProxy = other
        reopened.activate()
        for key in "ai" { reopened.type(String(key)); reopened.hostChanged() }
        #expect(reopened.showsHostCompositionInRibbon && other.marked.isEmpty && other.writes == 0)
    }

    @Test func chineseShiftWritesLiteralUppercaseAndKeepsPinyinModeAvailable() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()

        // AI-owned draft: Shift stays latched for a literal uppercase run.
        model.beginAIComposition()
        model.caps = true; model.typeLetter("a"); model.typeLetter("i")
        #expect(!model.english && model.draft.committedText == "AI" && model.compositionText.isEmpty)
        model.caps = false
        for key in "xue" { model.typeLetter(String(key)) }
        #expect(model.compositionText == "xue" && model.candidates.contains(where: { $0.text == "学" }))
        let xue = try #require(model.candidates.first(where: { $0.text == "学" }))
        model.choose(xue.index, generation: model.candidateGeneration)
        #expect(model.draft.committedText == "AI学" && model.compositionText.isEmpty)

        // A pending pinyin sequence is not committed, discarded or rebound by
        // Shift; the user must resolve it before a literal host write.
        model.enterHostEditing()
        model.caps = true; model.typeLetter("a"); model.typeLetter("i")
        #expect(host.text == "AI" && model.compositionText.isEmpty && !model.english)
        model.caps = false
        for key in "xue" { model.typeLetter(String(key)) }
        let before = model.compositionText
        model.caps = true; model.typeLetter("a")
        #expect(model.compositionText == before && host.text == "AI")
    }

    @Test func englishShiftTurnsOffAfterOneConfirmedHostLetterAndLocksOnDoubleTap() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), storage = try store()
        defer { try? FileManager.default.removeItem(at: storage.directory) }
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: storage)
        model.activate()
        model.enterHostEditing()
        model.toggleEnglish()
        #expect(model.englishShift.state == .once)
        model.showLayout(KeyboardSymbolPage.numbers.rawValue)
        model.type("2")
        model.showLayout("letters")
        #expect(model.englishShift.state == .once)
        for key in ["a", "b"] { model.typeLetter(key) }
        #expect(model.englishShift.state == .off && host.text == "2Ab")
        model.toggleLetterShift(at: 1)
        model.toggleLetterShift(at: 1.12)
        for key in ["c", "d"] { model.typeLetter(key) }
        #expect(model.englishShift.state == .locked && host.text == "2AbCD")
        model.toggleLetterShift(at: 2)
        model.typeLetter("e")
        #expect(model.englishShift.state == .off && host.text == "2AbCDe")
        model.toggleEnglish()
        #expect(!model.english && !model.caps)
    }

    @Test func unchangedSuffixInUnsupportedHostStillUsesCandidateRibbonFallback() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.text = "bu" // The pre-mark context coincidentally ends in the spelling.
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()
        for key in "bu" { model.type(String(key)); model.hostChanged() }
        #expect(host.marked.isEmpty && model.showsHostCompositionInRibbon,
                "An unchanged host context must not be mistaken for an owned native mark")
    }

    @Test(arguments: ["", "2", "2026"]) func firstPinyinAfterLiteralDigitsUsesTheHostMark(_ prefix: String) throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.acceptsMarks = true
        host.omitMarkFromContextAfterCommit = true
        host.exposesExplicitMarkSelection = true
        let model = try numberPrefixKeyboard(proxy: { host }, store: local)
        model.showLayout(KeyboardSymbolPage.numbers.rawValue)
        for digit in prefix { model.type(String(digit)); model.hostChanged() }
        model.showLayout("letters")

        let spelling = prefix == "2026" ? "nian" : "dian"
        for letter in spelling { model.typeLetter(String(letter)); model.hostChanged(selectionChanged: true) }
        #expect(host.text == prefix && host.marked == spelling)
        #expect(host.documentContextBeforeInput?.utf16.count == (prefix.isEmpty ? spelling.count : prefix.count))
        #expect(host.selectedText == nil)
        #expect(!model.showsHostCompositionInRibbon, "The host already renders the marked spelling.")
        #expect(host.markSelectionProbes == (prefix.isEmpty ? 0 : 1))
        #expect(model.candidateCount > 1)
        let candidate = try #require(model.candidates.first)
        if prefix == "2" {
            let point = try #require(model.candidates.first { $0.text == "点" })
            model.choose(point.index, generation: model.candidateGeneration)
            #expect(host.text == "2点")
        } else {
            model.space()
            #expect(host.text == prefix + candidate.text)
        }
        #expect(host.marked.isEmpty && host.writes == prefix.count + 1 && host.deletes == 0)
    }

    @Test func numberPrefixThenBackspaceKeyboardSwitchAndCandidateConfirmation() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.acceptsMarks = true
        host.omitMarkFromContextAfterCommit = true
        host.exposesExplicitMarkSelection = true
        let model = try numberPrefixKeyboard(proxy: { host }, store: local)
        model.type("2")
        for letter in "dian" { model.typeLetter(String(letter)) }
        model.backspace()
        #expect(host.text == "2" && host.marked == "dia" && host.deletes == 0)
        model.typeLetter("n")
        let first = try #require(model.candidates.first)
        model.space()
        #expect(host.text == "2" + first.text && host.writes == 2 && host.marked.isEmpty)
        model.caps = true; model.typeLetter("a"); model.caps = false
        for letter in "dianban" { model.typeLetter(String(letter)) }
        #expect(host.text == "2" + first.text + "A" && host.marked == "dianban")
        #expect(!model.showsHostCompositionInRibbon)
        for _ in 0..<3 { model.backspace() }
        #expect(host.marked == "dian" && host.deletes == 0)
        model.prepareForHostDisappearance(); model.deactivate()
        #expect(host.marked.isEmpty)
        let reopened = try numberPrefixKeyboard(proxy: { host }, store: local)
        #expect(reopened.compositionText.isEmpty && !reopened.hostNeedsRebind && !reopened.foreignHostComposition)
        #expect(reopened.candidates.isEmpty && host.text == "2" + first.text + "A")
        for letter in "dian" { reopened.typeLetter(String(letter)) }
        #expect(!reopened.showsHostCompositionInRibbon && host.marked == "dian")
        let generation = reopened.candidateGeneration
        let page = reopened.candidatePresentationPage(offset: 0, limit: 24, generation: generation)
        let second = try #require(page.dropFirst().first)
        reopened.choose(second.index, generation: generation)
        #expect(host.text == "2" + first.text + "A" + second.text && host.writes == 4 && host.marked.isEmpty)
    }

    @Test func numericPrefixKeepsFallbackWhenHostIgnoresMarkedText() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let model = try numberPrefixKeyboard(proxy: { host }, store: local)
        model.type("2")
        for letter in "dian" { model.typeLetter(String(letter)); model.hostChanged() }
        #expect(host.text == "2" && host.marked.isEmpty && model.showsHostCompositionInRibbon)
        #expect(host.markSelectionProbes == 1 && host.selectedText == nil)
        let first = try #require(model.candidates.first)
        model.space()
        #expect(host.text == "2" + first.text && host.writes == 2 && host.deletes == 0)
    }

    @Test func nativeMarkSelectionProbeStopsIfTheDocumentChanges() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.acceptsMarks = true
        host.omitMarkFromContextAfterCommit = true
        host.exposesExplicitMarkSelection = true
        host.onMarkSelectionProbe = { [weak host] in host?.rawIdentifier = NSUUID() }
        let model = try numberPrefixKeyboard(proxy: { host }, store: local)
        model.type("2")
        model.typeLetter("d")
        model.hostChanged()
        #expect(host.markWrites == 2 && host.markSelectionProbes == 1, "Never restore the caret in a different document.")
        #expect(model.compositionText.isEmpty && !model.hostNeedsRebind && !model.foreignHostComposition)
        model.space()
        #expect(host.text == "2 " && host.writes == 2 && host.deletes == 0)
    }

    private func numberPrefixKeyboard(proxy: @escaping () -> (any UITextDocumentProxy)?,
                                      store: KeyboardDraftStore) throws -> StandaloneKeyboardCoordinator {
        let dictionary = try #require(LocalPinyinEngine.bundledDictionaryURL)
        let lexicon = try #require(PinyinLexicon.bundled)
        let model = StandaloneKeyboardCoordinator(proxy: proxy, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, lexiconURL: lexicon, nativeHostComposition: true)
        model.activate()
        return model
    }

    @Test func verifiedInlineHostKeepsLaterSyllablesOutOfRibbonWhenProxyOmitsTheirMarks() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.acceptsMarks = true
        host.omitMarkFromContextAfterCommit = true
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()
        func compose(_ spelling: String) {
            for key in spelling {
                model.type(String(key))
                model.hostChanged()
                model.hostChanged(selectionChanged: true)
            }
        }
        func choose(_ text: String) throws {
            let generation = model.candidateGeneration
            let page = model.candidatePresentationPage(offset: 0, limit: 24, generation: generation)
            let choice = try #require(page.first { $0.text == text })
            model.choose(choice.index, generation: generation)
        }

        compose("xue")
        #expect(host.marked == "xue" && !model.showsHostCompositionInRibbon)
        try choose("学")
        compose("bu")
        #expect(host.text == "学" && host.marked == "bu")
        #expect(host.documentContextBeforeInput == "学")
        #expect(!model.showsHostCompositionInRibbon)
        #expect(model.candidateCount > 1)
        try choose("部")
        #expect(host.text == "学部" && host.marked.isEmpty && host.writes == 2)
        model.backspace()
        #expect(host.text == "学")
        compose("bu")
        #expect(host.marked == "bu" && !model.showsHostCompositionInRibbon)
        try choose("不")
        compose("hui")
        #expect(host.marked == "hui" && !model.showsHostCompositionInRibbon)
        try choose("会")
        compose("xue")
        #expect(host.marked == "xue" && !model.showsHostCompositionInRibbon)
        try choose("学")
        #expect(host.text == "学不会学" && host.marked.isEmpty && host.writes == 5)

        model.prepareForHostDisappearance()
        model.deactivate()
        host.rawIdentifier = NSUUID()
        host.acceptsMarks = false
        model.activate()
        compose("bu")
        #expect(host.text == "学不会学" && host.marked.isEmpty && model.showsHostCompositionInRibbon)
    }

    @Test func opaqueMarkInAVerifiedEmptyFieldAllowsEditingAndOneCandidateWrite() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.acceptsMarks = true
        host.opaqueMarkInEmptyHost = true
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()
        model.type("n")
        #expect(host.marked == "n" && host.hasText && !model.showsHostCompositionInRibbon)
        model.backspace()
        #expect(host.marked.isEmpty && !host.hasText && host.deletes == 0)
        for key in "nihao" { model.type(String(key)); model.hostChanged() }
        #expect(host.marked == "nihao" && host.writes == 0)
        for layout in [KeyboardSymbolPage.numbers.rawValue, KeyboardSymbolPage.symbols.rawValue, "letters"] {
            model.showLayout(layout)
            #expect(model.layout == layout && host.marked == "nihao" && model.compositionText == "nihao")
        }
        let choice = try #require(model.candidates.first(where: { $0.text == "你好" }))
        model.choose(choice.index, generation: model.candidateGeneration)
        #expect(host.text == "你好" && host.marked.isEmpty && host.writes == 1 && host.deletes == 0)
    }

    @Test func delayedOrClippedMarkedContextDoesNotBlockTheNextPinyinKey() throws {
        try Host.installObjectiveCGetter()
        for limit in [nil, 8] as [Int?] {
            let host = Host(), store = try store()
            defer { try? FileManager.default.removeItem(at: store.directory) }
            host.acceptsMarks = true
            host.markedContextLimit = limit
            host.delayNextMark = limit == nil
            host.text = "公开测试abcdefghi "
            let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
            let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
                dictionaryURL: dictionary, nativeHostComposition: true)
            model.activate()
            model.type("n")
            if let delayed = host.deferredMark {
                #expect(model.showsHostCompositionInRibbon)
                host.marked = delayed
            }
            model.hostWillChange(); model.hostChanged(selectionChanged: true)
            #expect(!model.showsHostCompositionInRibbon)
            for key in "ihao" { model.type(String(key)); model.hostChanged() }
            #expect(model.compositionText == "nihao", "\(model.notice)")
            #expect(!model.hostNeedsRebind)
            let choice = try #require(model.candidates.first(where: { $0.text == "你好" }))
            model.choose(choice.index, generation: model.candidateGeneration)
            #expect(host.text == "公开测试abcdefghi 你好" && host.marked.isEmpty && host.writes == 1)
        }
    }

    @Test(arguments: [false, true]) func emptyHostCanTypeAndSelectAfterTheFirstPinyinLetter(markAsSelection: Bool) throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.acceptsMarks = true
        host.markReportedAsSelection = markAsSelection
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()
        model.type("n")
        #expect(host.marked == "n" && !host.hasText && host.writes == 0)
        model.hostChanged(selectionChanged: true)
        #expect(!model.hostNeedsRebind)
        for key in "ihao" { model.type(String(key)); model.hostChanged() }
        #expect(model.compositionText == "nihao", "\(model.notice)")
        let choice = try #require(model.candidates.first(where: { $0.text == "你好" }))
        model.choose(choice.index, generation: model.candidateGeneration)
        #expect(host.text == "你好" && host.marked.isEmpty && host.writes == 1)
    }

    @Test func invalidatedNativeMarkDoesNotFreezeNewPinyinInSameChatField() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.text = "公开聊天前文"; host.acceptsMarks = true
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false },
            localStore: store, dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()
        model.type("n"); model.type("i")
        #expect(model.compositionText == "ni" && host.marked == "ni")
        // A host selection callback temporarily changes the visible range.
        // The old two-letter mark survives, but its anchor is invalidated.
        host.selection = "不属于拼音的选区"
        model.hostChanged(selectionChanged: true)
        #expect(model.hostNeedsRebind)
        host.selection = nil
        model.type("h")
        #expect(model.compositionText == "h" && host.marked == "h")
        #expect(!model.hostNeedsRebind && host.text == "公开聊天前文")
        model.type("a")
        #expect(model.compositionText == "ha" && host.marked == "ha")
        #expect(host.writes == 0 && host.deletes == 0)
    }

    @Test func ownNativeMarkedSelectionCanRecoverWithoutOverwritingUserText() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.text = "公开前文"; host.acceptsMarks = true
        host.markReportedAsSelection = true
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false },
            localStore: store, dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()
        model.type("n"); model.type("i")
        #expect(host.marked == "ni" && model.compositionText == "ni")
        // Temporarily obscure the mark for a real host selection callback;
        // the same owned mark is presented again as selectedText afterward.
        host.marked = "不属于该拼音的标记"
        model.hostChanged(selectionChanged: true)
        #expect(model.hostNeedsRebind)
        host.marked = "ni"
        model.type("h")
        #expect(model.compositionText == "h" && host.marked == "h")
        #expect(!model.hostNeedsRebind)
        #expect(host.text == "公开前文" && host.writes == 0 && host.deletes == 0)
    }

    @Test func staleNativeMarkFromPreviousChatCannotBlockNewChatTyping() throws {
        try Host.installObjectiveCGetter()
        let first = Host(), second = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        first.text = "原聊天"; second.text = "新聊天"
        first.acceptsMarks = true; second.acceptsMarks = true
        var current = first
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { current }, fullAccess: { false },
            localStore: store, dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()
        model.type("n"); model.type("i")
        #expect(first.marked == "ni")
        // Simulate a host switch without UIKit's disappearance callback.
        current = second
        model.hostChanged(selectionChanged: true)
        #expect(!model.foreignHostComposition && !model.hostNeedsRebind && model.compositionText.isEmpty)
        model.type("h"); model.type("a")
        #expect(model.compositionText == "ha" && second.marked == "ha")
        #expect(!model.hostNeedsRebind)
        #expect(first.text == "原聊天" && second.text == "新聊天")
        #expect(first.writes == 0 && second.writes == 0)
    }

    @Test func unrelatedSelectedTextStaysProtectedThenTypingCanRecover() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.text = "不要覆盖这段文字"; host.acceptsMarks = true
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false },
            localStore: store, dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()
        model.type("n"); model.type("i")
        host.selection = "不要覆盖"
        model.hostChanged(selectionChanged: true)
        model.type("h")
        #expect(model.compositionText == "ni" && host.text == "不要覆盖这段文字")
        #expect(host.marked == "ni" && host.writes == 0 && host.deletes == 0)
        host.selection = nil
        model.type("h")
        #expect(model.compositionText == "h" && host.marked == "h")
        #expect(host.text == "不要覆盖这段文字" && host.writes == 0)
    }

    @Test func unrelatedSelectionDoesNotBecomeAnOwnedPinyinMark() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.text = "保留"; host.acceptsMarks = true
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()
        for key in "nihao" { model.type(String(key)) }
        host.selection = "保留"
        model.hostChanged(selectionChanged: true)
        #expect(model.hostNeedsRebind)
        model.choose(0, generation: model.candidateGeneration)
        #expect(host.text == "保留" && host.marked == "nihao" && host.writes == 0 && host.deletes == 0)
    }

    @Test(arguments: [false, true]) func typingOrSelectingEmojiStartsFreshAfterAHostSwitch(emojiFirst: Bool) throws {
        try Host.installObjectiveCGetter()
        let first = Host(), second = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        first.text = "甲"; first.acceptsMarks = true
        second.text = "乙"; second.acceptsMarks = true
        var focused = first
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { focused }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()
        for key in "ni" { model.type(String(key)) }
        model.prepareForHostDisappearance()
        focused = second; model.hostChanged(selectionChanged: true)
        #expect(!model.foreignHostComposition && !model.hostNeedsRebind && model.compositionText.isEmpty)
        #expect(first.text == "甲" && first.marked.isEmpty && first.writes == 0)
        #expect(second.text == "乙" && second.writes == 0)
        if emojiFirst {
            model.insertEmoji("🙂")
            #expect(second.text == "乙🙂" && second.writes == 1)
        }
        for key in "nihao" { model.type(String(key)) }
        #expect(model.compositionText == "nihao")
        let choice = try #require(model.candidates.first(where: { $0.text == "你好" }))
        model.choose(choice.index, generation: model.candidateGeneration)
        #expect(second.text == (emojiFirst ? "乙🙂你好" : "乙你好"))
        #expect(second.writes == (emojiFirst ? 2 : 1) && second.marked.isEmpty)
    }

    @Test func reopeningTheSameHostAllowsFreshLocalPinyinWithoutARebind() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        host.text = "保留"
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let first = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary)
        first.activate()
        first.type("n")
        first.deactivate()
        let restored = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: store,
            dictionaryURL: dictionary)
        restored.activate()
        #expect(restored.compositionText.isEmpty && !restored.hostNeedsRebind && !restored.foreignHostComposition && restored.candidates.isEmpty)
        for key in "nihao" { restored.type(String(key)) }
        #expect(restored.compositionText == "nihao" && host.writes == 0)
        let choice = try #require(restored.candidates.first(where: { $0.text == "你好" }))
        restored.choose(choice.index, generation: restored.candidateGeneration)
        #expect(host.text == "保留你好" && host.writes == 1)
    }

    @Test func heldBackspaceCrossesClippedWindowsAndOldRepeatLimit() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.text = String(repeating: "甲", count: 50) + "保留"
        host.caret = 50; host.contextLimit = 8
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local)
        model.activate(); model.beginBackspacePress()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        while host.deletes < 50, clock.now < deadline { try await Task.sleep(for: .milliseconds(30)) }
        model.finishBackspacePress(acceptTap: true)
        #expect((50...51).contains(host.deletes) && host.text == "保留")
    }

    @Test func heldBackspaceCrossesAnOpaqueBoundaryWithoutDeletingTheRightSide() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.text = "甲A2!保留"; host.caret = 4; host.hideBeforeAtPunctuation = true
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local)
        model.activate(); model.beginBackspacePress()
        try await Task.sleep(for: .milliseconds(1100))
        model.finishBackspacePress(acceptTap: true)
        #expect(host.text == "保留" && (4...5).contains(host.deletes))
    }

    @Test func backspaceTapHoldReleaseAndFocusChangeNeverDeleteTheNextTarget() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), other = Host(), store = try store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var focused = host
        host.text = "甲乙丙丁戊己庚辛壬癸👩🏽‍💻"; other.text = "不删"
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { focused }, fullAccess: { false },
            localStore: store, dictionaryURL: dictionary)
        model.activate()
        model.beginBackspacePress(); model.finishBackspacePress(acceptTap: true)
        #expect(host.text == "甲乙丙丁戊己庚辛壬癸" && host.deletes == 1)

        model.beginBackspacePress()
        #expect(host.deletes == 2)
        try await Task.sleep(for: .milliseconds(220))
        #expect(host.deletes == 2)
        try await Task.sleep(for: .milliseconds(460))
        let count = host.deletes
        #expect(count >= 4)
        model.finishBackspacePress(acceptTap: true)
        try await Task.sleep(for: .milliseconds(180))
        #expect(host.deletes == count)

        for key in "ni" { model.type(String(key)) }
        model.beginBackspacePress()
        try await Task.sleep(for: .milliseconds(700))
        model.finishBackspacePress(acceptTap: true)
        #expect(model.compositionText.isEmpty && host.deletes == count)

        model.beginBackspacePress()
        #expect(host.deletes == count + 1)
        focused = other; model.hostChanged(selectionChanged: true)
        try await Task.sleep(for: .milliseconds(540))
        model.finishBackspacePress(acceptTap: true)
        #expect(other.text == "不删" && other.deletes == 0 && host.deletes == count + 1)

        model.beginBackspacePress(); model.deactivate()
        #expect(other.deletes == 1 && other.text == "不")
        try await Task.sleep(for: .milliseconds(520))
        #expect(other.deletes == 1 && other.text == "不")
    }

    @Test func heldBackspaceSurvivesAsyncXPCReadbackLagAndDelayedHostCallbacks() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.text = "甲乙丙丁戊己庚辛"
        host.frozenReadback = (before: host.text, after: "", hasText: true)
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local)
        var pendingFlushes: [Task<Void, Never>] = []
        defer { pendingFlushes.forEach { $0.cancel() } }
        host.onDeleteBackward = {
            let snapshotText = host.text
            let task = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(45))
                guard !Task.isCancelled else { return }
                model.hostWillChange()
                host.frozenReadback = (before: snapshotText, after: "", hasText: !snapshotText.isEmpty)
                model.hostChanged()
                model.hostChanged(selectionChanged: true)
            }
            pendingFlushes.append(task)
        }

        model.activate()
        model.beginBackspacePress()
        #expect(host.deletes == 1 && host.text == "甲乙丙丁戊己庚")
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while !host.text.isEmpty, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(host.text.isEmpty)
        try await Task.sleep(for: .milliseconds(260))
        let settledDeletes = host.deletes
        try await Task.sleep(for: .milliseconds(260))
        model.finishBackspacePress(acceptTap: true)
        #expect(host.deletes == settledDeletes && settledDeletes <= 10)
    }

    @Test func heldBackspaceDeletesMultiCharacterEmojiTokensContinuously() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.text = "你好[微笑][大哭]"
        host.multiCharDeleteTokens = ["[微笑]", "[大哭]"]
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local)
        model.activate()
        model.beginBackspacePress()
        #expect(host.text == "你好[微笑]" && host.deletes == 1)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !host.text.isEmpty, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(220))
        model.finishBackspacePress(acceptTap: true)
        #expect(host.text.isEmpty && host.deletes == 4)
    }

    @Test func heldBackspaceWorksWithNilDocumentIdentifierAndStopsWhenEmptyOrDetached() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.rawIdentifier = nil
        host.text = "abcdef"
        var attached: Host? = host
        let model = StandaloneKeyboardCoordinator(proxy: { attached }, fullAccess: { false }, localStore: local)
        model.activate()
        model.beginBackspacePress()
        #expect(host.text == "abcde" && host.deletes == 1)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !host.text.isEmpty, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(220))
        model.finishBackspacePress(acceptTap: true)
        #expect(host.text.isEmpty && host.deletes == 6)

        host.text = "123456"
        host.deletes = 0
        model.beginBackspacePress()
        #expect(host.deletes == 1)
        attached = nil
        model.hostChanged(selectionChanged: true)
        try await Task.sleep(for: .milliseconds(520))
        model.finishBackspacePress(acceptTap: true)
        #expect(host.deletes == 1 && host.text == "12345")
    }

    @Test func heldBackspaceStopsImmediatelyOnEmptyHostSelectionRightContextEditOrDisappearance() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local)
        model.activate()

        // Already empty host: never issues empty deletes.
        host.text = ""
        model.beginBackspacePress()
        try await Task.sleep(for: .milliseconds(500))
        model.finishBackspacePress(acceptTap: true)
        #expect(host.deletes == 0)

        // Unexpected selection during hold stops immediately.
        host.text = "甲乙丙丁戊"
        host.deletes = 0
        model.beginBackspacePress()
        #expect(host.deletes == 1 && host.text == "甲乙丙丁")
        host.selection = "丙丁"
        model.hostChanged(selectionChanged: true)
        try await Task.sleep(for: .milliseconds(520))
        model.finishBackspacePress(acceptTap: true)
        #expect(host.deletes == 1 && host.text == "甲乙丙丁")
        host.selection = nil
        model.hostChanged(selectionChanged: true)

        // External right-context edit during hold stops immediately.
        host.text = "甲乙丙丁保留"
        host.caret = 4
        host.deletes = 0
        model.beginBackspacePress()
        #expect(host.deletes == 1 && host.text == "甲乙丙保留")
        host.text = "甲乙丙改动"
        host.caret = 3
        model.hostChanged()
        try await Task.sleep(for: .milliseconds(520))
        model.finishBackspacePress(acceptTap: true)
        #expect(host.deletes == 1 && host.text == "甲乙丙改动")

        // Host disappearance stops immediately.
        host.text = "甲乙丙丁戊"
        host.caret = nil
        host.deletes = 0
        model.beginBackspacePress()
        #expect(host.deletes == 1)
        model.prepareForHostDisappearance()
        try await Task.sleep(for: .milliseconds(520))
        model.finishBackspacePress(acceptTap: true)
        #expect(host.deletes == 1 && host.text == "甲乙丙丁")
    }

    @Test func disappearanceAndDeactivateEraseUnconfirmedPinyinAndNeverPersistOrRebind() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.text = "聊天前文"; host.acceptsMarks = true
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local,
            dictionaryURL: dictionary, nativeHostComposition: true)
        model.activate()
        for key in "jifen" { model.type(String(key)) }
        #expect(model.compositionText == "jifen" && !model.candidates.isEmpty && host.marked == "jifen")
        #expect(try local.load()?.hostPinyin == nil)

        model.prepareForHostDisappearance()
        model.deactivate()
        #expect(host.marked.isEmpty)
        #expect(model.hostComposition.isEmpty && model.compositionText.isEmpty && model.candidates.isEmpty)
        #expect(!model.hostNeedsRebind && !model.foreignHostComposition)
        #expect(try local.load()?.hostPinyin == nil)

        // Even if a legacy draft on disk contains hostPinyin or hostPendingInput,
        // activate()/restore() must ignore both and start clean.
        let docID = try #require(UIKitHostDocument.identifier(of: host))
        let legacy = SavedKeyboardDraft(
            buffer: .init(),
            pinyin: nil,
            englishMode: false,
            interactionState: .hostEditing,
            hostPinyin: .init(pinyin: "jifen"),
            hostDocumentID: docID,
            hostPendingInput: .init(text: "遗留锁", documentID: docID, invoked: false)
        )
        try local.save(legacy)
        let reopened = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local,
            dictionaryURL: dictionary, nativeHostComposition: true)
        reopened.activate()
        #expect(reopened.hostComposition.isEmpty && reopened.compositionText.isEmpty)
        #expect(reopened.candidates.isEmpty && !reopened.hostNeedsRebind && !reopened.foreignHostComposition)
        #expect(reopened.hostPendingInput == nil && reopened.activeHostPendingInput == nil)
    }

    @Test func nilDocumentIDPendingInputNeverPersistsOrGloballyLocksFields() throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        let docID = try #require(UIKitHostDocument.identifier(of: host))
        let nilPending = SavedHostInput(text: "未知框", documentID: nil, invoked: false)
        try local.save(.init(buffer: .init(), pinyin: nil, englishMode: true,
                             interactionState: .hostEditing, hostDocumentID: docID,
                             hostPendingInput: nilPending))
        #expect(try local.load()?.hostPendingInput == nil)

        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local)
        model.activate()
        model.toggleEnglish()
        model.hostPendingInput = nilPending
        #expect(model.activeHostPendingInput == nil && !model.hasActiveHostPendingInput)
        model.type("A")
        #expect(host.text == "A" && host.writes == 1)
    }

    @Test func delayedHostWriteRecheckClearsPendingInputEvenWhenSnapshotDiffers() async throws {
        try Host.installObjectiveCGetter()
        let host = Host(), local = try store()
        defer { try? FileManager.default.removeItem(at: local.directory) }
        host.text = "前文"
        host.delayedPostWriteContextReads = 2
        let dictionary = try #require(Bundle.main.url(forResource: "dict_pinyin", withExtension: "dat"))
        let model = StandaloneKeyboardCoordinator(proxy: { host }, fullAccess: { false }, localStore: local,
            dictionaryURL: dictionary)
        model.activate()
        for key in "ni" { model.type(String(key)) }
        let choice = try #require(model.candidates.first(where: { $0.text == "你" }))
        model.choose(choice.index, generation: model.candidateGeneration)
        for _ in 0..<30 {
            if model.hostPendingInput == nil { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(host.text == "前文你" && model.hostPendingInput == nil && model.activeHostPendingInput == nil)
    }
}
#endif
