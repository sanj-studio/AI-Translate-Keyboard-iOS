import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct PromptLiteralIntegrityTests {
    @Test func cloudReceivePreservesLegitimateLabelsAndAllBodyLineBreaks() throws {
        for original in ["源语言：泰语\n你好", "Source language: Thai\nHello", "ภาษาต้นทาง ภาษาไทย\nสวัสดี", "原文の言語はタイ語\nこんにちは"] {
            let translated = "源语言：泰语\n你好。"
            #expect(TranslationOutputValidation.cloudReceiveText(translated, original: original) == translated)
        }
        let body = "泰语是我明天要学的语言。\n\n第二段：请保留。\n  缩进行。"
        #expect(TranslationOutputValidation.cloudReceiveText("源语言：泰语\n\n中文译文：\n\n" + body,
                                                             original: "พรุ่งนี้ฉันจะเรียนภาษาไทย\n\nเจอกัน") == body)
        let ambiguous = "源语言：泰语是我明天要学的语言。\n第二段。"
        #expect(TranslationOutputValidation.cloudReceiveText(ambiguous, original: "พรุ่งนี้เจอกัน") == ambiguous)
        let original = "พรุ่งนี้เธอจะไปไหน"
        let request = try TranslationRequest(source: original, settings: .init().receiveSettings)
        #expect(request.cloudTranslationPrompt.contains("Silently detect the source language"))
        #expect(request.cloudTranslationPrompt.contains("translate them if they are part of the original"))
        #expect(request.cloudTranslationPrompt.contains("Use idiomatic wording a native speaker would choose"))
    }
    @Test func publicLinksAreNotSlashEscapedButQuotedDataAndLiteralBackslashesRoundTrip() throws {
        let source = "请到 https://example.com/path?q=1&v=2 联系 @public_test。🙂\n" + #"原样保留 C:\temp\note 与字面 \n；引号 \" 也是内容。"#
        let request = try TranslationRequest(source: source, settings: .init())
        let marker = "Source JSON string:\n"
        let payload = try #require(request.prompt.components(separatedBy: marker).last)
        #expect(try JSONDecoder().decode(String.self, from: Data(payload.utf8)) == source)
        #expect(payload.contains("https://example.com/path?q=1&v=2"))
        #expect(!payload.contains(#"https:\/\/"#))
        #expect(request.prompt.contains("Preserve URLs and @usernames byte-for-byte"))
    }
}
