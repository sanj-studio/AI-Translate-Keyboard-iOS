# 从零安装 AI 翻译键盘到自己的 iPhone

[English](INSTALLATION.md) · [返回中文首页](../README.zh-CN.md)

先完成本地编译与基本输入，再配置所需的翻译服务。首次编译无需填写 OpenAI Key 或 Firebase 配置。

## 1. 安装 Xcode 和克隆仓库

1. 在 Mac 安装 Xcode 26.3，或支持自己设备系统版本的更新版 Xcode。首次打开 Xcode 时，按提示安装 iOS 平台支持。[Xcode 支持情况](https://developer.apple.com/support/xcode/)
2. 在终端进入你用于开发的目录，执行以下命令。

   ```sh
   git clone https://github.com/sanj-labs/AI-Translate-Keyboard-iOS.git
   cd AI-Translate-Keyboard-iOS
   open AIChatTranslator.xcodeproj
   ```

3. 等待 Swift Package Manager 解析依赖。必要时使用 **File → Packages → Resolve Package Versions**。运行时选择共享 Scheme **AIChatTranslator**。只需打开外层 `.xcodeproj`。

## 2. 配置自己的 Bundle ID 和 Team

1. 打开 **Xcode → Settings → Accounts**。部分版本将此项命名为 **Apple Accounts**。用自己的 Apple Account 登录，按提示接受开发者协议。
2. 在左侧点击蓝色工程图标，选择 **PROJECT → AIChatTranslator → Build Settings**，切换到 **All**，在 **User-Defined** 查找下列两个设置。给 Debug 和 Release 都设置同样的值。请将示例改为自己团队可注册的唯一标识。

   | 构建设置 | 示例 |
   | --- | --- |
   | `AICT_APP_BUNDLE_ID` | `com.example.reader.aitranslate` |
   | `AICT_APP_GROUP_ID` | `group.com.example.reader.aitranslate` |

3. 在 **TARGETS** 下检查两项。主 App **AIChatTranslator** 的 Bundle ID 应为 `com.example.reader.aitranslate`，扩展 **AITranslateKeyboard** 应为 `com.example.reader.aitranslate.keyboard`。扩展标识由工程自动加 `.keyboard`。在各 Target 的 **General → Identity → Bundle Identifier** 或 **Build Settings** 确认最终值，遇到仍显示示例值的情况时检查是否有 Target 单独覆盖了工程设置。
4. 分别进入两个 Target 的 **Signing & Capabilities**，勾选 **Automatically manage signing**，Debug 和 Release 均选择同一个 Team。等待 Xcode 创建或下载证书和匹配的描述文件。

## 3. 核对 App Groups 和 Keychain Sharing

- 两个 Target 的 **Signing & Capabilities → App Groups** 都要勾选你刚才设置的同一个 `group.…`。若面板里缺少能力，用 **+ Capability** 添加。若列表没有该组，用 Xcode 创建组，或在团队有权限时到 Apple **Certificates, Identifiers & Profiles** 注册，再刷新 Xcode 并在两个 Target 都勾选。
- 在 **Keychain Sharing** 检查每个 Target 自己的私有访问组，以及两者共同使用的共享访问组。配置在 [Config/App.entitlements](../Config/App.entitlements) 和 [Config/Keyboard.entitlements](../Config/Keyboard.entitlements)。Xcode 会用 `$(AppIdentifierPrefix)` 展开签名所需前缀。构建设置 `AICT_KEYCHAIN_PREFIX` 默认使用 Team ID 加英文句点。旧 App ID 的 App Identifier Prefix 如与 Team ID 不同，两个配置都要填真实共同前缀，并保留末尾句点。实际签名后的共享 Keychain 条目两边应完全相同，私有条目分别按各自 Bundle ID 区分。App Groups 条目本身直接使用 `group.…`。
- 主 App 的偏好、键盘侧设置等依赖共享容器。OpenAI 的共享 Keychain 副本只在你明确授权键盘后创建。签名失败应修正组、标识及 Team，完整翻译功能依赖这些权限。[配置 App Groups](https://developer.apple.com/documentation/xcode/configuring-app-groups) · [共享 Keychain 项](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps)

### 免费账户能做到什么

Apple 官方 iOS 能力表目前在免费 Apple Developer 一栏列出 **App Groups** 和 **Keychain Sharing**。**App Attest** 仅列于付费计划，而且 iOS 键盘扩展不能用它生成密钥。Gemini 默认设备认证路径需要你所在 Apple Team 自己的 DeviceCheck 服务端密钥。免费账户可查看 [Gemini Debug Provider 指南](GEMINI_SETUP.md) 中的本地开发路径，Gemini 的云端认证与 iOS App 的签名安装是两项独立的检查。[Apple 官方能力表](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)

**免费 Personal Team 描述文件从签发起七天到期**。到期后保持同一 Team 和 Bundle ID，从 Xcode 重新编译、签名并运行。Apple 还对注册设备和 App ID 施加配额。本次以公开源码编译，并用现有七天 Personal Team 描述文件完成主 App 和键盘签名。两份实际签名均符合 App Groups 和 Keychain Sharing 权限。使用另一免费账户生成新描述文件、安装到 iPhone 以及执行真实云端请求均为 **NOT_TESTED**。[Apple Personal Team 规则](https://developer.apple.com/help/account/basics/about-your-developer-account/)

## 4. 真机编译、安装及添加键盘

1. 解锁 iPhone，连接 Mac，并按提示确认「信任此电脑」。在 Xcode 的 **Window → Devices and Simulators** 或 **Device Hub** 等待设备配对完成。
2. 若 Xcode 要求启用「开发者模式」，打开 iPhone 的「设置 → 隐私与安全性 → 开发者模式」，启用后按提示重启，解锁后再次确认。首次配对开始前看不到此项目可能是正常情况。[Apple 开发者模式指南](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
3. 在 Xcode 将 Scheme 设为 **AIChatTranslator**，运行目标选自己的 iPhone，点击 **Run**（⌘R）。Xcode 会同时编译主 App 和嵌入的键盘扩展。安装后打开主 App 一次。
4. 去 iPhone「设置 → 通用 → 键盘 → 键盘 → 添加新键盘」，选择「AI翻译键盘」。需要键盘翻译和共享设置时，点该键盘，打开「允许完全访问」。主 App「设置中心 → 键盘启用与接收翻译」也带系统设置快捷入口。
5. 打开空白备忘录，长按地球键选择「AI翻译键盘」。中文状态输入 `nihao`，选择「你好」。再试中英文切换、数字页及符号页。

## 5. 首次发送和接收翻译

1. 在主 App「设置中心 → AI 翻译 → 翻译引擎」选择和配置所需服务。iOS 26 或以上可以选「Apple 本地翻译」，在「本地语言管理」下载语言包。也可用自己的账号配置 [OpenAI](OPENAI_SETUP.md) 或 [Gemini](GEMINI_SETUP.md)。
2. 在「设置中心 → 键盘 → 译文语言」选英语等目标语言。先用主 App 的「发送翻译」页输入「你好」并点击「翻译」，确认结果和引擎名称。
3. 在空白备忘录或安全测试草稿中切换到 AI 键盘，输入「你好」，选定拼音候选，点击「发送翻译」。若出现结果确认，先核对后再采用。原位替换要求输入框、原文及光标保持可确认。发送翻译和接收翻译按钮都不会自动提交聊天消息。
4. 复制公开样本 `Good morning`。打开可编辑输入框，切换到 AI 键盘并点击「接收翻译」。按 iOS 提示允许粘贴，或使用右侧「粘贴」及「翻译」。确认收到中文译文，聊天输入框中的原内容保持不变。

## 开发者离线验证

```sh
swift test
xcodebuild -project AIChatTranslator.xcodeproj -scheme AIChatTranslator \
  -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

这一组命令分别检查 Swift 核心逻辑及不带签名的 iOS 构建。完整真机安装依赖前面的个人 Team、权限和 Xcode Run 步骤。遇到问题先看[故障排查](TROUBLESHOOTING.md)。
