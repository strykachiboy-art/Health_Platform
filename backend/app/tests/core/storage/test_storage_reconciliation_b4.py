"""Synthetic relational and file fixtures. Never traverse real storage."""
from hashlib import sha256
from pathlib import Path
from uuid import UUID
import importlib.util
import pytest
import sqlalchemy as sa
from sqlalchemy.orm import Session
from cryptography.fernet import Fernet
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.core.storage import storage_reconciliation as svc
from app.core.storage.quota_ledger import Ledger, register_tables

ORG=UUID('a0000000-0000-4000-8000-000000000001')
OTHER=UUID('a0000000-0000-4000-8000-000000000002')
KEY='a'*64
REF='b'*64
PAYLOAD=b'synthetic attachment'


def schema():
    md=sa.MetaData()
    I,S,B,U=sa.Integer,sa.String,sa.LargeBinary,sa.Uuid
    def table(name, cols):
        return sa.Table(name,md,sa.Column('id',I,primary_key=True),*[sa.Column(k,t) for k,t in cols])
    sa.Table('hospital_organizations',md,sa.Column('id',U,primary_key=True))
    table('clinics',[('organization_id',U)])
    table('chat_conversations',[('clinic_id',I)])
    table('chat_messages',[('clinic_id',I),('conversation_id',I)])
    table('chat_message_attachments',[('clinic_id',I),('message_id',I),('storage_key',S),('file_size_bytes',sa.BigInteger),('checksum',S)])
    table('generated_reports',[('clinic_id',I),('file_url',S),('report_type',S),('report_format',S)])
    table('clinic_branding',[('clinic_id',I),('organization_id',U),('logo_png',B),('logo_sha256',S)])
    table('organization_branding',[('organization_id',U),('logo_png',B),('logo_sha256',S)])
    table('users',[('clinic_id',I),('profile_image_storage_key',S)])
    table('lab_orders',[('clinic_id',I)])
    table('lab_order_items',[('order_id',I),('result_file_url',S)])
    table('imaging_orders',[('clinic_id',I)])
    table('radiology_exams',[('imaging_order_id',I)])
    table('radiology_study_associations',[('exam_id',I)])
    register_tables(md);svc.register_observations(md)
    return md


def insert(s,md,name,**values):
    s.execute(md.tables[name].insert().values(**values))


def seed(s,md):
    for org in (ORG,OTHER):insert(s,md,'hospital_organizations',id=org)
    for cid,org in ((1,ORG),(2,ORG),(3,OTHER)):
        insert(s,md,'clinics',id=cid,organization_id=org)
        insert(s,md,'chat_conversations',id=cid,clinic_id=cid)
        insert(s,md,'chat_messages',id=cid,clinic_id=cid,conversation_id=cid)
    s.commit()


@pytest.fixture
def world_db(tmp_path):
    e=sa.create_engine('sqlite:///:memory:');md=schema();md.create_all(e)
    try:
        with Session(e) as s:
            seed(s,md);chat=tmp_path/'chat';reports=tmp_path/'reports';chat.mkdir();reports.mkdir()
            yield s,md,chat,reports,Fernet(Fernet.generate_key())
    finally:e.dispose()


def attachment(w, *, cid=1, ident=1, key=KEY, receipt=True, category='chat_attachment'):
    s,md,chat,reports,cipher=w
    path=chat/str(cid)/(key+'.bin');path.parent.mkdir(exist_ok=True);path.write_bytes(cipher.encrypt(PAYLOAD))
    insert(s,md,'chat_message_attachments',id=ident,clinic_id=cid,message_id=cid,storage_key=f'{cid}/{key}.bin',file_size_bytes=len(PAYLOAD),checksum=sha256(PAYLOAD).hexdigest())
    if receipt:
        l=Ledger(s,md);l.open_empty(cid,100,REF);l.charge(cid,key,category,len(PAYLOAD))
    s.commit();return path


def observed(w,cid=1):
    s,md,chat,reports,cipher=w
    return svc.observe(s,md,cid,chat_root=chat,cipher=cipher,report_root=reports)


def test_verified_and_unclassified(world_db):
    w=world_db;attachment(w,category='approved_capture');attachment(w,cid=2,ident=2,receipt=False)
    one=observed(w);two=observed(w,2)
    assert one['categories']['approved_capture']['measured_bytes']==len(PAYLOAD)
    assert one['pilot_quota']['accounted_bytes']==len(PAYLOAD) and one['pilot_quota']['receipt_mismatches']==0
    assert two['categories']['unclassified_private_media']['measured_bytes']==len(PAYLOAD)
    assert two['pilot_quota']['status']=='not_allocated'
    assert one['known_measured_bytes']==len(PAYLOAD) and one['full_clinic_usage_verified'] is False
    assert KEY not in str(one) and str(w[2]) not in str(one)


@pytest.mark.parametrize('damage',['missing','corrupt','duplicate','foreign_message','wrong_key','hardlink','oversize','counter_drift'])
def test_private_review_never_releases(world_db,damage):
    w=world_db;s,md,chat,_,_=w;p=attachment(w);a=md.tables['chat_message_attachments']
    if damage=='missing':p.unlink()
    elif damage=='corrupt':p.write_bytes(b'corrupt')
    elif damage=='duplicate':
        vals=dict(s.execute(sa.select(a)).mappings().one());vals['id']=2;s.execute(a.insert().values(**vals))
    elif damage=='foreign_message':s.execute(a.update().values(message_id=3))
    elif damage=='wrong_key':s.execute(a.update().values(storage_key='3/'+KEY+'.bin'))
    elif damage=='hardlink':
        import os
        os.link(p,p.with_name('other.bin'))
    elif damage=='oversize':s.execute(a.update().values(file_size_bytes=svc.MAX_ATTACHMENT_BYTES+1))
    elif damage=='counter_drift':s.execute(md.tables['clinic_storage_allocations'].update().values(used_bytes=99))
    s.commit();r=observed(w);q=r['pilot_quota'];review=r['categories']['private_media_review']
    if damage=='counter_drift':assert q['status']=='counter_mismatch' and q['remaining_bytes'] is None
    else:assert r['known_measured_bytes']==0 and review['unresolved_references']>=1 and q['receipt_mismatches']==1
    e=md.tables['clinic_storage_entries'];assert s.execute(sa.select(e.c.released_at)).scalar_one() is None
    assert q['accounted_bytes']==(99 if damage=='counter_drift' else len(PAYLOAD))


def test_reports_confined_and_duplicate(world_db):
    w=world_db;s,md,chat,reports,cipher=w
    good=reports/('clinic_1_usage_'+'a'*32+'.pdf');good.write_bytes(b'12345')
    duplicate=reports/('clinic_1_usage_'+'b'*32+'.pdf');duplicate.write_bytes(b'123')
    foreign=reports/('clinic_3_usage_'+'c'*32+'.pdf');foreign.write_bytes(b'secret')
    missing=reports/('clinic_1_usage_'+'d'*32+'.pdf')
    orphan=reports/('clinic_1_usage_'+'e'*32+'.pdf');orphan.write_bytes(b'preserve')
    (reports/(good.name+'.tmp')).write_bytes(b'temporary')
    for i,path in enumerate((good,duplicate,duplicate,foreign,missing),1):
        insert(s,md,'generated_reports',id=i,clinic_id=1,file_url=str(path),report_type='usage',report_format='pdf')
    s.commit();b=observed(w)['categories']['generated_reports']
    assert b['measured_bytes']==5 and b['unresolved_references']==4 and b['missing_files']==1 and b['unmatched_files']==1
    assert orphan.exists() and foreign.exists()


def test_branding_and_reference_only(world_db):
    w=world_db;s,md,*_=w;blob=b'synthetic logo';digest=sha256(blob).hexdigest()
    insert(s,md,'clinic_branding',clinic_id=1,organization_id=ORG,logo_png=blob,logo_sha256=digest)
    insert(s,md,'organization_branding',organization_id=ORG,logo_png=blob,logo_sha256=digest)
    insert(s,md,'users',clinic_id=1,profile_image_storage_key='private_avatars/synthetic')
    insert(s,md,'lab_orders',id=1,clinic_id=1);insert(s,md,'lab_order_items',order_id=1,result_file_url='https://example.invalid/file')
    insert(s,md,'imaging_orders',id=1,clinic_id=1);insert(s,md,'radiology_exams',id=1,imaging_order_id=1);insert(s,md,'radiology_study_associations',exam_id=1)
    s.commit();r=observed(w);b=r['categories']
    assert r['known_measured_bytes']==len(blob)
    assert b['organization_branding']['measured_bytes'] is None and b['organization_branding']['organization_shared_bytes']==len(blob)
    assert observed(w,2)['known_measured_bytes']==0 and observed(w,3)['categories']['organization_branding']['organization_shared_bytes']==0
    for k in ('profile_images','laboratory_documents','radiology_pacs'):
        assert b[k]['measured_bytes'] is None and b[k]['unresolved_references']==1
    for k in ('backups','temporary_files','other_clinical_documents'):assert b[k]['measured_bytes'] is None


def test_unknown_roots_and_orphan(world_db):
    w=world_db;s,md,chat,reports,cipher=w;attachment(w)
    (chat/'1'/('f'*64+'.bin')).write_bytes(b'orphan')
    assert observed(w)['categories']['private_media_review']['unmatched_files']==1
    r=svc.observe(s,md,1)
    assert r['categories']['chat_attachment']['measured_bytes'] is None and r['categories']['generated_reports']['measured_bytes'] is None
    assert r['pilot_quota']['receipt_mismatches'] is None


def test_scan_bound(world_db,monkeypatch):
    w=world_db;attachment(w);monkeypatch.setattr(svc,'MAX_MEDIA_BYTES',1)
    r=observed(w);assert r['categories']['private_media_review']['scan_limited'] and r['pilot_quota']['receipt_mismatches'] is None


def test_quota_thresholds(world_db):
    s,md,*_=world_db;l=Ledger(s,md);l.open_empty(1,100,REF);l.charge(1,KEY,'chat_attachment',90);s.commit()
    assert observed(world_db)['pilot_quota']['warning_percent']==90
    l.set_limit(1,80,'c'*64,1);s.commit();q=observed(world_db)['pilot_quota'];assert q['warning_percent']==100 and q['overage_bytes']==10


def test_history_scope_rollback_and_limit(world_db):
    s,md,*_=world_db
    assert svc.history(s,md,1)['status']=='not_measured'
    with pytest.raises(ValueError):svc.record(s,md,1)
    svc.record(s,md,1,quiescent=True);s.rollback();assert not svc.history(s,md,1)['observations']
    for _ in range(32):svc.record(s,md,1,quiescent=True)
    s.commit();assert len(svc.history(s,md,1)['observations'])==30 and not svc.history(s,md,2)['observations']
    s.execute(md.tables['clinics'].update().where(md.tables['clinics'].c.id==1).values(organization_id=OTHER));s.commit()
    assert not svc.history(s,md,1)['observations']


def migration(engine):
    md=sa.MetaData();sa.Table('hospital_organizations',md,sa.Column('id',sa.Uuid,primary_key=True));sa.Table('clinics',md,sa.Column('id',sa.Integer,primary_key=True));register_tables(md)
    path=Path(__file__).resolve().parents[4]/'migrations/versions/storage20261209_b4.py'
    spec=importlib.util.spec_from_file_location('b4_migration',path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);assert m.down_revision=='storage20261209b3'
    md.create_all(engine)
    try:
        with Session(engine) as s:
            insert(s,md,'hospital_organizations',id=ORG);insert(s,md,'clinics',id=1);l=Ledger(s,md);l.open_empty(1,100,REF);l.charge(1,KEY,'chat_attachment',20);s.commit()
        with engine.begin() as c:
            with Operations.context(MigrationContext.configure(c)):m.upgrade()
            assert [x['name'] for x in sa.inspect(c).get_columns(svc.TABLE)]==list(svc.register_observations(md).c.keys())
            assert c.execute(sa.select(sa.func.count()).select_from(md.tables[svc.TABLE])).scalar_one()==0
            assert c.execute(sa.select(md.tables['clinic_storage_allocations'].c.used_bytes)).scalar_one()==20
            with pytest.raises(RuntimeError):m.downgrade()
    finally:md.drop_all(engine)


def test_sqlite_migration():
    engine=sa.create_engine('sqlite:///:memory:')
    try:migration(engine)
    finally:engine.dispose()
