"""S3B bounded support ciphertext and private inbox metadata."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID


def register_tables(md):
    def org():return sa.Column('organization_id',UUID(as_uuid=True),primary_key=True)
    def ticket():return sa.Column('ticket_id',UUID(as_uuid=True),primary_key=True)
    def ident():return sa.Column('id',UUID(as_uuid=True),primary_key=True)
    def time(name,nullable=False):return sa.Column(name,sa.DateTime(timezone=True),nullable=nullable)
    def fk(name):return sa.ForeignKeyConstraint(['organization_id','ticket_id'],['saas_support_tickets.organization_id','saas_support_tickets.id'],name=name)
    a=sa.Table('saas_support_attachments',md,org(),ticket(),ident(),
        sa.Column('uploader_id',sa.Integer,sa.ForeignKey('users.id'),nullable=False),
        sa.Column('side',sa.String(12),nullable=False),sa.Column('mime',sa.String(32),nullable=False),
        sa.Column('size',sa.Integer,nullable=False),sa.Column('ciphertext',sa.LargeBinary,nullable=False),
        time('created_at'),time('expires_at'),time('withdrawn_at',True),fk('fk_ssa_ticket'),
        sa.CheckConstraint("side IN ('customer','provider') AND mime IN ('text/plain','image/png') AND size > 0 AND size <= 262144 AND expires_at > created_at",name='ck_ssa_metadata'))
    n=sa.Table('saas_support_notices',md,org(),ticket(),ident(),
        sa.Column('recipient_id',sa.Integer,sa.ForeignKey('users.id'),primary_key=True),
        sa.Column('side',sa.String(12),nullable=False),
        sa.Column('assignment_grant_id',UUID(as_uuid=True)),sa.Column('native_notification_id',sa.Integer,sa.ForeignKey('notifications.id')),
        time('created_at'),time('read_at',True),fk('fk_ssn_ticket'),
        sa.ForeignKeyConstraint(['organization_id','assignment_grant_id'],['saas_provider_grants.organization_id','saas_provider_grants.id'],name='fk_ssn_grant'),
        sa.CheckConstraint("(side = 'customer' AND assignment_grant_id IS NULL) OR (side = 'provider' AND assignment_grant_id IS NOT NULL AND native_notification_id IS NULL)",name='ck_ssn_scope'))
    sa.Index('ix_ssn_inbox',n.c.organization_id,n.c.recipient_id,n.c.side,n.c.created_at)
    return a,n
