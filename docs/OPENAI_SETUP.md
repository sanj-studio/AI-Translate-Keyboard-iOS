# Use your own OpenAI API key

[Installation](INSTALLATION.md) · [Troubleshooting](TROUBLESHOOTING.md) · [Security](../SECURITY.md)

This app uses the OpenAI **Responses API** on `api.openai.com`. API usage and billing are separate from a ChatGPT subscription. You need access to an API project, an active API billing arrangement if required by that project, and a model the project can use. [OpenAI developer quickstart](https://developers.openai.com/api/docs/quickstart) · [API pricing](https://openai.com/api/pricing/)

## 1. Create a project key with only the needed access

1. Sign in to the [OpenAI API Platform](https://platform.openai.com/). Select your own organization and project, or create a project just for the keyboard. Confirm your organization’s [Billing](https://platform.openai.com/settings/organization/billing/overview) status and choose a spending level you are comfortable with.
2. In the selected project, open [API Keys](https://platform.openai.com/api-keys), choose **Create new secret key**, and give it a recognizable name. Prefer a project-scoped restricted key. Allow write access to the Responses endpoint (`POST /v1/responses`) and keep unrelated capabilities disabled. The app’s model picker is built in and does not fetch the model list.
3. Set alerts and review model and request limits in the project’s **Limits** settings when available. Check whether a budget is an alert threshold or enforced as a hard limit in your project. Review actual consumption in [Usage](https://platform.openai.com/usage). A request-per-minute failure and a depleted billing balance require different fixes. [Managing API projects and limits](https://help.openai.com/en/articles/9186755-managing-projects-in-the-api-platform)
4. Copy the secret from the create dialog and go directly to the app’s secure field. The platform typically shows the full secret only at creation. Keep it out of screenshots, chats, Git and shared files. Delete any clipboard copy after saving.

Device-side keys are for your own development and personal testing, using a short-lived, restricted key. OpenAI recommends a protected backend for apps distributed to other users. [OpenAI key safety](https://help.openai.com/en/articles/5112595-best-practices-for-api-key-safety)

## 2. Save the key and try one app translation

1. Open **设置中心 → AI 翻译 → 翻译引擎** and select **OpenAI（个人 API Key）**.
2. Under **OpenAI · 个人测试**, enter your key into **输入限时、限权 API Key**, then tap **保存到本机 Keychain**. This leaves keyboard authorization off.
3. In **OpenAI 模型**, choose one of the models offered by the app and allowed by your project. The built-in list is **GPT-6 Luna** (`gpt-6-luna`, default) and **GPT-6.1 Terra** (`gpt-6.1-terra`). Availability depends on your account and project. If the first model is rejected, choose another supported model you have access to or check the project limits.
4. Tap **用一次公开短句测试连接** to send one translation request using `Hello, have a nice day.` as the source. The request can consume API quota. For a second test using your own public example, open **发送翻译**, type `你好`, and tap **翻译**.

## 3. Authorize the keyboard separately

1. Under **OpenAI · 键盘授权**, turn on **允许 AI翻译键盘使用此 Key**. The app writes an independent device-only shared Keychain copy for the extension.
2. Enable **Allow Full Access** for the keyboard in iPhone Settings if you want to use cloud translation inside other apps. This permission and the OpenAI key-sharing toggle are separate.
3. In Notes, switch to **AI翻译键盘**, type a public phrase, and tap **发送翻译**. For receiving, copy a public phrase, select **接收翻译**, and follow the paste or translate prompt. Verify that the displayed engine is OpenAI.

## 4. Fix common API failures

| Error | What to check |
| --- | --- |
| 401 | Paste a current, complete API key from the intended project. If the key was deleted or revoked, replace it. |
| 403 | Confirm Responses endpoint write permission, project membership, applicable model access, and whether the API is supported in your region. If only the keyboard fails locally, check its separate key authorization and the two signed Keychain groups. |
| 404 or model unavailable | Check the model ID shown in the app and whether your project has access. Try the other supported model if eligible. |
| 429 | Check the error category, project Usage and limits. Back off for rate limits. Review billing or project/organization spending limits for an insufficient-quota error. Repeated requests can make rate limits worse. |
| Timeout or connection interrupted | Check the network and service status. Allow the current attempt to end and retry manually with a short public sample. The keyboard keeps the original draft. |

[OpenAI API error guide](https://developers.openai.com/api/docs/guides/error-codes) · [API rate limits and quota](https://help.openai.com/en/articles/5955604-troubleshooting-api-rate-limits-and-429-errors) · [OpenAI status](https://status.openai.com/)

## 5. Replace or clear a key

To rotate a key, create a new restricted key, save it in the same secure input, confirm the app test works, and re-enable keyboard authorization if wanted. Revoke the old credential in the platform’s API Keys page.

To remove keyboard access only, use **取消键盘授权**. To delete both local copies, under **OpenAI · 凭据管理** tap **删除本机 OpenAI API Key** and confirm. Use the API Platform to revoke a server-side key. Deleting it locally does not revoke it there. The app retains your selected engine and will ask for a valid key on the next OpenAI request.
