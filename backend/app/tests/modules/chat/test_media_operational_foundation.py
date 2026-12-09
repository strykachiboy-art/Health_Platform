"""B1-A isolated policy and lifecycle regression; no native transport proof."""
import os
import threading
import time
from types import SimpleNamespace
from unittest.mock import Mock

import pytest
from flask import Flask
from app.core.exceptions import NotFoundError, ServiceUnavailableError
from app.modules.chat.services import media_operational_policy as policy
from app.modules.chat.services import media_runtime_service as media


@pytest.mark.parametrize('flag', sorted(policy.STAGED_FLAGS))
@pytest.mark.parametrize('testing,value,expected', [
    (False, True, False), (True, True, True), (True, False, False),
    (True, 'true', False), (True, 1, False), (False, 'true', False),
])
def test_staged_flag_matrix(flag, testing, value, expected):
    app = Flask(__name__)
    app.testing = testing
    app.config.update({flag: value, 'CHAT_MEDIA_OPERATIONAL_ENABLED': True})
    assert policy.staged_enabled(app, flag) is expected


def test_operational_request_never_approves_or_leaks_configuration():
    app = Flask(__name__)
    app.config.update({flag: True for flag in policy.STAGED_FLAGS})
    app.config.update(CHAT_MEDIA_OPERATIONAL_ENABLED=True, CHAT_MEDIA_LAN_TURN_SECRET='secret-value')
    result = policy.deployment_status(app)
    assert result['operational_requested'] is True
    assert result['operational_activation_allowed'] is False
    assert result['mode'] == 'operational_held'
    assert not any(result['staged_features'].values())
    assert result['operational_holds'] == policy.OPERATIONAL_HOLDS
    assert not result['provider_health_verified'] and not result['remote_turn_verified']
    assert 'secret-value' not in repr(result)
    assert not policy.staged_enabled(app, 'UNREVIEWED_FLAG')


def test_missing_feature_defaults_off():
    app = Flask(__name__)
    app.testing = True
    assert not any(policy.deployment_status(app)['staged_features'].values())
    assert not policy.deployment_status(app)['operational_requested']


def owner():
    app = Flask(__name__)
    app.testing = True
    app.config['CHAT_MEDIA_STAGED_ENABLED'] = True
    runtime = media.Runtime.__new__(media.Runtime)
    runtime.app = app
    runtime.owner_pid = os.getpid()
    runtime.halt = threading.Event()
    runtime.lock = threading.RLock()
    runtime.last_sweep_error = False
    runtime.worker = None
    runtime.leases = {}
    runtime.pipe = Mock()
    runtime.pipe.proc.poll.return_value = None
    runtime.pipe.reader.is_alive.return_value = True
    app.extensions[media.EXTENSION] = runtime
    return app, runtime


@pytest.mark.parametrize('failure', ['halt','pid','flag','testing','process','reader','worker','sweep'])
def test_local_readiness_fails_closed(failure):
    app, runtime = owner()
    assert runtime.ready()
    with app.app_context():
        assert media.runtime() is runtime
        if failure == 'halt': runtime.halt.set()
        elif failure == 'pid': runtime.owner_pid += 1
        elif failure == 'flag': app.config['CHAT_MEDIA_STAGED_ENABLED'] = False
        elif failure == 'testing': app.testing = False
        elif failure == 'process': runtime.pipe.proc.poll.return_value = 1
        elif failure == 'reader': runtime.pipe.reader.is_alive.return_value = False
        elif failure == 'worker': runtime.worker = SimpleNamespace(is_alive=lambda: False)
        elif failure == 'sweep': runtime.last_sweep_error = True
        assert not runtime.ready()
        with pytest.raises((NotFoundError, ServiceUnavailableError)):
            media.runtime()
        with pytest.raises((NotFoundError, ServiceUnavailableError)):
            runtime._assert_owner()
    runtime.pipe.call.assert_not_called()


def test_idle_disabled_owner_stops_native_and_never_renews():
    app, runtime = owner()
    app.config['CHAT_MEDIA_STAGED_ENABLED'] = False
    with app.app_context():
        runtime.sweep_once()
    assert runtime.halt.is_set() and runtime.last_sweep_error
    runtime.pipe.stop.assert_called_once_with()
    runtime.pipe.call.assert_not_called()


def test_wrong_process_cannot_stop_inherited_native():
    app, runtime = owner()
    runtime.owner_pid += 1
    with app.app_context():
        with pytest.raises(ServiceUnavailableError): runtime.sweep_once()
        with pytest.raises(ServiceUnavailableError): runtime.close()
    runtime.pipe.stop.assert_not_called()


def test_uninstalled_or_foreign_extension_is_not_a_runtime():
    app, _ = owner()
    with app.app_context():
        app.extensions.pop(media.EXTENSION)
        with pytest.raises(ServiceUnavailableError): media.runtime()
        app.extensions[media.EXTENSION] = object()
        with pytest.raises(ServiceUnavailableError): media.runtime()


@pytest.mark.parametrize('changes', [
    {'sub': 2}, {'sub': '02'}, {'sub': '3'}, {'clinic_context_id': True},
    {'clinic_context_id': '1'}, {'clinic_context_id': 2}, {'type': 'refresh'},
    {'jti': ''}, {'jti': None}, {'exp': float('nan')}, {'exp': float('inf')},
    {'exp': -float('inf')}, {'exp': True}, {'exp': '9999999999'}, {'exp': 0},
])
def test_malformed_or_foreign_claims_never_reach_revocation_lookup(monkeypatch, changes):
    claims = {'sub':'2','clinic_context_id':1,'type':'access','jti':'synthetic-jti','exp':time.time()+60}
    claims.update(changes)
    revoked = Mock(return_value=False)
    monkeypatch.setattr(media,'is_token_revoked',revoked)
    with pytest.raises(NotFoundError): media.claims_current(claims,1,2)
    revoked.assert_not_called()


def test_current_token_requires_revocation_lookup(monkeypatch):
    claims = {'sub':'2','clinic_context_id':1,'type':'access','jti':'synthetic-jti','exp':time.time()+60}
    revoked = Mock(side_effect=[False,True])
    monkeypatch.setattr(media,'is_token_revoked',revoked)
    media.claims_current(claims,1,2)
    with pytest.raises(NotFoundError): media.claims_current(claims,1,2)
    assert revoked.call_count == 2
