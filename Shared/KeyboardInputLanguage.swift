import Foundation

/// Local key interpretation, independent from the translation source language.
public enum KeyboardInputLanguage: String, Codable, Sendable {
    case chinesePinyin, english
}
