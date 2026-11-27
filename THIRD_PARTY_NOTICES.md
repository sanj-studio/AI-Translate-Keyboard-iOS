# 第三方依赖与许可

项目原创源码采用 [MIT 许可证](LICENSE)。以下第三方代码和数据各自沿用其上游许可。重新分发时请随附相应的署名、许可与声明。

## Android 开放源代码项目 PinyinIME

C++ 拼音解码器及 `dict_pinyin.dat` 来自 [AOSP PinyinIME 修订版 `49aebad`](https://android.googlesource.com/platform/packages/inputmethods/PinyinIME/+/49aebad1c1cfbbcaa9288ffed5161e79e57c3679/)，归 Android Open Source Project 版权所有（2009），采用 Apache License 2.0。保留了原始二进制词典，解码器适配了 Swift 和 Apple 平台。详见[移植说明](ThirdParty/PinyinDecoder/PORTING.md)、[逐文件来源](ThirdParty/PinyinDecoder/UPSTREAM.json)、[上游声明与许可](ThirdParty/PinyinDecoder/NOTICE)和[资源声明](ThirdParty/PinyinDecoder/Resources/PinyinDecoder-NOTICE.txt)。

## 万象拼音词库

词汇数据来自 amzxyz 和万象拼音贡献者发布的[万象拼音 v18.0.16（`7ab73ee`）](https://github.com/amzxyz/rime-wanxiang/releases/tag/v18.0.16)及[万象数据项目](https://github.com/amzxyz/rime-wanxiang-data)。随附的 SQLite 索引由 `jichu`、`diming`、`mingren`、`renming` 和 `en` 词库改编，采用 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)。构建过程筛选中文条目、去除声调、添加音节边界、将英文归为小写，并按上游权重去重。[署名与许可文本](ThirdParty/Wanxiang/Resources/Wanxiang-LICENSE.txt)

## Tatoeba 英文联想数据

统计数据来自 Tatoeba 贡献者的 [Tatoeba 语料](https://tatoeba.org/en/downloads)，使用 [CC BY 2.0 France](https://creativecommons.org/licenses/by/2.0/fr/)及其 [CC0 1.0 子集](https://creativecommons.org/publicdomain/zero/1.0/)。2026 年 11 月 8 日导出的英文语料经过筛选、归一为小写和去重，生成词序与频次索引。随附数据仅包含汇总统计，不含原始句子、贡献者标识或音频。[数据声明和来源](ThirdParty/Tatoeba/Resources/Tatoeba-NOTICE.txt) · [上游署名要求](https://en.wiki.tatoeba.org/articles/show/faq)

## 系统资源和项目素材

键盘使用 iOS 提供的系统字体、Emoji 和 SF Symbols。源码不包含系统字体文件、SF Symbols 独立资源或 Apple Emoji 图稿。Apple Translation 和 Keychain 适用 Apple 平台条款。应用图标为[项目自绘素材](Scripts/generate_public_icon.swift)，首页截图为本项目键盘的真机画面。
