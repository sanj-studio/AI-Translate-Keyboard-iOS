#!/usr/bin/env python3
"""Build the lightweight read-only Wanxiang T9 lexicon from wanxiang-pinyin.sqlite.

Selects the Top N highest-frequency multi-character words (default 135,000, ~5-7 MB)
so the keyboard extension stays well inside Jetsam memory limits while keeping
high-frequency modern Chinese vocabulary instant and accurate on T9.
"""
import argparse
from pathlib import Path
import sqlite3

T9_TABLE = str.maketrans(
    "abcdefghijklmnopqrstuvwxyz",
    "22233344455566677778889999",
)


def build(source: Path, output: Path, limit: int) -> None:
    if not source.exists():
        raise SystemExit(f"source lexicon not found: {source}")
    temporary = output.with_suffix(".tmp")
    if temporary.exists():
        temporary.unlink()

    src = sqlite3.connect(f"file:{source}?mode=ro", uri=True)
    try:
        rows = src.execute(
            """
            SELECT spelling, boundary, word, weight
            FROM lexicon
            WHERE length(spelling) BETWEEN 2 AND 32
            ORDER BY weight DESC, length(word) ASC, spelling ASC, word ASC
            LIMIT ?
            """,
            (limit,),
        )
        dst = sqlite3.connect(temporary)
        try:
            dst.execute("PRAGMA page_size = 4096")
            dst.execute("PRAGMA journal_mode = OFF")
            dst.execute("PRAGMA synchronous = OFF")
            dst.execute("PRAGMA user_version = 1")
            dst.execute(
                """
                CREATE TABLE t9_lexicon (
                    digits TEXT NOT NULL,
                    boundary INTEGER NOT NULL,
                    spelling TEXT NOT NULL,
                    word TEXT NOT NULL,
                    weight INTEGER NOT NULL,
                    PRIMARY KEY (digits, boundary, word, spelling)
                ) WITHOUT ROWID
                """
            )
            batch = []
            for spelling, boundary, word, weight in rows:
                digits = spelling.translate(T9_TABLE)
                batch.append((digits, boundary, spelling, word, weight))
                if len(batch) >= 10000:
                    dst.executemany(
                        "INSERT OR IGNORE INTO t9_lexicon VALUES (?, ?, ?, ?, ?)",
                        batch,
                    )
                    batch.clear()
            if batch:
                dst.executemany(
                    "INSERT OR IGNORE INTO t9_lexicon VALUES (?, ?, ?, ?, ?)",
                    batch,
                )
            dst.commit()
            dst.execute("VACUUM")
            count = dst.execute("SELECT count(*) FROM t9_lexicon").fetchone()[0]
            min_w, max_w = dst.execute(
                "SELECT min(weight), max(weight) FROM t9_lexicon"
            ).fetchone()
        finally:
            dst.close()
    finally:
        src.close()

    size = temporary.stat().st_size
    temporary.replace(output)
    print(
        f"{count:,} T9 entries (weight {min_w:,}..{max_w:,}), "
        f"{size:,} bytes ({size / (1024 * 1024):.2f} MiB) -> {output}"
    )


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--source",
        type=Path,
        default=root / "ThirdParty/Wanxiang/Resources/wanxiang-pinyin.sqlite",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=root / "ThirdParty/Wanxiang/Resources/wanxiang-t9.sqlite",
    )
    parser.add_argument("--limit", type=int, default=145_000)
    args = parser.parse_args()
    build(args.source, args.output, args.limit)


if __name__ == "__main__":
    main()
