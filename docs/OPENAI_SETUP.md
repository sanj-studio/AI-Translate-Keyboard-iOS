# 配置 OpenAI API Key

[安装手册](INSTALLATION.md) · [故障排查](TROUBLESHOOTING.md) · [安全与隐私](../SECURITY.md) · [English](OPENAI_SETUP.en.md)

本应用使用 OpenAI Responses API，默认模型为 **GPT-6 Luna**（`gpt-6-luna`）。OpenAI API 用量和 ChatGPT 订阅分开计算。在设置中点「刷新模型列表」读取当前项目可见的兼容文字模型。选择后下一次翻译生效；「使用推荐模型」恢复 Luna。测试前确认自己的项目有模型访问权限和可用额度。[OpenAI API 价格](https://openai.com/api/pricing/)

## 创建并保存自己的 Key

1. 在 [OpenAI API 平台](https://platform.openai.com/) 选择自己管理的组织和项目，并核对[计费设置](https://platform.openai.com/settings/organization/billing/overview)及[项目用量](https://platform.openai.com/usage)。
2. 打开 [API Keys](https://platform.openai.com/api-keys)，点 **Create new secret key**。建议创建项目专用、受限的 Key，只开放应用所需的 Responses 写入权限（`POST /v1/responses`）。本应用无需读取模型目录。[OpenAI 项目权限说明](https://help.openai.com/en/articles/9186755-managing-projects-in-the-api-platform)
3. 在 iPhone 打开「设置中心 → AI 翻译 → 翻译引擎」，选「OpenAI」。在「OpenAI · 个人测试」将密钥粘贴到「输入限时、限权 API Key」，点「保存到本机 Keychain」。保存后清理剪贴板副本。
4. 点「用一次公开短句测试连接」，只发送一次公开样本。这次会占用你自己的 API 额度。

## 授权键盘并测试

1. 在「OpenAI · 键盘授权」打开「允许 AI翻译键盘使用此 Key」。这个开关为键盘创建单独的本机共享钥匙串副本。
2. 在 iPhone 的系统键盘设置给 AI 翻译键盘开启「允许完全访问」。
3. 在空白备忘录输入「你好」，点「发送翻译」。再复制一条英文公开短句，点「接收翻译」，核对译文和当前引擎。

## 常见错误和更换 Key

| 提示 | 检查项目 |
| --- | --- |
| 401 | 核对 Key 是否完整、是否属于正确项目，以及是否已被撤销。 |
| 403 或 404 | 核对项目能否使用所选模型、Responses 写入权限和地区资格。主 App 成功但键盘失败时，先检查两处键盘权限和共享 Keychain 配置。 |
| 429 | 区分请求限速和余额或项目额度不足，核对项目用量与服务错误。 |
| 超时或断线 | 保留原文，检查网络与服务状态；恢复后用一条公开短句手动重试。 |

更换 Key 时，在同一输入框保存新 Key 后按需重新授权键盘，再从平台撤销旧 Key。「取消键盘授权」只删除键盘副本。「删除本机 OpenAI API Key」会删除本机两份副本。要令泄露的 Key 失效，请在 OpenAI 平台撤销。[错误代码参考](https://developers.openai.com/api/docs/guides/error-codes) · [密钥安全指南](https://help.openai.com/en/articles/5112595-best-practices-for-api-key-safety)
