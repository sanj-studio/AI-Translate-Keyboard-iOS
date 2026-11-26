import Foundation
@testable import TranslatorCore

@MainActor private final class Host: KeyboardHostDocument {
    var id = UUID()
    var before = "公开测试🫶"
    let after = "保留"
    var mark = ""
    var selected = false
    var ignoresEmptyMark = false
    var exposesMarkedSelection = true
    var clipsMarkedPrefix = false
    var forgetsDocumentOnSelection = false
    var staleAfterEmpty = false
    var stalePoint: KeyboardInsertionPoint?
    var markCalls = 0
    var deleteCalls = 0

    var point: KeyboardInsertionPoint {
        if let stalePoint { return stalePoint }
        let prefix = clipsMarkedPrefix && !mark.isEmpty ? "" : before
        return .init(snapshot: .init(documentID: id, before: prefix + (selected ? "" : mark),
                                     selected: selected ? mark : nil, after: after), hasText: true)
    }

    func setMark(_ value: String, _ range: NSRange) {
        markCalls += 1
        if value.isEmpty && ignoresEmptyMark { return }
        if value.isEmpty && staleAfterEmpty { stalePoint = point }
        else { stalePoint = nil }
        mark = value
        selected = !mark.isEmpty && range.length == mark.utf16.count && exposesMarkedSelection
        if selected && forgetsDocumentOnSelection { id = UUID() }
    }

    func unmark() { before += mark; mark = ""; selected = false }
    func insertText(_ text: String) { preconditionFailure("Backspace inserted host text") }
    func adjustTextPosition(byCharacterOffset offset: Int) { preconditionFailure("Backspace moved the host caret") }
    func deleteBackward() {
        deleteCalls += 1
        if selected { mark = ""; selected = false }
        else { before.removeLast() }
    }

    func compose(_ spelling: String) -> NativeHostMark {
        let result = NativeHostMark(base: point, spelling: spelling)
        setMark(spelling, NSRange(location: spelling.utf16.count, length: 0))
        return result
    }

    func backspace(_ mark: NativeHostMark, leaving shortened: String) -> Bool {
        mark.replaceForBackspace(with: shortened, using: self, setMarkedText: setMark, unmarkText: unmark)
    }
}

@main private struct MarkBackspaceReplay {
    @MainActor static func main() {
        for stale in [false, true] {
            let host = Host()
            let ma = host.compose("ma")
            let base = host.before
            precondition(host.backspace(ma, leaving: "m"))
            precondition(host.mark == "m" && host.deleteCalls == 0)
            host.ignoresEmptyMark = !stale
            host.staleAfterEmpty = stale
            precondition(host.backspace(NativeHostMark(base: ma.base, spelling: "m"), leaving: ""))
            precondition(host.mark.isEmpty && host.before == base && host.deleteCalls == 1)
        }

        let normal = Host()
        let normalMark = normal.compose("m")
        precondition(normal.backspace(normalMark, leaving: "") && normal.deleteCalls == 0)
        precondition(normalMark.isCleared(at: normal.point))

        let opaque = Host()
        let opaqueMark = opaque.compose("m")
        opaque.ignoresEmptyMark = true
        opaque.exposesMarkedSelection = false
        precondition(!opaque.backspace(opaqueMark, leaving: "") && opaque.deleteCalls == 0)
        precondition(opaque.mark == "m" && opaqueMark.matches(opaque.point))

        let clipped = Host()
        let clippedMark = clipped.compose("m")
        clipped.clipsMarkedPrefix = true
        clipped.ignoresEmptyMark = true
        precondition(!clipped.backspace(clippedMark, leaving: "") && clipped.deleteCalls == 0)

        let switched = Host()
        let switchedMark = switched.compose("m")
        switched.ignoresEmptyMark = true
        switched.forgetsDocumentOnSelection = true
        precondition(!switched.backspace(switchedMark, leaving: "") && switched.deleteCalls == 0)

        let lostFocus = Host()
        let oldMark = lostFocus.compose("m")
        lostFocus.id = UUID()
        let oldCalls = lostFocus.markCalls
        precondition(!lostFocus.backspace(oldMark, leaving: "") && lostFocus.markCalls == oldCalls)

        print("PASS 7 offline scenarios: ma → m → empty, ignored/stale empty writes, normal cancellation, and no destructive fallback with hidden selection, clipped context, or a changed document.")
    }
}
