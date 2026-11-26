#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/aict94-replay.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
export CLANG_MODULE_CACHE_PATH="$scratch/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
swift build --disable-sandbox --target TranslatorCore --scratch-path "$scratch/build" >"$scratch/build.log" 2>&1 ||
    { cat "$scratch/build.log"; exit 1; }
bin="$(swift build --show-bin-path --scratch-path "$scratch/build" 2>/dev/null)"
swiftc -swift-version 6 -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -I "$bin/Modules" -I "$bin/CPinyinDecoder.build" -Xcc -I -Xcc "$PWD/ThirdParty/PinyinDecoder/include" \
    Scripts/Build94CandidateReplay.swift "$bin"/TranslatorCore.build/*.swift.o "$bin"/CPinyinDecoder.build/src/*.o \
    -lc++ -o "$scratch/replay"
"$scratch/replay" "$@"
