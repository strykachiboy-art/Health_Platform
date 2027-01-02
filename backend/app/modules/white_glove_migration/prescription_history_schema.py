"""WG-E3C: immutable historical prescription-history plan, review, archive and receipt."""
import sqlalchemy as sa
from sqlalchemy.dialects.postgresql import UUID


def register_tables(md):
    def scope():
        return (sa.Column("organization_id", UUID(as_uuid=True), primary_key=True),
                sa.Column("clinic_id", sa.Integer, primary_key=True),
                sa.Column("grant_id", sa.String(36), primary_key=True))
    def ref(name, table):
        return sa.ForeignKeyConstraint(["organization_id", "clinic_id", "grant_id"],
            [table+".organization_id", table+".clinic_id", table+".grant_id"], name=name)
    def digest(name):
        return sa.Column(name, sa.String(64), nullable=False)
    def stamp(name):
        return sa.Column(name, sa.DateTime(timezone=True), nullable=False)
    plan=sa.Table("wg_e3c_plan",md,*scope(),ref("fk_wge3c_plan_grant","wg_e2_grant"),
        sa.Column("session_id",sa.String(36),nullable=False),
        sa.ForeignKeyConstraint(["organization_id","clinic_id","session_id"],
            ["wg_import_session.organization_id","wg_import_session.clinic_id","wg_import_session.session_id"],name="fk_wge3c_plan_session"),
        sa.Column("patient_id",sa.Integer,nullable=False),
        sa.ForeignKeyConstraint(["patient_id","clinic_id"],["patients.id","patients.clinic_id"],name="fk_wge3c_plan_patient"),
        sa.Column("historical_staff_id",sa.Integer,nullable=False),
        sa.ForeignKeyConstraint(["historical_staff_id","clinic_id"],["staff.id","staff.clinic_id"],name="fk_wge3c_plan_historical_staff"),
        sa.Column("encounter_record_id",sa.Integer,nullable=False),
        sa.ForeignKeyConstraint(["encounter_record_id","organization_id","clinic_id","grant_id"],["wg_e3b_record.id","wg_e3b_record.organization_id","wg_e3b_record.clinic_id","wg_e3b_record.grant_id"],name="fk_wge3c_plan_encounter"),
        sa.Column("drug_id",sa.Integer,sa.ForeignKey("drugs.id"),nullable=False),
        sa.Column("doctor_id",sa.Integer,sa.ForeignKey("users.id"),nullable=False),
        sa.Column("doctor_generation",sa.Integer,nullable=False),
        sa.Column("doctor_staff_id",sa.Integer,nullable=False),
        sa.ForeignKeyConstraint(["doctor_staff_id","clinic_id"],["staff.id","staff.clinic_id"],name="fk_wge3c_plan_doctor_staff"),
        digest("encounter_receipt_sha"),digest("drug_identity_sha"),digest("core_receipt_sha"),digest("row_id"),digest("identity_sha"),digest("source_sha"),
        digest("source_row_sha"),digest("mapping_sha"),digest("patient_identity_sha"),digest("clinical_value_sha"),digest("staff_identity_sha"),digest("plan_sha"),
        sa.Column("source_attestation",sa.String(16),nullable=False),
        sa.Column("destination_status",sa.String(32),nullable=False),
        stamp("created_at"),
        sa.UniqueConstraint("organization_id","clinic_id","identity_sha",name="uq_wge3c_source_identity"),
        sa.CheckConstraint("doctor_generation>=0 AND source_attestation='not_verified' AND destination_status='historical_unattested' AND historical_staff_id<>doctor_staff_id",name="ck_wge3c_review_policy"),
        sa.CheckConstraint(" AND ".join("length("+k+")=64" for k in ("encounter_receipt_sha","drug_identity_sha","core_receipt_sha","row_id","identity_sha","source_sha","source_row_sha","mapping_sha","patient_identity_sha","staff_identity_sha","clinical_value_sha","plan_sha")),name="ck_wge3c_plan_digests"))
    review=sa.Table("wg_e3c_review",md,*scope(),ref("fk_wge3c_review_plan","wg_e3c_plan"),
        sa.Column("kind",sa.String(12),primary_key=True),
        sa.Column("actor_id",sa.Integer,sa.ForeignKey("users.id"),nullable=False),
        sa.Column("generation",sa.Integer,nullable=False),
        sa.Column("token_jti",sa.String(64),nullable=False),
        sa.Column("token_exp",sa.BigInteger,nullable=False),digest("plan_sha"),
        stamp("reviewed_at"),
        sa.CheckConstraint("kind IN ('migration','clinical') AND generation>=0 AND token_exp>0 AND length(plan_sha)=64",name="ck_wge3c_review"))
    record=sa.Table("wg_e3c_record",md,
        sa.Column("id",sa.Integer,primary_key=True),
        sa.Column("organization_id",UUID(as_uuid=True),nullable=False),
        sa.Column("clinic_id",sa.Integer,nullable=False),sa.Column("grant_id",sa.String(36),nullable=False),
        ref("fk_wge3c_record_plan","wg_e3c_plan"),
        sa.Column("patient_id",sa.Integer,nullable=False),
        sa.ForeignKeyConstraint(["patient_id","clinic_id"],["patients.id","patients.clinic_id"],name="fk_wge3c_record_patient"),
        sa.Column("historical_staff_id",sa.Integer,nullable=False),
        sa.ForeignKeyConstraint(["historical_staff_id","clinic_id"],["staff.id","staff.clinic_id"],name="fk_wge3c_record_staff"),
        sa.Column("encounter_record_id",sa.Integer,nullable=False),
        sa.ForeignKeyConstraint(["encounter_record_id","organization_id","clinic_id","grant_id"],["wg_e3b_record.id","wg_e3b_record.organization_id","wg_e3b_record.clinic_id","wg_e3b_record.grant_id"],name="fk_wge3c_record_encounter"),
        sa.Column("drug_id",sa.Integer,sa.ForeignKey("drugs.id"),nullable=False),
        sa.Column("source_values",sa.JSON,nullable=False),digest("source_value_sha"),stamp("created_at"),
        sa.UniqueConstraint("organization_id","clinic_id","grant_id",name="uq_wge3c_record_grant"),
        sa.UniqueConstraint("id","organization_id","clinic_id","grant_id",name="uq_wge3c_record_scoped"),
        sa.CheckConstraint("length(source_value_sha)=64",name="ck_wge3c_record_digest"))
    receipt=sa.Table("wg_e3c_receipt",md,*scope(),ref("fk_wge3c_receipt_plan","wg_e3c_plan"),
        sa.Column("operation_id",sa.String(36),nullable=False),
        sa.Column("worker_id",sa.Integer,sa.ForeignKey("users.id"),nullable=False),
        sa.Column("worker_generation",sa.Integer,nullable=False),
        sa.Column("record_id",sa.Integer,nullable=False,unique=True),
        sa.ForeignKeyConstraint(["record_id","organization_id","clinic_id","grant_id"],["wg_e3c_record.id","wg_e3c_record.organization_id","wg_e3c_record.clinic_id","wg_e3c_record.grant_id"],name="fk_wge3c_receipt_record"),
        sa.Column("audit_id",sa.Integer,sa.ForeignKey("audit_logs.id"),nullable=False,unique=True),
        digest("plan_sha"),digest("receipt_sha"),stamp("created_at"),
        sa.UniqueConstraint("organization_id","clinic_id","operation_id",name="uq_wge3c_operation"),
        sa.CheckConstraint("worker_generation>=0 AND length(plan_sha)=64 AND length(receipt_sha)=64",name="ck_wge3c_receipt"))
    return plan,review,record,receipt
