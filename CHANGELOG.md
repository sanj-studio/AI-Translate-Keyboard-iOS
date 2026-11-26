# Changelog

## 0.8.4 (Build 112)

- Choose **Apple local translation**, **Gemini AI** or **OpenAI**. The cloud engines use fixed, read-only models: Gemini 3.5 Flash-Lite and GPT-6 Luna. Both display the translation after the full API response is validated.
- Gemini connects directly to the Gemini Developer API using your own Google AI Studio key. Removed Firebase and its dependencies. Existing cloud credentials and separate keyboard access grants remain compatible.
- Receive translation removes recognized model headings while preserving original content and paragraph breaks. A new paste clears the previous translation and prevents late results from being shown against the new source.
- Removed the manual temporary-task clearing control from Settings. The app still clears pending tasks through its normal lifecycle.
- The public build was compiled and checked with offline request and response fixtures. Live API calls with readers’ credentials are **NOT_TESTED**.

### 中文

- 保留 **Apple 本地翻译**、**Gemini AI** 和 **OpenAI**。云端分别固定为 Gemini 3.5 Flash-Lite 和 GPT-6 Luna，收到完整结果并校验后才显示译文。
- Gemini 使用自己的 Google AI Studio Key 直连，移除了 Firebase 及其依赖。兼容原有云端凭据和独立键盘授权。
- 接收翻译清理可识别的模型标题并保留正文段落。新粘贴清除旧译文，迟到的旧请求不能覆盖新内容。
- 删除设置中心的手动清除临时任务入口，保留内部清理。
- 公开版已完成构建和离线请求及响应回归。使用读者自有凭据的真实 API 请求标记为 **NOT_TESTED**。

## 0.8.4 (Build 109)

- After a quick app switch, toolbar paste can recheck an input field that is still becoming available during the same tap.
- Before inserting, the keyboard checks that the field, caret or selection, and clipboard version still match. A later tap or a context change cancels the pending insertion. A successful paste writes once and does not send a translation request.
- The Six test iPhone recorded four successful pastes with the input field ready. Recovery when the field is still restoring during a rapid switch remains to be verified on hardware.

### 中文

- 快速切回 App 后，如果输入框仍在恢复，工具栏粘贴会在同一次点击内重新检查一次。
- 插入前重新核对输入框、光标或选区以及剪贴板版本。再次点击或上下文变化会取消旧操作。每次成功粘贴只插入一次，不发起翻译请求。
- Six 测试机记录了 4 笔正常粘贴成功，点击时输入框均已就绪。快速切换时遇到输入框仍在恢复的路径，待继续真机验证。

## 0.8.4 (Build 108)

- Initial public source release. Includes email-domain suggestions in the existing candidate ribbon.
- 首次公开源码发布。邮箱域名联想复用原候选栏。
