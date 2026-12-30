#!/usr/bin/env python3
"""Real-time Cross-Device Clipboard Hub (Atomic SQLite Seq Arbitration + SSE Push).
Zero external dependencies (Python 3.10+ stdlib only).

Features:
- Monotonic sequence ID (`seq`) eliminates timestamp skew & reverse-overwrite bugs
- Server-side 15s idempotent SHA-256 dedup eliminates RustDesk/multi-client duplicate push races
- Real-time SSE (`GET /v1/events?since=<seq>&device=<dev>`) delivers copies in <50ms with 20s heartbeat
- Supports Bearer token (`CLIP_HUB_TOKEN` / auto-generated `state/api.token`) and optional Basic Auth
  (`CLIP_HUB_BASIC_USER` + `CLIP_HUB_BASIC_PASS` or `WEBDAV_USERNAME` + `WEBDAV_PASSWORD`)
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import queue
import re
import secrets
import sqlite3
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Optional

BASE_DIR = Path(os.environ.get("CLIP_HUB_DIR", "/opt/clip-hub"))


def _load_dotenv(path: Path) -> None:
    if not path.is_file():
        return
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k, v = k.strip(), v.strip()
        if len(v) >= 2 and v[0] == v[-1] and v[0] in ('"', "'"):
            v = v[1:-1]
        if k and k not in os.environ:
            os.environ[k] = v


_load_dotenv(BASE_DIR / "config.env")

STATE_DIR = BASE_DIR / "state"
ITEMS_DIR = BASE_DIR / "items"
DB_PATH = STATE_DIR / "clip.sqlite"
TOKEN_FILE = STATE_DIR / "api.token"
BIND_HOST = os.environ.get("CLIP_HUB_HOST", "127.0.0.1")
BIND_PORT = int(os.environ.get("CLIP_HUB_PORT", "18924"))

MAX_HISTORY = 30
INLINE_TEXT_MAX_BYTES = 16384
MAX_TEXT_BYTES = 512 * 1024
MAX_IMAGE_BYTES = 8 * 1024 * 1024
DEDUP_WINDOW_MS = 15_000
SAFE_FILENAME_RE = re.compile(r"^[0-9]+-[a-zA-Z0-9._-]+-[0-9a-f]{8}\.(?:txt|png)$")


def load_auth_secrets() -> tuple[str, Optional[str]]:
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    ITEMS_DIR.mkdir(parents=True, exist_ok=True)

    bearer = os.environ.get("CLIP_HUB_TOKEN", "").strip()
    if not bearer:
        if TOKEN_FILE.is_file():
            bearer = TOKEN_FILE.read_text(encoding="utf-8").strip()
        if len(bearer) < 24:
            bearer = secrets.token_urlsafe(32)
            TOKEN_FILE.write_text(bearer + "\n", encoding="utf-8")
            os.chmod(TOKEN_FILE, 0o600)

    basic_expected: Optional[str] = None
    env_u = (os.environ.get("CLIP_HUB_BASIC_USER") or os.environ.get("WEBDAV_USERNAME") or "").strip()
    env_p = os.environ.get("CLIP_HUB_BASIC_PASS") or os.environ.get("WEBDAV_PASSWORD") or ""
    if env_u and env_p:
        basic_expected = base64.b64encode(f"{env_u}:{env_p}".encode("utf-8")).decode("ascii")
    return bearer, basic_expected


class ClipStore:
    def __init__(self, db_path: Path, items_dir: Path) -> None:
        self.db_path = db_path
        self.items_dir = items_dir
        self._lock = threading.RLock()
        self._sub_lock = threading.Lock()
        self._subscribers: list[tuple[str, queue.Queue[dict[str, Any]]]] = []
        self._con = sqlite3.connect(str(db_path), check_same_thread=False)
        self._con.row_factory = sqlite3.Row
        self._con.execute("PRAGMA journal_mode=WAL")
        self._con.execute("PRAGMA synchronous=NORMAL")
        self._con.executescript(
            """
            CREATE TABLE IF NOT EXISTS items (
                seq INTEGER PRIMARY KEY AUTOINCREMENT,
                id TEXT NOT NULL UNIQUE,
                device TEXT NOT NULL,
                type TEXT NOT NULL,
                ts INTEGER NOT NULL,
                mime TEXT NOT NULL,
                sha256 TEXT NOT NULL,
                filename TEXT NOT NULL,
                preview TEXT NOT NULL,
                size INTEGER NOT NULL,
                inline_text TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_items_sha ON items(sha256);
            """
        )
        self._con.commit()

    def _row_to_dict(self, row: sqlite3.Row, include_inline: bool = True) -> dict[str, Any]:
        d: dict[str, Any] = {
            "seq": int(row["seq"]),
            "id": str(row["id"]),
            "device": str(row["device"]),
            "type": str(row["type"]),
            "ts": int(row["ts"]),
            "mime": str(row["mime"]),
            "sha256": str(row["sha256"]),
            "file": str(row["filename"]),
            "preview": str(row["preview"]),
            "size": int(row["size"]),
        }
        if include_inline and row["inline_text"]:
            d["inline_text"] = str(row["inline_text"])
        return d

    def latest(self) -> Optional[dict[str, Any]]:
        with self._lock:
            row = self._con.execute("SELECT * FROM items ORDER BY seq DESC LIMIT 1").fetchone()
            return self._row_to_dict(row, include_inline=True) if row else None

    def latest_seq(self) -> int:
        with self._lock:
            row = self._con.execute("SELECT COALESCE(MAX(seq), 0) AS m FROM items").fetchone()
            return int(row["m"]) if row else 0

    def history(self, limit: int = 15) -> list[dict[str, Any]]:
        limit = max(1, min(MAX_HISTORY, limit))
        with self._lock:
            rows = self._con.execute(
                "SELECT * FROM items ORDER BY seq DESC LIMIT ?", (limit,)
            ).fetchall()
            return [self._row_to_dict(r, include_inline=False) for r in rows]

    def push(
        self,
        *,
        device: str,
        ctype: str,
        text: str = "",
        image_b64: str = "",
        preview: str = "",
    ) -> tuple[dict[str, Any], bool]:
        device = re.sub(r"[^a-zA-Z0-9._-]", "", (device or "unknown"))[:32] or "unknown"
        now_ms = int(time.time() * 1000)

        if ctype == "image":
            raw = base64.b64decode(image_b64)
            if not raw or len(raw) > MAX_IMAGE_BYTES:
                raise ValueError("image empty or >8MB")
            ext = "png"
            mime = "image/png"
            prev = (preview or f"图片 ({len(raw) // 1024} KB)")[:80]
            inline_text = None
        else:
            ctype = "text"
            raw = text.encode("utf-8")
            if not raw or len(raw) > MAX_TEXT_BYTES:
                raise ValueError("text empty or >512KB")
            ext = "txt"
            mime = "text/plain; charset=utf-8"
            one_line = " ".join(text.strip().split())
            prev = (one_line[:60] + ("…" if len(one_line) > 60 else "")) if one_line else "(empty)"
            inline_text = text if len(raw) <= INLINE_TEXT_MAX_BYTES else None

        sha = hashlib.sha256(raw).hexdigest()

        with self._lock:
            cur_latest = self._con.execute("SELECT * FROM items ORDER BY seq DESC LIMIT 1").fetchone()
            if cur_latest is not None:
                # Server-side idempotent dedup: ignore identical SHA echoed within 15s (e.g. RustDesk dual-push)
                if str(cur_latest["sha256"]) == sha and (now_ms - int(cur_latest["ts"])) <= DEDUP_WINDOW_MS:
                    return self._row_to_dict(cur_latest, include_inline=True), True

            item_id = f"{now_ms}-{device}-{sha[:8]}"
            filename = f"{item_id}.{ext}"
            tmp_path = self.items_dir / (filename + ".tmp")
            final_path = self.items_dir / filename
            tmp_path.write_bytes(raw)
            tmp_path.replace(final_path)

            cur = self._con.execute(
                """
                INSERT INTO items(id, device, type, ts, mime, sha256, filename, preview, size, inline_text)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (item_id, device, ctype, now_ms, mime, sha, filename, prev, len(raw), inline_text),
            )
            seq = int(cur.lastrowid)

            old_rows = self._con.execute(
                "SELECT seq, filename FROM items ORDER BY seq DESC LIMIT -1 OFFSET ?",
                (MAX_HISTORY,),
            ).fetchall()
            if old_rows:
                old_seqs = [(int(r["seq"]),) for r in old_rows]
                self._con.executemany("DELETE FROM items WHERE seq = ?", old_seqs)
                for r in old_rows:
                    fp = self.items_dir / str(r["filename"])
                    try:
                        if fp.is_file():
                            fp.unlink()
                    except Exception:
                        pass
            self._con.commit()

            row = self._con.execute("SELECT * FROM items WHERE seq = ?", (seq,)).fetchone()
            item_dict = self._row_to_dict(row, include_inline=True)

        self._broadcast(item_dict)
        return item_dict, False

    def read_blob(self, filename: str) -> Optional[tuple[bytes, str]]:
        name = Path(filename).name
        if not SAFE_FILENAME_RE.fullmatch(name):
            return None
        fp = self.items_dir / name
        if not fp.is_file():
            return None
        mime = "image/png" if name.endswith(".png") else "text/plain; charset=utf-8"
        return fp.read_bytes(), mime

    def subscribe(self, device: str) -> queue.Queue[dict[str, Any]]:
        q: queue.Queue[dict[str, Any]] = queue.Queue(maxsize=32)
        with self._sub_lock:
            self._subscribers.append((device, q))
        return q

    def unsubscribe(self, q: queue.Queue[dict[str, Any]]) -> None:
        with self._sub_lock:
            self._subscribers = [(d, sq) for (d, sq) in self._subscribers if sq is not q]

    def _broadcast(self, item: dict[str, Any]) -> None:
        origin = item.get("device", "")
        with self._sub_lock:
            subs = list(self._subscribers)
        for dev, q in subs:
            if dev and dev == origin:
                continue
            try:
                q.put_nowait(item)
            except queue.Full:
                try:
                    q.get_nowait()
                    q.put_nowait(item)
                except Exception:
                    pass


def make_handler(store: ClipStore, bearer_token: str, basic_expected: Optional[str]):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt: str, *args: Any) -> None:
            pass

        def _send_json(self, code: int, obj: Any) -> None:
            body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def _check_auth(self) -> bool:
            auth = self.headers.get("Authorization", "").strip()
            if auth.startswith("Bearer "):
                if hmac.compare_digest(auth[7:].strip(), bearer_token):
                    return True
            elif auth.startswith("Basic ") and basic_expected:
                if hmac.compare_digest(auth[6:].strip(), basic_expected):
                    return True
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="clip-hub"')
            self.send_header("Content-Type", "application/json")
            body = b'{"ok":false,"error":"unauthorized"}'
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return False

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            path = parsed.path
            qs = urllib.parse.parse_qs(parsed.query)

            if path == "/v1/health":
                self._send_json(200, {"ok": True, "service": "clip-hub", "seq": store.latest_seq()})
                return

            if not self._check_auth():
                return

            if path == "/v1/latest":
                since = int((qs.get("since") or ["0"])[0] or "0")
                dev = (qs.get("device") or [""])[0]
                latest = store.latest()
                if not latest or latest["seq"] <= since or (dev and latest["device"] == dev):
                    self._send_json(200, {"ok": True, "changed": False, "seq": store.latest_seq()})
                    return
                out: dict[str, Any] = {"ok": True, "changed": True, "seq": latest["seq"], "item": latest}
                if latest["type"] == "text" and latest.get("inline_text"):
                    out["text"] = latest["inline_text"]
                self._send_json(200, out)
                return

            if path == "/v1/history":
                limit = int((qs.get("limit") or ["15"])[0] or "15")
                self._send_json(200, {"ok": True, "seq": store.latest_seq(), "items": store.history(limit)})
                return

            if path.startswith("/v1/item/"):
                fname = urllib.parse.unquote(path[len("/v1/item/"):])
                blob = store.read_blob(fname)
                if blob is None:
                    self._send_json(404, {"ok": False, "error": "not_found"})
                    return
                data, mime = blob
                self.send_response(200)
                self.send_header("Content-Type", mime)
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Cache-Control", "private, max-age=300")
                self.end_headers()
                self.wfile.write(data)
                return

            if path == "/v1/events":
                since = int((qs.get("since") or ["0"])[0] or "0")
                dev = (qs.get("device") or [""])[0]
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream; charset=utf-8")
                self.send_header("Cache-Control", "no-cache, no-store")
                self.send_header("X-Accel-Buffering", "no")
                self.send_header("Connection", "close")
                self.end_headers()
                self.close_connection = True

                q = store.subscribe(dev)
                try:
                    self.wfile.write(f": connected seq={store.latest_seq()}\n\n".encode("utf-8"))
                    self.wfile.flush()
                    latest = store.latest()
                    if latest and latest["seq"] > since and (not dev or latest["device"] != dev):
                        payload = json.dumps(latest, ensure_ascii=False)
                        self.wfile.write(f"id: {latest['seq']}\nevent: clip\ndata: {payload}\n\n".encode("utf-8"))
                        self.wfile.flush()
                        since = latest["seq"]

                    while True:
                        try:
                            item = q.get(timeout=20.0)
                            if item["seq"] <= since:
                                continue
                            since = item["seq"]
                            payload = json.dumps(item, ensure_ascii=False)
                            self.wfile.write(f"id: {item['seq']}\nevent: clip\ndata: {payload}\n\n".encode("utf-8"))
                            self.wfile.flush()
                        except queue.Empty:
                            self.wfile.write(b": ping\n\n")
                            self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError, TimeoutError, OSError):
                    pass
                finally:
                    store.unsubscribe(q)
                return

            self._send_json(404, {"ok": False, "error": "not_found"})

        def do_POST(self) -> None:
            if not self._check_auth():
                return
            path = self.path.split("?", 1)[0]
            if path != "/v1/push":
                self._send_json(404, {"ok": False, "error": "not_found"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0") or "0")
                if length <= 0 or length > 12 * 1024 * 1024:
                    self._send_json(400, {"ok": False, "error": "invalid_length"})
                    return
                raw = self.rfile.read(length)
                body = json.loads(raw.decode("utf-8"))
                item, dedup = store.push(
                    device=str(body.get("device") or "unknown"),
                    ctype=str(body.get("type") or "text"),
                    text=str(body.get("text") or ""),
                    image_b64=str(body.get("image_b64") or ""),
                    preview=str(body.get("preview") or ""),
                )
                self._send_json(200, {"ok": True, "dedup": dedup, "seq": item["seq"], "item": item})
            except ValueError as err:
                self._send_json(400, {"ok": False, "error": str(err)})
            except Exception as err:
                self._send_json(500, {"ok": False, "error": f"{type(err).__name__}: {err}"})

    return Handler


def main() -> int:
    bearer, basic_expected = load_auth_secrets()
    store = ClipStore(DB_PATH, ITEMS_DIR)
    httpd = ThreadingHTTPServer((BIND_HOST, BIND_PORT), make_handler(store, bearer, basic_expected))
    print(f"[clip-hub] listening on {BIND_HOST}:{BIND_PORT} (seq={store.latest_seq()}, basic={'on' if basic_expected else 'off'})", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        httpd.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
