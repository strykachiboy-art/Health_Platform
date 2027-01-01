"""Staged customer commercial export, reviewed retention and offboarding."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID


def register_tables(md):
    def org():
        return sa.Column('organization_id',UUID(as_uuid=True),sa.ForeignKey('hospital_organizations.id'),primary_key=True)
    def ident(name='id',pk=True):
        return sa.Column(name,UUID(as_uuid=True),primary_key=pk,nullable=False)
    def actor(name,nullable=False):
        return sa.Column(name,sa.Integer,sa.ForeignKey('users.id'),nullable=nullable)
    def stamp(name,nullable=False):
        return sa.Column(name,sa.DateTime(timezone=True),nullable=nullable)
    def text(name,n,nullable=False):
        return sa.Column(name,sa.String(n),nullable=nullable)
    def rev():
        return sa.Column('revision',sa.Integer,primary_key=True,autoincrement=False)
    def retention_fk(name):
        return sa.ForeignKeyConstraint(['organization_id','retention_revision'],['saas_lifecycle_retention.organization_id','saas_lifecycle_retention.revision'],name=name)
    policy=sa.Table('saas_lifecycle_retention',md,org(),rev(),ident('operation_id',False),actor('actor_id'),
        stamp('created_at'),text('review_ref',80),sa.Column('region_version',sa.Integer,nullable=False),
        sa.Column('access_hours',sa.Integer,nullable=False),sa.Column('retention_days',sa.Integer,nullable=False),
        sa.Column('legal_hold',sa.Boolean,nullable=False),
        sa.UniqueConstraint('organization_id','operation_id',name='uq_sl_retention_op'),
        sa.CheckConstraint('revision > 0 AND region_version > 0 AND access_hours BETWEEN 1 AND 72 AND retention_days BETWEEN 1 AND 3650 AND retention_days * 24 >= access_hours',name='ck_sl_retention_values'))
    exports=sa.Table('saas_lifecycle_exports',md,org(),ident(),actor('requester_id'),
        sa.Column('requester_generation',sa.Integer,nullable=False),sa.Column('retention_revision',sa.Integer,nullable=False),
        sa.Column('region_version',sa.Integer,nullable=False),text('digest',64),sa.Column('byte_count',sa.Integer,nullable=False),
        sa.Column('ciphertext',sa.LargeBinary,nullable=False),stamp('created_at'),stamp('expires_at'),stamp('retain_until'),
        actor('approved_by',True),sa.Column('approver_generation',sa.Integer),stamp('approved_at',True),
        text('approval_ref',80,True),stamp('released_at',True),actor('withdrawn_by',True),stamp('withdrawn_at',True),
        retention_fk('fk_sl_export_retention'),
        sa.ForeignKeyConstraint(['organization_id','requester_id'],['tenant_memberships.organization_id','tenant_memberships.user_id'],name='fk_sl_export_requester'),
        sa.CheckConstraint('byte_count > 0 AND byte_count <= 262144 AND expires_at > created_at AND retain_until >= expires_at AND requester_generation >= 0',name='ck_sl_export_bounds'),
        sa.CheckConstraint('(approved_by IS NULL AND approver_generation IS NULL AND approved_at IS NULL AND approval_ref IS NULL) OR (approved_by IS NOT NULL AND approver_generation >= 0 AND approved_at IS NOT NULL AND approval_ref IS NOT NULL AND approved_by <> requester_id)',name='ck_sl_export_approval'),
        sa.CheckConstraint('(withdrawn_by IS NULL AND withdrawn_at IS NULL) OR (withdrawn_by IS NOT NULL AND withdrawn_at IS NOT NULL)',name='ck_sl_export_withdrawal'),
        sa.CheckConstraint('released_at IS NULL OR approved_at IS NOT NULL',name='ck_sl_export_release'))
    offboard=sa.Table('saas_lifecycle_offboarding',md,org(),rev(),ident('operation_id',False),ident('request_id',False),
        ident('export_id',False),text('export_digest',64),actor('requester_id'),sa.Column('requester_generation',sa.Integer,nullable=False),
        sa.Column('retention_revision',sa.Integer,nullable=False),actor('actor_id'),text('state',24),text('request_digest',64),
        text('continuity_ref',80),text('reason_ref',80),stamp('created_at'),
        sa.UniqueConstraint('organization_id','operation_id',name='uq_sl_offboarding_op'),
        sa.ForeignKeyConstraint(['organization_id','export_id'],['saas_lifecycle_exports.organization_id','saas_lifecycle_exports.id'],name='fk_sl_offboarding_export'),
        retention_fk('fk_sl_offboarding_retention'),
        sa.CheckConstraint("revision > 0 AND state IN ('requested','frozen','withdrawn','released') AND requester_generation >= 0",name='ck_sl_offboarding_state'))
    return policy,exports,offboard
