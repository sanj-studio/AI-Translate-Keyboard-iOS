#if canImport(UIKit) && canImport(SwiftUI)
import SwiftUI

/// Shared by the App and keyboard so both expose the same explicit actions.
struct LocalTranslationOffer: View {
    let session: TranslationCandidateSession
    var body: some View {
        Button("查看本地译文") { session.openLocal() }
            .accessibilityIdentifier("translation.localOffer")
    }
}

struct TranslationCandidateChoices: View {
    let session: TranslationCandidateSession
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(session.includesLocalCandidate ? TranslationCandidateEngine.allCases : [.gemini], id: \.self) { engine in
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.includesLocalCandidate ? engine.title : (session.results[engine]?.provider ?? engine.title))
                        .font(.subheadline.weight(.semibold))
                    if let result = session.results[engine] {
                        Text(result.text).fixedSize(horizontal: false, vertical: true)
                        if let warning = session.warnings[engine] {
                            Label(warning.message, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.primary)
                                .accessibilityIdentifier("translation.literalWarning.\(engine.rawValue)")
                        }
                        let title = session.includesLocalCandidate ? "采用\(engine.title)译文" : "采用译文"
                        Button(session.warnings[engine] == nil ? title : "确认" + title) { session.choose(engine) }
                            .accessibilityIdentifier("translation.adopt.\(engine.rawValue)")
                    } else if let error = session.errors[engine] {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ProgressView("等待译文…").controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier("translation.candidates")
    }
}
#endif
