"""Prepare the *owned synthetic* PostgreSQL database using the exact B4 source.
No B4 assertion replay. This is the pre-retirement side of the B5 rehearsal.
Requires B2_CANDIDATE=verified B4 source, B5_CANDIDATE=isolated B5 source.
"""
import os
import json
from pathlib import Path
import hashlib
import sys

# The original harness supplies the real B4 app, seed and snapshot helpers.
# Do not execute its old main/test sequence. Runner locks all original bytes.
source = Path(os.environ['B2_CANDIDATE']) / 'backend/testing/rbac_profile/rehearse_b4.py'
raw = source.read_text(encoding='utf-8')
anchor = '\nwith app.app_context():\n'
assert raw.count(anchor) == 1
exec(compile(raw.split(anchor)[0], str(source), 'exec'))
assert mode == 'postgres'

def check(condition, name):
    if not condition:
        raise AssertionError(name)
    print('B5_CHECK=PASS:'+name,flush=True)


def load_retirement():
    path = Path(os.environ['B5_CANDIDATE']) / 'backend/migrations/versions/rbacprof20261209_b5_retire_other.py'
    spec=importlib.util.spec_from_file_location('b5_retirement',path)
    mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    return mod


def digest_all(conn):
    names=conn.exec_driver_sql("SELECT tablename FROM pg_tables WHERE schemaname='public' AND tablename<>'alembic_version' ORDER BY tablename").scalars().all()
    result={}
    for name in names:
        # Identifiers are quoted by the dialect, not interpolated from user data.
        quoted=conn.dialect.identifier_preparer.quote(name)
        h=hashlib.sha256(); n=0
        for row in conn.exec_driver_sql(f'SELECT to_jsonb(t)::text FROM public.{quoted} AS t ORDER BY to_jsonb(t)::text'):
            h.update(row[0].encode('utf-8')+b'\n');n+=1
        result[name]={'rows':n,'sha256':h.hexdigest()}
    return result


def blocked(mod, statement, label):
    db.session.rollback()
    with db.engine.connect() as conn:
        txn=conn.begin()
        try:
            if statement:conn.exec_driver_sql(statement)
            before=digest_all(conn)
            try:
                with Operations.context(MigrationContext.configure(conn)):mod.upgrade()
            except RuntimeError as exc:
                if 'blocked' not in str(exc) and 'dependencies' not in str(exc):raise
            else:raise AssertionError(label+' unexpectedly allowed')
            check(digest_all(conn)==before,label)
        finally:txn.rollback()

with app.app_context():
    check(not sa.inspect(db.engine).get_table_names(),'postgres_fresh_owned_database')
    upgrade(directory=str(MIGRATIONS),revision=HEAD)
    seed()
    mod=load_retirement()
    blocked(mod,None,'postgres_unreconciled_accounts_block_retirement')
    t=db.metadata.tables;u=t['users'];cm=t['clinic_memberships']
    db.session.execute(u.insert().values(id=8,email='synthetic-super@example.invalid',role=Role.SUPER_ADMIN,is_active=True))
    for table in ('users','staff'):
        db.session.execute(sa.text("SELECT setval(pg_get_serial_sequence(:table, 'id'), (SELECT max(id) FROM "+table+"), true)"), {'table':table})
    db.session.commit();app.config['RBAC_SUPPORT_PROFILE_ENABLED']=True
    claims={'role':'super_admin','token_version':0}
    supertoken=create_access_token(identity='8',additional_claims=claims)
    client=app.test_client()
    for uid in (2,5,7):
        version=current_version(uid);db.session.rollback()
        response=client.post(f'/api/v1/access-control/users/{uid}/support-transition',headers={'Authorization':'Bearer '+supertoken},json={'expected_token_version':version,'reason':'Synthetic B5 reviewed reconciliation'})
        db.session.rollback();db.session.expire_all()
        if response.status_code!=200:raise AssertionError(f'Synthetic conversion {uid}: HTTP {response.status_code}')
    check(count('support_role_conversions')==3 and db.session.execute(sa.select(sa.func.count()).select_from(u).where(u.c.role==Role.OTHER)).scalar_one()==0,'postgres_reviewed_conversion_before_retirement')
    check(db.session.execute(sa.select(sa.func.count()).select_from(cm).where(cm.c.role=='other')).scalar_one()==0,'postgres_legacy_memberships_reconciled')
    db.session.rollback()
    # Inactive unassigned accounts and residual legacy grant rows must block
    # independently. Temporary mutations occur only inside rolled-back fixture transactions.
    blocked(mod,"UPDATE public.users SET role='OTHER',is_active=false,clinic_id=NULL WHERE id=3",'postgres_inactive_unassigned_legacy_blocks')
    blocked(mod,"UPDATE public.clinic_memberships SET role='other',is_active=false WHERE user_id=3",'postgres_inactive_legacy_membership_blocks')
    blocked(mod,"UPDATE public.users SET role='SUPPORT_STAFF' WHERE id=3",'postgres_unreviewed_support_blocks')
    blocked(mod,"CREATE TABLE public.b5_unexpected_dependency (id integer, role public.role)",'postgres_unexpected_enum_dependency_blocks')
    with db.engine.connect() as conn:
        receipt=digest_all(conn)
    Path(os.environ['B5_SNAPSHOT']).write_text(json.dumps(receipt,sort_keys=True),encoding='utf-8')
    check(receipt['support_role_conversions']['rows']==3 and receipt['support_profile_reviews']['rows']>=1,'postgres_pre_retirement_history_locked')
