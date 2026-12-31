"""S3A private support lifecycle; existing ticket submission is canonical."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID


def register_tables(md):
    def org():
        return sa.Column('organization_id', UUID(as_uuid=True), primary_key=True)
    def ticket(pk=False):
        return sa.Column('ticket_id', UUID(as_uuid=True), primary_key=pk, nullable=False)
    def fk(name):
        return sa.ForeignKeyConstraint(['organization_id','ticket_id'],
            ['saas_support_tickets.organization_id','saas_support_tickets.id'],name=name)
    def stamp(name):
        return sa.Column(name,sa.DateTime(timezone=True),nullable=False)
    state=sa.Table('saas_support_case_states',md,org(),ticket(True),
        sa.Column('revision',sa.Integer,nullable=False),sa.Column('status',sa.String(24),nullable=False),
        sa.Column('priority',sa.String(16),nullable=False),
        sa.Column('assignee_id',sa.Integer,sa.ForeignKey('users.id'),nullable=False),
        sa.Column('assignment_grant_id',UUID(as_uuid=True),nullable=False),stamp('updated_at'),fk('fk_ss_state_ticket'),
        sa.ForeignKeyConstraint(['organization_id','assignment_grant_id'],['saas_provider_grants.organization_id','saas_provider_grants.id'],name='fk_ss_state_grant'),
        sa.CheckConstraint("revision > 0 AND status IN ('assigned','investigating','resolved','confirmed','closed','reopened') AND priority IN ('normal','high','urgent')",name='ck_ss_state'))
    events=sa.Table('saas_support_case_events',md,org(),ticket(True),
        sa.Column('id',UUID(as_uuid=True),primary_key=True),
        sa.Column('seq',sa.Integer,nullable=False),sa.Column('actor_id',sa.Integer,sa.ForeignKey('users.id'),nullable=False),
        sa.Column('side',sa.String(12),nullable=False),sa.Column('kind',sa.String(24),nullable=False),
        sa.Column('visibility',sa.String(12),nullable=False),sa.Column('body',sa.String(2000)),
        sa.Column('fingerprint',sa.String(64),nullable=False),sa.Column('status',sa.String(24),nullable=False),
        sa.Column('revision',sa.Integer,nullable=False),sa.Column('rating',sa.Integer),
        sa.Column('assignment_user_id',sa.Integer,sa.ForeignKey('users.id')),
        sa.Column('assignment_grant_id',UUID(as_uuid=True)),sa.Column('reason_ref',sa.String(80)),
        sa.Column('assignment_priority',sa.String(16)),stamp('created_at'),fk('fk_ss_event_ticket'),
        sa.ForeignKeyConstraint(['organization_id','assignment_grant_id'],['saas_provider_grants.organization_id','saas_provider_grants.id'],name='fk_ss_event_grant'),
        sa.UniqueConstraint('organization_id','ticket_id','seq',name='uq_ss_event_seq'),
        sa.CheckConstraint("seq > 0 AND revision >= 0 AND side IN ('customer','provider','owner') AND visibility IN ('customer','internal') AND (rating IS NULL OR rating BETWEEN 1 AND 5)",name='ck_ss_event'))
    sa.Index('ix_ss_case_events_visibility',events.c.organization_id,events.c.ticket_id,events.c.visibility,events.c.seq)
    return state,events
