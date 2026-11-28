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
