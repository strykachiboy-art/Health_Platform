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
PARENT = 'rbacprof20261208b3'
HEAD = 'rbacprof20261209b4'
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
    print('B4_CHECK=PASS:' + description, flush=True)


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
             'staff','staff_departments','patients','assets','inventory_items','invoices','support_profile_reviews','audit_logs','support_role_conversions','support_access_policies','support_access_policy_items')
    return {n:db.session.execute(sa.select(db.metadata.tables[n]).order_by(*db.metadata.tables[n].primary_key.columns)).all() for n in names}


def count(table):
    return db.session.execute(sa.select(sa.func.count()).select_from(db.metadata.tables[table])).scalar_one()


def current_version(uid=2):
    u = db.metadata.tables['users']
    return db.session.execute(sa.select(u.c.token_version).where(u.c.id==uid)).scalar_one()


def grants(*pairs):
    return [{'capability':c,'record_id':r} for c,r in pairs]


def tests(review_id):
    from unittest.mock import patch
    from app.core.auth.user.services.user_service import register_user
    from app.core.auth.user.models.user_model import User
    t=db.metadata.tables; u=t['users']; cm=t['clinic_memberships']; tm=t['tenant_memberships']; s=t['staff']; sd=t['staff_departments']; e=t['support_role_onboardings']
    db.session.execute(u.insert().values(id=8,email='synthetic-super@example.invalid',role=Role.SUPER_ADMIN,is_active=True))
    db.session.execute(u.insert().values(id=9,email='synthetic-unassigned@example.invalid',role=Role.OTHER,is_active=False,clinic_id=None))
    if mode=='postgres':
        for table in ('users','staff'):
            db.session.execute(sa.text("SELECT setval(pg_get_serial_sequence(:table, 'id'), (SELECT max(id) FROM "+table+"), true)"), {'table':table})
    db.session.commit()
    base='/api/v1/access-control/support-profile'; onboard=base+'/onboard'; reconcile=base+'/legacy-reconciliation/1'
    def token(uid,role,cid=None,org=None,version=None,platform=None):
        claims={'role':role,'token_version':current_version(uid) if version is None else version}
        if cid is not None: claims.update(tenant_id=str(org),clinic_context_id=cid)
        if platform is not None: claims['platform_clinic_id']=platform
        return create_access_token(identity=str(uid),additional_claims=claims)
    def response(method,path,tok,body,status,label):
        db.session.rollback(); db.session.expire_all()
        r=app.test_client().open(path,method=method,headers={'Authorization':'Bearer '+tok} if tok else {},json=body)
        db.session.rollback(); db.session.expire_all()
        if r.status_code!=status: raise AssertionError(f'{label}: expected HTTP {status}, got {r.status_code}')
        verify(True,label); return r.get_json()
    admin=token(1,'admin',1,ORG1); supertoken=token(8,'super_admin'); scoped=token(8,'super_admin',platform=2)
    req={'clinic_id':1,'department_id':1,'email':'b4-new-support@example.com','password':'SyntheticOnly-B4-8392!','first_name':'Synthetic','last_name':'Support','reason':'Reviewed synthetic onboarding'}
    response('POST',onboard,supertoken,req,403,'default_activation_hold')
    app.config['RBAC_SUPPORT_PROFILE_ENABLED']=True
    response('POST',onboard,None,req,401,'anonymous_onboarding_denied')
    response('POST',onboard,admin,req,403,'clinic_admin_onboarding_denied')
    response('POST',onboard,scoped,req,403,'platform_context_scope_denied')
    response('POST',onboard,supertoken,req|{'department_id':2},403,'cross_clinic_department_denied')
    response('POST',onboard,supertoken,req|{'role':'doctor'},422,'forged_role_denied')
    response('POST',onboard,supertoken,req|{'reason':' '},422,'reason_required')
    response('POST',onboard,supertoken,req|{'password':'short'},422,'weak_password_denied')
    response('POST',onboard,supertoken,req|{'clinic_id':True},422,'boolean_id_denied')
    response('POST',onboard,supertoken,req|{'email':'not-an-email'},422,'invalid_email_denied')
    response('GET',reconcile,admin,None,403,'clinic_admin_reconciliation_denied')
    response('GET',reconcile,scoped,None,403,'cross_clinic_reconciliation_denied')
    data=response('GET',reconcile,supertoken,None,200,'legacy_reconciliation_available')['data']
    verify(data=={'clinic_id':1,'legacy_accounts':2,'legacy_memberships':2,'physical_retirement_ready':False},'legacy_census_counts_and_hold')
    global_url=base+'/legacy-reconciliation'
    response('GET',global_url,scoped,None,403,'scoped_admin_global_census_denied')
    data=response('GET',global_url,supertoken,None,200,'platform_global_census')['data']
    verify(data=={'legacy_accounts':4,'unassigned_legacy_accounts':1,'legacy_memberships':3,'physical_retirement_ready':False},'global_census_counts')
    tables=('users','staff','tenant_memberships','clinic_memberships','staff_departments','support_role_onboardings','audit_logs')
    before={n:count(n) for n in tables}
    with patch('app.core.audit.services.audit_service.create_audit_log',side_effect=RuntimeError('synthetic audit failure')):
        response('POST',onboard,supertoken,req,500,'onboarding_audit_failure_denied')
    verify(all(count(n)==v for n,v in before.items()),'onboarding_atomic_rollback')
    result=response('POST',onboard,supertoken,req,201,'reviewed_onboarding_succeeds')['data']
    uid=result['user_id']; sid=result['staff_id']
    verify(result=={'user_id':uid,'staff_id':sid,'role':'support_staff','token_version':0,'designation':'restricted_support','grants':[]},'new_identity_default_deny')
    user=db.session.get(User,uid)
    verify(user.check_password(req['password']) and user.password_hash!=req['password'],'password_hashed_not_returned')
    verify(db.session.execute(sa.select(cm.c.role).where(cm.c.user_id==uid)).scalar_one()=='support_staff' and db.session.execute(sa.select(tm.c.role).where(tm.c.user_id==uid)).scalar_one()=='member','explicit_nonprivileged_memberships')
    verify(db.session.execute(sa.select(sd.c.department_id).where(sd.c.staff_id==sid)).scalar_one()==1 and db.session.execute(sa.select(s.c.user_id).where(s.c.id==sid)).scalar_one()==uid,'staff_department_linkage')
    verify(count('support_role_onboardings')==1 and db.session.execute(sa.select(t['audit_logs'].c.reason).where(t['audit_logs'].c.entity_type=='SupportRoleOnboarding')).scalar_one()==req['reason'],'onboarding_receipt_and_audit')
    response('POST',onboard,supertoken,req,409,'duplicate_identity_denied')
    from app.core.exceptions import ValidationError
    try: register_user('forbidden@example.com',req['password'],Role.OTHER,1)
    except ValidationError: verify(True,'legacy_new_registration_denied')
    else: raise AssertionError('legacy_new_registration_denied')
    response('PATCH','/api/v1/access-control/users/3/role',supertoken,{'role':'other','reason':'Synthetic forbidden'},409,'legacy_generic_assignment_denied')
    response('PATCH','/api/v1/access-control/users/2/role',supertoken,{'role':'doctor','reason':'Synthetic bypass'},409,'legacy_generic_conversion_denied')
    response('PATCH','/api/v1/access-control/users/3/role',supertoken,{'role':'support_staff','reason':'Synthetic forbidden'},409,'support_generic_assignment_denied')
    pair=response('POST','/api/v1/auth/login',None,{'email':req['email'],'password':req['password']},200,'new_account_password_login')['data']; support=pair['access_token']
    verify(response('GET',base+'/me',support,None,200,'new_account_workspace')['data']['grants']==[],'workspace_no_inherited_grants')
    response('GET',base+'/records/assets.review/11',support,None,403,'new_account_asset_denied')
    profile=response('GET',base+'/me/profile',support,None,200,'own_profile_allowed')['data']
    verify(profile['user_id']==uid and profile['staff_id']==sid and 'password_hash' not in profile and set(profile)=={'user_id','email','staff_id','first_name','last_name','phone','clinic_id','role'},'own_profile_minimal')
    for nid,recipient,cid in ((101,uid,1),(102,3,1),(103,uid,2)):
        db.session.execute(t['notifications'].insert().values(id=nid,user_id=recipient,clinic_id=cid,title='SYNTHETIC PRIVATE',message='SYNTHETIC CLINICAL',notification_type='GENERAL'))
    for did,recipient in ((101,uid),(102,3)):
        db.session.execute(t['user_devices'].insert().values(id=did,user_id=recipient,device_token=f'SYNTHETIC-SECRET-{did}',device_name='Synthetic device',platform='windows'))
    db.session.commit()
    data=response('GET',base+'/me/notifications',support,None,200,'own_notification_count_allowed')['data']
    verify(data=={'unread_count':1,'content_available':False},'notification_cross_scope_and_content_excluded')
    data=response('GET',base+'/me/devices',support,None,200,'own_devices_allowed')['data']
    verify(len(data['items'])==1 and data['items'][0]['id']==101 and 'device_token' not in data['items'][0],'device_tokens_and_other_owner_excluded')
    response('POST',base+'/me/devices/102/deactivate',support,{'reason':'Synthetic request'},403,'other_device_denied')
    response('POST',base+'/me/devices/101/deactivate',support,{'reason':' '},422,'device_reason_required')
    response('POST',base+'/me/devices/101/deactivate',support,{'reason':'Synthetic own device'},200,'own_device_deactivation')
    verify(db.session.execute(sa.select(t['user_devices'].c.is_active).where(t['user_devices'].c.id==101)).scalar_one() is False and db.session.execute(sa.select(t['user_devices'].c.is_active).where(t['user_devices'].c.id==102)).scalar_one() is True,'device_deactivation_owner_only')
    response('GET','/api/v1/assets',support,None,401,'legacy_asset_route_not_inherited')
    response('GET','/__b2_session_probe',support,None,401,'unknown_jwt_consumer_denied')
    response('GET',base+'/me/profile',token(uid,'support_staff'),None,422,'unbound_self_service_denied')
    # Reauthorize explicit profile, prove old session is revoked and new receipt usable by clinic admin.
    review=response('POST',base+f'/staff/{sid}/classification',admin,{'department_id':1,'designation':'facilities_biomedical','reason':'Synthetic reviewed designation'},201,'new_account_classification')['data']
    response('PUT',base+f'/staff/{sid}/policy',admin,{'review_id':review['review_id'],'expected_token_version':current_version(uid),'items':grants(('assets.review',11)),'reason':'Synthetic explicit grant'},200,'new_account_explicit_grant')
    response('GET',base+'/me/profile',support,None,401,'old_session_revoked')
    response('POST','/api/v1/auth/refresh',pair['refresh_token'],None,401,'old_refresh_revoked')
    fresh=token(uid,'support_staff',1,ORG1)
    response('GET',base+'/records/assets.review/11',fresh,None,200,'new_account_granted_asset_positive')
    response('GET',base+'/records/assets.review/12',fresh,None,403,'new_account_other_asset_denied')
    response('POST','/api/v1/access-control/users/2/support-transition',supertoken,{'expected_token_version':current_version(2),'reason':'Synthetic legacy reviewed conversion'},200,'legacy_conversion_preserved')
    legacy=token(2,'support_staff',1,ORG1)
    response('GET',base+'/me/profile',legacy,None,200,'converted_identity_self_service')
    data=response('GET',reconcile,supertoken,None,200,'legacy_reconciliation_after_conversion')['data']
    verify(data['legacy_accounts']==1 and data['legacy_memberships']==1 and not data['physical_retirement_ready'],'unreviewed_legacy_not_mutated')
    db.session.execute(cm.update().where(cm.c.user_id==uid).values(is_active=False)); db.session.commit()
    response('GET',base+'/me/profile',fresh,None,401,'revoked_clinic_membership_denied')
    app.config['RBAC_SUPPORT_PROFILE_ENABLED']=False
    response('GET',base+'/me/profile',legacy,None,401,'activation_hold_self_service')
    db.session.rollback()

with app.app_context():
    if mode=='sqlite':
        t=db.metadata.tables
        names=('support_role_onboardings','notifications','user_devices','support_role_conversions','support_access_policies','support_access_policy_items','support_profile_reviews','hospital_organizations','clinics','departments','users','tenant_memberships','clinic_memberships','staff','staff_departments','audit_logs','assets','inventory_items','invoices','patients','user_login_installations')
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
        downgrade(directory=str(MIGRATIONS),revision=PARENT)
        verify(not sa.inspect(db.engine).has_table('support_role_onboardings') and snapshot()==before,'empty_downgrade_preserves_history'); db.session.rollback()
        upgrade(directory=str(MIGRATIONS),revision=HEAD)
        verify(snapshot()==before,'repeat_upgrade_preserves_history'); db.session.rollback()
        verify(db.session.execute(sa.text("SELECT count(*) FROM pg_enum e JOIN pg_type t ON t.oid=e.enumtypid WHERE t.typname='role' AND e.enumlabel IN ('OTHER','SUPPORT_STAFF')")).scalar_one()==2,'postgres_enum_transition_labels'); db.session.rollback()
    tests(review_id)
    path=MIGRATIONS/'versions'/'rbacprof20261209_b4_onboarding.py'
    spec=importlib.util.spec_from_file_location('b4_migration',path); mod=importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
    with db.engine.connect() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            try: mod.downgrade()
            except RuntimeError as exc: verify('preserved' in str(exc),'populated_downgrade_denied')
            else: raise AssertionError('populated_downgrade_denied')
print('B4_INTEGRATION=PASS:'+mode,flush=True)
