"""CHAT-F3.S1: fail-closed, no-plaintext-on-disk media inspection adapters.

ClamAV clamd INSTREAM sends data to the explicitly configured internal scanner.
FFprobe receives media only on stdin. Neither provider writes a plaintext file.
Security gate: no configured/available provider means NO media acceptance.
"""
from __future__ import annotations

import json
import math
import socket
import subprocess
import time
import wave
from io import BytesIO

_MAX_INPUT = 15 * 1024 * 1024
_CHUNK = 64 * 1024
_TIMEOUT = 8.0


def scan_with_clamd(data: bytes, mime: str, *, socket_path: str | None = None,
                    host: str | None = None, port: int = 3310) -> bool:
    """Accept only an explicit clamd 'stream: OK'; all other outcomes deny.

    Prefer a local Unix socket. If TCP is used, operators must provision an
    internal, non-public clamd endpoint; INSTREAM does not encrypt transport.
    """
    if not isinstance(data, bytes) or not 0 < len(data) <= _MAX_INPUT:
        return False
    if not isinstance(mime, str) or not mime:
        return False
    if bool(socket_path) == bool(host):
        return False
    if socket_path is not None and (not isinstance(socket_path, str) or not socket_path.strip()):
        return False
    if host is not None and (not isinstance(host, str) or not host.strip()):
        return False
    if isinstance(port, bool) or not isinstance(port, int) or not 1 <= port <= 65535:
        return False
    try:
        if socket_path:
            unix_family = getattr(socket, "AF_UNIX", None)
            if unix_family is None:
                return False  # Unsupported on this host; never bypass scanning.
            connection = socket.socket(unix_family, socket.SOCK_STREAM)
            connection.settimeout(_TIMEOUT)
            try:
                connection.connect(socket_path)
            except BaseException:
                connection.close()
                raise
        else:
            connection = socket.create_connection((host, port), timeout=_TIMEOUT)
        with connection as stream:
            stream.settimeout(_TIMEOUT)
            stream.sendall(b"zINSTREAM\0")
            for index in range(0, len(data), _CHUNK):
                chunk = data[index:index + _CHUNK]
                stream.sendall(len(chunk).to_bytes(4, "big") + chunk)
            stream.sendall(b"\x00\x00\x00\x00")
            # TCP can split a short clamd reply into multiple packets. Bound
            # both the complete reply and total read time; never accept a prefix.
            deadline = time.monotonic() + _TIMEOUT
            answer = bytearray()
            while len(answer) < 1024:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return False
                stream.settimeout(remaining)
                part = stream.recv(1024 - len(answer))
                if not part:
                    return False
                answer.extend(part)
                if b"\0" in answer or b"\n" in answer:
                    return bytes(answer) in (b"stream: OK\0", b"stream: OK\n")
            return False
    except (OSError, TimeoutError, ValueError, OverflowError):
        return False


def _pcm_wave_duration(data: bytes) -> float | None:
    """Validate a bounded PCM WAV's actual frames, not only its declared length."""
    try:
        if len(data) < 12 or data[:4] != b"RIFF" or data[8:12] != b"WAVE":
            return None
        if int.from_bytes(data[4:8], "little") + 8 != len(data):
            return None
        with wave.open(BytesIO(data), "rb") as audio:
            channels, width, rate, count = (audio.getnchannels(), audio.getsampwidth(),
                                             audio.getframerate(), audio.getnframes())
            if (audio.getcomptype() != "NONE" or not 1 <= channels <= 2
                    or width not in (1, 2, 3, 4) or not 8000 <= rate <= 192000
                    or not 0 < count <= 180 * rate):
                return None
            remaining = count
            while remaining:
                frames = min(remaining, 8192)
                if len(audio.readframes(frames)) != frames * channels * width:
                    return None
                remaining -= frames
            return count / rate
    except (wave.Error, EOFError, OSError, ValueError, OverflowError):
        return None


def probe_audio_with_ffprobe(data: bytes, mime: str, *, binary: str = "ffprobe") -> float | None:
    """Parse verified audio-stream duration over a pipe; never write PHI to disk."""
    if not isinstance(data, bytes) or not 0 < len(data) <= _MAX_INPUT:
        return None
    if mime not in {"audio/ogg", "audio/wav", "audio/mp4"}:
        return None
    if not isinstance(binary, str) or not binary.strip():
        return None
    try:
        # Pin the demuxer and permit only stdin transport. Embedded references
        # must never cause FFprobe to access a filesystem or a remote URL.
        demuxer = {"audio/ogg": "ogg", "audio/wav": "wav", "audio/mp4": "mov"}[mime]
        result = subprocess.run(
            [binary, "-hide_banner", "-v", "error", "-protocol_whitelist", "pipe",
             "-f", demuxer, "-show_entries", "format=duration:stream=codec_type",
             "-of", "json", "-i", "pipe:0"],
            input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            timeout=_TIMEOUT, check=False,
        )
        if result.returncode != 0 or len(result.stdout) > 65536:
            return None
        parsed = json.loads(result.stdout)
        if not isinstance(parsed, dict):
            return None
        streams = parsed.get("streams")
        if not isinstance(streams, list) or not streams or not all(
            isinstance(item, dict) and item.get("codec_type") == "audio"
            for item in streams
        ):
            return None
        formatted = parsed.get("format")
        if not isinstance(formatted, dict):
            return None
        if mime == "audio/wav":
            # A non-seekable pipe may return N/A (including valid PCM recordings).
            # Still require successful FFprobe audio inspection, then verify the
            # actual PCM frame count from the same in-memory payload.
            return _pcm_wave_duration(data)
        seconds = float(formatted.get("duration"))
        if not math.isfinite(seconds) or not 0 < seconds <= 180:
            return None
        return seconds
    except (OSError, TimeoutError, subprocess.TimeoutExpired,
            ValueError, TypeError, OverflowError, json.JSONDecodeError):
        return None
