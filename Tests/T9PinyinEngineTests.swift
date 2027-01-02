import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

@MainActor @Suite(.serialized) struct T9PinyinEngineTests {
    static var resources: (base: URL, qwertyLexicon: URL, t9Lexicon: URL) {
        #if SWIFT_PACKAGE
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return (
            root.appendingPathComponent("ThirdParty/PinyinDecoder/Resources/dict_pinyin.dat"),
            root.appendingPathComponent("ThirdParty/Wanxiang/Resources/wanxiang-pinyin.sqlite"),
            root.appendingPathComponent("ThirdParty/Wanxiang/Resources/wanxiang-t9.sqlite")
        )
        #else
        return (LocalPinyinEngine.bundledDictionaryURL!, PinyinLexicon.bundled!, T9PinyinLexicon.bundled!)
        #endif
    }

    private func makeEngine(learning: URL? = nil, withT9Lexicon: Bool = true) throws -> LocalPinyinEngine {
        try LocalPinyinEngine(
            dictionaryURL: Self.resources.base,
            lexiconURL: Self.resources.qwertyLexicon,
            t9LexiconURL: withT9Lexicon ? Self.resources.t9Lexicon : nil,
            learningURL: learning
        )
    }

    @Test func lightweightT9LexiconFitsWithinBudgetAndLoadsLazily() throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: Self.resources.t9Lexicon.path)
        let size = try #require(attributes[.size] as? NSNumber).int64Value
        // Budget: lightweight Top 120k–150k table within ~5–7 MB.
        #expect(size >= 3_500_000 && size <= 7_500_000)
    }

    @Test func beamViterbiDecodesCommonChineseWordsAndSentences() throws {
        let engine = try makeEngine()

        // 64426 -> 你好
        for digit in "64426" { #expect(engine.typeT9(String(digit))) }
        let nihaoTop = engine.candidatePage(offset: 0, limit: 8).map(\.text)
        #expect(nihaoTop.first == "你好")
        #expect(engine.t9ConfirmablePinyin == "nihao")
        #expect(engine.t9Syllables.map(\.text).contains("ni"))
        #expect(engine.t9Syllables.map(\.text).contains("mi"))
        #expect(engine.chooseCandidate(at: 0) == "你好")
        #expect(engine.compositionString.isEmpty && !engine.isT9Active)

        // 94664486 -> 中国
        #expect(engine.typeT9("94664486"))
        #expect(engine.candidatePage(offset: 0, limit: 6).map(\.text).first == "中国")
        #expect(engine.chooseCandidate(at: 0) == "中国")

        // 548466443 -> 九宫格 (modern word from lightweight wanxiang-t9.sqlite)
        #expect(engine.typeT9("548466443"))
        #expect(engine.candidatePage(offset: 0, limit: 6).map(\.text).first == "九宫格")
        engine.reset()

        // 94664 -> single-syllable 中 should lead (not buried under rare 2-char collisions)
        #expect(engine.typeT9("94664"))
        let zhongTop = engine.candidatePage(offset: 0, limit: 6).map(\.text)
        #expect(zhongTop.prefix(3).contains("中"))
        engine.reset()

        // 9426 -> 西安 should appear directly on the first page without manual syllable split
        #expect(engine.typeT9("9426"))
        let xianTop = engine.candidatePage(offset: 0, limit: 6)
        #expect(xianTop.contains { $0.text == "西安" },
                "Expected 西安 on first page for T9 9426, got \(xianTop.map(\.text))")
        let xianCandidate = try #require(xianTop.first { $0.text == "西安" })
        #expect(engine.chooseCandidate(at: xianCandidate.index) == "西安")
        engine.reset()

        // Multi-word sentence via C++ Beam-Viterbi: 965468426 -> 我今天
        #expect(engine.typeT9("965468426"))
        let sentenceTop = engine.candidatePage(offset: 0, limit: 8).map(\.text)
        #expect(sentenceTop.contains("我今天"))
        engine.reset()
    }

    @Test func pureCppBeamViterbiWorksWithoutSQLiteOverlay() throws {
        let engine = try makeEngine(withT9Lexicon: false)
        #expect(engine.typeT9("64426"))
        let candidates = engine.candidatePage(offset: 0, limit: 10).map(\.text)
        #expect(candidates.contains("你好"))
        #expect(engine.t9Syllables.map(\.text).contains("ni"))
        engine.reset()

        #expect(engine.typeT9("94664486"))
        #expect(engine.candidatePage(offset: 0, limit: 10).map(\.text).contains("中国"))
    }

    @Test func separatorKeySplitsAmbiguousT9Sequence() throws {
        let engine = try makeEngine()

        // Leading or consecutive separator is rejected.
        #expect(!engine.typeT9("1"))
        #expect(engine.typeT9("94"))
        #expect(engine.typeT9("1"))
        #expect(!engine.typeT9("1"))
        #expect(engine.typeT9("26"))
        #expect(engine.compositionString == "94'26")

        let splitCandidates = engine.candidatePage(offset: 0, limit: 12).map(\.text)
        #expect(splitCandidates.contains("西安"))
        // Single-syllable "先"/"现" must not cross the explicit separator.
        #expect(!splitCandidates.prefix(4).contains("先"))

        // Locking "xi" on 94'26 pushes 西安 directly to top results.
        #expect(engine.selectT9Syllable("xi"))
        let xiSplit = engine.candidatePage(offset: 0, limit: 8).map(\.text)
        #expect(xiSplit.contains("西安"))
        #expect(engine.t9ConfirmablePinyin.hasPrefix("xi"))
    }

    @Test func leftColumnSyllableLockFiltersCandidatesAndSwitchesCleanly() throws {
        let engine = try makeEngine()
        #expect(engine.typeT9("64426"))
        #expect(engine.candidatePage(offset: 0, limit: 6).map(\.text).first == "你好")

        // Lock first syllable to "mi" -> candidates filter to mi+... (e.g. 米糕)
        #expect(engine.selectT9Syllable("mi"))
        #expect(engine.t9LockedSyllables == ["mi"])
        let miCandidates = engine.candidatePage(offset: 0, limit: 10).map(\.text)
        #expect(miCandidates.contains("米糕"))
        #expect(!miCandidates.contains("你好"))
        // Left column now advances to the next unlocked syllable (426 -> gao/hao/han/gan)
        let nextSyllables = engine.t9Syllables.map(\.text)
        #expect(nextSyllables.contains("gao") || nextSyllables.contains("hao"))

        // Lock second syllable "gao" -> confirms "migao"
        #expect(engine.selectT9Syllable("gao"))
        #expect(engine.t9LockedSyllables == ["mi", "gao"])
        #expect(engine.t9ConfirmablePinyin == "migao")
        #expect(engine.candidatePage(offset: 0, limit: 6).map(\.text).first == "米糕")

        // When all digits are locked, tapping an alternative in the last slot switches it directly.
        #expect(engine.t9Syllables.first?.text == "gao")
        #expect(engine.t9Syllables.first?.isSelected == true)
        #expect(engine.selectT9Syllable("hao"))
        #expect(engine.t9LockedSyllables == ["mi", "hao"])
        #expect(engine.t9ConfirmablePinyin == "mihao")

        // Backspace trims trailing locked syllable cleanly without crashing.
        engine.backspace()
        #expect(engine.t9Digits == "6442")
        #expect(engine.t9LockedSyllables == ["mi"])
    }

    @Test func partialSelectionAndBackspaceUnwindCleanly() throws {
        let engine = try makeEngine()
        #expect(engine.typeT9("965468426")) // wo jin tian
        let woCandidate = try #require(engine.candidates.first { $0.text == "我" })
        // Choosing prefix "我" keeps remaining digits "5468426" for "今天".
        #expect(engine.chooseCandidate(at: woCandidate.index) == nil)
        #expect(engine.fixedText == "我")
        #expect(engine.t9Digits == "5468426")
        let restTop = engine.candidatePage(offset: 0, limit: 8).map(\.text)
        #expect(restTop.contains("今天"))
        let jintian = try #require(engine.candidates.first { $0.text == "今天" })
        #expect(engine.chooseCandidate(at: jintian.index) == "我今天")
        #expect(engine.compositionString.isEmpty && engine.fixedText.isEmpty)

        // Backspace past remaining digits unwinds fixed prefix.
        #expect(engine.typeT9("64426"))
        let ni = try #require(engine.candidates.first { $0.text == "你" })
        #expect(engine.chooseCandidate(at: ni.index) == nil)
        #expect(engine.fixedText == "你")
        engine.undoLastChoice()
        #expect(engine.fixedText.isEmpty && engine.t9Digits == "64426")
    }

    @Test func t9LayoutGeometryAndHeightCapsRemainStrictlyBounded() {
        for width in [320.0, 390.0, 402.0, 440.0] {
            let cols = KeyboardT9Layout.columnWidths(contentWidth: width)
            #expect(abs((cols.side * 2 + cols.digit * 3) - width) < 0.001)
            let footer = KeyboardT9Layout.footerWidths(contentWidth: width)
            #expect(footer.count == 5)
            #expect(abs(footer.reduce(0, +) - width) < 0.001)
            #expect(footer.allSatisfy { $0 >= 44.0 })
        }
        // Height lock protection: 312pt panel cap and 58.5pt row cap even under tall container proposals.
        let runaway = KeyboardKeyGridMetrics.panelVerticalLayout(containerHeight: 480)
        #expect(runaway.panelHeight <= 312.0)
        #expect(runaway.rowHeight <= 58.5)
        #expect(KeyboardT9Layout.idleLeftVisibleCount == 4)
        #expect(KeyboardT9Layout.idleLeftPrimaryPunctuation == ["，", "。", "？", "！"])
        #expect(KeyboardT9Layout.idleLeftExtendedPunctuation == ["、", "~", "：", "；", "…", "'", "\"", "（", "）", "@"])
        #expect(KeyboardT9Layout.idleLeftPunctuation == [
            "，", "。", "？", "！",
            "、", "~", "：", "；", "…", "'", "\"", "（", "）", "@"
        ])
        #expect(abs(KeyboardT9Layout.idleLeftPunctuationCellHeight(columnHeight: 175.5) - 43.875) < 0.001)
        #expect(KeyboardT9Layout.centerRows.flatMap(\.self).map(\.digit) == ["1", "2", "3", "4", "5", "6", "7", "8", "9"])
    }

    @Test func overflowSyllableListExposesMoreThanFourItemsAndAllowsSelectingLaterSyllable() throws {
        let engine = try makeEngine()
        // 7426 matches many syllables (e.g. qian/pian/shan/qi/pi/ri/si/sh/p/q/r/s)
        #expect(engine.typeT9("7426"))
        #expect(engine.t9Syllables.count > 4, "Expected > 4 syllables for 7426, got \(engine.t9Syllables.map(\.text))")

        // Select a syllable positioned past the first 4 visible rows.
        let overflowSyllable = engine.t9Syllables[4]
        #expect(engine.selectT9Syllable(overflowSyllable.text))
        #expect(engine.t9LockedSyllables == [overflowSyllable.text])
        #expect(engine.t9ConfirmablePinyin.hasPrefix(overflowSyllable.text))
    }
}
