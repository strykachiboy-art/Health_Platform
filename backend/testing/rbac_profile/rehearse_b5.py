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
from app.modules.access_control import support_profile_policy as policy
from alembic.script import ScriptDirectory
from alembic.config import Config
from alembic.migration import MigrationContext
from alembic.operations import Operations
from flask_migrate import upgrade, downgrade
import redis

ROOT = Path(os.environ['B2_CANDIDATE']).resolve()
MIGRATIONS = ROOT / 'backend' / 'migrations'
PARENT = 'rbacprof20261209b4'
HEAD = 'rbacprof20261209b5'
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
    print('B5_CHECK=PASS:' + description, flush=True)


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
    for uid, role, cid, oid, did in ((1,'admin',1,ORG1,None),(2,'support_staff',1,ORG1,1),(3,'doctor',1,ORG1,1),
                                    (4,'admin',2,ORG2,None),(5,'support_staff',2,ORG2,2),(6,'doctor',1,ORG1,3),
                                    (7,'support_staff',1,ORG1,1)):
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
    put('users',id=8,email='synthetic-super@example.invalid',role='SUPER_ADMIN',is_active=True)
    for uid,cid in ((2,1),(5,2),(7,1)):
        db.session.execute(t['users'].update().where(t['users'].c.id==uid).values(token_version=1))
        put('support_role_conversions',user_id=uid,clinic_id=cid,actor_id=8,previous_version=0,converted_version=1,reason='Synthetic existing converted identity',created_at=datetime.now(timezone.utc))
    db.session.commit()


def count(table):
    return db.session.execute(sa.select(sa.func.count()).select_from(db.metadata.tables[table])).scalar_one()


def current_version(uid=2):
    u = db.metadata.tables['users']
    return db.session.execute(sa.select(u.c.token_version).where(u.c.id==uid)).scalar_one()


def grants(*pairs):
    return [{'capability':c,'record_id':r} for c,r in pairs]


import json
import hashlib
from sqlalchemy.exc import DBAPIError, IntegrityError
from app.core.auth.user.models.user_model import User
from app.core.auth.user.services.user_service import register_user
from app.core.audit.security.audit_permissions import can_read_audit_logs
from app.modules.dashboard.services.dashboard_service import OPERATIONS_ROLES, get_dashboard
from app.modules.dashboard.services.operations_dashboard_service import OPERATIONS_ROLES as OPS_ROLES
from app.modules.profile.services.staff_directory_service import ROLES as DIRECTORY_ROLES
from app.modules.profile.routes.profile_route import PROFILE_ROLES
from app.modules.staff.routes import staff_route, staff_department_routes
from app.modules.department.routes import department_route
from app.core.auth.user.routes.user_device_routes import DEVICE_MANAGEMENT_ROLES
from app.core.notifications.routes.notification_route import NOTIFICATION_ROLES, NOTIFICATION_INBOX_ROLES

LABELS={'SUPER_ADMIN','ADMIN','DOCTOR','NURSE','PATIENT','PHARMACIST','LAB_TECHNICIAN','RECEPTIONIST','ACCOUNTANT','PARAMEDIC','EMT','DRIVER','AMBULANCE_DISPATCHER','AMBULANCE_COORDINATOR','SUPPORT_STAFF'}

def load_retirement():
    path=MIGRATIONS/'versions'/'rbacprof20261209_b5_retire_other.py'
    spec=importlib.util.spec_from_file_location('b5_retirement',path)
    mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod);return mod


def sqlite_migration_contract(mod):
    engine=sa.create_engine('sqlite:///:memory:')
    with engine.begin() as conn:
        conn.exec_driver_sql('CREATE TABLE users (id integer primary key, role text, clinic_id integer, token_version integer)')
        conn.exec_driver_sql('CREATE TABLE clinic_memberships (id integer primary key, role text)')
        conn.exec_driver_sql('CREATE TABLE support_role_conversions (user_id integer, clinic_id integer, converted_version integer)')
        conn.exec_driver_sql('CREATE TABLE support_role_onboardings (user_id integer, clinic_id integer)')
        conn.exec_driver_sql("INSERT INTO users VALUES (1,'OTHER',1,1)")
        conn.exec_driver_sql("INSERT INTO clinic_memberships VALUES (1,'other')")
        def attempt(label):
            try:
                with Operations.context(MigrationContext.configure(conn)):mod.upgrade()
            except RuntimeError as exc:verify('blocked' in str(exc),label)
            else:raise AssertionError(label)
        attempt('sqlite_legacy_user_blocks_retirement')
        conn.exec_driver_sql("UPDATE users SET role='SUPPORT_STAFF'")
        attempt('sqlite_legacy_membership_blocks_retirement')
        conn.exec_driver_sql("UPDATE clinic_memberships SET role='support_staff'")
        attempt('sqlite_unreviewed_support_blocks_retirement')
        conn.exec_driver_sql("INSERT INTO support_role_conversions VALUES (1,1,1)")
        before=[conn.exec_driver_sql('SELECT * FROM '+table).all() for table in ('users','clinic_memberships')]
        with Operations.context(MigrationContext.configure(conn)):mod.upgrade()
        verify(before==[conn.exec_driver_sql('SELECT * FROM '+table).all() for table in ('users','clinic_memberships')],'sqlite_retirement_preserves_rows')
        for sql,label in (("INSERT INTO users VALUES (2,'OTHER',1,0)",'sqlite_retired_user_insert_denied'),("UPDATE users SET role='OTHER'",'sqlite_retired_user_update_denied'),("INSERT INTO clinic_memberships VALUES (2,'other')",'sqlite_retired_membership_insert_denied'),("UPDATE clinic_memberships SET role='other'",'sqlite_retired_membership_update_denied')):
            try:conn.exec_driver_sql(sql)
            except IntegrityError:verify(True,label)
            else:raise AssertionError(label)
    engine.dispose()


def digest_all(conn):
    names=conn.exec_driver_sql("SELECT tablename FROM pg_tables WHERE schemaname='public' AND tablename<>'alembic_version' ORDER BY tablename").scalars().all()
    result={}
    for name in names:
        quoted=conn.dialect.identifier_preparer.quote(name)
        h=hashlib.sha256();n=0
        for row in conn.exec_driver_sql(f'SELECT to_jsonb(t)::text FROM public.{quoted} AS t ORDER BY to_jsonb(t)::text'):
            h.update(row[0].encode('utf-8')+b'\n');n+=1
        result[name]={'rows':n,'sha256':h.hexdigest()}
    return result


def rejected_sql(sql,label):
    db.session.rollback()
    with db.engine.connect() as conn:
        txn=conn.begin()
        try:
            try:conn.exec_driver_sql(sql)
            except DBAPIError as exc:
                if mode=='postgres':
                    expected='22P02' if 'UPDATE users' in sql else '23514'
                    verify(getattr(exc.orig,'sqlstate',None)==expected,label)
                else:verify(isinstance(exc,IntegrityError),label)
            else:raise AssertionError(label)
        finally:txn.rollback()


def tests():
    t=db.metadata.tables;u=t['users'];cm=t['clinic_memberships']
    verify(set(Role.__members__)==LABELS and len(Role)==15,'permanent_role_catalogue_exact')
    try:Role('other')
    except ValueError:verify(True,'legacy_role_parser_rejects')
    else:raise AssertionError('legacy role parser accepted')
    verify(not can_read_audit_logs(actor_role=Role.SUPPORT_STAFF,actor_clinic_id=1,target_clinic_id=1),'support_audit_access_denied')
    verify(Role.SUPPORT_STAFF not in OPERATIONS_ROLES and Role.SUPPORT_STAFF not in OPS_ROLES,'support_not_legacy_operations_role')
    verify(all(Role.SUPPORT_STAFF not in roles for roles in (PROFILE_ROLES,DIRECTORY_ROLES,DEVICE_MANAGEMENT_ROLES,NOTIFICATION_ROLES,NOTIFICATION_INBOX_ROLES)),'support_not_legacy_self_service_role')
    try:get_dashboard(actor_id=2)
    except ValidationError:verify(True,'support_legacy_dashboard_service_denied')
    else:raise AssertionError('support inherited legacy dashboard')
    try:register_user('forbidden@example.com','SyntheticOnly-12345!','other',1)
    except ValidationError:verify(True,'legacy_registration_rejected')
    else:raise AssertionError('legacy registration accepted')
    rejected_sql("UPDATE users SET role='OTHER' WHERE id=3",'database_rejects_retired_user_role')
    rejected_sql("UPDATE clinic_memberships SET role='other' WHERE user_id=3",'database_rejects_retired_membership_role')
    base='/api/v1/access-control/support-profile'
    def token(uid,role,cid=None,org=None,version=None):
        claims={'role':role,'token_version':current_version(uid) if version is None else version}
        if cid is not None:claims.update(tenant_id=str(org),clinic_context_id=cid)
        return create_access_token(identity=str(uid),additional_claims=claims)
    def response(method,path,tok,body,status,label):
        db.session.rollback();db.session.expire_all()
        r=app.test_client().open(path,method=method,headers={'Authorization':'Bearer '+tok} if tok else {},json=body)
        db.session.rollback();db.session.expire_all()
        if r.status_code!=status:raise AssertionError(f'{label}: expected HTTP {status}, got {r.status_code}')
        verify(True,label);return r.get_json()
    supertoken=token(8,'super_admin');admin=token(1,'admin',1,ORG1)
    support=token(2,'support_staff',1,ORG1)
    response('GET',base+'/me',support,None,401,'default_activation_hold')
    app.config['RBAC_SUPPORT_PROFILE_ENABLED']=True
    verify(response('GET',base+'/legacy-reconciliation',supertoken,None,200,'platform_census_available')['data']=={'legacy_accounts':0,'unassigned_legacy_accounts':0,'legacy_memberships':0,'physical_retirement_ready':True},'global_census_zero_and_ready')
    response('GET',base+'/legacy-reconciliation',admin,None,403,'clinic_admin_global_census_denied')
    response('PATCH','/api/v1/access-control/users/3/role',supertoken,{'role':'other','reason':'Synthetic forbidden'},422,'legacy_assignment_schema_denied')
    response('PATCH','/api/v1/access-control/users/3/role',supertoken,{'role':'support_staff','reason':'Synthetic forbidden'},409,'generic_support_assignment_denied')
    response('POST','/api/v1/access-control/users/2/support-transition',supertoken,{'expected_token_version':1,'reason':'Synthetic obsolete route'},404,'old_conversion_endpoint_removed')
    response('GET',base+'/me',token(2,'other',1,ORG1,version=0),None,401,'old_legacy_jwt_denied')
    response('GET',base+'/me',token(2,'other',1,ORG1),None,401,'forged_legacy_role_claim_denied')
    verify(response('GET',base+'/me',support,None,200,'converted_support_workspace_positive')['data']['grants']==[],'converted_no_inherited_grants')
    response('GET',base+'/me/profile',support,None,200,'converted_support_profile_positive')
    response('GET',base+'/records/assets.review/11',support,None,403,'ungranted_asset_denied')
    response('GET','/api/v1/assets',support,None,401,'legacy_asset_route_denied')
    response('GET','/__b2_session_probe',support,None,401,'unknown_jwt_consumer_denied')
    review=response('POST',base+'/staff/102/classification',admin,{'department_id':1,'designation':'facilities_biomedical','reason':'Synthetic B5 reviewed classification'},201,'reviewed_support_classification')['data']
    response('PUT',base+'/staff/102/policy',admin,{'review_id':review['review_id'],'expected_token_version':current_version(2),'items':grants(('assets.review',11)),'reason':'Synthetic B5 explicit grant'},200,'reviewed_support_grant')
    response('GET',base+'/me',support,None,401,'stale_support_session_denied')
    fresh=token(2,'support_staff',1,ORG1)
    response('GET',base+'/records/assets.review/11',fresh,None,200,'authorized_support_record_positive')
    response('GET',base+'/records/assets.review/12',fresh,None,403,'ungranted_department_record_denied')
    response('GET',base+'/records/assets.review/13',fresh,None,403,'cross_clinic_record_denied')
    req={'clinic_id':1,'department_id':1,'email':'b5-new-support@example.com','password':'SyntheticOnly-B5-8392!','first_name':'Synthetic','last_name':'Support','reason':'Reviewed B5 onboarding'}
    result=response('POST',base+'/onboard',supertoken,req,201,'onboarding_after_retirement_positive')['data']
    verify(result['role']=='support_staff' and result['grants']==[],'onboarding_default_deny')
    pair=response('POST','/api/v1/auth/login',None,{'email':req['email'],'password':req['password']},200,'new_support_password_login')['data']
    response('GET',base+'/me/profile',pair['access_token'],None,200,'new_support_profile_positive')
    response('GET',base+'/me/notifications',pair['access_token'],None,200,'new_support_notification_count_positive')
    response('GET',base+'/me/devices',pair['access_token'],None,200,'new_support_devices_positive')
    response('POST','/api/v1/auth/refresh',pair['refresh_token'],None,200,'support_refresh_after_retirement')
    response('GET',base+'/catalogue',admin,None,200,'clinic_admin_catalogue_preserved')
    app.config['RBAC_SUPPORT_PROFILE_ENABLED']=False
    response('GET',base+'/me',fresh,None,401,'activation_hold_preserved')
    db.session.rollback()

with app.app_context():
    mod=load_retirement()
    if mode=='sqlite':
        sqlite_migration_contract(mod)
        t=db.metadata.tables
        names=('support_role_onboardings','notifications','user_devices','support_role_conversions','support_access_policies','support_access_policy_items','support_profile_reviews','hospital_organizations','clinics','departments','users','tenant_memberships','clinic_memberships','staff','staff_departments','audit_logs','assets','inventory_items','invoices','patients','user_login_installations')
        chosen=set(t[n] for n in names)
        while True:
            closure=chosen|{fk.column.table for table in chosen for fk in table.foreign_keys}
            if closure==chosen:break
            chosen=closure
        @sa.event.listens_for(db.engine,'connect')
        def fk_on(conn,_):
            conn.isolation_level=None;conn.execute('PRAGMA foreign_keys=ON')
        @sa.event.listens_for(db.engine,'begin')
        def sqlite_begin(conn):conn.exec_driver_sql('BEGIN')
        db.metadata.create_all(db.engine,tables=list(chosen));seed()
    else:
        cfg=Config();cfg.set_main_option('script_location',str(MIGRATIONS))
        verify(ScriptDirectory.from_config(cfg).get_heads()==[HEAD],'single_expected_migration_head')
        before=json.loads(Path(os.environ['B5_SNAPSHOT']).read_text(encoding='utf-8'))
        with db.engine.connect() as conn:
            verify(digest_all(conn)==before,'postgres_pre_migration_bytes_locked')
            verify(conn.exec_driver_sql('SELECT version_num FROM alembic_version').scalar_one()==PARENT,'postgres_parent_migration_pinned')
        upgrade(directory=str(MIGRATIONS),revision=HEAD)
        with db.engine.connect() as conn:
            verify(digest_all(conn)==before,'postgres_all_existing_rows_preserved')
            labels=conn.exec_driver_sql("SELECT e.enumlabel FROM pg_enum e JOIN pg_type t ON t.oid=e.enumtypid JOIN pg_namespace n ON n.oid=t.typnamespace WHERE n.nspname='public' AND t.typname='role'").scalars().all()
            verify(set(labels)==LABELS and len(labels)==15,'postgres_physical_enum_retired')
            verify(conn.exec_driver_sql("SELECT to_regtype('public.role_b5_retired') IS NULL").scalar_one(),'postgres_no_retired_shadow_type')
    tests()
    try:mod.downgrade()
    except RuntimeError as exc:verify('irreversible' in str(exc),'unsafe_downgrade_denied')
    else:raise AssertionError('unsafe downgrade permitted')
print('B5_INTEGRATION=PASS:'+mode,flush=True)
