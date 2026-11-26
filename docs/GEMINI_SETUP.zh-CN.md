# 配置 Gemini AI 翻译

[English](GEMINI_SETUP.md) · [中文安装手册](INSTALLATION.zh-CN.md) · [故障排查](TROUBLESHOOTING.md)

**Gemini AI** 直连 Google Gemini Developer API，设置页显示固定模型 **Gemini 3.5 Flash-Lite**（`gemini-3.5-flash-lite`）。

## 创建并保存 Key

1. 登录 [Google AI Studio → API Keys](https://aistudio.google.com/api-keys)，在自己管理的项目中创建 Key。测试前核对项目适用的地区、配额和计费。[API Key 指南](https://ai.google.dev/gemini-api/docs/api-key) · [支持地区](https://ai.google.dev/gemini-api/docs/available-regions) · [速率限制](https://ai.google.dev/gemini-api/docs/rate-limits) · [价格](https://ai.google.dev/gemini-api/docs/pricing)
2. 在 iPhone 主 App 的「设置中心 → AI 翻译 → 翻译引擎」选择 **Gemini AI**。
3. 将 Key 粘贴到「输入 Google AI Studio API Key」，点「保存 API Key」，核对状态为「已保存」。保存后清理剪贴板副本。Key 应留在本机钥匙串，避免写入源码、截图或共享文件。
4. 打开主 App 的「发送翻译」，用「你好」等公开短句点一次「翻译」。测试会使用你的项目额度。不同计费方案对提交内容的处理见 [Google Gemini API 条款](https://ai.google.dev/gemini-api/terms)。

## 授权键盘并测试

1. 打开「允许键盘使用 Gemini Key」，并在 iOS 的键盘设置中为 AI翻译键盘开启「允许完全访问」。前者为键盘创建仅驻留此设备的共享钥匙串副本。
2. 在空白备忘录里切到 AI翻译键盘，输入公开短句，点「发送翻译」核对译文。再复制一条公开外语短句，用「接收翻译」查看中文译文。消息由你在宿主 App 自行发送。
3. 主 App 正常但键盘提示未授权时，检查前面的两个开关，并核对主 App 和键盘目标的 Keychain Sharing 配置。[中文安装手册](INSTALLATION.zh-CN.md)

## 排查和更换 Key

- **401 或 403** — 核对 Key、项目的 API 限制、模型权限和地区。
- **404** — 核对项目是否可用固定模型。
- **429** — 在 AI Studio 核对速率限制、剩余额度和计费状态，处理后再手动重试。
- **超时** — 检查网络和服务状态。失败时保留原文，继续使用当前选定的引擎。

更换 Key 时，在 AI Studio 创建新 Key 并在同一输入框保存，按需重新确认键盘授权。关闭「允许键盘使用 Gemini Key」只删除键盘共享副本。「删除本机 Gemini Key」会删除本机两份副本。要使旧 Key 失效，请在 AI Studio 撤销。
