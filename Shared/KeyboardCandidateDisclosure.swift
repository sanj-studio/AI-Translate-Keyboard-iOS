/// Derives the chevron behavior from the current candidate presentation.
struct KeyboardCandidateDisclosure {
    enum Action: Equatable {
        case expand, collapse, dismissKeyboard

        var accessibilityLabel: String {
            switch self {
            case .expand: "展开候选词和编辑操作"
            case .collapse: "收起候选词"
            case .dismissKeyboard: "收起键盘"
            }
        }
    }

    let isExpanded: Bool
    let action: Action

    init(isExpanded: Bool, hasCandidates: Bool) {
        self.isExpanded = isExpanded && hasCandidates
        action = hasCandidates ? (self.isExpanded ? .collapse : .expand) : .dismissKeyboard
    }
}
