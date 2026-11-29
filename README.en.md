# AI Translate Keyboard for iOS

A custom iPhone keyboard for typing and translating in the same text field. Type with Chinese Pinyin or English, switch to numbers, punctuation or emoji, and translate a draft before you send it. You can also translate text you copied from an incoming message.

[简体中文](README.md) · [Install from source](docs/INSTALLATION.en.md) · [OpenAI setup](docs/OPENAI_SETUP.en.md) · [Gemini setup](docs/GEMINI_SETUP.en.md) · [Troubleshooting](docs/TROUBLESHOOTING.en.md)

![AI Translate Keyboard in a blank Notes document on an iPhone, showing the translation toolbar and alphabetic key grid](docs/images/keyboard-on-device.png)

**Current source version** 0.8.4 (Build 114). Choose Apple local translation, Gemini AI, or OpenAI. The two cloud engines use your own API keys and fixed models. See the [changelog](CHANGELOG.md).

The screenshot shows the keyboard running Build 107. The email-domain suggestion ribbon introduced in Build 108 appears after you type an address name followed by `@`.

## What you can do

- Type Chinese with local Pinyin and choose candidates, or switch to English with one-shot and locked Shift states.
- Use number, symbol and emoji pages. Common email domains appear in the existing candidate ribbon when the caret is immediately after a valid local part and `@`.
- Translate an outgoing draft to a selected language. Inline replacement requires confirmation of the text and insertion point. The app preserves the draft when it cannot safely replace it.
- Use the keyboard’s **接收翻译** (Receive translation) for text you explicitly copy, with automatic source-language detection and Chinese output. The host app still controls sending.

## Requirements

- A Mac that can run Xcode 26.3, or a newer version that supports the selected iPhone and SDK.
- An iPhone running iOS 17 or later for the host app and basic keyboard. Apple’s local translation path and language management require iOS 26 or later and installed language packs.
- Your own Apple Account and a signing team for deployment to your iPhone. Apple currently lists App Groups and Keychain Sharing for registered free developer accounts. A free Personal Team’s provisioning profiles expire after seven days. The setup guide explains the capability and device checks. [Apple account overview](https://developer.apple.com/help/account/basics/about-your-developer-account/) · [iOS capabilities](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)

## Quick start

1. Open `AIChatTranslator.xcodeproj` in Xcode.
2. Set your own bundle and App Group identifiers, then select the same signing team for `AIChatTranslator` and `AITranslateKeyboard`. Verify both targets have the same App Group and the expected shared Keychain group.
3. Pair and unlock your iPhone, enable Developer Mode if prompted, and run the `AIChatTranslator` scheme on it from Xcode.
4. On the iPhone, go to **Settings → General → Keyboard → Keyboards → Add New Keyboard** and add **AI翻译键盘**. Use the globe key to switch to it in Notes. Enable **Allow Full Access** for keyboard translation and its shared settings. Basic local typing can be checked without it.
5. In the app, open **设置中心** (Settings) and select a provider. Use your own credentials or choose Apple local translation on an eligible iPhone. See the [step-by-step installation guide](docs/INSTALLATION.en.md) for exact labels and checks.

## Translation engines

| Engine | Setup | Cost and privacy |
| --- | --- | --- |
| Apple local translation | Prepare the required language packs in **本地语言管理** on iOS 26 or later | The translation runs on the device. Language-pack downloads may need internet access. |
| OpenAI | In **设置中心**, save a key from your own OpenAI project and grant keyboard access separately. Uses **GPT-6 Luna** | Explicit translations use the Responses API. Usage is billed or limited independently of ChatGPT subscriptions. |
| Gemini AI | Save your own Google AI Studio key and authorize the keyboard. Uses **Gemini 3.5 Flash-Lite** | Eligible projects can try Gemini Developer API with free input and output within quota. |

The project ships without credentials. Each cloud translation waits for the complete response from the selected API before displaying the result. The keyboard does not switch to another cloud provider on failure. [OpenAI pricing](https://openai.com/api/pricing/) · [Gemini Developer API pricing](https://ai.google.dev/gemini-api/docs/pricing)

## Try Gemini with the Free Tier

Google lists **Gemini 3.5 Flash-Lite** text input and output as free within the Free Tier quota. Eligible users can create a key in Google AI Studio and try the app without prepaying. Request and token limits depend on Google’s current policy, region, model and project. The Free Tier does not grant a fixed $10 each month. Paid projects can incur usage charges. Free-tier submissions may be used for product improvement and reviewed, subject to Google’s data terms. Use public text for the first test. OpenAI API billing is separate from ChatGPT subscriptions. [Gemini model pricing](https://ai.google.dev/gemini-api/docs/pricing#gemini-3.5-flash-lite) · [Free Tier setup](docs/GEMINI_SETUP.en.md#use-the-gemini-api-for-free) · [Google data terms](https://ai.google.dev/gemini-api/terms#data-use-unpaid)

## Privacy and common problems

Pinyin input and candidate learning remain on the device. Clipboard reads occur through an explicit paste or receive action and may show an iOS permission prompt. Cloud providers get the text you submit for translation. Use a non-sensitive test sentence first. [Security and data handling (Chinese)](SECURITY.md)

- If signing fails, check both targets’ Team, bundle IDs and shared entitlements. A Personal Team install may need to be signed and run again after its profile expires.
- If the keyboard is absent, launch the app once, add the keyboard in iOS Settings, and test in a normal Notes field.
- If a translation fails, confirm the selected provider is configured and allowed for the keyboard. Keep app, extension and server error information separate when diagnosing it. [Troubleshooting](docs/TROUBLESHOOTING.en.md)
