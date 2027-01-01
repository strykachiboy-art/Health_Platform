"""Immutable optional-resource budgets, bound to a reviewed commercial period."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID


def register_tables(md):
    budgets=sa.Table('saas_management_budgets',md,
        sa.Column('organization_id',UUID(as_uuid=True),sa.ForeignKey('hospital_organizations.id'),primary_key=True),
        sa.Column('period_id',UUID(as_uuid=True),primary_key=True),
        sa.Column('resource',sa.String(24),primary_key=True),
        sa.Column('revision',sa.Integer,primary_key=True,autoincrement=False),
        sa.Column('operation_id',UUID(as_uuid=True),nullable=False),
        sa.Column('limit_units',sa.BigInteger,nullable=False),
        sa.Column('warning_percent',sa.Integer,nullable=False),
        sa.Column('actor_id',sa.Integer,sa.ForeignKey('users.id'),nullable=False),
        sa.Column('review_ref',sa.String(80),nullable=False),
        sa.Column('created_at',sa.DateTime(timezone=True),nullable=False),
        sa.ForeignKeyConstraint(['organization_id','period_id'],['saas_usage_periods.organization_id','saas_usage_periods.id'],name='fk_sm_budget_period'),
        sa.UniqueConstraint('organization_id','operation_id',name='uq_sm_budget_operation'),
        sa.CheckConstraint("resource IN ('ai_credits','message_units','storage_bytes','integration_requests') AND revision > 0 AND limit_units >= 0 AND warning_percent BETWEEN 1 AND 100",name='ck_sm_budget_values'))
    return (budgets,)
