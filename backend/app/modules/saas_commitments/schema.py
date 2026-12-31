"""Staged commercial commitments: no patient billing or clinical grant."""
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
    def string(name,n,nullable=False):
        return sa.Column(name,sa.String(n),nullable=nullable)
    def fk(name,field,target):
        return sa.ForeignKeyConstraint(['organization_id',field],[target+'.organization_id',target+'.id'],name=name)
    requests=sa.Table('saas_commercial_requests',md,org(),ident(),actor('requested_by'),string('kind',20),
        sa.Column('details',sa.JSON,nullable=False),stamp('created_at'),
        sa.CheckConstraint("kind IN ('subscription','expansion','usage_purchase')",name='ck_saas_request_kind'))
    quotes=sa.Table('saas_commercial_quotes',md,org(),ident(),ident('request_id',False),actor('made_by'),
        sa.Column('policy_revision',sa.Integer,nullable=False),string('currency',3),sa.Column('minor_digits',sa.Integer,nullable=False),
        sa.Column('due_minor',sa.BigInteger,nullable=False),sa.Column('commitment_minor',sa.BigInteger,nullable=False),
        sa.Column('snapshot',sa.JSON,nullable=False),string('digest',64),stamp('expires_at'),stamp('created_at'),
        fk('fk_saas_quote_request','request_id',requests.name),
        sa.ForeignKeyConstraint(['organization_id','policy_revision'],['saas_entitlement_revisions.organization_id','saas_entitlement_revisions.revision'],name='fk_saas_quote_policy'),
        sa.UniqueConstraint('organization_id','request_id',name='uq_saas_quote_request'),
        sa.CheckConstraint('due_minor > 0 AND commitment_minor >= due_minor AND minor_digits BETWEEN 0 AND 4 AND expires_at > created_at',name='ck_saas_quote_amount'))
    commitments=sa.Table('saas_commercial_commitments',md,org(),ident(),string('status',24),
        sa.Column('grant_id',UUID(as_uuid=True)),actor('buyer_id',True),actor('approved_by',True),sa.Column('provider_version',sa.Integer),
        stamp('customer_at',True),stamp('provider_at',True),string('provider_ref',80,True),stamp('reserved_until',True),
        string('checkout_ref',64,True),string('merchant_ref',80,True),string('payment_transaction',120,True),
        string('reconciliation_code',48,True),stamp('updated_at'),
        fk('fk_saas_commitment_quote','id',quotes.name),
        fk('fk_saas_commitment_grant','grant_id','saas_buyer_grants'),
        sa.UniqueConstraint('checkout_ref',name='uq_saas_checkout_reference'),
        sa.UniqueConstraint('merchant_ref','payment_transaction',name='uq_saas_payment_transaction'),
        sa.CheckConstraint("status IN ('quoted','customer_approved','reserved','checkout','payment_failed','paid','fulfilled','cancelled','rejected','expired','reconcile','refunded','refund_review')",name='ck_saas_commitment_status'))
    events=sa.Table('saas_commercial_events',md,org(),ident(),ident('quote_id',False),string('merchant_ref',80),
        string('event_key',160),string('transaction_ref',120),string('kind',24),string('digest',64),
        sa.Column('amount_minor',sa.BigInteger,nullable=False),string('currency',3),stamp('received_at'),string('outcome',48),
        fk('fk_saas_event_quote','quote_id',quotes.name),
        sa.UniqueConstraint('merchant_ref','event_key',name='uq_saas_event_identity'),
        sa.CheckConstraint("kind IN ('paid','failed','refunded') AND amount_minor > 0",name='ck_saas_event_kind'))
    receipts=sa.Table('saas_commercial_receipts',md,org(),ident(),string('kind',20),actor('fulfilled_by'),
        sa.Column('clinic_id',sa.Integer),string('readiness_ref',80),sa.Column('details',sa.JSON,nullable=False),stamp('fulfilled_at'),
        fk('fk_saas_receipt_quote','id',quotes.name),
        sa.ForeignKeyConstraint(['clinic_id','organization_id'],['clinics.id','clinics.organization_id'],name='fk_saas_receipt_site'),
        sa.UniqueConstraint('clinic_id',name='uq_saas_receipt_clinic'),
        sa.CheckConstraint("(kind = 'expansion' AND clinic_id IS NOT NULL) OR (kind IN ('subscription','usage_purchase') AND clinic_id IS NULL)",name='ck_saas_receipt_kind'))
    sa.Index('ix_saas_commitments_state',commitments.c.organization_id,commitments.c.status,commitments.c.reserved_until)
    return requests,quotes,commitments,events,receipts
