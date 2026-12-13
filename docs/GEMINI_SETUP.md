# 配置 Gemini AI 翻译

[安装手册](INSTALLATION.md) · [故障排查](TROUBLESHOOTING.md) · [English](GEMINI_SETUP.en.md)

**Gemini AI** 直连 Google Gemini Developer API，默认使用 **Gemini 3.5 Flash-Lite**（`gemini-3.5-flash-lite`），使用 MINIMAL 思考级别。

## 开通可用的 Gemini API 项目

1. 在 [Google AI Studio → 项目](https://aistudio.google.com/projects) 选用或创建项目，确认项目所在地区、配额和所需模型。默认模型支持符合资格的 Free Tier；选择付费模型时才需要符合付费访问条件。[计费说明](https://aistudio.google.com/docs/billing)
2. 打开 [API 密钥](https://aistudio.google.com/api-keys)，创建或选用属于该项目的 API Key。[密钥指南](https://aistudio.google.com/docs/api-key)
3. 在 [使用情况](https://aistudio.google.com/usage) 和 [速率限制](https://aistudio.google.com/rate-limit) 核对同一项目的用量与限额。

Flash-Lite 的付费 Standard 价为每百万输入 Token **US$0.30**、每百万输出 Token **US$2.50**（含思考 Token）。Carbon 和 Neon 需要付费访问。免费和付费配额均随模型、地区和项目而异。[Google 模型价格](https://aistudio.google.com/docs/pricing) · [速率限制](https://aistudio.google.com/docs/rate-limits)

## 在 iPhone 保存 Key

1. 在 iPhone 主 App 的「设置中心 → AI 翻译 → 翻译引擎」选择 **Gemini AI**。
2. 将 Key 粘贴到「输入 Google AI Studio API Key」，点「保存 API Key」，核对状态为「已保存」。保存后清理剪贴板副本。Key 应留在本机钥匙串，避免写入源码、截图或共享文件。
3. 打开主 App 的「发送翻译」，用「你好」等公开短句点一次「翻译」。这笔请求会占用项目配额。

在 Gemini 设置点击「刷新模型列表」可查看服务商目录中本应用兼容的文字模型。选择后下一次请求生效。「使用推荐模型」恢复 Flash-Lite。模型目录显示可见性，首次翻译仍受实际配额和权限约束。

## 授权键盘并测试

1. 打开「允许键盘使用 Gemini Key」，并在 iOS 的键盘设置中为 AI翻译键盘开启「允许完全访问」。前者为键盘创建仅驻留此设备的共享钥匙串副本。
2. 在空白备忘录里切到 AI翻译键盘，输入公开短句，点「发送翻译」核对译文。再复制一条公开外语短句，用「接收翻译」查看中文译文。消息由你在宿主 App 自行发送。
3. 主 App 正常但键盘提示未授权时，检查前面的两个开关，并核对主 App 和键盘目标的 Keychain Sharing 配置。[中文安装手册](INSTALLATION.md)

## 排查和更换 Key

- **401 或 403** — 核对 Key、项目的 API 限制、模型权限和地区。
- **402** — 在同一个结算账号中核对预付余额、交易入账和赠金适用范围。不要重试同一请求。
- **404** — 核对项目是否可用所选模型。
- **429** — 在 AI Studio 核对同一项目的速率限制和用量。碰到分钟限制时，降低频率或缩短原文，等限额恢复后重试；碰到每日限制时，等下一次每日配额重置。避免连续重试，也无需因一次 429 就充值。
- **超时** — 检查网络和服务状态。失败时保留原文，继续使用当前选定的引擎。

**隐私**。免费与付费服务的数据使用规则不同。Google 的付费服务条款说明不会将输入和输出用于产品改进，安全及合规处理可能仍有短期日志。请用公开短句测试。[数据使用条款](https://aistudio.google.com/docs/terms#paid-services)

更换 Key 时，在 AI Studio 创建新 Key 并在同一输入框保存，按需重新确认键盘授权。关闭「允许键盘使用 Gemini Key」只删除键盘共享副本。「删除本机 Gemini Key」会删除本机两份副本。要使旧 Key 失效，请在 AI Studio 撤销。
