"""Runner-owned PostgreSQL only. Reuse actual independent-connection harness."""
import importlib.util
from pathlib import Path
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.core.enums.chat_enums import ConversationType, ParticipantStatus
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError
from app.modules.chat.models.live_session_model import LiveSession, LiveSessionParticipant
from app.modules.chat.services import live_session_service as svc
from app.tests.modules.chat.test_chat_management_postgres import app, race
from app.tests.modules.chat.test_chat_management_boundary import grant


@pytest.fixture
def pair(app,clinic,db,make_staff,make_clinic_settings,make_conversation,make_conversation_participant):
    app.config['CHAT_LIVE_STAGED_ENABLED']=True
    a,b=(make_staff(clinic,role=r) for r in (Role.DOCTOR,Role.NURSE))
    for staff in (a,b):grant(db,clinic,staff.user)
    make_clinic_settings(clinic=clinic,feature_flags={'chat_enabled':True})
    c=make_conversation(clinic,a.user,conversation_type=ConversationType.GROUP,title='Synthetic')
    for staff in (a,b):make_conversation_participant(clinic,c,staff.user,status=ParticipantStatus.ACCEPTED)
    ids=clinic.id,c.id,a.user_id,b.user_id
    db.session.commit();return ids


def create(pair,key='synthetic_request_001'):
    cid,conv,a,b=pair
    return svc.create_session(cid,conv,a,kind='call',media_kind='audio',invitee_ids=[b],request_key=key)


def test_parallel_create_distinct_keys_one_active(app,db,pair):
    results=race(app,lambda i:create(pair,'synthetic_request_00'+str(i))['id'])
    assert sum(r.error is None for r in results)==1 and sum(isinstance(r.error,ConflictError) for r in results)==1,repr(results)
    db.session.expire_all();assert db.session.query(LiveSession).count()==1


def test_parallel_create_same_key_is_idempotent(app,db,pair):
    results=race(app,lambda i:create(pair)['id'])
    assert all(r.error is None for r in results),repr(results)
    assert results[0].value==results[1].value
    db.session.expire_all();assert db.session.query(LiveSession).count()==1


def test_parallel_decisions_one_wins(app,db,pair):
    s=create(pair);cid,_,_,b=pair
    results=race(app,lambda i:svc.change_session(cid,b,s['id'],action=['accept','decline'][i],expected_version=1))
    assert all(r.error is None for r in results),repr(results)
    assert sum(r.value['applied'] for r in results)==1
    db.session.expire_all();assert db.session.get(LiveSession,s['id']).version==2
    assert db.session.query(LiveSessionParticipant).filter_by(session_id=s['id'],user_id=b).one().status in ('accepted','declined')


def test_revision_ddl_roundtrip_and_retained_data_guard(app,db,pair):
    # Historical baseline is model-created by the disposable PG fixture; this
    # exercises this exact revision's DDL, not a full historical Alembic upgrade.
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'c8261128c001_chat_live_sessions.py'
    spec=importlib.util.spec_from_file_location('live_c2a_revision',path)
    rev=importlib.util.module_from_spec(spec);spec.loader.exec_module(rev)
    assert rev.down_revision=='bb01a6c2b149'
    # create_all includes the successor revision; reconstruct the historical schema.
    child_path=path.with_name('c8261128c002_case_meeting_collaboration.py')
    child_spec=importlib.util.spec_from_file_location('live_c2b_revision',child_path)
    child=importlib.util.module_from_spec(child_spec);child_spec.loader.exec_module(child)
    assert child.down_revision==rev.revision
    # create_all also includes the staged ambulance successor, whose verbal
    # documentation references chat_live_sessions. Remove only empty synthetic
    # successor tables, before the historical parent roundtrip.
    amb_path=path.with_name('a8261129a001_ambulance_call_rooms.py')
    amb_spec=importlib.util.spec_from_file_location('amb_call_successor',amb_path)
    amb=importlib.util.module_from_spec(amb_spec);amb_spec.loader.exec_module(amb)
    db.session.commit()
    with db.engine.begin() as conn:
        context=MigrationContext.configure(conn)
        with Operations.context(context):
            amb.downgrade()  # guarded, empty successor tables only
            assert not sa.inspect(conn).has_table('ambulance_verbal_orders')
            child.downgrade()  # guarded, empty successor tables only
            assert not sa.inspect(conn).has_table('chat_live_case_grants')
            assert not sa.inspect(conn).has_table('chat_live_meeting_entries')
            rev.downgrade()
            assert not sa.inspect(conn).has_table('chat_live_sessions')
            rev.upgrade()
            inspector=sa.inspect(conn)
            for model in (LiveSession,LiveSessionParticipant):
                assert {c['name'] for c in inspector.get_columns(model.__tablename__)}==set(model.__table__.columns.keys())
                assert {i['name'] for i in inspector.get_indexes(model.__tablename__) if not i.get('duplicates_constraint')}=={i.name for i in model.__table__.indexes}
            rev.downgrade();rev.upgrade()
            child.upgrade()
            amb.upgrade()
            assert sa.inspect(conn).has_table('ambulance_call_rooms')
            assert any(fk['referred_table']=='chat_live_sessions' for fk in
                       sa.inspect(conn).get_foreign_keys('ambulance_verbal_orders'))
            for table in ('chat_live_case_grants','chat_live_meeting_entries'):
                assert sa.inspect(conn).has_table(table)
                assert any(fk['referred_table']=='chat_live_sessions' for fk in sa.inspect(conn).get_foreign_keys(table))
    s=create(pair);assert s['status']=='ringing'
    db.session.commit()
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            with pytest.raises(RuntimeError,match='destructive downgrade denied'):
                rev.downgrade()
        assert sa.inspect(conn).has_table('chat_live_sessions')
