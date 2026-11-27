# Use your own Gemini API key

[简体中文](GEMINI_SETUP.md) · [Installation](INSTALLATION.en.md) · [Troubleshooting](TROUBLESHOOTING.en.md)

**Gemini AI** connects directly to Google’s Gemini Developer API. The Settings page shows the fixed model **Gemini 3.5 Flash-Lite** (`gemini-3.5-flash-lite`).

## Use the Gemini API for free

Google’s pricing, checked November 27, 2026, lists **Gemini 3.5 Flash-Lite** standard text input and output as free within quota. Availability and limits depend on Google’s current policy, region, model and project. The Free Tier provides request and token quotas with no fixed $10 monthly credit. [Model pricing](https://ai.google.dev/gemini-api/docs/pricing#gemini-3.5-flash-lite) · [Supported regions](https://ai.google.dev/gemini-api/docs/available-regions)

1. In [Google AI Studio → Projects](https://aistudio.google.com/projects), check that **Billing Tier** shows **Free Tier** for the project. If Google asks you to verify the project, follow its verification steps. [Billing status](https://ai.google.dev/gemini-api/docs/billing#verify-billing) · [Project verification](https://ai.google.dev/gemini-api/docs/verification)
2. Open [API Keys](https://aistudio.google.com/api-keys), click **Create API key**, and select that Free Tier project. Copy the key. You can create a key for an eligible Free Tier project without prepaying. [API key guide](https://ai.google.dev/gemini-api/docs/api-key)
3. In [Rate limits](https://aistudio.google.com/rate-limit), select the same project and review applicable limits such as requests per minute, input tokens per minute and requests per day. Check actual consumption in [Usage](https://aistudio.google.com/usage). [Official rate-limit guide](https://ai.google.dev/gemini-api/docs/rate-limits)

## Save the key on your iPhone

1. On your iPhone, open **设置中心 → AI 翻译 → 翻译引擎**, then select **Gemini AI**.
2. Paste the key into **输入 Google AI Studio API Key**, tap **保存 API Key** and check that **API Key** shows **已保存**. Keep the key out of shared files, screenshots and Git. Clear any clipboard copy after saving.
3. Open the app’s **发送翻译** tab, enter a public phrase such as `你好`, and tap **翻译**. The request counts against your project’s quota.

## Authorize and test the keyboard

1. In Gemini settings, turn on **允许键盘使用 Gemini Key**. This creates a device-only shared Keychain copy for the keyboard. Also enable **Allow Full Access** for the keyboard in iOS Settings.
2. In a blank Notes document, switch to **AI翻译键盘**, type a public phrase and tap **发送翻译**. Confirm the translated draft. For incoming text, copy a public sentence and use **接收翻译**. The keyboard leaves sending to the host app.
3. If the app works but the keyboard cannot read the key, confirm that both targets have the same shared Keychain group and check both permissions in step 1. See [Signing and capabilities](INSTALLATION.en.md#3-verify-app-groups-and-keychain-sharing).

## Handle errors and rotate keys

- **401 or 403** — Check the key, its project’s API restrictions, model access and region.
- **404** — Check that your project can use the fixed model.
- **429** — Check the same project’s limits and usage. For a minute-based limit, decrease request frequency or shorten the text and wait for capacity to return. For a daily limit, wait for the daily reset before retrying.
- **Timeout** — Check the connection or service status. The app keeps the original text and stays on the selected engine.

## When to upgrade

Continue using Free Tier while its quota meets your needs. Consider **Set up billing** for consistently higher usage or paid-only capabilities. Prepay accounts add credits as prompted; Postpay accounts settle incurred charges on their bill. Standard text requests currently cost **US$0.30 per million input tokens** and **US$2.50 per million output tokens** on the Paid Tier, including thinking tokens in the output price. Check the live rates before enabling billing. [Billing and prepayment](https://ai.google.dev/gemini-api/docs/billing) · [Model pricing](https://ai.google.dev/gemini-api/docs/pricing#gemini-3.5-flash-lite)

**Privacy.** Google’s unpaid services terms allow input and output to be used for product improvement and reviewed by humans. Paid services do not use this content for product improvement and may retain it briefly for safety or legal obligations. Google’s terms describe regional exceptions, including the EEA, Switzerland and the UK. Test with public text and avoid sending private or sensitive information. [Google data terms](https://ai.google.dev/gemini-api/terms#data-use-unpaid)

To rotate a key, create a replacement in AI Studio, save it in the same field and confirm keyboard access if needed. Revoke the old key in AI Studio. To remove keyboard access only, turn off **允许键盘使用 Gemini Key**. **删除本机 Gemini Key** removes both local copies. Revoke it in AI Studio to invalidate the key itself.
