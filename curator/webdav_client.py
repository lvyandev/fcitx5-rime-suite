"""Generic WebDAV client for RimeSync (configured via environment variables)."""
from __future__ import annotations

import base64
import email.utils
import os
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from typing import Optional


@dataclass
class DavItem:
    name: str
    is_dir: bool
    mtime: float
    size: int = 0


def load_webdav_config() -> tuple[str, str, str]:
    base_url = (os.environ.get("WEBDAV_LAN_URL") or os.environ.get("WEBDAV_BASE_URL") or "").strip().rstrip("/")
    user = os.environ.get("WEBDAV_USERNAME", "").strip()
    pwd = os.environ.get("WEBDAV_PASSWORD", "")
    if not base_url or not user or not pwd:
        raise RuntimeError(
            "WebDAV config missing: set WEBDAV_BASE_URL (or WEBDAV_LAN_URL), WEBDAV_USERNAME, WEBDAV_PASSWORD"
        )
    return base_url, user, pwd


class WebDavClient:
    def __init__(self, base_url: Optional[str] = None) -> None:
        env_url, user, pwd = load_webdav_config()
        self.base_url = (base_url or env_url).rstrip("/")
        token = base64.b64encode(f"{user}:{pwd}".encode("utf-8")).decode("ascii")
        self._auth = f"Basic {token}"
        bypass_proxy = os.environ.get("WEBDAV_BYPASS_PROXY", "1").strip() in ("1", "true", "yes")
        self._opener = (
            urllib.request.build_opener(urllib.request.ProxyHandler({}))
            if bypass_proxy
            else urllib.request.build_opener()
        )
        self._created_dirs: set[str] = set()

    def _url(self, rel: str, *, trailing_slash: bool = False) -> str:
        rel_clean = rel.strip("/")
        if not rel_clean:
            return self.base_url + ("/" if trailing_slash else "")
        encoded = "/".join(urllib.parse.quote(seg) for seg in rel_clean.split("/") if seg)
        return f"{self.base_url}/{encoded}" + ("/" if trailing_slash else "")

    def _request(
        self,
        method: str,
        rel: str,
        *,
        data: Optional[bytes] = None,
        headers: Optional[dict[str, str]] = None,
        trailing_slash: bool = False,
        timeout: int = 25,
    ) -> tuple[int, dict[str, str], bytes]:
        url = self._url(rel, trailing_slash=trailing_slash)
        req_headers = {"Authorization": self._auth}
        if headers:
            req_headers.update(headers)
        req = urllib.request.Request(url, data=data, headers=req_headers, method=method)
        try:
            with self._opener.open(req, timeout=timeout) as resp:
                return resp.status, {k.lower(): v for k, v in resp.headers.items()}, resp.read()
        except urllib.error.HTTPError as err:
            body = err.read() if err.fp else b""
            return err.code, {k.lower(): v for k, v in err.headers.items()}, body

    def mkcol(self, rel_dir: str) -> None:
        acc = ""
        for seg in [p for p in rel_dir.strip("/").split("/") if p]:
            acc = f"{acc}/{seg}" if acc else seg
            if acc in self._created_dirs:
                continue
            code, _, _ = self._request("MKCOL", acc, trailing_slash=True)
            if code in (200, 201, 204, 301, 405):
                self._created_dirs.add(acc)

    def propfind(self, rel_dir: str, depth: str = "1") -> list[DavItem]:
        code, _, body = self._request(
            "PROPFIND",
            rel_dir,
            headers={"Depth": depth},
            trailing_slash=True,
        )
        if code not in (200, 207):
            return []
        try:
            root = ET.fromstring(body)
        except Exception:
            return []
        base_path = urllib.parse.urlparse(self._url(rel_dir)).path.rstrip("/")
        items: list[DavItem] = []
        for resp in root.findall(".//{DAV:}response"):
            href_el = resp.find("{DAV:}href")
            if href_el is None or not href_el.text:
                continue
            href = urllib.parse.unquote(href_el.text).rstrip("/")
            if href == base_path:
                continue
            is_dir = resp.find(".//{DAV:}collection") is not None
            lm_el = resp.find(".//{DAV:}getlastmodified")
            mtime = 0.0
            if lm_el is not None and lm_el.text:
                try:
                    mtime = email.utils.parsedate_to_datetime(lm_el.text).timestamp()
                except Exception:
                    pass
            sz_el = resp.find(".//{DAV:}getcontentlength")
            size = int(sz_el.text) if (sz_el is not None and sz_el.text and sz_el.text.isdigit()) else 0
            name = href[len(base_path):].lstrip("/") if href.startswith(base_path) else href.rsplit("/", 1)[-1]
            if name and "/" not in name:
                items.append(DavItem(name=name, is_dir=is_dir, mtime=mtime, size=size))
        return items

    def get_bytes(self, rel_file: str) -> Optional[bytes]:
        code, _, body = self._request("GET", rel_file)
        if code == 200:
            return body
        if code == 404:
            return None
        raise RuntimeError(f"WebDAV GET {rel_file} failed with HTTP {code}")

    def get_text(self, rel_file: str) -> Optional[str]:
        b = self.get_bytes(rel_file)
        return b.decode("utf-8", errors="replace") if b is not None else None

    def put_bytes(self, rel_file: str, data: bytes) -> None:
        parent = rel_file.strip("/").rsplit("/", 1)[0] if "/" in rel_file.strip("/") else ""
        if parent:
            self.mkcol(parent)
        code, _, _ = self._request(
            "PUT",
            rel_file,
            data=data,
            headers={"Content-Type": "application/octet-stream"},
        )
        if code not in (200, 201, 204):
            raise RuntimeError(f"WebDAV PUT {rel_file} failed with HTTP {code}")

    def put_text(self, rel_file: str, text: str) -> None:
        self.put_bytes(rel_file, text.encode("utf-8"))

    def move(self, src_rel: str, dst_rel: str) -> bool:
        parent = dst_rel.strip("/").rsplit("/", 1)[0] if "/" in dst_rel.strip("/") else ""
        if parent:
            self.mkcol(parent)
        dst_url = self._url(dst_rel)
        code, _, _ = self._request(
            "MOVE",
            src_rel,
            headers={"Destination": dst_url, "Overwrite": "T"},
        )
        return code in (200, 201, 204)
