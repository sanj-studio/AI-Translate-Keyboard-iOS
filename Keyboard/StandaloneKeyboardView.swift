import SwiftUI
import UIKit
#if KEYBOARD_VISUAL_TEST
@testable import AIChatTranslator

struct KeyboardTestKeyFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static let coordinateSpace = "keyboard-layout-test"

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}
#endif

private extension View {
    @ViewBuilder func captureKeyboardTestFrame(_ id: String) -> some View {
        #if KEYBOARD_VISUAL_TEST
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: KeyboardTestKeyFrames.self,
                    value: [id: proxy.frame(in: .named(KeyboardTestKeyFrames.coordinateSpace))])
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        #else
        self
        #endif
    }
}

/// The system owns the extension's outer height and bottom input-mode control.
/// This view divides only the space the controller actually gives it; the entire
/// keyboard never becomes a scrolling card.
struct StandaloneKeyboardPanel: View {
    @Bindable var model: StandaloneKeyboardCoordinator
    var dismissKeyboard: () -> Void = {}
    @State private var candidatesExpanded = false
    @State private var emojiPanelOpen = false
    @State private var hostToolsOpen = false
    @State private var punctuationWidth: KeyboardPunctuationWidth?
    @State private var presentationGeneration: UUID?
    @State private var presentedCandidates: [PinyinCandidate] = []
    @State private var presentationTotal = 0
    @State private var nextPresentationOffset = 0
    @State private var emojiCategory = "recent"

    private var isHost: Bool { model.state == .hostEditing }
    private var isWaiting: Bool { model.recentMode ? model.recent.working : model.state == .translating }
    private var translationAvailable: Bool { model.recentMode ? model.recent.canTranslate : model.canTranslate }
    private var hasInput: Bool { !model.committedText.isEmpty || !model.compositionText.isEmpty }
    // A host write with incomplete readback is reviewed in the compact candidate
    // strip. It must never replace the key grid merely because UITextDocumentProxy
    // returned a bounded or delayed context after the one already-consumed write.
    private var hasRecovery: Bool { model.draftConflict || model.draft.hasUnverifiedInsertion }
    private var hasHostPendingReview: Bool { model.activeHostPendingInput != nil }

    private var hasBlockingOverlay: Bool {
        model.languagePicker || hasRecovery || model.state == .translationPreview ||
        model.quickReceivePresented
    }
    private var sentTranslationRibbonOffer: StandaloneKeyboardCoordinator.SpokenSendTranslation? {
        guard isHost, !candidatesExpanded, !hostToolsOpen, !emojiPanelOpen,
              !model.hostNeedsRebind, model.compositionText.isEmpty,
              model.inlineSendNotice == nil, model.longSpellingNotice == nil,
              let sent = model.lastSentTranslation, !sent.words.isEmpty else { return nil }
        return sent
    }
    private var candidateDisclosure: KeyboardCandidateDisclosure {
        .init(isExpanded: candidatesExpanded,
              hasCandidates: sentTranslationRibbonOffer == nil && emailRibbonOffer == nil &&
                presentationGeneration == model.candidateGeneration && !presentedCandidates.isEmpty)
    }
    private var emailRibbonOffer: KeyboardEmailDomains.Offer? {
        guard !candidatesExpanded, !hostToolsOpen, model.semanticEmojiOffer == nil,
              model.inlineSendNotice == nil, sentTranslationRibbonOffer == nil else { return nil }
        return model.emailDomainOffer
    }
    private var hasOverlay: Bool { model.sendCandidates.choosing || model.recentMode || hasBlockingOverlay || candidateDisclosure.isExpanded || emojiPanelOpen || hostToolsOpen }
    private var visibleNotice: String? {
        guard !isWaiting else { return nil }
        // Presentation only: hide routine coaching/success copy, preserve every
        // unknown/error message. Coordinator state and original notices are intact.
        let coaching: Set<String> = [
            "直接输入拼音并选择中文候选；翻译前不会改动聊天输入框。",
            "原文保存在键盘内，尚未写入聊天框。", "拼音仅临时组合，选择中文后写入聊天框。",
            "已删除聊天框中的文字。", "光标操作已提交到聊天框。", "仅清空 AI 原文；聊天框未修改。",
            "翻译输入：输入新原文后翻译，聊天框内容不读取。", "直接输入：按键写入当前聊天框，AI 原文仍保留。",
            "当前光标已确认；可选择中文候选。", "已写入聊天框，可继续删除、移动光标或补充文字。",
            "仅清除保留的待写文字，宿主未修改。", "目标语言已切换，中文草稿和拼音保留。",
            "已取消翻译，中文草稿和拼音保留。", "翻译已停止，原草稿保留。",
            "已确认当前光标，请再次核对并插入。", "译文已插入，已进入直接输入；删除和选词将作用于聊天框。",
            "核对完整译文后确认插入；聊天软件不会自动发送。"
        ]
        let compositionGuidance: Set<String> = [
            "请先确认拼音，再切换中英文。", "请先确认拼音，再换行。",
            "请先选中文候选，再输入数字或符号。", "请先选词或删除未确认拼音，再移动光标。"
        ]
        if model.compositionText.isEmpty && compositionGuidance.contains(model.notice) { return nil }
        return coaching.contains(model.notice) || model.notice.isEmpty ? nil : model.notice
    }

    var body: some View {
        GeometryReader { geometry in
            let metrics = Metrics(size: geometry.size)
            let contentWidth = max(0, geometry.size.width - metrics.horizontalPadding * 2)
            VStack(spacing: 0) {
                toolbar(height: metrics.toolbar, width: contentWidth)
                    .frame(width: contentWidth, height: metrics.toolbar)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("翻译工具栏")
                    .accessibilityIdentifier("draft.toolbarRegion")

                if model.quickReceivePresented {
                    quickReceivePanel
                        .frame(width: contentWidth, height: metrics.context + metrics.sectionGap + metrics.keyArea)
                } else {
                    candidateRow(height: metrics.context, width: contentWidth)
                ZStack {
                    // Keep the key tree and its exact frame alive under panels.
                    VStack(spacing: 0) {
                        if model.layout == "letters" {
                            if model.usesT9ChineseLayout { t9KeyGrid(metrics) }
                            else { letterKeys(metrics) }
                        } else {
                            characterGrid(metrics)
                        }
                        bottomKeys(metrics, width: metrics.gridWidth)
                    }
                    .frame(width: metrics.gridWidth, height: metrics.keyArea, alignment: .bottom)
                    .background(KeyboardKeyPalette.keyBed)
                    .opacity(hasOverlay ? 0 : 1)
                    .allowsHitTesting(!hasOverlay && !hasHostPendingReview && !isWaiting)
                    .disabled(hasOverlay || hasHostPendingReview || isWaiting)
                    .accessibilityElement(children: hasOverlay ? .ignore : .contain)
                    .accessibilityHidden(hasOverlay)

                    if hasOverlay {
                        Group {
                            if model.sendCandidates.choosing {
                                ScrollView {
                                    TranslationCandidateChoices(session: model.sendCandidates)
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                }
                            }
                            else if model.languagePicker { languagePanel }
                            else if model.recentMode { recentReplyPanel }
                            else if hasRecovery { recoveryPanel }
                            else if model.state == .translationPreview { previewPanel }
                            else if emojiPanelOpen { emojiPanel }
                            else if hostToolsOpen { hostToolsPanel }
                            else { expandedCandidatesPanel }
                        }
                        .frame(width: contentWidth, height: metrics.keyArea)
                        .background(KeyboardKeyPalette.background)
                        .contentShape(Rectangle())
                        .clipped()
                    }
                }
                .frame(width: metrics.gridWidth, height: metrics.keyArea)
                .contentShape(Rectangle())
                .accessibilityElement(children: .contain)
                .accessibilityLabel("键盘按键区域")
                .accessibilityIdentifier("draft.keyGrid")
                .padding(.top, metrics.sectionGap)
                }
            }
            .padding(.horizontal, metrics.horizontalPadding)
            .padding(.vertical, metrics.verticalPadding)
            .frame(width: geometry.size.width, height: metrics.panelHeight, alignment: .top)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .background(KeyboardKeyPalette.background)
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
            .accessibilityLabel("AI翻译键盘")
            .accessibilityIdentifier("draft.keyboardRoot")
        }
        .onAppear { reloadCandidatePresentation() }
        .onChange(of: model.candidateGeneration) { _, _ in reloadCandidatePresentation() }
        .onChange(of: hasBlockingOverlay) { _, blocked in
            if blocked { candidatesExpanded = false; emojiPanelOpen = false; hostToolsOpen = false }
        }
        .onChange(of: isWaiting) { _, waiting in
            if waiting { candidatesExpanded = false; emojiPanelOpen = false; hostToolsOpen = false }
        }
        .onChange(of: model.lifecycle.mode) { _, _ in
            candidatesExpanded = false; emojiPanelOpen = false; hostToolsOpen = false
        }
        .onChange(of: model.settings.showEmojiButton) { _, visible in
            if !visible { emojiPanelOpen = false }
        }
        .onDisappear {
            candidatesExpanded = false; emojiPanelOpen = false; hostToolsOpen = false
            model.stopSpeaking()
        }
        .task(id: model.recentMode) {
            guard model.recentMode else { return }
            while !Task.isCancelled {
                model.recent.reload()
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }

    private func candidateRow(height: CGFloat, width: CGFloat) -> some View {
        ZStack {
            if model.recentMode { recentReplyRibbon(height: height) }
            else if isWaiting || model.sendCandidates.offerVisible || model.sendCandidates.choosing {
                waitingBar(height: height)
            }
            else if let pending = model.activeHostPendingInput {
                hostPendingReviewRibbon(pending, height: height)
            } else {
                contextRibbon(height: height)
                    .allowsHitTesting(!hasBlockingOverlay)
                    .disabled(hasBlockingOverlay)
                    .accessibilityHidden(hasBlockingOverlay)
            }
        }
        .frame(width: width, height: height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("中文候选词区域")
        .accessibilityIdentifier("draft.candidateRegion")
        .captureKeyboardTestFrame("draft.candidateRegion")
    }

    /// A write whose single proxy call could not be confirmed stays recoverable,
    /// but its review must not hide the keyboard or render a pasted essay here.
    /// The buttons require an explicit choice and never replay an invoked write.
    private func hostPendingReviewRibbon(_ pending: SavedHostInput, height: CGFloat) -> some View {
        let buttonHeight = max(26, height - 6)
        return HStack(spacing: 6) {
            Text(pending.invoked ? "写入结果需核对" : "待写文字未写入")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            if pending.invoked {
                hostPendingActionButton("已写入", prominent: true, height: buttonHeight, hitHeight: height) {
                    model.acknowledgeHostInput(wasInserted: true, token: pending.token)
                }
                .accessibilityIdentifier("draft.hostAckInserted")
                hostPendingActionButton("保留", prominent: false, height: buttonHeight, hitHeight: height) {
                    model.acknowledgeHostInput(wasInserted: false, token: pending.token)
                }
                .accessibilityIdentifier("draft.hostAckKeep")
            } else {
                hostPendingActionButton("写入", prominent: true, height: buttonHeight, hitHeight: height) {
                    model.retryHostInput(token: pending.token)
                }
                .accessibilityIdentifier("draft.hostRetry")
                hostPendingActionButton("清除", prominent: false, height: buttonHeight, hitHeight: height) {
                    model.discardHostInput(token: pending.token)
                }
                .accessibilityIdentifier("draft.hostDiscard")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .frame(height: height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("宿主写入核对")
        .accessibilityIdentifier("draft.hostPendingReview")
    }

    private func hostPendingActionButton(_ title: String, prominent: Bool, height: CGFloat,
                                         hitHeight: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, 10)
                .frame(minWidth: 44)
                .frame(height: height)
                .background(
                    prominent ? Color.accentColor : Color(uiColor: .secondarySystemFill),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .frame(height: hitHeight)
                .contentShape(Rectangle())
        }
    }

    private func toolbar(height: CGFloat, width: CGFloat) -> some View {
        let receiving = model.quickReceivePresented || model.recentMode
        let canOpenReceive = !isWaiting && !model.inlineWorking && !hasRecovery &&
            model.state != .translationPreview
        let canToolbarPaste = canOpenReceive && !hasHostPendingReview && !hasBlockingOverlay
        return HStack(spacing: 4) {
            if !receiving {
                sendLanguageButton(height: height)
            }
            Button {
                if model.quickReceivePresented { model.selectSendToolbar(); return }
                if model.recentMode { model.leaveRecentReplies(); model.enterHostEditing(); return }
                if model.inlineWorking { model.cancelInline(); return }
                emojiPanelOpen = false
                model.translate()
            } label: {
                tabTitle("发送翻译", selected: !receiving, height: height, working: model.inlineWorking)
            }
            .accessibilityIdentifier("draft.translate")
            .accessibilityLabel(model.inlineWorking ? "正在翻译，点按取消" : "发送翻译")
            .accessibilityAddTraits(!receiving ? .isSelected : [])
            .disabled(!receiving && !model.inlineWorking &&
                      (!translationAvailable || model.languagePicker || hostToolsOpen || candidateDisclosure.isExpanded))
            .captureKeyboardTestFrame("draft.translate")

            Button(action: selectReceiveToolbar) {
                tabTitle("接收翻译", selected: receiving, height: height)
            }
            .accessibilityIdentifier("quickReceive.open")
            .accessibilityAddTraits(receiving ? .isSelected : [])
            .disabled(!receiving && !canOpenReceive)
            .captureKeyboardTestFrame("quickReceive.open")

            if !receiving, model.settings.showToolbarPasteButton {
                Button { model.pasteText() } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 44, height: height).contentShape(Rectangle())
                }
                .accessibilityIdentifier("draft.paste")
                .accessibilityLabel("粘贴")
                .accessibilityHint("将剪贴板文字粘贴到当前输入位置")
                .disabled(!canToolbarPaste)
                .captureKeyboardTestFrame("draft.paste")
            }
        }
        .buttonStyle(.plain)
        .frame(width: width, height: height)
    }

    private func selectReceiveToolbar() {
        guard !model.quickReceivePresented, !model.recentMode else { return }
        candidatesExpanded = false; emojiPanelOpen = false; hostToolsOpen = false
        if model.state != .hostEditing { model.enterHostEditing() }
        model.openQuickReceive()
    }

    private func tabTitle(_ title: String, selected: Bool, height: CGFloat, working: Bool = false) -> some View {
        HStack(spacing: 4) {
            if working { ProgressView().controlSize(.mini).tint(.white) }
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height - 4)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(selected ? Color.accentColor : Color(uiColor: .tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: 7))
        .frame(height: height).contentShape(Rectangle())
    }

    private func sendLanguageButton(height: CGFloat) -> some View {
        HStack(spacing: 3) {
            if model.temporaryHostDocumentID != nil {
                Button("返回") { model.beginAIComposition() }
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 34, height: height)
                    .accessibilityIdentifier("draft.finishHostEdit")
            }

            Button {
                candidatesExpanded = false; emojiPanelOpen = false; hostToolsOpen = false
                model.clearSentTranslationForSpeech()
                model.languagePicker.toggle()
            } label: {
                Text("\(shortLanguageName(model.sourceLanguage)) → \(shortLanguageName(model.settings.target))")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 68, height: height).contentShape(Rectangle())
            }
            .accessibilityIdentifier("draft.direction")
            .accessibilityLabel("\(model.sourceLanguage.name)译至\(model.settings.target.name)，语言设置")
        }
        .disabled(isWaiting || model.inlineWorking || hasRecovery || model.state == .translationPreview)
    }

    private func emojiButton(height: CGFloat) -> some View {
        Button {
            candidatesExpanded = false; hostToolsOpen = false
            model.clearSentTranslationForSpeech()
            model.clearTransientNotice()
            if !emojiPanelOpen { emojiCategory = model.recentEmoji.isEmpty ? "faces" : "recent" }
            emojiPanelOpen.toggle()
        } label: {
            Image(systemName: "face.smiling.fill")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(Color(uiColor: .systemOrange))
                .frame(width: 44, height: height).contentShape(Rectangle())
        }
        .accessibilityIdentifier("draft.emojiToolbar")
        .accessibilityLabel(emojiPanelOpen ? "关闭表情符号" : "表情符号")
        .disabled(isWaiting || hasBlockingOverlay || model.inlineWorking)
        .captureKeyboardTestFrame("draft.emojiToolbar")
    }

    private func shortLanguageName(_ language: TranslationLanguage) -> String {
        if language == .automatic { return "自动" }
        if language == .chinese { return "中文" }
        return String(language.name.prefix(2))
    }

    private var quickReceivePanel: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text("自动 → 中文")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .accessibilityIdentifier("quickReceive.direction")
                if model.usesInlineHostFixture {
                    Text("离线模拟").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if model.quickReceive.showsGeminiRefine || model.quickReceive.refining {
                    Button {
                        model.quickReceive.refineWithGemini()
                    } label: {
                        HStack(spacing: 4) {
                            if model.quickReceive.refining {
                                ProgressView().controlSize(.mini)
                            }
                            Text(model.quickReceive.refining ? "精译中" : "精译")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(model.quickReceive.canRefineWithGemini && !model.quickReceive.refining ? Color.accentColor : Color.secondary)
                    .disabled(!model.quickReceive.canRefineWithGemini || model.quickReceive.refining)
                    .accessibilityIdentifier("quickReceive.refine")
                    .captureKeyboardTestFrame("quickReceive.refine")
                }
                UserInitiatedPasteControl(model: model.quickReceive, receivePanel: true,
                                          onDelivery: model.receiveFromToolbar)
                    .disabled(!model.quickReceive.active)
            }.frame(minHeight: 44).padding(.horizontal, 8)
            recentReplyContent(model.quickReceive, automaticAfterPaste: true)
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quickReceive.panel")
    }

    private func compositionSlot(height: CGFloat, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.recentMode {
                Text(model.recent.working ? "翻译中…" : "").font(.system(size: 13))
                    .foregroundStyle(.secondary).frame(maxHeight: .infinity)
            } else {
                KeyboardDraftViewport(display: isHost
                    ? .init(composition: model.displayCompositionText)
                    : .init(draft: model.draft, compositionOverride: model.isT9Composing ? model.displayCompositionText : nil),
                    identifier: !model.compositionText.isEmpty ? "draft.composition" : (model.committedText.isEmpty ? "draft.emptySource" : "draft.source"),
                    editable: !isHost && model.state == .aiComposing && model.compositionText.isEmpty,
                    compositionColor: UIColor(KeyboardKeyPalette.composition),
                    selectCursor: { model.moveDraftCursor(toUTF16: $0) })
                    .frame(maxHeight: .infinity)
            }
            if !model.recentMode, let warning = visibleNotice {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(warning).font(.system(size: 10)).lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityIdentifier("draft.notice")
                }.frame(height: 12)
            }
        }
        .frame(width: width, height: height)
        .clipped().contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("输入内容")
        .accessibilityIdentifier("draft.compositionSlot")
    }

    /// Read-only replacement inside the existing candidate region. The region's
    /// frame and the toolbar/key grid below it remain identical in every mode.
    private func recentReplyRibbon(height: CGFloat) -> some View {
        HStack(spacing: 8) {
            if model.recent.working || model.recent.pasting { ProgressView().controlSize(.small) }
            Text(model.recent.pasting ? "正在粘贴…" : (model.recent.sourceText.isEmpty ? "粘贴消息" : "已粘贴的消息"))
                .font(.system(size: 14, weight: .medium)).lineLimit(1)
            Spacer(minLength: 0)
            Text("仅在键盘内显示").font(.system(size: 11)).foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 5).frame(height: height)
        .accessibilityIdentifier("recent.ribbon")
    }

    private var recentReplyPanel: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                NativePasteControlRow(model: model.recent, contentAlignment: .leading)
                .overlay(alignment: .trailing) {
                    HStack(spacing: 8) {
                        if model.recent.pasting {
                            Button("取消粘贴") { model.recent.cancelCurrentPaste() }
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityIdentifier("recent.cancelPaste")
                        } else if model.recent.working {
                            Button("取消") { model.recent.cancelForUser() }
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityIdentifier("recent.cancel")
                        } else if !model.recent.translatedText.isEmpty, model.recent.canRetranslate {
                            Button("重新翻译") { model.recent.retranslate() }
                                .frame(minWidth: 64, minHeight: 44)
                                .accessibilityIdentifier("recent.retranslate")
                        }
                    }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.accentColor)
                    .buttonStyle(.plain).frame(minHeight: 44).padding(.horizontal, 8)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("recent.operationRow")

            recentReplyContent(model.recent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("粘贴翻译，只读原文与译文")
        .accessibilityIdentifier("recent.panel")
    }

    private var activeReceiveSourceWordID: Int? {
        if case .receiveSourceWord(let id) = model.speech.activeHighlight { return id }
        return nil
    }

    private var activeReceiveTranslationWordID: Int? {
        if case .receiveTranslationWord(let id) = model.speech.activeHighlight { return id }
        return nil
    }

    private func recentReplyContent(_ receive: RecentReplyCoordinator, automaticAfterPaste: Bool = false) -> some View {
        let sourceLanguage = receive.sourceText.isEmpty ? nil :
            KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: nil, text: receive.sourceText)
        let targetLanguage = receive.translatedText.isEmpty ? nil :
            KeyboardSpeechTokenizer.resolveSpeechLanguageCode(languageCode: receive.direction.target.code,
                                                              text: receive.translatedText)
        let canSpeakTranslation = !receive.translatedText.isEmpty && !receive.working && !receive.candidates.choosing
        return VStack(spacing: 5) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if receive.sourceText.isEmpty {
                        HStack(spacing: 10) {
                            if !automaticAfterPaste { Image(systemName: "doc.on.clipboard").font(.system(size: 20)) }
                            Text("复制消息后点粘贴")
                                .font(.system(size: 14))
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                        .background(Color(uiColor: .secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityIdentifier("recent.empty")
                    } else {
                        recentReplyCard(
                            title: "原文 · \(receive.sourceLanguageName)",
                            translated: false,
                            speakAction: {
                                model.speakReceiveSentence(receive.sourceText,
                                                           languageCode: sourceLanguage,
                                                           isTranslation: false)
                            },
                            isSpeaking: model.speech.activeHighlight == .receiveSourceSentence,
                            speakButtonID: "recent.originalSpeak",
                            speakButtonLabel: "朗读原文整句"
                        ) {
                            TappableWordFlowText(
                                text: receive.sourceText,
                                languageCode: sourceLanguage,
                                fontSize: 16,
                                activeWordID: activeReceiveSourceWordID,
                                accessibilityIdentifier: "recent.original",
                                wordIdentifierPrefix: "recent.originalWord"
                            ) { word, segmentID in
                                model.speakReceiveWord(word, segmentID: segmentID,
                                                       contextLanguageCode: sourceLanguage,
                                                       isTranslation: false)
                            }
                        }
                        .accessibilityIdentifier("recent.originalCard")

                        recentReplyCard(
                            title: "译文 · \(receive.targetLanguageName)",
                            translated: true,
                            speakAction: canSpeakTranslation ? {
                                model.speakReceiveSentence(receive.translatedText,
                                                           languageCode: targetLanguage,
                                                           isTranslation: true)
                            } : nil,
                            isSpeaking: model.speech.activeHighlight == .receiveTranslationSentence,
                            speakButtonID: "recent.translationSpeak",
                            speakButtonLabel: "朗读译文整句"
                        ) {
                            if receive.candidates.choosing {
                                TranslationCandidateChoices(session: receive.candidates)
                                Button("取消翻译", role: .cancel) { receive.cancelForUser() }
                            } else if receive.working {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("正在翻译…").font(.system(size: 14)).foregroundStyle(.secondary)
                                }.accessibilityIdentifier("recent.translationWaiting")
                                if receive.candidates.offerVisible {
                                    LocalTranslationOffer(session: receive.candidates)
                                    Button("取消翻译", role: .cancel) { receive.cancelForUser() }
                                }
                            } else if !receive.translatedText.isEmpty {
                                TappableWordFlowText(
                                    text: receive.translatedText,
                                    languageCode: targetLanguage,
                                    fontSize: 17,
                                    activeWordID: activeReceiveTranslationWordID,
                                    accessibilityIdentifier: "recent.translation",
                                    wordIdentifierPrefix: "recent.translationWord"
                                ) { word, segmentID in
                                    model.speakReceiveWord(word, segmentID: segmentID,
                                                           contextLanguageCode: targetLanguage,
                                                           isTranslation: true)
                                }
                                .onAppear { recordPreviewPresentation(receive.requestID) }
                            } else {
                                Text(automaticAfterPaste ? "暂无译文" : "点击翻译查看译文")
                                    .font(.system(size: 14)).foregroundStyle(.secondary)
                                    .accessibilityIdentifier("recent.translationWaiting")
                            }
                        }
                        .accessibilityIdentifier("recent.translationCard")
                    }

                    if let notice = recentReplyNotice(for: receive) {
                        Text(notice).font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("recent.notice")
                    }
                }.padding(.horizontal, 8).padding(.bottom, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("recent.content")

            Text(receive.effectiveEngine.keyboardReceiveFooterText)
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity).padding(.bottom, 2)
                .accessibilityIdentifier("recent.privacyFooter")
        }
    }

    private func recentReplyCard<Content: View>(title: String, translated: Bool,
                                                speakAction: (() -> Void)? = nil,
                                                isSpeaking: Bool = false,
                                                speakButtonID: String? = nil,
                                                speakButtonLabel: String? = nil,
                                                @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(translated ? Color.accentColor : Color.secondary)
                Spacer(minLength: 4)
                if let speakAction {
                    Button(action: speakAction) {
                        Image(systemName: isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isSpeaking ? Color.accentColor : (translated ? Color.accentColor.opacity(0.85) : Color.secondary))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(isSpeaking ? Color.accentColor.opacity(0.14) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(speakButtonID ?? "recent.speak")
                    .accessibilityLabel(speakButtonLabel ?? "朗读整句")
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(translated ? Color.accentColor.opacity(0.10) : Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
    }

    /// Presentation only. Suppress exact routine coaching, never unknown errors,
    /// expired/oversized messages or a restored original needing confirmation.
    private func recentReplyNotice(for receive: RecentReplyCoordinator) -> String? {
        let notice = receive.notice
        if notice == "已恢复上次主动粘贴的原文；如果已复制新消息，请点粘贴消息重新粘贴。尚未读取新内容，聊天框未修改。" {
            return "已恢复上次原文；新消息请点粘贴。"
        }
        let routine: Set<String> = [
            "请先复制一条文字消息，再点“粘贴消息”。按钮不可用时，复制内容可能为空或非文本。",
            "请先复制文字消息，再点“粘贴消息”。粘贴按钮不可用时，剪贴板可能为空或非文本。",
            "暂无消息。请复制文字后点“粘贴消息”。",
            "核对完整原文后点击翻译。内容仅在键盘内临时保留，不写入聊天框。",
            "翻译中；结果仅在键盘内显示。",
            "译文仅在键盘内显示，聊天框未修改。",
            "接收目标已切换为\(model.recent.targetLanguageName)。原文保留，点击翻译后才提交。"
        ]
        return notice.isEmpty || routine.contains(notice) ? nil : notice
    }

    private func contextRibbon(height: CGFloat) -> some View {
        let needsRebind = model.hostNeedsRebind
        let disclosure = candidateDisclosure
        return HStack(spacing: 0) {
            HStack(spacing: 0) {
                if !isHost { compositionSlot(height: height, width: 100) }
                if model.showsHostCompositionInRibbon && !needsRebind {
                    Text(model.displayCompositionText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(KeyboardKeyPalette.composition)
                        .lineLimit(1).truncationMode(.head)
                        .frame(maxWidth: 82, alignment: .leading)
                        .padding(.trailing, 8)
                        .accessibilityIdentifier("draft.composition")
                }
                if needsRebind && !model.foreignHostComposition && !disclosure.isExpanded {
                    Button("确认当前光标") { model.rebindHostComposition() }
                        .accessibilityIdentifier("draft.hostRebind")
                } else if isHost, model.inlineSendNotice == nil, model.semanticEmojiOffer == nil,
                          sentTranslationRibbonOffer == nil, presentedCandidates.isEmpty, let warning = visibleNotice {
                    Text(warning).font(.system(size: 11)).lineLimit(1)
                        .accessibilityIdentifier("draft.notice")
                }
                if isHost, let warning = model.inlineSendNotice ?? model.longSpellingNotice {
                    Text(warning).font(.system(size: 11)).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("draft.sendNotice")
                    if model.canCopyRetainedTranslation {
                        Button("复制译文") { model.copyRetainedTranslation() }
                            .font(.system(size: 11)).frame(minHeight: 44)
                            .accessibilityIdentifier("draft.copyRetainedTranslation")
                    } else if model.canTranslateVisibleHostText {
                        Button("翻译可见文字") { model.translateVisibleHostText() }
                            .font(.system(size: 11)).frame(minHeight: 44)
                            .accessibilityIdentifier("draft.translateVisibleHostText")
                    }
                } else if let sent = sentTranslationRibbonOffer {
                    sentTranslationRibbon(sent, height: height)
                } else if let offer = emailRibbonOffer {
                    emailDomainRibbon(offer, height: height)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 0) {
                            let generation = presentationGeneration
                            if let offer = model.semanticEmojiOffer {
                                ForEach(offer.values, id: \.self) { emoji in
                                    Button { model.chooseSemanticEmoji(emoji, offerID: offer.id) } label: {
                                        Text(emoji).font(.system(size: 20))
                                            .frame(minWidth: 44).frame(height: height)
                                            .contentShape(Rectangle())
                                    }
                                    .accessibilityLabel(emoji)
                                    .accessibilityIdentifier("draft.semanticEmoji.\(emoji)")
                                }
                            }
                            ForEach(presentedCandidates) { candidate in
                                Button { choosePresentedCandidate(candidate, generation: generation) } label: {
                                    Text(candidate.text).font(.system(size: 18))
                                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                        .padding(.trailing, 12)
                                        .frame(minWidth: 44, alignment: .leading).frame(height: height)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityIdentifier(model.compositionText.isEmpty ? "draft.prediction.\(candidate.index)" : "draft.candidate.\(candidate.index)")
                                .accessibilityLabel(candidate.text)
                                .disabled(needsRebind)
                            }
                            if nextPresentationOffset < presentationTotal {
                                Color.clear.frame(width: 1, height: height)
                                    .accessibilityHidden(true)
                                    .id(nextPresentationOffset)
                                    .onAppear { loadMoreCandidatePresentation(generation: generation) }
                            }
                        }.frame(height: height, alignment: .leading)
                    }
                    .id(presentationGeneration)
                    .frame(maxWidth: .infinity).frame(height: height)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("横向中文候选")
                    .accessibilityIdentifier("draft.candidatesScroll")
                }

                if !isHost { hostDeleteKey(height: height) }
            }
            .allowsHitTesting(!emojiPanelOpen)
            .disabled(emojiPanelOpen)
            .accessibilityHidden(emojiPanelOpen)

            if model.settings.showEmojiButton {
                emojiButton(height: height)
            }

            Button {
                hostToolsOpen = false
                model.clearTransientNotice()
                if presentationGeneration != model.candidateGeneration { reloadCandidatePresentation() }
                switch candidateDisclosure.action {
                case .expand: candidatesExpanded = true
                case .collapse: candidatesExpanded = false
                case .dismissKeyboard:
                    candidatesExpanded = false
                    dismissKeyboard()
                }
            } label: {
                Image(systemName: disclosure.isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: height).contentShape(Rectangle())
            }
            .accessibilityIdentifier("draft.expandCandidates")
            .accessibilityLabel(disclosure.action.accessibilityLabel)
            .allowsHitTesting(!emojiPanelOpen)
            .disabled(isWaiting || emojiPanelOpen)
            .accessibilityHidden(emojiPanelOpen)
            .captureKeyboardTestFrame("draft.expandCandidates")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5)
        .frame(height: height)
    }

    private func sentTranslationRibbon(_ sent: StandaloneKeyboardCoordinator.SpokenSendTranslation,
                                       height: CGFloat) -> some View {
        let chipHeight = max(22, height - 6)
        let sentenceActive = model.speech.activeHighlight == .sendSentence
        return HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(sent.words) { word in
                        let active = model.speech.activeHighlight == .sendWord(word.id)
                        Button {
                            model.speakSentWord(word)
                        } label: {
                            Text(word.text)
                                .font(.system(size: 14, weight: .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(active ? Color.white : KeyboardKeyPalette.foreground)
                                .padding(.horizontal, 9)
                                .frame(height: chipHeight)
                                .background(active ? Color.accentColor : KeyboardKeyPalette.letter,
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(active ? Color.clear : KeyboardKeyPalette.edge, lineWidth: 0.5)
                                }
                                .frame(minWidth: 28, minHeight: height)
                                .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("draft.sentSpeech.word.\(word.id)")
                        .accessibilityLabel("朗读 \(word.text)")
                    }
                }
                .padding(.leading, 2)
                .frame(height: height, alignment: .leading)
            }
            .id(sent.id)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("发送译文词条")
            .accessibilityIdentifier("draft.sentSpeech.words")

            Button {
                model.speakSentSentence()
            } label: {
                Image(systemName: sentenceActive ? "speaker.wave.2.fill" : "speaker.wave.2")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(sentenceActive ? Color.accentColor : Color.secondary)
                    .frame(width: 30, height: chipHeight)
                    .background(sentenceActive ? Color.accentColor.opacity(0.16) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .frame(width: 36, height: height)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("draft.sentSpeech.sentence")
            .accessibilityLabel("朗读整句译文")
        }
        .frame(height: height)
    }

    private func emailDomainRibbon(_ offer: KeyboardEmailDomains.Offer, height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(KeyboardEmailDomains.values, id: \.self) { domain in
                        Button { model.chooseEmailDomain(domain, offerID: offer.id) } label: {
                            Text(domain).font(.system(size: 18))
                                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                .padding(.trailing, 12)
                                .frame(minWidth: 44, alignment: .leading).frame(height: height)
                                .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("draft.emailDomain.\(domain)")
                    }
                }.frame(height: height, alignment: .leading)
            }
            .frame(maxWidth: .infinity).frame(height: height)
            .accessibilityLabel("邮箱域名候选")
            .accessibilityIdentifier("draft.emailDomains")
            .captureKeyboardTestFrame("draft.emailDomains")
            Button { model.dismissEmailDomains(offerID: offer.id) } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: height).contentShape(Rectangle())
            }
            .accessibilityLabel("关闭邮箱联想")
            .accessibilityIdentifier("draft.dismissEmailDomains")
        }
    }

    private func hostDeleteKey(height: CGFloat) -> some View {
        let openOptions = { candidatesExpanded = false; model.clearSentTranslationForSpeech(); model.clearTransientNotice(); hostToolsOpen.toggle() }
        return Image(systemName: "delete.left")
            .font(.system(size: 15, weight: .medium))
            .frame(width: 44, height: height)
            .contentShape(Rectangle())
            .gesture(LongPressGesture(minimumDuration: 0.38).exclusively(before: TapGesture())
                .onEnded { value in
                    switch value {
                    case .first: openOptions()
                    case .second: model.deleteHostCharacter()
                    }
                })
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("删除聊天框光标前一个字符")
            .accessibilityHint("长按显示聊天框编辑和撤回选项")
            .accessibilityIdentifier("draft.hostDelete")
            .accessibilityAction { model.deleteHostCharacter() }
            .accessibilityAction(named: Text("聊天框编辑选项"), openOptions)
    }

    private var hostToolsPanel: some View {
        VStack(spacing: 6) {
            HStack {
                Text("聊天框编辑").font(.headline)
                Spacer()
                Button("关闭") { hostToolsOpen = false }.accessibilityIdentifier("draft.closeHostTools")
            }
            Button("撤回本次插入") {
                model.undoHostInsertion(); hostToolsOpen = false
            }.accessibilityIdentifier("draft.undoHostInsert")
                .disabled(!model.canUndoHostInsertion)
            Button("临时编辑聊天框") {
                model.enterHostEditing(temporarily: true); hostToolsOpen = false
            }.accessibilityIdentifier("draft.startHostEdit")
            Text("翻译草稿保留。光标或聊天文字改变后，不能撤回整段。")
                .font(.footnote).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .buttonStyle(.bordered)
        .padding(10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("draft.hostTools")
    }

    /// Display-only snapshot: paging the presentation never changes the decoder's
    /// page, its candidate generation, the draft or the existing Space behavior.
    private func reloadCandidatePresentation() {
        let generation = model.candidateGeneration
        presentationGeneration = generation
        presentationTotal = model.candidateCount
        presentedCandidates = model.candidatePresentationPage(offset: 0, limit: 24, generation: generation)
        nextPresentationOffset = min(24, presentationTotal)
        if presentedCandidates.isEmpty { candidatesExpanded = false }
    }

    private func loadMoreCandidatePresentation(generation: UUID?) {
        guard let generation, presentationGeneration == generation,
              model.candidateGeneration == generation, nextPresentationOffset < presentationTotal else { return }
        let offset = nextPresentationOffset
        let more = model.candidatePresentationPage(offset: offset, limit: 64, generation: generation)
        nextPresentationOffset = min(offset + 64, presentationTotal)
        presentedCandidates.append(contentsOf: more)
    }

    private func choosePresentedCandidate(_ candidate: PinyinCandidate, generation: UUID?) {
        guard let generation, generation == model.candidateGeneration else {
            reloadCandidatePresentation(); return
        }
        model.choose(candidate.index, generation: generation)
        candidatesExpanded = false
    }

    private var expandedCandidatesPanel: some View {
        let needsRebind = model.hostNeedsRebind
        let generation = presentationGeneration
        return VStack(spacing: 4) {
            HStack(spacing: 10) {
                Text("全部候选").font(.system(size: 12, weight: .medium))
                Spacer(minLength: 0)
                if !model.fixedText.isEmpty {
                    Button { model.undoCandidate() } label: {
                        Text("改选").frame(height: 34).contentShape(Rectangle())
                    }.accessibilityIdentifier("draft.undoCandidate")
                }
                if !needsRebind, let last = model.compositionText.utf8.last,
                   (97...122).contains(last) || (model.isT9Composing && (50...57).contains(last)) {
                    Button {
                        if model.isT9Composing { model.typeT9Separator() }
                        else { model.type("'") }
                        candidatesExpanded = false
                    } label: {
                        Text("分音 ’").frame(minWidth: 44, minHeight: 34).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("draft.pinyinSeparator")
                    .accessibilityLabel("插入拼音音节分隔符")
                }
                if isHost {
                    if needsRebind && !model.foreignHostComposition {
                        Button("确认当前光标") { model.rebindHostComposition() }
                            .accessibilityIdentifier("draft.hostRebind")
                    } else if model.compositionText.isEmpty {
                        cursorKey("chevron.left", id: "draft.cursorLeft", offset: -1, height: 34)
                        cursorKey("chevron.right", id: "draft.cursorRight", offset: 1, height: 34)
                    }
                } else if hasInput {
                    Button { model.clearDraft(); candidatesExpanded = false } label: {
                        Text("清空草稿").frame(height: 34).contentShape(Rectangle())
                    }.accessibilityIdentifier("draft.clear")
                        .accessibilityLabel("清空AI草稿，不修改聊天输入框")
                }
            }.font(.system(size: 13)).frame(height: 34)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if !model.fixedText.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(model.fixedText).font(.system(size: 13)).lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .accessibilityIdentifier("draft.fixedChoice")
                        }.frame(height: 24)
                    }
                    if !model.committedText.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(model.committedText).font(.system(size: 13)).lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .accessibilityIdentifier("draft.expandedSource")
                        }.frame(height: 24)
                    }
                    if let warning = visibleNotice {
                        Text(warning).font(.system(size: 12))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("draft.candidateNotice")
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 4, alignment: .leading)], alignment: .leading, spacing: 4) {
                        ForEach(presentedCandidates) { candidate in
                            Button { choosePresentedCandidate(candidate, generation: generation) } label: {
                                Text(candidate.text).font(.system(size: 18))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .padding(.horizontal, 6).contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("draft.expandedCandidate.\(candidate.index)")
                            .accessibilityLabel(candidate.text)
                            .disabled(needsRebind)
                        }
                        if nextPresentationOffset < presentationTotal {
                            Color.clear.frame(height: 1).accessibilityHidden(true)
                                .id("more-\(generation?.uuidString ?? "none")-\(nextPresentationOffset)")
                                .onAppear { loadMoreCandidatePresentation(generation: generation) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("draft.expandedCandidatesScroll")
            .accessibilityValue("\(presentationTotal) 个候选")
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("展开候选词")
        .accessibilityIdentifier("draft.candidatesOverlay")
    }

    private func waitingBar(height: CGFloat) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            if model.sendCandidates.offerVisible {
                LocalTranslationOffer(session: model.sendCandidates).font(.system(size: 13))
            } else {
                Text(model.sendCandidates.choosing ? "选择译文" : "翻译中…").font(.system(size: 13))
            }
            Spacer(minLength: 4)
            if model.working || model.inlineWorking {
                Button("取消请求") {
                    if model.inlineWorking { model.cancelInline() } else { model.cancel() }
                }
                    .font(.system(size: 13)).accessibilityIdentifier("draft.cancel")
            }
        }.frame(height: height)
    }

    private func cursorKey(_ image: String, id: String, offset: Int, height: CGFloat) -> some View {
        Button { model.moveCursor(offset); candidatesExpanded = false } label: {
            Image(systemName: image).font(.system(size: 15, weight: .medium)).frame(width: 38, height: height)
        }.accessibilityIdentifier(id).accessibilityLabel(offset < 0 ? "聊天光标左移" : "聊天光标右移")
    }

    private var emojiPanel: some View {
        let values = emojiCategory == "recent" ? model.recentEmoji :
            (KeyboardEmoji.categories.first { $0.id == emojiCategory }?.values ?? [])
        return VStack(spacing: 4) {
            HStack {
                Text("表情符号").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("返回键盘") { emojiPanelOpen = false }
                    .font(.system(size: 13)).padding(.horizontal, 8).frame(minHeight: 36)
                    .contentShape(Rectangle()).accessibilityIdentifier("draft.closeEmoji")
            }.padding(.horizontal, 6)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    emojiTab("最近使用", id: "recent")
                    ForEach(KeyboardEmoji.categories) { category in
                        emojiTab(category.title, id: category.id)
                    }
                }.padding(.horizontal, 6)
            }
            if values.isEmpty {
                Text("还没有最近使用的表情").font(.system(size: 13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 42), spacing: 0)], spacing: 0) {
                        ForEach(values, id: \.self) { emoji in
                            key(emoji, id: "draft.emoji.\(emoji)", height: 43) { model.insertEmoji(emoji) }
                        }
                    }
                }.id(emojiCategory)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("draft.emojiPanel")
    }

    private func emojiTab(_ title: String, id: String) -> some View {
        Button {
            emojiCategory = id
        } label: {
            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                .padding(.horizontal, 9).frame(minHeight: 32)
                .background(emojiCategory == id ? Color.accentColor.opacity(0.2) : .clear, in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(emojiCategory == id ? .isSelected : [])
        .accessibilityIdentifier("draft.emojiCategory." + id)
    }

    private func letterKeys(_ metrics: Metrics) -> some View {
        let sizes = KeyboardLetterKeyLayout(contentWidth: Double(metrics.gridWidth))
        return VStack(spacing: 0) {
            ForEach(Array(KeyboardLetterRows.letters.enumerated()), id: \.offset) { row in
                let letterWidth = CGFloat(sizes.letterWidth(row: row.offset))
                let faceInsets = sizes.letterFaceInsets(row: row.offset)
                HStack(spacing: 0) {
                    if row.offset == 2 {
                        key(shiftPresentation.label, id: "draft.shift", height: metrics.keyHeight,
                            width: CGFloat(sizes.letterRowModifierWidth), modifier: true,
                            faceInsets: sizes.modifierFaceInsets(onLeadingEdge: true)) { model.toggleLetterShift() }
                    }
                    ForEach(Array(row.element.enumerated()), id: \.offset) { column, character in
                        let letter = String(character)
                        let primary = KeyboardLetterRows.primary(letter, shift: model.letterShifted)
                        let alternate = KeyboardLetterRows.alternate(row: row.offset, column: column, english: model.english)
                        AlternateLetterKey(primary: model.english ? primary : letter.uppercased(), alternate: alternate,
                                           id: "draft.key.\(letter)", spokenPrimary: model.english ? primary : letter,
                                           width: letterWidth, height: metrics.keyHeight, faceInsets: faceInsets) {
                            // In Chinese mode Shift is a literal-Latin mode, not
                            // merely a visual keycap change. Lowercase continues
                            // through the pinyin decoder; uppercase is committed.
                            model.typeLetter(letter)
                        } insertAlternate: { model.type(alternate) }
                            .captureKeyboardTestFrame("draft.key.\(letter)")
                    }
                    if row.offset == 2 {
                        backspaceKey(height: metrics.keyHeight, width: CGFloat(sizes.letterRowModifierWidth),
                                     faceInsets: sizes.modifierFaceInsets(onLeadingEdge: false))
                    }
                }.padding(.horizontal, row.offset == 1 ? CGFloat(sizes.centeredLetterRowInset) : 0)
            }
        }
    }

    private var shiftPresentation: (label: String, icon: String) {
        if !model.english {
            return model.caps ? ("中文 Shift 已开启", "capslock.fill") : ("中文 Shift 已关闭", "shift")
        }
        switch model.englishShift.state {
        case .off: return ("大写已关闭", "shift")
        case .once: return ("下一个字母大写", "shift.fill")
        case .locked: return ("大写已锁定", "capslock.fill")
        }
    }

    private func characterGrid(_ metrics: Metrics) -> some View {
        let page = KeyboardSymbolPage(rawValue: model.layout) ?? .numbers
        let contentWidth = metrics.gridWidth
        return Group {
            if page == .numbers {
                numberPad(metrics, width: contentWidth)
            } else {
                symbolGrid(metrics, width: contentWidth, page: page)
            }
        }
        .frame(height: metrics.keyHeight * 3)
    }

    private var currentPunctuationWidth: KeyboardPunctuationWidth {
        punctuationWidth ?? (model.english ? .half : .full)
    }

    private func numberPad(_ metrics: Metrics, width: CGFloat) -> some View {
        let widths = KeyboardSymbolLayout.numberPadWidths(contentWidth: Double(width))
        let side = CGFloat(widths.side), digit = CGFloat(widths.digit)
        let sideHeight = (metrics.keyHeight * 3) / CGFloat(KeyboardSymbolLayout.numberLeft.count)
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                ForEach(KeyboardSymbolLayout.numberLeft, id: \.self) { value in
                    characterKey(value, height: sideHeight, width: side, modifier: true, sharesFace: true)
                }
            }
            .modifier(KeyboardKeyFace(pressed: false, modifier: true, numericPadRow: true))
            .overlay {
                VStack(spacing: 0) {
                    ForEach(1..<KeyboardSymbolLayout.numberLeft.count, id: \.self) { _ in
                        Spacer(minLength: 0)
                        Rectangle().fill(KeyboardKeyPalette.edge).frame(height: 0.5)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, side * 0.21)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            VStack(spacing: 0) {
                ForEach(Array(KeyboardSymbolLayout.numberRows.enumerated()), id: \.offset) { row in
                    HStack(spacing: 0) {
                        ForEach(row.element, id: \.self) { value in
                            characterKey(value, height: metrics.keyHeight, width: digit, numericPadRow: true)
                        }
                    }
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(KeyboardSymbolLayout.numberRight.enumerated()), id: \.offset) { item in
                    switch item.element {
                    case .backspace: backspaceKey(height: metrics.keyHeight, width: side, numericPadRow: true)
                    case .text(let value):
                        characterKey(value, height: metrics.keyHeight, width: side, modifier: true, numericPadRow: true)
                    case .toggleMore: EmptyView()
                    }
                }
            }
        }
        .frame(width: width)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("draft.numberPad")
    }

    private func symbolGrid(_ metrics: Metrics, width: CGFloat, page: KeyboardSymbolPage) -> some View {
        let rows = KeyboardSymbolLayout.rows(page: page, width: currentPunctuationWidth)
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { row in
                let letterLayout = KeyboardLetterKeyLayout(contentWidth: width)
                let matchesLetterEdges = page == .symbols && row.offset == 2
                let inset = KeyboardSymbolLayout.rowHorizontalInset(page: page, row: row.offset, contentWidth: width)
                let widths = KeyboardSymbolLayout.widths(for: row.element, contentWidth: width - 2 * inset, spacing: 0)
                HStack(spacing: 0) {
                    ForEach(Array(row.element.enumerated()), id: \.offset) { item in
                        switch item.element {
                        case .text(let value):
                            characterKey(value, height: metrics.keyHeight, width: CGFloat(widths[item.offset]))
                        case .backspace:
                            backspaceKey(height: metrics.keyHeight, width: CGFloat(widths[item.offset]),
                                         faceInsets: matchesLetterEdges ? letterLayout.modifierFaceInsets(onLeadingEdge: false) : nil)
                        case .toggleMore:
                            key(page == .more ? "常用" : "更多", id: "draft.symbolPage",
                                height: metrics.keyHeight, width: CGFloat(widths[item.offset]), modifier: true,
                                faceInsets: matchesLetterEdges ? letterLayout.modifierFaceInsets(onLeadingEdge: true) : nil) {
                                model.showLayout((page == .more ? KeyboardSymbolPage.symbols : .more).rawValue)
                            }
                        }
                    }
                }
                .frame(width: width, height: metrics.keyHeight)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("draft.numericRow.\(row.offset)")
            }
        }
    }

    private func characterKey(_ value: String, height: CGFloat, width: CGFloat,
                              modifier: Bool = false, numericPadRow: Bool = false, sharesFace: Bool = false) -> some View {
        let isDigit = value.count == 1 && "0123456789".contains(value)
        let digitInset = KeyboardKeyGridMetrics.numericDigitInset(cell: width)
        return key(KeyboardSymbolLayout.keycapLabel(for: value), id: "draft.character.\(value)", height: height, width: width,
                   modifier: modifier, numericPadRow: numericPadRow,
                   faceInsets: isDigit && (numericPadRow || model.layout == KeyboardSymbolPage.numbers.rawValue)
                       ? .init(leading: digitInset, trailing: digitInset) : nil,
                   glyph: isDigit ? .digit : nil, sharesFace: sharesFace) { model.type(value) }
            .accessibilityLabel(value)
    }

    private func t9KeyGrid(_ metrics: Metrics) -> some View {
        let width = metrics.gridWidth
        let widths = KeyboardT9Layout.columnWidths(contentWidth: Double(width))
        let side = CGFloat(widths.side)
        let digit = CGFloat(widths.digit)
        let bodyHeight = metrics.keyHeight * 3
        let isComposing = model.isT9Composing

        return HStack(spacing: 0) {
            t9LeftColumn(width: side, height: bodyHeight, isComposing: isComposing)

            VStack(spacing: 0) {
                ForEach(Array(KeyboardT9Layout.centerRows.enumerated()), id: \.offset) { row in
                    HStack(spacing: 0) {
                        ForEach(Array(row.element.enumerated()), id: \.offset) { col, spec in
                            if row.offset == 0 && col == 0 {
                                t9Key1(width: digit, height: metrics.keyHeight, isComposing: isComposing)
                            } else {
                                t9DigitKey(spec: spec, width: digit, height: metrics.keyHeight)
                            }
                        }
                    }
                }
            }

            VStack(spacing: 0) {
                backspaceKey(height: metrics.keyHeight, width: side, numericPadRow: true)
                key("重输", id: "draft.t9.reset", height: metrics.keyHeight, width: side,
                    modifier: true, numericPadRow: true) {
                    model.resetT9Composition()
                }
                .disabled(!isComposing)
                key("0", id: "draft.t9.key.0", height: metrics.keyHeight, width: side,
                    modifier: true, numericPadRow: true, glyph: .digit) {
                    model.type("0")
                }
            }
        }
        .frame(width: width, height: bodyHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("九宫格中文按键区域")
        .accessibilityIdentifier("draft.t9Grid")
    }

    private func t9LeftColumn(width: CGFloat, height: CGFloat, isComposing: Bool) -> some View {
        let punctHeight = CGFloat(KeyboardT9Layout.idleLeftPunctuationCellHeight(columnHeight: Double(height)))
        let syllableHeight = max(32, height / 4.2)
        let horizontalInset = CGFloat(KeyboardKeyGridMetrics.faceHorizontalInset(cell: Double(width)))
        let verticalInset = CGFloat(KeyboardKeyGridMetrics.faceVerticalInset(cell: Double(height), numericPadRow: true))
        return Group {
            if isComposing {
                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 0) {
                            ForEach(Array(model.t9Syllables.enumerated()), id: \.element.id) { index, syllable in
                                Button {
                                    model.selectT9Syllable(syllable.text)
                                } label: {
                                    Text(syllable.text)
                                        .font(.system(size: 15, weight: syllable.isSelected ? .semibold : .medium))
                                        .minimumScaleFactor(0.68)
                                        .lineLimit(1)
                                        .foregroundStyle(syllable.isSelected ? Color.white : KeyboardKeyPalette.foreground)
                                        .frame(width: max(0, width - 10), height: max(24, syllableHeight - 6))
                                        .background(
                                            syllable.isSelected ? Color.accentColor : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        )
                                        .frame(width: width, height: syllableHeight)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(syllable.id)
                                .overlay(alignment: .top) {
                                    if index > 0 {
                                        Rectangle()
                                            .fill(KeyboardKeyPalette.edge)
                                            .frame(height: 0.5)
                                            .padding(.horizontal, width * 0.16)
                                            .allowsHitTesting(false)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .accessibilityIdentifier("draft.t9.syllable.\(syllable.text)")
                                .accessibilityLabel(syllable.text)
                                .accessibilityAddTraits(syllable.isSelected ? .isSelected : [])
                                .captureKeyboardTestFrame("draft.t9.syllable.\(syllable.text)")
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: model.t9Syllables.map(\.id)) { _, ids in
                        if let first = ids.first {
                            scrollProxy.scrollTo(first, anchor: .top)
                        }
                    }
                }
                .frame(width: width, height: height)
                .clipped()
                .mask {
                    RoundedRectangle(cornerRadius: KeyboardKeyGridMetrics.cornerRadius, style: .continuous)
                        .padding(.horizontal, horizontalInset)
                        .padding(.vertical, verticalInset)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("拼音音节候选列表")
                .accessibilityIdentifier("draft.t9.syllableList")
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(Array(KeyboardT9Layout.idleLeftPunctuation.enumerated()), id: \.element) { index, punct in
                            key(punct, id: "draft.t9.punct.\(punct)", height: punctHeight, width: width,
                                modifier: true, sharesFace: true) {
                                model.type(punct)
                            }
                            .overlay(alignment: .top) {
                                if index > 0 {
                                    Rectangle()
                                        .fill(KeyboardKeyPalette.edge)
                                        .frame(height: 0.5)
                                        .padding(.horizontal, width * 0.21)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: width, height: height)
                .clipped()
                .mask {
                    RoundedRectangle(cornerRadius: KeyboardKeyGridMetrics.cornerRadius, style: .continuous)
                        .padding(.horizontal, horizontalInset)
                        .padding(.vertical, verticalInset)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("常用中文标点")
                .accessibilityIdentifier("draft.t9.punctColumn")
            }
        }
        .modifier(KeyboardKeyFace(pressed: false, modifier: true, numericPadRow: true))
        .captureKeyboardTestFrame("draft.t9.leftColumn")
    }

    @ViewBuilder
    private func t9Key1(width: CGFloat, height: CGFloat, isComposing: Bool) -> some View {
        let inset = KeyboardKeyGridMetrics.numericDigitInset(cell: Double(width))
        let faceInsets = KeyboardKeyHorizontalInsets(leading: inset, trailing: inset)
        if isComposing {
            Button {
                model.typeT9Separator()
            } label: {
                VStack(spacing: 1) {
                    Text(KeyboardT9Layout.composingSplitKey.digit)
                        .font(.system(size: min(11, height * 0.22), weight: .semibold))
                        .opacity(0.75)
                    Text(KeyboardT9Layout.composingSplitKey.letters)
                        .font(.system(size: min(17, height * 0.34), weight: .semibold))
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                }
                .foregroundStyle(Color.accentColor)
                .frame(width: width, height: height)
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftKeyboardKeyStyle(modifier: false, numericPadRow: true, faceInsets: faceInsets))
            .accessibilityIdentifier("draft.t9.key.1")
            .accessibilityLabel("分词")
            .captureKeyboardTestFrame("draft.t9.key.1")
        } else {
            T9Key1IdleButton(width: width, height: height, faceInsets: faceInsets,
                             insertPrimary: { model.type(".") },
                             insertAlternate: { model.type("@") })
                .captureKeyboardTestFrame("draft.t9.key.1")
        }
    }

    private func t9DigitKey(spec: KeyboardT9Layout.KeySpec, width: CGFloat, height: CGFloat) -> some View {
        let inset = KeyboardKeyGridMetrics.numericDigitInset(cell: Double(width))
        let faceInsets = KeyboardKeyHorizontalInsets(leading: inset, trailing: inset)
        return Button {
            model.typeT9Digit(spec.digit)
        } label: {
            VStack(spacing: 1) {
                Text(spec.digit)
                    .font(.system(size: min(10.5, height * 0.20), weight: .medium))
                    .opacity(0.55)
                Text(spec.letters)
                    .font(.system(size: min(18.5, height * 0.36), weight: .medium))
                    .tracking(0.4)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftKeyboardKeyStyle(modifier: false, numericPadRow: true, faceInsets: faceInsets))
        .accessibilityIdentifier("draft.t9.key.\(spec.digit)")
        .accessibilityLabel("\(spec.digit) \(spec.letters)")
        .captureKeyboardTestFrame("draft.t9.key.\(spec.digit)")
    }

    private func bottomKeys(_ metrics: Metrics, width: CGFloat) -> some View {
        Group {
            if let page = KeyboardSymbolPage(rawValue: model.layout) {
                numericBottomKeys(metrics, width: width, page: page)
            } else if model.usesT9ChineseLayout {
                t9BottomKeys(metrics, width: width)
            } else {
                letterBottomKeys(metrics, width: width)
            }
        }
    }

    private func t9BottomKeys(_ metrics: Metrics, width: CGFloat) -> some View {
        let widths = KeyboardT9Layout.footerWidths(contentWidth: Double(width)).map { CGFloat($0) }
        return HStack(spacing: 0) {
            key("符", id: "draft.openSymbols", height: metrics.keyHeight, width: widths[0], modifier: true) {
                model.showLayout(KeyboardSymbolPage.symbols.rawValue)
            }
            key("123", id: "draft.symbols", height: metrics.keyHeight, width: widths[1], modifier: true) {
                model.showLayout(KeyboardSymbolPage.numbers.rawValue)
            }
            key(model.compositionText.isEmpty ? "空格" : "选词", id: "draft.space", height: metrics.keyHeight, width: widths[2]) {
                model.space()
            }
            modeSwitchKey(current: "中", alternate: "英",
                          label: "中/英", value: "中文",
                          id: "draft.mode", height: metrics.keyHeight, width: widths[3]) {
                model.toggleEnglish()
            }
            if model.returnAction == .t9Confirm {
                Button {
                    model.pressReturn(.t9Confirm)
                } label: {
                    Text("确定")
                        .font(.system(size: KeyboardKeyGridMetrics.Glyph.function.size(height: metrics.keyHeight), weight: .semibold))
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                        .frame(width: widths[4], height: metrics.keyHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AccentKeyboardKeyStyle())
                .accessibilityIdentifier("draft.return")
                .accessibilityLabel("确定")
                .captureKeyboardTestFrame("draft.return")
            } else {
                returnKey(metrics, width: widths[4])
            }
        }
        .frame(width: width, height: metrics.keyHeight, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("底部功能键")
        .accessibilityIdentifier("draft.bottomRow")
    }

    private func numericBottomKeys(_ metrics: Metrics, width: CGFloat, page: KeyboardSymbolPage) -> some View {
        let sizes = KeyboardSymbolLayout.footer(page: page, contentWidth: Double(width), spacing: 0).map { CGFloat($0) }
        return HStack(spacing: 0) {
            if page == .numbers {
                key("符", id: "draft.openSymbols", height: metrics.keyHeight, width: sizes[0], modifier: true) { model.showLayout(KeyboardSymbolPage.symbols.rawValue) }
                key("返回", id: "draft.returnToLetters", height: metrics.keyHeight, width: sizes[1], modifier: true) { model.showLayout("letters") }
                characterKey("0", height: metrics.keyHeight, width: sizes[2])
                key("空格", id: "draft.space", height: metrics.keyHeight, width: sizes[3]) { model.space() }
                returnKey(metrics, width: sizes[4])
            } else {
                key("ABC", id: "draft.returnToLetters", height: metrics.keyHeight, width: sizes[0], modifier: true) { model.showLayout("letters") }
                key("123", id: "draft.openNumbers", height: metrics.keyHeight, width: sizes[1], modifier: true) { model.showLayout(KeyboardSymbolPage.numbers.rawValue) }
                let period = KeyboardSymbolLayout.footerPeriod(page: page, width: currentPunctuationWidth)
                key(period, id: "draft.symbolPeriod", height: metrics.keyHeight, width: sizes[2]) { model.type(period) }
                key("空格", id: "draft.space", height: metrics.keyHeight, width: sizes[3]) { model.space() }
                let isFullWidth = currentPunctuationWidth == .full
                modeSwitchKey(current: isFullWidth ? "全" : "半", alternate: isFullWidth ? "半" : "全",
                              label: "全/半", value: currentPunctuationWidth.rawValue,
                              id: "draft.symbolWidth", height: metrics.keyHeight, width: sizes[4]) {
                    punctuationWidth = currentPunctuationWidth == .full ? .half : .full
                }
                returnKey(metrics, width: sizes[5])
            }
        }
        .frame(width: width, height: metrics.keyHeight, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("底部功能键")
        .accessibilityIdentifier("draft.bottomRow")
    }

    private func letterBottomKeys(_ metrics: Metrics, width: CGFloat) -> some View {
        let sizes = KeyboardLetterKeyLayout(contentWidth: Double(width))
        let punctuationWidth = CGFloat(sizes.punctuation)
        let spaceWidth = CGFloat(sizes.space)
        return HStack(spacing: 0) {
            key("符", id: "draft.openSymbols", height: metrics.keyHeight, width: CGFloat(sizes.symbol), modifier: true) { model.showLayout(KeyboardSymbolPage.symbols.rawValue) }
            key("123", id: "draft.symbols", height: metrics.keyHeight, width: CGFloat(sizes.number), modifier: true) { model.showLayout(KeyboardSymbolPage.numbers.rawValue) }
            let punctuation = KeyboardLetterRows.punctuation(english: model.english)
            let punctuationID = model.english ? "draft.period" : "draft.comma"
            AlternateLetterKey(primary: punctuation.primary, alternate: punctuation.alternate,
                               id: punctuationID, spokenPrimary: punctuation.primary,
                               width: punctuationWidth, height: metrics.keyHeight) {
                model.type(punctuation.primary)
            } insertAlternate: { model.type(punctuation.alternate) }
            .captureKeyboardTestFrame(punctuationID)
            key(model.compositionText.isEmpty ? "空格" : "选词", id: "draft.space", height: metrics.keyHeight, width: spaceWidth) { model.space() }
            modeSwitchKey(current: model.english ? "英" : "中", alternate: model.english ? "中" : "英",
                          label: "中/英", value: model.english ? "英文" : "中文",
                          id: "draft.mode", height: metrics.keyHeight, width: CGFloat(sizes.language)) {
                model.toggleEnglish()
            }
            returnKey(metrics, width: CGFloat(sizes.enter))
        }
        .frame(width: width, height: metrics.keyHeight, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("底部功能键")
        .accessibilityIdentifier("draft.bottomRow")
    }

    private func returnKey(_ metrics: Metrics, width: CGFloat) -> some View {
        let action = model.returnAction
        return key(action.title, id: "draft.return", height: metrics.keyHeight, width: width, modifier: true) {
            model.pressReturn(action)
        }.disabled(!model.returnEnabled)
    }

    private func modeSwitchKey(current: String, alternate: String, label: String, value: String,
                               id: String, height: CGFloat, width: CGFloat, action: @escaping () -> Void) -> some View {
        let scale = KeyboardKeyGridMetrics.modeLabelScale(width: width, height: height)
        return Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 2 * scale) {
                Text(current).font(.system(size: KeyboardKeyGridMetrics.modeLabelSize * scale, weight: .semibold))
                Text("/").font(.system(size: KeyboardKeyGridMetrics.modeAlternateSize * scale)).opacity(0.62)
                Text(alternate).font(.system(size: KeyboardKeyGridMetrics.modeAlternateSize * scale)).opacity(0.72)
            }
            .fixedSize()
            .frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftKeyboardKeyStyle(modifier: true))
        .accessibilityIdentifier(id)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .captureKeyboardTestFrame(id)
    }

    private func key(_ text: String, id: String, height: CGFloat, width: CGFloat? = nil,
                     modifier: Bool = false, numericPadRow: Bool = false,
                     faceInsets: KeyboardKeyHorizontalInsets? = nil, glyph: KeyboardKeyGridMetrics.Glyph? = nil,
                     sharesFace: Bool = false, action: @escaping () -> Void) -> some View {
        let role: KeyboardKeyGridMetrics.Glyph
        switch id {
        case "draft.space": role = .space
        case "draft.shift": role = .shift
        default: role = glyph ?? (modifier || text.count > 2 ? .function : .punctuation)
        }
        return Button(action: action) {
            Group {
                switch role {
                case .space: Image(systemName: "space").opacity(0.53)
                case .shift: Image(systemName: shiftPresentation.icon)
                default: Text(text)
                }
            }
            .font(.system(size: role.size(height: height), weight: modifier ? .medium : .regular))
            .minimumScaleFactor(0.55).lineLimit(1)
            .offset(x: faceInsets?.centerOffset ?? 0)
            .frame(maxWidth: width == nil ? .infinity : nil).frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftKeyboardKeyStyle(modifier: modifier, numericPadRow: numericPadRow,
                                         faceInsets: faceInsets, sharesFace: sharesFace))
        .accessibilityIdentifier(id)
        .accessibilityLabel(text)
        .captureKeyboardTestFrame(id)
    }

    private func backspaceKey(height: CGFloat, width: CGFloat, numericPadRow: Bool = false,
                              faceInsets: KeyboardKeyHorizontalInsets? = nil) -> some View {
        RepeatingBackspaceKey(model: model, height: height, width: width,
                              numericPadRow: numericPadRow, faceInsets: faceInsets)
            .captureKeyboardTestFrame("draft.backspace")
    }

    private var previewPanel: some View {
        VStack(spacing: 6) {
            if let session = model.session, let result = session.result {
                HStack {
                    Text("\(session.request.settings.target.name)译文预览").font(.system(size: 13, weight: .medium))
                    Spacer()
                }.accessibilityIdentifier("draft.preview.\(session.request.id.uuidString)")
                ScrollView {
                    Text(result.text).font(.system(size: 17)).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("draft.result")
                        .onAppear { recordPreviewPresentation(result.requestID) }
                        .padding(8)
                }.background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 8))
                if model.insertionDecision != .allowed && !model.draft.hasUnverifiedInsertion {
                    Button("回原输入框后，确认当前光标") { model.rebind() }
                        .font(.system(size: 12)).accessibilityIdentifier("draft.rebind")
                }
                if let warning = visibleNotice {
                    Text(warning).font(.system(size: 11)).foregroundStyle(.primary)
                        .lineLimit(3).accessibilityIdentifier("draft.notice")
                }
                HStack(spacing: 10) {
                    Button("返回编辑") { model.cancel() }.buttonStyle(.bordered).accessibilityIdentifier("draft.cancel")
                    Button("确认插入") { model.insert() }
                        .disabled(model.insertionDecision != .allowed || model.working)
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("draft.insert")
                }.font(.system(size: 15)).frame(height: 38)
            } else {
                Text("译文暂不可用，请返回编辑；原文保留。").font(.footnote)
                Button("返回编辑") { model.cancel() }.accessibilityIdentifier("draft.cancel")
            }
        }.frame(maxHeight: .infinity)
    }

    private func recordPreviewPresentation(_ requestID: UUID?) {
        guard let requestID else { return }
        let presentedAt = Date()
        Task.detached(priority: .utility) {
            try? TranslationDiagnostics.markPreviewPresented(requestID: requestID, at: presentedAt)
        }
    }

    private var recoveryPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let warning = visibleNotice {
                    Text(warning).font(.system(size: 11)).accessibilityIdentifier("draft.notice")
                }
                if model.draftConflict {
                    Text("另一输入框更新了草稿。本页原文已单独备份；请选择恢复方式。")
                    Button("使用本页草稿") { model.resolveConflict(useThisDraft: true) }.accessibilityIdentifier("draft.conflictKeep")
                    Button("载入另一份草稿") { model.resolveConflict(useThisDraft: false) }.accessibilityIdentifier("draft.conflictLoad")
                } else {
                    Text("上次插入需核对，已阻止自动重试。")
                    Button("已插入，继续翻译输入") { model.acknowledge(keep: false) }.accessibilityIdentifier("draft.ackClear")
                    Button("未插入，保留草稿") { model.acknowledge(keep: true) }.accessibilityIdentifier("draft.ackKeep")
                }
            }.font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: .infinity)
    }

    private var languagePanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if !model.settings.favoriteTargets.isEmpty { languageSection("常用收藏", model.settings.favoriteTargets) }
                if !model.recentMode && !model.settings.recentTargets.isEmpty { languageSection("最近使用", model.settings.recentTargets) }
                languageSection("目标语言", model.otherLanguages ? TranslationLanguage.otherLanguages :
                    (model.recentMode ? [.chinese] + TranslationLanguage.targetLanguages : TranslationLanguage.targetLanguages))
                Button { model.otherLanguages.toggle() } label: {
                    Text(model.otherLanguages ? "返回首批语言" : "其他语言")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .padding(.top, 8)
                .accessibilityIdentifier("draft.otherLanguages")
            }
        }.frame(maxHeight: .infinity)
    }

    private var selectedPanelLanguage: TranslationLanguage {
        model.recentMode ? model.recent.direction.target : model.settings.target
    }

    private func languageSection(_ title: String, _ values: [TranslationLanguage]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
            ForEach(values) { language in
                HStack {
                    Button {
                        model.selectLanguage(language)
                    } label: {
                        HStack { Text(language.name); Spacer(); if selectedPanelLanguage.code == language.code { Image(systemName: "checkmark") } }
                    }.accessibilityIdentifier("draft.language.\(title).\(language.code)")
                    if !model.recentMode { Button { model.favorite(language) } label: {
                        Image(systemName: model.settings.favoriteTargetCodes.contains(language.code) ? "star.fill" : "star")
                    }.frame(width: 38, height: 32).accessibilityIdentifier("draft.favorite.\(title).\(language.code)") }
                }.font(.system(size: 16)).frame(minHeight: 34)
            }
        }
    }

    /// Widths depend only on the assigned viewport, never on spelling or labels.
    /// Heights are bounded by KeyboardKeyGridMetrics so transient OS container
    /// expansion (e.g. system paste alerts) cannot stretch key rows off-screen.
    private struct Metrics {
        let panelHeight: CGFloat
        let toolbar: CGFloat
        let context: CGFloat
        let header: CGFloat
        let keyArea: CGFloat
        let sectionGap: CGFloat
        let horizontalPadding = CGFloat(KeyboardLetterKeyLayout.horizontalPadding)
        let verticalPadding: CGFloat
        let keyHeight: CGFloat
        let gridWidth: CGFloat
        init(size: CGSize) {
            let vertical = KeyboardKeyGridMetrics.panelVerticalLayout(containerHeight: Double(size.height))
            panelHeight = CGFloat(vertical.panelHeight)
            toolbar = CGFloat(vertical.toolbarHeight)
            context = CGFloat(vertical.candidateHeight)
            header = toolbar + context
            sectionGap = CGFloat(vertical.sectionGap)
            verticalPadding = CGFloat(vertical.verticalPadding)
            keyArea = CGFloat(vertical.keyAreaHeight)
            keyHeight = CGFloat(vertical.rowHeight)
            gridWidth = max(0, size.width - KeyboardKeyGridMetrics.horizontalInset * 2)
        }
    }

}

/// The old selection-replacement implementation remains in the controller/core,
/// but is not a selectable user mode.
struct KeyboardModeShell: View {
    let standalone: StandaloneKeyboardCoordinator
    let dismissKeyboard: () -> Void
    var body: some View { StandaloneKeyboardPanel(model: standalone, dismissKeyboard: dismissKeyboard) }
}

/// The face is inset inside the original button cell; gaps never remove hit area.
private struct SoftKeyboardKeyStyle: ButtonStyle {
    let modifier: Bool
    var numericPadRow = false
    var faceInsets: KeyboardKeyHorizontalInsets?
    var sharesFace = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(KeyboardKeyFace(pressed: configuration.isPressed, modifier: modifier,
                                      numericPadRow: numericPadRow, faceInsets: faceInsets, sharesFace: sharesFace))
    }
}

private struct AccentKeyboardKeyStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.white.opacity(isEnabled ? 1 : 0.55))
            .background {
                GeometryReader { geometry in
                    let face = RoundedRectangle(cornerRadius: KeyboardKeyGridMetrics.cornerRadius, style: .continuous)
                    let horizontalInset = KeyboardKeyGridMetrics.faceHorizontalInset(cell: geometry.size.width)
                    face
                        .fill(Color.accentColor.opacity(configuration.isPressed ? 0.78 : 1))
                        .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.14), radius: 0.9, x: 0, y: 1)
                        .padding(.horizontal, horizontalInset)
                        .padding(.vertical, KeyboardKeyGridMetrics.faceVerticalInset(cell: geometry.size.height))
                }
            }
            .contentShape(Rectangle())
    }
}

private struct T9Key1IdleButton: View {
    let width: CGFloat
    let height: CGFloat
    let faceInsets: KeyboardKeyHorizontalInsets
    let insertPrimary: () -> Void
    let insertAlternate: () -> Void
    @GestureState private var pressed = false

    var body: some View {
        let input = LongPressGesture(minimumDuration: 0.38, maximumDistance: 10)
            .exclusively(before: TapGesture())
            .onEnded { value in
                switch value {
                case .first: insertAlternate()
                case .second: insertPrimary()
                }
            }
        VStack(spacing: 1) {
            Text("1")
                .font(.system(size: min(10.5, height * 0.20), weight: .medium))
                .opacity(0.55)
            Text("@ / .")
                .font(.system(size: min(16.5, height * 0.33), weight: .medium))
                .minimumScaleFactor(0.7)
                .lineLimit(1)
        }
        .frame(width: width, height: height)
        .modifier(KeyboardKeyFace(pressed: pressed, modifier: false, numericPadRow: true, faceInsets: faceInsets))
        .gesture(input)
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in state = true })
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("draft.t9.key.1")
        .accessibilityLabel("1 @/.")
        .accessibilityHint("轻点输入 .，长按输入 @")
        .accessibilityAction { insertPrimary() }
        .accessibilityAction(named: Text("输入 @")) { insertAlternate() }
    }
}

private struct RepeatingBackspaceKey: View {
    let model: StandaloneKeyboardCoordinator
    let height: CGFloat
    let width: CGFloat
    let numericPadRow: Bool
    let faceInsets: KeyboardKeyHorizontalInsets?
    @State private var pressed = false

    var body: some View {
        let role = KeyboardKeyGridMetrics.Glyph.delete
        Image(systemName: "delete.left")
            .font(.system(size: role.size(height: height), weight: .medium))
            .scaleEffect(x: role.horizontalScale, y: role.verticalScale)
            .minimumScaleFactor(0.55).lineLimit(1)
            .offset(x: faceInsets?.centerOffset ?? 0)
            .frame(width: width, height: height)
            .modifier(KeyboardKeyFace(pressed: pressed, modifier: true,
                                      numericPadRow: numericPadRow, faceInsets: faceInsets))
            .accessibilityHidden(true)
            .overlay {
                BackspaceTouchSurface(
                    down: { pressed = true; model.beginBackspacePress() },
                    up: { tap in pressed = false; model.finishBackspacePress(acceptTap: tap) },
                    accessibleTap: { model.backspace() }
                )
            }
            .onDisappear {
                pressed = false
                model.cancelBackspacePress()
            }
    }
}

private struct BackspaceTouchSurface: UIViewRepresentable {
    @Environment(\.isEnabled) private var enabled
    let down: () -> Void
    let up: (Bool) -> Void
    let accessibleTap: () -> Void

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) {
        view.down = down; view.up = up; view.accessibleTap = accessibleTap
        if !enabled { view.finish(false) }
        view.isEnabled = enabled
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.finish(false) }

    final class Surface: UIControl {
        private static let trackingTolerance: CGFloat = 24
        var down: (() -> Void)?
        var up: ((Bool) -> Void)?
        var accessibleTap: (() -> Void)?
        private var pressed = false

        private var trackingBounds: CGRect {
            bounds.insetBy(dx: -Self.trackingTolerance, dy: -Self.trackingTolerance)
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isExclusiveTouch = true
            isAccessibilityElement = true
            accessibilityIdentifier = "draft.backspace"
            accessibilityLabel = "删除"
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { nil }

        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            guard isEnabled else { return false }
            pressed = true
            down?()
            return true
        }

        override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            guard pressed, trackingBounds.contains(touch.location(in: self)) else {
                finish(false)
                return false
            }
            return true
        }

        override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
            finish(touch.map { trackingBounds.contains($0.location(in: self)) } == true)
        }

        override func cancelTracking(with event: UIEvent?) { finish(false) }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { finish(false) }
        }

        override func accessibilityActivate() -> Bool {
            guard isEnabled else { return false }
            accessibleTap?()
            return true
        }

        func finish(_ tap: Bool) {
            guard pressed else { return }
            pressed = false
            up?(tap)
        }
    }
}

private struct AlternateLetterKey: View {
    let primary: String
    let alternate: String
    let id: String
    let spokenPrimary: String
    let width: CGFloat
    let height: CGFloat
    var faceInsets: KeyboardKeyHorizontalInsets? = nil
    let insertPrimary: () -> Void
    let insertAlternate: () -> Void
    @GestureState private var pressed = false

    var body: some View {
        let input = LongPressGesture(minimumDuration: 0.38, maximumDistance: 10)
            .exclusively(before: TapGesture())
            .onEnded { value in
                switch value {
                case .first: insertAlternate()
                case .second: insertPrimary()
                }
            }
        let role: KeyboardKeyGridMetrics.Glyph = primary.first?.isUppercase == true ? .uppercase
            : (primary.first?.isLetter == true ? .lowercase : .punctuation)
        Text(primary)
            .font(.system(size: role.size(height: height), weight: .regular))
            .offset(y: height * 0.07)
            .frame(width: width, height: height)
            .overlay(alignment: .top) {
                Text(alternate).font(.system(size: KeyboardKeyGridMetrics.Glyph.alternate.size(height: height), weight: .medium))
                    .opacity(pressed ? 1 : 0.62)
                    .padding(.top, KeyboardKeyGridMetrics.faceVerticalInset(cell: height) + 2)
            }
            .modifier(KeyboardKeyFace(pressed: pressed, modifier: false, faceInsets: faceInsets))
            .gesture(input)
            .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in state = true })
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(id)
            .accessibilityLabel(spokenPrimary)
            .accessibilityHint("长按输入 \(alternate)")
            .accessibilityAction { insertPrimary() }
            .accessibilityAction(named: Text("输入 \(alternate)")) { insertAlternate() }
    }
}

private struct KeyboardKeyFace: ViewModifier {
    let pressed: Bool
    let modifier: Bool
    var numericPadRow = false
    var faceInsets: KeyboardKeyHorizontalInsets?
    var sharesFace = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View {
        content
            .foregroundStyle((pressed ? Color.white : KeyboardKeyPalette.foreground).opacity(isEnabled ? 1 : 0.45))
            .background {
                if sharesFace {
                    Rectangle()
                        .fill(pressed ? KeyboardKeyPalette.pressed : .clear)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 3)
                } else {
                    GeometryReader { geometry in
                        let face = RoundedRectangle(cornerRadius: KeyboardKeyGridMetrics.cornerRadius, style: .continuous)
                        let horizontalInset = KeyboardKeyGridMetrics.faceHorizontalInset(cell: geometry.size.width)
                        face
                            .fill(pressed ? KeyboardKeyPalette.pressed :
                                    (modifier ? KeyboardKeyPalette.modifier : KeyboardKeyPalette.letter))
                            .overlay { face.strokeBorder(KeyboardKeyPalette.edge, lineWidth: 0.5) }
                            .shadow(color: .black.opacity(scheme == .dark ? 0.26 : 0.12), radius: 0.9, x: 0, y: 1)
                            .padding(.leading, faceInsets?.leading ?? horizontalInset)
                            .padding(.trailing, faceInsets?.trailing ?? horizontalInset)
                            .padding(.vertical, KeyboardKeyGridMetrics.faceVerticalInset(
                                cell: geometry.size.height, numericPadRow: numericPadRow))
                    }
                }
            }
            .contentShape(Rectangle())
    }
}

private struct WordFlowAttachKey: LayoutValueKey {
    static let defaultValue = false
}

private struct WordFlowWhitespaceKey: LayoutValueKey {
    static let defaultValue = false
}

private struct WordFlowLayout: Layout {
    var lineSpacing: CGFloat = 2

    private struct Placement {
        let index: Int
        let origin: CGPoint
        let size: CGSize
        let proposal: ProposedViewSize
        let hidden: Bool
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        compute(proposal: proposal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = compute(proposal: ProposedViewSize(width: bounds.width, height: proposal.height),
                             subviews: subviews)
        for placement in layout.placements {
            let point = placement.hidden
                ? CGPoint(x: bounds.minX, y: bounds.minY)
                : CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y)
            let proposed = placement.hidden
                ? ProposedViewSize(width: 0, height: 0)
                : placement.proposal
            subviews[placement.index].place(at: point, anchor: .topLeading, proposal: proposed)
        }
    }

    private func compute(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, placements: [Placement]) {
        guard !subviews.isEmpty else {
            return (CGSize(width: proposal.width ?? 0, height: 0), [])
        }
        let maxWidth: CGFloat
        if let width = proposal.width, width > 0 {
            maxWidth = width
        } else {
            maxWidth = .infinity
        }

        // Group attachable punctuation with the preceding token so punctuation
        // never orphans onto the start of a wrapped line.
        var clusters: [[Int]] = []
        for index in subviews.indices {
            if subviews[index][WordFlowAttachKey.self],
               let lastCluster = clusters.last,
               let previousIndex = lastCluster.last,
               !subviews[previousIndex][WordFlowWhitespaceKey.self] {
                clusters[clusters.count - 1].append(index)
            } else {
                clusters.append([index])
            }
        }

        var placements: [Placement] = []
        placements.reserveCapacity(subviews.count)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var rowIndex = 0
        var maxUsedWidth: CGFloat = 0

        for cluster in clusters {
            let isWhitespaceCluster = cluster.count == 1 && subviews[cluster[0]][WordFlowWhitespaceKey.self]
            var measured: [(index: Int, size: CGSize, proposal: ProposedViewSize)] = []
            measured.reserveCapacity(cluster.count)
            var clusterWidth: CGFloat = 0
            for index in cluster {
                let natural = subviews[index].sizeThatFits(.unspecified)
                if maxWidth.isFinite && natural.width > maxWidth {
                    let constrained = ProposedViewSize(width: maxWidth, height: nil)
                    let fitted = subviews[index].sizeThatFits(constrained)
                    measured.append((index, fitted, constrained))
                    clusterWidth += fitted.width
                } else {
                    measured.append((index, natural, .unspecified))
                    clusterWidth += natural.width
                }
            }

            if isWhitespaceCluster {
                if rowIndex > 0 && x == 0 {
                    placements.append(Placement(index: cluster[0], origin: .zero, size: .zero,
                                                proposal: ProposedViewSize(width: 0, height: 0), hidden: true))
                    continue
                }
                if x > 0 && x + clusterWidth > maxWidth {
                    y += rowHeight + lineSpacing
                    rowIndex += 1
                    x = 0
                    rowHeight = 0
                    placements.append(Placement(index: cluster[0], origin: .zero, size: .zero,
                                                proposal: ProposedViewSize(width: 0, height: 0), hidden: true))
                    continue
                }
            } else if x > 0 && x + clusterWidth > maxWidth {
                y += rowHeight + lineSpacing
                rowIndex += 1
                x = 0
                rowHeight = 0
            }

            for item in measured {
                placements.append(Placement(index: item.index, origin: CGPoint(x: x, y: y),
                                            size: item.size, proposal: item.proposal, hidden: false))
                x += item.size.width
                rowHeight = max(rowHeight, item.size.height)
                maxUsedWidth = max(maxUsedWidth, x)
            }
        }

        let totalHeight = y + rowHeight
        let finalWidth = maxWidth.isFinite ? maxWidth : maxUsedWidth
        return (CGSize(width: finalWidth, height: totalHeight), placements)
    }
}

private struct TappableWordFlowText: View {
    private static let maxInteractiveCharacters = 2_000

    let text: String
    let languageCode: String?
    let fontSize: CGFloat
    let activeWordID: Int?
    let accessibilityIdentifier: String
    let wordIdentifierPrefix: String
    let onTapWord: (String, Int) -> Void

    var body: some View {
        Group {
            if text.count > Self.maxInteractiveCharacters {
                Text(text)
                    .font(.system(size: fontSize))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let lines = KeyboardSpeechTokenizer.tokenizeLines(text, languageCode: languageCode)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, segments in
                        if segments.isEmpty {
                            Text(" ")
                                .font(.system(size: fontSize))
                                .accessibilityHidden(true)
                        } else {
                            WordFlowLayout(lineSpacing: 2) {
                                ForEach(segments) { segment in
                                    if segment.isWord {
                                        let highlighted = activeWordID == segment.id
                                        Button {
                                            onTapWord(segment.text, segment.id)
                                        } label: {
                                            Text(segment.text)
                                                .font(.system(size: fontSize))
                                                .foregroundStyle(highlighted ? Color.accentColor : Color.primary)
                                                .padding(.vertical, 1)
                                                .background {
                                                    if highlighted {
                                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                            .fill(Color.accentColor.opacity(0.20))
                                                            .padding(.horizontal, -2)
                                                    }
                                                }
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .layoutValue(key: WordFlowAttachKey.self, value: false)
                                        .layoutValue(key: WordFlowWhitespaceKey.self, value: false)
                                        .accessibilityIdentifier("\(wordIdentifierPrefix).\(segment.id)")
                                        .accessibilityLabel("朗读 \(segment.text)")
                                    } else {
                                        Text(segment.text)
                                            .font(.system(size: fontSize))
                                            .foregroundStyle(Color.primary)
                                            .padding(.vertical, 1)
                                            .layoutValue(key: WordFlowAttachKey.self, value: segment.attachesToPrevious)
                                            .layoutValue(key: WordFlowWhitespaceKey.self, value: segment.isWhitespaceOnly)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

private enum KeyboardKeyPalette {
    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
    static var background: Color { adaptive(0xE1E2E4, 0x222327) }
    static var keyBed: Color { adaptive(0xE2E6EC, 0x222833) }
    static var letter: Color { adaptive(0xFCFDFF, 0x414A5A) }
    static var modifier: Color { adaptive(0xC8D3E4, 0x323D51) }
    static var foreground: Color { adaptive(0x172337, 0xF7F8FA) }
    static var pressed: Color { adaptive(0x445F83, 0x536E95) }
    static var edge: Color { adaptive(0xBCC9DB, 0x59667B).opacity(0.68) }
    static var composition: Color { adaptive(0x3930A0, 0xB2ADFF) }
}
