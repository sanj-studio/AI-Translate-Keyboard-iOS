# Changelog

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
