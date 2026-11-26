import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct KeyboardDraftCursorV084Tests {
    @Test func longMixedDraftEditsUseTheVisibleCursorWithoutLosingTheSource() throws {
        for count in [20, 100, 500] {
            let prefix = String(repeating: "中", count: count / 2)
            let suffix = String(repeating: "文", count: count - count / 2) + " LINE 9:30🙂\n第二段"
            var draft = KeyboardDraftBuffer(committedText: prefix + suffix)
            #expect(draft.insertionOffsetUTF16 == (draft.committedText as NSString).length)
            try draft.moveCursor(toUTF16: (prefix as NSString).length)
            try draft.insertCommitted("new🙂")
            #expect(draft.committedText == prefix + "new🙂" + suffix)
            draft.deleteBackward()
            #expect(draft.committedText == prefix + "new" + suffix)
            try draft.setComposition("nihao")
            #expect(throws: (any Error).self) { try draft.moveCursor(toUTF16: 0) }
            let combined = KeyboardDraftDisplay(draft: draft)
            #expect(combined.text == prefix + "newnihao" + suffix)
            try draft.commitCandidate("你好")
            #expect(try draft.translationSource() == prefix + "new你好" + suffix)
            let restored = try JSONDecoder().decode(KeyboardDraftBuffer.self, from: JSONEncoder().encode(draft))
            #expect(restored == draft && restored.insertionOffsetUTF16 == draft.insertionOffsetUTF16)
            #expect(try restored.translationSource() == prefix + "new你好" + suffix)
        }
    }
    @Test func unicodeCursorNeverSplitsComposedCharactersAndOldDraftsDecodeAtEnd() throws {
        var draft = KeyboardDraftBuffer(committedText: "A👨‍👩‍👧‍👦e\u{301}中")
        try draft.moveCursor(toUTF16: 3) // Inside the family emoji.
        #expect(draft.insertionOffsetUTF16 == 1)
        try draft.insertCommitted("X")
        #expect(draft.committedText == "AX👨‍👩‍👧‍👦e\u{301}中")
        draft.deleteBackward(); #expect(draft.committedText == "A👨‍👩‍👧‍👦e\u{301}中")
        try draft.moveCursor(toUTF16: 0); draft.deleteBackward()
        #expect(draft.committedText == "A👨‍👩‍👧‍👦e\u{301}中")
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        json.removeValue(forKey: "cursorUTF16")
        let old = try JSONDecoder().decode(KeyboardDraftBuffer.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.insertionOffsetUTF16 == (old.committedText as NSString).length)
        #expect(old.committedText == draft.committedText)
    }
}
