# AI 翻译键盘｜iPhone 中文 AI 翻译输入法

在聊天输入框直接用拼音或英文打字，发消息前翻成对方的语言；收到外语消息时，复制文字即可在键盘内查看中文译文。本项目开放源码，可用自己的 Apple Account 在 Mac 上编译并安装到 iPhone。

[从源码安装](docs/INSTALLATION.md) · [Apple 本地翻译](docs/APPLE_TRANSLATION.md) · [Gemini AI 配置](docs/GEMINI_SETUP.md) · [OpenAI 配置](docs/OPENAI_SETUP.md) · [English](README.en.md)

![在 iPhone 空白备忘录中拍摄的 AI 翻译键盘，包含翻译工具栏和字母键盘](docs/images/keyboard-on-device.png)

上图为 Build 107 的真机键盘。当前源码版本为 **0.8.4（Build 114）**。[更新记录](CHANGELOG.md)

## 打字和翻译

- **中文拼音、英文和 Emoji**。支持拼音候选、词频学习和英文联想，可切换数字、符号和 Emoji。输入邮箱用户名和 `@` 后，候选栏会提示常用邮箱域名。
- **发送翻译**。输入原文后点「发送翻译」，将草稿译成设置中的目标语言。键盘能确认输入框、原文和光标时才会就地替换，消息由你在聊天 App 里发送。
- **接收翻译**。复制外语消息，点「接收翻译」，按提示粘贴并查看中文译文。接收译文显示在键盘内。

## 选择翻译引擎

| 引擎 | 使用条件 | 模型或处理方式 |
| --- | --- | --- |
| Apple 本地翻译 | iOS 26 或以上，已安装系统支持的语言包 | 翻译在 iPhone 上完成，无需 API Key |
| Gemini AI | 自己的 Google AI Studio API Key；在键盘使用时另行授权 | 固定 Gemini 3.5 Flash-Lite，直连 Google Gemini Developer API |
| OpenAI | 自己的 OpenAI API 项目 Key；在键盘使用时另行授权 | 固定 GPT-6 Luna，直连 OpenAI Responses API |

在主 App「设置中心 → AI 翻译 → 翻译引擎」切换。云端引擎收到并校验完整译文后才显示结果。

## 从 GitHub 安装到 iPhone

主 App 和基础键盘支持 **iOS 17 或以上**。编译需要能运行 **Xcode 26.3** 或兼容更新版本的 Mac。

1. 克隆或下载源码，用 Xcode 打开 `AIChatTranslator.xcodeproj`。
2. 使用自己的 Apple Account 登录 Xcode，设置唯一的 Bundle ID 和 App Group，给主 App 与键盘扩展选择同一个签名团队。
3. 连接并解锁 iPhone，按提示启用「开发者模式」，在 Xcode 选择 `AIChatTranslator` 运行。
4. 在 iPhone「设置 → 通用 → 键盘 → 键盘 → 添加新键盘」添加「AI翻译键盘」，用地球键切换。使用键盘翻译或共享设置时，开启「允许完全访问」。

完整的签名、添加键盘和首次翻译步骤见[中文安装手册](docs/INSTALLATION.md)。

### 免费 Apple Account 的限制

免费 Personal Team 可用于个人真机安装。开发描述文件签发七天后到期，届时用同一个签名团队和 Bundle ID 在 Xcode 重新签名运行。Apple 另有设备和 App ID 数量限制。首次安装仍需核对主 App 与扩展的 App Groups 和 Keychain Sharing。[Apple 开发者账户说明](https://developer.apple.com/help/account/basics/about-your-developer-account/) · [iOS 能力列表](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)

## 配置自己的 API Key

**Gemini AI 支持免费 API 额度。** Google 当前将本项目固定使用的 **Gemini 3.5 Flash-Lite** 列入免费层，额度内文本输入和输出均免费。符合地区和项目资格的用户可在 Google AI Studio 免费创建自己的 Key，零预充值即可试用。[Gemini 官方价格](https://ai.google.dev/gemini-api/docs/pricing#gemini-3.5-flash-lite) · [免费层设置步骤](docs/GEMINI_SETUP.md#免费使用-gemini-api)

- 免费层有请求次数和 Token 限制，使用资格和额度取决于 Google 当时的政策、地区、模型和项目。在 AI Studio 查看你的实际额度。免费层不提供每月固定 10 美元的抵扣金。项目启用付费层后，可能按实际 API 用量扣费。[项目速率限制](https://aistudio.google.com/rate-limit) · [Gemini 计费](https://ai.google.dev/gemini-api/docs/billing)
- 免费和付费服务的数据使用条款有差别。免费层的输入与输出可能用于改进 Google 产品，并可能接受人工审查。首次测试请用公开短句，避免提交私人聊天或敏感信息。[Google 数据使用条款](https://ai.google.dev/gemini-api/terms#data-use-unpaid)

使用云端引擎时，在主 App 选择对应引擎，把本人账户创建的 Key 保存到钥匙串，再单独开启该引擎的键盘授权。应用源码不附带凭据。可先用「你好」在主 App 和空白备忘录分别试一次。[Gemini AI 配置](docs/GEMINI_SETUP.md) · [OpenAI 配置](docs/OPENAI_SETUP.md)

OpenAI API 与 ChatGPT 订阅独立计费。使用前请核对自己的 OpenAI 项目额度。[OpenAI API 价格](https://openai.com/api/pricing/)

## 常见问题

- **找不到键盘**。先打开主 App 一次，再到系统设置添加，用空白备忘录测试。
- **主 App 能翻译，键盘提示未授权**。核对 iOS 的「允许完全访问」和所选引擎的键盘授权；自行编译时也检查两个目标的共享权限。
- **原文没有被替换**。移动光标、改写原文或切换输入框后，需要重新确认当前草稿。无法确认时键盘会保留原文。
- **签名突然失效**。核对描述文件是否到期，再用原 Team 和 Bundle ID 从 Xcode 运行。

更多签名、粘贴和 API 错误说明见[故障排查](docs/TROUBLESHOOTING.md)。

## 隐私和开源许可

拼音、候选学习和邮箱联想在本机处理。键盘在你主动粘贴或接收时读取剪贴板；云端翻译会向所选服务发送你明确提交的文字。[安全与隐私](SECURITY.md)

项目原创代码采用 MIT 许可证。词库及第三方资源保留各自的署名与许可。[MIT 许可证原文](LICENSE) · [第三方依赖与许可说明](THIRD_PARTY_NOTICES.md)
