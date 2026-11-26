# Third-party notices

The project’s MIT license applies to its original source. The material listed below retains its upstream license. Keep these notices and the accompanying license texts when redistributing the resources.

## Android Open Source Project PinyinIME

Copyright (c) 2009, The Android Open Source Project. The C++ decoder and `dict_pinyin.dat` in `ThirdParty/PinyinDecoder` come from [AOSP PinyinIME at revision `49aebad`](https://android.googlesource.com/platform/packages/inputmethods/PinyinIME/+/49aebad1c1cfbbcaa9288ffed5161e79e57c3679/). They are available under Apache License 2.0. The binary dictionary is unchanged. The decoder was adapted for Swift and Apple platforms. [Porting notes](ThirdParty/PinyinDecoder/PORTING.md) and [per-file provenance](ThirdParty/PinyinDecoder/UPSTREAM.json) identify the changes. The [upstream notice and license](ThirdParty/PinyinDecoder/NOTICE) and [bundle notice](ThirdParty/PinyinDecoder/Resources/PinyinDecoder-NOTICE.txt) accompany the code and dictionary.

## Wanxiang Pinyin dictionaries

Lexical data by amzxyz and the Wanxiang contributors, from [Wanxiang Pinyin v18.0.16, revision `7ab73ee`](https://github.com/amzxyz/rime-wanxiang/releases/tag/v18.0.16), and the [Wanxiang data project](https://github.com/amzxyz/rime-wanxiang-data). The bundled SQLite index adapts the `jichu`, `diming`, `mingren`, `renming`, and `en` dictionaries under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The index filters Chinese entries, removes tone marks, adds syllable-boundary indexes, normalizes English words to lowercase, and merges duplicates by upstream weight. See the [attribution and license text](ThirdParty/Wanxiang/Resources/Wanxiang-LICENSE.txt).

## Tatoeba English next-word statistics

Data derived from the [Tatoeba Corpus](https://tatoeba.org/en/downloads) by Tatoeba contributors. The English corpus export is available under [CC BY 2.0 France](https://creativecommons.org/licenses/by/2.0/fr/), with an additional [CC0 1.0 subset](https://creativecommons.org/publicdomain/zero/1.0/). The November 8, 2026 exports were filtered, lowercased, and deduplicated to make a ranked index of word sequences and counts. The bundle contains aggregate statistics and omits source sentence records, contributor identifiers, and audio. Retain the [bundle notice and source links](ThirdParty/Tatoeba/Resources/Tatoeba-NOTICE.txt). Tatoeba’s [attribution FAQ](https://en.wiki.tatoeba.org/articles/show/faq) describes its requested credit.

## Swift Package Manager dependencies

Xcode resolves [Firebase for Apple platforms](https://github.com/firebase/firebase-ios-sdk) and its dependencies at the versions in the checked-in [package lockfile](AIChatTranslator.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved). Swift Package Manager fetches these components and their licenses from upstream. This source tree does not redistribute the downloaded frameworks. The resolved Firebase, Google and gRPC package checkouts provide Apache 2.0 license texts. LevelDB and nanopb provide their own BSD-style and zlib terms, respectively. Refer to each pinned upstream package’s license and notices for its applicable terms, including for binary redistribution.

## System resources

The keyboard uses Unicode characters, Apple system fonts, and SF Symbols supplied by iOS. The source archive does not include Apple font files, separate SF Symbols assets, or Apple emoji artwork. Apple Translation and Keychain are system frameworks subject to Apple’s platform terms.

The app icon in this source release is original project artwork drawn by
[`Scripts/generate_public_icon.swift`](Scripts/generate_public_icon.swift).
The device screenshot in the README depicts this project's keyboard.
