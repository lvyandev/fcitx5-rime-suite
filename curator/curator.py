"""Mode B Rime AI Dictionary Curator: low-risk auto-apply + high-risk QQ Bot approval + instant rollback."""
from __future__ import annotations

import json
import re
import threading
import time
from collections import defaultdict
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Optional

from ai_reviewer import extract_inbox_terms, review_next_word_batch, review_userdb_batch
from flypy_codec import (
    RimeReference,
    format_lua_array,
    is_pure_hanzi,
    is_sensitive,
    parse_lua_string_array,
    sanitize_for_qq_official,
    scrub_text_for_inbox,
)
from state_store import StateStore, now_cst_str
from webdav_client import WebDavClient

AI_CURATED_BEGIN = "# === AI-CURATED BEGIN"
AI_CURATED_END = "# === AI-CURATED END ==="

PATH_CUSTOM_PHRASE = "config/rime/custom_phrase_double.txt"
PATH_DROP_WORDS = "shared/cold_word_drop/drop_words.lua"
PATH_REDUCE_WORDS = "shared/cold_word_drop/reduce_freq_words.lua"
PATH_NEXT_WORD = "shared/next_word_user.dat"
PATH_AI_USERDB = "sync/ai-curator/rime_ice.userdb.txt"
PATH_REVISION = "meta/revision.txt"
PATH_INBOX_DIR = "ai-inbox"
PATH_INBOX_README = "ai-inbox/README.txt"

INBOX_README_TEXT = (
    "# Rime AI 词库投喂箱（WebDAV RimeSync/ai-inbox/）\n"
    "# 把任意纯文本（.txt / .md，如技术文档、领域术语表、常用表达清单）丢进本目录：\n"
    "# 1. AI 词库管家会自动做本地隐私脱敏（剔除手机号/邮箱/IP/URL/密钥/长数字）；\n"
    "# 2. 由 AI 抽取专属中文词条 + 雾凇同源小鹤双拼确定性编码；\n"
    "# 3. 低风险词自动合入三端词库并推送 QQ 简报；已处理文件自动归档到 processed/ 目录。\n"
    "# 注意：严禁投放公司机密、明文密码、Token 或个人敏感隐私数据。\n"
)


def parse_lua_string_map(lua_src: str) -> dict[str, list[str]]:
    """Parse cold_word_drop/reduce_freq_words.lua: { ["word"] = { "py1", "py2", }, }."""
    out: dict[str, list[str]] = {}
    for m in re.finditer(r'\["([^"\\]+)"\]\s*=\s*\{([^}]*)\}', lua_src or ""):
        word = m.group(1)
        codes = re.findall(r'"([^"\\]+)"', m.group(2))
        if word and codes:
            out[word] = list(dict.fromkeys(codes))
    return out


def format_lua_string_map(var_name: str, mapping: dict[str, list[str]]) -> str:
    lines = [f"local {var_name} =", "{"]
    for word, codes in mapping.items():
        clean_codes = [c.replace("\\", "").replace('"', "") for c in codes if c]
        if not clean_codes:
            continue
        w_esc = word.replace("\\", "").replace('"', "")
        c_str = ", ".join(f'"{c}"' for c in dict.fromkeys(clean_codes))
        lines.append(f'\t["{w_esc}"] = {{ {c_str}, }},')
    lines.append("}")
    lines.append(f"return {var_name}")
    return "\n".join(lines) + "\n"


@dataclass
class AggregatedWord:
    word: str
    total_c: int = 0
    devices: set[str] = field(default_factory=set)
    pinyin_counts: dict[str, int] = field(default_factory=lambda: defaultdict(int))
    max_t: int = 0

    def best_pinyin(self) -> str:
        if not self.pinyin_counts:
            return ""
        return max(self.pinyin_counts.items(), key=lambda kv: kv[1])[0]


def parse_userdb_text(text: str) -> tuple[int, dict[tuple[str, str], tuple[int, float, int]]]:
    """Parse Rime .userdb.txt -> (header_tick, {(pinyin, word): (c, d, t)})."""
    tick = 0
    entries: dict[tuple[str, str], tuple[int, float, int]] = {}
    for raw in (text or "").splitlines():
        line = raw.strip("\r\n")
        if not line:
            continue
        if line.startswith("#@/tick\t"):
            try:
                tick = int(line.split("\t", 1)[1].strip())
            except Exception:
                pass
            continue
        if line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) < 3:
            continue
        py = " ".join(parts[0].strip().split())
        word = parts[1].strip()
        meta = parts[2].strip()
        c_val, d_val, t_val = 0, 0.0, 0
        for tok in meta.split():
            if tok.startswith("c="):
                try:
                    c_val = int(tok[2:])
                except Exception:
                    pass
            elif tok.startswith("d="):
                try:
                    d_val = float(tok[2:])
                except Exception:
                    pass
            elif tok.startswith("t="):
                try:
                    t_val = int(tok[2:])
                except Exception:
                    pass
        if word and py:
            entries[(py, word)] = (c_val, d_val, t_val)
    return tick, entries


def render_ai_userdb(tick: int, entries: dict[tuple[str, str], tuple[int, float, int]]) -> str:
    lines = [
        "# Rime user dictionary",
        "#@/db_name\trime_ice",
        "#@/db_type\tuserdb",
        "#@/rime_version\t1.17.0",
        f"#@/tick\t{tick}",
        "#@/user_id\tai-curator",
    ]
    for (py, word) in sorted(entries.keys()):
        c_val, d_val, t_val = entries[(py, word)]
        lines.append(f"{py} \t{word}\tc={c_val} d={d_val:g} t={t_val}")
    return "\n".join(lines) + "\n"


def split_custom_phrase(text: str) -> tuple[str, list[tuple[str, str, int]]]:
    """Split custom_phrase_double.txt into untouched human prefix and AI-managed entries."""
    lines = (text or "").splitlines()
    human_lines: list[str] = []
    ai_entries: list[tuple[str, str, int]] = []
    in_ai = False
    for line in lines:
        if line.startswith(AI_CURATED_BEGIN):
            in_ai = True
            continue
        if line.strip() == AI_CURATED_END:
            in_ai = False
            continue
        if not in_ai:
            human_lines.append(line)
        else:
            s = line.strip()
            if not s or s.startswith("#"):
                continue
            parts = s.split("\t")
            if len(parts) >= 2:
                w = parts[0].strip()
                code = parts[1].strip()
                wt = int(parts[2].strip()) if len(parts) >= 3 and parts[2].strip().isdigit() else 80
                if w and code:
                    ai_entries.append((w, code, wt))
    while human_lines and not human_lines[-1].strip():
        human_lines.pop()
    return "\n".join(human_lines), ai_entries


def render_custom_phrase(human_prefix: str, ai_entries: list[tuple[str, str, int]]) -> str:
    dedup: dict[tuple[str, str], int] = {}
    for w, code, wt in ai_entries:
        dedup[(w, code)] = max(dedup.get((w, code), 0), wt)
    block = [
        "",
        f"{AI_CURATED_BEGIN} (updated: {now_cst_str()}) ===",
        "# 以下由 AI 词库管家按模式 B 维护，上方人工词条永不改动；支持 QQ Bot「/词库 撤回」一键回滚",
    ]
    for (w, code), wt in sorted(dedup.items(), key=lambda kv: (kv[0][1], kv[0][0])):
        block.append(f"{w}\t{code}\t{wt}")
    block.append(AI_CURATED_END)
    return human_prefix.rstrip("\n") + "\n" + "\n".join(block) + "\n"


def parse_next_word_dat(text: str) -> list[tuple[str, str, int, int]]:
    rows: list[tuple[str, str, int, int]] = []
    for raw in (text or "").splitlines():
        s = raw.strip()
        if not s or s.startswith("#"):
            continue
        parts = s.split("\t")
        if len(parts) >= 4:
            try:
                rows.append((parts[0], parts[1], int(parts[2]), int(parts[3])))
            except Exception:
                continue
    return rows


def render_next_word_dat(rows: list[tuple[str, str, int, int]]) -> str:
    return "".join(f"{a}\t{b}\t{c}\t{t}\n" for a, b, c, t in rows)


class RimeCurator:
    def __init__(self, ref_db_path: str | Path, state: StateStore) -> None:
        self.ref = RimeReference(ref_db_path)
        self.state = state
        self._op_lock = threading.Lock()

    def _dav(self) -> WebDavClient:
        return WebDavClient()

    def _bump_revision(self, nas: WebDavClient, reason: str) -> str:
        rev = f"{int(time.time())}:{reason}"
        try:
            nas.put_text(PATH_REVISION, rev + "\n")
        except Exception:
            pass
        return rev

    def ensure_inbox_ready(self, dav: Optional[WebDavClient] = None) -> None:
        client = dav or self._dav()
        client.mkcol(PATH_INBOX_DIR)
        client.mkcol(f"{PATH_INBOX_DIR}/processed")
        if client.get_bytes(PATH_INBOX_README) is None:
            client.put_text(PATH_INBOX_README, INBOX_README_TEXT)

    def _load_device_userdbs(self, nas: WebDavClient) -> tuple[dict[str, AggregatedWord], list[str], int]:
        agg: dict[str, AggregatedWord] = {}
        devices_seen: list[str] = []
        max_tick = 1000
        for dev in nas.propfind("sync", depth="1"):
            if not dev.is_dir or dev.name in ("ai-curator", ".DS_Store"):
                continue
            txt = nas.get_text(f"sync/{dev.name}/rime_ice.userdb.txt")
            if not txt:
                continue
            devices_seen.append(dev.name)
            tick, entries = parse_userdb_text(txt)
            max_tick = max(max_tick, tick)
            for (py, word), (c_val, _d_val, t_val) in entries.items():
                if c_val <= 0:
                    continue
                item = agg.get(word)
                if item is None:
                    item = AggregatedWord(word=word)
                    agg[word] = item
                item.total_c += c_val
                item.devices.add(dev.name)
                item.pinyin_counts[py] += c_val
                item.max_t = max(item.max_t, t_val)
        return agg, sorted(devices_seen), max_tick

    def _load_typo_feedback(self, dav: WebDavClient, devices: list[str]) -> dict[str, dict[str, Any]]:
        """Aggregate AI-corrected homophone typos across all devices (sync/<dev>/ai_typo_feedback.jsonl)."""
        counts: dict[str, dict[str, Any]] = {}
        for dev in devices:
            txt = dav.get_text(f"sync/{dev}/ai_typo_feedback.jsonl")
            if not txt:
                continue
            for line in txt.splitlines():
                line = line.strip()
                if not line:
                    continue
                try:
                    obj = json.loads(line)
                except Exception:
                    continue
                wrong = str(obj.get("wrong") or "").strip()
                right = str(obj.get("right") or "").strip()
                if not wrong or wrong == right or not is_pure_hanzi(wrong) or not (2 <= len(wrong) <= 6):
                    continue
                rec = counts.setdefault(wrong, {"count": 0, "rights": defaultdict(int), "devices": set()})
                rec["count"] += 1
                if right:
                    rec["rights"][right] += 1
                rec["devices"].add(dev)
        return counts

    def run_curation(
        self,
        *,
        trigger: str = "manual",
        dry_run: bool = False,
        enqueue_notice: bool = True,
        max_review_words: int = 120,
        max_review_pairs: int = 80,
    ) -> dict[str, Any]:
        with self._op_lock:
            run_id = self.state.start_run(trigger=trigger, dry_run=dry_run)
            nas = self._dav()
            self.ensure_inbox_ready(nas)

            # 1. Read current WebDAV state
            agg_words, devices_seen, max_tick = self._load_device_userdbs(nas)
            raw_custom = nas.get_bytes(PATH_CUSTOM_PHRASE)
            raw_drop = nas.get_bytes(PATH_DROP_WORDS)
            raw_reduce = nas.get_bytes(PATH_REDUCE_WORDS)
            raw_next = nas.get_bytes(PATH_NEXT_WORD)
            raw_ai_userdb = nas.get_bytes(PATH_AI_USERDB)

            custom_text = raw_custom.decode("utf-8", errors="replace") if raw_custom else ""
            drop_text = raw_drop.decode("utf-8", errors="replace") if raw_drop else ""
            reduce_text = raw_reduce.decode("utf-8", errors="replace") if raw_reduce else ""
            next_text = raw_next.decode("utf-8", errors="replace") if raw_next else ""
            ai_userdb_text = raw_ai_userdb.decode("utf-8", errors="replace") if raw_ai_userdb else ""

            human_prefix, ai_custom_entries = split_custom_phrase(custom_text)
            drop_list = parse_lua_string_array(drop_text)
            drop_set = set(drop_list)
            reduce_map = parse_lua_string_map(reduce_text)
            next_rows = parse_next_word_dat(next_text)
            ai_tick_prev, ai_userdb_entries = parse_userdb_text(ai_userdb_text)
            existing_ai_words = {w for (_py, w) in ai_userdb_entries.keys()}
            existing_custom_words = {w for (w, _c, _wt) in ai_custom_entries}

            # 2. Select unreviewed userdb candidates (pure Hanzi, len 2..10, NOT in fog-rime ref, NOT sensitive)
            userdb_candidates: list[dict[str, Any]] = []
            cand_meta: dict[str, AggregatedWord] = {}
            for word, info in sorted(
                agg_words.items(),
                key=lambda kv: (-len(kv[1].devices), -kv[1].total_c, kv[0]),
            ):
                if not is_pure_hanzi(word) or not (2 <= len(word) <= 10):
                    continue
                if is_sensitive(word):
                    continue
                if word in drop_set or word in existing_ai_words or word in existing_custom_words:
                    continue
                if self.ref.has_word(word):
                    continue
                if self.state.is_rejected("drop_garbage", word) and self.state.is_rejected("promote_userdb", word):
                    continue
                prev = self.state.get_reviewed("userdb", word)
                # Re-review only if unseen or frequency increased meaningfully (+3)
                if prev is not None and info.total_c < int(prev["seen_count"]) + 3:
                    continue
                userdb_candidates.append(
                    {
                        "word": word,
                        "total_c": info.total_c,
                        "device_count": len(info.devices),
                        "observed_pinyin": info.best_pinyin(),
                    }
                )
                cand_meta[word] = info
                if len(userdb_candidates) >= max_review_words:
                    break

            # 3. Select unreviewed single-count next_word_user.dat pairs
            next_candidates: list[dict[str, Any]] = []
            for a, b, cnt, _ts in next_rows:
                if cnt != 1:
                    continue
                key = f"{a}\t{b}"
                if is_sensitive(a) or is_sensitive(b):
                    continue
                if self.state.get_reviewed("next_word", key) is not None:
                    continue
                next_candidates.append({"key": key, "prev": a, "next": b})
                if len(next_candidates) >= max_review_pairs:
                    break

            # 4. Scan WebDAV ai-inbox/ for user-dropped domain files
            inbox_files: list[str] = []
            inbox_terms_raw: list[tuple[str, dict[str, Any]]] = []
            for item in nas.propfind(PATH_INBOX_DIR, depth="1"):
                if item.is_dir or item.name == "README.txt":
                    continue
                if not item.name.lower().endswith((".txt", ".md")):
                    continue
                rel = f"{PATH_INBOX_DIR}/{item.name}"
                content = nas.get_text(rel)
                if not content:
                    continue
                scrubbed = scrub_text_for_inbox(content)
                extracted = extract_inbox_terms(scrubbed)
                inbox_files.append(item.name)
                for term in extracted:
                    inbox_terms_raw.append((item.name, term))

            # 5. Call OpenAI-compatible AI reviewer
            ai_word_verdicts = review_userdb_batch(userdb_candidates) if userdb_candidates else []
            ai_pair_verdicts = review_next_word_batch(next_candidates) if next_candidates else []

            # 6. Apply Mode B decision matrix
            auto_dropped_words: list[str] = []
            auto_promoted_words: list[tuple[str, str, str]] = []  # (word, py, flypy)
            auto_pruned_pairs: list[str] = []
            pending_added_items: list[dict[str, Any]] = []

            for v in ai_word_verdicts:
                w = v["word"]
                action = v["action"]
                conf = v["confidence"]
                reason = v["reason"]
                info = cand_meta[w]
                if not dry_run:
                    self.state.upsert_reviewed("userdb", w, info.total_c, action, conf, reason)

                if action == "drop_garbage":
                    if self.state.is_rejected("drop_garbage", w):
                        continue
                    if info.total_c == 1 and conf >= 0.90:
                        if w not in drop_set:
                            drop_list.append(w)
                            drop_set.add(w)
                            auto_dropped_words.append(w)
                    elif (info.total_c >= 2 and conf >= 0.85) or (info.total_c == 1 and conf >= 0.78):
                        risk = f"高频词({info.total_c}次)删词需确认" if info.total_c >= 2 else f"中置信度({conf:.2f})删词需确认"
                        pid = None if dry_run else self.state.add_pending(
                            run_id=run_id,
                            kind="drop_garbage",
                            word=w,
                            pinyin=info.best_pinyin(),
                            flypy_code="",
                            reason=reason,
                            confidence=conf,
                            risk_reason=risk,
                        )
                        if dry_run or pid is not None:
                            pending_added_items.append({"kind": "drop_garbage", "word": w, "reason": reason, "risk": risk})

                elif action in ("promote_userdb", "promote_top1"):
                    if self.state.is_rejected("promote_userdb", w) and action == "promote_userdb":
                        continue
                    # Deterministic schema-exact Flypy validation (rejects ANY AI pinyin hallucination!)
                    norm_py, flypy = self.ref.pinyin_to_flypy(v["standard_pinyin"] or info.best_pinyin(), expected_hanzi_len=len(w))
                    if not norm_py or not flypy:
                        continue
                    if len(w) > 8:
                        continue

                    high_freq_cross = (len(info.devices) >= 2 and conf >= 0.85) or (info.total_c >= 5 and conf >= 0.85) or (info.total_c >= 4 and conf >= 0.88)
                    if high_freq_cross:
                        # Low risk: add into sync/ai-curator/rime_ice.userdb.txt (full-sentence grammar friendly)
                        tick_now = self.state.next_ai_userdb_tick(max(max_tick, ai_tick_prev)) if not dry_run else max_tick + 1
                        ai_userdb_entries[(norm_py, w)] = (max(3, info.total_c), float(max(3, info.total_c)), tick_now)
                        existing_ai_words.add(w)
                        auto_promoted_words.append((w, norm_py, flypy))
                        # If AI also requested top-1 override, gate short/colliding codes as high-risk approval
                        if action == "promote_top1" and not self.state.is_rejected("promote_top1", w):
                            is_hi, detail = self.ref.check_top1_collision(w, flypy)
                            if is_hi:
                                pid = None if dry_run else self.state.add_pending(
                                    run_id=run_id,
                                    kind="promote_top1",
                                    word=w,
                                    pinyin=norm_py,
                                    flypy_code=flypy,
                                    reason=reason,
                                    confidence=conf,
                                    risk_reason=detail,
                                )
                                if dry_run or pid is not None:
                                    pending_added_items.append({"kind": "promote_top1", "word": w, "code": flypy, "risk": detail})
                    elif conf >= 0.78 and info.total_c >= 2:
                        kind = "promote_top1" if action == "promote_top1" else "promote_userdb"
                        if self.state.is_rejected(kind, w):
                            continue
                        is_hi, detail = self.ref.check_top1_collision(w, flypy)
                        risk = detail if kind == "promote_top1" else f"单设备/中频({info.total_c}次)新词确认"
                        pid = None if dry_run else self.state.add_pending(
                            run_id=run_id,
                            kind=kind,
                            word=w,
                            pinyin=norm_py,
                            flypy_code=flypy,
                            reason=reason,
                            confidence=conf,
                            risk_reason=risk,
                        )
                        if dry_run or pid is not None:
                            pending_added_items.append({"kind": kind, "word": w, "code": flypy, "risk": risk})

            # Process inbox extracted terms (low-risk auto-promote into ai-curator userdb if conf >= 0.85)
            for fname, term in inbox_terms_raw:
                w = term["word"]
                conf = term["confidence"]
                reason = term["reason"]
                if not is_pure_hanzi(w) or not (2 <= len(w) <= 8) or is_sensitive(w):
                    continue
                if self.ref.has_word(w) or w in existing_ai_words or w in drop_set:
                    continue
                norm_py, flypy = self.ref.pinyin_to_flypy(term["standard_pinyin"], expected_hanzi_len=len(w))
                if not norm_py or not flypy:
                    continue
                if conf >= 0.85:
                    tick_now = self.state.next_ai_userdb_tick(max(max_tick, ai_tick_prev)) if not dry_run else max_tick + 1
                    ai_userdb_entries[(norm_py, w)] = (5, 5.0, tick_now)
                    existing_ai_words.add(w)
                    auto_promoted_words.append((w, norm_py, flypy))
                elif conf >= 0.72:
                    pid = None if dry_run else self.state.add_pending(
                        run_id=run_id,
                        kind="promote_userdb",
                        word=w,
                        pinyin=norm_py,
                        flypy_code=flypy,
                        reason=f"投喂({fname}): {reason}",
                        confidence=conf,
                        risk_reason=f"投喂词中置信度({conf:.2f})",
                        source="ai-inbox",
                    )
                    if dry_run or pid is not None:
                        pending_added_items.append({"kind": "promote_userdb", "word": w, "code": flypy, "risk": "投喂词待确认"})

            # Process next_word_user.dat denoising
            prune_pair_keys: set[str] = set()
            for pv in ai_pair_verdicts:
                k = pv["key"]
                if not dry_run:
                    self.state.upsert_reviewed("next_word", k, 1, pv["action"], pv["confidence"], pv["reason"])
                if pv["action"] == "drop_garbage" and pv["confidence"] >= 0.90:
                    prune_pair_keys.add(k)
                    auto_pruned_pairs.append(k.replace("\t", "→"))

            if prune_pair_keys:
                next_rows = [r for r in next_rows if f"{r[0]}\t{r[1]}" not in prune_pair_keys]

            # 6b. Process cross-device AI typo feedback (>= 3 corrections -> soft-demote in reduce_freq_words.lua)
            auto_demoted_typos: list[str] = []
            typo_fb = self._load_typo_feedback(nas, devices_seen)
            for wrong, rec in typo_fb.items():
                if rec["count"] < 3:
                    continue
                if wrong in drop_set or wrong in reduce_map or self.state.is_rejected("drop_garbage", wrong):
                    continue
                w_weight = self.ref.word_weight(wrong)
                # Safety guard: never auto-demote ultra-common dictionary words (weight >= 30000)
                if w_weight is not None and w_weight >= 30000:
                    continue
                py_raw = ""
                if wrong in agg_words:
                    py_raw = agg_words[wrong].best_pinyin()
                if not py_raw and rec["rights"]:
                    top_right = max(rec["rights"].items(), key=lambda kv: kv[1])[0]
                    if top_right in agg_words:
                        py_raw = agg_words[top_right].best_pinyin()
                full_py = re.sub(r"[^a-z]", "", py_raw.lower()) if py_raw else ""
                if full_py:
                    reduce_map[wrong] = [full_py]
                    auto_demoted_typos.append(f"{wrong}({full_py})")
                elif w_weight is None:
                    drop_list.append(wrong)
                    drop_set.add(wrong)
                    auto_dropped_words.append(wrong)

            # 7. Snapshot + atomic write back to WebDAV if anything changed
            files_to_write: dict[str, bytes] = {}
            pre_snapshot: dict[str, Optional[bytes]] = {}
            if auto_demoted_typos:
                pre_snapshot[PATH_REDUCE_WORDS] = raw_reduce
                files_to_write[PATH_REDUCE_WORDS] = format_lua_string_map("reduce_freq_words", reduce_map).encode("utf-8")
                pre_snapshot[PATH_CUSTOM_PHRASE] = raw_custom
                files_to_write[PATH_CUSTOM_PHRASE] = render_custom_phrase(human_prefix, ai_custom_entries).encode("utf-8")
            if auto_dropped_words:
                pre_snapshot[PATH_DROP_WORDS] = raw_drop
                files_to_write[PATH_DROP_WORDS] = format_lua_array("drop_words", drop_list).encode("utf-8")
                # Bump managed timestamp in custom_phrase_double.txt so Android/macOS auto-trigger Rime redeploy
                pre_snapshot[PATH_CUSTOM_PHRASE] = raw_custom
                files_to_write[PATH_CUSTOM_PHRASE] = render_custom_phrase(human_prefix, ai_custom_entries).encode("utf-8")
            if auto_pruned_pairs:
                pre_snapshot[PATH_NEXT_WORD] = raw_next
                files_to_write[PATH_NEXT_WORD] = render_next_word_dat(next_rows).encode("utf-8")
            if auto_promoted_words:
                pre_snapshot[PATH_AI_USERDB] = raw_ai_userdb
                latest_tick = int(self.state.get_meta("ai_userdb_tick", str(max(max_tick, ai_tick_prev) + 1)))
                files_to_write[PATH_AI_USERDB] = render_ai_userdb(latest_tick, ai_userdb_entries).encode("utf-8")

            snap_id = None
            if files_to_write and not dry_run:
                snap_id = self.state.save_snapshot(run_id, f"auto_run:{trigger}", pre_snapshot)
                for rel, data in files_to_write.items():
                    nas.put_bytes(rel, data)
                self._bump_revision(nas, f"run_{run_id}")
                # Move processed inbox files
                ts_tag = time.strftime("%Y%m%d-%H%M%S")
                for fname in inbox_files:
                    nas.move(f"{PATH_INBOX_DIR}/{fname}", f"{PATH_INBOX_DIR}/processed/{ts_tag}_{fname}")

            auto_total = len(auto_dropped_words) + len(auto_promoted_words) + len(auto_pruned_pairs) + len(auto_demoted_typos)
            all_pending = self.state.list_pending()
            summary = {
                "run_id": run_id,
                "trigger": trigger,
                "dry_run": dry_run,
                "devices": devices_seen,
                "scanned_words": len(userdb_candidates),
                "scanned_pairs": len(next_candidates),
                "inbox_files": inbox_files,
                "auto_dropped": auto_dropped_words,
                "auto_promoted": [w for w, _p, _f in auto_promoted_words],
                "auto_pruned_pairs": auto_pruned_pairs,
                "auto_demoted_typos": auto_demoted_typos,
                "pending_added": len(pending_added_items),
                "pending_total": len(all_pending),
                "snapshot_id": snap_id,
            }
            self.state.finish_run(run_id, auto_total, len(pending_added_items), summary)

            report_text = self.format_run_report(summary, all_pending)
            outbox_id = None
            # Only enqueue proactive QQ push if there are actual changes or pending items (protect 4/month quota!)
            if enqueue_notice and not dry_run and (auto_total > 0 or len(pending_added_items) > 0):
                outbox_id = self.state.enqueue_outbox("curation_digest", report_text)

            summary["report_text"] = report_text
            summary["outbox_id"] = outbox_id
            return summary

    def approve_pending(self, indices: Optional[list[int]] = None) -> dict[str, Any]:
        """Approve all or 1-based selected pending items and apply to WebDAV with snapshot."""
        with self._op_lock:
            pending = self.state.list_pending()
            if not pending:
                return {"ok": True, "applied": 0, "message": "当前没有待审批的高风险词条。"}
            if indices:
                selected = [pending[i - 1] for i in indices if 1 <= i <= len(pending)]
            else:
                selected = pending
            if not selected:
                return {"ok": False, "applied": 0, "message": f"编号超出范围（当前共 {len(pending)} 条）。"}

            nas = self._dav()
            raw_custom = nas.get_bytes(PATH_CUSTOM_PHRASE)
            raw_drop = nas.get_bytes(PATH_DROP_WORDS)
            raw_ai_userdb = nas.get_bytes(PATH_AI_USERDB)

            human_prefix, ai_custom_entries = split_custom_phrase(raw_custom.decode("utf-8", errors="replace") if raw_custom else "")
            drop_list = parse_lua_string_array(raw_drop.decode("utf-8", errors="replace") if raw_drop else "")
            drop_set = set(drop_list)
            ai_tick_prev, ai_userdb_entries = parse_userdb_text(raw_ai_userdb.decode("utf-8", errors="replace") if raw_ai_userdb else "")

            pre_snapshot: dict[str, Optional[bytes]] = {}
            files_to_write: dict[str, bytes] = {}
            applied_desc: list[str] = []
            resolved_ids: list[int] = []

            touch_custom = False
            touch_drop = False
            touch_userdb = False

            for item in selected:
                kind = item["kind"]
                w = item["word"]
                py = item["pinyin"]
                code = item["flypy_code"]
                if kind == "drop_garbage":
                    if w not in drop_set:
                        drop_list.append(w)
                        drop_set.add(w)
                        touch_drop = True
                        touch_custom = True
                    applied_desc.append(f"屏蔽「{w}」")
                elif kind == "promote_top1" and code:
                    ai_custom_entries.append((w, code, 88))
                    touch_custom = True
                    applied_desc.append(f"置顶「{w}」({code})")
                elif kind == "promote_userdb" and py:
                    tick_now = self.state.next_ai_userdb_tick(max(1000, ai_tick_prev))
                    ai_userdb_entries[(py, w)] = (5, 5.0, tick_now)
                    touch_userdb = True
                    applied_desc.append(f"收录「{w}」({code})")
                resolved_ids.append(int(item["id"]))

            if touch_drop:
                pre_snapshot[PATH_DROP_WORDS] = raw_drop
                files_to_write[PATH_DROP_WORDS] = format_lua_array("drop_words", drop_list).encode("utf-8")
            if touch_custom:
                pre_snapshot[PATH_CUSTOM_PHRASE] = raw_custom
                files_to_write[PATH_CUSTOM_PHRASE] = render_custom_phrase(human_prefix, ai_custom_entries).encode("utf-8")
            if touch_userdb:
                pre_snapshot[PATH_AI_USERDB] = raw_ai_userdb
                latest_tick = int(self.state.get_meta("ai_userdb_tick", str(ai_tick_prev + 1)))
                files_to_write[PATH_AI_USERDB] = render_ai_userdb(latest_tick, ai_userdb_entries).encode("utf-8")

            snap_id = None
            if files_to_write:
                snap_id = self.state.save_snapshot(None, "approve_pending", pre_snapshot)
                for rel, data in files_to_write.items():
                    nas.put_bytes(rel, data)
                self._bump_revision(nas, f"approve_{len(resolved_ids)}")
            self.state.resolve_pending(resolved_ids, "approved")
            msg = sanitize_for_qq_official(
                f"已审批并写入云端词库（共 {len(resolved_ids)} 项）："
                + "、".join(applied_desc)
                + ("\nMac 每小时、Android 每 4 小时自动同步生效；如需撤销回复「撤回」。" if snap_id else "")
            )
            return {"ok": True, "applied": len(resolved_ids), "snapshot_id": snap_id, "message": msg}

    def reject_pending(self, indices: Optional[list[int]] = None) -> dict[str, Any]:
        with self._op_lock:
            pending = self.state.list_pending()
            if not pending:
                return {"ok": True, "rejected": 0, "message": "当前没有待审批项。"}
            selected = [pending[i - 1] for i in indices if 1 <= i <= len(pending)] if indices else pending
            if not selected:
                return {"ok": False, "rejected": 0, "message": f"编号超出范围（当前共 {len(pending)} 条）。"}
            ids = []
            words = []
            for item in selected:
                ids.append(int(item["id"]))
                self.state.add_rejected(item["kind"], item["word"])
                words.append(item["word"])
            self.state.resolve_pending(ids, "rejected")
            return {
                "ok": True,
                "rejected": len(ids),
                "message": sanitize_for_qq_official(f"已忽略并加入永不推荐列表（共 {len(ids)} 项）：" + "、".join(words)),
            }

    def rollback_last(self) -> dict[str, Any]:
        with self._op_lock:
            snap = self.state.latest_active_snapshot()
            if not snap:
                return {"ok": False, "message": "没有可撤回的词库快照。"}
            nas = self._dav()
            sdir = self.state.snapshot_dir / snap["id"]
            restored: list[str] = []
            for rel_path, fname in snap["files"].items():
                if fname is None:
                    # Restore empty default for previously absent AI-only file
                    if rel_path == PATH_AI_USERDB:
                        nas.put_text(rel_path, render_ai_userdb(self.state.next_ai_userdb_tick(1000), {}))
                        restored.append(rel_path.rsplit("/", 1)[-1])
                else:
                    data = (sdir / fname).read_bytes()
                    nas.put_bytes(rel_path, data)
                    restored.append(rel_path.rsplit("/", 1)[-1])
            self.state.mark_snapshot_rolled_back(snap["id"])
            self._bump_revision(nas, f"rollback_{snap['id']}")
            return {
                "ok": True,
                "snapshot_id": snap["id"],
                "message": sanitize_for_qq_official(
                    f"已撤回快照 {snap['id']}（恢复 {len(restored)} 个文件：" + "、".join(restored) + "），三端下次同步即还原。"
                ),
            }

    def manual_add(self, word: str, code_or_py: str = "") -> dict[str, Any]:
        with self._op_lock:
            w = word.strip()
            if not w or is_sensitive(w):
                return {"ok": False, "message": "词条为空或包含敏感内容，已拦截。"}
            nas = self._dav()
            raw_custom = nas.get_bytes(PATH_CUSTOM_PHRASE)
            raw_ai_userdb = nas.get_bytes(PATH_AI_USERDB)
            human_prefix, ai_custom_entries = split_custom_phrase(raw_custom.decode("utf-8", errors="replace") if raw_custom else "")
            ai_tick_prev, ai_userdb_entries = parse_userdb_text(raw_ai_userdb.decode("utf-8", errors="replace") if raw_ai_userdb else "")

            arg = code_or_py.strip().lower()
            if arg and " " not in arg and arg.isalpha():
                # Explicit flypy/custom code -> add directly to custom_phrase_double.txt AI section
                snap_id = self.state.save_snapshot(None, f"manual_add:{w}", {PATH_CUSTOM_PHRASE: raw_custom})
                ai_custom_entries.append((w, arg, 92))
                nas.put_text(PATH_CUSTOM_PHRASE, render_custom_phrase(human_prefix, ai_custom_entries))
                self._bump_revision(nas, "manual_add_top1")
                return {"ok": True, "snapshot_id": snap_id, "message": f"已置顶「{w}」({arg}) 到三端定制短语，下次同步生效。"}

            # Otherwise ask AI for standard pinyin (or validate user-supplied full pinyin) and add to ai-curator userdb
            if arg:
                py_src = arg
            else:
                verdicts = review_userdb_batch([{"word": w, "total_c": 10, "device_count": 3, "observed_pinyin": ""}])
                py_src = verdicts[0]["standard_pinyin"] if verdicts else ""
            if is_pure_hanzi(w):
                norm_py, flypy = self.ref.pinyin_to_flypy(py_src, expected_hanzi_len=len(w))
                if not norm_py or not flypy:
                    return {"ok": False, "message": f"无法确定「{w}」的准确全拼，请带双拼码重试，例如：/词库 加词 {w} <双拼码>"}
                snap_id = self.state.save_snapshot(None, f"manual_add:{w}", {PATH_AI_USERDB: raw_ai_userdb})
                tick_now = self.state.next_ai_userdb_tick(max(1000, ai_tick_prev))
                ai_userdb_entries[(norm_py, w)] = (8, 8.0, tick_now)
                nas.put_text(PATH_AI_USERDB, render_ai_userdb(tick_now, ai_userdb_entries))
                self._bump_revision(nas, "manual_add_userdb")
                return {"ok": True, "snapshot_id": snap_id, "message": f"已收录「{w}」（全拼 {norm_py} / 双拼 {flypy}）到三端词库。"}
            return {"ok": False, "message": f"非纯汉字词条请指定编码：/词库 加词 {w} <编码>"}

    def manual_drop(self, word: str) -> dict[str, Any]:
        with self._op_lock:
            w = word.strip()
            if not w:
                return {"ok": False, "message": "请提供要屏蔽的词条，例如：/词库 删词 味蕾控产出"}
            nas = self._dav()
            raw_drop = nas.get_bytes(PATH_DROP_WORDS)
            raw_custom = nas.get_bytes(PATH_CUSTOM_PHRASE)
            drop_list = parse_lua_string_array(raw_drop.decode("utf-8", errors="replace") if raw_drop else "")
            if w in drop_list:
                return {"ok": True, "message": f"「{w}」已在三端屏蔽列表中。"}
            snap_id = self.state.save_snapshot(
                None,
                f"manual_drop:{w}",
                {PATH_DROP_WORDS: raw_drop, PATH_CUSTOM_PHRASE: raw_custom},
            )
            drop_list.append(w)
            nas.put_text(PATH_DROP_WORDS, format_lua_array("drop_words", drop_list))
            human_prefix, ai_custom_entries = split_custom_phrase(raw_custom.decode("utf-8", errors="replace") if raw_custom else "")
            nas.put_text(PATH_CUSTOM_PHRASE, render_custom_phrase(human_prefix, ai_custom_entries))
            self._bump_revision(nas, "manual_drop")
            return {"ok": True, "snapshot_id": snap_id, "message": f"已将「{w}」加入三端屏蔽表，下次同步自动生效。"}

    def _format_pending_lines(self, items: list[dict[str, Any]]) -> list[str]:
        out: list[str] = []
        for idx, it in enumerate(items, 1):
            tag = {"drop_garbage": "删词", "promote_top1": "置顶", "promote_userdb": "加词"}.get(it["kind"], it["kind"])
            code_str = f"({it['flypy_code']})" if it.get("flypy_code") else ""
            # Extract compact count/collision hint without verbose boilerplate
            risk = str(it.get("risk_reason") or "")
            m_cnt = re.search(r"(\d+次)", risk)
            cnt_str = f"·{m_cnt.group(1)}" if m_cnt else ""
            detail = str(it.get("reason") or "").strip()
            if "撞码" in risk or "短码" in risk:
                detail = risk
            elif detail and cnt_str:
                detail = f"{cnt_str[1:]}·{detail}"
            elif cnt_str:
                detail = cnt_str[1:]
            else:
                detail = detail or risk
            out.append(f"{idx}. [{tag}] {it['word']}{code_str} — {detail}")
        return out

    def format_run_report(self, summary: dict[str, Any], all_pending: list[dict[str, Any]]) -> str:
        lines = [f"【Rime 词库管家 · 模式B】({now_cst_str()})"]
        devs = "/".join(summary.get("devices") or []) or "无"
        lines.append(f"已扫描：{devs}｜候选词 {summary.get('scanned_words', 0)}｜联想对 {summary.get('scanned_pairs', 0)}")
        if summary.get("inbox_files"):
            lines.append("已处理投喂：" + "、".join(summary["inbox_files"][:5]))

        auto_dropped = summary.get("auto_dropped") or []
        auto_promoted = summary.get("auto_promoted") or []
        auto_pruned = summary.get("auto_pruned_pairs") or []
        auto_demoted = summary.get("auto_demoted_typos") or []
        if auto_dropped or auto_promoted or auto_pruned or auto_demoted:
            lines.append("【已自动生效】")
            if auto_promoted:
                lines.append(f"• 收录 {len(auto_promoted)} 条：" + "、".join(auto_promoted))
            if auto_dropped:
                lines.append(f"• 屏蔽脏词 {len(auto_dropped)} 条：" + "、".join(auto_dropped))
            if auto_pruned:
                lines.append(f"• 净化联想 {len(auto_pruned)} 条：" + "、".join(auto_pruned))
            if auto_demoted:
                lines.append(f"• AI 纠错降权 {len(auto_demoted)} 条：" + "、".join(auto_demoted))
        else:
            lines.append("【自动变更】本轮无新增低风险变更。")

        if all_pending:
            lines.append(f"【待你拍板（共 {len(all_pending)} 项）】")
            lines.extend(self._format_pending_lines(all_pending))
            lines.append("直接回复：确认｜确认 1 2｜忽略 6｜撤回")
        else:
            lines.append("如需撤销本轮改动，直接回复：撤回")
        return sanitize_for_qq_official("\n".join(lines))

    def format_status_text(self) -> str:
        latest = self.state.latest_run()
        pending = self.state.list_pending()
        quota = self.state.quota_status()
        snaps = self.state.snapshot_count()
        lines = ["【Rime AI 词库管家状态】"]
        if latest:
            s = latest.get("summary") or {}
            lines.append(
                f"最近运行：{latest.get('finished_at') or latest.get('started_at')}（{latest.get('trigger')}）"
            )
            lines.append(
                f"上次自动生效 {latest.get('auto_applied', 0)} 项｜可回滚快照 {snaps} 份"
            )
            if s.get("devices"):
                lines.append("已纳管三端：" + " / ".join(s["devices"]))
        else:
            lines.append("尚未执行过整理，可发送「/词库 整理」立即启动。")
        lines.append(
            f"本月 QQ 主动推送统计：官方 {quota['qq_official_used']} 条 / OneBot {quota['aiocqhttp_used']} 条（每日 21:00 增量整理）"
        )
        if pending:
            lines.append(f"【待你拍板（共 {len(pending)} 项）】")
            lines.extend(self._format_pending_lines(pending))
            lines.append("直接回复：确认｜确认 1 2｜忽略 6｜撤回")
        else:
            lines.append("当前无待审批项。")
            lines.append("指令：/词库 整理｜/词库 加词 <词>｜/词库 删词 <词>｜/词库 撤回")
        return sanitize_for_qq_official("\n".join(lines))
