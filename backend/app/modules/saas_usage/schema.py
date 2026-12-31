"""S2C tenant resource subledger. No PHI, provider secrets or patient billing."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID


def register_tables(md):
    def org():
        return sa.Column('organization_id', UUID(as_uuid=True), sa.ForeignKey('hospital_organizations.id'), primary_key=True)
    def uid(name='id', pk=True):
        return sa.Column(name, UUID(as_uuid=True), primary_key=pk, nullable=False)
    def txt(name, n, nullable=False):
        return sa.Column(name, sa.String(n), nullable=nullable)
    def qty(name):
        return sa.Column(name, sa.BigInteger, nullable=False)
    def actor():
        return sa.Column('actor_id', sa.Integer, sa.ForeignKey('users.id'), nullable=False)
    def ts():
        return sa.Column('created_at', sa.DateTime(timezone=True), nullable=False)
    def period_fk(name):
        return sa.ForeignKeyConstraint(['organization_id','period_id'], ['saas_usage_periods.organization_id','saas_usage_periods.id'], name=name)
    def quote_fk(name):
        return sa.ForeignKeyConstraint(['organization_id','quote_id'], ['saas_commercial_receipts.organization_id','saas_commercial_receipts.id'], name=name)
    def site_fk(name):
        return sa.ForeignKeyConstraint(['clinic_id','organization_id'], ['clinics.id','clinics.organization_id'], name=name)

    periods = sa.Table('saas_usage_periods', md, org(), uid(),
        sa.Column('policy_revision',sa.Integer,nullable=False), sa.Column('starts_on',sa.Date,nullable=False),
        sa.Column('ends_on',sa.Date,nullable=False), sa.Column('grace_until',sa.Date,nullable=False),
        txt('state',16), sa.Column('revision',sa.Integer,nullable=False),
        sa.Column('limits',sa.JSON,nullable=False), sa.Column('features',sa.JSON,nullable=False),
        qty('per_user_ai_limit'), sa.Column('ai_feature_limits',sa.JSON,nullable=False), qty('provider_cost_limit_minor'), txt('provider_currency',3),
        txt('terms_ref',80), actor(), ts(),
        sa.ForeignKeyConstraint(['organization_id','policy_revision'],['saas_entitlement_revisions.organization_id','saas_entitlement_revisions.revision'],name='fk_su_period_policy'),
        sa.UniqueConstraint('organization_id','starts_on',name='uq_su_period_start'),
        sa.CheckConstraint("ends_on > starts_on AND grace_until >= ends_on AND revision > 0 AND per_user_ai_limit >= 0 AND provider_cost_limit_minor >= 0 AND state IN ('trial','active','suspended','cancelled')",name='ck_su_period'))
    links = sa.Table('saas_usage_period_receipts',md,org(),uid('quote_id'),uid('period_id',False),
        txt('currency',3),period_fk('fk_su_link_period'),quote_fk('fk_su_link_quote'),
        sa.UniqueConstraint('organization_id','period_id','currency',name='uq_su_period_currency'))
    grants = sa.Table('saas_usage_paid_grants',md,org(),uid('quote_id'),uid('period_id',False),
        txt('resource',24),qty('units'),actor(),ts(),period_fk('fk_su_grant_period'),quote_fk('fk_su_grant_quote'),
        sa.CheckConstraint("units > 0 AND resource IN ('ai_credits','message_units','storage_bytes','integration_requests')",name='ck_su_paid_grant'))
    allocations = sa.Table('saas_usage_allocations',md,org(),uid('period_id'),
        sa.Column('clinic_id',sa.Integer,primary_key=True,autoincrement=False),
        sa.Column('resource',sa.String(24),primary_key=True),qty('units'),sa.Column('revision',sa.Integer,nullable=False),
        period_fk('fk_su_alloc_period'),site_fk('fk_su_alloc_site'),
        sa.CheckConstraint("units >= 0 AND revision > 0 AND resource IN ('ai_credits','message_units','storage_bytes','integration_requests')",name='ck_su_allocation'))
    operations = sa.Table('saas_usage_operations',md,org(),uid(),uid('period_id',False),
        sa.Column('clinic_id',sa.Integer,nullable=False),actor(),txt('resource',24),txt('feature',80),
        txt('fingerprint',64),qty('reserved_units'),qty('settled_units'),qty('reserved_cost_minor'),
        qty('settled_cost_minor'),txt('status',16),txt('result_ref',80,True),
        period_fk('fk_su_op_period'),site_fk('fk_su_op_site'),ts(),
        sa.CheckConstraint("resource IN ('ai_credits','message_units','integration_requests') AND reserved_units > 0 AND settled_units >= 0 AND settled_units <= reserved_units AND reserved_cost_minor >= 0 AND settled_cost_minor >= 0 AND settled_cost_minor <= reserved_cost_minor AND status IN ('reserved','settled','released','ambiguous')",name='ck_su_operation'))
    events = sa.Table('saas_usage_events',md,org(),uid(),uid('period_id',False),
        actor(),txt('kind',32),txt('reference',80),sa.Column('details',sa.JSON,nullable=False),ts(),
        period_fk('fk_su_event_period'))
    sa.Index('ix_su_ops_period_site_resource',operations.c.organization_id,operations.c.period_id,operations.c.clinic_id,operations.c.resource)
    sa.Index('ix_su_events_period',events.c.organization_id,events.c.period_id,events.c.created_at)
    return periods,links,grants,allocations,operations,events
