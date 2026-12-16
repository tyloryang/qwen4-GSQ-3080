"""serve/video_frames.py - extract uniformly sampled JPEG frames from video parts for Strata's still-image vision tower.

Supported content part types (OpenAI / Responses / generic):
  {"type": "video_url", "video_url": {"url": "data:video/mp4;base64,..." | "http(s)://..." | "file://..." | "/path/to.mp4"}}
  {"type": "input_video", "video_url": ...}
  {"type": "video", "video": ... | "source": ...}

Optional keys on the part (or inside video_url dict):
  max_frames (default 12, clamped 1..32; env STRATA_VIDEO_MAX_FRAMES)
  fps        (optional float; if set, samples round(duration * fps) capped at max_frames; env STRATA_VIDEO_FPS)
  max_side   (default 640 px long side; clamped 128..1280; env STRATA_VIDEO_MAX_SIDE)

Audio tracks are ignored; frames are passed as timestamped image parts to strata-vision.
"""
from __future__ import annotations

import base64
import collections
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
import threading
import urllib.parse
import urllib.request
from pathlib import Path

VIDEO_PARTS = ("video_url", "input_video", "video")
_MAX_CACHE = 8
_MAX_DOWNLOAD_BYTES = 128 << 20
_CACHE: "collections.OrderedDict[tuple, list[dict]]" = collections.OrderedDict()
_CACHE_LOCK = threading.Lock()


def _find_bin(name: str) -> str | None:
    p = shutil.which(name)
    if p:
        return p
    for cand in (Path.home() / ".local/bin" / name, Path("/usr/local/bin") / name, Path("/usr/bin") / name):
        if cand.is_file() and os.access(cand, os.X_OK):
            return str(cand)
    return None


def ffmpeg_available() -> bool:
    return bool(_find_bin("ffmpeg") and _find_bin("ffprobe"))


def has_video(messages: list[dict]) -> bool:
    for m in messages or []:
        c = m.get("content")
        if isinstance(c, list) and any(isinstance(p, dict) and p.get("type") in VIDEO_PARTS for p in c):
            return True
    return False


def video_source(part: dict) -> str:
    val = part.get("source")
    if isinstance(val, str) and val:
        return val
    for key in ("video_url", "video"):
        v = part.get(key)
        if isinstance(v, str) and v:
            return v
        if isinstance(v, dict):
            u = v.get("url") or v.get("path")
            if isinstance(u, str) and u:
                return u
    return ""


def video_options(part: dict) -> dict:
    nested = part.get("video_url") if isinstance(part.get("video_url"), dict) else {}
    out = {}
    for k in ("max_frames", "fps", "max_side"):
        if k in part and part[k] is not None:
            out[k] = part[k]
        elif k in nested and nested[k] is not None:
            out[k] = nested[k]
    return out


def video_sources(messages: list[dict]) -> list[str]:
    srcs = []
    for m in messages or []:
        c = m.get("content")
        if not isinstance(c, list):
            continue
        for p in c:
            if isinstance(p, dict) and p.get("type") in VIDEO_PARTS:
                s = video_source(p)
                if s:
                    srcs.append(s)
    return srcs


def _env_int(name: str, default: int, lo: int, hi: int) -> int:
    try:
        v = int(os.environ.get(name, str(default)))
    except ValueError:
        v = default
    return max(lo, min(hi, v))


def _env_float(name: str, default: float | None) -> float | None:
    raw = os.environ.get(name, "").strip()
    if not raw:
        return default
    try:
        v = float(raw)
        return v if v > 0 else default
    except ValueError:
        return default


def _fmt_ts(sec: float) -> str:
    if sec < 0:
        sec = 0.0
    m = int(sec // 60)
    s = sec - m * 60
    return f"{m:02d}:{s:04.1f}"


def _materialize_video(src: str, tmpdir: Path, offline: bool) -> tuple[Path, str]:
    if src.startswith("data:"):
        m = re.match(r"^data:([^;,]+)?(?:;base64)?,(.*)$", src, flags=re.DOTALL | re.IGNORECASE)
        if not m:
            raise ValueError("invalid data: video URL")
        mime = (m.group(1) or "video/mp4").lower()
        ext = {"video/webm": ".webm", "video/quicktime": ".mov", "video/x-matroska": ".mkv",
               "video/avi": ".avi", "video/x-msvideo": ".avi"}.get(mime, ".mp4")
        raw = base64.b64decode(m.group(2), validate=False)
        if len(raw) > _MAX_DOWNLOAD_BYTES:
            raise ValueError(f"video exceeds {_MAX_DOWNLOAD_BYTES >> 20} MiB limit")
        p = tmpdir / f"input{ext}"
        p.write_bytes(raw)
        return p, hashlib.sha256(raw).hexdigest()
    if src.startswith(("http://", "https://")):
        if offline:
            raise ValueError("offline mode cannot download a video URL; send a data: video instead")
        req = urllib.request.Request(src, headers={"User-Agent": "Strata/0.2"})
        buf = bytearray()
        with urllib.request.urlopen(req, timeout=60) as resp:
            while True:
                chunk = resp.read(1 << 20)
                if not chunk:
                    break
                buf.extend(chunk)
                if len(buf) > _MAX_DOWNLOAD_BYTES:
                    raise ValueError(f"video exceeds {_MAX_DOWNLOAD_BYTES >> 20} MiB limit")
        ext = Path(urllib.parse.urlparse(src).path).suffix or ".mp4"
        if not re.fullmatch(r"\.[a-zA-Z0-9]{1,8}", ext):
            ext = ".mp4"
        p = tmpdir / f"input{ext}"
        p.write_bytes(buf)
        return p, hashlib.sha256(buf).hexdigest()
    if src.startswith("file://"):
        path = Path(urllib.parse.unquote(urllib.parse.urlparse(src).path))
    else:
        path = Path(src)
    if not path.is_file():
        raise ValueError(f"video file not found: {src}")
    st = path.stat()
    if st.st_size > _MAX_DOWNLOAD_BYTES:
        raise ValueError(f"video exceeds {_MAX_DOWNLOAD_BYTES >> 20} MiB limit")
    key = hashlib.sha256(f"{path.resolve()}|{st.st_size}|{st.st_mtime_ns}".encode()).hexdigest()
    return path, key


def _probe_duration(ffprobe: str, path: Path) -> float:
    cmd = [ffprobe, "-v", "error", "-show_entries", "format=duration", "-of", "json", str(path)]
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
    if res.returncode != 0:
        return 0.0
    try:
        data = json.loads(res.stdout or "{}")
        return max(0.0, float((data.get("format") or {}).get("duration") or 0.0))
    except (ValueError, TypeError):
        return 0.0


def extract_video_parts(src: str, opts: dict | None = None, *, offline: bool = False) -> list[dict]:
    ffmpeg = _find_bin("ffmpeg")
    ffprobe = _find_bin("ffprobe")
    if not ffmpeg or not ffprobe:
        raise ValueError("video support requires ffmpeg and ffprobe in PATH (or ~/.local/bin)")
    opts = opts or {}
    default_max = _env_int("STRATA_VIDEO_MAX_FRAMES", 12, 1, 32)
    default_side = _env_int("STRATA_VIDEO_MAX_SIDE", 640, 128, 1280)
    default_fps = _env_float("STRATA_VIDEO_FPS", None)
    try:
        max_frames = max(1, min(32, int(opts.get("max_frames", default_max))))
    except (TypeError, ValueError):
        max_frames = default_max
    try:
        max_side = max(128, min(1280, int(opts.get("max_side", default_side))))
    except (TypeError, ValueError):
        max_side = default_side
    fps = default_fps
    if opts.get("fps") is not None:
        try:
            fv = float(opts["fps"])
            if fv > 0:
                fps = fv
        except (TypeError, ValueError):
            pass

    with tempfile.TemporaryDirectory(prefix="strata-vid-") as td:
        tmpdir = Path(td)
        vpath, digest = _materialize_video(src, tmpdir, offline=offline)
        ck = (digest, max_frames, round(fps, 3) if fps else None, max_side)
        with _CACHE_LOCK:
            hit = _CACHE.get(ck)
            if hit is not None:
                _CACHE.move_to_end(ck)
                return [dict(x) for x in hit]

        dur = _probe_duration(ffprobe, vpath)
        if dur > 0.05:
            if fps is not None:
                n = max(1, min(max_frames, int(round(dur * fps))))
            else:
                # sensible default: ~1 fps for short clips, capped at max_frames across longer clips
                n = max(1, min(max_frames, int(round(dur)) if dur >= 2.0 else max(1, min(max_frames, int(dur * 2) + 1))))
            eff_fps = n / dur
            timestamps = [min(max(0.0, dur - 0.05), (i + 0.5) * dur / n) for i in range(n)]
        else:
            eff_fps = fps or 1.0
            n = max_frames
            timestamps = [i / eff_fps for i in range(n)]

        scale = f"scale='if(gte(iw,ih),min({max_side},iw),-2)':'if(gte(iw,ih),-2,min({max_side},ih))'"
        out_pat = str(tmpdir / "f_%03d.jpg")
        cmd = [
            ffmpeg, "-hide_banner", "-loglevel", "error", "-nostdin",
            "-i", str(vpath),
            "-an", "-sn", "-dn",
            "-vf", f"fps={eff_fps:.6f},{scale}",
            "-frames:v", str(n),
            "-q:v", "3",
            out_pat,
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
        frames = sorted(tmpdir.glob("f_*.jpg"))
        if res.returncode != 0 or not frames:
            # Fallback: extract single frame at t=0
            fb = tmpdir / "f_001.jpg"
            cmd2 = [ffmpeg, "-hide_banner", "-loglevel", "error", "-nostdin", "-i", str(vpath),
                    "-an", "-vf", scale, "-frames:v", "1", "-q:v", "3", str(fb)]
            res2 = subprocess.run(cmd2, capture_output=True, text=True, timeout=60)
            frames = [fb] if fb.is_file() and fb.stat().st_size > 0 else []
            if not frames:
                err = (res.stderr or res2.stderr or "failed to decode video").strip()[:240]
                raise ValueError(f"could not extract video frames: {err}")

        parts: list[dict] = [{
            "type": "text",
            "text": (f"[Video sampled into {len(frames)} frames"
                     + (f", duration ~{dur:.1f}s" if dur > 0 else "")
                     + ", visual only / no audio]"),
        }]
        for idx, fp in enumerate(frames):
            ts = timestamps[idx] if idx < len(timestamps) else (idx / max(eff_fps, 0.01))
            b64 = base64.b64encode(fp.read_bytes()).decode("ascii")
            parts.append({"type": "text", "text": f"[{_fmt_ts(ts)}]"})
            parts.append({"type": "image", "source": f"data:image/jpeg;base64,{b64}"})

        with _CACHE_LOCK:
            _CACHE[ck] = [dict(x) for x in parts]
            while len(_CACHE) > _MAX_CACHE:
                _CACHE.popitem(last=False)
        return parts


def expand_videos_in_place(messages: list[dict], *, offline: bool = False, cancel=None) -> int:
    count = 0
    for m in messages:
        c = m.get("content")
        if not isinstance(c, list):
            continue
        if not any(isinstance(p, dict) and p.get("type") in VIDEO_PARTS for p in c):
            continue
        new_parts: list[dict] = []
        for p in c:
            if isinstance(p, dict) and p.get("type") in VIDEO_PARTS:
                if cancel is not None and cancel.is_set():
                    raise InterruptedError("cancelled")
                src = video_source(p)
                if not src:
                    raise ValueError("video content part is missing url/source")
                opts = video_options(p)
                new_parts.extend(extract_video_parts(src, opts, offline=offline))
                count += 1
            else:
                new_parts.append(p)
        m["content"] = new_parts
    return count
