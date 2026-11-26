import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct KeyboardUsageTests {
    @Test func semanticEmojiUsesExactWordsAndExistingUnicodeCatalog() {
        let table = KeyboardEmojiSuggestions.table
        #expect((300...400).contains(table.count))
        #expect(table.values.allSatisfy { values in
            (1...3).contains(values.count) && Set(values).count == values.count &&
                values.allSatisfy { $0.count == 1 && KeyboardEmoji.known.contains($0) }
        })
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("中国") == ["🇨🇳"])
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("爱") == ["❤️"])
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("狗") == ["🐶"])
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("猫") == ["🐱"])
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("生日") == ["🎂", "🎉"])
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("开心") == ["😊", "😄"])
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("下雨") == ["🌧️", "☔"])
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("飞机") == ["✈️"])
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("咖啡") == ["☕️"])
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("谢谢") == ["🙏"])
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("zhongguo").isEmpty)
        #expect(KeyboardEmojiSuggestions.forConfirmedWord("去中国").isEmpty)
    }

    @Test func recentsKeepWholeEmojiAndPreferFrequentRecentChoices() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let categories = KeyboardEmoji.categories
        #expect(categories.count == 9 && KeyboardEmoji.known.count >= 500)
        for group in categories {
            #expect(Set(group.values).count == group.values.count)
            #expect(group.values.allSatisfy { $0.count == 1 })
        }
        let history = EmojiHistory(directory: folder)
        let date = Date(timeIntervalSince1970: 1_000_000)
        let sample = ["👍🏽", "👨‍👩‍👧‍👦", "🇹🇭", "❤️‍🔥"]
        for (offset, emoji) in sample.enumerated() {
            #expect(history.record(emoji, at: date.addingTimeInterval(Double(offset)))?.first == emoji)
        }
        #expect(history.record("👍🏽", at: date.addingTimeInterval(4))?.first == "👍🏽")
        #expect(history.record("👨‍👩‍👧‍👦", at: date.addingTimeInterval(5))?.first == "👨‍👩‍👧‍👦")
        #expect(EmojiHistory(directory: folder).recent() == ["👨‍👩‍👧‍👦", "👍🏽", "❤️‍🔥", "🇹🇭"])
        #expect(history.record("arbitrary text", at: date) == nil)
        for (offset, emoji) in categories[0].values.prefix(40).enumerated() {
            _ = history.record(emoji, at: date.addingTimeInterval(Double(offset + 6)))
        }
        #expect(history.recent().count == EmojiHistory.limit)
    }

    @Test func learningDecayAndClearDoNotRestoreLegacyCounts() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PinyinSelectionCounts(file: folder.appendingPathComponent("learning.json"))
        let legacy = folder.appendingPathComponent("legacy.json")
        let key = PinyinSelectionCounts.digest("zhang\0帐")
        try JSONEncoder().encode([key: 3]).write(to: legacy)
        store.adoptLegacy(from: legacy)
        #expect(try store.load().legacyWeight(for: "zhang", word: "帐") > 0)
        let now = Date(timeIntervalSince1970: 1_000_000)
        for _ in 0..<4 { _ = store.record(pinyin: "zhang", word: "章", at: now) }
        let later = now.addingTimeInterval(180 * 86_400)
        _ = store.record(pinyin: "zhang", word: "帐", at: later)
        let rank = try store.load().rank(for: "zhang", at: later)
        #expect(rank[PinyinSelectionCounts.digest("帐"), default: 0] > rank[PinyinSelectionCounts.digest("章"), default: 0])
        #expect(try store.load().rank(for: "zhang", at: later.addingTimeInterval(400 * 86_400)).isEmpty)
        try store.clear()
        store.adoptLegacy(from: legacy)
        let cleared = try store.load()
        #expect(cleared.legacyHandled && cleared.importedCounts.isEmpty && cleared.bySpelling.isEmpty)
    }
}
