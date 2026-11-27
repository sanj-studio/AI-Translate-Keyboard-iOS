# Use your own Gemini API key

[简体中文](GEMINI_SETUP.md) · [Installation](INSTALLATION.en.md) · [Troubleshooting](TROUBLESHOOTING.en.md)

**Gemini AI** connects directly to Google’s Gemini Developer API. The Settings page shows the fixed model **Gemini 3.5 Flash-Lite** (`gemini-3.5-flash-lite`).

## Create and save a key

1. Open [Google AI Studio → API Keys](https://aistudio.google.com/apikey) and sign in with your own Google account. Create a key in a project you control. Check the project’s usage limits, region and billing before trying the API. [API key guide](https://ai.google.dev/gemini-api/docs/api-key) · [Regions](https://ai.google.dev/gemini-api/docs/available-regions) · [Rate limits](https://ai.google.dev/gemini-api/docs/rate-limits) · [Pricing](https://ai.google.dev/gemini-api/docs/pricing)
2. On your iPhone, open **设置中心 → AI 翻译 → 翻译引擎**, then select **Gemini AI**.
3. Paste the key into **输入 Google AI Studio API Key**, tap **保存 API Key** and check that **API Key** shows **已保存**. Keep the key out of shared files, screenshots and Git. Clear any clipboard copy after saving.
4. Open the app’s **发送翻译** tab, enter a public phrase such as `你好`, and tap **翻译**. A request can count against your project’s quota. See [Google’s terms](https://ai.google.dev/gemini-api/terms) for how submitted content may be handled on different plans.

## Authorize and test the keyboard

1. In Gemini settings, turn on **允许键盘使用 Gemini Key**. This creates a device-only shared Keychain copy for the keyboard. Also enable **Allow Full Access** for the keyboard in iOS Settings.
2. In a blank Notes document, switch to **AI翻译键盘**, type a public phrase and tap **发送翻译**. Confirm the translated draft. For incoming text, copy a public sentence and use **接收翻译**. The keyboard leaves sending to the host app.
3. If the app works but the keyboard cannot read the key, confirm that both targets have the same shared Keychain group and check both permissions in step 1. See [Signing and capabilities](INSTALLATION.en.md#3-verify-app-groups-and-keychain-sharing).

## Handle errors and rotate keys

- **401 or 403** — Check the key, its project’s API restrictions, model access and region.
- **404** — Check that your project can use the fixed model.
- **429** — Review your project’s rate limits, remaining quota and billing. Retry manually after the cause is resolved.
- **Timeout** — Check the connection or service status. The app keeps the original text and stays on the selected engine.

To rotate a key, create a replacement in AI Studio, save it in the same field and confirm keyboard access if needed. Revoke the old key in AI Studio. To remove keyboard access only, turn off **允许键盘使用 Gemini Key**. **删除本机 Gemini Key** removes both local copies. Revoke it in AI Studio to invalidate the key itself.
