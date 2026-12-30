"""Deterministic Xiaohe Flypy encoder, Rime reference checker, and privacy scrubber."""
from __future__ import annotations

import re
import sqlite3
from pathlib import Path
from typing import Iterable

# Exact xform sequence matching ~/.local/share/fcitx5/rime/double_pinyin_flypy.schema.yaml
_XFORMS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"^([aoe])(ng)?$"), r"\1\1\2"),
    (re.compile(r"iu$"), "Q"),
    (re.compile(r"(.)ei$"), r"\1W"),
    (re.compile(r"uan$"), "R"),
    (re.compile(r"[uv]e$"), "T"),
    (re.compile(r"un$"), "Y"),
    (re.compile(r"^sh"), "U"),
    (re.compile(r"^ch"), "I"),
    (re.compile(r"^zh"), "V"),
    (re.compile(r"uo$"), "O"),
    (re.compile(r"ie$"), "P"),
    (re.compile(r"(.)i?ong$"), r"\1S"),
    (re.compile(r"(?:ing|uai)$"), "K"),
    (re.compile(r"(.)ai$"), r"\1D"),
    (re.compile(r"(.)en$"), r"\1F"),
    (re.compile(r"(.)eng$"), r"\1G"),
    (re.compile(r"[iu]ang$"), "L"),
    (re.compile(r"(.)ang$"), r"\1H"),
    (re.compile(r"ian$"), "M"),
    (re.compile(r"(.)an$"), r"\1J"),
    (re.compile(r"(.)ou$"), r"\1Z"),
    (re.compile(r"[iu]a$"), "X"),
    (re.compile(r"iao$"), "N"),
    (re.compile(r"(.)ao$"), r"\1C"),
    (re.compile(r"ui$"), "V"),
    (re.compile(r"in$"), "B"),
]

_HANZI_RE = re.compile(r"^[\u4e00-\u9fff]+$")
_SENSITIVE_PATTERNS: list[re.Pattern[str]] = [
    re.compile(r"https?://", re.I),
    re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"),
    re.compile(r"\b1[3-9]\d{9}\b"),  # CN mobile
    re.compile(r"\b\d{17}[\dXx]\b"),  # CN ID
    re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b"),  # IPv4
    re.compile(r"\b[0-9a-fA-F]{16,}\b"),  # hex key/hash
    re.compile(r"\b(?:sk|ghp|gho|ghu|xox[a-z]|AKIA|AIza)[-_A-Za-z0-9]{8,}\b"),
    re.compile(r"(?:password|passwd|secret|token|apikey|api_key|bearer)", re.I),
    re.compile(r"\d{7,}"),  # long numbers (cards/QQ/orders)
    re.compile(r"[/\\~][A-Za-z0-9._/-]{3,}"),  # file paths
]


def is_pure_hanzi(text: str) -> bool:
    return bool(text) and bool(_HANZI_RE.fullmatch(text))


def is_sensitive(text: str) -> bool:
    s = (text or "").strip()
    if not s:
        return True
    for rx in _SENSITIVE_PATTERNS:
        if rx.search(s):
            return True
    return False


def scrub_text_for_inbox(text: str) -> str:
    """Redact sensitive literals before sending inbox text to AI."""
    out = text
    for rx in _SENSITIVE_PATTERNS:
        out = rx.sub(" ", out)
    return out


def syllable_to_flypy(syl: str) -> str | None:
    s = syl.strip().lower().replace("ü", "v")
    if not s or not s.isalpha():
        return None
    for rx, rep in _XFORMS:
        s = rx.sub(rep, s)
    s = s.lower()
    return s if len(s) == 2 and s.isalpha() else None


def normalize_pinyin(py: str) -> list[str]:
    return [p.strip().lower().replace("ü", "v") for p in re.split(r"[\s']+", (py or "").strip()) if p.strip()]


class RimeReference:
    """Read-only SQLite reference built from fog-rime cn_dicts."""

    def __init__(self, db_path: str | Path) -> None:
        self.db_path = Path(db_path)
        self._con = sqlite3.connect(f"file:{self.db_path}?mode=ro", uri=True, check_same_thread=False)
        self._valid_syllables: set[str] = {
            row[0] for row in self._con.execute("SELECT syl FROM valid_syllables")
        }

    def close(self) -> None:
        self._con.close()

    def is_valid_syllable(self, syl: str) -> bool:
        return syl.strip().lower().replace("ü", "v") in self._valid_syllables

    def pinyin_to_flypy(self, py: str, *, expected_hanzi_len: int | None = None) -> tuple[str | None, str | None]:
        """Validate every syllable against 8105 dict and return (normalized_py, flypy_code)."""
        parts = normalize_pinyin(py)
        if not parts:
            return None, None
        if expected_hanzi_len is not None and len(parts) != expected_hanzi_len:
            return None, None
        codes: list[str] = []
        for p in parts:
            if not self.is_valid_syllable(p):
                return None, None
            fc = syllable_to_flypy(p)
            if not fc:
                return None, None
            codes.append(fc)
        return " ".join(parts), "".join(codes)

    def word_weight(self, word: str) -> int | None:
        row = self._con.execute("SELECT max_weight FROM words WHERE word = ?", (word,)).fetchone()
        return int(row[0]) if row else None

    def has_word(self, word: str) -> bool:
        return self.word_weight(word) is not None

    def top_word_for_code(self, flypy_code: str) -> tuple[str, int] | None:
        row = self._con.execute(
            "SELECT top_word, top_weight FROM top_codes WHERE code = ?",
            (flypy_code.lower(),),
        ).fetchone()
        return (str(row[0]), int(row[1])) if row else None

    def check_top1_collision(self, word: str, flypy_code: str) -> tuple[bool, str]:
        """Return (is_high_risk_collision, detail)."""
        code = flypy_code.lower()
        top = self.top_word_for_code(code)
        if top is None:
            return (len(code) <= 4), ("短码(<=4键)需审批" if len(code) <= 4 else "无碰撞")
        top_w, top_wt = top
        if top_w == word:
            return False, f"已是首位({top_w})"
        if len(code) <= 4 or top_wt >= 500:
            return True, f"撞码: 现有首位「{top_w}」(权重{top_wt})"
        return False, f"低权碰撞「{top_w}」(权重{top_wt})"


def sanitize_for_qq_official(text: str) -> str:
    """Strip URL schemes and bare domains so QQ Official Bot never rejects with 40054005."""
    s = re.sub(r"https?://\S+", "[链接已略]", text)
    s = re.sub(r"\b[a-zA-Z0-9-]+\.(?:xyz|com|cn|net|org|io|dev|app|top|cc|cd)\b", "[域名已略]", s)
    return s.strip()


def format_lua_array(var_name: str, items: Iterable[str]) -> str:
    """Serialize cold_word_drop drop_words.lua matching upstream syntax."""
    escaped = []
    seen = set()
    for it in items:
        s = str(it).strip()
        if not s or s in seen:
            continue
        seen.add(s)
        esc = s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "")
        escaped.append(f'"{esc}"')
    body = ", ".join(escaped)
    if body:
        body += ","
    return f"local {var_name} =\n{{ {body} }}\nreturn {var_name}\n"


def parse_lua_string_array(lua_src: str) -> list[str]:
    """Parse simple Lua string array from drop_words.lua."""
    out: list[str] = []
    seen = set()
    for m in re.finditer(r'"((?:\\.|[^"\\])*)"', lua_src):
        val = m.group(1).replace('\\"', '"').replace("\\\\", "\\")
        if val not in seen:
            seen.add(val)
            out.append(val)
    return out
