"""Actual application metadata, audit and JWT boundary on owned disposable stores."""
import os
import sys
from pathlib import Path
from uuid import UUID
from datetime import datetime, timezone, timedelta
import importlib.util

import sqlalchemy as sa
from flask import Flask, jsonify
from flask_jwt_extended import create_access_token
from app import extensions
from app.extensions import db, migrate, jwt
from app import models_registry  # noqa: F401
from app.core.exceptions import ValidationError
from app.core.utils.decorators import login_required
from app.core.error_handlers import register_error_handlers
from app.core.api import register_api_blueprint
from app.core.enums.role_enums import Role
from app.modules.access_control.routes.access_control_routes import access_control_bp
from app.modules.asset_control.routes.asset_route import asset_bp
from app.modules.access_control.support_profile_foundation import record_test_review
from app.modules.access_control import support_profile_policy as policy
from alembic.script import ScriptDirectory
from alembic.config import Config
from alembic.migration import MigrationContext
from alembic.operations import Operations
from flask_migrate import upgrade, downgrade
import redis

ROOT = Path(os.environ['B2_CANDIDATE']).resolve()
MIGRATIONS = ROOT / 'backend' / 'migrations'
PARENT = 'rbacprof20261208b1'
HEAD = 'rbacprof20261208b2'
mode = sys.argv[1]
uri = os.environ['B2_OWNED_DATABASE']
url = sa.engine.make_url(uri)
if mode == 'sqlite':
    assert uri == 'sqlite:///:memory:'
elif mode == 'postgres':
    assert url.drivername == 'postgresql+psycopg' and url.host == '127.0.0.1' and url.port and url.database.startswith('b2_') and url.username == 'b2_runner'
else:
    raise RuntimeError('Invalid test mode')
app = Flask('b2_rehearsal')
app.config.update(TESTING=True, RBAC_PROFILE_B1_REHEARSAL=True, RBAC_PROFILE_B2_REHEARSAL=True,
                  RBAC_SUPPORT_PROFILE_ENABLED=False, SQLALCHEMY_DATABASE_URI=uri,
                  SQLALCHEMY_TRACK_MODIFICATIONS=False, JWT_SECRET_KEY='b2-synthetic-only-jwt-signing-key-2026-0123456789',
                  AUTH_SUPER_ADMIN_LOGIN_MFA_POLICY='disabled')
db.init_app(app); migrate.init_app(app, db); jwt.init_app(app)
redis_uri = os.environ['B2_OWNED_REDIS']
from urllib.parse import urlparse
rp = urlparse(redis_uri)
assert rp.scheme == 'redis' and rp.hostname == '127.0.0.1' and rp.port and rp.password and rp.path == '/0'
extensions.redis_client = redis.StrictRedis.from_url(redis_uri, decode_responses=True, socket_connect_timeout=3, socket_timeout=3)
assert extensions.redis_client.ping() is True
register_error_handlers(app)
register_api_blueprint(app, access_control_bp)
register_api_blueprint(app, asset_bp)

@app.get('/__b2_session_probe')
@login_required
def session_probe():
    return jsonify({'success':True})


def verify(condition, description):
    if not condition:
        raise AssertionError(description)
    print('B2_CHECK=PASS:' + description, flush=True)


ORG1 = UUID('a1000000-0000-4000-8000-000000000001')
ORG2 = UUID('b2000000-0000-4000-8000-000000000002')


def seed():
    t = db.metadata.tables
    def put(table_name, **values):
        db.session.execute(t[table_name].insert().values(**values))
    for oid in (ORG1, ORG2):
        put('hospital_organizations', id=oid, name='Synthetic organization')
    for cid, oid in ((1,ORG1),(2,ORG2)):
        put('clinics', id=cid, organization_id=oid, name=f'Synthetic clinic {cid}')
    for did, cid in ((1,1),(2,2),(3,1)):
        put('departments', id=did, clinic_id=cid, code=f'D{did}', name=f'Synthetic department {did}')
    # 1 admin, 2 support, 3 doctor same department; 4/5 other tenant;
    # 6 doctor different department within clinic; 7 unclassified support.
    for uid, role, cid, oid, did in ((1,'admin',1,ORG1,None),(2,'other',1,ORG1,1),(3,'doctor',1,ORG1,1),
                                    (4,'admin',2,ORG2,None),(5,'other',2,ORG2,2),(6,'doctor',1,ORG1,3),
                                    (7,'other',1,ORG1,1)):
        put('users', id=uid, email=f'synthetic-{uid}@example.invalid', role=role.upper(), clinic_id=cid, is_active=True)
        put('tenant_memberships', organization_id=oid, user_id=uid, is_active=True, status='active', role='member')
        put('clinic_memberships', clinic_id=cid, organization_id=oid, user_id=uid, role=role, is_active=True)
        if did is not None:
            put('staff', id=uid+100, clinic_id=cid, user_id=uid, first_name='Synthetic', last_name=str(uid),
                phone='SYNTHETIC_PRIVATE_PHONE', email=f'private-{uid}@example.invalid')
            put('staff_departments', clinic_id=cid, staff_id=uid+100, department_id=did, status='ACTIVE', is_primary=True)
    for rid,cid,assignee in ((11,1,103),(12,1,106),(13,2,105),(14,1,None),(15,1,None)):
        put('assets', id=rid, clinic_id=cid, asset_tag=f'SYN-ASSET-{rid}', name=f'Synthetic asset {rid}',
            category='FACILITY_EQUIPMENT', assigned_to_id=assignee, is_active=True, notes='SYNTHETIC_PRIVATE_NOTE')
    for rid,cid,cat in ((21,1,'OFFICE_SUPPLY'),(22,1,'MEDICAL_SUPPLY'),(23,2,'OFFICE_SUPPLY'),(24,1,'OFFICE_SUPPLY')):
        put('inventory_items', id=rid, clinic_id=cid, name=f'Synthetic item {rid}', category=cat,
            quantity_on_hand=10, is_active=True)
    for rid,cid in ((31,1),(32,2)):
        put('patients', id=rid, clinic_id=cid, first_name='Synthetic', last_name=str(rid), patient_number=f'SYN-PAT-{rid}')
        put('invoices', id=rid, clinic_id=cid, patient_id=rid, invoice_number=f'SYN-INV-{rid}', currency='NGN',
            total_amount=100, amount_paid=0, status='ISSUED')
    db.session.commit()
    # B1 evidence must survive the additive B2 migration.
    rid = record_test_review(actor_id=1,clinic_id=1,staff_id=102,department_id=1,
                             designation='facilities_biomedical',reason='Synthetic B1 reviewed classification')
    db.session.commit()
    return rid


def snapshot():
    names = ('hospital_organizations','clinics','departments','users','tenant_memberships','clinic_memberships',
             'staff','staff_departments','patients','assets','inventory_items','invoices','support_profile_reviews','audit_logs')
    return {n:db.session.execute(sa.select(db.metadata.tables[n]).order_by(db.metadata.tables[n].c.id)).all() for n in names}


def count(table):
    return db.session.execute(sa.select(sa.func.count()).select_from(db.metadata.tables[table])).scalar_one()


def current_version(uid=2):
    u = db.metadata.tables['users']
    return db.session.execute(sa.select(u.c.token_version).where(u.c.id==uid)).scalar_one()


def grants(*pairs):
    return [{'capability':c,'record_id':r} for c,r in pairs]


def tests(b1_review):
    t = db.metadata.tables
    admin = {'actor_id':1,'clinic_id':1}
    subject = {'actor_id':2,'clinic_id':1}
    def state():
        return (current_version(), count('support_profile_reviews'),count('support_access_policies'),
                count('support_access_policy_items'),count('audit_logs'))
    def classify(designation, **overrides):
        args = dict(staff_id=102,department_id=1,designation=designation,reason='Synthetic classification review',**admin)
        args.update(overrides)
        return policy.classify(**args)
    def set_policy(review_id, items, **overrides):
        args = dict(staff_id=102,review_id=review_id,expected_token_version=current_version(),items=items,
                    reason='Synthetic explicit record delegation',**admin)
        args.update(overrides)
        return policy.replace_policy(**args)
    def read(cap,rid,**overrides):
        return policy.read_record(cap,rid,**(subject|overrides))
    def denied(name, call, mutate=None, expected=(policy.PolicyDenied,ValidationError)):
        before=state(); save=db.session.begin_nested()
        try:
            if mutate is not None: db.session.execute(mutate)
            try: call()
            except expected: pass
            else: raise AssertionError('Unexpected authorization: '+name)
        finally:
            save.rollback(); db.session.expire_all()
        assert state()==before, 'Denial changed authorization evidence: '+name
        verify(True,name)
    def auth_token(uid, role, cid, org, version=None):
        return create_access_token(identity=str(uid),additional_claims={'role':role,'tenant_id':str(org),
            'clinic_context_id':cid,'token_version':current_version(uid) if version is None else version})
    def http(method,path,token=None,body=None):
        db.session.rollback(); db.session.expire_all()
        headers={'Authorization':'Bearer '+token} if token is not None else {}
        response=app.test_client().open(path,method=method,headers=headers,json=body)
        db.session.rollback(); db.session.expire_all()
        return response

    verify(len(Role)==15 and Role.OTHER.value=='other' and not any(r.value=='support_staff' for r in Role),'legacy_role_enum_unchanged')
    verify(policy.workspace(**subject)['grants']==[] and policy.workspace(actor_id=7,clinic_id=1)['grants']==[], 'classification_and_unclassified_default_deny')
    denied('no_implicit_asset_access',lambda:read('assets.review',11))
    denied('unknown_or_clinical_capability',lambda:read('prescriptions.create',11))
    verify(policy.inspect_staff(102,**admin)['review_id']==b1_review,'b1_review_visible_without_grants')
    verify(policy.allowed_capabilities('restricted_support')==frozenset() and policy.allowed_capabilities('records_administration')==frozenset(),'restricted_and_records_no_operational_contract')
    denied('non_admin_delegate',lambda:set_policy(b1_review,grants(('assets.review',11)),actor_id=3))
    denied('self_delegate',lambda:set_policy(b1_review,grants(('assets.review',11)),actor_id=2))
    denied('cross_clinic_delegate',lambda:set_policy(b1_review,grants(('assets.review',11)),actor_id=4))
    denied('cross_clinic_subject',lambda:set_policy(b1_review,grants(('assets.review',11)),staff_id=105))
    denied('clinical_subject',lambda:classify('facilities_biomedical',staff_id=103))
    denied('foreign_department_review',lambda:classify('facilities_biomedical',department_id=3))
    denied('invalid_designation',lambda:classify('admin'))
    denied('empty_reason',lambda:set_policy(b1_review,grants(('assets.review',11)),reason=' '))
    denied('invalid_capability',lambda:set_policy(b1_review,grants(('admin.all',11))))
    denied('held_maintenance_mutation',lambda:set_policy(b1_review,grants(('maintenance.request',11))))
    denied('profile_mismatch',lambda:set_policy(b1_review,grants(('invoice.review',31))))
    denied('duplicate_grants',lambda:set_policy(b1_review,grants(('assets.review',11),('assets.review',11))))
    denied('invalid_boolean_id',lambda:set_policy(b1_review,grants(('assets.review',True))))
    denied('unbounded_grant_set',lambda:set_policy(b1_review,[{'capability':'assets.review','record_id':n} for n in range(1,102)]))
    denied('forged_grant_fields',lambda:set_policy(b1_review,[{'capability':'assets.review','record_id':11,'clinic_id':1}]))
    denied('wrong_review_version',lambda:set_policy(b1_review+999,grants(('assets.review',11))))
    denied('stale_policy_editor',lambda:set_policy(b1_review,grants(('assets.review',11)),expected_token_version=999))
    denied('cross_clinic_resource',lambda:set_policy(b1_review,grants(('assets.review',13))))
    denied('cross_department_asset_assignment',lambda:set_policy(b1_review,grants(('assets.review',12))))
    denied('inactive_asset_grant',lambda:set_policy(b1_review,grants(('assets.review',11))),t['assets'].update().where(t['assets'].c.id==11).values(is_active=False))
    denied('missing_actor_clinic_membership',lambda:set_policy(b1_review,grants(('assets.review',11))),t['clinic_memberships'].update().where(t['clinic_memberships'].c.user_id==1).values(is_active=False))
    denied('missing_actor_tenant_membership',lambda:set_policy(b1_review,grants(('assets.review',11))),t['tenant_memberships'].update().where(t['tenant_memberships'].c.user_id==1).values(is_active=False))
    denied('missing_subject_tenant_membership',lambda:set_policy(b1_review,grants(('assets.review',11))),t['tenant_memberships'].update().where(t['tenant_memberships'].c.user_id==2).values(is_active=False))
    denied('missing_subject_department',lambda:set_policy(b1_review,grants(('assets.review',11))),t['staff_departments'].update().where(t['staff_departments'].c.staff_id==102).values(status='INACTIVE',is_primary=False))
    # Rehearsal is explicitly no-request. It cannot be enabled in a normal runtime.
    app.config['RBAC_PROFILE_B2_REHEARSAL']=False
    try: denied('rehearsal_switch_required',lambda:set_policy(b1_review,grants(('assets.review',11))))
    finally: app.config['RBAC_PROFILE_B2_REHEARSAL']=True
    app.config['TESTING']=False
    try: denied('non_testing_service_denied',lambda:set_policy(b1_review,grants(('assets.review',11))))
    finally: app.config['TESTING']=True
    with app.test_request_context('/synthetic'):
        denied('request_cannot_use_rehearsal_actor',lambda:set_policy(b1_review,grants(('assets.review',11))))
    db.session.rollback()

    # Real signed tokens, real JWT blocklist callback and owned Redis.
    token=auth_token(2,'other',1,ORG1); admin_token=auth_token(1,'admin',1,ORG1)
    verify(http('GET','/__b2_session_probe',token).status_code==200,'valid_legacy_session_probe')
    verify(http('GET','/api/v1/access-control/support-profile/me').status_code==401,'anonymous_direct_api_denied')
    verify(http('GET','/api/v1/access-control/support-profile/me',token).status_code==403,'legacy_workspace_direct_api_denied')
    verify(http('GET','/api/v1/access-control/support-profile/records/assets.review/11',token).status_code==403,'legacy_record_direct_api_denied')
    verify(http('GET','/api/v1/assets',token).status_code==403,'legacy_existing_assets_route_unchanged')
    verify(http('GET','/api/v1/access-control/users',admin_token).status_code==403,'global_role_admin_route_unchanged')
    verify(http('GET','/api/v1/access-control/support-profile/catalogue',admin_token).status_code==403,'runtime_activation_held')
    app.config['RBAC_SUPPORT_PROFILE_ENABLED']=True
    try:
        verify(http('GET','/api/v1/access-control/support-profile/catalogue',admin_token).status_code==403,'activation_flag_cannot_replace_missing_role')
        verify(http('PUT','/api/v1/access-control/support-profile/staff/102/policy',admin_token,
                    {'review_id':b1_review,'expected_token_version':0,'items':grants(('assets.review',11)),'reason':'Synthetic forbidden HTTP grant'}).status_code==403,
               'direct_admin_grant_held_until_role_migration')
    finally: app.config['RBAC_SUPPORT_PROFILE_ENABLED']=False
    forged=auth_token(2,'support_staff',1,ORG1)
    verify(http('GET','/api/v1/access-control/support-profile/me',forged).status_code==401,'forged_role_token_denied')

    before=state(); first=set_policy(b1_review,grants(('assets.review',11),('assets.review',14)))
    verify(first['token_version']==before[0]+1 and count('support_access_policies')==before[2]+1 and count('support_access_policy_items')==before[3]+2 and count('audit_logs')==before[4]+1,'policy_grants_audit_version_atomic')
    audit=db.session.execute(sa.select(t['audit_logs']).where(t['audit_logs'].c.entity_type=='SupportAccessPolicy')).mappings().one()
    verify(audit['entity_id']==first['policy_id'] and audit['user_id']==1 and audit['reason']=='Synthetic explicit record delegation' and len(audit['evidence_sha256'])==64,'central_audit_actor_reason_integrity')
    db.session.rollback()
    verify(state()==before,'rollback_restores_policy_audit_and_session_version')
    first=set_policy(b1_review,grants(('assets.review',11),('assets.review',14))); db.session.commit()
    verify(http('GET','/__b2_session_probe',token).status_code==401,'stale_jwt_revoked_after_grant_change')
    fresh=auth_token(2,'other',1,ORG1)
    verify(http('GET','/__b2_session_probe',fresh).status_code==200 and http('GET','/api/v1/access-control/support-profile/me',fresh).status_code==403,'fresh_legacy_jwt_still_no_runtime_access')
    verify(policy.workspace(**subject)['grants']==grants(('assets.review',11),('assets.review',14)),'explicit_grants_only')
    verify(set(read('assets.review',11))==set(policy.RECORDS['assets.review'][1]) and read('assets.review',14)['id']==14,'minimal_exact_asset_projection')
    denied('ungranted_same_department_asset',lambda:read('assets.review',15))
    denied('ungranted_other_profile_record',lambda:read('invoice.review',31))
    denied('asset_reassigned_other_department',lambda:read('assets.review',11),t['assets'].update().where(t['assets'].c.id==11).values(assigned_to_id=106))
    denied('asset_inactive_after_grant',lambda:read('assets.review',11),t['assets'].update().where(t['assets'].c.id==11).values(is_active=False))
    denied('record_identity_replaced',lambda:read('assets.review',11),t['assets'].update().where(t['assets'].c.id==11).values(created_at=datetime(2001,1,1,tzinfo=timezone.utc)))
    denied('subject_department_suspended',lambda:read('assets.review',11),t['departments'].update().where(t['departments'].c.id==1).values(status='SUSPENDED'))
    denied('subject_clinic_revoked',lambda:read('assets.review',11),t['clinic_memberships'].update().where(t['clinic_memberships'].c.user_id==2).values(is_active=False))
    denied('subject_tenant_suspended',lambda:read('assets.review',11),t['tenant_memberships'].update().where(t['tenant_memberships'].c.user_id==2).values(status='suspended'))
    denied('subject_staff_suspended',lambda:read('assets.review',11),t['staff'].update().where(t['staff'].c.id==102).values(status='SUSPENDED'))
    denied('subject_inactive',lambda:read('assets.review',11),t['users'].update().where(t['users'].c.id==2).values(is_active=False))
    denied('external_token_version_invalidates_policy',lambda:read('assets.review',11),t['users'].update().where(t['users'].c.id==2).values(token_version=current_version()+1))
    denied('scope_context_forgery',lambda:read('assets.review',11,clinic_id=2))
    revoked=set_policy(b1_review,[]); db.session.commit()
    verify(revoked['grants']==[] and policy.workspace(**subject)['grants']==[] and count('support_access_policies')==2,'empty_replacement_revokes_all_retains_history')
    denied('revoked_resource_denied',lambda:read('assets.review',11))
    verify(http('GET','/__b2_session_probe',fresh).status_code==401,'stale_jwt_revoked_after_revoke_all')

    hr=classify('human_resources'); db.session.commit()
    denied('old_review_cannot_grant',lambda:set_policy(b1_review,grants(('assets.review',11))))
    denied('hr_other_department_record',lambda:set_policy(hr['review_id'],grants(('staff.directory.review',106))))
    denied('hr_sensitive_leave_mutation_held',lambda:set_policy(hr['review_id'],grants(('leave.review',103))))
    set_policy(hr['review_id'],grants(('staff.directory.review',103))); db.session.commit()
    hr_data=read('staff.directory.review',103)
    verify(set(hr_data)==set(policy.RECORDS['staff.directory.review'][1]) and hr_data['id']==103,'hr_minimum_directory_no_contact_or_payroll')
    denied('old_facilities_access_after_hr_classification',lambda:read('assets.review',11))
    logistics=classify('hospital_logistics'); db.session.commit()
    denied('logistics_clinical_inventory_held',lambda:set_policy(logistics['review_id'],grants(('inventory.review',22))))
    denied('logistics_cross_clinic_inventory',lambda:set_policy(logistics['review_id'],grants(('inventory.review',23))))
    denied('logistics_stock_write_held',lambda:set_policy(logistics['review_id'],grants(('stock.request',21))))
    set_policy(logistics['review_id'],grants(('inventory.review',21))); db.session.commit()
    verify(set(read('inventory.review',21))==set(policy.RECORDS['inventory.review'][1]),'logistics_nonclinical_exact_inventory_projection')
    denied('logistics_ungranted_office_item',lambda:read('inventory.review',24))
    denied('inventory_category_changed',lambda:read('inventory.review',21),t['inventory_items'].update().where(t['inventory_items'].c.id==21).values(category='MEDICAL_SUPPLY'))
    billing=classify('billing_assistance'); db.session.commit()
    denied('billing_other_clinic_invoice',lambda:set_policy(billing['review_id'],grants(('invoice.review',32))))
    denied('billing_payment_write_held',lambda:set_policy(billing['review_id'],grants(('payment.assistance',31))))
    set_policy(billing['review_id'],grants(('invoice.review',31))); db.session.commit()
    verify(set(read('invoice.review',31))==set(policy.RECORDS['invoice.review'][1]),'billing_invoice_metadata_no_patient_or_payment_details')
    denied('invoice_patient_scope_mismatch',lambda:read('invoice.review',31),t['invoices'].update().where(t['invoices'].c.id==31).values(patient_id=32))
    records=classify('records_administration'); db.session.commit()
    denied('records_contract_held',lambda:set_policy(records['review_id'],grants(('administrative_records.review',31))))
    verify(policy.workspace(**subject)['grants']==[],'classification_invalidates_previous_billing_policy')
    restricted=classify('restricted_support'); db.session.commit()
    denied('restricted_cannot_grant',lambda:set_policy(restricted['review_id'],grants(('assets.review',11))))
    verify(policy.workspace(**subject)['grants']==[] and policy.inspect_staff(107,**admin)['grants']==[],'restricted_and_unclassified_remain_default_deny')
    # The B2 migration cannot destroy authorization evidence.
    db.session.rollback()
    spec=importlib.util.spec_from_file_location('b2_migration',MIGRATIONS/'versions'/'rbacprof20261208_b2_policy.py')
    module=importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    with db.engine.begin() as conn, Operations.context(MigrationContext.configure(conn)):
        try: module.downgrade()
        except RuntimeError as exc:
            if 'history exists' not in str(exc): raise
        else: raise AssertionError('Unsafe policy downgrade')
    verify(count('support_access_policies')==5 and count('support_profile_reviews')==6,'policy_and_review_history_preserved')
    # All existing account roles and memberships stayed exactly as seeded. Only
    # subject 2 token_version may advance; no OTHER conversion in B2.
    verify(db.session.execute(sa.select(t['users'].c.id,sa.cast(t['users'].c.role,sa.String)).order_by(t['users'].c.id)).all()==
           [(1,'ADMIN'),(2,'OTHER'),(3,'DOCTOR'),(4,'ADMIN'),(5,'OTHER'),(6,'DOCTOR'),(7,'OTHER')],'no_role_conversion_or_privilege_widening')
    db.session.rollback()

with app.app_context():
    if mode=='sqlite':
        t=db.metadata.tables
        names=('support_access_policies','support_access_policy_items','support_profile_reviews','hospital_organizations','clinics','departments','users','tenant_memberships','clinic_memberships','staff','staff_departments','audit_logs','assets','inventory_items','invoices','patients')
        chosen=set(t[n] for n in names)
        while True:
            closure=chosen|{fk.column.table for table in chosen for fk in table.foreign_keys}
            if closure==chosen: break
            chosen=closure
        @sa.event.listens_for(db.engine,'connect')
        def fk_on(conn,_):
            conn.isolation_level=None; conn.execute('PRAGMA foreign_keys=ON')
        @sa.event.listens_for(db.engine,'begin')
        def sqlite_begin(conn): conn.exec_driver_sql('BEGIN')
        db.metadata.create_all(db.engine,tables=list(chosen))
        review_id=seed()
    else:
        cfg=Config(); cfg.set_main_option('script_location',str(MIGRATIONS))
        verify(ScriptDirectory.from_config(cfg).get_heads()==[HEAD],'single_expected_migration_head')
        verify(not sa.inspect(db.engine).get_table_names(),'fresh_owned_postgres_database')
        upgrade(directory=str(MIGRATIONS),revision=PARENT)
        review_id=seed(); before=snapshot(); db.session.rollback()
        upgrade(directory=str(MIGRATIONS),revision=HEAD)
        verify(snapshot()==before,'b1_reviews_and_existing_rows_preserved_forward'); db.session.rollback()
        downgrade(directory=str(MIGRATIONS),revision=PARENT)
        verify('support_access_policies' not in sa.inspect(db.engine).get_table_names() and snapshot()==before,'empty_downgrade_preserves_b1_and_existing_rows'); db.session.rollback()
        upgrade(directory=str(MIGRATIONS),revision=HEAD)
        verify(snapshot()==before,'repeat_upgrade_preserves_b1_and_existing_rows'); db.session.rollback()
    tests(review_id)
print('B2_INTEGRATION=PASS:'+mode,flush=True)
