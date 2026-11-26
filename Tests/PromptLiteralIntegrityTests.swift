import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct PromptLiteralIntegrityTests {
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
