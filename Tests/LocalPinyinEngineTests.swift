import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

@MainActor @Suite(.serialized) struct LocalPinyinEngineTests {
    private func engine() throws -> LocalPinyinEngine {
        let local = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/PinyinDecoder/Resources/dict_pinyin.dat")
        return try LocalPinyinEngine(dictionaryURL: LocalPinyinEngine.bundledDictionaryURL ?? local)
    }
    @Test func longSpellingPreservesEveryLetterWithoutUnboundedCandidates() throws {
        let engine = try self.engine()
        let raw = String(String(repeating: "zbbsnsnsnsjsjisnnshhshsbbb", count: 15).prefix(320))
        for key in raw { _ = engine.typeASCII(String(key)) }
        #expect(engine.compositionString == raw)
        #expect(engine.candidateCount == 0)
    }

    @Test(arguments: [10, 20, 40, 80, 160, 320])
    func longSpellingLengthAndTimingCheckpoints(_ length: Int) throws {
        for (kind, pattern) in [("valid", "nihaoshijie"), ("mixed", "zbbsnsnsnsjsjisnnshhshsbbb")] {
            let decoder = try engine()
            let spelling = String(String(repeating: pattern, count: length).prefix(length))
            let clock = ContinuousClock()
            let start = clock.now
            var slowest: Duration = .zero
            for letter in spelling {
                let keyStart = clock.now
                #expect(decoder.typeASCII(String(letter)))
                _ = decoder.candidatePage(offset: 0, limit: 24)
                slowest = max(slowest, keyStart.duration(to: clock.now))
            }
            print("BUILD73_PINYIN_PUBLIC kind=\(kind) length=\(length) total=\(start.duration(to: clock.now)) maxKey=\(slowest) candidates=\(decoder.candidateCount)")
            #expect(decoder.compositionString == spelling)
            if length > 63 { #expect(decoder.candidateCount == 0) }
            decoder.backspace()
            #expect(decoder.compositionString == spelling.dropLast())
            try decoder.restore(.init(pinyin: spelling))
            #expect(decoder.compositionString == spelling)
        }
    }

    @Test func nishisheiKeepsCompositionAndCandidatePageAtEveryKeystroke() throws {
        let decoder = try engine()
        var prefix = ""
        for key in "nishishei" {
            prefix.append(key)
            #expect(decoder.typeASCII(String(key)))
            #expect(decoder.compositionString == prefix)
            #expect(!decoder.candidatePage(offset: 0, limit: 24).isEmpty)
        }
        let candidate = try #require(decoder.candidates.first { $0.text == "你是谁" })
        #expect(decoder.chooseCandidate(at: candidate.index) == "你是谁")
    }

    @Test func matureDictionaryProducesRealChineseAndDoesNotCommitUnselectedPinyin() throws {
        let e = try engine()
        #expect(e.typeASCII("nihao")); #expect(e.compositionString == "nihao")
        #expect(e.candidates.first?.text == "你好")
        #expect(e.chooseCandidate(at: 0) == "你好")
        #expect(e.compositionString.isEmpty); #expect(e.candidateCount == 0)
        #expect(e.chooseCandidate(at: 0) == nil)
    }
    @Test func candidatesPageAndPartialSelectionCanBeChangedWithoutDuplicateCommit() throws {
        let e = try engine(); e.typeASCII("nihao")
        #expect(e.candidateCount > 12)
        let page0 = e.candidatePage(offset: 0, limit: 6), page1 = e.candidatePage(offset: 6, limit: 6)
        #expect(page0.count == 6 && page1.count == 6)
        #expect(Set(page0.map(\.index)).isDisjoint(with: Set(page1.map(\.index))))
        let firstWord = try #require(e.candidates.first { $0.text == "你" })
        #expect(e.chooseCandidate(at: firstWord.index) == nil)
        #expect(e.fixedText == "你"); #expect(e.compositionString == "nihao")
        e.undoLastChoice(); #expect(e.fixedText.isEmpty); #expect(e.candidates.first?.text == "你好")
        #expect(e.chooseCandidate(at: 0) == "你好")
    }
    @Test func unfinishedChoicesRestoreAndNativeInstancesRemainIsolated() throws {
        let a = try engine(); a.typeASCII("nihao")
        let index = try #require(a.candidates.first { $0.text == "你" }?.index)
        #expect(a.chooseCandidate(at: index) == nil)
        let state = a.compositionState()
        let b = try engine(); b.typeASCII("tianqi")
        #expect(b.candidates.first?.text == "天气")
        #expect(a.fixedText == "你"); #expect(a.candidates.first?.text == "你好")
        let restored = try engine(); try restored.restore(state)
        #expect(restored.compositionString == "nihao" && restored.fixedText == "你")
        #expect(restored.chooseCandidate(at: 0) == "你好")
        #expect(b.candidates.first?.text == "天气")
        do {
            let temporary = try engine(); temporary.typeASCII("mingtian")
            #expect(temporary.candidates.first?.text == "明天")
        }
        #expect(a.fixedText == "你"); #expect(a.chooseCandidate(at: 0) == "你好")
        #expect(b.chooseCandidate(at: 0) == "天气")
    }
    @Test func backspaceAffectsSpellingNotDraftAndLongRawTailIsNotLost() throws {
        let e = try engine(); e.typeASCII("nihao"); e.backspace()
        #expect(e.compositionString == "niha")
        e.typeASCII("o"); #expect(e.chooseCandidate(at: 0) == "你好")
        e.backspace(); #expect(e.compositionString.isEmpty)
        let raw = "mingtianwanshangbadianwomenjianmianba"
        e.typeASCII(raw); #expect(e.compositionString == raw)
        var chinese = "", choices = 0
        while !e.compositionString.isEmpty && choices < 10 {
            chinese += try #require(e.chooseCandidate(at: 0)); choices += 1
        }
        #expect(e.compositionString.isEmpty)
        #expect(chinese == "明天晚上八点我们见面吧")
        #expect(choices > 1) // Upstream's nine-syllable window remains explicit; tail is retained.
        #expect(e.typeASCII("nihaovvv"))
        #expect(e.decodedPinyinPrefix == "nihao")
        #expect(e.chooseCandidate(at: 0) == "你好")
        #expect(e.compositionString == "vvv") // Unparsed spelling is never silently consumed.
    }
    @Test func badInputOrOversizeCompositionIsNeverSilentlyReplaced() throws {
        let e = try engine(); e.typeASCII("ni")
        #expect(!e.typeASCII("你好")); #expect(!e.typeASCII(String(repeating: "a", count: LocalPinyinEngine.maximumLiteralSpellingBytes)))
        #expect(e.compositionString == "ni")
        e.backspace(); #expect(e.compositionString == "n")
        e.reset(); #expect(e.compositionString.isEmpty)
        #expect(throws: LocalPinyinFailure.self) { try e.restore(.init(pinyin: "USER_DRAFT_INVALID")) }
    }
    @Test func publicSentenceSetUsesTheRealDictionaryIncludingAnExplicitAmbiguityChoice() throws {
        let e = try engine()
        func top(_ raw: String) throws -> String {
            #expect(e.typeASCII(raw)); var out = "", count = 0
            while !e.compositionString.isEmpty && count < 12 {
                let before = e.compositionString
                let committed = try #require(e.chooseCandidate(at: 0))
                // Public literals in this test only; production engine logs no draft content.
                print("PUBLIC_LOCAL_PINYIN raw=\(String(reflecting: before)) candidate=0 committed=\(String(reflecting: committed)) remaining=\(String(reflecting: e.compositionString))")
                out += committed; count += 1
            }
            #expect(e.compositionString.isEmpty); return out
        }
        #expect(try top("wo") == "我")
        #expect(try top("xinniankuaile") == "新年快乐")
        #expect(try top("nihao") == "你好")
        #expect(try top("mingtianwanshangbadianwomenjianmianba") + "。" == "明天晚上八点我们见面吧。")
        let first = try top("wojintianyoudianmang")
        e.typeASCII("dengxia")
        // A mature dictionary is not an oracle: user chooses 等 rather than the top 灯下.
        let selected = try #require(e.candidates.first { $0.text == "等" })
        #expect(e.chooseCandidate(at: selected.index) == nil)
        let wait = try #require(e.chooseCandidate(at: 0))
        print("PUBLIC_LOCAL_PINYIN raw=dengxia explicitCandidate=\(selected.index):等 committed=\(wait)")
        e.typeASCII("zaihuifuni")
        let again = try #require(e.candidates.first { $0.text == "再" })
        #expect(e.chooseCandidate(at: again.index) == nil)
        let reply = try #require(e.chooseCandidate(at: 0))
        print("PUBLIC_LOCAL_PINYIN raw=zaihuifuni explicitCandidate=\(again.index):再 committed=\(reply)")
        #expect(first + "，" + wait + reply + "。" == "我今天有点忙，等下再回复你。")
        #expect(try top("nihao") + "！" + top("mingtian") + " 9:30 " + top("womenzai") + " LINE " + top("lianxi") + "。" == "你好！明天 9:30 我们在 LINE 联系。")
        #expect(try top("zhejianshiqingwoyijingquerenle") + "，" + top("qingfangxin") + "。" == "这件事情我已经确认了，请放心。")
        #expect(try top("nihao") + "🙂\n" + top("mingtian") + " 9:30 LINE\nhttps://example.com @public_test" == "你好🙂\n明天 9:30 LINE\nhttps://example.com @public_test")
    }
    @Test func tamperedChoiceTextRetainsRawSpellingAndRequiresFreshSelection() throws {
        let e = try engine(); e.typeASCII("nihao")
        let index = try #require(e.candidates.first { $0.text == "你" }?.index)
        let tampered = PinyinCompositionState(pinyin: "nihao", choices: [.init(pinyin: "nihao", candidateIndex: index, candidateText: "拟")])
        #expect(throws: LocalPinyinFailure.self) { try e.restore(tampered) }
        #expect(e.compositionString == "nihao" && e.fixedText.isEmpty)
        #expect(e.chooseCandidate(at: 0) == "你好")
    }
    @Test func dictionaryPredictionsAreLocalAndDoNotTouchAnActiveComposition() throws {
        let e = try engine()
        let predictions = e.predictions(after: "我们")
        #expect(!predictions.isEmpty)
        e.typeASCII("nihao"); let before = e.candidates
        #expect(e.predictions(after: "我们").isEmpty)
        #expect(e.candidates == before && e.compositionString == "nihao")
    }
}
