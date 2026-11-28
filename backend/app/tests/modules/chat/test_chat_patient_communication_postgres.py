"""PostgreSQL race and additive revision proof, runner-owned disposable DB."""
import importlib.util
from pathlib import Path
import pytest
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.modules.chat.models.patient_consultation_session_model import PatientCommunicationSession as Session,PatientCommunicationClinician as Clinician
from app.tests.modules.chat.test_chat_management_postgres import app,race
from app.tests.modules.chat.test_chat_patient_communication import patient_ready,create,act
from app.tests.modules.chat.test_chat_management_boundary import context


def test_parallel_creation_deduplicated(app,db,patient_ready):
    results=race(app,lambda i:create(patient_ready,group=True))
    assert all(r.error is None for r in results),repr(results)
    assert len({r.value['id'] for r in results})==1
    db.session.expire_all();assert db.session.query(Session).count()==1 and db.session.query(Clinician).count()==1


def test_parallel_patient_decisions_one_version_wins(app,db,patient_ready):
    s=create(patient_ready)
    results=race(app,lambda i:act(patient_ready,s,['consent','decline'][i],'patient',**({'consent_version':1} if i==0 else {})))
    assert all(r.error is None for r in results),repr(results)
    assert sum(r.value['applied'] for r in results)==1
    db.session.expire_all();assert db.session.get(Session,s['id']).status in ('consented','declined')


def test_revision_roundtrip_and_evidence_guard(app,db,patient_ready):
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'c8261128c003_patient_communication.py'
    spec=importlib.util.spec_from_file_location('patient_communication_revision',path);rev=importlib.util.module_from_spec(spec);spec.loader.exec_module(rev)
    assert rev.down_revision=='c8261128c002'
    db.session.commit()
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            rev.downgrade();assert not sa.inspect(conn).has_table('chat_patient_sessions')
            rev.upgrade();ins=sa.inspect(conn)
            for model in (Session,Clinician):
                assert {c['name'] for c in ins.get_columns(model.__tablename__)}==set(model.__table__.columns.keys())
                assert {i['name'] for i in ins.get_indexes(model.__tablename__) if not i.get('duplicates_constraint')}=={i.name for i in model.__table__.indexes}
                assert {c['name'] for c in ins.get_check_constraints(model.__tablename__)}=={c.name for c in model.__table__.constraints if isinstance(c,sa.CheckConstraint)}
            rev.downgrade();rev.upgrade()
    create(patient_ready,group=True)
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            with pytest.raises(RuntimeError,match='destructive downgrade denied'):rev.downgrade()
        assert sa.inspect(conn).has_table('chat_patient_sessions')
