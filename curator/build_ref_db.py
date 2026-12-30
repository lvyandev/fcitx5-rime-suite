#!/usr/bin/env python3
"""Build read-only ref/rime_ref.sqlite from upstream rime-ice cn_dicts/*.dict.yaml.

Used by rime-curator for deterministic Xiaohe Flypy syllable validation and top-1 collision checks
without shipping a 100MB+ prebuilt SQLite database in Git.
"""
from __future__ import annotations

import argparse
import sqlite3
from pathlib import Path

from flypy_codec import is_pure_hanzi, normalize_pinyin, syllable_to_flypy


def build_ref_db(cn_dicts_dir: Path, out_db: Path) -> None:
    dict_files = sorted(cn_dicts_dir.glob("*.dict.yaml"))
    if not dict_files:
        raise FileNotFoundError(f"No *.dict.yaml found in {cn_dicts_dir}")

    valid_syllables: set[str] = set()
    word_max_weight: dict[str, int] = {}
    top_code: dict[str, tuple[str, int]] = {}

    # Pass 1: collect valid syllables from single-char dict (8105.dict.yaml) or all dicts
    for df in dict_files:
        in_body = False
        with df.open("r", encoding="utf-8", errors="ignore") as f:
            for raw in f:
                s = raw.strip()
                if s == "...":
                    in_body = True
                    continue
                if not in_body or not s or s.startswith("#"):
                    continue
                parts = s.split("\t")
                if len(parts) < 2:
                    continue
                word = parts[0].strip()
                if not is_pure_hanzi(word):
                    continue
                syls = normalize_pinyin(parts[1])
                if len(syls) != len(word):
                    continue
                weight = int(parts[2]) if len(parts) >= 3 and parts[2].isdigit() else 1
                if len(word) == 1:
                    valid_syllables.add(syls[0])
                prev_w = word_max_weight.get(word, -1)
                if weight > prev_w:
                    word_max_weight[word] = weight
                codes = [syllable_to_flypy(x) for x in syls]
                if all(codes):
                    flypy = "".join(codes)  # type: ignore[arg-type]
                    cur = top_code.get(flypy)
                    if cur is None or weight > cur[1]:
                        top_code[flypy] = (word, weight)

    out_db.parent.mkdir(parents=True, exist_ok=True)
    tmp_db = out_db.with_suffix(".sqlite.tmp")
    if tmp_db.exists():
        tmp_db.unlink()

    con = sqlite3.connect(str(tmp_db))
    con.executescript(
        """
        CREATE TABLE valid_syllables (syl TEXT PRIMARY KEY);
        CREATE TABLE words (word TEXT PRIMARY KEY, max_weight INTEGER NOT NULL);
        CREATE TABLE top_codes (code TEXT PRIMARY KEY, top_word TEXT NOT NULL, top_weight INTEGER NOT NULL);
        """
    )
    con.executemany("INSERT INTO valid_syllables(syl) VALUES (?)", [(s,) for s in sorted(valid_syllables)])
    con.executemany("INSERT INTO words(word, max_weight) VALUES (?, ?)", word_max_weight.items())
    con.executemany(
        "INSERT INTO top_codes(code, top_word, top_weight) VALUES (?, ?, ?)",
        [(c, w, wt) for c, (w, wt) in top_code.items()],
    )
    con.commit()
    con.close()
    tmp_db.replace(out_db)
    print(
        f"Built {out_db}: syllables={len(valid_syllables)}, "
        f"words={len(word_max_weight)}, top_codes={len(top_code)}"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="Build rime_ref.sqlite from rime-ice cn_dicts/")
    parser.add_argument(
        "--cn-dicts",
        required=True,
        help="Path to rime-ice cn_dicts directory (contains 8105.dict.yaml, base.dict.yaml, ext.dict.yaml, ...)",
    )
    parser.add_argument(
        "--out",
        default="ref/rime_ref.sqlite",
        help="Output SQLite database path (default: ref/rime_ref.sqlite)",
    )
    args = parser.parse_args()
    build_ref_db(Path(args.cn_dicts).expanduser(), Path(args.out).expanduser())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
