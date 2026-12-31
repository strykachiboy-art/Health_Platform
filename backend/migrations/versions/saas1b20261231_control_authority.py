"""Add staged SaaS buyer, regional identity and private support control plane."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID

def register_tables(md):
    def org():
        return sa.Column('organization_id', UUID(as_uuid=True), sa.ForeignKey('hospital_organizations.id'), primary_key=True)
    def ident():
        return sa.Column('id', UUID(as_uuid=True), primary_key=True)
    def user(name):
        return sa.Column(name, sa.Integer, sa.ForeignKey('users.id'), nullable=False)
    def stamp(name):
        return sa.Column(name, sa.DateTime(timezone=True), nullable=False)
    def site_fk(name):
        return sa.ForeignKeyConstraint(['clinic_id','organization_id'], ['clinics.id','clinics.organization_id'], name=name)
    def grant_fields():
        return [user('user_id'), user('verified_by'), sa.Column('user_version', sa.Integer, nullable=False),
                sa.Column('verification_ref', sa.String(80), nullable=False), stamp('created_at'), stamp('expires_at'),
                sa.Column('revoked_at',sa.DateTime(timezone=True)), sa.Column('revoked_by',sa.Integer,sa.ForeignKey('users.id'))]
    def grant_checks(prefix):
        return [sa.CheckConstraint('user_id <> verified_by',name='ck_'+prefix+'_no_self'),
                sa.CheckConstraint('user_version >= 0 AND expires_at > created_at',name='ck_'+prefix+'_expiry'),
                sa.CheckConstraint('(revoked_at IS NULL AND revoked_by IS NULL) OR (revoked_at IS NOT NULL AND revoked_by IS NOT NULL)',name='ck_'+prefix+'_revoke')]
    sa.Table('saas_region_profiles',md,org(),sa.Column('legal_name',sa.String(150),nullable=False),
        sa.Column('legal_country',sa.String(2),nullable=False),sa.Column('business_address',sa.String(250),nullable=False),
        sa.Column('verification_ref',sa.String(80),nullable=False),user('verified_by'),stamp('verified_at'),
        sa.Column('version',sa.Integer,nullable=False),sa.CheckConstraint('version > 0',name='ck_saas_region_version'))
    sa.Table('saas_site_regions',md,org(),sa.Column('clinic_id',sa.Integer,primary_key=True),
        sa.Column('physical_country',sa.String(2),nullable=False),sa.Column('verification_ref',sa.String(80),nullable=False),
        user('verified_by'),stamp('verified_at'),sa.Column('version',sa.Integer,nullable=False),
        site_fk('fk_saas_site_region_owner'),sa.CheckConstraint('version > 0',name='ck_saas_site_region_version'))
    sa.Table('saas_buyer_grants',md,org(),ident(),*grant_fields(),
        sa.Column('clinic_id',sa.Integer),sa.Column('membership_role',sa.String(32),nullable=False),
        sa.Column('clinical_role',sa.String(32),nullable=False),
        sa.Column('action',sa.String(32),nullable=False),sa.Column('currency',sa.String(3),nullable=False),
        sa.Column('maximum_minor',sa.BigInteger,nullable=False),
        sa.Column('region_version',sa.Integer,nullable=False),sa.Column('site_region_version',sa.Integer),
        site_fk('fk_saas_buyer_site_owner'),
        sa.ForeignKeyConstraint(['organization_id','user_id'],['tenant_memberships.organization_id','tenant_memberships.user_id'],name='fk_saas_buyer_member'),
        sa.CheckConstraint("action IN ('subscription','expansion','usage_purchase')",name='ck_saas_buyer_action'),
        sa.CheckConstraint("maximum_minor > 0 AND region_version > 0",name='ck_saas_buyer_limit'),
        sa.CheckConstraint("(clinic_id IS NULL AND site_region_version IS NULL AND membership_role IN ('organization_admin','billing_admin')) OR (clinic_id IS NOT NULL AND site_region_version > 0 AND clinical_role = 'admin')",name='ck_saas_buyer_scope'),
        *grant_checks('saas_buyer'))
    sa.Table('saas_provider_grants',md,org(),ident(),*grant_fields(),
        sa.Column('provider_role',sa.String(32),nullable=False),
        sa.CheckConstraint("provider_role IN ('commercial_admin','support_officer','account_manager','incident_officer')",name='ck_saas_provider_role'),
        *grant_checks('saas_provider'))
    sa.Table('saas_support_tickets',md,org(),ident(),sa.Column('request_id',UUID(as_uuid=True),nullable=False),sa.Column('clinic_id',sa.Integer),user('created_by'),
        sa.UniqueConstraint('organization_id','created_by','request_id',name='uq_saas_ticket_request_actor'),
        sa.Column('category',sa.String(32),nullable=False),sa.Column('subject',sa.String(160),nullable=False),
        sa.Column('description',sa.String(2000),nullable=False),sa.Column('confidential',sa.Boolean,nullable=False),
        sa.Column('status',sa.String(20),nullable=False),stamp('created_at'),
        site_fk('fk_saas_ticket_site_owner'),
        sa.ForeignKeyConstraint(['organization_id','created_by'],['tenant_memberships.organization_id','tenant_memberships.user_id'],name='fk_saas_ticket_member'),
        sa.CheckConstraint("category IN ('feedback','feature','bug','technical','billing','training','security_safety')",name='ck_saas_ticket_category'),
        sa.CheckConstraint("(category = 'security_safety' AND confidential = true) OR (category <> 'security_safety' AND confidential = false)",name='ck_saas_ticket_confidential'),
        sa.CheckConstraint("status = 'acknowledged'",name='ck_saas_ticket_s1_status'))
    sa.Table('saas_control_audit',md,sa.Column('id',sa.BigInteger().with_variant(sa.Integer,'sqlite'),primary_key=True,autoincrement=True),
        sa.Column('organization_id',UUID(as_uuid=True),sa.ForeignKey('hospital_organizations.id'),nullable=False),
        user('actor_id'),sa.Column('event',sa.String(48),nullable=False),sa.Column('subject_ref',sa.String(80),nullable=False),
        stamp('created_at'))
    for n,cols in [('saas_buyer_grants',('organization_id','user_id')),('saas_provider_grants',('organization_id','user_id')),
                   ('saas_support_tickets',('organization_id','clinic_id','created_at')),('saas_control_audit',('organization_id','created_at'))]:
        sa.Index('ix_'+n+'_scope',*[md.tables[n].c[c] for c in cols])
    return tuple(md.tables[n] for n in ('saas_region_profiles','saas_site_regions','saas_buyer_grants','saas_provider_grants','saas_support_tickets','saas_control_audit'))

from alembic import op
revision = 'saas1b20261231'
down_revision = 'rad01sc20261216'
branch_labels = None
depends_on = None

def upgrade():
    conn=op.get_bind()
    if conn.dialect.name != 'postgresql':
        raise RuntimeError('S1-B migration requires PostgreSQL')
    md=sa.MetaData()
    # Explicit existing FK targets; no DDL on the predecessor tables.
    for name in ('hospital_organizations','users','clinics','tenant_memberships'):
        sa.Table(name,md,autoload_with=conn,resolve_fks=False)
    for table in register_tables(md):
        table.create(conn,checkfirst=False)

def downgrade():
    raise RuntimeError('S1-B forward-only: commercial/support verification and audit records must be preserved')
