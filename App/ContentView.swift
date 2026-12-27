import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            InterfaceSettingsView()
                .tabItem { Label("界面设置", systemImage: "slider.horizontal.3") }
            KeyboardSettingsView()
                .tabItem { Label("键盘设置", systemImage: "keyboard") }
            AISettingsView()
                .tabItem { Label("AI 设置", systemImage: "sparkles") }
        }
        .tint(.indigo)
        .onChange(of: model.settings) { _, _ in
            model.saveSettings()
        }
        .alert("操作提示", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("知道了") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }
}

// MARK: - Tab 1: 界面设置

struct InterfaceSettingsView: View {
    @Environment(AppModel.self) private var model

    private var shortTargetName: String {
        let target = model.settings.target
        if target == .chinese { return "中文" }
        return String(target.name.prefix(2))
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    KeyboardToolbarPreviewCard(
                        targetShortName: shortTargetName,
                        showPasteButton: model.settings.showToolbarPasteButton,
                        showEmojiButton: model.settings.showEmojiButton
                    )
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                    .listRowBackground(Color.clear)
                } header: {
                    Text("键盘顶栏与候选栏实时预览")
                } footer: {
                    Text("切换下方开关时，上方缩略预览会实时反映「AI翻译键盘」顶栏粘贴按钮与候选栏表情按钮的显示效果。")
                }

                Section {
                    Toggle("显示工具栏粘贴按钮", isOn: $model.settings.showToolbarPasteButton.animation(.easeInOut(duration: 0.2)))
                        .accessibilityIdentifier("settings.showToolbarPasteButton")
                    Toggle("显示候选栏表情按钮", isOn: $model.settings.showEmojiButton.animation(.easeInOut(duration: 0.2)))
                        .accessibilityIdentifier("settings.showEmojiButton")
                } header: {
                    Text("按钮显示开关")
                } footer: {
                    Text("关闭后，键盘将隐藏对应按钮以获得更宽敞的翻译与选词区域。修改会即时同步到「AI翻译键盘」。")
                }
            }
            .navigationTitle("界面设置")
        }
    }
}

private struct KeyboardToolbarPreviewCard: View {
    let targetShortName: String
    let showPasteButton: Bool
    let showEmojiButton: Bool

    private let sampleCandidates = ["你好", "今天", "谢谢", "好的"]
    private let decorativeKeys = ["Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P"]

    private var keyboardSurface: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x22 / 255, green: 0x23 / 255, blue: 0x27 / 255, alpha: 1)
                : UIColor(red: 0xE1 / 255, green: 0xE2 / 255, blue: 0xE4 / 255, alpha: 1)
        })
    }

    private var keycapSurface: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x41 / 255, green: 0x4A / 255, blue: 0x5A / 255, alpha: 0.72)
                : UIColor(red: 0xFC / 255, green: 0xFD / 255, blue: 0xFF / 255, alpha: 0.88)
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top toolbar strip matching StandaloneKeyboardPanel.toolbar
            HStack(spacing: 5) {
                Text("中 → \(targetShortName)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: 56, height: 28)

                Text("发送翻译")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .background(Color.indigo, in: RoundedRectangle(cornerRadius: 6))

                Text("接收翻译")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 26)
                    .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 6))

                if showPasteButton {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.indigo)
                        .frame(width: 34, height: 28)
                        .accessibilityLabel("预览粘贴按钮")
                        .accessibilityIdentifier("interface.preview.pasteButton")
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 7)
            .padding(.bottom, 4)

            Divider().opacity(0.45)

            // Candidate bar strip matching StandaloneKeyboardPanel.contextRibbon
            HStack(spacing: 0) {
                HStack(spacing: 14) {
                    ForEach(sampleCandidates, id: \.self) { word in
                        Text(word)
                            .font(.system(size: 14, weight: .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 8)
                Spacer(minLength: 4)

                if showEmojiButton {
                    Image(systemName: "face.smiling.fill")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color(uiColor: .systemOrange))
                        .frame(width: 32, height: 32)
                        .accessibilityLabel("预览表情按钮")
                        .accessibilityIdentifier("interface.preview.emojiButton")
                        .transition(.scale.combined(with: .opacity))
                }

                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 32)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 4)
            .frame(height: 34)

            // Subtle miniature first keycap row for spatial context
            HStack(spacing: 4) {
                ForEach(decorativeKeys, id: \.self) { letter in
                    Text(letter)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 22)
                        .background(keycapSurface, in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 3)
            .padding(.bottom, 7)
            .accessibilityHidden(true)
        }
        .background(keyboardSurface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color(uiColor: .separator).opacity(0.45), lineWidth: 0.5)
        )
        .animation(.easeInOut(duration: 0.2), value: showPasteButton)
        .animation(.easeInOut(duration: 0.2), value: showEmojiButton)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("键盘顶栏与候选栏预览")
        .accessibilityIdentifier("interface.preview")
    }
}

// MARK: - Tab 2: 键盘设置

struct KeyboardSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var personalizationEnabled = true
    @State private var personalizationAvailable = false
    @State private var confirmingLearningClear = false
    @State private var confirmingPhraseCacheClear = false
    @State private var lexiconNotice: String?

    private var languageOptions: [TranslationLanguage] {
        var result = TranslationLanguage.targetLanguages + TranslationLanguage.otherLanguages
        if model.settings.target != .automatic && !result.contains(model.settings.target) {
            result.append(model.settings.target)
        }
        return result
    }

    private func chooseTarget(_ language: TranslationLanguage) {
        do { try model.settings.chooseTarget(language) }
        catch { model.error = error.localizedDescription }
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: model.isKeyboardExtensionEnabled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(model.isKeyboardExtensionEnabled ? .green : .orange)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.isKeyboardExtensionEnabled ? "已添加到系统键盘" : "尚未启用系统键盘")
                                .font(.subheadline.weight(.semibold))
                            Text(model.isKeyboardExtensionEnabled
                                 ? "请确认已开启「允许完全访问」，以同步设置和发起翻译。"
                                 : "请在系统设置中添加「AI翻译键盘」并开启「允许完全访问」。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("keyboard.status")

                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    } label: {
                        Label("前往系统设置开启键盘", systemImage: "gear")
                    }
                    .accessibilityIdentifier("keyboard.openSystemSettings")
                } header: {
                    Text("系统键盘启用")
                } footer: {
                    Text("设置路径：设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → AI翻译键盘 → 打开「允许完全访问」。原有系统键盘保持不变，轻点地球键即可切换。")
                }

                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.settings.inputLayout.title)
                                .font(.body)
                            Text(model.settings.inputLayout.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Label("当前默认", systemImage: "checkmark")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.indigo)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("keyboard.inputLayout")

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("九宫格（T9）")
                                .foregroundStyle(.secondary)
                            Text("已预留多布局扩展结构，方便后续版本接入")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Text("即将支持")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("keyboard.inputLayout.t9Placeholder")
                } header: {
                    Text("输入布局")
                }

                Section {
                    LabeledContent("源语言", value: TranslationLanguage.chinese.name)
                        .accessibilityIdentifier("settings.sourceLanguage")
                    Picker("目标语言", selection: Binding(get: { model.settings.target }, set: { chooseTarget($0) })) {
                        ForEach(languageOptions) { Text($0.name).tag($0) }
                    }
                    .accessibilityIdentifier("settings.targetLanguage")
                    Picker("发送语气", selection: $model.settings.tone) {
                        ForEach(TranslationTone.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("settings.tone")
                } header: {
                    Text("发送翻译语言")
                } footer: {
                    Text("发送翻译源语言固定为中文；在键盘顶栏可随时快速切换目标语言。")
                }

                Section {
                    LabeledContent("原文语言", value: TranslationLanguage.automatic.name)
                        .accessibilityIdentifier("settings.receiveSourceLanguage")
                    LabeledContent("译文语言", value: TranslationLanguage.chinese.name)
                        .accessibilityIdentifier("settings.receiveTargetLanguage")
                    Picker("译文语气", selection: $model.settings.receiveTone) {
                        ForEach(TranslationTone.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("settings.receiveTone")
                } header: {
                    Text("接收翻译偏好")
                } footer: {
                    Text("接收翻译自动识别对方语言并译为简体中文，仅在主动点击粘贴时读取剪贴板。")
                }

                Section {
                    Toggle("个性化候选排序", isOn: Binding(get: { personalizationEnabled }, set: { enabled in
                        do {
                            try PinyinSelectionCounts.shared().setEnabled(enabled)
                            personalizationEnabled = enabled
                        } catch { model.error = "无法保存候选排序设置。" }
                    }))
                    .accessibilityIdentifier("settings.pinyinPersonalization")
                    .disabled(!personalizationAvailable)

                    Button("清除个人词库学习记录", role: .destructive) {
                        confirmingLearningClear = true
                    }
                    .disabled(!personalizationAvailable)
                    .accessibilityIdentifier("settings.clearPinyinLearning")

                    LabeledContent("短语翻译缓存", value: "\(model.phraseCacheEntryCount) 条")
                        .accessibilityIdentifier("keyboard.phraseCacheCount")

                    Button("清除短语翻译缓存", role: .destructive) {
                        confirmingPhraseCacheClear = true
                    }
                    .accessibilityIdentifier("keyboard.clearPhraseCache")

                    if let notice = lexiconNotice ?? model.phraseCacheNotice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("个人词库与短语缓存")
                } footer: {
                    Text("词频学习记录与短语翻译缓存仅保存在本机。清理后不会影响已保存的语言设置或 API Key。")
                }

                Section {
                    NavigationLink {
                        DiagnosticsHubView()
                    } label: {
                        Label("脱敏诊断日志", systemImage: "doc.text.magnifyingglass")
                    }
                    .accessibilityIdentifier("keyboard.diagnostics")
                } header: {
                    Text("诊断与排障")
                } footer: {
                    Text("诊断日志仅记录脱敏后的耗时、网络阶段与状态码，不包含聊天原文或 API Key。")
                }
            }
            .navigationTitle("键盘设置")
            .onAppear { reloadLocalState() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { reloadLocalState() }
            }
            .confirmationDialog("清除个人词库学习记录？", isPresented: $confirmingLearningClear, titleVisibility: .visible) {
                Button("清除学习记录", role: .destructive) {
                    do {
                        try PinyinSelectionCounts.shared().clear()
                        lexiconNotice = "个人词库学习记录已清除。"
                    } catch {
                        model.error = "无法清除候选学习记录。"
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("候选词将恢复基础词库排序。语言偏好与 API Key 会保留。")
            }
            .confirmationDialog("清除短语翻译缓存？", isPresented: $confirmingPhraseCacheClear, titleVisibility: .visible) {
                Button("清除短语缓存", role: .destructive) {
                    lexiconNotice = nil
                    model.clearPhraseCache()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("清除后，常用短语下次翻译将重新请求当前所选翻译引擎。")
            }
        }
    }

    private func reloadLocalState() {
        model.refreshKeyboardExtensionStatus()
        model.refreshPhraseCacheCount()
        let snapshot = try? PinyinSelectionCounts.shared().load()
        personalizationAvailable = snapshot?.version == 1
        personalizationEnabled = snapshot?.enabled ?? true
    }
}

// MARK: - Tab 3: AI 设置

struct AISettingsView: View {
    private static let aiStudioURL = URL(string: "https://aistudio.google.com/")!
    private static let privacyPolicyURL = URL(string: "https://sanj-studio.github.io/AI-Translate-Keyboard-iOS/privacy.html")!
    private static let supportURL = URL(string: "https://sanj-studio.github.io/AI-Translate-Keyboard-iOS/support.html")!

    @Environment(AppModel.self) private var model
    @State private var showingGeminiGuide = false
    @State private var geminiKey = ""
    @State private var confirmingGeminiKeyDeletion = false
    @State private var openAIKey = ""
    @State private var confirmingOpenAIKeyDeletion = false

    private var appVersionText: String {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.1"
        let buildVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "123"
        return "译键 v\(shortVersion) (Build \(buildVersion))"
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showingGeminiGuide.toggle()
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "key.fill")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.indigo)
                                .frame(width: 28, height: 28)
                                .background(Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("1 分钟免费领 Google Gemini Key")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("免绑卡免费额度 · 复制 AIza... 粘贴即可")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: showingGeminiGuide ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ai.geminiGuide")

                    if showingGeminiGuide {
                        VStack(alignment: .leading, spacing: 12) {
                            guideStep(number: "1", text: "打开 Google AI Studio 并使用 Google 账号登录（提供免费额度，无需绑定信用卡）。")
                            guideStep(number: "2", text: "在左侧或页面中点击「Get API key」→「Create API key」生成新密钥。")
                            guideStep(number: "3", text: "复制以 AIza... 开头的 API Key，回到下方切换为 Gemini AI 并粘贴保存即可。")

                            Link(destination: Self.aiStudioURL) {
                                HStack {
                                    Spacer()
                                    Label("直达 Google AI Studio 获取 Key", systemImage: "arrow.up.right.square")
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                }
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("ai.geminiGuide.openStudio")
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section {
                    Picker("翻译引擎", selection: $model.settings.selectedProvider) {
                        Text("Apple 本地翻译").tag(AIProviderID.appleLocal)
                        Text("Gemini AI").tag(AIProviderID.gemini)
                        Text("OpenAI").tag(AIProviderID.openAI)
                    }
                    .accessibilityIdentifier("settings.aiProvider")
                    .onChange(of: model.settings.selectedProvider) { _, _ in
                        geminiKey = ""
                        openAIKey = ""
                    }

                    if model.settings.selectedProvider == .appleLocal {
                        NavigationLink("本地语言管理") {
                            if #available(iOS 18.0, *) {
                                AppleTranslationLanguagesView()
                            } else {
                                Text("本地语言管理需要 iOS 18 或更新版本。")
                                    .navigationTitle("本地语言管理")
                            }
                        }
                        .accessibilityIdentifier("settings.localLanguages")
                    }
                } header: {
                    Text("翻译引擎")
                } footer: {
                    switch model.settings.selectedProvider {
                    case .appleLocal:
                        Text("默认使用 Apple 设备端本地翻译，无需配置 API Key 即可使用，原文不离开本机。")
                    case .gemini:
                        Text("使用你自己的 Google Gemini API Key，聊天口语更自然；未配置 Key 时会自动回退到 Apple 本地翻译。")
                    case .openAI:
                        Text("使用你自己的 OpenAI API Key，支持官方文本模型；未配置 Key 时会自动回退到 Apple 本地翻译。")
                    default:
                        Text("可随时切换翻译引擎，设置会实时同步到键盘。")
                    }
                }

                if model.settings.selectedProvider == .gemini {
                    Section("Gemini AI 配置") {
                        LabeledContent("API Key", value: model.geminiKeyConfigured ? "已保存" : "未配置")
                            .accessibilityIdentifier("settings.geminiStatus")
                        SecureField("粘贴 AIza... 开头的 Gemini API Key", text: $geminiKey)
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .privacySensitive()
                            .accessibilityIdentifier("settings.geminiKey")
                        Button("保存 API Key") {
                            let key = geminiKey
                            geminiKey = ""
                            model.saveGeminiKey(key)
                        }
                        .disabled(geminiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("settings.saveGeminiKey")
                        if let error = model.geminiKeyError {
                            Text(error).font(.footnote).foregroundStyle(.red)
                        }
                        cloudModelRows(.gemini, configured: model.geminiKeyConfigured)
                        if model.geminiKeyConfigured {
                            Button("删除本机 Gemini Key", role: .destructive) {
                                confirmingGeminiKeyDeletion = true
                            }
                            .accessibilityIdentifier("settings.deleteGeminiKey")
                        }
                    }
                }

                if model.settings.selectedProvider == .openAI {
                    Section("OpenAI 配置") {
                        LabeledContent("API Key", value: model.openAIKeyConfigured ? "已保存" : "未配置")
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
                            model.saveOpenAIKey(key)
                        }
                        .disabled(model.openAIBusy || openAIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("settings.saveOpenAIKey")
                        cloudModelRows(.openAI, configured: model.openAIKeyConfigured)
                        if model.openAIKeyConfigured {
                            Button("删除本机 OpenAI API Key", role: .destructive) {
                                confirmingOpenAIKeyDeletion = true
                            }
                            .disabled(model.openAIBusy)
                            .accessibilityIdentifier("settings.deleteOpenAIKey")
                        }
                    }
                }

                Section {
                    Button {
                        Task { await model.testSelectedEngineConnection() }
                    } label: {
                        HStack(spacing: 8) {
                            Label(model.isTestingConnection ? "正在测试连接…" : "测试连接", systemImage: "bolt.horizontal.circle")
                            Spacer()
                            if model.isTestingConnection {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(!model.canTestSelectedEngineConnection)
                    .accessibilityIdentifier("ai.testConnection")

                    connectionStatusView
                } header: {
                    Text("连接验证")
                } footer: {
                    if model.settings.selectedProvider == .appleLocal {
                        Text("验证当前目标语言（中文 → \(model.settings.target.name)）的设备端离线语言包是否已就绪。")
                    } else if model.selectedCloudProviderMissingKey {
                        Text("请先在上方粘贴并保存 \(model.settings.selectedProvider.displayName) API Key，再点击「测试连接」。")
                    } else {
                        Text("测试连接会发送一条极短示例文本验证当前引擎与 Key 是否可用，仅消耗极少量服务商额度。")
                    }
                }

                Section {
                    Text("开发者不设任何服务端存储，不会收集或留存你的输入内容与译文。所有 API Key 仅加密保存在本机系统钥匙串（Keychain）中，键盘与主 App 通过系统受保护容器共享。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("ai.privacySection")
                    Link(destination: Self.privacyPolicyURL) {
                        Label("隐私政策", systemImage: "hand.raised")
                    }
                    .accessibilityIdentifier("ai.privacyPolicy")
                    Link(destination: Self.supportURL) {
                        Label("技术支持", systemImage: "questionmark.circle")
                    }
                    .accessibilityIdentifier("ai.supportLink")
                } header: {
                    Text("隐私与数据")
                } footer: {
                    Text(appVersionText)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 8)
                }
            }
            .navigationTitle("AI 设置")
            .confirmationDialog("删除 OpenAI API Key？", isPresented: $confirmingOpenAIKeyDeletion, titleVisibility: .visible) {
                Button("删除本机 OpenAI Key", role: .destructive) {
                    openAIKey = ""
                    model.deleteOpenAIKey()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只删除本机钥匙串中的 API Key；不会替你撤销 OpenAI 控制台中的密钥。")
            }
            .confirmationDialog("删除本机 Gemini Key？", isPresented: $confirmingGeminiKeyDeletion, titleVisibility: .visible) {
                Button("删除本机 Gemini Key", role: .destructive) {
                    geminiKey = ""
                    model.deleteGeminiKey()
                }
                Button("取消", role: .cancel) {}
            }
            .onDisappear {
                openAIKey = ""
                geminiKey = ""
            }
        }
    }

    @ViewBuilder
    private var connectionStatusView: some View {
        switch model.activeConnectionTestState {
        case .idle:
            EmptyView()
        case .testing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在检测 \(model.settings.selectedProvider.displayName) 可用性…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("ai.connectionStatus")
        case .succeeded(let message):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.primary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("ai.connectionStatus")
        case .failed(let message):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("ai.connectionStatus")
        }
    }

    private func guideStep(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Color.indigo, in: Circle())
            Text(text)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func cloudModelRows(_ provider: AIProviderID, configured: Bool) -> some View {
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
        if model.refreshingCloudModels.contains(provider) {
            ProgressView()
        } else if let error = model.cloudModelErrors[provider] {
            Text(error).font(.footnote).foregroundStyle(.red)
        } else if model.cloudModels[provider]?.isEmpty == true {
            Text("当前 Key 的目录中没有兼容的文字模型。").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

// MARK: - 脱敏诊断日志汇总

private struct DiagnosticsHubView: View {
    @Environment(AppModel.self) private var model
    @State private var showingTimingBreakdown = false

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

    var body: some View {
        Form {
            Section("API 脱敏诊断详情") {
                NavigationLink("Gemini API 诊断详情") {
                    OpenAIDiagnosticDetailsView(provider: .gemini)
                }
                .accessibilityIdentifier("diagnostics.gemini")
                NavigationLink("OpenAI API 诊断详情") {
                    OpenAIDiagnosticDetailsView(provider: .openAI)
                }
                .accessibilityIdentifier("settings.openAIDiagnostics")
            }

            Section("最近翻译耗时") {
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
                        LabeledContent("最近一次尝试", value: "\(record.provider.displayName) · \(timingStatus(record.status))")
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
            }
            .accessibilityIdentifier("settings.translationTiming")
        }
        .navigationTitle("脱敏诊断日志")
        .onAppear { model.refreshTimingRecords() }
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
