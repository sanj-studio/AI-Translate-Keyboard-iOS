#if canImport(UIKit)
import CoreTransferable
import UIKit

/// One system-delivered paste item. A share sheet can provide a web URL
/// representation without providing a separate plain-text representation.
struct ExplicitRecentPaste: Transferable, Sendable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (text: String) in Self(text: text) })
        ProxyRepresentation(importing: { (url: URL) throws in
            guard let text = webLink(url) else { throw InvalidLink() }
            return Self(text: text)
        })
    }

    private struct InvalidLink: Error {}

    private static func webLink(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return url.absoluteString
    }

    static func isWebLink(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text) else { return false }
        return webLink(url) != nil
    }

    /// Called only after the keyboard's explicit clipboard action. Keep the
    /// original text when present; from a link preview take only its URL.
    @MainActor static func read(from board: UIPasteboard) -> String? {
        guard board.numberOfItems == 1 else { return nil }
        if board.hasURLs, let url = board.url {
            let rawString = board.hasStrings ? board.string : nil
            if rawString == nil || rawString == url.absoluteString || board.hasImages {
                return webLink(url)
            }
        }
        if board.hasStrings && !board.hasImages { return board.string }
        return nil
    }
}
#endif
