"""SQLite state store for runs, review cache, pending approvals, snapshots, and QQ outbox."""
from __future__ import annotations

import json
import sqlite3
import threading
import time
from datetime import datetime, timezone, timedelta
from pathlib import Path
from typing import Any, Optional

CST = timezone(timedelta(hours=8))


def now_cst_str() -> str:
    return datetime.now(CST).strftime("%Y-%m-%d %H:%M:%S")


def current_ym_cst() -> str:
    return datetime.now(CST).strftime("%Y-%m")


class StateStore:
    def __init__(self, db_path: str | Path, snapshot_dir: str | Path) -> None:
        self.db_path = Path(db_path)
        self.snapshot_dir = Path(snapshot_dir)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self.snapshot_dir.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._con = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._con.row_factory = sqlite3.Row
        self._con.execute("PRAGMA journal_mode=WAL")
        self._con.execute("PRAGMA synchronous=NORMAL")
        self._init_schema()

    def _init_schema(self) -> None:
        with self._lock:
            self._con.executescript(
                """
                CREATE TABLE IF NOT EXISTS runs (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    started_at TEXT NOT NULL,
                    finished_at TEXT,
                    trigger TEXT NOT NULL,
                    dry_run INTEGER NOT NULL DEFAULT 0,
                    auto_applied INTEGER NOT NULL DEFAULT 0,
                    pending_added INTEGER NOT NULL DEFAULT 0,
                    summary_json TEXT NOT NULL DEFAULT '{}'
                );
                CREATE TABLE IF NOT EXISTS reviewed (
                    kind TEXT NOT NULL,
                    item_key TEXT NOT NULL,
                    seen_count INTEGER NOT NULL DEFAULT 0,
                    verdict TEXT NOT NULL,
                    confidence REAL NOT NULL DEFAULT 0.0,
                    reason TEXT NOT NULL DEFAULT '',
                    updated_at INTEGER NOT NULL,
                    PRIMARY KEY (kind, item_key)
                );
                CREATE TABLE IF NOT EXISTS pending (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    run_id INTEGER NOT NULL,
                    kind TEXT NOT NULL,
                    word TEXT NOT NULL,
                    pinyin TEXT NOT NULL DEFAULT '',
                    flypy_code TEXT NOT NULL DEFAULT '',
                    reason TEXT NOT NULL DEFAULT '',
                    confidence REAL NOT NULL DEFAULT 0.0,
                    risk_reason TEXT NOT NULL DEFAULT '',
                    source TEXT NOT NULL DEFAULT 'userdb',
                    status TEXT NOT NULL DEFAULT 'pending',
                    created_at TEXT NOT NULL,
                    resolved_at TEXT
                );
                CREATE UNIQUE INDEX IF NOT EXISTS idx_pending_active
                    ON pending(kind, word) WHERE status = 'pending';
                CREATE TABLE IF NOT EXISTS rejected (
                    kind TEXT NOT NULL,
                    item_key TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    PRIMARY KEY (kind, item_key)
                );
                CREATE TABLE IF NOT EXISTS snapshots (
                    id TEXT PRIMARY KEY,
                    run_id INTEGER,
                    reason TEXT NOT NULL,
                    files_json TEXT NOT NULL,
                    rolled_back INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS outbox (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    kind TEXT NOT NULL,
                    text TEXT NOT NULL,
                    status TEXT NOT NULL DEFAULT 'pending',
                    channel TEXT NOT NULL DEFAULT '',
                    error TEXT NOT NULL DEFAULT '',
                    created_at TEXT NOT NULL,
                    sent_at TEXT
                );
                CREATE TABLE IF NOT EXISTS proactive_quota (
                    ym TEXT NOT NULL,
                    platform TEXT NOT NULL,
                    sent_count INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (ym, platform)
                );
                CREATE TABLE IF NOT EXISTS meta (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                """
            )
            self._con.commit()

    def get_meta(self, key: str, default: str = "") -> str:
        with self._lock:
            row = self._con.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
            return str(row["value"]) if row else default

    def set_meta(self, key: str, value: str) -> None:
        with self._lock:
            self._con.execute(
                "INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                (key, value),
            )
            self._con.commit()

    def next_ai_userdb_tick(self, floor_tick: int = 1000) -> int:
        with self._lock:
            cur = int(self.get_meta("ai_userdb_tick", "0") or "0")
            nxt = max(cur + 1, floor_tick + 1)
            self.set_meta("ai_userdb_tick", str(nxt))
            return nxt

    def start_run(self, trigger: str, dry_run: bool = False) -> int:
        with self._lock:
            cur = self._con.execute(
                "INSERT INTO runs(started_at, trigger, dry_run) VALUES (?, ?, ?)",
                (now_cst_str(), trigger, 1 if dry_run else 0),
            )
            self._con.commit()
            return int(cur.lastrowid)

    def finish_run(self, run_id: int, auto_applied: int, pending_added: int, summary: dict[str, Any]) -> None:
        with self._lock:
            self._con.execute(
                "UPDATE runs SET finished_at=?, auto_applied=?, pending_added=?, summary_json=? WHERE id=?",
                (now_cst_str(), auto_applied, pending_added, json.dumps(summary, ensure_ascii=False), run_id),
            )
            self._con.commit()

    def latest_run(self) -> Optional[dict[str, Any]]:
        with self._lock:
            row = self._con.execute("SELECT * FROM runs ORDER BY id DESC LIMIT 1").fetchone()
            if not row:
                return None
            d = dict(row)
            d["summary"] = json.loads(d.pop("summary_json", "{}") or "{}")
            return d

    def is_rejected(self, kind: str, item_key: str) -> bool:
        with self._lock:
            row = self._con.execute(
                "SELECT 1 FROM rejected WHERE kind=? AND item_key=?",
                (kind, item_key),
            ).fetchone()
            return row is not None

    def add_rejected(self, kind: str, item_key: str) -> None:
        with self._lock:
            self._con.execute(
                "INSERT OR REPLACE INTO rejected(kind, item_key, created_at) VALUES (?, ?, ?)",
                (kind, item_key, now_cst_str()),
            )
            self._con.commit()

    def get_reviewed(self, kind: str, item_key: str) -> Optional[dict[str, Any]]:
        with self._lock:
            row = self._con.execute(
                "SELECT * FROM reviewed WHERE kind=? AND item_key=?",
                (kind, item_key),
            ).fetchone()
            return dict(row) if row else None

    def upsert_reviewed(
        self,
        kind: str,
        item_key: str,
        seen_count: int,
        verdict: str,
        confidence: float,
        reason: str,
    ) -> None:
        with self._lock:
            self._con.execute(
                """
                INSERT INTO reviewed(kind, item_key, seen_count, verdict, confidence, reason, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(kind, item_key) DO UPDATE SET
                    seen_count=excluded.seen_count,
                    verdict=excluded.verdict,
                    confidence=excluded.confidence,
                    reason=excluded.reason,
                    updated_at=excluded.updated_at
                """,
                (kind, item_key, seen_count, verdict, confidence, reason, int(time.time())),
            )
            self._con.commit()

    def add_pending(
        self,
        *,
        run_id: int,
        kind: str,
        word: str,
        pinyin: str,
        flypy_code: str,
        reason: str,
        confidence: float,
        risk_reason: str,
        source: str = "userdb",
    ) -> Optional[int]:
        with self._lock:
            existing = self._con.execute(
                "SELECT id FROM pending WHERE kind=? AND word=? AND status='pending'",
                (kind, word),
            ).fetchone()
            if existing:
                return None
            cur = self._con.execute(
                """
                INSERT INTO pending(run_id, kind, word, pinyin, flypy_code, reason, confidence, risk_reason, source, status, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?)
                """,
                (run_id, kind, word, pinyin, flypy_code, reason, confidence, risk_reason, source, now_cst_str()),
            )
            self._con.commit()
            return int(cur.lastrowid)

    def list_pending(self) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._con.execute(
                "SELECT * FROM pending WHERE status='pending' ORDER BY id ASC"
            ).fetchall()
            return [dict(r) for r in rows]

    def resolve_pending(self, ids: list[int], status: str) -> None:
        if not ids:
            return
        with self._lock:
            ts = now_cst_str()
            self._con.executemany(
                "UPDATE pending SET status=?, resolved_at=? WHERE id=? AND status='pending'",
                [(status, ts, i) for i in ids],
            )
            self._con.commit()

    def save_snapshot(self, run_id: Optional[int], reason: str, file_contents: dict[str, Optional[bytes]]) -> str:
        """Persist exact pre-write file bytes (None means file did not exist before)."""
        snap_id = datetime.now(CST).strftime("%Y%m%d-%H%M%S") + f"-{int(time.time() * 1000) % 1000:03d}"
        sdir = self.snapshot_dir / snap_id
        sdir.mkdir(parents=True, exist_ok=True)
        manifest: dict[str, Optional[str]] = {}
        idx = 0
        for rel_path, content in file_contents.items():
            if content is None:
                manifest[rel_path] = None
            else:
                fname = f"f{idx:02d}.bin"
                (sdir / fname).write_bytes(content)
                manifest[rel_path] = fname
                idx += 1
        with self._lock:
            self._con.execute(
                "INSERT INTO snapshots(id, run_id, reason, files_json, rolled_back, created_at) VALUES (?, ?, ?, ?, 0, ?)",
                (snap_id, run_id, reason, json.dumps(manifest, ensure_ascii=False), now_cst_str()),
            )
            self._con.commit()
        return snap_id

    def latest_active_snapshot(self) -> Optional[dict[str, Any]]:
        with self._lock:
            row = self._con.execute(
                "SELECT * FROM snapshots WHERE rolled_back=0 ORDER BY created_at DESC, id DESC LIMIT 1"
            ).fetchone()
            if not row:
                return None
            d = dict(row)
            d["files"] = json.loads(d.pop("files_json"))
            return d

    def mark_snapshot_rolled_back(self, snap_id: str) -> None:
        with self._lock:
            self._con.execute("UPDATE snapshots SET rolled_back=1 WHERE id=?", (snap_id,))
            self._con.commit()

    def snapshot_count(self) -> int:
        with self._lock:
            row = self._con.execute("SELECT COUNT(*) AS c FROM snapshots WHERE rolled_back=0").fetchone()
            return int(row["c"]) if row else 0

    def enqueue_outbox(self, kind: str, text: str) -> int:
        with self._lock:
            cur = self._con.execute(
                "INSERT INTO outbox(kind, text, status, created_at) VALUES (?, ?, 'pending', ?)",
                (kind, text, now_cst_str()),
            )
            self._con.commit()
            return int(cur.lastrowid)

    def poll_outbox(self, limit: int = 5) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._con.execute(
                "SELECT * FROM outbox WHERE status='pending' ORDER BY id ASC LIMIT ?",
                (limit,),
            ).fetchall()
            return [dict(r) for r in rows]

    def ack_outbox(self, outbox_id: int, ok: bool, channel: str = "", error: str = "") -> None:
        with self._lock:
            status = "sent" if ok else "failed"
            self._con.execute(
                "UPDATE outbox SET status=?, channel=?, error=?, sent_at=? WHERE id=?",
                (status, channel, error[:500], now_cst_str(), outbox_id),
            )
            if ok and channel:
                ym = current_ym_cst()
                self._con.execute(
                    """
                    INSERT INTO proactive_quota(ym, platform, sent_count) VALUES (?, ?, 1)
                    ON CONFLICT(ym, platform) DO UPDATE SET sent_count = sent_count + 1
                    """,
                    (ym, channel),
                )
            self._con.commit()

    def quota_status(self) -> dict[str, Any]:
        ym = current_ym_cst()
        with self._lock:
            rows = self._con.execute(
                "SELECT platform, sent_count FROM proactive_quota WHERE ym=?",
                (ym,),
            ).fetchall()
            used = {str(r["platform"]): int(r["sent_count"]) for r in rows}
        off_used = used.get("qq_official", 0)
        return {
            "ym": ym,
            "qq_official_used": off_used,
            "aiocqhttp_used": used.get("aiocqhttp", 0),
        }
