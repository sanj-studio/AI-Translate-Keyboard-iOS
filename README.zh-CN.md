# AI 翻译键盘 · iOS

在 iPhone 的同一个输入框中打字和翻译。可以用中文拼音、英文、数字、符号和 Emoji 编写草稿，翻译后由你决定是否发送。收到外语消息时，可复制所需文字，通过键盘翻译成中文。

[English](README.md) · [中文安装手册](docs/INSTALLATION.zh-CN.md) · [OpenAI 配置](docs/OPENAI_SETUP.md) · [Gemini 配置](docs/GEMINI_SETUP.md) · [故障排查](docs/TROUBLESHOOTING.md)

![AI 翻译键盘在 iPhone 空白备忘录中的实际画面，显示翻译工具栏及字母键区](docs/images/keyboard-on-device.png)

**当前源码版本** 0.8.4（Build 109）。快速切回 App 时，点一次工具栏粘贴即可在同次操作内重新检查输入框状态。详见[更新记录](CHANGELOG.md)。

图为 Build 107 真机键盘。Build 108 加入了邮箱候选，输入邮箱用户名及 `@` 后，原候选栏会显示常用域名。

## 功能

- 本地中文拼音候选及词频学习。英文 Shift 支持一次大写及锁定大写，并可切换数字、符号和 Emoji 页面。
- 输入地址用户名及 `@` 后，可从横向候选栏选择域名。光标或输入内容改变后，旧候选会失效。
- 使用「发送翻译」把准备发送的文字译为在设置中选择的语言。只有输入框、光标及安全边界符合要求时才能就地替换。否则保留原文，由你核对结果或重新操作。
- 复制外语消息后使用「接收翻译」，自动识别原文并翻成中文。译文不会替你发送消息。

## 系统要求

- 能运行 Xcode 26.3 的 Mac，或能支持你所用 iPhone 与 SDK 的更新版 Xcode。
- 主 App 和基本键盘的最低部署版本为 iOS 17。「Apple 本地翻译」及语言包管理需要 iOS 26 或以上，以及支持并安装对应语言包。
- 自己的 Apple Account，以及可在 Xcode 中用于真机签名的 Team。Apple 当前在免费 Apple Developer 一栏列出 App Groups 和 Keychain Sharing。免费 Personal Team 描述文件自签发起七天到期，到期需重新签名安装。配置及核对方法见安装手册。[Apple 账户说明](https://developer.apple.com/help/account/basics/about-your-developer-account/) · [iOS 能力列表](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)

## 快速安装

1. 下载源码并在 Xcode 打开 `AIChatTranslator.xcodeproj`，等待 Swift Package Manager 解析固定版本的依赖。
2. 设置自己的 Bundle ID 根值及 App Group。主 App `AIChatTranslator` 和扩展 `AITranslateKeyboard` 选择同一 Team，核对两个 Target 的 App Groups 和 Keychain Sharing。
3. 将 iPhone 与 Mac 配对，按提示启用「开发者模式」。在 Xcode 将 Scheme 设为 `AIChatTranslator`，选中自己的 iPhone，执行 Run。
4. iPhone 上打开「设置 → 通用 → 键盘 → 键盘 → 添加新键盘」，添加「AI翻译键盘」。用地球键在空白备忘录试打字。需要键盘翻译或共享设置时，再开启「允许完全访问」。
5. 在主 App 的「设置中心」选择引擎，使用自己的凭据配置云服务，或在支持的系统选择 Apple 本地翻译。具体按钮及检查顺序见[完整中文安装手册](docs/INSTALLATION.zh-CN.md)。

## 翻译方式与费用

| 引擎 | 如何准备 | 流量及费用 |
| --- | --- | --- |
| Apple 本地翻译 | iOS 26 或以上，在「本地语言管理」中准备语言包 | 译文由设备生成。语言包下载可能联网。 |
| OpenAI | 在自己的 OpenAI API 项目创建 Key，在「设置中心」保存、选择可用模型，并单独授权键盘读取 | 主动提交的文本交给 OpenAI Responses API。API 的计费和额度与 ChatGPT 订阅分开。 |
| Gemini | 在自己的 Firebase 项目注册主 App 和键盘扩展、分别加入配置文件、开启 AI Logic、配置 App Check | 通过 Firebase AI Logic 使用 Gemini Developer API。免费层资格、地区范围、额度和费用取决于你的项目和模型。 |

源码不含 API 密钥或 Firebase 项目配置。Firebase 未配置时，仍可以使用本地输入及已经配置的 OpenAI。翻译失败不会自动改用另一个云服务。[OpenAI API 价格](https://openai.com/api/pricing/) · [Firebase AI Logic 价格](https://firebase.google.com/docs/ai-logic/pricing)

## 隐私与常见问题

拼音输入和候选学习保存在本机。只有主动选择粘贴或接收操作时才会读取剪贴板，iOS 可能弹出授权提示。使用云翻译时，发送给引擎的是你主动提交的文本。首次测试建议用「你好」等公开短句。[安全与数据说明](SECURITY.md)

- **签名报错**：核对两个 Target 的 Team、Bundle ID 及共享权限。免费 Personal Team 过期后，在同一设备上重新编译运行。
- **找不到键盘**：先打开主 App，再到系统键盘设置添加它。使用普通备忘录输入框测试。
- **引擎连不上**：检查设置里的所选引擎、键盘授权、网络和服务配置。把主 App 和键盘报错分开记录。[完整故障排查](docs/TROUBLESHOOTING.md)
