import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

@MainActor private final class MockSpeechBackend: KeyboardSpeechBackend {
    var onFinish: ((UUID) -> Void)?
    private(set) var spoken: [(request: KeyboardSpeechUtteranceRequest, token: UUID)] = []
    private(set) var stopCount = 0

    func speak(_ request: KeyboardSpeechUtteranceRequest, token: UUID) {
        spoken.append((request, token))
    }

    func stopImmediately() {
        stopCount += 1
    }

    func finish(token: UUID) {
        onFinish?(token)
    }
}

struct KeyboardSpeechTokenizerTests {
    @Test func tokenizesChineseEnglishVietnameseThaiJapaneseAndKorean() {
        let zhWords = KeyboardSpeechTokenizer.words(in: "你好，明天一起吃午饭吧！", languageCode: "zh-Hans")
        #expect(zhWords.count >= 3)
        #expect(!zhWords.contains { $0.text.contains("，") || $0.text.contains("！") })
        #expect(zhWords.map(\.text).joined().contains("你好"))

        let enWords = KeyboardSpeechTokenizer.words(in: "Hello, how are you doing today?", languageCode: "en")
        #expect(enWords.map(\.text) == ["Hello", "how", "are", "you", "doing", "today"])

        let viWords = KeyboardSpeechTokenizer.words(in: "Xin chào, bạn khỏe không?", languageCode: "vi")
        #expect(viWords.count >= 4)
        #expect(!viWords.contains { $0.text.contains(",") || $0.text.contains("?") })
        #expect(viWords.first?.text == "Xin")

        let thWords = KeyboardSpeechTokenizer.words(in: "สวัสดีครับ สบายดีไหม?", languageCode: "th")
        #expect(thWords.count >= 3)
        #expect(!thWords.contains { $0.text.contains("?") || $0.text.trimmingCharacters(in: .whitespaces).isEmpty })
        #expect(thWords.map(\.text).joined() == "สวัสดีครับสบายดีไหม")

        let jaWords = KeyboardSpeechTokenizer.words(in: "こんにちは、元気ですか？", languageCode: "ja")
        #expect(jaWords.count >= 2)
        #expect(!jaWords.contains { $0.text.contains("、") || $0.text.contains("？") })

        let koWords = KeyboardSpeechTokenizer.words(in: "안녕하세요, 잘 지내세요?", languageCode: "ko")
        #expect(koWords.count >= 2)
        #expect(!koWords.contains { $0.text.contains(",") || $0.text.contains("?") })
    }

    @Test func preservesNewlinesPunctuationAttachmentAndFiltersPureSymbols() {
        let lines = KeyboardSpeechTokenizer.tokenizeLines("Hello, world!\nสวัสดี 😊", languageCode: nil)
        #expect(lines.count == 2)
        let firstLine = lines[0]
        #expect(firstLine.filter(\.isWord).map(\.text) == ["Hello", "world"])
        let comma = firstLine.first { $0.text == "," }
        #expect(comma?.isWord == false && comma?.attachesToPrevious == true)
        let space = firstLine.first { $0.isWhitespaceOnly }
        #expect(space?.text == " ")
        let bang = firstLine.first { $0.text == "!" }
        #expect(bang?.attachesToPrevious == true)

        let secondLine = lines[1]
        #expect(secondLine.filter(\.isWord).map(\.text) == ["สวัสดี"])
        #expect(secondLine.contains { !$0.isWord && $0.text.contains("😊") })

        #expect(KeyboardSpeechTokenizer.words(in: "   ！？😊...   ").isEmpty)
    }

    @Test func mapsExplicitAndDetectedLanguagesIncludingMixedScriptWords() {
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: "zh-Hans", text: "你好") == "zh-CN")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: "zh-Hant", text: "你好") == "zh-TW")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: "th", text: "สวัสดี") == "th-TH")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: "en", text: "Hello") == "en-US")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: "vi", text: "Xin chào") == "vi-VN")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: "ja", text: "こんにちは") == "ja-JP")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: "ko", text: "안녕하세요") == "ko-KR")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: "en-GB", text: "Hello") == "en-GB")

        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: "auto", text: "สวัสดีครับ") == "th-TH")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: nil, text: "今天天气真好") == "zh-CN")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: nil, text: "Xin chào bạn khỏe không") == "vi-VN")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: nil, text: "Good morning my friend") == "en-US")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: nil, text: "こんにちは") == "ja-JP")
        #expect(KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: nil, text: "안녕하세요") == "ko-KR")

        // Mixed-script word disambiguation
        #expect(KeyboardSpeechTokenizer.resolveWordSpeechLanguageCode(word: "Good", contextLanguageCode: "th-TH") == "en-US")
        #expect(KeyboardSpeechTokenizer.resolveWordSpeechLanguageCode(word: "สวัสดี", contextLanguageCode: "en-US") == "th-TH")
        #expect(KeyboardSpeechTokenizer.resolveWordSpeechLanguageCode(word: "Xin", contextLanguageCode: "vi-VN") == "vi-VN")
        #expect(KeyboardSpeechTokenizer.resolveWordSpeechLanguageCode(word: "明日", contextLanguageCode: "ja-JP") == "ja-JP")
        #expect(KeyboardSpeechTokenizer.resolveWordSpeechLanguageCode(word: "9:30", contextLanguageCode: "zh-CN") == "zh-CN")
    }

    @MainActor @Test func synthesizerTransitionsInterruptsAndIgnoresStaleCompletions() throws {
        let backend = MockSpeechBackend()
        let synth = KeyboardSpeechSynthesizer(backend: backend)

        #expect(!synth.isSpeaking && synth.activeHighlight == nil)

        // Whitespace-only input is ignored
        synth.speakWord("   ", contextLanguageCode: "en-US", highlight: .sendWord(0))
        #expect(!synth.isSpeaking && backend.spoken.isEmpty)

        // Speak first word at slower word rate
        synth.speakWord("สวัสดี", contextLanguageCode: "th", highlight: .sendWord(0))
        #expect(synth.isSpeaking)
        #expect(synth.activeHighlight == .sendWord(0))
        let first = try #require(backend.spoken.last)
        #expect(first.request.text == "สวัสดี")
        #expect(first.request.languageCode == "th-TH")
        #expect(first.request.kind == .word)
        #expect(first.request.rate == KeyboardSpeechSynthesizer.wordRate)

        // Interrupt immediately with a sentence at sentence rate
        synth.speakSentence("สวัสดีครับ", languageCode: "th", highlight: .sendSentence)
        #expect(synth.isSpeaking)
        #expect(synth.activeHighlight == .sendSentence)
        let second = try #require(backend.spoken.last)
        #expect(second.request.kind == .sentence)
        #expect(second.request.rate == KeyboardSpeechSynthesizer.sentenceRate)

        // Late cancellation/finish from first utterance must NOT clear the active sentence highlight
        backend.finish(token: first.token)
        #expect(synth.isSpeaking && synth.activeHighlight == .sendSentence)

        // Matching stop predicate only stops send highlights
        synth.stopSpeakingIfMatching { $0.isReceive }
        #expect(synth.isSpeaking && synth.activeHighlight == .sendSentence)

        // Natural finish of active utterance clears state
        backend.finish(token: second.token)
        #expect(!synth.isSpeaking && synth.activeHighlight == nil)

        // Explicit stop clears highlight and invokes immediate backend stop
        synth.speakWord("你好", contextLanguageCode: "zh-Hans", highlight: .receiveTranslationWord(1))
        #expect(synth.isSpeaking && synth.activeHighlight == .receiveTranslationWord(1))
        let stopsBefore = backend.stopCount
        synth.stopSpeaking()
        #expect(!synth.isSpeaking && synth.activeHighlight == nil && backend.stopCount == stopsBefore + 1)
    }
}

#if !SWIFT_PACKAGE && canImport(UIKit)
import ObjectiveC
import SwiftUI
import UIKit

@MainActor @Suite(.serialized) struct KeyboardSendSpeechIntegrationTests {
    private final class SpeechHostProxy: NSObject, UITextDocumentProxy {
        let documentIdentifier = UUID()
        @objc var rawIdentifier: NSObject? = NSUUID()
        var text = ""
        var caret: Int?
        var hasText: Bool { !text.isEmpty }
        var documentInputMode: UITextInputMode? { nil }
        var selectedText: String? { nil }
        var documentContextBeforeInput: String? {
            String(text.prefix(caret ?? text.count))
        }
        var documentContextAfterInput: String? {
            String(text.dropFirst(caret ?? text.count))
        }

        func insertText(_ value: String) {
            let offset = caret ?? text.count
            text = String(text.prefix(offset)) + value + text.dropFirst(offset)
            if caret != nil { caret = offset + value.count }
        }

        func deleteBackward() {
            let offset = caret ?? text.count
            guard offset > 0 else { return }
            text = String(text.prefix(offset - 1)) + text.dropFirst(offset)
            if caret != nil { caret = offset - 1 }
        }

        func adjustTextPosition(byCharacterOffset offset: Int) {
            caret = max(0, min(text.count, (caret ?? text.count) + offset))
        }

        func setMarkedText(_ markedText: String, selectedRange: NSRange) {}
        func unmarkText() {}

        nonisolated(unsafe) private static var installed = false
        static func installObjectiveCGetter() throws {
            guard !installed else { return }
            let selector = NSSelectorFromString("documentIdentifier")
            let getter = try #require(class_getInstanceMethod(self, #selector(getter: rawIdentifier)))
            _ = class_replaceMethod(self, selector, method_getImplementation(getter), method_getTypeEncoding(getter))
            installed = true
        }
    }

    private func makeCoordinator(
        host: @escaping () -> (any UITextDocumentProxy)?,
        target: TranslationLanguage = .thai,
        translation: String = "สวัสดีครับ สบายดีไหม"
    ) throws -> (StandaloneKeyboardCoordinator, MockSpeechBackend, URL) {
        try SpeechHostProxy.installObjectiveCGetter()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speech-coord-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try KeyboardDraftStore(directory: dir)
        var settings = TranslationSettings()
        settings.selectedProvider = .gemini
        settings.hasAcceptedThirdPartyAIConsent = true
        settings.target = target
        let backend = MockSpeechBackend()
        let speech = KeyboardSpeechSynthesizer(backend: backend)
        let model = StandaloneKeyboardCoordinator(
            proxy: host,
            fullAccess: { true },
            localStore: store,
            dictionaryURL: LocalPinyinEngine.bundledDictionaryURL,
            lexiconURL: PinyinLexicon.bundled,
            readSendSettings: { settings },
            inlineTranslator: { request in
                try TranslationResult(requestID: request.id, text: translation, provider: "SPEECH_TEST")
            },
            speech: speech
        )
        model.activate()
        return (model, backend, dir)
    }

    private func performInlineSend(_ model: StandaloneKeyboardCoordinator, host: SpeechHostProxy,
                                   source: String = "你好") async throws {
        host.text = source
        host.caret = source.count
        model.hostChanged()
        model.translate()
        for _ in 0..<400 {
            if !model.inlineWorking && model.lastSentTranslation != nil { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.lastSentTranslation != nil)
    }

    @Test func inlineSendStoresWordsPreservesEchoAndSpeaksWordOrSentence() async throws {
        let host = SpeechHostProxy()
        let (model, backend, dir) = try makeCoordinator(host: { host })
        defer { try? FileManager.default.removeItem(at: dir) }

        try await performInlineSend(model, host: host)
        let sent = try #require(model.lastSentTranslation)
        #expect(host.text == "สวัสดีครับ สบายดีไหม")
        #expect(sent.text == "สวัสดีครับ สบายดีไหม")
        #expect(sent.languageCode == "th-TH")
        #expect(sent.words.count >= 3)

        // Unchanged UIKit echo right after replacement must preserve the sent word strip
        model.hostChanged(selectionChanged: true)
        #expect(model.lastSentTranslation?.id == sent.id)

        // Tap word chip speaks at word rate
        let firstWord = try #require(sent.words.first)
        model.speakSentWord(firstWord)
        #expect(model.speech.isSpeaking)
        #expect(model.speech.activeHighlight == .sendWord(firstWord.id))
        #expect(backend.spoken.last?.request.rate == KeyboardSpeechSynthesizer.wordRate)
        #expect(backend.spoken.last?.request.languageCode == "th-TH")

        // Tap sentence speaker interrupts and speaks full sentence
        model.speakSentSentence()
        #expect(model.speech.activeHighlight == .sendSentence)
        #expect(backend.spoken.last?.request.text == "สวัสดีครับ สบายดีไหม")
        #expect(backend.spoken.last?.request.rate == KeyboardSpeechSynthesizer.sentenceRate)

        // Disappearance stops speaking immediately
        let stopsBefore = backend.stopCount
        model.prepareForHostDisappearance()
        #expect(!model.speech.isSpeaking && backend.stopCount == stopsBefore + 1)

        // Deactivate clears both spoken strip and speech
        model.speakSentSentence()
        model.deactivate()
        #expect(model.lastSentTranslation == nil && !model.speech.isSpeaking)
    }

    @Test func typingBackspaceLayoutAndFocusChangeDismissSentWordStripImmediately() async throws {
        final class HostBox {
            var current: SpeechHostProxy
            init(_ host: SpeechHostProxy) { self.current = host }
        }

        let actions: [(String, (StandaloneKeyboardCoordinator, HostBox) -> Void)] = [
            ("letter", { model, _ in model.typeLetter("n") }),
            ("number", { model, _ in model.type("1") }),
            ("punctuation", { model, _ in model.type("，") }),
            ("space", { model, _ in model.space() }),
            ("backspace", { model, _ in model.backspace() }),
            ("symbols", { model, _ in model.showLayout(KeyboardSymbolPage.symbols.rawValue) }),
            ("emoji", { model, _ in model.insertEmoji("😊") }),
            ("quickReceive", { model, _ in model.openQuickReceive() }),
            ("languagePicker", { model, _ in model.languagePicker = true }),
            ("cursorMove", { model, box in box.current.caret = 0; model.hostChanged(selectionChanged: true) }),
            ("documentSwitch", { model, box in box.current = SpeechHostProxy(); model.hostChanged() })
        ]

        for (label, trigger) in actions {
            let box = HostBox(SpeechHostProxy())
            let (model, backend, dir) = try makeCoordinator(host: { box.current })
            defer { try? FileManager.default.removeItem(at: dir) }

            try await performInlineSend(model, host: box.current)
            let sent = try #require(model.lastSentTranslation)
            model.speakSentWord(try #require(sent.words.first))
            #expect(model.speech.isSpeaking, "Expected speech active before \(label)")
            let stopsBefore = backend.stopCount

            trigger(model, box)

            #expect(model.lastSentTranslation == nil, "Sent word strip should clear on \(label)")
            #expect(!model.speech.isSpeaking, "Send speech should stop on \(label)")
            #expect(backend.stopCount > stopsBefore, "Backend stopImmediately should be invoked on \(label)")
        }
    }

    @Test func quickReceiveSpeaksOriginalAndTranslationWordsAndStopsOnClose() async throws {
        try SpeechHostProxy.installObjectiveCGetter()
        let host = SpeechHostProxy()
        host.text = "existing"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("receive-speech-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try KeyboardDraftStore(directory: dir)
        let backend = MockSpeechBackend()
        let speech = KeyboardSpeechSynthesizer(backend: backend)
        let receive = RecentReplyCoordinator(settings: {
            var s = TranslationSettings()
            s.keyboardDirectTranslation = true
            return s
        }, fullAccess: { true }, translate: { request in
            try TranslationResult(requestID: request.id, text: "你好，今天怎么样？", provider: "SPEECH_TEST")
        })
        let model = StandaloneKeyboardCoordinator(
            proxy: { host },
            fullAccess: { true },
            localStore: store,
            dictionaryURL: LocalPinyinEngine.bundledDictionaryURL,
            lexiconURL: PinyinLexicon.bundled,
            quickReceiveCoordinator: receive,
            speech: speech
        )
        model.activate()
        model.openQuickReceive()
        let epoch = receive.nativePasteEpoch
        model.receiveFromToolbar(["Xin chào, bạn khỏe không?"], epoch: epoch)
        for _ in 0..<200 where receive.working {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(receive.sourceText == "Xin chào, bạn khỏe không?")
        #expect(receive.translatedText == "你好，今天怎么样？")

        let sourceLang = KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: nil, text: receive.sourceText)
        #expect(sourceLang == "vi-VN")

        // Speak a single word from original card
        model.speakReceiveWord("chào", segmentID: 2, contextLanguageCode: sourceLang, isTranslation: false)
        #expect(model.speech.isSpeaking && model.speech.activeHighlight == .receiveSourceWord(2))
        #expect(backend.spoken.last?.request.languageCode == "vi-VN")
        #expect(backend.spoken.last?.request.rate == KeyboardSpeechSynthesizer.wordRate)

        // Speak whole sentence from translation card
        model.speakReceiveSentence(receive.translatedText, languageCode: receive.direction.target.code, isTranslation: true)
        #expect(model.speech.isSpeaking && model.speech.activeHighlight == .receiveTranslationSentence)
        #expect(backend.spoken.last?.request.languageCode == "zh-CN")
        #expect(backend.spoken.last?.request.rate == KeyboardSpeechSynthesizer.sentenceRate)

        // Closing quickReceive stops receive speech immediately
        let stopsBefore = backend.stopCount
        model.closeQuickReceive()
        #expect(!model.speech.isSpeaking && model.speech.activeHighlight == nil)
        #expect(backend.stopCount == stopsBefore + 1)
    }

    #if targetEnvironment(simulator)
    @Test func candidateRowHeightStaysFixedWhenShowingSentTranslationSpeechStrip() async throws {
        let host = SpeechHostProxy()
        let (model, _, dir) = try makeCoordinator(host: { host }, target: .english, translation: "Hello, how are you today?")
        defer { try? FileManager.default.removeItem(at: dir) }

        final class FrameProbe { var frames: [String: CGRect] = [:] }
        let probe = FrameProbe()
        let size = CGSize(width: 390, height: KeyboardLetterKeyLayout.portraitHeight)
        let content = StandaloneKeyboardPanel(model: model)
            .frame(width: size.width, height: size.height)
            .coordinateSpace(name: KeyboardTestKeyFrames.coordinateSpace)
            .onPreferenceChange(KeyboardTestKeyFrames.self) { frames in
                Task { @MainActor in probe.frames = frames }
            }

        func activeScene() -> UIWindowScene? {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }
        }
        var foundScene = activeScene()
        for _ in 0..<50 where foundScene == nil {
            try await Task.sleep(for: .milliseconds(100))
            foundScene = activeScene()
        }
        let scene = try #require(foundScene)
        let priorKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let container = UIViewController()
        let controller = UIHostingController(rootView: content.ignoresSafeArea())
        let window = UIWindow(windowScene: scene)
        window.rootViewController = container
        window.windowLevel = .alert + 1
        let canvas = UIView(frame: CGRect(origin: .zero, size: size))
        canvas.autoresizingMask = []
        container.view.addSubview(canvas)
        container.addChild(controller)
        controller.view.frame = CGRect(origin: .zero, size: size)
        controller.view.autoresizingMask = []
        canvas.addSubview(controller.view)
        controller.didMove(toParent: container)
        window.makeKeyAndVisible()
        defer {
            controller.willMove(toParent: nil)
            controller.view.removeFromSuperview()
            controller.removeFromParent()
            window.isHidden = true
            window.rootViewController = nil
            priorKeyWindow?.makeKey()
        }

        canvas.setNeedsLayout()
        canvas.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        for _ in 0..<20 where probe.frames["draft.candidateRegion"] == nil {
            try await Task.sleep(for: .milliseconds(50))
            canvas.layoutIfNeeded()
            controller.view.layoutIfNeeded()
        }
        let beforeCandidateFrame = try #require(probe.frames["draft.candidateRegion"])
        #expect(abs(beforeCandidateFrame.height - 32) < 0.5)

        try await performInlineSend(model, host: host, source: "你好")
        #expect(model.lastSentTranslation?.words.map(\.text) == ["Hello", "how", "are", "you", "today"])
        try await Task.sleep(for: .milliseconds(150))
        canvas.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        let afterCandidateFrame = try #require(probe.frames["draft.candidateRegion"])
        #expect(abs(afterCandidateFrame.height - beforeCandidateFrame.height) < 0.01)
        #expect(abs(afterCandidateFrame.minY - beforeCandidateFrame.minY) < 0.01)
    }
    #endif
}
#endif
