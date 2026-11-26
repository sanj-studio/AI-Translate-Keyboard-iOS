import SwiftUI
@preconcurrency import Translation

@available(iOS 26.0, *)
struct AppleTranslationLanguagesView: View {
    private struct Language: Identifiable {
        let id: String
        let name: String
        var locale: Locale.Language { .init(identifier: id) }
    }

    private struct Availability {
        let fromChinese: LanguageAvailability.Status
        let toChinese: LanguageAvailability.Status

        var ready: Bool { fromChinese == .installed && toChinese == .installed }
        var hasInstalledDirection: Bool { fromChinese == .installed || toChinese == .installed }

        var nextDirection: Direction? {
            guard fromChinese != .unsupported, toChinese != .unsupported else { return nil }
            if fromChinese == .supported { return .fromChinese }
            if toChinese == .supported { return .toChinese }
            return nil
        }
    }

    private enum Direction: Equatable { case fromChinese, toChinese }

    private struct Preparation: Equatable {
        let id = UUID()
        let language: String
        let direction: Direction
    }

    private static let chinese = Locale.Language(identifier: "zh-Hans")
    @Environment(\.scenePhase) private var scenePhase
    @State private var languages: [Language] = []
    @State private var statuses: [String: Availability] = [:]
    @State private var refreshing = true
    @State private var showingAddLanguages = false
    @State private var search = ""
    @State private var pending: Preparation?
    @State private var configuration: TranslationSession.Configuration?
    @State private var message: String?
    @State private var refreshID = UUID()

    private var installed: [Language] { languages.filter { statuses[$0.id]?.ready == true } }

    var body: some View {
        Form {
            Section("已安装") {
                if refreshing {
                    ProgressView("正在检查语言包")
                } else if installed.isEmpty {
                    Text("暂无可用的本地语言包。").foregroundStyle(.secondary)
                } else {
                    LabeledContent("简体中文", value: "已就绪")
                    ForEach(installed) { language in
                        LabeledContent(language.name, value: "已就绪")
                    }
                }
            }
            Button {
                search = ""
                message = nil
                showingAddLanguages = true
            } label: {
                Label("添加语言", systemImage: "plus")
            }
            NavigationLink("如何删除已下载语言") {
                Form {
                    Text("语言包由 iOS 管理，也可能供其他 App 使用。")
                    Text("打开 Apple 自带的「翻译」App，轻点「…」→「语言」，查看可离线使用的语言。")
                    Text("如果系统列表提供「删除」，可在那里移除语言包。若看不到删除选项，AI 翻译键盘无法代为删除。")
                }
                .navigationTitle("删除语言包")
            }
        }
        .navigationTitle("本地语言管理")
        .sheet(isPresented: $showingAddLanguages, onDismiss: {
            pending = nil
            configuration = nil
            refreshID = UUID()
        }) { addLanguagesView }
        .task(id: refreshID) { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && pending == nil { refreshID = UUID() }
        }
    }

    private var addLanguagesView: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = languages.filter { language in
            guard statuses[language.id]?.nextDirection != nil else { return false }
            let english = Locale(identifier: "en").localizedString(forLanguageCode: language.id)
            let native = Locale(identifier: language.id).localizedString(forLanguageCode: language.id)
            return query.isEmpty || [language.id, language.name, english, native].compactMap { $0 }
                .contains { $0.localizedStandardContains(query) }
        }
        return NavigationStack {
            List {
                if let message { Text(message).foregroundStyle(.secondary) }
                if refreshing && pending == nil {
                    ProgressView("正在检查支持的语言")
                } else if candidates.isEmpty {
                    Text(query.isEmpty ? "暂无可添加的语言。" : "没有找到匹配的语言。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(candidates) { language in
                        if pending?.language == language.id {
                            LabeledContent(language.name) { ProgressView("正在准备").controlSize(.small) }
                        } else if let status = statuses[language.id], let direction = status.nextDirection {
                            Button {
                                message = nil
                                begin(language, direction: direction)
                            } label: {
                                LabeledContent(language.name, value: status.hasInstalledDirection ? "继续下载" : "下载")
                            }
                            .disabled(pending != nil)
                        }
                    }
                }
            }
            .navigationTitle("添加语言")
            .searchable(text: $search, prompt: "搜索语言")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingAddLanguages = false }
                }
            }
            .translationTask(configuration) { [preparation = pending] session in
                guard let preparation, pending == preparation else { return }
                do {
                    try await session.prepareTranslation()
                    try Task.checkCancellation()
                    await finish(preparation)
                } catch {
                    guard pending == preparation else { return }
                    pending = nil
                    configuration = nil
                    if !Task.isCancelled && !(error is CancellationError) {
                        message = "语言包准备未完成。可稍后重试。"
                    }
                    refreshID = UUID()
                }
            }
        }
    }

    private func begin(_ language: Language, direction: Direction) {
        pending = Preparation(language: language.id, direction: direction)
        var next = TranslationSession.Configuration(
            source: direction == .fromChinese ? Self.chinese : language.locale,
            target: direction == .fromChinese ? language.locale : Self.chinese)
        next.invalidate()
        configuration = next
    }

    private func finish(_ preparation: Preparation) async {
        guard let language = languages.first(where: { $0.id == preparation.language }) else { return }
        let status = await availability(for: language, checker: LanguageAvailability())
        guard pending == preparation, !Task.isCancelled else { return }
        statuses[language.id] = status
        let prepared = preparation.direction == .fromChinese ? status.fromChinese : status.toChinese
        if prepared == .installed, let next = status.nextDirection, next != preparation.direction {
            begin(language, direction: next)
            return
        }
        pending = nil
        configuration = nil
        message = status.ready ? "\(language.name)已就绪。" : "\(language.name)尚未就绪。可稍后重试。"
        refreshID = UUID()
    }

    private func refresh() async {
        refreshing = true
        let checker = LanguageAvailability()
        let supported = await checker.supportedLanguages
        guard !Task.isCancelled else { return }
        let names = Locale(identifier: "zh-Hans")
        var known: Set<String> = ["zh"]
        let candidates = (["th", "en"] + supported.compactMap { $0.languageCode?.identifier })
            .filter { known.insert($0).inserted }
            .map { Language(id: $0, name: names.localizedString(forLanguageCode: $0) ?? $0) }
        var current: [String: Availability] = [:]
        for language in candidates {
            let status = await availability(for: language, checker: checker)
            guard !Task.isCancelled else { return }
            current[language.id] = status
        }
        if pending == nil {
            languages = candidates.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
            statuses = current
        }
        refreshing = false
    }

    private func availability(for language: Language, checker: LanguageAvailability) async -> Availability {
        let from = await checker.status(from: Self.chinese, to: language.locale)
        let to = await checker.status(from: language.locale, to: Self.chinese)
        return Availability(fromChinese: from, toChinese: to)
    }
}
