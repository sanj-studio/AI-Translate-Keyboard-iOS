import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct TranslationOutputValidationTests {
    private func chineseRequest(_ source: String, targetCode: String = "zh-Hans") throws -> TranslationRequest {
        var settings = TranslationSettings()
        settings.source = .init(code: "auto", name: "自动识别")
        settings.target = .init(code: targetCode, name: "中文")
        return try TranslationRequest(source: source, settings: settings)
    }
    @Test func protectedLiteralReviewDoesNotJudgeThaiOrChineseText() throws {
        for source in ["สวัสดี", "สมชาย", "Alice", "LINE", "王小明", "🙂👍🏽", "123.45 10:30"] {
            let request = try chineseRequest(source)
            #expect(TranslationOutputValidation.literalWarning(source, for: request) == nil)
            try TranslationOutputValidation.validate(source, for: request)
        }
    }
    @Test func establishedChineseThaiSuccessAndProperNamesRemainAccepted() throws {
        let sending = try TranslationRequest(source: "今天晚上一起吃饭吗？", settings: .init())
        try TranslationOutputValidation.validate("คืนนี้ไปกินข้าวด้วยกันไหม?", for: sending)
        try TranslationOutputValidation.validate("今晚一起去吃饭吗？", for: chineseRequest("คืนนี้ไปกินข้าวด้วยกันไหม"))
        try TranslationOutputValidation.validate("你好 Alice", for: chineseRequest("สวัสดี Alice"))
        try TranslationOutputValidation.validate("王小明", for: chineseRequest("王小明"))
        try TranslationOutputValidation.validate("𠀀", for: chineseRequest("𠀀"))
        #expect(try chineseRequest("สวัสดี").prompt.contains("Destination language code: zh-Hans"))
        #expect(try chineseRequest("สวัสดี").prompt.contains("Preserve proper names"))
    }
    @Test func OCRMixedTextCanBePresentedWithoutLanguageJudgment() throws {
        var settings = TranslationSettings(); settings.source = .init(code: "auto", name: "自动识别"); settings.target = .chinese
        let source = "明天安排：เจอกันตอนเก้าโมง"
        let request = try TranslationRequest(source: source, settings: settings, sourceIsOCR: true)
        try TranslationOutputValidation.validate(source, for: request)
    }

    @Test func fourObservedNativeEscapedURLResponsesAreRejectedWithoutRepair() throws {
        let source = """
        你好！
        我今天有点忙，等下再回复你。
        这件事情我已经确认了，请放心，明天晚上八点我们在 LINE 联系。
        明天 9:30 请在 https://example.com 联系 @public_test。🙂
        我今天不去，你明天晚上八点能来吗？
        """
        // Public responses captured in device-native-eleven-languages.public.json.
        // Replaying these strings is a regression contract, not a new model request.
        let responses: [(String, String)] = [
            ("en", #"""
            Hi!
            I’m a little busy today, so I’ll reply later.
            I’ve already confirmed this, so don’t worry. Let’s get in touch on LINE tomorrow at 8:00 p.m.
            Please contact @public_test at https:\/\/example.com tomorrow at 9:30. 🙂
            I’m not going today. Can you come tomorrow at 8:00 p.m.?
            """#),
            ("ko", #"""
            안녕하세요!
            오늘은 조금 바빠서 이따가 답장할게요.
            이 일은 이미 확인했으니 걱정하지 마세요. 내일 저녁 8시에 LINE으로 연락할게요.
            내일 9:30에 https:\/\/example.com에서 @public_test에게 연락해 주세요. 🙂
            오늘은 안 가요. 내일 저녁 8시에 올 수 있나요?
            """#),
            ("id", #"""
            Halo!
            Hari ini aku agak sibuk, nanti aku balas lagi.
            Soal ini sudah aku pastikan, jangan khawatir. Besok malam pukul delapan kita hubungi satu sama lain lewat LINE.
            Besok pukul 9:30, hubungi @public_test di https:\/\/example.com.🙂
            Hari ini aku tidak pergi. Besok malam pukul delapan kamu bisa datang?
            """#),
            ("es", #"""
            ¡Hola!
            Hoy estoy un poco ocupada; te respondo más tarde.
            Ya he confirmado este asunto, no te preocupes. Mañana a las ocho de la noche nos ponemos en contacto por LINE.
            Mañana a las 9:30, ponte en contacto con @public_test en https:\/\/example.com. 🙂
            Hoy no voy. ¿Puedes venir mañana a las ocho de la noche?
            """#)
        ]
        for (target, response) in responses {
            let request = try chineseRequest(source, targetCode: target)
            #expect(throws: TranslationFailure.self) { try TranslationOutputValidation.validate(response, for: request) }
            #expect(response.contains(#"https:\/\/example.com"#))
            #expect(request.source == source)
        }
    }

    @Test func unchangedRawURLsAllowCJKPunctuationAndUnicodePaths() throws {
        for (source, outputs) in [
            ("请看 https://example.com/path?x=1#part。", ["参照 https://example.com/path?x=1#part。", "https://example.com/path?x=1#part！", "「https://example.com/path?x=1#part」"]),
            ("网址 https://例子.中国/测试。", ["链接：https://例子.中国/测试。", "https://例子.中国/测试！"]),
            ("https://example.com/a%5Cb", ["https://example.com/a%5Cb。"])
        ] {
            let request = try chineseRequest(source)
            for output in outputs { try TranslationOutputValidation.validate(output, for: request) }
        }
    }

    @Test func completeURLMultisetCannotBeSatisfiedByPrefixOrNormalization() throws {
        let source = "https://example.com/a https://example.com/a https://second.example/b?x=%2F"
        let request = try chineseRequest(source)
        try TranslationOutputValidation.validate("https://second.example/b?x=%2F；https://example.com/a、https://example.com/a。", for: request)
        for output in [
            "https://example.com/a https://second.example/b?x=%2F", // lost duplicate
            source + " https://new.example/", // invented link
            source.replacingOccurrences(of: "/a", with: "/a-extra"),
            source.replacingOccurrences(of: "%2F", with: "/"),
            source.replacingOccurrences(of: "https:", with: "http:")
        ] {
            #expect(throws: TranslationFailure.self) { try TranslationOutputValidation.validate(output, for: request) }
        }
    }

    @Test func literalBackslashesAreComparedRatherThanBlindlyUnescaped() throws {
        let request = try chineseRequest("访问 https://example.com/a%5Cb")
        for output in [#"访问 https:\/\/example.com/a%5Cb"#, #"访问 https://example.com/a\b"#] {
            #expect(throws: TranslationFailure.self) { try TranslationOutputValidation.validate(output, for: request) }
        }
        let literalSource = #"保留 https://example.com/a\b"#
        try TranslationOutputValidation.validate(literalSource, for: chineseRequest(literalSource))
        #expect(throws: TranslationFailure.self) {
            try TranslationOutputValidation.validate("保留 https://example.com/ab", for: chineseRequest(literalSource))
        }
    }

    @Test func ASCIIHandlesPreserveCaseDotsMultiplicityAndCJKBoundaries() throws {
        let source = "联系@public_test、@first.last；邮件 person@example.com；https://example.com/@url_path"
        let request = try chineseRequest(source)
        try TranslationOutputValidation.validate("@first.lastさんと@public_test에게：person@example.com，https://example.com/@url_path。", for: request)
        for output in [
            source.replacingOccurrences(of: "@public_test", with: "@public_other"),
            source.replacingOccurrences(of: "@first.last", with: "@first.other"),
            source.replacingOccurrences(of: "@public_test", with: "@Public_test"),
            source + " @public_test",
            source.replacingOccurrences(of: "@public_test", with: "")
        ] {
            #expect(throws: TranslationFailure.self) { try TranslationOutputValidation.validate(output, for: request) }
        }
        // Email localparts are excluded, not interpreted as standalone @handles.
        try TranslationOutputValidation.validate("联系 @first.last。", for: chineseRequest("邮箱 person@example.com，联系 @first.last。"))
    }
}

struct ReceiveOutputV08ContractsTests {
    @Test func OCREchoCanBePresentedInAnyLanguage() throws {
        for (source, target) in [("明天晚上八点见", TranslationLanguage.english),
                                  ("こんにちは", .vietnamese), ("안녕하세요", .german), ("สวัสดี", .japanese)] {
            var settings = TranslationSettings(); settings.source = .automatic; settings.target = target
            let request = try TranslationRequest(source: source, settings: settings, sourceIsOCR: true)
            try TranslationOutputValidation.validate(source, for: request)
        }
    }
    @Test func OCRAlreadyChineseMayRetainNecessaryLatinNamesAndNumericEmoji() throws {
        var settings = TranslationSettings(); settings.source = .automatic; settings.target = .chinese
        for source in ["明天在 LINE 联系 Alice", "9:30 🙂", "123"] {
            let request = try TranslationRequest(source: source, settings: settings, sourceIsOCR: true)
            try TranslationOutputValidation.validate(source, for: request)
        }
    }
}
