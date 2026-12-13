# Use your own Gemini API key

[简体中文](GEMINI_SETUP.md) · [Installation](INSTALLATION.en.md) · [Troubleshooting](TROUBLESHOOTING.en.md)

**Gemini AI** connects directly to Google’s Gemini Developer API. The default is **Gemini 3.5 Flash-Lite** (`gemini-3.5-flash-lite`) at MINIMAL thinking.

## Set up a Gemini API project

1. Open [Google AI Studio → Projects](https://aistudio.google.com/projects) and choose a project. Eligible Free Tier projects can use the default. Enable billing only for paid-tier access.
2. In [API Keys](https://aistudio.google.com/api-keys), create or select a key belonging to that same project. [API key guide](https://aistudio.google.com/docs/api-key)
3. Check the project’s consumption and applicable limits under [Usage](https://aistudio.google.com/usage) and [Rate limits](https://aistudio.google.com/rate-limit).

Flash-Lite’s paid Standard rates are **US$0.30 per million input tokens** and **US$2.50 per million output tokens**, including thinking. Carbon and Neon require paid access. Availability and quotas depend on the model, project and region. [Google pricing](https://aistudio.google.com/docs/pricing) · [Rate limits](https://aistudio.google.com/docs/rate-limits)

## Save the key on your iPhone

1. On your iPhone, open **设置中心 → AI 翻译 → 翻译引擎**, then select **Gemini AI**.
2. Paste the key into **输入 Google AI Studio API Key**, tap **保存 API Key** and check that **API Key** shows **已保存**. Keep the key out of shared files, screenshots and Git. Clear any clipboard copy after saving.
3. Open the app’s **发送翻译** tab, enter a public phrase such as `你好`, and tap **翻译**. The request counts against your project’s quota.

Tap **刷新模型列表** in Gemini settings to list compatible text models visible to your key. The selection applies to the next request. Choose **使用推荐模型** to return to Flash-Lite. Actual generation requires model access and available quota.

## Authorize and test the keyboard

1. In Gemini settings, turn on **允许键盘使用 Gemini Key**. This creates a device-only shared Keychain copy for the keyboard. Also enable **Allow Full Access** for the keyboard in iOS Settings.
2. In a blank Notes document, switch to **AI翻译键盘**, type a public phrase and tap **发送翻译**. Confirm the translated draft. For incoming text, copy a public sentence and use **接收翻译**. The keyboard leaves sending to the host app.
3. If the app works but the keyboard cannot read the key, confirm that both targets have the same shared Keychain group and check both permissions in step 1. See [Signing and capabilities](INSTALLATION.en.md#3-verify-app-groups-and-keychain-sharing).

## Handle errors and rotate keys

- **401 or 403** — Check the key, its project’s API restrictions, model access and region.
- **402** — Check the same billing account’s Prepay balance, payment posting and credit eligibility before retrying.
- **404** — Check that your project can use the selected model.
- **429** — Check the same project’s limits and usage. For a minute-based limit, decrease request frequency or shorten the text and wait for capacity to return. For a daily limit, wait for the daily reset before retrying.
- **Timeout** — Check the connection or service status. The app keeps the original text and stays on the selected engine.

**Privacy.** Data-use rules differ for free and paid services. Google’s paid-service terms say it does not use input and output for product improvement. It may retain data briefly for safety and legal obligations. Use public text for testing. [Google’s paid-service data terms](https://aistudio.google.com/docs/terms#paid-services)

To rotate a key, create a replacement in AI Studio, save it in the same field and confirm keyboard access if needed. Revoke the old key in AI Studio. To remove keyboard access only, turn off **允许键盘使用 Gemini Key**. **删除本机 Gemini Key** removes both local copies. Revoke it in AI Studio to invalidate the key itself.
