import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

@MainActor @Suite(.serialized) struct KeyboardLexiconUpgradeTests {
    static var resources: (base: URL, overlay: URL) {
        #if SWIFT_PACKAGE
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return (root.appendingPathComponent("ThirdParty/PinyinDecoder/Resources/dict_pinyin.dat"),
                root.appendingPathComponent("ThirdParty/Wanxiang/Resources/wanxiang-pinyin.sqlite"))
        #else
        return (LocalPinyinEngine.bundledDictionaryURL!, PinyinLexicon.bundled!)
        #endif
    }
    private func engine(learning: URL? = nil) throws -> LocalPinyinEngine {
        try LocalPinyinEngine(dictionaryURL: Self.resources.base, lexiconURL: Self.resources.overlay, learningURL: learning)
    }

    @Test func fullSpellingsRankAndCommitActualDictionaryWords() throws {
        let decoder = try engine()
        let cases = [
            ("huzhiming", "胡志明", 0), ("huzhimingshi", "胡志明市", 0), ("qingmai", "清迈", 0),
            ("mangu", "曼谷", 0), ("henei", "河内", 1), ("xian'gang", "岘港", 0), ("xianggang", "香港", 0),
            ("xi'an", "西安", 0)
        ]
        for (spelling, word, rank) in cases {
            for key in spelling { #expect(decoder.typeASCII(String(key))) }
            let candidates = decoder.candidatePage(offset: 0, limit: 6)
            print("PINYIN_PUBLIC \(spelling) \(candidates.map(\.text))")
            #expect(candidates.indices.contains(rank))
            #expect(candidates[rank].text == word)
            #expect(decoder.chooseCandidate(at: rank) == word)
            #expect(decoder.compositionString.isEmpty && decoder.candidateCount == 0)
        }
    }

    @Test func oneSyllableCharactersComeBeforeUnlearnedPhrasesAndLearnedPhraseCanLead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("learning.json")
        let decoder = try engine(learning: url)
        for spelling in ["kuai", "xian"] {
            decoder.reset()
            #expect(decoder.typeASCII(spelling))
            let candidates = decoder.candidates.map(\.text)
            print("SINGLE_SYLLABLE_PUBLIC \(spelling): \(Array(candidates.prefix(12)))")
            #expect(candidates.count > 6)
            let firstPhrase = try #require(candidates.firstIndex { $0.count > 1 })
            #expect((3...5).contains(firstPhrase))
            #expect(candidates[..<firstPhrase].allSatisfy { $0.count == 1 })
            // Candidates are still accessible by the displayed index.
            let character = try #require(decoder.candidates.first { $0.text == (spelling == "kuai" ? "快" : "先") })
            #expect(decoder.chooseCandidate(at: character.index) == character.text)
        }
        // High-weight multi-syllable words on single-syllable spellings surface on the first page.
        for (spelling, expectedWord) in [
            ("xian", "西安"), ("jie", "饥饿"), ("tian", "提案"),
            ("kuai", "酷爱"), ("lian", "立案"), ("jue", "巨额"), ("yuan", "预案")
        ] {
            decoder.reset()
            #expect(decoder.typeASCII(spelling))
            let firstPage = decoder.candidatePage(offset: 0, limit: 6)
            #expect(firstPage.contains { $0.text == expectedWord },
                    "Expected \(expectedWord) on first page for \(spelling), got \(firstPage.map(\.text))")
            let target = try #require(firstPage.first { $0.text == expectedWord })
            #expect(decoder.chooseCandidate(at: target.index) == expectedWord)
        }
        // A user-confirmed phrase is allowed ahead of the default characters.
        decoder.reset()
        decoder.typeASCII("kuai")
        let phrase = try #require(decoder.candidates.first { $0.text == "酷爱" })
        #expect(decoder.chooseCandidate(at: phrase.index) == "酷爱")
        decoder.recordConfirmedSelection(pinyin: "kuai", word: "酷爱")
        decoder.typeASCII("kuai")
        #expect(decoder.candidates.first?.text == "酷爱")
        #expect(decoder.chooseCandidate(at: 0) == "酷爱")
        // Learned phrase must not spill into unrelated pinyin.
        decoder.typeASCII("xian")
        #expect(decoder.candidates.first?.text.count == 1)
    }

    @Test func selectionLearningSurvivesAnEngineRestart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("learning.json")
        let first = try engine(learning: url)
        for _ in 0..<3 {
            first.typeASCII("henei")
            let target = try #require(first.candidates.first { $0.text == "河内" })
            #expect(first.chooseCandidate(at: target.index) == "河内")
            first.recordConfirmedSelection(pinyin: "henei", word: "河内")
        }
        let restarted = try engine(learning: url)
        restarted.typeASCII("henei")
        #expect(restarted.candidates.first?.text == "河内")
        let disk = try String(contentsOf: url, encoding: .utf8)
        #expect(!disk.contains("henei") && !disk.contains("河内"))
    }

    @Test func nativeCharacterPromotionPreservesEveryCandidateAndItsCommitIndex() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("learning.json")
        let store = PinyinSelectionCounts(file: url)
        let decoder = try engine(learning: url)
        func words(_ spelling: String, in engine: LocalPinyinEngine) -> [PinyinCandidate] {
            engine.reset()
            engine.typeASCII(spelling)
            return stride(from: 0, to: engine.candidateCount, by: 24).flatMap {
                engine.candidatePage(offset: $0, limit: 24)
            }
        }
        let base = words("zhang", in: decoder)
        let unlearned = try engine()
        #expect(words("zhang", in: unlearned) == base)
        let target = try #require(base.first { $0.text == "帐" })
        #expect(target.index > 0)
        #expect(decoder.chooseCandidate(at: target.index) == "帐")
        #expect(words("zhang", in: decoder) == base) // Decoder selection alone is not confirmation.
        decoder.reset()
        decoder.recordConfirmedSelection(pinyin: "zhang", word: "帐")
        let promoted = words("zhang", in: decoder)
        print("ZHANG_PUBLIC before=\(base.prefix(10).map(\.text)) after=\(promoted.prefix(10).map(\.text))")
        #expect(promoted.first?.text == "帐")
        #expect(promoted.dropFirst().map(\.text) == base.filter { $0.index != target.index }.map(\.text))
        #expect(decoder.chooseCandidate(at: 0) == "帐")
        let last = try #require(words("zhang", in: decoder).last)
        #expect(decoder.chooseCandidate(at: last.index) == last.text)
        let restarted = try engine(learning: url)
        #expect(words("zhang", in: restarted).first?.text == "帐")
        for spelling in ["zhan", "zhangsan"] {
            #expect(words(spelling, in: restarted) == words(spelling, in: unlearned))
        }
        for _ in 0..<3 {
            let other = try #require(words("zhang", in: restarted).first { $0.text == "章" })
            #expect(restarted.chooseCandidate(at: other.index) == "章")
            restarted.recordConfirmedSelection(pinyin: "zhang", word: "章")
        }
        #expect(words("zhang", in: restarted).first?.text == "章")
        try store.setEnabled(false)
        #expect(words("zhang", in: restarted) == base)
        try store.setEnabled(true)
        #expect(words("zhang", in: restarted).first?.text == "章")
        try store.clear()
        #expect(words("zhang", in: restarted) == base)
        try Data("{broken".utf8).write(to: url)
        #expect(words("zhang", in: restarted) == base)
    }

    @Test func latestExplicitSelectionWinsAgainstEstablishedFrequencyAfterReload() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("learning.json")
        let store = PinyinSelectionCounts(file: url)
        let date = Date()

        for (spelling, frequent, alternative) in [("shi", "是", "事"), ("henei", "盒内", "河内"), ("kuai", "快", "酷爱")] {
            let decoder = try engine(learning: url)
            decoder.typeASCII(spelling)
            let baseline = decoder.candidates.map(\.text)
            #expect(baseline.contains(frequent) && baseline.contains(alternative))
            for _ in 0..<44 { _ = store.record(pinyin: spelling, word: frequent, at: date) }
            decoder.reset()
            decoder.typeASCII(spelling)
            #expect(decoder.candidates.first?.text == frequent)

            let target = try #require(decoder.candidates.first { $0.text == alternative })
            #expect(decoder.chooseCandidate(at: target.index) == alternative)
            decoder.recordConfirmedSelection(pinyin: spelling, word: alternative, at: date)
            let restarted = try engine(learning: url)
            restarted.typeASCII(spelling)
            let promoted = restarted.candidatePage(offset: 0, limit: 2).map(\.text)
            print("PINYIN_SWITCH \(spelling) \(promoted)")
            #expect(promoted == [alternative, frequent])

            let switchedBack = try #require(restarted.candidates.first { $0.text == frequent })
            #expect(restarted.chooseCandidate(at: switchedBack.index) == frequent)
            restarted.recordConfirmedSelection(pinyin: spelling, word: frequent, at: date)
            decoder.typeASCII(spelling)
            let confirmed = decoder.candidatePage(offset: 0, limit: 2).map(\.text)
            print("PINYIN_SWITCH_BACK \(spelling) \(confirmed)")
            #expect(confirmed == [frequent, alternative])
        }
    }

    @Test func nativePartialChoicesRemainReversibleAndLongSpellingRemainsIntact() throws {
        let decoder = try engine()
        decoder.typeASCII("nihao")
        #expect(decoder.candidateCount > 12)
        let page = decoder.candidatePage(offset: 6, limit: 6)
        #expect(page.first?.index == 6)
        let partial = try #require(decoder.candidates.first { $0.text == "你" })
        #expect(decoder.chooseCandidate(at: partial.index) == nil)
        let state = decoder.compositionState()
        let reopened = try engine()
        try reopened.restore(state)
        #expect(reopened.fixedText == "你")
        reopened.undoLastChoice()
        #expect(reopened.candidates.first?.text == "你好")
        reopened.backspace()
        #expect(reopened.compositionString == "niha")
        reopened.reset()
        let long = "nihaonihaonihaonihaonihaonihaonihao"
        #expect(reopened.typeASCII(long))
        #expect(reopened.chooseCandidate(at: 0) != nil)
        #expect(!reopened.compositionString.isEmpty && long.hasSuffix(reopened.compositionString))
    }

    @Test func draftOnlyReplacesTheMatchedWordAndRejectsAStaleRange() throws {
        var draft = KeyboardDraftBuffer(committedText: "问候🙂: Teh, world!")
        let text = draft.committedText as NSString
        try draft.moveCursor(toUTF16: text.range(of: "Teh").location + 1)
        let word = try #require(EnglishWord.around(draft.insertionOffsetUTF16, in: draft.committedText))
        try draft.replaceEnglishWord(word, with: "The")
        #expect(draft.committedText == "问候🙂: The, world!")
        #expect(throws: TranslationFailure.self) { try draft.replaceEnglishWord(word, with: "Other") }
    }
}

@MainActor struct EnglishOfflineCandidateTests {
    @Test func completionsAndCorrectionsFromBundledDictionary() {
        let candidates = EnglishWordCandidates(url: KeyboardLexiconUpgradeTests.resources.overlay)
        let cases = [("hel", ["hello", "help"]), ("tomor", ["tomorrow"]),
                     ("trans", ["translate", "translation"]), ("teh", ["the"]),
                     ("HEL", ["HELLO", "HELP"]), ("Hel", ["Hello", "Help"])]
        for (word, expected) in cases {
            let output = candidates.suggestions(for: word)
            print("ENGLISH_PUBLIC \(word) \(output)")
            for candidate in expected { #expect(output.contains(candidate)) }
        }
    }
}
