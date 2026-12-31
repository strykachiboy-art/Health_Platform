"""Synthetic canonical outpatient request and conservative legacy isolation contracts."""
from pathlib import Path
import importlib.util
import pytest
import sqlalchemy as sa
from sqlalchemy.exc import IntegrityError
from alembic.migration import MigrationContext
from alembic.operations import Operations
from alembic.script import ScriptDirectory
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.consultation_enums import ConsultationStatus
from app.core.exceptions import NotFoundError
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.clinical_orders.models.imaging_order_model import ImagingOrder
from app.modules.clinical_orders.services import imaging_order_service as imaging
from app.modules.clinical_orders.services import unified_order_service as unified
from app.modules.radiology.models.ris_model import RadiologyExam
from app.modules.radiology.services import role_gap_radiology_outpatient as o, ris_service as ris
from app.tests.modules.radiology.test_rad01_planning import world, data
from app.tests.modules.radiology.test_rad1_ris_foundation import setup_ris
from app.tests.modules.chat.test_chat_management_boundary import grant, headers

BASE = '/api/v1/radiology/planning/consultations'
BODY = {'study_name':'Synthetic chest request', 'modality':'xray', 'body_site':'chest', 'indication':'Synthetic test only'}

@pytest.fixture
def outpatient(world, app, make_patient, monkeypatch):
    w=world; p=make_patient(w['clinic']); c=Consultation(clinic_id=w['clinic'].id, patient_id=p.id, staff_id=w['doctor'].id, status=ConsultationStatus.IN_PROGRESS)
    db.session.add(c); db.session.commit(); w['outpatient']=p; w['consultation']=c
    monkeypatch.setitem(app.config,o.FLAG,True)
    return w

def url(w,cid=None):return f'{BASE}/{w["consultation"].id if cid is None else cid}/outpatient-orders'
def create(client,w,body=None,auth=None,cid=None):return client.post(url(w,cid),json=BODY if body is None else body,headers=w['headers'] if auth is None else auth)
def read(client,w,auth=None,cid=None):return client.get(url(w,cid),headers=w['headers'] if auth is None else auth)
def cancel(client,w,row,version=1):return client.post(url(w)+f'/{row["id"]}/cancel',json={'expected_version':version,'reason':'Synthetic cancellation'},headers=w['headers'])
def count():return db.session.query(ImagingOrder).filter(ImagingOrder.admission_id.is_(None)).count()

def test_outpatient_request_uses_canonical_order_and_readback(client,outpatient):
    w=outpatient; r=data(create(client,w),201); order=db.session.get(ImagingOrder,r['id'])
    assert order.admission_id is None and order.consultation_id==w['consultation'].id and order.patient_id==w['outpatient'].id
    assert r['synthetic_only'] and not r['diagnostic_report_signed'] and not r['released_to_chart'] and not r['ris_established']
    assert data(read(client,w))['items']==[r] and count()==1
    assert db.session.query(RadiologyExam).count()==1  # prior inpatient exam only

def test_outpatient_duplicate_and_versioned_cancel(client,outpatient):
    w=outpatient;r=data(create(client,w),201)
    assert create(client,w).status_code==409 and count()==1
    assert cancel(client,w,r,2).status_code==409
    gone=data(cancel(client,w,r));assert gone['status']=='cancelled' and gone['version']==2
    assert cancel(client,w,r).status_code==409
    assert data(read(client,w))['items']==[gone]

def test_outpatient_flag_and_non_testing(client,outpatient,app,monkeypatch):
    w=outpatient;monkeypatch.setitem(app.config,o.FLAG,False)
    assert create(client,w).status_code==404 and read(client,w).status_code==404
    monkeypatch.setitem(app.config,o.FLAG,True);monkeypatch.setitem(app.config,'TESTING',False)
    with pytest.raises(NotFoundError):o.create(w['clinic'].id,w['doctor'].id,w['consultation'].id,**BODY,priority='routine')
    assert count()==0

def test_outpatient_strict_body_and_replay_header(client,outpatient):
    w=outpatient
    for body in (BODY|{'admission_id':w['admission'].id},BODY|{'patient_id':w['patient'].id},BODY|{'modality':'unknown'},BODY|{'study_name':' '},BODY|{'priority':'unknown'}):
        assert create(client,w,body).status_code==422
    assert create(client,w,auth=w['headers']|{'Idempotency-Key':'synthetic-replay'}).status_code==422 and count()==0

def test_outpatient_role_and_owner_denials(client,outpatient,app,make_staff):
    w=outpatient;other=make_staff(w['clinic'],role=Role.DOCTOR);grant(db,w['clinic'],other.user);db.session.commit();h=headers(app,other.user)
    assert create(client,w,auth=h).status_code==404 and read(client,w,auth=h).status_code==404
    assert create(client,w,auth=w['nurse_headers']).status_code==403 and create(client,w,auth={}).status_code==401 and count()==0

def test_outpatient_cross_clinic_denial(client,outpatient,app,make_staff,make_clinic):
    w=outpatient;c=make_clinic();other=make_staff(c,role=Role.DOCTOR);grant(db,c,other.user);db.session.commit()
    h=headers(app,other.user);assert read(client,w,auth=h).status_code==404 and create(client,w,auth=h).status_code==404 and count()==0

def test_outpatient_inactive_patient_and_closed_encounter(client,outpatient):
    w=outpatient;w['outpatient'].is_active=False;db.session.commit();assert create(client,w).status_code==404
    w['outpatient'].is_active=True;w['consultation'].status=ConsultationStatus.COMPLETED;db.session.commit()
    assert create(client,w).status_code==409 and count()==0

def test_outpatient_active_admission_requires_inpatient_path(client,outpatient):
    w=outpatient;c=Consultation(clinic_id=w['clinic'].id,patient_id=w['patient'].id,staff_id=w['doctor'].id,status=ConsultationStatus.IN_PROGRESS)
    db.session.add(c);db.session.commit();assert create(client,w,cid=c.id).status_code==409 and count()==0

def test_outpatient_legacy_order_and_ris_paths_held(client,outpatient):
    w=outpatient;r=data(create(client,w),201);args={'clinic_id':w['clinic'].id,'actor_staff_id':w['doctor'].id}
    with pytest.raises(NotFoundError):imaging.get_imaging_order(r['id'],clinic_id=w['clinic'].id)
    with pytest.raises(NotFoundError):imaging.complete_imaging_order(r['id'],**args,report_text='must not complete')
    with pytest.raises(NotFoundError):ris.establish_exam(imaging_order_id=r['id'],**args)
    assert db.session.get(ImagingOrder,r['id']).status=='active'
    assert unified.list_unified_clinical_orders(patient_id=w['outpatient'].id,clinic_id=w['clinic'].id,order_type='imaging')==[]
    assert imaging.get_imaging_order(w['order'].id,clinic_id=w['clinic'].id).id==w['order'].id

def test_outpatient_model_rejects_missing_encounter(outpatient):
    w=outpatient;r=ImagingOrder(clinic_id=w['clinic'].id,patient_id=w['outpatient'].id,ordered_by_staff_id=w['doctor'].id,
        study_name='Synthetic invalid',modality='xray',body_site='chest',indication='Synthetic',admission_id=None,consultation_id=None)
    db.session.add(r)
    with pytest.raises(IntegrityError):db.session.flush()
    db.session.rollback();assert count()==0

def test_outpatient_migration_head_and_dialect(app,db):
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'rad01out20261215_outpatient_requests.py'
    spec=importlib.util.spec_from_file_location('rad01out_migration',path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    assert m.down_revision=='rolebiz20261215b3'
    graph=ScriptDirectory(str(path.parent.parent))
    assert len(graph.get_heads())==1
    assert 'rad01int20261215' in {revision.revision for revision in graph.walk_revisions()}
    assert ImagingOrder.__table__.c.admission_id.nullable is True
    assert 'ck_imaging_orders_encounter_required' in {c.name for c in ImagingOrder.__table__.constraints}
    with pytest.raises(RuntimeError):m.downgrade()
    # Only disposable PG temporary tables; preserve row + referencing FK.
    db.session.rollback()
    with db.engine.begin() as conn:
        if conn.dialect.name=='sqlite':
            with Operations.context(MigrationContext.configure(conn)), pytest.raises(RuntimeError,match='PostgreSQL'):
                m.upgrade()
        else:
            conn.exec_driver_sql('CREATE TEMP TABLE imaging_orders (id integer PRIMARY KEY, admission_id integer NOT NULL, consultation_id integer) ON COMMIT DROP')
            conn.exec_driver_sql('CREATE TEMP TABLE rad01_reference (id integer PRIMARY KEY, imaging_order_id integer REFERENCES imaging_orders(id)) ON COMMIT DROP')
            conn.exec_driver_sql('INSERT INTO imaging_orders VALUES (1, 7, NULL)');conn.exec_driver_sql('INSERT INTO rad01_reference VALUES (1, 1)')
            with Operations.context(MigrationContext.configure(conn)):m.upgrade()
            assert conn.exec_driver_sql('SELECT admission_id FROM imaging_orders WHERE id=1').scalar_one()==7
            assert conn.exec_driver_sql('SELECT imaging_order_id FROM rad01_reference').scalar_one()==1
            conn.exec_driver_sql('INSERT INTO imaging_orders VALUES (2, NULL, 9)')
            with pytest.raises(IntegrityError):
                with conn.begin_nested():conn.exec_driver_sql('INSERT INTO imaging_orders VALUES (3, NULL, NULL)')

def test_outpatient_cancellation_remains_available_after_consultation_closes(client,outpatient):
    w=outpatient;r=data(create(client,w),201)
    w['consultation'].status=ConsultationStatus.COMPLETED;db.session.commit()
    assert create(client,w).status_code==409
    assert data(cancel(client,w,r))['status']=='cancelled'


def test_outpatient_failed_audit_rolls_back(outpatient,monkeypatch):
    w=outpatient
    def fail(**kwargs):raise RuntimeError('Synthetic audit failure')
    monkeypatch.setattr(imaging,'_audit',fail)
    with pytest.raises(RuntimeError,match='Synthetic audit failure'):
        o.create(w['clinic'].id,w['doctor'].id,w['consultation'].id,**BODY,priority='routine')
    assert count()==0
