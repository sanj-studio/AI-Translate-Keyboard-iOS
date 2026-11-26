# Install AI Translate Keyboard on your own iPhone

[简体中文](INSTALLATION.zh-CN.md) · [Back to README](../README.md)

The app and keyboard have Chinese UI labels. This guide shows the labels to look for. The first build below needs no OpenAI or Firebase credentials.

## 1. Install Xcode and open the project

1. Install Xcode 26.3 or a newer version that supports your iPhone’s iOS version. Open Xcode and install the iOS platform support if requested. [Xcode support](https://developer.apple.com/support/xcode/)
2. Open Terminal, select your development folder, and clone the repository.

   ```sh
   git clone https://github.com/sanj-labs/AI-Translate-Keyboard-iOS.git
   cd AI-Translate-Keyboard-iOS
   open AIChatTranslator.xcodeproj
   ```

3. Let Swift Package Manager resolve the dependencies. If necessary, use **File → Packages → Resolve Package Versions**. The shared scheme to run is **AIChatTranslator**. You don’t need to open the internal `.xcworkspace` nested inside the project bundle.

## 2. Set your bundle IDs and signing team

1. In **Xcode → Settings → Accounts** (named **Apple Accounts** in some releases), sign in with your own Apple Account. Accept any required Apple developer agreement.
2. Select the blue **AIChatTranslator** project icon. Under **PROJECT → AIChatTranslator → Build Settings**, show **All** settings, then find `AICT_APP_BUNDLE_ID` and `AICT_APP_GROUP_ID` under **User-Defined**. Set both for Debug and Release. Choose values unique to your team. For example:

   | Setting | Example |
   | --- | --- |
   | `AICT_APP_BUNDLE_ID` | `com.example.reader.aitranslate` |
   | `AICT_APP_GROUP_ID` | `group.com.example.reader.aitranslate` |

3. Under **TARGETS**, inspect both build products. **AIChatTranslator** should resolve to `com.example.reader.aitranslate`; **AITranslateKeyboard** should resolve to `com.example.reader.aitranslate.keyboard`. The project derives the extension ID from the root. If **General → Identity → Bundle Identifier** still shows the example shipped with the repository, inspect the project settings and remove accidental target-level overrides.
4. Select **Signing & Capabilities** separately in both targets. Check **Automatically manage signing** and select the same Team for both, in Debug and Release. Let Xcode create or fetch the development certificate and matching provisioning profiles.

## 3. Verify App Groups and Keychain Sharing

- In **Signing & Capabilities → App Groups**, select the same registered `group.…` value for both targets. Use **+ Capability** if the section is absent. If your group is missing, register it via the group control in Xcode or via **Certificates, Identifiers & Profiles** if your role has access. Refresh the list and select the group in both targets.
- In **Keychain Sharing**, confirm each target’s own private access group and the shared group. The template entitlements are [Config/App.entitlements](../Config/App.entitlements) and [Config/Keyboard.entitlements](../Config/Keyboard.entitlements). Xcode prefixes these Keychain groups using `$(AppIdentifierPrefix)`. Both signed products must have the same prefixed shared Keychain value. The build setting `AICT_KEYCHAIN_PREFIX` defaults to your Team ID plus a period. If an older App ID uses a different App Identifier Prefix, set this value for both configurations to the actual shared prefix plus a period. The private group differs because it contains that target’s own bundle identifier. The App Groups entitlement itself contains the unprefixed `group.…` value.
- These settings let the app and the keyboard read the same settings. An OpenAI key is copied into the shared Keychain group only after you grant keyboard access in the app. Recover from provisioning errors by fixing the identifier, team or capability in Xcode. Keep the capabilities enabled for the full translation flow. [Configure App Groups](https://developer.apple.com/documentation/xcode/configuring-app-groups) · [Share Keychain items](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps)

### Free Personal Team

Apple lists **App Groups** and **Keychain Sharing** as available in iOS for registered free developers. **App Attest** requires paid program membership, and the iOS keyboard extension cannot use App Attest. **DeviceCheck** for the standard Gemini configuration needs an Apple-issued DeviceCheck server key for your team; the capability listing for App Groups and Keychain Sharing does not give you that key. The [Gemini guide](GEMINI_SETUP.md) has a separate Debug Provider workflow for local development. [Apple’s current iOS capability list](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)

Personal Team development profiles expire **seven days after issuance**. Run the scheme again from Xcode to re-sign and re-install with the same bundle IDs and team. Apple also applies device and App ID quotas. The app and keyboard from this clean source were signed locally with existing seven-day Personal Team profiles. Both signed bundles matched their App Groups and Keychain Sharing entitlements. Creating new profiles with a different free account, installing on an iPhone, and making live provider requests from this checkout were **NOT_TESTED**. [Apple’s Personal Team rules](https://developer.apple.com/help/account/basics/about-your-developer-account/)

## 4. Install and turn on the keyboard

1. Connect your unlocked iPhone and confirm **Trust This Computer** if prompted. In Xcode, open **Window → Devices and Simulators** (or **Device Hub**), wait for pairing, and select your iPhone in the run destination menu.
2. If required, open **Settings → Privacy & Security → Developer Mode** on the iPhone, switch it on, restart, and confirm the prompt after unlocking. Developer Mode may only appear after pairing starts. [Apple’s Developer Mode instructions](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
3. Select scheme **AIChatTranslator** and press **Run** (⌘R). This installs the app and its embedded `AITranslateKeyboard` extension. Launch the app once. If Xcode reports a trust or signature error, follow its prompt and see [Troubleshooting](TROUBLESHOOTING.md).
4. On the iPhone, go to **Settings → General → Keyboard → Keyboards → Add New Keyboard**. Select **AI翻译键盘**. To enable translation and shared settings, select it from the keyboard list and enable **Allow Full Access**. The app also has a settings shortcut under **设置中心 → 键盘启用与接收翻译**.
5. In a blank Notes document, switch to **AI翻译键盘** via the globe key. Confirm that typing `nihao` in Chinese mode offers **你好**, and that English, number and symbol pages switch normally.

## 5. Test outgoing and incoming translation

1. Open **设置中心 → AI 翻译 → 翻译引擎**. Choose **Apple 本地翻译** and prepare supported language packs through **本地语言管理**, or configure [OpenAI](OPENAI_SETUP.md) or [Gemini](GEMINI_SETUP.md) using your own account. Under **键盘 → 译文语言**, set a target such as English.
2. Start with the app’s **发送翻译** tab. Enter `你好`, tap **翻译**, then check the preview and displayed engine.
3. In Notes or a safe chat draft, switch to the keyboard, confirm any Pinyin candidate, and tap **发送翻译**. Check the result. If prompted to use a result, review it before accepting. Safe replacement is bound to the original field and caret. The translation buttons never submit the host app’s message.
4. Copy a public test phrase such as `Good morning`. Open an editable field, switch to the keyboard and select **接收翻译**. Follow the paste prompt or tap **粘贴**, then **翻译** if requested. Check that the Chinese result appears and the host field stays intact.

## Offline checks

```sh
swift test
xcodebuild -project AIChatTranslator.xcodeproj -scheme AIChatTranslator \
  -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

These commands check the Swift core and unsigned iOS assembly. A signed iPhone build with the full entitlements requires your own identity and the Xcode Run steps above.
