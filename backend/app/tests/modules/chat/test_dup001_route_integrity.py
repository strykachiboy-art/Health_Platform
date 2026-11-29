"""DUP001: real Flask registration and separate staged HTTP contracts."""
import json
import os
from pathlib import Path
from app.tests.modules.chat.test_chat_live_session import ready, start, scheduled
from app.tests.modules.chat.test_chat_management_boundary import ROOT, context, data


def test_runtime_url_map_has_two_unique_contracts(app):
    rows = []
    for rule in app.url_map.iter_rules():
        for method in sorted(rule.methods or ()):
            rows.append({'method': method, 'path': rule.rule,
                         'endpoint': rule.endpoint})
    for path, handler in (('/live-sessions/incoming', 'incoming_chat_calls'),
                          ('/live-sessions/discovery', 'discover_chat_live_sessions')):
        selected = [r for r in rows if r['method'] == 'GET' and r['path'] == ROOT + path]
        assert len(selected) == 1, selected
        assert selected[0]['endpoint'].rsplit('.', 1)[-1] == handler
    output = os.environ.get('CSP_DUP001_RUNTIME_MAP')
    if output:
        Path(output).write_text(json.dumps(sorted(rows, key=lambda r: (r['path'], r['method'], r['endpoint'])), indent=2), encoding='utf-8')


def test_call_inbox_and_discovery_are_distinct(client, ready):
    call = start(client, ready)
    headers = ready[2][1]
    incoming = client.get(ROOT + '/live-sessions/incoming', headers=headers)
    assert incoming.status_code == 200
    assert 'no-store' in incoming.headers['Cache-Control']
    assert data(incoming)['items'] == [{'id': call['id'], 'version': call['version'], 'ring_deadline': call['ring_deadline']}]
    assert client.get(ROOT + '/live-sessions/incoming?limit=1', headers=headers).status_code == 422
    response = client.get(ROOT + '/live-sessions/discovery?limit=1', headers=headers)
    assert response.status_code == 200
    page = data(response)
    assert page['next_before_id'] is None
    assert len(page['items']) == 1
    assert page['items'][0]['id'] == call['id']
    assert page['items'][0]['my_status'] == 'invited'
    assert page['items'][0]['clinic_id'] > 0
    for suffix in ('incoming', 'discovery'):
        assert data(client.get(ROOT + '/live-sessions/' + suffix, headers=ready[2][2]))['items'] == []


def test_meeting_discovery_does_not_ring(client, ready):
    meeting = start(client, ready, kind='meeting', scheduled_time=scheduled(ready[3][0]+120))
    headers = ready[2][1]
    assert data(client.get(ROOT + '/live-sessions/incoming', headers=headers))['items'] == []
    assert data(client.get(ROOT + '/live-sessions/discovery', headers=headers))['items'][0]['id'] == meeting['id']


def test_both_contracts_remain_staged(app, client, ready):
    app.config['CHAT_LIVE_STAGED_ENABLED'] = False
    for suffix in ('incoming', 'discovery'):
        assert client.get(ROOT + '/live-sessions/' + suffix, headers=ready[2][1]).status_code == 404
