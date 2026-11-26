import Testing
#if SWIFT_PACKAGE
@testable import TranslatorCore
#else
@testable import AIChatTranslator
#endif

struct KeyboardCandidateDisclosureTests {
    @Test func chevronExpandsAndCollapsesOnlyCurrentCandidates() {
        #expect(KeyboardCandidateDisclosure(isExpanded: false, hasCandidates: true).action == .expand)
        let open = KeyboardCandidateDisclosure(isExpanded: true, hasCandidates: true)
        #expect(open.isExpanded && open.action == .collapse)
    }

    @Test func candidateLossClosesAnOpenPanelAndNextTapDismissesKeyboard() {
        for wasExpanded in [false, true] {
            let next = KeyboardCandidateDisclosure(isExpanded: wasExpanded, hasCandidates: false)
            #expect(!next.isExpanded && next.action == .dismissKeyboard)
        }
    }
}
