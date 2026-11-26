#!/usr/bin/env python3
"""Build the read-only Wanxiang full-spelling index from the pinned upstream."""
import argparse
from pathlib import Path
import re
import sqlite3
import subprocess
import unicodedata

COMMIT = "7ab73ee0c7f80190004233e70f954833df64c80e"
SOURCES = ("jichu", "diming", "mingren", "renming")
SYLLABLE = re.compile(r"[a-z]{1,6}")
ENGLISH = re.compile(r"[a-z]+(?:'[a-z]+)*")
HAN = re.compile(r"[\u3400-\u9fff]{2,}")
REMOVE_TONES = str.maketrans("", "", "\u0304\u0301\u030c\u0300")


def entries(root):
    for name in SOURCES:
        path = root / "dicts" / f"{name}.dict.yaml"
        with path.open(encoding="utf-8") as stream:
            for line in stream:
                fields = line.rstrip("\r\n").split("\t")
                if len(fields) != 3:
                    continue
                word, reading, weight = fields
                if not HAN.fullmatch(word) or not weight.isascii() or not weight.isdecimal():
                    continue
                reading = unicodedata.normalize("NFC", unicodedata.normalize("NFD", reading).translate(REMOVE_TONES))
                syllables = reading.replace("ü", "v").split()
                if len(syllables) != len(word) or not all(SYLLABLE.fullmatch(s) for s in syllables):
                    continue
                key = "".join(syllables)
                if len(key) > 63:
                    continue
                mask = offset = 0
                for syllable in syllables[:-1]:
                    offset += len(syllable)
                    mask |= 1 << offset
                yield key, mask, word, int(weight)


def english_entries(root):
    with (root / "dicts" / "en.dict.yaml").open(encoding="utf-8") as stream:
        for line in stream:
            fields = line.rstrip("\r\n").split("\t")
            if len(fields) != 3:
                continue
            word, _, weight = fields
            word = word.lower()
            if 1 <= len(word) <= 32 and ENGLISH.fullmatch(word) and weight.isascii() and weight.isdecimal():
                yield word, int(weight)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("upstream", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    revision = subprocess.check_output(["git", "-C", str(args.upstream), "rev-parse", "HEAD"], text=True).strip()
    if revision != COMMIT:
        parser.error(f"expected Wanxiang {COMMIT}, got {revision}")
    output = args.output
    temporary = output.with_suffix(".tmp")
    if temporary.exists():
        parser.error(f"temporary output already exists: {temporary}")
    with sqlite3.connect(temporary) as db:
        db.execute("PRAGMA user_version = 2")
        db.execute("CREATE TABLE lexicon (spelling TEXT, boundary INTEGER, word TEXT, weight INTEGER NOT NULL, "
                   "PRIMARY KEY (spelling, boundary, word)) WITHOUT ROWID")
        db.executemany("INSERT INTO lexicon VALUES (?, ?, ?, ?) "
                       "ON CONFLICT DO UPDATE SET weight = max(weight, excluded.weight)", entries(args.upstream))
        db.execute("CREATE TABLE english (word TEXT PRIMARY KEY, weight INTEGER NOT NULL) WITHOUT ROWID")
        db.executemany("INSERT INTO english VALUES (?, ?) "
                       "ON CONFLICT DO UPDATE SET weight = max(weight, excluded.weight)", english_entries(args.upstream))
    with sqlite3.connect(temporary) as db:
        db.execute("VACUUM")
        print(f"{db.execute('SELECT count(*) FROM lexicon').fetchone()[0]:,} entries, "
              f"{db.execute('SELECT count(*) FROM english').fetchone()[0]:,} English words, "
              f"{temporary.stat().st_size:,} bytes")
    temporary.replace(output)


if __name__ == "__main__":
    main()
