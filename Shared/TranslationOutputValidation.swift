import Foundation

/// Compare protected literals without interpreting or rewriting the translation.
public enum TranslationOutputValidation {
    enum LiteralWarning: Equatable {
        case links, handles, both, unavailable

        var message: String {
            switch self {
            case .links: "译文中的网址有更改、增删或重复，请核对后确认采用。"
            case .handles: "译文中的 @账号有更改、增删或重复，请核对后确认采用。"
            case .both: "译文中的网址和 @账号有变动，请核对后确认采用。"
            case .unavailable: "无法核对译文中的网址和 @账号，请检查后确认采用。"
            }
        }
    }

    static func containsProtectedLiterals(_ source: String) throws -> Bool {
        let tokens = try protectedTokens(in: source)
        return !tokens.links.isEmpty || !tokens.handles.isEmpty
    }

    static func literalWarning(_ output: String, for request: TranslationRequest) -> LiteralWarning? {
        do { return try compareLiterals(output, with: request.source) }
        catch { return .unavailable }
    }

    // Older transports have no review UI. Keep their literal integrity requirement.
    public static func validate(_ output: String, for request: TranslationRequest) throws {
        if let warning = try compareLiterals(output, with: request.source) {
            throw TranslationFailure.unavailable(warning.message)
        }
    }

    /// Lightweight local integrity check for Gemini plain-text output without retries or extra AI calls.
    public static func validateGeminiOutput(_ output: String, for request: TranslationRequest) throws {
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranslationFailure.emptyOutput
        }
        let boundaryTags = ["<metadata>", "</metadata>", "<source_text>", "</source_text>"]
        let lowerOutput = output.lowercased()
        let lowerSource = request.source.lowercased()
        if boundaryTags.contains(where: { lowerOutput.contains($0) && !lowerSource.contains($0) }) {
            throw APIProviderFailure.malformedResponse
        }
    }

    private static let languageHeadings: Set<String> = ["源语言", "原文语言", "检测到的语言", "source language", "detected language"]
    private static let translationHeadings: Set<String> = ["译文", "中文译文", "翻译结果", "translation", "translation result"]
    private static let metadataLanguageValues = Set(TranslationLanguage.available.flatMap { language in
        [language.name, Locale(identifier: "en").localizedString(forLanguageCode: language.code) ?? language.name]
    }.map { $0.lowercased() }).union(["简体中文", "繁體中文", "普通话", "chinese", "simplified chinese", "traditional chinese"])

    /// Remove only recognized leading metadata on receive. If the source looks
    /// like labelled content or discusses the labels, preserve its rendering.
    static func cloudReceiveText(_ output: String, original: String) -> String {
        let source = original.precomposedStringWithCompatibilityMapping.lowercased()
        let sourceLabels = ["源语言", "原文语言", "检测到的语言", "译文", "翻译结果", "source language", "detected language", "translation",
                            "ภาษาต้นทาง", "ภาษาต้นฉบับ", "คำแปล", "ผลการแปล", "原文の言語", "元の言語", "翻訳", "訳文"]
        guard !source.contains(":"), !sourceLabels.contains(where: source.contains) else { return output }

        var remaining = output.drop(while: \.isWhitespace)
        var removed = false
        // Only the entire first line may be a language annotation. A prefix
        // such as “源语言：泰语是……” remains ordinary translated prose.
        let firstLine = remaining.prefix(while: { !$0.isNewline })
        if let heading = splitReceiveHeading(firstLine), languageHeadings.contains(heading.label),
           metadataLanguageValues.contains(heading.value.trimmingCharacters(in: .whitespaces).lowercased()) {
            remaining = remaining[firstLine.endIndex...].drop(while: \.isWhitespace)
            removed = true
        }
        let nextLine = remaining.prefix(while: { !$0.isNewline })
        if let heading = splitReceiveHeading(nextLine), translationHeadings.contains(heading.label) {
            remaining = remaining[heading.value.startIndex...].drop(while: \.isWhitespace)
            removed = true
        }
        return removed ? String(remaining) : output
    }

    private static func splitReceiveHeading(_ line: Substring) -> (label: String, value: Substring)? {
        guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
        return (line[..<colon].trimmingCharacters(in: .whitespaces).lowercased(), line[line.index(after: colon)...])
    }

    private static func compareLiterals(_ output: String, with source: String) throws -> LiteralWarning? {
        let original = try protectedTokens(in: source)
        let translated = try protectedTokens(in: output)
        switch (original.links != translated.links, original.handles != translated.handles) {
        case (true, true): return .both
        case (true, false): return .links
        case (false, true): return .handles
        case (false, false): return nil
        }
    }

    private struct ProtectedTokens: Equatable {
        var links: [Data: Int] = [:]
        var handles: [Data: Int] = [:]
    }
    private static func protectedTokens(in text: String) throws -> ProtectedTokens {
        let range = NSRange(text.startIndex..., in: text)
        let string = text as NSString
        let detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let links = detector.matches(in: text, range: range)
        var tokens = ProtectedTokens()
        for link in links where link.url?.scheme?.lowercased() != "mailto" {
            tokens.links[Data(string.substring(with: link.range).utf8), default: 0] += 1
        }
        // ASCII handle segments may contain single internal dots. ASCII email local
        // parts are not handle boundaries; CJK text can directly adjoin a handle.
        let handles = try NSRegularExpression(pattern: #"(?<![A-Za-z0-9._%+@-])@[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)*"#)
        for handle in handles.matches(in: text, range: range) {
            // Exclude URL userinfo/path @ and any detector-recognized email address.
            guard !links.contains(where: { NSIntersectionRange($0.range, handle.range).length > 0 }) else { continue }
            tokens.handles[Data(string.substring(with: handle.range).utf8), default: 0] += 1
        }
        return tokens
    }
}
