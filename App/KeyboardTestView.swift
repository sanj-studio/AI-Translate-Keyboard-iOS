import SwiftUI
import UIKit

/// A real UIKit host to exercise the installed extension; it never substitutes for third-party app validation.
struct KeyboardTestView: View {
    @State private var text = "今天晚上一起吃饭吗？"
    @State private var secure = ""
    @State private var selectionRevision = 0
    #if DEBUG
    @State private var testReturnCount = 0
    @State private var holdFixtureIndex = 0
    @State private var fixtureCaret: Int?
    private var testsHostReturn: Bool {
        ProcessInfo.processInfo.arguments.contains("--aict-qa-host-send-return")
    }
    #endif
    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            Text("切到「译键 - AI翻译键盘」后，可在此直接输入，再点“发送翻译”测试原位翻译。预填文字用于检查已有内容保留。").font(.footnote)
            testInput.frame(height: 160)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.secondary))
            #if DEBUG
            if testsHostReturn {
                Text(String(testReturnCount)).accessibilityIdentifier("lab.returnCount")
            }
            if ProcessInfo.processInfo.arguments.contains("--aict-qa-hold-fixtures") {
                Button("加载退格测试文字") {
                    let counts = [50, 100, 500, 1000]
                    let prefix = String(String(repeating: "甲A2!👩🏽‍💻", count: 200).prefix(counts[min(holdFixtureIndex, 3)]))
                    text = prefix + "保留"
                    fixtureCaret = prefix.utf16.count
                    selectionRevision += 1
                    holdFixtureIndex += 1
                }.accessibilityIdentifier("lab.holdFixture")
            }
            #endif
            Button("全选测试原文") {
                #if DEBUG
                fixtureCaret = nil
                #endif
                selectionRevision += 1
            }.accessibilityIdentifier("lab.selectAll")
            Button("填充长文本（测试上下文截断）") { text = String(repeating: "今晚一起吃饭吗？🙂\n", count: 100) }
                .accessibilityIdentifier("lab.longText")
            NavigationLink("测试安全密码框") {
                SecureField("密码框：应使用系统键盘", text: $secure).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("lab.secure").padding().navigationTitle("安全输入测试")
            }.accessibilityIdentifier("lab.secureEntry")
            Text("此测试页面没有发送按钮。第三方聊天软件兼容性须另测。").font(.footnote).foregroundStyle(.secondary)
        }.padding()
        }.navigationTitle("键盘测试输入框").navigationBarTitleDisplayMode(.inline)
    }

    private var testInput: HostTextView {
        #if DEBUG
        if testsHostReturn {
            return HostTextView(text: $text, selectionRevision: selectionRevision, returnKeyType: .send) {
                testReturnCount += 1
            }
        }
        return HostTextView(text: $text, selectionRevision: selectionRevision, requestedCaretUTF16: fixtureCaret)
        #else
        return HostTextView(text: $text, selectionRevision: selectionRevision)
        #endif
    }
}

struct HostTextView: UIViewRepresentable {
    @Binding var text: String
    var selectionRevision = 0
    var returnKeyType: UIReturnKeyType = .default
    var requestedCaretUTF16: Int? = nil
    var onReturn: (() -> Void)?
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(); view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body); view.accessibilityIdentifier = "lab.input"
        view.autocorrectionType = .no; view.smartQuotesType = .no
        view.keyboardType = .default; view.isSecureTextEntry = false
        view.returnKeyType = returnKeyType
        view.textContentType = .init(rawValue: "")
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text { view.text = text }
        if context.coordinator.selectionRevision != selectionRevision {
            context.coordinator.selectionRevision = selectionRevision
            view.becomeFirstResponder()
            let length = (view.text as NSString).length
            view.selectedRange = requestedCaretUTF16.map { NSRange(location: min(max(0, $0), length), length: 0) }
                ?? NSRange(location: 0, length: length)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: HostTextView
        var selectionRevision = 0
        init(_ parent: HostTextView) { self.parent = parent }
        func textViewDidChange(_ textView: UITextView) { parent.text = textView.text }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n", let onReturn = parent.onReturn else { return true }
            onReturn()
            return false
        }
    }
}
