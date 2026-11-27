# 配置 Gemini AI 翻译

[安装手册](INSTALLATION.md) · [故障排查](TROUBLESHOOTING.md) · [English](GEMINI_SETUP.en.md)

**Gemini AI** 直连 Google Gemini Developer API，设置页显示固定模型 **Gemini 3.5 Flash-Lite**（`gemini-3.5-flash-lite`）。

## 免费使用 Gemini API

按 Google 官方价格表（2026 年 11 月 27 日核对），**Gemini 3.5 Flash-Lite 标准请求的文本输入和输出在免费额度内均免费**。免费层按请求与 Token 限制提供服务，没有每月固定 10 美元的赠额。实际资格和配额以 Google 当时的政策及你的地区、模型和项目为准。[模型价格](https://ai.google.dev/gemini-api/docs/pricing#gemini-3.5-flash-lite) · [支持地区](https://ai.google.dev/gemini-api/docs/available-regions)

1. 登录 [Google AI Studio → Projects](https://aistudio.google.com/projects)，在 **Billing Tier** 栏确认要使用的项目是 **Free Tier**。若免费项目显示 **Set up billing**，初次体验可以保持免费设置。若显示 **Verification needed**，先按 Google 提示验证项目。[计费状态](https://ai.google.dev/gemini-api/docs/billing#verify-billing) · [项目验证](https://ai.google.dev/gemini-api/docs/verification)
2. 打开 [API Keys](https://aistudio.google.com/api-keys)，点 **Create API key**，选择刚确认的免费项目并复制 Key。创建免费项目的 Key 无需提前充值。Key 使用所属项目的配额。[Google API Key 指南](https://ai.google.dev/gemini-api/docs/api-key)
3. 在 [Rate limits](https://aistudio.google.com/rate-limit) 选同一个项目，查看该模型的每分钟请求数（RPM）、每分钟输入 Token 数（TPM）和每日请求数（RPD）等适用限制。在 [Usage](https://aistudio.google.com/usage) 查看实际用量。[官方速率限制说明](https://ai.google.dev/gemini-api/docs/rate-limits)

## 在 iPhone 保存 Key

1. 在 iPhone 主 App 的「设置中心 → AI 翻译 → 翻译引擎」选择 **Gemini AI**。
2. 将 Key 粘贴到「输入 Google AI Studio API Key」，点「保存 API Key」，核对状态为「已保存」。保存后清理剪贴板副本。Key 应留在本机钥匙串，避免写入源码、截图或共享文件。
3. 打开主 App 的「发送翻译」，用「你好」等公开短句点一次「翻译」。这笔请求会占用项目配额。

## 授权键盘并测试

1. 打开「允许键盘使用 Gemini Key」，并在 iOS 的键盘设置中为 AI翻译键盘开启「允许完全访问」。前者为键盘创建仅驻留此设备的共享钥匙串副本。
2. 在空白备忘录里切到 AI翻译键盘，输入公开短句，点「发送翻译」核对译文。再复制一条公开外语短句，用「接收翻译」查看中文译文。消息由你在宿主 App 自行发送。
3. 主 App 正常但键盘提示未授权时，检查前面的两个开关，并核对主 App 和键盘目标的 Keychain Sharing 配置。[中文安装手册](INSTALLATION.md)

## 排查和更换 Key

- **401 或 403** — 核对 Key、项目的 API 限制、模型权限和地区。
- **404** — 核对项目是否可用固定模型。
- **429** — 在 AI Studio 核对同一项目的速率限制和用量。碰到分钟限制时，降低频率或缩短原文，等限额恢复后重试；碰到每日限制时，等下一次每日配额重置。避免连续重试，也无需因一次 429 就充值。
- **超时** — 检查网络和服务状态。失败时保留原文，继续使用当前选定的引擎。

## 何时升级付费层

免费额度足够时可以继续使用。经常用完免费额度、需要更高调用上限或只在付费层提供的能力时，再考虑通过 **Set up billing** 开通计费。采用预付方案时按 AI Studio 要求充值，采用后付方案时按账单结算。启用付费层后，标准文本请求当前按每百万 Token **输入 0.30 美元、输出 2.50 美元**计价，输出价包含思考 Token。最终收费以 Google 的实时价格和实际用量为准。[计费与充值规则](https://ai.google.dev/gemini-api/docs/billing) · [模型价格](https://ai.google.dev/gemini-api/docs/pricing#gemini-3.5-flash-lite)

**隐私**。Google 的免费服务条款允许使用输入和输出改进产品，内容可能接受人工审查。付费服务条款注明输入和输出不会用于产品改进，但可能为安全及合规短期记录。在欧洲经济区、瑞士和英国，Google 对免费使用也适用付费服务的数据使用条款。请用公开短句测试，避免提交私人聊天或敏感信息。[Google 数据使用条款](https://ai.google.dev/gemini-api/terms#data-use-unpaid)

更换 Key 时，在 AI Studio 创建新 Key 并在同一输入框保存，按需重新确认键盘授权。关闭「允许键盘使用 Gemini Key」只删除键盘共享副本。「删除本机 Gemini Key」会删除本机两份副本。要使旧 Key 失效，请在 AI Studio 撤销。
