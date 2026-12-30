"""Standalone AstrBot v4.29+ plugin for owner-only QQ DM control of rime-curator (safe coexistence with other DM plugins)."""
from __future__ import annotations

import asyncio
import json
import re
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any, Optional

from astrbot.api import logger, star
from astrbot.api.event import AstrMessageEvent, MessageChain, filter
from astrbot.api.message_components import Plain, Reply

CONFIG_PATH = Path("/AstrBot/data/config/rime_curator_config.json")
STATE_PATH = Path("/AstrBot/data/config/rime_curator_dm_state.json")
MAX_QQ_CHARS = 1800
# Bare unnumbered '确认'/'忽略'/'撤回' window after a curator card; cleared immediately on any non-curator DM
BARE_REPLY_WINDOW_SECONDS = 10 * 60
RATE_LIMIT_BACKOFF_SECONDS = 24 * 60 * 60

_EXPLICIT_CMD_RE = re.compile(r"^[/／]?(?:词库|rime)(?:\s+(.*))?$", re.I | re.S)
_BARE_APPROVE_RE = re.compile(r"^(?:全部?确认|确认全部?|确认|通过|同意)(?:\s+([\d\s,，、]+))?$", re.I)
_BARE_REJECT_RE = re.compile(r"^(?:全部?忽略|忽略全部?|忽略|跳过|拒绝)(?:\s+([\d\s,，、]+))?$", re.I)
_BARE_ROLLBACK_RE = re.compile(r"^(?:撤回|回滚|撤销)(?:\s*词库)?$", re.I)
_RATE_LIMIT_ERR_RE = re.compile(r"40034005|40034101|quota|limit|exceeded|频率|上限", re.I)


def _strip_urls(text: str) -> str:
    s = re.sub(r"https?://\S+", "[链接已略]", text or "")
    s = re.sub(r"\b[a-zA-Z0-9-]+\.(?:xyz|com|cn|net|org|io|dev|app|top|cc|cd)\b", "[域名已略]", s)
    return s.strip()


def _parse_indices(raw: str) -> list[int]:
    out: list[int] = []
    for tok in re.findall(r"\d+", raw or ""):
        n = int(tok)
        if n > 0 and n not in out:
            out.append(n)
    return out


def _chunk_text(text: str, limit: int = 1650) -> list[str]:
    clean = _strip_urls(text)
    if len(clean) <= limit:
        return [clean] if clean else []
    chunks: list[str] = []
    cur: list[str] = []
    cur_len = 0
    for line in clean.splitlines():
        add = len(line) + (1 if cur else 0)
        if cur and cur_len + add > limit:
            chunks.append("\n".join(cur))
            cur = [line]
            cur_len = len(line)
        else:
            cur.append(line)
            cur_len += add
    if cur:
        chunks.append("\n".join(cur))
    return chunks


def _extract_plain_and_quote(event: AstrMessageEvent) -> tuple[str, str]:
    """Read raw Plain components directly (before WakingCheckStage strips '/'), plus quoted Reply text."""
    text_parts: list[str] = []
    quote_parts: list[str] = []
    try:
        comps = event.get_messages() or ()
    except Exception:
        comps = ()
    for comp in comps:
        if isinstance(comp, Plain):
            if comp.text:
                text_parts.append(comp.text)
        elif isinstance(comp, Reply):
            q = getattr(comp, "message_str", "") or ""
            if not q:
                chain = getattr(comp, "chain", None) or ()
                q = " ".join(c.text for c in chain if isinstance(c, Plain) and getattr(c, "text", ""))
            if q:
                quote_parts.append(q)
    plain = " ".join(p.strip() for p in text_parts if p and p.strip()).strip()
    if not plain:
        plain = str(event.get_message_str() or "").strip()
    quote = " ".join(q.strip() for q in quote_parts if q and q.strip()).strip()
    return plain, quote


def _is_curator_quote(quote: str) -> bool:
    return bool(quote) and (("词库管家" in quote) or ("Rime" in quote and "模式B" in quote) or ("已审批并写入" in quote))


class RimeCuratorPlugin(star.Star):
    def __init__(self, context: star.Context, config: Any = None) -> None:
        super().__init__(context)
        self.cfg = self._load_cfg()
        self._poller_task: Optional[asyncio.Task[Any]] = None
        self._opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        st = self._load_state()
        self._last_card_ts: float = float(st.get("last_card_ts", 0.0))
        self._official_backoff_until: float = float(st.get("official_backoff_until", 0.0))

    def _load_cfg(self) -> dict[str, Any]:
        defaults = {
            "api_base": "http://127.0.0.1:18923",
            "api_token": "",
            "official_owner_id": "",
            "onebot_owner_id": "",
            "poll_interval_seconds": 15,
        }
        if CONFIG_PATH.is_file():
            try:
                data = json.loads(CONFIG_PATH.read_text(encoding="utf-8-sig"))
                if isinstance(data, dict):
                    defaults.update(data)
            except Exception as err:
                logger.warning("[rime_curator] load config failed: %s", type(err).__name__)
        return defaults

    def _load_state(self) -> dict[str, Any]:
        if STATE_PATH.is_file():
            try:
                d = json.loads(STATE_PATH.read_text(encoding="utf-8"))
                return d if isinstance(d, dict) else {}
            except Exception:
                return {}
        return {}

    def _save_state(self) -> None:
        try:
            STATE_PATH.write_text(
                json.dumps(
                    {
                        "last_card_ts": self._last_card_ts,
                        "official_backoff_until": self._official_backoff_until,
                    }
                ),
                encoding="utf-8",
            )
        except Exception:
            pass

    def _mark_card_active(self) -> None:
        self._last_card_ts = time.time()
        self._save_state()

    def _clear_card_active(self) -> None:
        if self._last_card_ts != 0.0:
            self._last_card_ts = 0.0
            self._save_state()

    async def initialize(self) -> None:
        self.cfg = self._load_cfg()
        if self._poller_task is None or self._poller_task.done():
            self._poller_task = asyncio.create_task(self._outbox_poll_loop(), name="rime-curator-outbox-poller")
            logger.info("[rime_curator] initialized, outbox poller started")

    async def terminate(self) -> None:
        if self._poller_task is not None:
            self._poller_task.cancel()
            await asyncio.gather(self._poller_task, return_exceptions=True)
            self._poller_task = None

    def _is_owner(self, sender_id: str) -> bool:
        sid = str(sender_id or "").strip()
        if not sid:
            return False
        allowed = {
            str(self.cfg.get("official_owner_id") or "").strip(),
            str(self.cfg.get("onebot_owner_id") or "").strip(),
        }
        allowed.discard("")
        return sid in allowed

    def _api_call_sync(self, method: str, path: str, payload: Optional[dict[str, Any]] = None, timeout: int = 90) -> dict[str, Any]:
        base = str(self.cfg.get("api_base") or "http://127.0.0.1:18923").rstrip("/")
        token = str(self.cfg.get("api_token") or "").strip()
        headers = {"Authorization": f"Bearer {token}"}
        data = None
        if payload is not None:
            data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(f"{base}{path}", data=data, headers=headers, method=method)
        try:
            with self._opener.open(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as err:
            body = err.read().decode("utf-8", errors="replace") if err.fp else ""
            return {"ok": False, "error": f"HTTP {err.code}: {body[:200]}"}
        except Exception as err:
            return {"ok": False, "error": f"{type(err).__name__}: {err}"}

    async def _api(self, method: str, path: str, payload: Optional[dict[str, Any]] = None, timeout: int = 90) -> dict[str, Any]:
        return await asyncio.to_thread(self._api_call_sync, method, path, payload, timeout)

    def _resolve_platform(self, target_name: str, target_uid: str) -> Optional[str]:
        pm = getattr(self.context, "platform_manager", None)
        insts = getattr(pm, "platform_insts", None) if pm is not None else None
        if not isinstance(insts, (list, tuple)):
            return None
        for inst in insts:
            meta_fn = getattr(inst, "meta", None)
            meta = meta_fn() if callable(meta_fn) else None
            if getattr(meta, "name", "") == target_name:
                pid = str(getattr(meta, "id", "") or target_name)
                if target_name == "qq_official":
                    remember_scene = getattr(inst, "remember_session_scene", None)
                    if callable(remember_scene) and target_uid:
                        remember_scene(target_uid, "c2c")
                return pid
        return None

    async def _send_proactive_dm(self, text: str) -> tuple[bool, str, str]:
        send_message = getattr(self.context, "send_message", None)
        if not callable(send_message):
            return False, "", "send_message_unavailable"
        safe_text = _strip_urls(text)[:MAX_QQ_CHARS]
        if not safe_text:
            return False, "", "empty_text"

        ob_uid = str(self.cfg.get("onebot_owner_id") or "").strip()
        off_uid = str(self.cfg.get("official_owner_id") or "").strip()
        attempts: list[tuple[str, str]] = []
        if ob_uid:
            attempts.append(("aiocqhttp", ob_uid))
        # No artificial monthly cap on qq_official; only back off if QQ actually returns a rate-limit error
        if off_uid and time.time() >= self._official_backoff_until:
            attempts.append(("qq_official", off_uid))

        last_err = "no_available_qq_platform"
        for pname, uid in attempts:
            pid = self._resolve_platform(pname, uid)
            if not pid:
                continue
            msg = MessageChain([Plain(safe_text)])
            if hasattr(msg, "__dict__"):
                msg.use_markdown_ = False
            session_str = f"{pid}:FriendMessage:{uid}"
            try:
                res = await send_message(session_str, msg)
                if res is not False:
                    self._mark_card_active()
                    return True, pname, ""
                last_err = f"{pname}_returned_false"
            except Exception as err:
                err_s = f"{pname}:{type(err).__name__}:{err}"
                last_err = err_s
                logger.warning("[rime_curator] proactive DM failed %s", err_s[:180])
                if pname == "qq_official" and _RATE_LIMIT_ERR_RE.search(err_s):
                    self._official_backoff_until = time.time() + RATE_LIMIT_BACKOFF_SECONDS
                    self._save_state()
                    logger.warning("[rime_curator] qq_official rate-limited; backing off 24h")
        return False, "", last_err

    async def _outbox_poll_loop(self) -> None:
        await asyncio.sleep(5)
        while True:
            interval = max(10, int(self.cfg.get("poll_interval_seconds", 15)))
            try:
                if not str(self.cfg.get("api_token") or "").strip():
                    self.cfg = self._load_cfg()
                res = await self._api("GET", "/v1/outbox", timeout=15)
                if res.get("ok"):
                    for it in (res.get("items") or []):
                        oid = int(it.get("id") or 0)
                        text = str(it.get("text") or "")
                        if oid <= 0 or not text:
                            continue
                        ok, channel, err = await self._send_proactive_dm(text)
                        if ok:
                            await self._api("POST", "/v1/outbox/ack", {"id": oid, "ok": True, "channel": channel}, timeout=15)
                            logger.info("[rime_curator] delivered outbox #%d via %s", oid, channel)
                        elif err != "no_available_qq_platform":
                            await self._api("POST", "/v1/outbox/ack", {"id": oid, "ok": False, "error": err}, timeout=15)
                            logger.warning("[rime_curator] outbox #%d failed: %s", oid, err[:160])
            except asyncio.CancelledError:
                raise
            except Exception as err:
                logger.debug("[rime_curator] poll loop error: %s", type(err).__name__)
            await asyncio.sleep(interval)

    async def _reply_passive(self, event: AstrMessageEvent, text: str) -> None:
        for chunk in _chunk_text(text, limit=1650):
            msg = MessageChain([Plain(chunk)])
            if hasattr(msg, "__dict__"):
                msg.use_markdown_ = False
            await event.send(msg)

    async def _parse_bare_shortcut(self, plain: str, quote: str) -> Optional[tuple[str, str]]:
        """Zero-collision bare reply routing for coexisting DM plugins:
        1. Quoting a non-curator message -> always yield to other plugins.
        2. Quoting a curator card -> always claim.
        3. Numbered '确认 1 2' / '忽略 6' -> claim if pending_count > 0.
        4. Bare unnumbered '确认' / '忽略' / '撤回' -> only within 10 min of curator card AND cleared on any non-curator DM.
        """
        if quote and not _is_curator_quote(quote):
            return None

        quoted_curator = _is_curator_quote(quote)
        m_ok = _BARE_APPROVE_RE.match(plain)
        m_no = _BARE_REJECT_RE.match(plain)
        m_rb = _BARE_ROLLBACK_RE.match(plain)
        if not (m_ok or m_no or m_rb):
            return None

        recent_card = (time.time() - self._last_card_ts) <= BARE_REPLY_WINDOW_SECONDS
        has_nums = bool((m_ok and m_ok.group(1)) or (m_no and m_no.group(1)))

        if not quoted_curator:
            if m_rb:
                if not recent_card:
                    return None
            else:
                if not (recent_card or has_nums):
                    return None
                st = await self._api("GET", "/v1/status", timeout=8)
                pending_cnt = int(st.get("pending_count") or 0) if st.get("ok") else 0
                if pending_cnt <= 0:
                    return None

        if m_ok:
            return ("确认", (m_ok.group(1) or "").strip())
        if m_no:
            return ("忽略", (m_no.group(1) or "").strip())
        return ("撤回", "")

    @filter.platform_adapter_type(filter.PlatformAdapterType.AIOCQHTTP | filter.PlatformAdapterType.QQOFFICIAL)
    @filter.event_message_type(filter.EventMessageType.PRIVATE_MESSAGE, priority=(2**63 - 2))
    async def on_private_message(self, event: AstrMessageEvent) -> None:
        sender_id = str(event.get_sender_id() or "")
        if not self._is_owner(sender_id):
            return
        plain, quote = _extract_plain_and_quote(event)
        if not plain:
            return

        sub = ""
        rest = ""
        m = _EXPLICIT_CMD_RE.match(plain)
        if m:
            arg = (m.group(1) or "").strip()
            parts = arg.split(None, 1) if arg else []
            sub = parts[0].lower() if parts else "状态"
            rest = parts[1].strip() if len(parts) > 1 else ""
        else:
            bare = await self._parse_bare_shortcut(plain, quote)
            if bare is None:
                # Owner sent a non-curator DM -> immediately close curator bare-reply window to yield to other plugins!
                self._clear_card_active()
                return
            sub, rest = bare

        logger.info("[rime_curator] handling owner DM sub=%s rest=%s", sub, rest[:40])
        event.stop_event()
        disable_llm = getattr(event, "should_call_llm", None)
        if callable(disable_llm):
            disable_llm(False)

        if sub in ("帮助", "help", "?"):
            await self._reply_passive(
                event,
                "【Rime AI 词库管家指令】\n"
                "• 词库 / /词库 — 查看上次整理与全部待审批列表\n"
                "• 确认 / 确认 1 2 — 批准全部或指定编号（回复词库卡片 10 分钟内免前缀）\n"
                "• 忽略 / 忽略 6 — 拒绝并永久不再推荐\n"
                "• 撤回 — 一键回滚最近一次词库变更\n"
                "• /词库 整理 — 立即执行一轮三端 AI 词库整理（模式B）\n"
                "• /词库 加词 <词> [双拼码] — 手动收录或置顶词条\n"
                "• /词库 删词 <词> — 手动拉黑误打脏词",
            )
            return

        if sub in ("状态", "status"):
            res = await self._api("GET", "/v1/status", timeout=20)
            if res.get("ok"):
                self._mark_card_active()
                reply = str(res.get("text") or "")
            else:
                reply = f"查询状态失败：{res.get('error')}"
            await self._reply_passive(event, reply)
            return

        if sub in ("整理", "run", "sync"):
            res = await self._api("POST", "/v1/run", {"trigger": "qq_dm", "dry_run": False, "enqueue_notice": False}, timeout=120)
            if res.get("ok"):
                self._mark_card_active()
                reply = str(res.get("report_text") or "")
            else:
                reply = f"词库整理失败：{res.get('error')}"
            await self._reply_passive(event, reply)
            return

        if sub in ("确认", "通过", "approve", "ok"):
            idxs = _parse_indices(rest)
            res = await self._api("POST", "/v1/approve", {"indices": idxs}, timeout=45)
            self._mark_card_active()
            reply = res.get("message") if res.get("ok") else f"审批失败：{res.get('message') or res.get('error')}"
            await self._reply_passive(event, str(reply))
            return

        if sub in ("忽略", "拒绝", "reject", "skip"):
            idxs = _parse_indices(rest)
            res = await self._api("POST", "/v1/reject", {"indices": idxs}, timeout=30)
            self._mark_card_active()
            reply = res.get("message") if res.get("ok") else f"操作失败：{res.get('message') or res.get('error')}"
            await self._reply_passive(event, str(reply))
            return

        if sub in ("撤回", "回滚", "rollback", "undo"):
            res = await self._api("POST", "/v1/rollback", {}, timeout=45)
            reply = res.get("message") if res.get("ok") else f"撤回失败：{res.get('message') or res.get('error')}"
            await self._reply_passive(event, str(reply))
            return

        if sub in ("加词", "add"):
            add_parts = rest.split(None, 1)
            if not add_parts:
                await self._reply_passive(event, "用法：/词库 加词 <词条> [可选双拼码或全拼]")
                return
            w = add_parts[0]
            c = add_parts[1] if len(add_parts) > 1 else ""
            res = await self._api("POST", "/v1/manual/add", {"word": w, "code": c}, timeout=60)
            await self._reply_passive(event, str(res.get("message") or res.get("error") or "已完成"))
            return

        if sub in ("删词", "屏蔽", "drop", "del"):
            if not rest:
                await self._reply_passive(event, "用法：/词库 删词 <误打脏词>")
                return
            res = await self._api("POST", "/v1/manual/drop", {"word": rest.split()[0]}, timeout=45)
            await self._reply_passive(event, str(res.get("message") or res.get("error") or "已完成"))
            return

        await self._reply_passive(event, f"未识别子命令「{sub}」，发送「词库 帮助」查看可用指令。")
