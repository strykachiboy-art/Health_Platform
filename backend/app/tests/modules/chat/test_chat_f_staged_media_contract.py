from pathlib import Path
from flask import Flask
from cryptography.fernet import Fernet
import pytest
from app.core.exceptions import ValidationError
from app.modules.chat.services import chat_media_service as media
from app.modules.chat.schemas.message_schema import MessageAttachmentResponse


def test_non_testing_profile_cannot_enable_donor(tmp_path):
    app=Flask(__name__)
    app.config.update(CHAT_MEDIA_ENABLED=True, CHAT_MEDIA_PRIVATE_ROOT=str(tmp_path), CHAT_MEDIA_FERNET_KEY=Fernet.generate_key(), CHAT_MEDIA_SCAN_CALLBACK=lambda *_: True)
    with app.app_context(), pytest.raises(ValidationError):
        media._configured()


def test_testing_profile_requires_encryption_and_scanner(tmp_path):
    app=Flask(__name__);app.testing=True
    app.config.update(CHAT_MEDIA_ENABLED=True, CHAT_MEDIA_PRIVATE_ROOT=str(tmp_path))
    with app.app_context():
        with pytest.raises(ValidationError): media._configured()
        app.config["CHAT_MEDIA_FERNET_KEY"]=Fernet.generate_key()
        with pytest.raises(ValidationError): media._configured()
        app.config["CHAT_MEDIA_SCAN_CALLBACK"]=lambda *_: True
        root, key, scanner, _=media._configured()
        sample=b"synthetic photo bytes"
        encrypted=key.encrypt(sample)
        assert sample not in encrypted and key.decrypt(encrypted)==sample
        assert root==tmp_path.resolve()


def test_private_attachment_schema_never_exposes_storage_key():
    assert "storage_key" not in MessageAttachmentResponse.model_fields
    assert "checksum" not in MessageAttachmentResponse.model_fields


def test_public_storage_overlap_is_rejected(tmp_path):
    app=Flask(__name__);app.testing=True
    app.config.update(CHAT_MEDIA_ENABLED=True, CHAT_MEDIA_PRIVATE_ROOT=str(tmp_path/"private"), STORAGE_ROOT=str(tmp_path), CHAT_MEDIA_FERNET_KEY=Fernet.generate_key(), CHAT_MEDIA_SCAN_CALLBACK=lambda *_: True)
    with app.app_context(), pytest.raises(ValidationError): media._configured()


# WIN08A provider contract tests: synthetic bytes only; no live service required.
from app.modules.chat.services import chat_media_security_provider as providers
from io import BytesIO
import wave
import json
from types import SimpleNamespace


def _wav():
    out = BytesIO()
    with wave.open(out, "wb") as audio:
        audio.setnchannels(1)
        audio.setsampwidth(2)
        audio.setframerate(16000)
        audio.writeframes(b"\x00\x00" * 8000)
    return out.getvalue()


@pytest.mark.parametrize("chunks,expected", [
    ([b"stream: ", b"OK\x00"], True),
    ([b"stream: OK"], False),
    ([b"stream: FOUND\x00"], False),
    ([b"stream: OK\x00extra"], False),
    ([b"x" * 1024], False),
])
def test_win08a_clamd_bounded_complete_reply(monkeypatch, chunks, expected):
    class Scanner:
        def __enter__(self): return self
        def __exit__(self, *_): pass
        def settimeout(self, timeout): assert timeout > 0
        def sendall(self, value): pass
        def recv(self, size): return chunks.pop(0) if chunks else b""
    monkeypatch.setattr(providers.socket, "create_connection", lambda *_a, **_kw: Scanner())
    assert providers.scan_with_clamd(b"synthetic", "application/pdf", host="127.0.0.1") is expected


@pytest.mark.parametrize("scenario,expected", [("valid", 0.5), ("truncated", None),
    ("video", None), ("failed", None)])
def test_win08a_wav_pipe_duration_and_protocol_boundary(monkeypatch, scenario, expected):
    raw = _wav()
    if scenario == "truncated":
        raw = raw[:-2]
    def fake(args, **kwargs):
        assert args[args.index("-protocol_whitelist") + 1] == "pipe"
        assert args[args.index("-f") + 1] == "wav"
        assert args[-1] == "pipe:0" and kwargs["input"] == raw
        streams = [{"codec_type": "audio"}]
        if scenario == "video": streams.append({"codec_type": "video"})
        return SimpleNamespace(returncode=1 if scenario == "failed" else 0,
            stdout=json.dumps({"streams": streams, "format": {"duration": "N/A"}}).encode())
    monkeypatch.setattr(providers.subprocess, "run", fake)
    assert providers.probe_audio_with_ffprobe(raw, "audio/wav") == expected
