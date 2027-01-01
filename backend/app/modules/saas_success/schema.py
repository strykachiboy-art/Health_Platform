"""S3C private moderation lineage, organization ballots, surveys and reviewed SLA."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID


def register_tables(md):
    def uid(name='id',pk=False,nullable=False):return sa.Column(name,UUID(as_uuid=True),primary_key=pk,nullable=nullable)
    def actor(name='actor_id'):return sa.Column(name,sa.Integer,sa.ForeignKey('users.id'),nullable=False)
    def text(name,n,nullable=False):return sa.Column(name,sa.String(n),nullable=nullable)
    def stamp(name='created_at'):return sa.Column(name,sa.DateTime(timezone=True),nullable=False)
    def org(pk=True):return sa.Column('organization_id',UUID(as_uuid=True),sa.ForeignKey('hospital_organizations.id'),primary_key=pk,nullable=False)
    def revision(name='revision',pk=False):return sa.Column(name,sa.Integer,primary_key=pk,nullable=False)
    proposal=sa.Table('saas_success_proposals',md,uid(pk=True),org(False),uid('ticket_id'),actor(),text('title',100),text('summary',800),text('digest',64),stamp(),
        sa.ForeignKeyConstraint(['organization_id','ticket_id'],['saas_support_tickets.organization_id','saas_support_tickets.id'],name='fk_ssp_source'),
        sa.UniqueConstraint('organization_id','ticket_id',name='uq_ssp_source'))
    ideas=sa.Table('saas_success_ideas',md,uid(pk=True),text('title',100),text('summary',800),actor('approved_by'),stamp())
    decision=sa.Table('saas_success_decisions',md,sa.Column('proposal_id',UUID(as_uuid=True),sa.ForeignKey(proposal.c.id),primary_key=True),
        sa.Column('idea_id',UUID(as_uuid=True),sa.ForeignKey(ideas.c.id)),text('decision',16),actor('approved_by'),text('reason_ref',80),text('reviewed_digest',64),stamp(),
        sa.CheckConstraint("(decision = 'reject' AND idea_id IS NULL) OR (decision IN ('publish','merge') AND idea_id IS NOT NULL)",name='ck_ssd_decision'))
    revisions=sa.Table('saas_success_idea_revisions',md,sa.Column('idea_id',UUID(as_uuid=True),sa.ForeignKey(ideas.c.id),primary_key=True),revision(pk=True),text('status',20),text('release_note',300,True),actor('approved_by'),text('reason_ref',80),stamp(),
        sa.CheckConstraint("revision > 0 AND status IN ('under_review','planned','in_development','released','withdrawn') AND ((status = 'released' AND release_note IS NOT NULL) OR (status <> 'released' AND release_note IS NULL))",name='ck_ssir_state'))
    ballots=sa.Table('saas_success_ballots',md,org(),sa.Column('idea_id',UUID(as_uuid=True),sa.ForeignKey(ideas.c.id),primary_key=True),revision(),sa.Column('active',sa.Boolean,nullable=False),actor(),stamp('updated_at'),
        sa.CheckConstraint('revision > 0',name='ck_ssb_revision'))
    vote_events=sa.Table('saas_success_vote_events',md,org(),uid(pk=True),uid('idea_id'),actor(),revision('expected_revision'),revision(),sa.Column('active',sa.Boolean,nullable=False),stamp(),
        sa.ForeignKeyConstraint(['organization_id','idea_id'],['saas_success_ballots.organization_id','saas_success_ballots.idea_id'],name='fk_ssve_ballot'),
        sa.CheckConstraint('expected_revision >= 0 AND revision > 0',name='ck_ssve_revision'))
    surveys=sa.Table('saas_success_surveys',md,uid(pk=True),text('theme',24),actor('approved_by'),text('review_ref',80),stamp(),stamp('closes_at'),
        sa.CheckConstraint("theme IN ('onboarding','support','training','usability') AND closes_at > created_at",name='ck_sss_theme'))
    responses=sa.Table('saas_success_survey_responses',md,org(),sa.Column('survey_id',UUID(as_uuid=True),sa.ForeignKey(surveys.c.id),primary_key=True),actor(),uid('request_id'),sa.Column('rating',sa.Integer),sa.Column('declined',sa.Boolean,nullable=False),stamp(),
        sa.CheckConstraint("(declined = true AND rating IS NULL) OR (declined = false AND rating IS NOT NULL AND rating BETWEEN 1 AND 5)",name='ck_sssr_rating'),
        sa.UniqueConstraint('organization_id','request_id',name='uq_sssr_request'))
    slas=sa.Table('saas_success_sla_revisions',md,org(),revision(pk=True),uid('period_id'),revision('policy_revision'),
        sa.Column('response_minutes',sa.Integer,nullable=False),sa.Column('resolution_minutes',sa.Integer,nullable=False),actor('approved_by'),text('review_ref',80),stamp(),
        sa.ForeignKeyConstraint(['organization_id','period_id'],['saas_usage_periods.organization_id','saas_usage_periods.id'],name='fk_sssla_period'),
        sa.ForeignKeyConstraint(['organization_id','policy_revision'],['saas_entitlement_revisions.organization_id','saas_entitlement_revisions.revision'],name='fk_sssla_policy'),
        sa.CheckConstraint('revision > 0 AND response_minutes > 0 AND resolution_minutes >= response_minutes',name='ck_sssla_limits'))
    return proposal,ideas,decision,revisions,ballots,vote_events,surveys,responses,slas
