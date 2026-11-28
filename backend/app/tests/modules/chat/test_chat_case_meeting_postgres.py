"""Real PostgreSQL concurrency and additive revision round-trip."""
import importlib.util
from pathlib import Path
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.modules.chat.models.case_meeting_model import CaseMeetingGrant, MeetingEntry
from app.modules.chat.models.live_session_model import LiveSessionParticipant
from app.modules.chat.services import live_session_service as live, case_meeting_service as svc
from app.tests.modules.chat.test_chat_management_postgres import app,race
from app.tests.modules.chat.test_chat_case_meeting import case_setup,meeting,invite,add


def test_parallel_specialist_invite_one_version_wins(app,db,case_setup):
    s=meeting(case_setup)
    results=race(app,lambda i:invite(case_setup,s))
    assert all(r.error is None for r in results),repr(results)
    assert sum(r.value['applied'] for r in results)==1
    db.session.expire_all();assert db.session.query(CaseMeetingGrant).count()==1
    assert db.session.query(LiveSessionParticipant).filter_by(session_id=s['id']).count()==3


def test_parallel_specialist_decisions_one_version_wins(app,db,case_setup):
    i,t=case_setup;s=meeting(case_setup);v=invite(case_setup,s)['session']
    results=race(app,lambda n:live.change_session(i['clinic'],i['specialist'],s['id'],action=['accept','decline'][n],expected_version=v['version']))
    # Declining removes meeting-only authority; the losing accept may see
    # either a version conflict or an already denied meeting scope.
    from app.core.exceptions import NotFoundError
    assert sum(r.error is None and r.value['applied'] for r in results)==1
    assert all((r.error is None) or isinstance(r.error,NotFoundError) for r in results),repr(results)
    db.session.expire_all();assert db.session.query(LiveSessionParticipant).filter_by(session_id=s['id'],user_id=i['specialist']).one().status in ('accepted','declined')


def test_revision_roundtrip_and_guard(app,db,case_setup):
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'c8261128c002_case_meeting_collaboration.py'
    spec=importlib.util.spec_from_file_location('c2b2_revision',path);rev=importlib.util.module_from_spec(spec);spec.loader.exec_module(rev)
    assert rev.down_revision=='c8261128c001'
    db.session.commit()
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            rev.downgrade();assert not sa.inspect(conn).has_table('chat_live_case_grants')
            rev.upgrade();ins=sa.inspect(conn)
            for model in (CaseMeetingGrant,MeetingEntry):
                assert {c['name'] for c in ins.get_columns(model.__tablename__)}==set(model.__table__.columns.keys())
                assert {i['name'] for i in ins.get_indexes(model.__tablename__) if not i.get('duplicates_constraint')}=={i.name for i in model.__table__.indexes}
            rev.downgrade();rev.upgrade()
    s=meeting(case_setup);invite(case_setup,s)
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            with pytest.raises(RuntimeError,match='destructive downgrade denied'):rev.downgrade()
        assert sa.inspect(conn).has_table('chat_live_case_grants')
