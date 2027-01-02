"""E2 dedicated synthetic migration grants, leases and immutable session bindings."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID

def register_tables(md):
    def scope():
        return (sa.Column("organization_id",UUID(as_uuid=True),primary_key=True),
                sa.Column("clinic_id",sa.Integer,primary_key=True))
    def gid():
        return sa.Column("grant_id",sa.String(36),primary_key=True)
    def ref(name):
        return sa.ForeignKeyConstraint(["organization_id","clinic_id","grant_id"],
            ["wg_e2_grant.organization_id","wg_e2_grant.clinic_id","wg_e2_grant.grant_id"],name=name)
    def actor(key):
        return sa.Column(key+"_id",sa.Integer,sa.ForeignKey("users.id"),nullable=False)
    def gen(key):
        return sa.Column(key+"_generation",sa.Integer,nullable=False)
    def digest(key):
        return sa.Column(key,sa.String(64),nullable=False)
    grant=sa.Table("wg_e2_grant",md,*scope(),gid(),
        sa.ForeignKeyConstraint(["clinic_id","organization_id"],["clinics.id","clinics.organization_id"],name="fk_wge2_site"),
        sa.Column("source_id",sa.String(36),nullable=False),digest("manifest_sha"),digest("report_sha"),digest("review_sha"),digest("grant_sha"),
        actor("owner"),gen("owner"),actor("reviewer"),gen("reviewer"),actor("worker"),gen("worker"),
        sa.Column("state",sa.String(16),nullable=False),sa.Column("epoch",sa.Integer,nullable=False),
        sa.Column("lease_until",sa.DateTime(timezone=True)),sa.Column("expires_at",sa.DateTime(timezone=True),nullable=False),
        sa.Column("created_at",sa.DateTime(timezone=True),nullable=False),
        sa.UniqueConstraint("organization_id","clinic_id","source_id",name="uq_wge2_grant_source"),
        sa.UniqueConstraint("organization_id","clinic_id","manifest_sha",name="uq_wge2_grant_manifest"),
        sa.CheckConstraint("owner_id<>reviewer_id AND owner_id<>worker_id AND reviewer_id<>worker_id AND owner_generation>=0 AND reviewer_generation>=0 AND worker_generation>=0",name="ck_wge2_distinct_actors"),
        sa.CheckConstraint("state IN ('requested','approved','paused','revoked') AND epoch>=0 AND expires_at>created_at AND (lease_until IS NULL OR (state='approved' AND lease_until<=expires_at))",name="ck_wge2_lease"),
        sa.CheckConstraint("length(manifest_sha)=64 AND length(report_sha)=64 AND length(review_sha)=64 AND length(grant_sha)=64",name="ck_wge2_digests"))
    event=sa.Table("wg_e2_event",md,*scope(),gid(),ref("fk_wge2_event_grant"),
        sa.Column("seq",sa.Integer,primary_key=True),actor("actor"),gen("actor"),
        sa.Column("action",sa.String(30),nullable=False),sa.Column("epoch",sa.Integer,nullable=False),
        sa.Column("occurred_at",sa.DateTime(timezone=True),nullable=False),
        sa.CheckConstraint("seq BETWEEN 1 AND 1024 AND epoch>=0",name="ck_wge2_event_bound"))
    binding=sa.Table("wg_e2_session",md,*scope(),gid(),ref("fk_wge2_session_grant"),
        sa.Column("session_id",sa.String(36),nullable=False),
        sa.UniqueConstraint("organization_id","clinic_id","session_id",name="uq_wge2_session_bound"),
        sa.ForeignKeyConstraint(["organization_id","clinic_id","session_id"],
          ["wg_import_session.organization_id","wg_import_session.clinic_id","wg_import_session.session_id"],name="fk_wge2_bound_session"),
        sa.Column("created_at",sa.DateTime(timezone=True),nullable=False))
    return grant,event,binding
