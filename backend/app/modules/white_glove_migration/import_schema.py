"""WG-E1 additive scope-bound session, approval, terminal and lineage records."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID


def register_tables(md):
    def scope():
        return (sa.Column("organization_id",UUID(as_uuid=True),primary_key=True),
                sa.Column("clinic_id",sa.Integer,primary_key=True))
    def site_fk(name):
        return sa.ForeignKeyConstraint(["clinic_id","organization_id"],["clinics.id","clinics.organization_id"],name=name)
    def session_id():
        return sa.Column("session_id",sa.String(36),primary_key=True)
    def session_fk(name, table="wg_import_session"):
        return sa.ForeignKeyConstraint(["organization_id","clinic_id","session_id"],
            [table+".organization_id",table+".clinic_id",table+".session_id"],name=name)
    def digest(name):
        return sa.Column(name,sa.String(64),nullable=False)
    def stamp(name):
        return sa.Column(name,sa.DateTime(timezone=True),nullable=False)
    def ident(name):
        return sa.Column(name,sa.Integer,sa.ForeignKey("users.id"),nullable=False)
    def gen(name):
        return sa.Column(name,sa.Integer,nullable=False)
    def digest_check(names,name):
        return sa.CheckConstraint(" AND ".join("length("+x+") = 64" for x in names),name=name)
    session=sa.Table("wg_import_session",md,*scope(),session_id(),site_fk("fk_wgie_session_clinic"),
        digest("manifest_sha"),digest("report_sha"),digest("review_sha"),digest("validation_sha"),digest("plan_sha"),
        sa.Column("source_workspace",sa.String(80),nullable=False),
        ident("owner_id"),gen("owner_generation"),ident("reviewer_id"),gen("reviewer_generation"),
        ident("worker_id"),gen("worker_generation"),
        sa.Column("core_count",sa.Integer,nullable=False),sa.Column("held_count",sa.Integer,nullable=False),
        sa.Column("excluded_count",sa.Integer,nullable=False),stamp("created_at"),stamp("expires_at"),
        sa.UniqueConstraint("organization_id","clinic_id","manifest_sha",name="uq_wgie_session_manifest"),
        sa.CheckConstraint("owner_id <> reviewer_id AND owner_id <> worker_id AND reviewer_id <> worker_id AND owner_generation >= 0 AND reviewer_generation >= 0 AND worker_generation >= 0",name="ck_wgie_session_actors"),
        sa.CheckConstraint("core_count BETWEEN 1 AND 128 AND held_count >= 0 AND excluded_count >= 0 AND core_count+held_count+excluded_count <= 4096 AND expires_at > created_at",name="ck_wgie_session_bounds"),
        digest_check(("manifest_sha","report_sha","review_sha","validation_sha","plan_sha"),"ck_wgie_session_digests"))
    approval=sa.Table("wg_import_approval",md,*scope(),session_id(),session_fk("fk_wgie_approval_session"),
        ident("reviewer_id"),gen("reviewer_generation"),digest("plan_sha"),stamp("approved_at"),
        digest_check(("plan_sha",),"ck_wgie_approval_digest"))
    terminal=sa.Table("wg_import_terminal",md,*scope(),session_id(),session_fk("fk_wgie_terminal_session"),
        sa.Column("state",sa.String(24),nullable=False),sa.Column("operation_id",sa.String(36),nullable=False),
        ident("actor_id"),gen("actor_generation"),digest("plan_sha"),digest("receipt_sha"),
        sa.Column("row_count",sa.Integer,nullable=False),stamp("created_at"),
        sa.UniqueConstraint("organization_id","clinic_id","operation_id",name="uq_wgie_terminal_op"),
        sa.CheckConstraint("(state = 'core_committed' AND row_count BETWEEN 1 AND 128) OR (state = 'aborted' AND row_count = 0)",name="ck_wgie_terminal_state"),
        digest_check(("plan_sha","receipt_sha"),"ck_wgie_terminal_digests"))
    lineage=sa.Table("wg_import_lineage",md,*scope(),session_id(),
        sa.Column("row_id",sa.String(64),primary_key=True),session_fk("fk_wgie_lineage_terminal","wg_import_terminal"),
        digest("identity_sha"),digest("source_sha"),digest("source_row_sha"),digest("mapping_sha"),
        sa.Column("domain",sa.String(20),nullable=False),
        sa.Column("patient_id",sa.Integer),sa.Column("staff_id",sa.Integer),sa.Column("department_id",sa.Integer),
        sa.Column("audit_id",sa.Integer,sa.ForeignKey("audit_logs.id"),nullable=False,unique=True),
        sa.ForeignKeyConstraint(["patient_id","clinic_id"],["patients.id","patients.clinic_id"],name="fk_wgie_patient_scope"),
        sa.ForeignKeyConstraint(["staff_id","clinic_id"],["staff.id","staff.clinic_id"],name="fk_wgie_staff_scope"),
        sa.ForeignKeyConstraint(["department_id","clinic_id"],["departments.id","departments.clinic_id"],name="fk_wgie_department_scope"),
        sa.UniqueConstraint("organization_id","clinic_id","identity_sha",name="uq_wgie_source_identity"),
        sa.CheckConstraint("(domain='patient' AND patient_id IS NOT NULL AND staff_id IS NULL AND department_id IS NULL) OR (domain='staff' AND staff_id IS NOT NULL AND patient_id IS NULL AND department_id IS NULL) OR (domain='department' AND department_id IS NOT NULL AND patient_id IS NULL AND staff_id IS NULL)",name="ck_wgie_lineage_domain"),
        digest_check(("row_id","identity_sha","source_sha","source_row_sha","mapping_sha"),"ck_wgie_lineage_digests"))
    return session,approval,terminal,lineage
