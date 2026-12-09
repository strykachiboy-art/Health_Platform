"""Retire the legacy system role only after reviewed reconciliation; no row rewrites.

Run after B4 reconciliation and after stopping old application writers. The
migration intentionally rejects any remaining legacy role, including inactive
users and inactive grants. It preserves historical audit and review content.
"""
from alembic import op
import sqlalchemy as sa

revision = 'rbacprof20261209b5'
down_revision = 'rbacprof20261209b4'
branch_labels = None
depends_on = None

LABELS = ('SUPER_ADMIN','ADMIN','DOCTOR','NURSE','PATIENT','PHARMACIST',
          'LAB_TECHNICIAN','RECEPTIONIST','ACCOUNTANT','PARAMEDIC','EMT',
          'DRIVER','AMBULANCE_DISPATCHER','AMBULANCE_COORDINATOR','SUPPORT_STAFF')
UPPER = ','.join("'%s'" % x for x in LABELS)
LOWER = ','.join("'%s'" % x.lower() for x in LABELS)


def upgrade():
    conn = op.get_bind()
    dialect = conn.dialect.name
    if dialect not in ('postgresql', 'sqlite'):
        raise RuntimeError('Unsupported role retirement database')
    # PostgreSQL locks exclude concurrent writers and prevent a check/DDL race.
    if dialect == 'postgresql':
        conn.exec_driver_sql('LOCK TABLE public.users, public.clinic_memberships IN ACCESS EXCLUSIVE MODE')
    users = 'public.users' if dialect == 'postgresql' else 'users'
    members = 'public.clinic_memberships' if dialect == 'postgresql' else 'clinic_memberships'
    for table, allowed in ((users, UPPER),(members, LOWER)):
        count = conn.exec_driver_sql(f'SELECT count(*) FROM {table} WHERE role IS NULL OR CAST(role AS TEXT) NOT IN ({allowed})').scalar_one()
        if count:
            raise RuntimeError('Role retirement blocked: unreconciled account or membership roles in ' + table)
    # Manual relabeling is not reviewed reconciliation. B3/B4 receipts
    # must bind each support account to its current clinic and identity.
    prefix='public.' if dialect=='postgresql' else ''
    missing=conn.exec_driver_sql(f'''SELECT count(*) FROM {users} u
        WHERE CAST(u.role AS TEXT)='SUPPORT_STAFF' AND NOT (
            EXISTS (SELECT 1 FROM {prefix}support_role_conversions r
                WHERE r.user_id=u.id AND r.clinic_id=u.clinic_id AND r.converted_version<=u.token_version)
            OR EXISTS (SELECT 1 FROM {prefix}support_role_onboardings r
                WHERE r.user_id=u.id AND r.clinic_id=u.clinic_id))''').scalar_one()
    if missing:
        raise RuntimeError('Role retirement blocked: support account lacks reviewed receipt')
    if dialect == 'postgresql':
        # Do not silently rewrite other tables, drop defaults, or CASCADE away
        # dependent objects. Unexpected enum users or dependencies block DDL.
        labels = conn.exec_driver_sql("SELECT e.enumlabel FROM pg_enum e JOIN pg_type t ON t.oid=e.enumtypid JOIN pg_namespace n ON n.oid=t.typnamespace WHERE n.nspname='public' AND t.typname='role' ORDER BY e.enumsortorder").scalars().all()
        if set(labels) != set(LABELS) | {'OTHER'} or len(labels) != 16:
            raise RuntimeError('Unexpected PostgreSQL role enum labels')
        columns = conn.exec_driver_sql("""SELECT n.nspname,c.relname,a.attname
            FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid
            JOIN pg_namespace n ON n.oid=c.relnamespace
            WHERE a.atttypid='public.role'::regtype AND a.attnum>0 AND NOT a.attisdropped
              AND c.relkind IN ('r','p','v','m','f','c')
            ORDER BY 1,2,3""").all()
        if [tuple(r) for r in columns] != [('public','users','role')]:
            raise RuntimeError('Unexpected PostgreSQL role enum column dependencies')
        default = conn.exec_driver_sql("SELECT column_default FROM information_schema.columns WHERE table_schema='public' AND table_name='users' AND column_name='role'").scalar_one()
        if default is not None:
            raise RuntimeError('Unexpected users.role server default')
        conn.exec_driver_sql('ALTER TYPE public.role RENAME TO role_b5_retired')
        ordered = ','.join("'%s'" % x for x in labels if x != 'OTHER')
        conn.exec_driver_sql(f'CREATE TYPE public.role AS ENUM ({ordered})')
        conn.exec_driver_sql('ALTER TABLE public.users ALTER COLUMN role TYPE public.role USING role::text::public.role')
        conn.exec_driver_sql('DROP TYPE public.role_b5_retired RESTRICT')
        op.create_check_constraint('ck_clinic_memberships_permanent_role','clinic_memberships',f'role IN ({LOWER})',schema='public')
    else:
        # SQLite has no native enum. Avoid a destructive parent-table rebuild:
        # install insert/update guards on existing databases. Fresh model schema
        # uses check constraints. Execute SQLite migrations in an exclusive
        # maintenance transaction with old writers stopped.
        for table, allowed in (('users', UPPER),('clinic_memberships', LOWER)):
            for event in ('INSERT','UPDATE OF role'):
                suffix = 'insert' if event == 'INSERT' else 'update'
                conn.exec_driver_sql(f"CREATE TRIGGER b5_{table}_role_{suffix} BEFORE {event} ON {table} WHEN NEW.role IS NULL OR NEW.role NOT IN ({allowed}) BEGIN SELECT RAISE(ABORT, 'Invalid permanent role'); END")


def downgrade():
    raise RuntimeError('Permanent role retirement is irreversible; restore verified pre-migration backup only under reviewed recovery')
