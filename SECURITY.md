# 安全与隐私

[返回首页](README.md) · [故障排查](docs/TROUBLESHOOTING.md)

## 密钥和个人签名

- 源码不含个人 API Key、签名凭据和描述文件。自行编译时请使用自己的 Apple Account 和签名团队。
- OpenAI 和 Gemini 的 Key 分别保存在主 App 的私有 iOS 钥匙串。开启对应键盘授权后，才创建仅留在本机的共享副本。关闭授权会删除这个共享副本。
- 个人测试可使用自己创建的限时、限权 Key。向他人分发应用时，应通过受保护的后端管理服务凭据，避免把 Key 写进源码、安装包或公共报告。[OpenAI 密钥安全](https://help.openai.com/en/articles/5112595-best-practices-for-api-key-safety) · [Gemini 密钥安全](https://ai.google.dev/gemini-api/docs/api-key#security)

## 哪些数据会离开设备

- 拼音、候选学习和邮箱联想在本机运行。你主动粘贴或接收翻译时才读取相应的剪贴板文字，iOS 可能要求额外确认。
- Apple 本地翻译使用设备上已安装的语言包。下载资源可能需要联网。
- 云端翻译会向所选服务提交你明确请求翻译的文本及翻译指令。OpenAI 直连 Responses API，Gemini 直连 Google Gemini Developer API。失败时保留原文，不自动切换服务。OpenAI 请求设为 `store: false`，服务条款和平台的滥用监测仍适用。[OpenAI API 数据控制](https://developers.openai.com/api/docs/guides/your-data) · [Gemini API 条款](https://ai.google.dev/gemini-api/terms)
- 设置、草稿和限量诊断保存在本机。导出的诊断可能带有引擎、模型、耗时、用量、状态码和请求标识。分享前请核对内容。

## 报告漏洞

如仓库启用了私密报告，在 GitHub 的 **Security → Advisories → Report a vulnerability** 提交。也可私下联系维护者确认安全的沟通渠道。提供受影响版本、用公开样本即可重现的步骤及影响。凭据、私人聊天和可复用的漏洞细节请勿贴在公开 Issue 中。[GitHub 私密报告方法](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately)

## 密钥泄露时

立即在签发平台撤销旧 Key，检查用量和项目权限。创建新的受限 Key 后，在应用内替换并按需重新授权键盘。删除本机副本或删除 Git 文件都无法让旧 Key 失效。涉及 Apple 签名凭据时，通过团队管理员撤销并更换。
