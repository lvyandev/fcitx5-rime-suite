"""HTTP API & CLI entrypoint for rime-curator.service (Bearer authenticated)."""
from __future__ import annotations

import argparse
import hmac
import json
import os
import secrets
import sys
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

from curator import RimeCurator
from state_store import StateStore

BASE_DIR = Path(os.environ.get("RIME_CURATOR_DIR", "/opt/rime-curator"))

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
REF_DB = BASE_DIR / "ref" / "rime_ref.sqlite"
TOKEN_FILE = STATE_DIR / "api.token"
BIND_HOST = os.environ.get("RIME_CURATOR_HOST", "127.0.0.1")
BIND_PORT = int(os.environ.get("RIME_CURATOR_PORT", "18923"))


def ensure_api_token() -> str:
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    if TOKEN_FILE.is_file():
        tok = TOKEN_FILE.read_text(encoding="utf-8").strip()
        if len(tok) >= 24:
            return tok
    tok = secrets.token_urlsafe(32)
    TOKEN_FILE.write_text(tok + "\n", encoding="utf-8")
    os.chmod(TOKEN_FILE, 0o600)
    return tok


def make_handler(curator: RimeCurator, state: StateStore, api_token: str):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: Any) -> None:
            sys.stdout.write(f"[rime-curator] {self.address_string()} - {fmt % args}\n")
            sys.stdout.flush()

        def _send_json(self, code: int, obj: Any) -> None:
            raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def _check_auth(self) -> bool:
            auth = self.headers.get("Authorization", "")
            if not auth.startswith("Bearer "):
                self._send_json(401, {"ok": False, "error": "unauthorized"})
                return False
            got = auth[7:].strip()
            if not hmac.compare_digest(got, api_token):
                self._send_json(403, {"ok": False, "error": "forbidden"})
                return False
            return True

        def _read_json(self) -> dict[str, Any]:
            n = int(self.headers.get("Content-Length", "0") or "0")
            if n <= 0 or n > 1024 * 1024:
                return {}
            raw = self.rfile.read(n).decode("utf-8", errors="replace")
            try:
                val = json.loads(raw)
                return val if isinstance(val, dict) else {}
            except Exception:
                return {}

        def do_GET(self) -> None:
            path = self.path.split("?", 1)[0]
            if path == "/v1/health":
                self._send_json(200, {"ok": True, "service": "rime-curator"})
                return
            if not self._check_auth():
                return
            try:
                if path == "/v1/status":
                    self._send_json(
                        200,
                        {
                            "ok": True,
                            "text": curator.format_status_text(),
                            "latest_run": state.latest_run(),
                            "pending_count": len(state.list_pending()),
                            "quota": state.quota_status(),
                        },
                    )
                elif path == "/v1/pending":
                    self._send_json(200, {"ok": True, "items": state.list_pending()})
                elif path == "/v1/outbox":
                    self._send_json(
                        200,
                        {
                            "ok": True,
                            "items": state.poll_outbox(limit=5),
                            "quota": state.quota_status(),
                        },
                    )
                else:
                    self._send_json(404, {"ok": False, "error": "not_found"})
            except Exception as err:
                traceback.print_exc()
                self._send_json(500, {"ok": False, "error": f"{type(err).__name__}: {err}"})

        def do_POST(self) -> None:
            path = self.path.split("?", 1)[0]
            if not self._check_auth():
                return
            body = self._read_json()
            try:
                if path == "/v1/run":
                    res = curator.run_curation(
                        trigger=str(body.get("trigger") or "api"),
                        dry_run=bool(body.get("dry_run", False)),
                        enqueue_notice=bool(body.get("enqueue_notice", False)),
                    )
                    self._send_json(200, {"ok": True, **res})
                elif path == "/v1/approve":
                    raw_idx = body.get("indices")
                    idxs = [int(x) for x in raw_idx] if isinstance(raw_idx, list) and raw_idx else None
                    self._send_json(200, curator.approve_pending(idxs))
                elif path == "/v1/reject":
                    raw_idx = body.get("indices")
                    idxs = [int(x) for x in raw_idx] if isinstance(raw_idx, list) and raw_idx else None
                    self._send_json(200, curator.reject_pending(idxs))
                elif path == "/v1/rollback":
                    self._send_json(200, curator.rollback_last())
                elif path == "/v1/manual/add":
                    self._send_json(
                        200,
                        curator.manual_add(str(body.get("word") or ""), str(body.get("code") or "")),
                    )
                elif path == "/v1/manual/drop":
                    self._send_json(200, curator.manual_drop(str(body.get("word") or "")))
                elif path == "/v1/outbox/ack":
                    oid = int(body.get("id") or 0)
                    state.ack_outbox(
                        oid,
                        ok=bool(body.get("ok", True)),
                        channel=str(body.get("channel") or ""),
                        error=str(body.get("error") or ""),
                    )
                    self._send_json(200, {"ok": True, "acked": oid})
                else:
                    self._send_json(404, {"ok": False, "error": "not_found"})
            except Exception as err:
                traceback.print_exc()
                self._send_json(500, {"ok": False, "error": f"{type(err).__name__}: {err}"})

    return Handler


def main() -> int:
    parser = argparse.ArgumentParser(description="Rime AI Dictionary Curator Service")
    parser.add_argument("--run-once", action="store_true", help="Run one curation pass directly and exit")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--trigger", default="cli")
    parser.add_argument("--enqueue-notice", action="store_true")
    args = parser.parse_args()

    api_token = ensure_api_token()
    state = StateStore(STATE_DIR / "curator.sqlite", BASE_DIR / "snapshots")
    curator = RimeCurator(REF_DB, state)

    if args.run_once:
        res = curator.run_curation(
            trigger=args.trigger,
            dry_run=args.dry_run,
            enqueue_notice=args.enqueue_notice,
        )
        print(json.dumps(res, ensure_ascii=False, indent=2))
        return 0

    httpd = ThreadingHTTPServer((BIND_HOST, BIND_PORT), make_handler(curator, state, api_token))
    print(f"[rime-curator] listening on {BIND_HOST}:{BIND_PORT}", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        httpd.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
