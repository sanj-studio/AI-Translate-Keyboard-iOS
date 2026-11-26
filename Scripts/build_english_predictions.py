#!/usr/bin/env python3
"""Compile bounded next-word counts from Tatoeba's official English exports."""
import argparse
import bz2
from collections import Counter, defaultdict
import hashlib
from pathlib import Path
import re
import sqlite3

SOURCES = (
    "1a2d75ac07aa5d035bff4e2bf053139dfd3b1f1645f6fd3d76fc852cc9ef6020",
    "c2e2edd063a31cbbc8e416a4858225e934bbb0afff485031821e59f230ccf1ca",
)
WORD = re.compile(r"[a-z]+(?:'[a-z]+)*")
SEGMENT = re.compile(r"[.!?;:,\n]+")


def train(sources, allowed):
    contexts = defaultdict(Counter)
    seen = set()
    for source in sources:
        with bz2.open(source, "rt", encoding="utf-8") as stream:
            for line in stream:
                fields = line.rstrip("\r\n").split("\t")
                if len(fields) not in (3, 4) or fields[1] != "eng":
                    continue
                sentence = fields[2].lower().replace("’", "'")
                segments = [WORD.findall(segment) for segment in SEGMENT.split(sentence)]
                if sum(map(len, segments)) > 18 or sentence in seen:
                    continue
                seen.add(sentence)
                for segment in segments:
                    if 2 <= len(segment) <= 4 and all(word in allowed for word in segment[:2]):
                        contexts["~ " + segment[0]][segment[1]] += 1
                    previous = ["^"]
                    for word in segment:
                        if word not in allowed:
                            previous.clear()
                            continue
                        for width in (1, 2):
                            if len(previous) >= width and previous[-1] != "^":
                                contexts[" ".join(previous[-width:])][word] += 1
                        previous = (previous + [word])[-2:]
    return contexts, len(seen)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("export", type=Path)
    parser.add_argument("cc0_export", type=Path)
    parser.add_argument("lexicon", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    sources = (args.export, args.cc0_export)
    for source, checksum in zip(sources, SOURCES):
        with source.open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != checksum:
                parser.error(f"{source.name} checksum differs from the pinned snapshot")
    with sqlite3.connect(args.lexicon.resolve().as_uri() + "?mode=ro", uri=True) as lexicon:
        allowed = {word for (word,) in lexicon.execute("SELECT word FROM english")}
    counts, sentences = train(sources, allowed)
    temporary = args.output.with_suffix(".tmp")
    if temporary.exists():
        parser.error(f"temporary output already exists: {temporary}")
    with sqlite3.connect(temporary) as db:
        db.execute("CREATE TABLE predictions (context TEXT PRIMARY KEY, words TEXT NOT NULL) WITHOUT ROWID")
        rows = []
        for context, following in sorted(counts.items()):
            # Singleton two-word transitions are easily dominated by a single
            # training sentence. Back off to the more robust one-word context.
            minimum = 32 if context.startswith("~ ") else 4
            if sum(following.values()) < minimum:
                continue
            ranked = sorted(following.items(), key=lambda item: (-item[1], item[0]))[:12]
            rows.append((context, " ".join(f"{word}:{count}" for word, count in ranked)))
        db.executemany("INSERT INTO predictions VALUES (?, ?)", rows)
    temporary.replace(args.output)
    print(f"{sentences:,} unique English sentences, {len(rows):,} contexts, {args.output.stat().st_size:,} bytes")


if __name__ == "__main__":
    main()
