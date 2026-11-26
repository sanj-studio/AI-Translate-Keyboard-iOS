# Troubleshooting

[Installation](INSTALLATION.md) · [OpenAI](OPENAI_SETUP.md) · [Gemini](GEMINI_SETUP.md) · [Security](../SECURITY.md)

Use a blank Notes document and a short public phrase while troubleshooting. Verify local typing first, then the selected provider in the host app, then the same provider from the keyboard.

| Symptom | What to do |
| --- | --- |
| Xcode says a bundle ID is already taken | Set a unique `AICT_APP_BUNDLE_ID` for your team in the project’s Debug and Release Build Settings. Verify the main app resolves to that ID and the keyboard to the same ID plus `.keyboard`. |
| Xcode cannot create a profile or says an entitlement is missing | Sign in with your Apple Account, select the same Team in both targets, turn on Automatic Signing and register the actual App Group. Check each target’s profile covers its bundle ID and entitlements. See [Signing and capabilities](INSTALLATION.md#3-verify-app-groups-and-keychain-sharing). |
| The app was previously working and now fails to open | Check profile expiry. Personal Team profiles are valid for seven days after issuance. Connect the iPhone and run the same scheme with the same signing team and IDs to renew it. |
| The device does not appear in Xcode | Unlock the iPhone, check the data cable, accept Trust, and inspect **Window → Devices and Simulators** or **Device Hub**. Enable Developer Mode and restart if requested. Make sure Xcode supports the iPhone’s iOS version. |
| The custom keyboard is missing | Launch the app, then add **AI翻译键盘** under **Settings → General → Keyboard → Keyboards**. Switch using the globe key in a Notes field. iOS uses its own keyboard for secure fields and some special input types. Host apps can also disallow third-party keyboards. |
| Typing works but keyboard translation or Paste is disabled | Open the keyboard’s iPhone settings and enable **Allow Full Access**. Select a configured provider in the app. For OpenAI also turn on its separate keyboard access switch. Clipboard access can show an additional iOS prompt. |
| App and keyboard disagree on selected provider or language | Confirm the same App Group in both signatures and the same project-level `AICT_APP_GROUP_ID`. Check for a stale Team or bundle override. Keep the two targets installed together. |
| An OpenAI test works in the app but the keyboard cannot read its key | Turn on **允许 AI翻译键盘使用此 Key** again after replacing a key. Verify that both targets’ signed Keychain Sharing entitlements contain the same prefixed shared group. For an older App ID whose App Identifier Prefix differs from the Team ID, verify `AICT_KEYCHAIN_PREFIX` has the actual common prefix followed by a period. |
| Pinyin appears as Latin letters or lacks a candidate | Switch to Chinese mode and check that Chinese Shift is off. Confirm an active candidate before opening translation, or use the displayed raw spelling action if you intend to insert Latin text. The feature requires the bundled Pinyin resources. |
| Email suggestions do not show | In a text field with a stable caret, try `a@`. A lone `@`, an already completed domain, a selection or unconfirmed Pinyin does not qualify. Switch away from a number or symbol overlay only if needed to put the caret back in the same field. |
| Sending translation keeps the original text | The keyboard could not confirm the replacement range or cursor, or the host changed during the request. Verify the original input field and end the existing selection or composition if needed. When offered, translate the visible text or copy the retained translation and paste it yourself. The source remains intact. |
| Receive translation cannot read the clipboard | Copy plain text, open **接收翻译**, and tap **粘贴** or grant the iOS paste prompt. Confirm that the original is present before tapping **翻译**. |
| Gemini fails to initialize | Verify the two independently downloaded `GoogleService-Info.plist` files, their exact Bundle IDs and their one-target membership. Confirm the two APIs and App Check registration in your own project. See [Gemini setup](GEMINI_SETUP.md). |
| Cloud requests fail with 401, 403, 429 or time out | Check provider credentials, project access, model, billing and network separately. A 429 can reflect a rate limit or a quota. Timeouts can be due to the network or service. Preserve the draft and try one public phrase after resolving the issue. |
| Apple local translation is unavailable | This path needs iOS 26 or later and an installed compatible language pair. Open **设置中心 → 本地语言管理**, select the language packs and wait for them to finish installing before trying again. |
| Swift Package Manager cannot fetch dependencies | Check the Mac’s network and GitHub access. Try **File → Packages → Resolve Package Versions**. Keep the repository’s pinned versions unless you are deliberately testing a dependency update. |

When reporting a bug, include the build, iOS and Xcode versions, the selected provider and model, the exact error code and whether it occurs in the host app, keyboard or both. Use only public sample text. Strip credentials, project identifiers, device IDs and chats from logs or screenshots before sharing them.
