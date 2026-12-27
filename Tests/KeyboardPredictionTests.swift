import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

@MainActor struct KeyboardPredictionTests {
    private static var modelURL: URL? {
        #if SWIFT_PACKAGE
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/Tatoeba/Resources/english-ngram.sqlite")
        #else
        EnglishNextWordModel.bundled
        #endif
    }

    @Test func incompletePinyinMatchesNamesCitiesAndLongPhrasesWithoutDroppingLetters() throws {
        let urls = KeyboardLexiconUpgradeTests.resources
        let engine = try LocalPinyinEngine(dictionaryURL: urls.base, lexiconURL: urls.overlay)
        for (input, word, limit) in [
            ("huzhim", "胡志明", 1), ("beij", "北京", 1), ("shangh", "上海", 1), ("guangzh", "广州", 1),
            ("zhongg", "中国", 1), ("ningb", "宁波", 1), ("shenzh", "深圳", 2), ("chengd", "成都", 2),
            ("chongq", "重庆", 2), ("beijingdax", "北京大学", 1), ("qinghuadax", "清华大学", 1),
            ("wangxiaob", "王小波", 1), ("xinjiap", "新加坡", 1), ("haerb", "哈尔滨", 1),
            ("shanghaish", "上海市", 1), ("niha", "你好", 1), ("xian'gan", "岘港", 6),
        ] {
            for key in input { #expect(engine.typeASCII(String(key))) }
            #expect(engine.compositionString == input)
            let candidates = engine.candidatePage(offset: 0, limit: 6)
            print("PARTIAL_PUBLIC \(input) \(candidates.map(\.text))")
            let chosen = try #require(candidates.prefix(limit).first { $0.text == word })
            #expect(engine.chooseCandidate(at: chosen.index) == word)
            #expect(engine.compositionString.isEmpty)
        }
        engine.typeASCII("huzhim")
        engine.backspace()
        #expect(engine.compositionString == "huzhi")
        engine.typeASCII("ming")
        #expect(engine.candidates.first?.text == "胡志明")
        engine.typeASCII("shi")
        #expect(engine.candidates.first?.text == "胡志明市")
        engine.typeASCII("x")
        #expect(!engine.candidates.prefix(6).contains { $0.text == "胡志明市" })
    }

    @Test func fullSpellingsKeepFirstChoiceComparedWithOldLexiconBehavior() throws {
        let urls = KeyboardLexiconUpgradeTests.resources
        let original = try LocalPinyinEngine(dictionaryURL: urls.base)
        let current = try LocalPinyinEngine(dictionaryURL: urls.base, lexiconURL: urls.overlay)
        for spelling in ["shan", "jing", "zhong", "guang", "nihao", "tianqi", "mingtian"] {
            original.reset(); current.reset()
            original.typeASCII(spelling); current.typeASCII(spelling)
            #expect(current.candidates.first?.text == original.candidates.first?.text, "\(spelling)")
        }
        current.reset()
        current.typeASCII("xian")
        #expect(current.candidates.first?.text == "先")
        #expect(current.candidates.contains { $0.text == "西安" })
    }

    @Test func naturalEnglishContextsUseTheTrainedModelAndBackOff() throws {
        let model = EnglishNextWordModel(url: try #require(Self.modelURL))
        let cases = [
            ("hello where", ["are", "is", "do", "can"]), ("where are", ["you", "we", "they"]),
            ("how are", ["you"]), ("what do", ["you", "we", "they"]), ("i am", ["going"]),
            ("see you", ["tomorrow", "later", "soon"]), ("can you", ["help", "tell", "come"]),
            ("thank you", ["for"]), ("let me", ["know", "see", "help"]),
            ("i will", ["be", "not"]), ("good to", ["see"]), ("what time", ["is", "do"]),
        ]
        for (input, expected) in cases {
            let result = model.predict(after: input.split(separator: " ").map(String.init))
            print("NEXT_PUBLIC \(input) \(result)")
            for word in expected { #expect(result.contains(word), "\(input) → \(word)") }
        }
        #expect(model.predict(after: ["zzzz"]).isEmpty)
        #expect(model.predict(after: ["where", "are"]).first == "you")
        #expect(model.predict(after: ["how", "are"]).first == "you")
        #expect(model.predict(after: ["where", "are"]) != model.predict(after: ["they", "are"]))
        let words = EnglishWordCandidates(url: KeyboardLexiconUpgradeTests.resources.overlay)
        #expect(words.suggestions(for: "wher").contains("where"))
        #expect(!words.canPredict(after: "wher") && !words.canPredict(after: "trans"))
        #expect(words.canPredict(after: "where") && words.canPredict(after: "I"))
    }

    @Test func shortClausePriorOnlyChangesBackoffOrdering() throws {
        let model = EnglishNextWordModel(url: try #require(Self.modelURL))
        let short = model.predict(after: ["hello", "where"])
        #expect(short.prefix(3).elementsEqual(["is", "are", "did"]))
        #expect(model.predict(after: ["where"]).prefix(3).elementsEqual(short.prefix(3)))
        #expect(model.predict(after: ["how"]).first == "are")
        #expect(model.predict(after: ["what"]).prefix(3).elementsEqual(["is", "are", "do"]))
        #expect(model.predict(after: ["where", "did"]).first == "you")
        #expect(model.predict(after: ["see", "you"]).first == "again")
    }

    @Test func cursorAndSeparatorsPreserveEnglishContextBoundaries() {
        for (left, right, words, space) in [
            ("hello where", "", ["hello", "where"], true),
            ("where  ", "?", ["where"], false),
            ("what do", " next", ["what", "do"], true),
            ("how are", "you", [], false),
            ("where, ", "", [], false),
            ("where. I am", "", ["i", "am"], true),
            ("hello\nwhere ", "", ["where"], false),
            ("WHERE ARE", "", ["where", "are"], true),
        ] {
            let context = EnglishCandidateContext(left: left, right: right, current: nil)
            #expect(context.preceding == words)
            #expect(context.needsSpace == space)
        }
    }
}
