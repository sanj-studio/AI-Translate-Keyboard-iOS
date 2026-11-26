# AOSP PinyinIME Apple port

Upstream: [Android Open Source Project PinyinIME](https://android.googlesource.com/platform/packages/inputmethods/PinyinIME/), commit `49aebad1c1cfbbcaa9288ffed5161e79e57c3679` (2014-05-14). This is the native decoder and original bundled `res/raw/dict_pinyin.dat`, not Android Java/JNI UI or an Android service. All copied files and original/current SHA-256 hashes are listed in `UPSTREAM.json`.

## License and redistribution

The original repository `NOTICE` includes copyright and the complete Apache License 2.0 and is preserved verbatim. Source copyright notices remain intact. `Resources/PinyinDecoder-NOTICE.txt` is an identical copy for inclusion with the dictionary in **both** the containing App and Keyboard Extension bundles. This project does not claim authorship of the decoder or dictionary. No Rime code or vocabulary is included.

## Local modifications

- `src/*.cpp`: source include paths changed from `../include/` to `../upstream-include/`, leaving a separate narrow C API public header directory.
- `src/userdict.cpp`: removed the Android-only `cutils/log.h` include. Its optional `___DEBUG_PERF___` block remains disabled. No Android libraries are linked.
- `src/matrixsearch.cpp`: permit a null user dictionary path in `init` and skip loading the user dictionary when null. The already-supported nullable user dictionary fallback is used throughout decoding. The unused `init_fd` branch also skips null user dictionaries after its original initial guard. No user dictionary, adaptive-learning file or synchronization file is created.
- Upstream singleton entry point `jni/share/pinyinime.cpp` is omitted. `src/aict_pinyin.cpp` instead owns a separate `MatrixSearch` per engine instance and serializes entry points/destruction using a mutex. Upstream shared spelling/N-gram/cache tables only see the same pinned dictionary; Swift validates its SHA before opening. Arbitrary dictionaries are not a supported API.
- `include/aict_pinyin.h` and its module map expose C-compatible functions to Swift. These files and the Swift wrapper are this project's additions.

## Apple LP64 / Release safety review (2026-11-05)

- `DictTrie::try_extend`: replace conditionally assigned child pointers with an explicit initialized match; reject missing children and validate root, child ranges and homophone ID-buffer ranges before pointer arithmetic. Release correctness no longer relies on an assertion or compiler inference about a nonempty child loop.
- `userdict.cpp`: use `off_t` for `lseek` results, rather than narrowing a 64-bit file position into `int`; check string/array bounds before dereferencing in parsing and compaction loops. User dictionaries remain disabled by the bridge. The remaining upstream `size_t`/`LemmaIdType` to `uint32` narrowing diagnostics in those inactive learning/synchronization methods have not been silenced or hidden with casts; enabling that unsupported subsystem would need a separate audit of its fixed-width persisted format and counters.
- `ngram.cpp`, `matrixsearch.cpp`: correct six LP64 variadic format arguments to `%zu`, including `size_t`/`LemmaIdType`. This preserves source diagnostics and does not change dictionary storage types, packed offsets, candidate IDs or vocabulary.
- The upstream `kPrintDebug0/1/2` constants are all false. Raw spelling debug output is in the private `debug_print_dmi` method, called only under those disabled flags; prediction character-code output is also guarded. Dictionary-building prints are excluded by the disabled `___BUILD_MODEL___` macro. The bridge now has compile-time checks preventing input-debug flags or dictionary-model compilation from being enabled in this runtime. `userdict.cpp` separately rejects the Android performance-debug macro. The bridge and Swift runtime do not print draft/candidate contents. The separate measurement tool prints numeric memory totals only.
- Fixed-width integer assertions check that `uint16` remains 2 bytes and `uint32` remains 4 bytes. No dictionary structure, typedef or resource byte has been changed. The original dictionary SHA remains the same.

These changes are source-reviewed here; the coordinating build/test run must supply the post-change results. Existing pre-change local and Simulator evidence does not establish their regression status by itself.

## Malformed and long input

- Dictionary extensions publish only marks that fit the fixed-size parsing pool. On exhaustion, partially staged marks and their candidates are discarded. A root lookup without a dictionary branch is an ordinary no-match. Cached candidates cannot be attached to a nonexistent match node.

- Multi-character candidate deduplication skips every lemma matching the separately emitted sentence candidate before comparing duplicate scores. A skipped group has no output slot. For other groups, scores are compared with the retained candidate.

## Limits and data lifetime

The original decoder has a nine-syllable/39-byte decoding window even if a longer spelling buffer is supplied. The Swift wrapper runs the decoder for up to 63 ASCII bytes. Explicit selection can commit a decoded prefix and leave remaining spelling for the next selection. Unfixed longer input stays as raw spelling, up to 512 ASCII bytes, with candidate work disabled. The user can explicitly insert that spelling or backspace into the decoding range. A partial candidate selection must be completed or undone before passing the decoding limit.

Candidate indices come from the real decoder. Pages request at most 512 candidates; the UI requests smaller pages and must use `candidateCount` for bounds. The wrapper does not manufacture, pad or relabel candidates. Prediction uses the upstream dictionary with a maximum seven-Han-character suffix and at most 500 results; it does not inspect host text.

No network or document proxy is used by this component. Full Access is unnecessary for local typing. Source spelling and explicit partial choices are available to the caller for its private draft persistence. On restoration, every recorded candidate's text is checked against its recorded spelling and index; mismatch leaves raw spelling visible and requires selection again.

The source snapshot and dictionary are old and lack modern adaptive vocabulary. Ambiguities require actual user selection (for example `dengxia` initially suggests `灯下`; select `等` then `下` for `等下`). This is an explicit product limitation, not a hidden phrase override.

## Build

Compile `src/*.cpp` as C++17, add `upstream-include` to header search paths and `include` to Swift's C module search paths, link libc++. Copy both files in `Resources` into App and Extension bundle roots. The SPM target provides the same C module and uses the checked-in dictionary explicitly for local tests; it has no runtime resource downloader.
