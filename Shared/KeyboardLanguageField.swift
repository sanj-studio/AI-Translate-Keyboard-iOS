import Foundation

/// Only selects which setting the existing language overlay edits. It never
/// changes the keyboard's input method or a stored destination by itself.
public enum KeyboardLanguageField: String, Codable, CaseIterable, Sendable {
    case source, target

    public var title: String {
        switch self {
        case .source: "原文语言"
        case .target: "目标语言"
        }
    }
}
