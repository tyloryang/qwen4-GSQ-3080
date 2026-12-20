#!/usr/bin/env python3
"""Zero-dependency stdio MCP server providing web_search and SSRF-safe fetch_url.

Backend priority for web_search:
  1. TAVILY_API_KEY env -> Tavily Search API
  2. BOCHA_API_KEY env  -> Bocha (博查) Web Search API
  3. SEARXNG_URL env    -> SearXNG JSON API
  4. Default keyless    -> cn.bing.com public HTML search (no anti-bot bypass)

Compatible with Python 3.10+ and Strata v0.2.32 serve/mcp.py (newline-delimited JSON-RPC 2.0).
"""
from __future__ import annotations

import html
import ipaddress
import json
import os
import re
import socket
import sys
import urllib.error
import urllib.parse
import urllib.request
from html.parser import HTMLParser

SERVER_NAME = "strata-web-search"
SERVER_VERSION = "1.0.0"
DEFAULT_PROTOCOL = "2025-06-18"
UA = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
)
MAX_FETCH_BYTES = 2 * 1024 * 1024
MAX_REDIRECTS = 5
FETCH_TIMEOUT_S = 15.0
SEARCH_TIMEOUT_S = 15.0

TOOLS = [
    {
        "name": "web_search",
        "description": (
            "Search the live web and return titles, URLs, and short snippets. "
            "Use concise keywords (e.g. 'NVIDIA V100 显存带宽' or '北京 今天 天气'). "
            "Follow up with fetch_url when full page content is needed."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "query": {"type": "string", "description": "Search query keywords."},
                "max_results": {
                    "type": "integer",
                    "description": "Maximum number of results to return (1-10, default 5).",
                    "default": 5,
                    "minimum": 1,
                    "maximum": 10,
                },
            },
            "required": ["query"],
        },
    },
    {
        "name": "fetch_url",
        "description": (
            "Fetch a public http/https webpage and extract clean readable text. "
            "Private, loopback, and local network addresses are blocked."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "url": {"type": "string", "description": "Public http:// or https:// URL."},
                "max_chars": {
                    "type": "integer",
                    "description": "Max characters of extracted text (500-18000, default 12000).",
                    "default": 12000,
                    "minimum": 500,
                    "maximum": 18000,
                },
            },
            "required": ["url"],
        },
    },
]


def _log(msg: str) -> None:
    sys.stderr.write(f"[web_search_mcp] {msg}\n")
    sys.stderr.flush()


def _strip_tags(raw: str) -> str:
    txt = html.unescape(re.sub(r"<[^>]+>", " ", raw))
    return re.sub(r"\s+", " ", txt).strip()


def _is_public_url(url: str) -> tuple[bool, str]:
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in ("http", "https"):
        return False, f"unsupported URL scheme: {parsed.scheme!r} (only http/https allowed)"
    host = parsed.hostname
    if not host:
        return False, "missing hostname"
    if host.lower() in ("localhost", "localhost.localdomain"):
        return False, "loopback host is blocked"
    port = parsed.port or (443 if parsed.scheme == "https" else 80)
    try:
        infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    except socket.gaierror as e:
        return False, f"DNS resolution failed for {host}: {e}"
    if not infos:
        return False, f"no IP addresses resolved for {host}"
    for info in infos:
        ip_str = info[4][0]
        try:
            ip = ipaddress.ip_address(ip_str)
        except ValueError:
            return False, f"invalid resolved IP: {ip_str}"
        if (
            ip.is_private
            or ip.is_loopback
            or ip.is_link_local
            or ip.is_multicast
            or ip.is_reserved
            or ip.is_unspecified
        ):
            return False, f"non-public IP address blocked: {ip_str}"
    return True, ""


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


_NO_REDIRECT_OPENER = urllib.request.build_opener(_NoRedirect)


def _safe_http_get(url: str, timeout: float, max_bytes: int) -> tuple[str, str, bytes]:
    cur = url
    for _ in range(MAX_REDIRECTS + 1):
        ok, reason = _is_public_url(cur)
        if not ok:
            raise ValueError(reason)
        req = urllib.request.Request(
            cur,
            headers={
                "User-Agent": UA,
                "Accept": "text/html,application/xhtml+xml,text/plain,application/json;q=0.9,*/*;q=0.5",
                "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
            },
        )
        try:
            with _NO_REDIRECT_OPENER.open(req, timeout=timeout) as resp:
                ctype = resp.headers.get("Content-Type", "")
                data = resp.read(max_bytes)
                return cur, ctype, data
        except urllib.error.HTTPError as e:
            if e.code in (301, 302, 303, 307, 308):
                loc = e.headers.get("Location")
                if not loc:
                    raise RuntimeError(f"HTTP {e.code} redirect without Location")
                cur = urllib.parse.urljoin(cur, loc)
                continue
            raise RuntimeError(f"HTTP {e.code}: {e.reason}")
    raise RuntimeError("too many redirects")


class _TextExtractor(HTMLParser):
    SKIP_TAGS = {"script", "style", "noscript", "svg", "template", "iframe"}
    BLOCK_TAGS = {
        "p", "div", "section", "article", "header", "footer", "nav", "main",
        "br", "hr", "li", "tr", "td", "th", "h1", "h2", "h3", "h4", "h5", "h6",
        "pre", "blockquote", "dt", "dd",
    }

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self._skip_depth = 0
        self._in_title = False
        self.title_parts: list[str] = []
        self.parts: list[str] = []

    def handle_starttag(self, tag: str, attrs) -> None:
        t = tag.lower()
        if t in self.SKIP_TAGS:
            self._skip_depth += 1
        elif t == "title":
            self._in_title = True
        elif t in self.BLOCK_TAGS and self._skip_depth == 0:
            self.parts.append("\n")

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t in self.SKIP_TAGS and self._skip_depth > 0:
            self._skip_depth -= 1
        elif t == "title":
            self._in_title = False
        elif t in self.BLOCK_TAGS and self._skip_depth == 0:
            self.parts.append("\n")

    def handle_data(self, data: str) -> None:
        if self._skip_depth > 0:
            return
        if self._in_title:
            self.title_parts.append(data)
        else:
            self.parts.append(data)

    def get_result(self) -> tuple[str, str]:
        title = re.sub(r"\s+", " ", "".join(self.title_parts)).strip()
        raw = "".join(self.parts)
        lines = [re.sub(r"[ \t\r\f\v]+", " ", ln).strip() for ln in raw.splitlines()]
        cleaned = "\n".join(ln for ln in lines if ln)
        return title, cleaned


def _detect_charset(ctype: str, data: bytes) -> str:
    m = re.search(r"charset=([^\s;]+)", ctype, re.I)
    if m:
        return m.group(1).strip().strip('"').strip("'")
    head = data[:2048].decode("ascii", "ignore")
    m2 = re.search(r'charset=["\']?([A-Za-z0-9._-]+)', head, re.I)
    if m2:
        return m2.group(1)
    return "utf-8"


def _search_tavily(query: str, max_results: int, api_key: str) -> tuple[str, list[dict]]:
    payload = json.dumps({
        "api_key": api_key,
        "query": query,
        "max_results": max_results,
        "search_depth": "basic",
    }).encode("utf-8")
    req = urllib.request.Request(
        "https://api.tavily.com/search",
        data=payload,
        headers={"Content-Type": "application/json", "User-Agent": UA},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=SEARCH_TIMEOUT_S) as resp:
        obj = json.loads(resp.read().decode("utf-8", "replace"))
    results = [
        {
            "title": str(it.get("title") or "").strip(),
            "url": str(it.get("url") or "").strip(),
            "snippet": re.sub(r"\s+", " ", str(it.get("content") or "")).strip()[:320],
        }
        for it in (obj.get("results") or [])[:max_results]
    ]
    return "tavily", results


def _search_bocha(query: str, max_results: int, api_key: str) -> tuple[str, list[dict]]:
    payload = json.dumps({
        "query": query,
        "summary": True,
        "count": max_results,
    }).encode("utf-8")
    req = urllib.request.Request(
        "https://api.bochaai.com/v1/web-search",
        data=payload,
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {api_key}",
            "User-Agent": UA,
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=SEARCH_TIMEOUT_S) as resp:
        obj = json.loads(resp.read().decode("utf-8", "replace"))
    pages = ((obj.get("data") or {}).get("webPages") or {}).get("value") or []
    results = [
        {
            "title": str(it.get("name") or "").strip(),
            "url": str(it.get("url") or "").strip(),
            "snippet": re.sub(
                r"\s+", " ", str(it.get("summary") or it.get("snippet") or "")
            ).strip()[:320],
        }
        for it in pages[:max_results]
    ]
    return "bocha", results


def _search_searxng(query: str, max_results: int, base_url: str) -> tuple[str, list[dict]]:
    url = base_url.rstrip("/") + "/search?" + urllib.parse.urlencode(
        {"q": query, "format": "json"}
    )
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=SEARCH_TIMEOUT_S) as resp:
        obj = json.loads(resp.read().decode("utf-8", "replace"))
    results = [
        {
            "title": str(it.get("title") or "").strip(),
            "url": str(it.get("url") or "").strip(),
            "snippet": re.sub(r"\s+", " ", str(it.get("content") or "")).strip()[:320],
        }
        for it in (obj.get("results") or [])[:max_results]
    ]
    return "searxng", results


def _search_bing_cn(query: str, max_results: int) -> tuple[str, list[dict]]:
    url = "https://cn.bing.com/search?q=" + urllib.parse.quote(query)
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": UA,
            "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
        },
    )
    with urllib.request.urlopen(req, timeout=SEARCH_TIMEOUT_S) as resp:
        body = resp.read(512 * 1024).decode("utf-8", "replace")
    if re.search(r"verify you are human|security verification|b_captcha", body, re.I):
        raise RuntimeError(
            "search engine returned a verification gate; configure TAVILY_API_KEY, "
            "BOCHA_API_KEY, or SEARXNG_URL for reliable API access"
        )
    items = re.findall(r'<li class="b_algo"[^>]*>.*?</li>', body, re.S)
    results: list[dict] = []
    for it in items:
        m = re.search(r'<h2[^>]*>.*?href="([^"]+)"[^>]*>(.*?)</a>', it, re.S)
        if not m:
            continue
        link = html.unescape(m.group(1)).strip()
        title = _strip_tags(m.group(2))
        snip_m = re.search(
            r'<div class="b_caption"[^>]*>(.*?)</div>|<p[^>]*>(.*?)</p>', it, re.S
        )
        snip_raw = (snip_m.group(1) or snip_m.group(2)) if snip_m else ""
        snippet = _strip_tags(snip_raw)[:320]
        if not link.startswith(("http://", "https://")) or not title:
            continue
        results.append({"title": title, "url": link, "snippet": snippet})
        if len(results) >= max_results:
            break
    return "bing_cn", results


def do_web_search(args: dict) -> str:
    query = str(args.get("query") or "").strip()
    if not query:
        raise ValueError("query is required")
    try:
        max_results = int(args.get("max_results", 5))
    except (TypeError, ValueError):
        max_results = 5
    max_results = max(1, min(10, max_results))

    tavily_key = os.environ.get("TAVILY_API_KEY", "").strip()
    bocha_key = os.environ.get("BOCHA_API_KEY", "").strip()
    searxng_url = os.environ.get("SEARXNG_URL", "").strip()

    if tavily_key:
        backend, results = _search_tavily(query, max_results, tavily_key)
    elif bocha_key:
        backend, results = _search_bocha(query, max_results, bocha_key)
    elif searxng_url:
        backend, results = _search_searxng(query, max_results, searxng_url)
    else:
        backend, results = _search_bing_cn(query, max_results)

    if not results:
        return f"No results returned from {backend} for query: {query}"

    lines = [f"Search backend: {backend} | Query: {query} | Results: {len(results)}"]
    for idx, r in enumerate(results, 1):
        lines.append(f"\n[{idx}] {r['title']}")
        lines.append(f"URL: {r['url']}")
        if r["snippet"]:
            lines.append(f"Snippet: {r['snippet']}")
    return "\n".join(lines)


def do_fetch_url(args: dict) -> str:
    url = str(args.get("url") or "").strip()
    if not url:
        raise ValueError("url is required")
    try:
        max_chars = int(args.get("max_chars", 12000))
    except (TypeError, ValueError):
        max_chars = 12000
    max_chars = max(500, min(18000, max_chars))

    final_url, ctype, data = _safe_http_get(url, FETCH_TIMEOUT_S, MAX_FETCH_BYTES)
    charset = _detect_charset(ctype, data)
    try:
        text_raw = data.decode(charset, errors="replace")
    except LookupError:
        text_raw = data.decode("utf-8", errors="replace")

    if "html" in ctype.lower() or "<html" in text_raw[:500].lower():
        parser = _TextExtractor()
        parser.feed(text_raw)
        title, body = parser.get_result()
    else:
        title = ""
        body = text_raw.strip()

    truncated = len(body) > max_chars
    if truncated:
        body = body[:max_chars] + "\n...[truncated]"

    header = [f"URL: {final_url}"]
    if title:
        header.append(f"Title: {title}")
    if ctype:
        header.append(f"Content-Type: {ctype}")
    if truncated:
        header.append(f"Note: truncated to {max_chars} chars")
    return "\n".join(header) + "\n\n" + body


def _send(obj: dict) -> None:
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def handle_message(msg: dict) -> None:
    mid = msg.get("id")
    method = msg.get("method", "")
    params = msg.get("params") or {}

    # Notifications have no id and expect no response.
    if mid is None:
        return

    if method == "initialize":
        proto = str(params.get("protocolVersion") or DEFAULT_PROTOCOL)
        _send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": {
                "protocolVersion": proto,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
            },
        })
    elif method == "ping":
        _send({"jsonrpc": "2.0", "id": mid, "result": {}})
    elif method == "tools/list":
        _send({"jsonrpc": "2.0", "id": mid, "result": {"tools": TOOLS}})
    elif method == "tools/call":
        name = params.get("name", "")
        arguments = params.get("arguments") or {}
        try:
            if name == "web_search":
                out = do_web_search(arguments)
            elif name == "fetch_url":
                out = do_fetch_url(arguments)
            else:
                raise ValueError(f"unknown tool: {name}")
            _send({
                "jsonrpc": "2.0",
                "id": mid,
                "result": {
                    "content": [{"type": "text", "text": out}],
                    "isError": False,
                },
            })
        except Exception as e:
            _log(f"tool {name} error: {type(e).__name__}: {e}")
            _send({
                "jsonrpc": "2.0",
                "id": mid,
                "result": {
                    "content": [{"type": "text", "text": f"error: {type(e).__name__}: {e}"}],
                    "isError": True,
                },
            })
    else:
        _send({
            "jsonrpc": "2.0",
            "id": mid,
            "error": {"code": -32601, "message": f"Method not found: {method}"},
        })


def main() -> None:
    _log("started (stdio)")
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError as e:
            _log(f"invalid JSON: {e}")
            continue
        if isinstance(msg, dict):
            handle_message(msg)


if __name__ == "__main__":
    main()
