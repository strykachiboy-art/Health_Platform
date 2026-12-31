"""S2A staged append-only catalog and reviewed tenant policy snapshots."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID

def register_tables(md):
    def uid(name='id',pk=False):
        return sa.Column(name,UUID(as_uuid=True),primary_key=pk,nullable=False)
    def actor():
        return sa.Column('approved_by',sa.Integer,sa.ForeignKey('users.id'),nullable=False)
    def stamp(name):
        return sa.Column(name,sa.DateTime(timezone=True),nullable=False)
    def ref():
        return sa.Column('approval_ref',sa.String(80),nullable=False)
    def integer(name):
        return sa.Column(name,sa.Integer,nullable=False)
    def text(name,length):
        return sa.Column(name,sa.String(length),nullable=False)
    def json(name):
        return sa.Column(name,sa.JSON,nullable=False)
    def org():
        return sa.Column('organization_id',UUID(as_uuid=True),sa.ForeignKey('hospital_organizations.id'),primary_key=True)
    plan=sa.Table('saas_plan_versions',md,uid(pk=True),text('code',16),integer('version'),integer('max_sites'),
        json('features'),json('allowances'),actor(),ref(),stamp('created_at'),
        sa.UniqueConstraint('code','version',name='uq_saas_plan_code_version'),
        sa.CheckConstraint("code IN ('core','professional','network') AND version > 0 AND max_sites >= 1 AND (code <> 'core' OR max_sites <= 2)",name='ck_saas_plan_version_capacity'))
    book=sa.Table('saas_price_books',md,uid(pk=True),
        sa.Column('plan_id',UUID(as_uuid=True),sa.ForeignKey(plan.c.id),nullable=False),
        text('country',2),text('currency',3),integer('minor_digits'),integer('version'),
        sa.Column('base_minor',sa.BigInteger,nullable=False),json('additional_site_minor'),json('addon_minor'),
        stamp('effective_from'),stamp('effective_until'),actor(),ref(),stamp('created_at'),
        sa.UniqueConstraint('plan_id','country','version',name='uq_saas_book_region_version'),
        sa.CheckConstraint('base_minor > 0 AND version > 0 AND minor_digits BETWEEN 0 AND 4 AND effective_until > effective_from',name='ck_saas_book_limits'))
    policy=sa.Table('saas_entitlement_revisions',md,org(),sa.Column('revision',sa.Integer,primary_key=True),
        sa.Column('plan_id',UUID(as_uuid=True),sa.ForeignKey(plan.c.id),nullable=False),
        sa.Column('base_book_id',UUID(as_uuid=True),sa.ForeignKey(book.c.id),nullable=False),
        integer('region_version'),integer('capacity'),text('state',16),json('limits'),json('disabled_features'),
        json('site_snapshot'),actor(),ref(),stamp('created_at'),
        sa.CheckConstraint("revision > 0 AND region_version > 0 AND capacity > 0 AND state IN ('trial','active','grace','suspended','expired','cancelled')",name='ck_saas_entitlement_revision'))
    return plan,book,policy
