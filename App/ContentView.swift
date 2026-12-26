import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        TabView {
            SendTranslationView().tabItem { Label("发送翻译", systemImage: "keyboard") }
            ReceiveTranslationTestView().tabItem { Label("接收翻译", systemImage: "text.bubble") }
            SettingsView().tabItem { Label("设置中心", systemImage: "gearshape") }
        }
        .tint(.indigo)
        .alert("操作提示", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("知道了") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }
}

struct SendTranslationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ""
    @State private var pendingConsentAction: (() -> Void)?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    LabeledContent("翻译引擎", value: model.settings.selectedProvider.displayName)
                        .accessibilityIdentifier("send.engine")
                    if model.selectedCloudProviderMissingKey {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("尚未配置 \(model.settings.selectedProvider.displayName) API Key，点击翻译将自动使用 Apple 本地翻译。")
                                    .font(.footnote).foregroundStyle(.secondary)
                                Button("切换为 Apple 本地翻译") {
                                    model.settings.selectedProvider = .appleLocal
                                    model.saveSettings()
                                }
                                .font(.footnote.weight(.medium))
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                    }
                    Text("待翻译原文").font(.headline)
                    TextEditor(text: Binding(get: { draft }, set: { text in
                        if !draft.utf8.elementsEqual(text.utf8) { model.invalidateSendDraft() }
                        draft = text
                    })).frame(minHeight: 130).padding(8)
                        .background(.background).clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
                        .accessibilityIdentifier("send.source")
                    Button {
                        runWithConsentIfNeeded {
                            let startedAt = DispatchTime.now()
                            if model.prepare(text: draft) {
                                model.translatePrepared(startedAt: startedAt)
                            }
                        }
                    } label: {
                        HStack {
                            Label(model.translationWorking ? "翻译中…" : "翻译", systemImage: "sparkles")
                            if model.translationWorking { ProgressView().controlSize(.small) }
                        }.frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).disabled(model.translationWorking || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("send.translate")
                    if let pending = model.pending {
                        GroupBox("AI 翻译结果预览") {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("\(pending.request.settings.source.name) → \(pending.request.settings.target.name) · \(pending.request.settings.selectedProvider.displayName)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(pending.result?.text ?? (model.translationWorking ? "等待译文…" : "译文尚未就绪，原文已保留。可重新翻译或取消。"))
                                    .textSelection(.enabled).accessibilityIdentifier("send.preview")
                                if let result = pending.result {
                                    Text(result.provider).font(.caption).foregroundStyle(.secondary)
                                        .accessibilityIdentifier("send.resultProvider")
                                    if let elapsed = (model.timingRecords.last(where: { $0.requestID == result.requestID })
                                        ?? model.translationCandidates.finishedTiming.flatMap { $0.requestID == result.requestID ? $0 : nil })?.availableMilliseconds {
                                        LabeledContent("点击到译文可用", value: elapsed.formatted(.number.precision(.fractionLength(1))) + " ms")
                                            .font(.caption)
                                    }
                                }
                                if model.translationCandidates.offerVisible {
                                    LocalTranslationOffer(session: model.translationCandidates)
                                }
                                if model.translationCandidates.choosing {
                                    TranslationCandidateChoices(session: model.translationCandidates)
                                }
                                if pending.request.capture != nil { Text("该请求来自译键键盘。请回到原聊天软件，在键盘中确认使用译文。").font(.footnote) }
                                HStack {
                                    Button("重新翻译") {
                                        let source = pending.request.source
                                        let capture = pending.request.capture
                                        runWithConsentIfNeeded {
                                            let startedAt = DispatchTime.now()
                                            if model.prepare(text: source, capture: capture) {
                                                model.translatePrepared(startedAt: startedAt)
                                            }
                                        }
                                    }.disabled(model.translationWorking)
                                    Button("取消", role: .cancel) { model.cancel() }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Text("在聊天软件中切换到「译键 - AI翻译键盘」，输入原文并点击「发送翻译」，即可在输入框中翻译并由你确认发送。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding()
            }.navigationTitle("发送翻译")
                .alert(ThirdPartyAIConsentNotice.title,
                       isPresented: Binding(get: { pendingConsentAction != nil }, set: { if !$0 { pendingConsentAction = nil } })) {
                    Button(ThirdPartyAIConsentNotice.confirmTitle) {
                        let action = pendingConsentAction
                        pendingConsentAction = nil
                        model.acceptThirdPartyAIConsent()
                        action?()
                    }
                    Button(ThirdPartyAIConsentNotice.cancelTitle, role: .cancel) {
                        pendingConsentAction = nil
                    }
                } message: {
                    Text(ThirdPartyAIConsentNotice.message(for: model.settings.selectedProvider))
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { model.invalidateSendDraft() }
                }
                .onDisappear { model.invalidateSendDraft() }
                .task {
                    while !Task.isCancelled {
                        model.refresh()
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
        }
    }

    private func runWithConsentIfNeeded(_ action: @escaping () -> Void) {
        if model.needsThirdPartyAIConsent {
            pendingConsentAction = action
        } else {
            action()
        }
    }
}

/// A manual main-App receive test. It never changes the keyboard receive flow,
/// the outgoing mailbox or conversation data, and only reads clipboard on tap.
struct ReceiveTranslationTestView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ""
    @State private var translated: String?
    @State private var provider: String?
    @State private var elapsedMilliseconds: Double?
    @State private var candidates = TranslationCandidateSession()
    @State private var revision = UUID()
    @State private var error: String?
    @State private var pendingConsent = false
    private var working: Bool { candidates.running }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    LabeledContent("接收语言", value: "自动识别 → 中文")
                    LabeledContent("翻译引擎", value: model.settings.selectedProvider.displayName)
                    if model.selectedCloudProviderMissingKey {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle").foregroundStyle(.secondary)
                            Text("尚未配置 \(model.settings.selectedProvider.displayName) API Key，点击翻译将自动使用 Apple 本地翻译。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                    }
                    HStack {
                        Text("接收原文").font(.headline)
                        Spacer()
                        Button {
                            // Clipboard read is user-initiated, never performed on view load.
                            if let pasted = UIPasteboard.general.string {
                                setReceiveDraft(pasted)
                                translated = nil
                                provider = nil
                                elapsedMilliseconds = nil
                                error = nil
                            } else {
                                error = "剪贴板没有可粘贴的文字。"
                            }
                        } label: {
                            Label("粘贴", systemImage: "doc.on.clipboard")
                        }
                        .disabled(working)
                        .accessibilityIdentifier("receive.paste")
                    }
                    TextEditor(text: Binding(get: { draft }, set: { text in setReceiveDraft(text) }))
                        .frame(minHeight: 145)
                        .padding(8)
                        .background(.background)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
                        .accessibilityIdentifier("receive.source")
                    Button {
                        if model.needsThirdPartyAIConsent {
                            pendingConsent = true
                        } else {
                            let startedAt = DispatchTime.now()
                            startReceive(startedAt: startedAt)
                        }
                    } label: {
                        HStack {
                            Label(working ? "翻译中…" : "翻译", systemImage: "sparkles")
                            if working { ProgressView().controlSize(.small) }
                        }.frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(working || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("receive.translate")
                    if candidates.offerVisible { LocalTranslationOffer(session: candidates) }
                    if candidates.choosing { TranslationCandidateChoices(session: candidates) }
                    if working {
                        Button("取消翻译", role: .cancel) { candidates.cancel() }
                            .accessibilityIdentifier("receive.cancel")
                    }

                    if let translated {
                        GroupBox("中文译文") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(translated)
                                    .textSelection(.enabled)
                                    .accessibilityIdentifier("receive.preview")
                                if let provider {
                                    Text(provider).font(.caption).foregroundStyle(.secondary)
                                }
                                if let elapsedMilliseconds {
                                    LabeledContent("点击到译文可用", value: elapsedMilliseconds.formatted(.number.precision(.fractionLength(1))) + " ms")
                                        .font(.caption)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if let error {
                        Text(error).foregroundStyle(.red)
                            .accessibilityIdentifier("receive.error")
                    }
                    Text("可粘贴或手动输入外语文本，点击翻译查看中文译文。仅在你点击粘贴时读取剪贴板，不会影响聊天软件中的消息。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding()
            }
            .navigationTitle("接收翻译")
            .alert(ThirdPartyAIConsentNotice.title, isPresented: $pendingConsent) {
                Button(ThirdPartyAIConsentNotice.confirmTitle) {
                    model.acceptThirdPartyAIConsent()
                    startReceive(startedAt: .now())
                }
                Button(ThirdPartyAIConsentNotice.cancelTitle, role: .cancel) {}
            } message: {
                Text(ThirdPartyAIConsentNotice.message(for: model.settings.selectedProvider))
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { candidates.cancel() }
            }
            .onChange(of: model.settings) { _, _ in candidates.invalidateIfNeeded() }
            .onDisappear { candidates.cancel() }
        }
    }

    private func setReceiveDraft(_ text: String) {
        let edited = !draft.utf8.elementsEqual(text.utf8)
        draft = text
        if edited {
            revision = UUID()
            translated = nil; provider = nil; elapsedMilliseconds = nil
            candidates.invalidateIfNeeded()
        }
    }

    private func startReceive(startedAt: DispatchTime) {
        do {
            let request = try TranslationRequest(source: draft, settings: model.settings.receiveSettings)
            let capturedRevision = revision
            translated = nil; provider = nil; elapsedMilliseconds = nil; error = nil
            candidates.start(request, startedAt: startedAt, offerLocal: true, surface: .appReceive, validate: {
                guard revision == capturedRevision, draft == request.source else { throw CancellationError() }
                try model.validateReceiveConfiguration(request)
            }, describe: AppModel.safeError, adopt: { result, _ in
                translated = result.text
                provider = result.provider
                return true
            }, finish: { outcome in
                model.refreshTimingRecords()
                switch outcome {
                case .success:
                    elapsedMilliseconds = (model.timingRecords.last(where: { $0.requestID == request.id })
                        ?? candidates.finishedTiming.flatMap { $0.requestID == request.id ? $0 : nil })?.availableMilliseconds
                case .failure(let failure):
                    error = AppModel.safeError(failure)
                }
            })
        } catch { self.error = AppModel.safeError(error) }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var showingOtherLanguages = false
    @State private var personalizationEnabled = true
    @State private var personalizationAvailable = false
    @State private var confirmingLearningClear = false
    @State private var showingTimingBreakdown = false
    @State private var geminiKey = ""
    @State private var confirmingGeminiKeyDeletion = false
    @State private var openAIKey = ""
    @State private var confirmingOpenAIKeyDeletion = false
    @State private var pendingOpenAITestConsent = false
    private var languageOptions: [TranslationLanguage] {
        var result = TranslationLanguage.available
        for language in [model.settings.source, model.settings.target, model.settings.receiveSource, model.settings.receiveTarget] where language != .automatic && !result.contains(language) {
            result.append(language)
        }
        return result
    }
    @ViewBuilder private func cloudModelRows(_ provider: AIProviderID, configured: Bool) -> some View {
        let selected = model.settings.providerConfigurations[provider.rawValue]?.selectedModelID
        let active = APITranslationProvider.resolvedModel(for: provider, selected: selected)
        let options = model.cloudModels[provider] ?? []
        let mayRefresh = configured && !model.refreshingCloudModels.contains(provider)
        LabeledContent("当前模型", value: active ?? "未配置")
        if !options.isEmpty || selected != nil {
            Picker("翻译模型", selection: Binding(
                get: { selected ?? "" },
                set: { model.chooseCloudModel($0.isEmpty ? nil : $0, for: provider) }
            )) {
                Text("使用推荐模型").tag("")
                if let selected, !options.contains(selected) { Text(selected).tag(selected) }
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
        }
        Button {
            Task { await model.refreshCloudModels(provider) }
        } label: {
            Label("刷新模型列表", systemImage: "arrow.clockwise")
        }
        .disabled(!mayRefresh)
        if model.refreshingCloudModels.contains(provider) { ProgressView() }
        else if let error = model.cloudModelErrors[provider] {
            Text(error).font(.footnote).foregroundStyle(.red)
        } else if model.cloudModels[provider]?.isEmpty == true {
            Text("当前 Key 的目录中没有兼容的文字模型。").font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func timingRow(_ label: String, _ milliseconds: Double?) -> some View {
        if let milliseconds, milliseconds.isFinite, milliseconds >= 0 {
            LabeledContent(label, value: milliseconds.formatted(.number.precision(.fractionLength(1))) + " ms")
        }
    }
    private func timingInterval(_ record: TranslationTimingRecord, _ end: String, after start: String) -> Double? {
        guard let first = record.elapsedMilliseconds[start], let last = record.elapsedMilliseconds[end],
              first.isFinite, last.isFinite, last >= first else { return nil }
        return last - first
    }
    private func timingStatus(_ record: TranslationTimingRecord) -> String { timingStatus(record.status) }
    private func timingStatus(_ status: TranslationTraceStatus) -> String {
        switch status.rawValue {
        case "succeeded": "译文已返回"
        case "cancelled": "已取消"
        default: "未完成"
        }
    }
    @ViewBuilder
    private func candidateTimingRows(_ record: TranslationTimingRecord) -> some View {
        if let candidate = record.candidate {
            timingRow("Gemini 译文就绪或结束", candidate.geminiMilliseconds)
            timingRow("显示本地入口", candidate.offerMilliseconds)
            timingRow("打开本地候选", candidate.openedMilliseconds)
            timingRow("Apple 候选耗时", candidate.appleMilliseconds)
            if let status = candidate.geminiStatus { LabeledContent("Gemini 结果", value: timingStatus(status)) }
            if let status = candidate.appleStatus { LabeledContent("Apple 候选结果", value: timingStatus(status)) }
            if let selected = candidate.selected {
                LabeledContent("选择", value: selected.title)
                LabeledContent("应用结果", value: candidate.applied == true ? "已应用" : "未确认")
            }
        }
        if record.provider == .gemini {
            if let correction = record.geminiCorrectionStatus {
                LabeledContent("纠正重试", value: timingStatus(correction))
            }
            let usage = record.geminiUsageMetadata
            LabeledContent("Token 元数据", value: usage?.metadataComplete == true ? "SDK 已回报各轮" : "UNKNOWN")
            if usage?.metadataComplete == true {
                let total = usage?.knownTotal
                LabeledContent("Token 总量", value: total == nil ? "UNKNOWN" : String(total ?? 0))
            }
        }
    }
    private func chooseTarget(_ language: TranslationLanguage) {
        do { try model.settings.chooseTarget(language) }
        catch { model.error = error.localizedDescription }
    }
    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section("AI 翻译") {
                    Picker("翻译引擎", selection: $model.settings.selectedProvider) {
                        Text("Apple 本地翻译").tag(AIProviderID.appleLocal)
                        Text("Gemini AI").tag(AIProviderID.gemini)
                        Text("OpenAI").tag(AIProviderID.openAI)
                    }
                    .accessibilityIdentifier("settings.aiProvider")
                    .onChange(of: model.settings.selectedProvider) { _, _ in geminiKey = "" }
                    NavigationLink("本地语言管理") {
                        if #available(iOS 18.0, *) {
                            AppleTranslationLanguagesView()
                        } else {
                            Text("本地语言管理需要 iOS 18 或更新版本。")
                                .navigationTitle("本地语言管理")
                        }
                    }
                    .accessibilityIdentifier("settings.localLanguages")
                    Text("默认使用 Apple 本地翻译，无需配置 API Key 即可体验。如需更自然的聊天语境，可切换为 Gemini AI 或 OpenAI 并填入你自己的 API Key。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if model.settings.selectedProvider == .gemini {
                    Section("Gemini AI") {
                        cloudModelRows(.gemini, configured: model.geminiKeyConfigured)
                        LabeledContent("API Key", value: model.geminiKeyConfigured ? "已保存" : "未配置")
                        Link("在 Google AI Studio 创建 Key", destination: URL(string: "https://aistudio.google.com/api-keys")!)
                        SecureField("输入 Google AI Studio API Key", text: $geminiKey)
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .privacySensitive()
                            .accessibilityIdentifier("settings.geminiKey")
                        Button("保存 API Key") {
                            model.saveGeminiKey(geminiKey)
                            geminiKey = ""
                        }
                        .disabled(geminiKey.isEmpty)
                        Toggle("允许键盘使用 Gemini Key", isOn: Binding(
                            get: { model.geminiKeyboardAllowed }, set: { model.setGeminiKeyboardAccess($0) }))
                            .disabled(!model.geminiKeyConfigured && !model.geminiKeyboardAllowed)
                        if model.geminiKeyConfigured || model.geminiKeyboardAllowed {
                            Button("删除本机 Gemini Key", role: .destructive) { confirmingGeminiKeyDeletion = true }
                        }
                        if let error = model.geminiKeyError { Text(error).font(.footnote).foregroundStyle(.red) }
                        Text("Key 保存在本机钥匙串。翻译使用你自己的 Google 项目额度。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if model.settings.selectedProvider == .openAI {
                    Section("OpenAI") {
                        Text(model.openAIStatus)
                            .font(.footnote)
                            .accessibilityIdentifier("settings.openAIStatus")
                        SecureField("输入 OpenAI API Key", text: $openAIKey)
                            .textContentType(nil)
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .privacySensitive()
                            .disabled(model.openAIBusy)
                            .accessibilityIdentifier("settings.openAIKey")
                        Button("保存 API Key") {
                            let key = openAIKey
                            openAIKey = ""
                            _ = model.saveOpenAIKey(key)
                        }
                        .disabled(model.openAIBusy || openAIKey.isEmpty)
                        .accessibilityIdentifier("settings.saveOpenAIKey")
                        cloudModelRows(.openAI, configured: model.openAIKeyConfigured)
                        Button {
                            if model.needsThirdPartyAIConsent(for: .openAI) {
                                pendingOpenAITestConsent = true
                            } else {
                                Task { await model.testOpenAIConnection() }
                            }
                        } label: {
                            HStack {
                                Text("测试连接")
                                if model.openAIBusy { ProgressView().controlSize(.small) }
                            }
                        }
                        .disabled(model.openAIBusy || !model.openAIKeyConfigured)
                        .accessibilityIdentifier("settings.testOpenAIConnection")
                        Text("测试连接会发送一条示例短句以验证 API Key 可用性，并消耗极少量服务商额度。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Section("OpenAI · 键盘授权") {
                        Toggle("允许译键键盘使用此 Key", isOn: Binding(
                            get: { model.settings.providerConfigurations[AIProviderID.openAI.rawValue]?.allowKeyboard == true },
                            set: { model.setOpenAIKeyboardAccess($0) }))
                            .disabled(model.openAIBusy || !model.openAIKeyConfigured)
                            .accessibilityIdentifier("settings.openAIKeyboardAccess")
                        if model.settings.providerConfigurations[AIProviderID.openAI.rawValue]?.allowKeyboard == true {
                            Button("取消键盘授权", role: .destructive) { model.setOpenAIKeyboardAccess(false) }
                                .disabled(model.openAIBusy)
                        }
                        Text("默认关闭。开启后，键盘扩展将读取本机钥匙串中的加密共享副本；关闭后立即删除共享副本。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Section("OpenAI · 凭据管理") {
                        Button("删除本机 OpenAI API Key", role: .destructive) {
                            confirmingOpenAIKeyDeletion = true
                        }
                        .disabled(model.openAIBusy || !model.openAIKeyConfigured)
                        .accessibilityIdentifier("settings.deleteOpenAIKey")
                        Text("API Key 仅加密保存在本机钥匙串中，不会上传至开发者服务器。请妥善保管个人密钥；删除本机副本后，如需撤销请前往 OpenAI 控制台操作。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("键盘") {
                    Toggle("个性化候选排序", isOn: Binding(get: { personalizationEnabled }, set: { enabled in
                        do {
                            try PinyinSelectionCounts.shared().setEnabled(enabled)
                            personalizationEnabled = enabled
                        } catch { model.error = "无法保存候选排序设置。" }
                    }))
                    .accessibilityIdentifier("settings.pinyinPersonalization")
                    .disabled(!personalizationAvailable)
                    Button("清除学习记录", role: .destructive) { confirmingLearningClear = true }
                        .disabled(!personalizationAvailable)
                        .accessibilityIdentifier("settings.clearPinyinLearning")
                    Text("词频只保存在此设备上。键盘能访问共享容器时，新拼音组合会应用这里的设置。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("最近翻译耗时") {
                    NavigationLink("OpenAI API 诊断详情") { OpenAIDiagnosticDetailsView() }
                    NavigationLink("Gemini API 诊断详情") { OpenAIDiagnosticDetailsView(provider: .gemini) }
                        .accessibilityIdentifier("settings.openAIDiagnostics")
                    if let record = model.timingRecords.last(where: { $0.status == .succeeded && $0.availableMilliseconds != nil }) {
                        timingRow("点击到完整译文可用", record.availableMilliseconds)
                        LabeledContent("实际服务", value: record.candidate?.selected?.title ?? record.provider.displayName)
                        LabeledContent("记录时间", value: record.recordedAt.formatted(date: .abbreviated, time: .standard))
                    } else {
                        Text("尚无完整译文的耗时记录。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let record = model.timingRecords.last {
                        if record.status != .succeeded {
                            LabeledContent("最近一次尝试", value: "\(record.provider.displayName) · \(timingStatus(record))")
                        }
                        DisclosureGroup("分段耗时", isExpanded: $showingTimingBreakdown) {
                            if record.status != .succeeded {
                                LabeledContent("尝试时间", value: record.recordedAt.formatted(date: .abbreviated, time: .standard))
                            }
                            if let modelID = record.modelID { LabeledContent("实际模型", value: modelID) }
                            timingRow("点击到可解析译文", record.elapsedMilliseconds["firstText"])
                            timingRow("请求准备", record.elapsedMilliseconds["requestPrepared"])
                            if record.appleLocal != nil {
                                timingRow("语言包检查", timingInterval(record, "appleReadinessCompleted", after: "appleReadinessStarted"))
                                timingRow("Apple 本地翻译", timingInterval(record, "appleTranslationCompleted", after: "appleTranslationStarted"))
                                timingRow("校验并发布译文", timingInterval(record, "translationAvailable", after: "appleTranslationCompleted"))
                            } else {
                                timingRow(record.provider == .chatGPT ? "授权检查/恢复" : "凭证准备",
                                          timingInterval(record, "authorizationReady", after: "requestPrepared"))
                                timingRow("请求准备与校验", timingInterval(record, "networkStarted", after: "authorizationReady"))
                                timingRow("请求至响应完成", record.responseMilliseconds)
                                timingRow("解析并发布译文", timingInterval(record, "translationAvailable", after: "responseCompleted"))
                            }
                            candidateTimingRows(record)
                            timingRow("结果视图出现", record.elapsedMilliseconds["previewPresented"])
                            if let parameters = record.reportedParameters ?? record.requestedParameters {
                                if let effort = parameters.reasoningEffort { LabeledContent("推理强度", value: effort) }
                                if let verbosity = parameters.verbosity { LabeledContent("输出详略", value: verbosity) }
                            }
                            timingRow("请求开始到可解析译文", record.firstTextMilliseconds)
                            timingRow("网络建连耗时", record.connectionMilliseconds)
                            timingRow("键盘写入", record.keyboardWriteMilliseconds)
                            Text("建连只涵盖连接阶段。系统粘贴入口从交付文本开始计时。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }.accessibilityIdentifier("settings.translationTiming")
                Section("发送语言与方向") {
                    Picker("原文语言", selection: $model.settings.source) {
                        Text("自动识别（中文 / 英文）").tag(TranslationLanguage.automatic)
                        Text("中文").tag(TranslationLanguage.chinese)
                        Text("英语").tag(TranslationLanguage.english)
                    }.accessibilityIdentifier("settings.sourceLanguage")
                    Picker("译文语言", selection: Binding(get: { model.settings.target }, set: { chooseTarget($0) })) {
                        ForEach(languageOptions) { Text($0.name).tag($0) }
                    }.accessibilityIdentifier("settings.targetLanguage")
                    Button("其他语言与地区…") { showingOtherLanguages = true }.accessibilityIdentifier("settings.moreLanguages")
                    Picker("语气", selection: $model.settings.tone) {
                        ForEach(TranslationTone.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.accessibilityIdentifier("settings.tone")
                }
                Section("接收语言与方向") {
                    LabeledContent("原文语言", value: TranslationLanguage.automatic.name)
                        .accessibilityIdentifier("settings.receiveSourceLanguage")
                    LabeledContent("译文语言", value: TranslationLanguage.chinese.name)
                        .accessibilityIdentifier("settings.receiveTargetLanguage")
                    Picker("语气", selection: $model.settings.receiveTone) {
                        ForEach(TranslationTone.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.accessibilityIdentifier("settings.receiveTone")
                }
                Section("键盘启用与接收翻译") {
                    Button("打开 App 设置") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    Text("设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → 译键 - AI翻译键盘。允许完全访问后可共享请求与结果。原有键盘保留，使用地球键切换。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("隐私与数据") {
                    Toggle("同意向所选第三方 AI 服务商发送待翻译文本", isOn: $model.settings.hasAcceptedThirdPartyAIConsent)
                        .accessibilityIdentifier("settings.thirdPartyAIConsent")
                    Text("使用远程第三方 AI 引擎（Gemini / OpenAI）时，你提交的文本将直接发送至所选第三方 AI 服务商处理，本应用不在开发者服务器留存记录。关闭此开关后，下次使用远程 AI 翻译前将重新提示确认。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("拼音输入和候选学习记录保存在设备本地，不需要向翻译模型发送拼音。使用 Apple 本地翻译时，文本在设备本地处理。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("键盘仅在你主动点击接收翻译或粘贴时尝试读取剪贴板；iOS 可能要求授权。不会后台持续监听剪贴板，也不会保存接收翻译历史。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("设置中心").onChange(of: model.settings) { _, _ in model.saveSettings() }
            .onAppear {
                model.refreshTimingRecords()
                let snapshot = try? PinyinSelectionCounts.shared().load()
                personalizationAvailable = snapshot?.version == 1
                personalizationEnabled = snapshot?.enabled ?? true
            }
            .task {
                while !Task.isCancelled {
                    model.refreshTimingRecords()
                    do { try await Task.sleep(for: .seconds(2)) }
                    catch { return }
                }
            }
            .alert(ThirdPartyAIConsentNotice.title, isPresented: $pendingOpenAITestConsent) {
                Button(ThirdPartyAIConsentNotice.confirmTitle) {
                    model.acceptThirdPartyAIConsent()
                    Task { await model.testOpenAIConnection() }
                }
                Button(ThirdPartyAIConsentNotice.cancelTitle, role: .cancel) {}
            } message: {
                Text(ThirdPartyAIConsentNotice.message(for: .openAI))
            }
            .confirmationDialog("清除候选学习记录？", isPresented: $confirmingLearningClear, titleVisibility: .visible) {
                Button("清除学习记录", role: .destructive) {
                    do { try PinyinSelectionCounts.shared().clear() }
                    catch { model.error = "无法清除候选学习记录。" }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("候选将恢复基础词库排序。草稿和表情记录会保留。")
            }
            .confirmationDialog("删除 OpenAI API Key？", isPresented: $confirmingOpenAIKeyDeletion, titleVisibility: .visible) {
                Button("删除 Key 与键盘授权", role: .destructive) {
                    openAIKey = ""
                    model.deleteOpenAIKey()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只删除本机私有 Keychain 项及键盘共享副本；不会替你撤销 OpenAI 控制台中的密钥。")
            }
            .confirmationDialog("删除本机 Gemini Key？", isPresented: $confirmingGeminiKeyDeletion, titleVisibility: .visible) {
                Button("删除 Key 与键盘授权", role: .destructive) {
                    geminiKey = ""
                    model.deleteGeminiKey()
                }
                Button("取消", role: .cancel) {}
            }
                .sheet(isPresented: $showingOtherLanguages) {
                    OtherTranslationLanguageView { language in chooseTarget(language) }
                }
                .onDisappear { openAIKey = ""; geminiKey = "" }
        }
    }
}

struct OtherTranslationLanguageView: View {
    let choose: (TranslationLanguage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var error: String?
    private func select(_ language: TranslationLanguage) { choose(language); dismiss() }
    var body: some View {
        NavigationStack {
            List {
                Section("其他语言") {
                    ForEach(TranslationLanguage.otherLanguages) { language in
                        Button(language.name) { select(language) }
                    }
                }
                Section("语言地区变体") {
                    TextField("例如 en-US 或 pt-BR", text: $code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("settings.customLanguageCode")
                    Button("使用语言标识") {
                        do { select(try TranslationLanguage.resolve(code: code)) }
                        catch { self.error = error.localizedDescription }
                    }.accessibilityIdentifier("settings.applyLanguageCode")
                    if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                    Text("支持列表中的常用语言及系统可识别的地区语言标识（如 en-US、pt-BR）。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("其他语言").toolbar { Button("关闭") { dismiss() } }
        }
    }
}

private struct OpenAIDiagnosticDetailsView: View {
    var provider: AIProviderID = .openAI
    @Environment(\.scenePhase) private var scenePhase
    @State private var records: [TranslationTimingRecord] = []
    @State private var loaded = false
    @State private var statusMessage: String?
    @State private var confirmingClear = false

    var body: some View {
        List {
            Section("最近 20 笔 \(provider.displayName) 诊断记录") {
                if loaded && records.isEmpty { Text("暂无 \(provider.displayName) 记录。").foregroundStyle(.secondary) }
                if !loaded { ProgressView() }
                ForEach(records, id: \.requestID) { record in
                    DisclosureGroup {
                        detail(record)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.recordedAt.formatted(date: .abbreviated, time: .standard))
                            Text("\(record.cloudPerformance?.surface?.rawValue ?? record.geminiSurface ?? "入口 N/A") · \(status(record)) · \(milliseconds(record.finishedMilliseconds))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("openAI.diagnostic.record")
                }
            }
            Section {
                Button("复制脱敏诊断日志") { copyLog() }
                    .accessibilityIdentifier("openAI.diagnostic.copy")
                    .disabled(records.isEmpty)
                Button("清除诊断记录", role: .destructive) { confirmingClear = true }
                    .accessibilityIdentifier("openAI.diagnostic.clear")
                    .disabled(records.isEmpty)
                if let statusMessage { Text(statusMessage).font(.footnote) }
            } footer: {
                Text("客户端观察到的等待包含网络往返和远端处理。缺少服务端计时时，无法单独判断排队或模型生成耗时。系统粘贴入口从交付文本开始计时。")
            }
        }
        .navigationTitle("API 诊断详情")
        .task { await load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } }
        }
        .refreshable { await load() }
        .confirmationDialog("清除 \(provider.displayName) 诊断记录？", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("清除诊断记录", role: .destructive) { clearLog() }
        }
    }

    private func status(_ record: TranslationTimingRecord) -> String {
        switch record.status {
        case .succeeded: "完成"
        case .failed: "失败"
        case .cancelled: "取消"
        }
    }

    private func milliseconds(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "N/A" }
        return value.formatted(.number.precision(.fractionLength(2))) + " ms"
    }

    @ViewBuilder private func detail(_ record: TranslationTimingRecord) -> some View {
        let details = record.cloudPerformance
        let response = record.openAIResponse
        let http = record.cloudHTTP
        let missing = "NOT_PROVIDED"
        if let longest = OpenAIDiagnosticTimeline.longest(record) {
            LabeledContent(longest.title, value: milliseconds(longest.ms))
                .fontWeight(.semibold)
        }
        LabeledContent("Trace ID", value: record.requestID.uuidString)
        LabeledContent("Build", value: details?.build ?? missing)
        LabeledContent("HTTP 状态", value: record.httpStatus.map(String.init) ?? missing)
        LabeledContent("x-request-id", value: record.serviceRequestID ?? missing)
        LabeledContent("请求模型", value: record.modelID ?? missing)
        LabeledContent("实际模型", value: details?.returnedModel ?? missing)
        LabeledContent("API 完成状态", value: details?.responseStatus ?? missing)
        if provider == .openAI {
            LabeledContent("请求服务层", value: details?.requestedTier ?? missing)
            LabeledContent("实际服务层", value: response?.serviceTier ?? missing)
            LabeledContent("openai-processing-ms", value: details?.processingMilliseconds.map { milliseconds($0) } ?? missing)
        }
        if let server = details?.serverTiming {
            ForEach(server.keys.sorted(), id: \.self) { key in
                LabeledContent("服务端报告 · \(key)", value: milliseconds(server[key]))
            }
        } else {
            LabeledContent("server-timing", value: missing)
        }
        LabeledContent("网络类型（仅类型）", value: details?.network?.rawValue ?? "N/A")
        LabeledContent("网络类型来源", value: details?.networkSource ?? "N/A")
        LabeledContent("HTTP 协议", value: details?.httpProtocol ?? "N/A")
        LabeledContent("连接", value: http?.connectionReused.map { $0 ? "复用" : "新建" } ?? "N/A")
        LabeledContent("HTTP transaction 数", value: (http?.transactionCount).mapNumber ?? "N/A")
        LabeledContent("API 请求次数", value: (record.openAIRequestAttempts ?? record.geminiUsageMetadata?.attempts).mapNumber ?? missing)
        LabeledContent("输入 Token", value: (response?.inputTokens ?? record.geminiUsageMetadata?.prompt).mapNumber ?? missing)
        LabeledContent("输出 Token", value: (response?.outputTokens ?? record.geminiUsageMetadata?.output).mapNumber ?? missing)
        LabeledContent("推理 Token", value: (response?.reasoningTokens ?? record.geminiUsageMetadata?.thinking).mapNumber ?? missing)
        if let stage = OpenAIDiagnosticTimeline.failureStage(record) {
            LabeledContent("最后已知阶段", value: stage)
            LabeledContent("错误类型", value: details?.failure ?? record.hostReplacement?.reason?.rawValue ?? missing)
        }
        if let replacement = record.hostReplacement {
            LabeledContent("原位替换次数", value: String(replacement.attempts))
        }
        DisclosureGroup("从点击开始的时间线") {
            ForEach(OpenAIDiagnosticTimeline.entries) { entry in
                LabeledContent(entry.title, value: milliseconds(record.elapsedMilliseconds[entry.id]))
            }
        }
        DisclosureGroup("区间耗时") {
            ForEach(OpenAIDiagnosticTimeline.intervals) { interval in
                LabeledContent(interval.title, value: milliseconds(interval.duration(record)))
            }
        }
    }

    private func load() async {
        let provider = provider
        let read = await Task.detached(priority: .utility) {
            try? TranslationDiagnostics.recent().filter { $0.provider == provider }.suffix(20).reversed()
        }.value
        guard !Task.isCancelled else { return }
        if let read { records = Array(read) }
        else { statusMessage = "诊断记录暂不可读。" }
        loaded = true
    }

    private func copyLog() {
        let snapshot = records
        let provider = provider
        Task {
            let json = await Task.detached(priority: .utility) {
                (try? OpenAIDiagnosticTimeline.export(Array(snapshot.reversed()), provider: provider)).map { String(decoding: $0, as: UTF8.self) }
            }.value
            guard let json else { statusMessage = "无法生成诊断日志。"; return }
            UIPasteboard.general.setItems([["public.utf8-plain-text": json]], options: [.localOnly: true])
            statusMessage = "脱敏 JSON 已复制。"
        }
    }

    private func clearLog() {
        let provider = provider
        Task {
            do {
                try await Task.detached(priority: .utility) { try TranslationDiagnostics.clearCloud(provider) }.value
                await load()
                statusMessage = "\(provider.displayName) 诊断记录已清除。"
            } catch { statusMessage = "清除诊断记录失败。" }
        }
    }
}

private extension Optional where Wrapped == Int {
    var mapNumber: String? { map(String.init) }
}
