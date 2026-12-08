"""Actual application metadata, audit and JWT boundary on owned disposable stores."""
import os
import sys
from pathlib import Path
from uuid import UUID
from datetime import datetime, timezone, timedelta
import importlib.util

import sqlalchemy as sa
from flask import Flask, jsonify
from flask_jwt_extended import create_access_token, create_refresh_token
from app import extensions
from app.extensions import db, migrate, jwt, limiter
from app import models_registry  # noqa: F401
from app.core.exceptions import ValidationError
from app.core.utils.decorators import login_required
from app.core.error_handlers import register_error_handlers
from app.core.api import register_api_blueprint
from app.core.enums.role_enums import Role
from app.modules.access_control.routes.access_control_routes import access_control_bp
from app.core.auth.user.routes.auth_routes import auth_bp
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
PARENT = 'rbacprof20261208b2'
HEAD = 'rbacprof20261208b3'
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
                  AUTH_SUPER_ADMIN_LOGIN_MFA_POLICY='disabled', RATELIMIT_ENABLED=False)
db.init_app(app); migrate.init_app(app, db); jwt.init_app(app); limiter.init_app(app)
redis_uri = os.environ['B2_OWNED_REDIS']
from urllib.parse import urlparse
rp = urlparse(redis_uri)
assert rp.scheme == 'redis' and rp.hostname == '127.0.0.1' and rp.port and rp.password and rp.path == '/0'
extensions.redis_client = redis.StrictRedis.from_url(redis_uri, decode_responses=True, socket_connect_timeout=3, socket_timeout=3)
assert extensions.redis_client.ping() is True
register_error_handlers(app)
register_api_blueprint(app, access_control_bp)
register_api_blueprint(app, asset_bp)
register_api_blueprint(app, auth_bp)

@app.get('/__b2_session_probe')
@login_required
def session_probe():
    return jsonify({'success':True})


def verify(condition, description):
    if not condition:
        raise AssertionError(description)
    print('B3_CHECK=PASS:' + description, flush=True)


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


def tests(review_id):
    t=db.metadata.tables
    u=t['users']; cm=t['clinic_memberships']; ev=t['support_role_conversions']
    db.session.execute(u.insert().values(id=8,email='synthetic-super@example.invalid',role=Role.SUPER_ADMIN,is_active=True))
    db.session.commit()
    base='/api/v1/access-control/support-profile'
    convert_url='/api/v1/access-control/users/2/support-transition'
    def token(uid, role, cid=None, org=None, version=None):
        claims={'role':role,'token_version':current_version(uid) if version is None else version}
        if cid is not None: claims.update(tenant_id=str(org),clinic_context_id=cid)
        return create_access_token(identity=str(uid),additional_claims=claims)
    def http(method,path,tok=None,body=None):
        db.session.rollback(); db.session.expire_all()
        resp=app.test_client().open(path,method=method,headers={'Authorization':'Bearer '+tok} if tok else {},json=body)
        db.session.rollback(); db.session.expire_all()
        return resp
    def response(method,path,tok,body,status,label):
        r=http(method,path,tok,body)
        if r.status_code!=status: raise AssertionError(f'{label}: expected HTTP {status}, got {r.status_code}')
        verify(True,label)
        return r.get_json()
    def refresh_token(uid,cid,org):
        return create_refresh_token(identity=str(uid),additional_claims={'token_version':current_version(uid),'tenant_id':str(org),'clinic_context_id':cid})
    admin=token(1,'admin',1,ORG1); supertoken=token(8,'super_admin'); legacy=token(2,'other',1,ORG1)
    req={'expected_token_version':current_version(2),'reason':'Reviewed synthetic transition'}
    verify(len(Role)==16 and Role.SUPPORT_STAFF.value=='support_staff' and Role.OTHER.value=='other','transition_enum_exact')
    response('POST',convert_url,supertoken,req,403,'default_activation_hold')
    app.config['RBAC_SUPPORT_PROFILE_ENABLED']=True
    response('POST',convert_url,admin,req,403,'clinic_admin_cannot_change_global_role')
    response('POST',convert_url,supertoken,req|{'reason':' '},422,'reason_required')
    response('POST',convert_url,supertoken,req|{'expected_token_version':999},403,'stale_conversion_denied')
    response('POST',convert_url,supertoken,req|{'role':'doctor'},422,'forged_conversion_fields_denied')
    response('POST','/api/v1/access-control/users/3/support-transition',supertoken,req,403,'clinical_account_conversion_denied')
    response('GET',base+'/me',legacy,None,403,'legacy_support_workspace_denied')
    # Existing B2 grants on legacy account are historical only after conversion.
    first=policy.replace_policy(102,review_id,current_version(),grants(('assets.review',11)),'Synthetic legacy review',actor_id=1,clinic_id=1)
    db.session.commit(); legacy=token(2,'other',1,ORG1); req['expected_token_version']=current_version()
    legacy_refresh=refresh_token(2,1,ORG1)
    before={n:db.session.execute(sa.select(t[n])).all() for n in ('staff','staff_departments','tenant_memberships','support_profile_reviews','support_access_policies','support_access_policy_items')}
    # Simulate failure of the real central audit call; the HTTP transaction must roll back.
    from unittest.mock import patch
    with patch('app.core.audit.services.audit_service.create_audit_log',side_effect=RuntimeError('synthetic audit failure')):
        response('POST',convert_url,supertoken,req,500,'audit_failure_http_denied')
    verify(current_version(2)==req['expected_token_version'] and count('support_role_conversions')==0 and db.session.execute(sa.select(u.c.role).where(u.c.id==2)).scalar_one() is Role.OTHER and db.session.execute(sa.select(cm.c.role).where(cm.c.user_id==2)).scalar_one()=='other','conversion_rollback_restores_identity_membership_and_receipt')
    result=response('POST',convert_url,supertoken,req,200,'reviewed_conversion_succeeds')['data']
    verify(result['grants']==[] and result['token_version']==req['expected_token_version']+1,'conversion_revokes_effective_grants')
    verify(db.session.execute(sa.select(u.c.role).where(u.c.id==2)).scalar_one() is Role.SUPPORT_STAFF and db.session.execute(sa.select(cm.c.role).where(cm.c.user_id==2)).scalar_one()=='support_staff','role_and_membership_atomic')
    verify(all(db.session.execute(sa.select(t[n])).all()==v for n,v in before.items()),'staff_memberships_and_history_preserved')
    verify(count('support_role_conversions')==1 and db.session.execute(sa.select(t['audit_logs'].c.reason).where(t['audit_logs'].c.entity_type=='SupportRoleConversion')).scalar_one()==req['reason'],'conversion_receipt_and_central_audit')
    response('GET','/__b2_session_probe',legacy,None,401,'legacy_token_revoked')
    response('POST','/api/v1/auth/refresh',legacy_refresh,None,401,'legacy_refresh_revoked')
    support=token(2,'support_staff',1,ORG1)
    fresh_pair=response('POST','/api/v1/auth/refresh',refresh_token(2,1,ORG1),None,200,'support_refresh_succeeds')['data']
    support=fresh_pair['access_token']
    result=response('GET',base+'/me',support,None,200,'authenticated_support_workspace')['data']
    verify(result['grants']==[],'old_policy_not_inherited')
    response('GET',base+'/records/assets.review/11',support,None,403,'ungranted_record_denied')
    response('GET','/api/v1/assets',support,None,401,'legacy_asset_route_not_inherited')
    response('GET','/api/v1/access-control/users',support,None,401,'global_access_control_denied')
    response('GET','/__b2_session_probe',support,None,401,'unreviewed_jwt_endpoint_denied')
    response('POST',convert_url,supertoken,req,403,'repeat_conversion_denied')
    result=response('PUT',base+'/staff/102/policy',admin,{'review_id':review_id,'expected_token_version':current_version(),'items':grants(('assets.review',11)),'reason':'Reapproved after conversion'},200,'admin_reapproves_explicit_grant')['data']
    response('GET',base+'/me',support,None,401,'policy_change_revokes_support_jwt')
    response('POST','/api/v1/auth/refresh',fresh_pair['refresh_token'],None,401,'policy_change_revokes_support_refresh')
    support=token(2,'support_staff',1,ORG1)
    result=response('GET',base+'/records/assets.review/11',support,None,200,'authenticated_positive_asset_access')['data']
    verify(set(result)==set(policy.RECORDS['assets.review'][1]),'minimal_record_projection')
    response('GET',base+'/records/assets.review/12',support,None,403,'other_department_record_denied')
    response('GET',base+'/records/assets.review/13',support,None,403,'cross_clinic_record_denied')
    response('GET',base+'/records/invoice.review/31',support,None,403,'other_capability_denied')
    response('PUT',base+'/staff/102/policy',admin,{'review_id':review_id,'expected_token_version':current_version(),'items':[],'reason':'Revoke synthetic access'},200,'explicit_revocation')
    response('GET',base+'/records/assets.review/11',support,None,401,'revocation_invalidates_old_token')
    response('GET',base+'/records/assets.review/11',token(2,'support_staff',1,ORG1),None,403,'fresh_session_cannot_use_revoked_grant')
    # Exercise the other three approved projections through real authenticated routes.
    for designation,cap,rid,other,label in (
        ('human_resources','staff.directory.review',103,106,'hr'),
        ('hospital_logistics','inventory.review',21,22,'logistics'),
        ('billing_assistance','invoice.review',31,32,'billing')):
        review=response('POST',base+'/staff/102/classification',admin,{'department_id':1,'designation':designation,'reason':'Reviewed synthetic profile'},201,label+'_classification')['data']
        response('PUT',base+'/staff/102/policy',admin,{'review_id':review['review_id'],'expected_token_version':current_version(),'items':grants((cap,rid)),'reason':'Explicit synthetic record'},200,label+'_grant')
        fresh=token(2,'support_staff',1,ORG1)
        data=response('GET',base+'/records/'+cap+'/'+str(rid),fresh,None,200,label+'_authenticated_positive')['data']
        verify(set(data)==set(policy.RECORDS[cap][1]),label+'_minimal_projection')
        response('GET',base+'/records/'+cap+'/'+str(other),fresh,None,403,label+'_ungranted_record_denied')
    # A current token is not enough when the department is no longer active.
    sd=t['staff_departments']
    db.session.execute(sd.update().where(sd.c.staff_id==102).values(status='INACTIVE',is_primary=False)); db.session.commit()
    response('GET',base+'/records/invoice.review/31',fresh,None,403,'department_revocation_live_denial')
    response('PATCH','/api/v1/access-control/users/3/role',supertoken,{'role':'support_staff','reason':'Attempt generic assignment'},409,'generic_support_assignment_denied')
    response('POST','/api/v1/access-control/users/7/support-transition',supertoken,{'expected_token_version':current_version(7),'reason':'Reviewed unclassified account'},200,'unclassified_conversion_restricted')
    restricted=token(7,'support_staff',1,ORG1)
    result=response('GET',base+'/me',restricted,None,200,'unclassified_workspace')['data']
    verify(result['designation']=='restricted_support' and result['grants']==[],'unclassified_default_deny')
    db.session.execute(u.update().where(u.c.id==5).values(role=Role.SUPPORT_STAFF))
    db.session.execute(cm.update().where(cm.c.user_id==5).values(role='support_staff')); db.session.commit()
    response('GET',base+'/me',token(5,'support_staff',2,ORG2),None,401,'unreviewed_support_identity_denied')
    db.session.execute(u.update().where(u.c.id==5).values(role=Role.OTHER))
    db.session.execute(cm.update().where(cm.c.user_id==5).values(role='other')); db.session.commit()
    verify(db.session.execute(sa.select(u.c.role).where(u.c.id==5)).scalar_one() is Role.OTHER,'unreviewed_legacy_account_unchanged')
    restricted_refresh=refresh_token(7,1,ORG1)
    response('POST','/api/v1/auth/logout',restricted,{'refresh_token':restricted_refresh},200,'support_logout_revokes_pair')
    response('GET',base+'/me',restricted,None,401,'logged_out_support_access_denied')
    response('POST','/api/v1/auth/refresh',restricted_refresh,None,401,'logged_out_support_refresh_denied')
    restricted=token(7,'support_staff',1,ORG1)
    app.config['RBAC_SUPPORT_PROFILE_ENABLED']=False
    response('GET',base+'/me',restricted,None,401,'runtime_hold_denies_support_session')
    db.session.rollback()

with app.app_context():
    if mode=='sqlite':
        t=db.metadata.tables
        names=('support_role_conversions','support_access_policies','support_access_policy_items','support_profile_reviews','hospital_organizations','clinics','departments','users','tenant_memberships','clinic_memberships','staff','staff_departments','audit_logs','assets','inventory_items','invoices','patients')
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
        verify(snapshot()==before,'migration_preserves_existing_rows'); db.session.rollback()
        verify(db.session.execute(sa.text("SELECT count(*) FROM pg_enum e JOIN pg_type t ON t.oid=e.enumtypid WHERE t.typname='role' AND e.enumlabel IN ('OTHER','SUPPORT_STAFF')")).scalar_one()==2,'postgres_enum_transition_labels'); db.session.rollback()
    tests(review_id)
print('B3_INTEGRATION=PASS:'+mode,flush=True)
