"""OpenAI-compatible AI reviewer for Rime personal dictionary curation (strict JSON, zero Flypy guessing)."""
from __future__ import annotations

import json
import os
import re
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any


def _env(name: str, default: str = "") -> str:
    return os.environ.get(name, default).strip()


def _load_api_key() -> str:
    direct = _env("AI_API_KEY")
    if direct:
        return direct
    key_file = _env("AI_API_KEY_FILE")
    if key_file and Path(key_file).expanduser().is_file():
        key = Path(key_file).expanduser().read_text(encoding="utf-8").strip()
        if key:
            return key
    raise RuntimeError("AI_API_KEY (or AI_API_KEY_FILE) is not configured")


def _extract_json(text: str) -> Any:
    s = (text or "").strip()
    m = re.search(r"```(?:json)?\s*([\s\S]*?)```", s)
    if m:
        s = m.group(1).strip()
    try:
        return json.loads(s)
    except json.JSONDecodeError:
        m2 = re.search(r"\{[\s\S]*\}", s)
        if m2:
            return json.loads(m2.group(0))
        raise


def _chat_json(system_prompt: str, user_payload: Any, *, timeout: int = 75) -> Any:
    import sys
    api_key = _load_api_key()
    endpoint = _env("AI_API_URL", "https://api.openai.com/v1/chat/completions")
    primary = _env("CURATOR_PRIMARY_MODEL", "gpt-4o-mini")
    fallback = _env("CURATOR_FALLBACK_MODEL", "deepseek-chat")
    tertiary = _env("CURATOR_TERTIARY_MODEL", "")
    models = [m for m in (primary, fallback, tertiary) if m]

    last_err: Exception | None = None
    for model in models:
        body = json.dumps(
            {
                "model": model,
                "temperature": 0.1,
                "messages": [
                    {"role": "system", "content": system_prompt},
                    {"role": "user", "content": json.dumps(user_payload, ensure_ascii=False)},
                ],
            },
            ensure_ascii=False,
        ).encode("utf-8")
        req = urllib.request.Request(
            endpoint,
            data=body,
            headers={
                "Authorization": f"Bearer {api_key}",
                "Content-Type": "application/json",
                "User-Agent": "rime-curator/1.0",
            },
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = json.loads(resp.read().decode("utf-8"))
            content = raw["choices"][0]["message"]["content"]
            return _extract_json(content)
        except Exception as err:
            print(f"[rime-curator] ai_reviewer model={model} failed: {type(err).__name__}: {err}", file=sys.stderr, flush=True)
            last_err = err
            continue
    raise RuntimeError(f"AI review failed across models: {type(last_err).__name__}: {last_err}")


_USERDB_SYSTEM = """你是 Rime（雾凇拼音+小鹤双拼+万象语法模型）个人词库治理专家。
输入是一批用户多端真实输入历史中出现、但不在主词库里的候选中文词条（含 total_c 总频次、device_count 出现设备数、observed_pinyin 观测全拼）。

请严格返回 JSON 对象：{"items": [ ... ]}，每项包含：
- "word": 原样返回输入词
- "action": 只能是以下 4 个值之一：
  1. "drop_garbage": 明显手滑误打、同音错别字、无意义截断碎词（例如把“为了控产出”打成“味蕾控产出”，或“站立面开的”“脱不出”）。重要规则：用户常打技术/运维/口语简称（如“控产出/为了控产出/热更/远控”），这类简称不是病句！且 total_c >= 3 或 device_count >= 2 的词极可能是用户故意反复使用的真实表达，除非存在明显同音错别字，否则绝不要判为 drop_garbage！宁可放过，绝不误杀。
  2. "promote_userdb": 语义自然合理、值得长期记住的专属常用词/技术专有名词/高频口语短句（参与整句组词，不强抢首选项）。
  3. "promote_top1": 仅用于极其稳定且用户极高频使用、值得置顶为首选项的 2~4 字核心常用词（非常克制，绝大多数好词选 promote_userdb 即可）。
  4. "keep_ignore": 临时性普通片段、不确定、或无需特殊处理的词。
- "confidence": 0.0~1.0 的置信度（只有极确定才给 >=0.90）
- "standard_pinyin": 当 action 为 promote_userdb 或 promote_top1 时，必须给出每个汉字对应的标准无声调全拼，空格分隔（如 "wei le kong chan chu"，ü 写作 v，严禁输出双拼编码！）；其他 action 可填空字符串。
- "reason": 4~14 字简明中文理由。

严禁捏造输入里没有的 word；严禁输出任何解释性前后缀，只输出纯 JSON。"""


def review_userdb_batch(candidates: list[dict[str, Any]]) -> list[dict[str, Any]]:
    if not candidates:
        return []
    allowed = {c["word"] for c in candidates}
    results: list[dict[str, Any]] = []
    chunk_size = 20
    for i in range(0, len(candidates), chunk_size):
        batch = candidates[i : i + chunk_size]
        res = _chat_json(_USERDB_SYSTEM, {"candidates": batch})
        items = res.get("items", []) if isinstance(res, dict) else []
        for it in items:
            if not isinstance(it, dict):
                continue
            w = str(it.get("word") or "").strip()
            if w not in allowed:
                continue
            action = str(it.get("action") or "keep_ignore").strip()
            if action not in ("drop_garbage", "promote_userdb", "promote_top1", "keep_ignore"):
                action = "keep_ignore"
            try:
                conf = float(it.get("confidence", 0.0))
            except Exception:
                conf = 0.0
            results.append(
                {
                    "word": w,
                    "action": action,
                    "confidence": max(0.0, min(1.0, conf)),
                    "standard_pinyin": str(it.get("standard_pinyin") or "").strip(),
                    "reason": str(it.get("reason") or "").strip()[:30],
                }
            )
    return results


_NEXT_WORD_SYSTEM = """你是中文输入法“下一词联想”词对清洗专家。
输入是一批用户历史中仅出现过 1 次的相邻词对 (prev -> next)。
请判断它们是“自然的中文高频衔接”（keep）还是“误打/断句错位/乱拼接的垃圾搭配”（drop_garbage）。

严格返回 JSON 对象：{"items": [{"key": "prev\\tnext", "action": "keep"|"drop_garbage", "confidence": 0.0-1.0, "reason": "简短理由"}]}。
原则：正常口语、技术/日常搭配一律 keep（如 顺着->网线、获取->模型、项目->代码、看看->我的）；只有明显语义断裂、错别字或无意义碎片（如 站立面->开的、差了点->脱不出）才给 drop_garbage 且 confidence >= 0.90。"""


def review_next_word_batch(pairs: list[dict[str, Any]]) -> list[dict[str, Any]]:
    if not pairs:
        return []
    allowed = {p["key"] for p in pairs}
    results: list[dict[str, Any]] = []
    chunk_size = 30
    for i in range(0, len(pairs), chunk_size):
        batch = pairs[i : i + chunk_size]
        res = _chat_json(_NEXT_WORD_SYSTEM, {"pairs": batch})
        items = res.get("items", []) if isinstance(res, dict) else []
        for it in items:
            if not isinstance(it, dict):
                continue
            k = str(it.get("key") or "")
            if k not in allowed:
                continue
            action = str(it.get("action") or "keep").strip()
            if action not in ("keep", "drop_garbage"):
                action = "keep"
            try:
                conf = float(it.get("confidence", 0.0))
            except Exception:
                conf = 0.0
            results.append(
                {
                    "key": k,
                    "action": action,
                    "confidence": max(0.0, min(1.0, conf)),
                    "reason": str(it.get("reason") or "").strip()[:30],
                }
            )
    return results


_INBOX_SYSTEM = """你是中文输入法个人领域词库抽取专家。
给定一段用户主动投喂的脱敏文本，请从中抽取“值得加入个人 Rime 词库的纯中文专有名词、技术术语、固定业务/领域词组”（2~8 个汉字，不含通用基础词如“可以/我们/系统/文件”）。

严格返回 JSON 对象：{"terms": [{"word": "纯中文词", "standard_pinyin": "标准空格分隔无声调全拼(ü用v)", "confidence": 0.0-1.0, "reason": "简短领域说明"}]}。
最多返回 40 个最有价值的专业/专属词；若文本无合适专有词，返回 {"terms": []}。"""


def extract_inbox_terms(scrubbed_text: str) -> list[dict[str, Any]]:
    text = (scrubbed_text or "").strip()
    if len(text) < 6:
        return []
    res = _chat_json(_INBOX_SYSTEM, {"text": text[:12000]})
    terms = res.get("terms", []) if isinstance(res, dict) else []
    out: list[dict[str, Any]] = []
    seen = set()
    for t in terms:
        if not isinstance(t, dict):
            continue
        w = str(t.get("word") or "").strip()
        if not w or w in seen:
            continue
        seen.add(w)
        try:
            conf = float(t.get("confidence", 0.0))
        except Exception:
            conf = 0.0
        out.append(
            {
                "word": w,
                "standard_pinyin": str(t.get("standard_pinyin") or "").strip(),
                "confidence": max(0.0, min(1.0, conf)),
                "reason": str(t.get("reason") or "投喂领域词").strip()[:30],
            }
        )
    return out
