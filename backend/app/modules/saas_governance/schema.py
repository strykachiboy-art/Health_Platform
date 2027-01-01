"""Staged customer governance and native-currency discretionary spending caps."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID


def register_tables(md):
    def org():
        return sa.Column('organization_id',UUID(as_uuid=True),sa.ForeignKey('hospital_organizations.id'),primary_key=True)
    def operation(pk=False):
        return sa.Column('operation_id',UUID(as_uuid=True),primary_key=pk,nullable=False)
    def actor():
        return sa.Column('actor_id',sa.Integer,sa.ForeignKey('users.id'),nullable=False)
    def stamp():
        return sa.Column('created_at',sa.DateTime(timezone=True),nullable=False)
    def ref():
        return sa.Column('review_ref',sa.String(80),nullable=False)
    cap=sa.Table('saas_governance_spend_caps',md,org(),
        sa.Column('period_id',UUID(as_uuid=True),primary_key=True),
        sa.Column('currency',sa.String(3),primary_key=True),
        sa.Column('revision',sa.Integer,primary_key=True,autoincrement=False),operation(),actor(),ref(),stamp(),
        sa.Column('minor_digits',sa.Integer,nullable=False),
        sa.Column('limit_minor',sa.BigInteger,nullable=False),
        sa.Column('warning_percent',sa.Integer,nullable=False),
        sa.ForeignKeyConstraint(['organization_id','period_id'],['saas_usage_periods.organization_id','saas_usage_periods.id'],name='fk_sg_cap_period'),
        sa.UniqueConstraint('organization_id','operation_id',name='uq_sg_cap_operation'),
        sa.CheckConstraint('revision > 0 AND limit_minor >= 0 AND minor_digits BETWEEN 0 AND 4 AND warning_percent BETWEEN 1 AND 100',name='ck_sg_cap_values'))
    decisions=sa.Table('saas_governance_member_decisions',md,org(),operation(True),actor(),ref(),stamp(),
        sa.Column('target_id',sa.Integer,nullable=False),sa.Column('before_role',sa.String(32),nullable=False),
        sa.Column('after_role',sa.String(32),nullable=False),sa.Column('before_generation',sa.Integer,nullable=False),
        sa.Column('after_generation',sa.Integer,nullable=False),
        sa.ForeignKeyConstraint(['organization_id','target_id'],['tenant_memberships.organization_id','tenant_memberships.user_id'],name='fk_sg_member_target'),
        sa.CheckConstraint("before_role IN ('member','billing_admin') AND after_role IN ('member','billing_admin') AND before_role <> after_role AND after_generation = before_generation + 1",name='ck_sg_member_roles'))
    return cap,decisions
