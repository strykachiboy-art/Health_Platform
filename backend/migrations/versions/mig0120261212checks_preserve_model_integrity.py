"""Preserve 65 model-created CHECK constraints and three additional indexes.

MIG01 reviewed canonical transfer: additive, validated PostgreSQL DDL only.
No schema stamp, data rewriting, constraint removal or disabled triggers.
"""
from alembic import op
import sqlalchemy as sa

revision = 'mig0120261212checks'
down_revision = 'docverify20261212'
branch_labels = None
depends_on = None

# Exact reviewed PostgreSQL expressions from the preserved model schema.
CHECKS = (
    ('ambulance_trips', 'ck_ambulance_trip_distinct_crew', '(((driver_id IS NULL) OR (paramedic_id IS NULL) OR (driver_id <> paramedic_id)))'),
    ('audit_logs', 'ck_audit_logs_evidence_sha256_length', '((length((evidence_sha256)::text) = 64))'),
    ('clinics', 'ck_clinics_ai_credits_non_negative', '((ai_credits >= 0))'),
    ('clinics', 'ck_clinics_ai_requests_non_negative', '((ai_requests_this_month >= 0))'),
    ('clinics', 'ck_clinics_not_self_parent', '((id <> parent_clinic_id))'),
    ('consultations', 'ck_consultations_valid_time_range', '(((ended_at IS NULL) OR (started_at IS NULL) OR (ended_at >= started_at)))'),
    ('dispense_items', 'ck_dispense_items_quantity_positive', '((quantity_dispensed > 0))'),
    ('drug_batches', 'ck_drug_batches_batch_number_non_empty', '((length(TRIM(BOTH FROM batch_number)) > 0))'),
    ('drug_batches', 'ck_drug_batches_quantity_non_negative', '((quantity_on_hand >= 0))'),
    ('drug_batches', 'ck_drug_batches_reorder_level_non_negative', '((reorder_level >= 0))'),
    ('drug_interactions', 'ck_drug_interaction_canonical_order', '((drug_a_id < drug_b_id))'),
    ('drug_interactions', 'ck_drug_interaction_distinct_drugs', '((drug_a_id <> drug_b_id))'),
    ('drugs', 'ck_drugs_name_non_empty', '((length(TRIM(BOTH FROM name)) > 0))'),
    ('drugs', 'ck_drugs_unit_price_non_negative', '(((unit_price IS NULL) OR (unit_price >= (0)::numeric)))'),
    ('inventory_batches', 'ck_inventory_batch_quantity_nonnegative', '((quantity_on_hand >= 0))'),
    ('inventory_batches', 'ck_inventory_batch_unit_cost_nonnegative', '(((unit_cost IS NULL) OR (unit_cost >= (0)::numeric)))'),
    ('inventory_items', 'ck_inventory_item_quantity_nonnegative', '((quantity_on_hand >= 0))'),
    ('inventory_items', 'ck_inventory_item_reorder_level_nonnegative', '((reorder_level >= 0))'),
    ('inventory_transfers', 'ck_inventory_transfer_distinct_clinics', '((source_clinic_id <> destination_clinic_id))'),
    ('inventory_transfers', 'ck_inventory_transfer_quantity_positive', '((quantity > 0))'),
    ('invoice_items', 'ck_invoice_items_quantity_positive', '((quantity > 0))'),
    ('invoice_items', 'ck_invoice_items_subtotal_nonnegative', '((subtotal >= (0)::numeric))'),
    ('invoice_items', 'ck_invoice_items_unit_price_nonnegative', '((unit_price >= (0)::numeric))'),
    ('invoices', 'ck_invoices_amount_paid_lte_total', '((amount_paid <= total_amount))'),
    ('invoices', 'ck_invoices_amount_paid_nonnegative', '((amount_paid >= (0)::numeric))'),
    ('invoices', 'ck_invoices_total_amount_nonnegative', '((total_amount >= (0)::numeric))'),
    ('lab_orders', 'ck_lab_orders_collection_actor_timestamp_pair', '((((collected_by_id IS NULL) AND (sample_collected_at IS NULL)) OR ((collected_by_id IS NOT NULL) AND (sample_collected_at IS NOT NULL))))'),
    ('lab_orders', 'ck_lab_orders_completed_after_created', '(((completed_at IS NULL) OR (completed_at >= created_at)))'),
    ('lab_orders', 'ck_lab_orders_completed_after_processed', '(((completed_at IS NULL) OR (processed_at IS NULL) OR (completed_at >= processed_at)))'),
    ('lab_orders', 'ck_lab_orders_completed_after_sample', '(((completed_at IS NULL) OR (sample_collected_at IS NULL) OR (completed_at >= sample_collected_at)))'),
    ('lab_orders', 'ck_lab_orders_completed_after_verified', '(((completed_at IS NULL) OR (verified_at IS NULL) OR (completed_at >= verified_at)))'),
    ('lab_orders', 'ck_lab_orders_processed_after_created', '(((processed_at IS NULL) OR (processed_at >= created_at)))'),
    ('lab_orders', 'ck_lab_orders_processed_after_sample', '(((processed_at IS NULL) OR (sample_collected_at IS NULL) OR (processed_at >= sample_collected_at)))'),
    ('lab_orders', 'ck_lab_orders_processing_actor_timestamp_pair', '((((processed_by_id IS NULL) AND (processed_at IS NULL)) OR ((processed_by_id IS NOT NULL) AND (processed_at IS NOT NULL))))'),
    ('lab_orders', 'ck_lab_orders_sample_collected_after_created', '(((sample_collected_at IS NULL) OR (sample_collected_at >= created_at)))'),
    ('lab_orders', 'ck_lab_orders_verification_actor_timestamp_pair', '((((verified_by_id IS NULL) AND (verified_at IS NULL)) OR ((verified_by_id IS NOT NULL) AND (verified_at IS NOT NULL))))'),
    ('lab_orders', 'ck_lab_orders_verified_after_created', '(((verified_at IS NULL) OR (verified_at >= created_at)))'),
    ('lab_orders', 'ck_lab_orders_verified_after_processed', '(((verified_at IS NULL) OR (processed_at IS NULL) OR (verified_at >= processed_at)))'),
    ('lab_tests', 'ck_lab_tests_price_non_negative', '(((price IS NULL) OR (price >= (0)::numeric)))'),
    ('lab_tests', 'ck_lab_tests_valid_critical_range', '(((critical_low IS NULL) OR (critical_high IS NULL) OR (critical_low < critical_high)))'),
    ('leave_requests', 'ck_leave_requests_valid_period', '((start_date <= end_date))'),
    ('medication_administration_events', 'barcode_event_verification_result', "(((verification_result)::text = ANY (ARRAY[('barcode_verified'::character varying)::text, ('not_barcode_verified'::character varying)::text])))"),
    ('medication_administration_events', 'barcode_verification_failure_code', "(((failure_code)::text = ANY (ARRAY[('unknown_patient_barcode'::character varying)::text, ('unknown_medication_barcode'::character varying)::text, ('malformed_patient_barcode'::character varying)::text, ('malformed_medication_barcode'::character varying)::text, ('cross_clinic_patient_barcode'::character varying)::text, ('cross_clinic_medication_barcode'::character varying)::text, ('wrong_patient'::character varying)::text, ('wrong_medication'::character varying)::text, ('dose_mismatch'::character varying)::text, ('route_mismatch'::character varying)::text, ('outside_time_window'::character varying)::text, ('inactive_admission'::character varying)::text, ('inactive_order'::character varying)::text, ('order_cancelled'::character varying)::text, ('order_expired'::character varying)::text, ('unauthorized_actor'::character varying)::text, ('stale_verification'::character varying)::text, ('no_scheduled_administration'::character varying)::text, ('ambiguous_scheduled_administration'::character varying)::text])))"),
    ('medication_administrations', 'barcode_verification_result', "(((verification_result)::text = ANY (ARRAY[('barcode_verified'::character varying)::text, ('not_barcode_verified'::character varying)::text])))"),
    ('medication_administrations', 'medication_administration_status', "(((status)::text = ANY (ARRAY[('scheduled'::character varying)::text, ('due'::character varying)::text, ('administered'::character varying)::text, ('held'::character varying)::text, ('refused'::character varying)::text, ('missed'::character varying)::text, ('cancelled'::character varying)::text])))"),
    ('patient_vitals', 'ck_patient_vitals_diastolic', '(((blood_pressure_diastolic IS NULL) OR ((blood_pressure_diastolic >= 0) AND (blood_pressure_diastolic <= 300))))'),
    ('patient_vitals', 'ck_patient_vitals_heart_rate', '(((heart_rate_bpm IS NULL) OR ((heart_rate_bpm >= 0) AND (heart_rate_bpm <= 400))))'),
    ('patient_vitals', 'ck_patient_vitals_height', '(((height_cm IS NULL) OR (height_cm >= (0)::numeric)))'),
    ('patient_vitals', 'ck_patient_vitals_oxygen', '(((oxygen_saturation IS NULL) OR ((oxygen_saturation >= (0)::numeric) AND (oxygen_saturation <= (100)::numeric))))'),
    ('patient_vitals', 'ck_patient_vitals_respiratory_rate', '(((respiratory_rate IS NULL) OR ((respiratory_rate >= 0) AND (respiratory_rate <= 200))))'),
    ('patient_vitals', 'ck_patient_vitals_systolic', '(((blood_pressure_systolic IS NULL) OR ((blood_pressure_systolic >= 0) AND (blood_pressure_systolic <= 400))))'),
    ('patient_vitals', 'ck_patient_vitals_temperature', '(((temperature_c IS NULL) OR ((temperature_c >= (0)::numeric) AND (temperature_c <= (100)::numeric))))'),
    ('patient_vitals', 'ck_patient_vitals_weight', '(((weight_kg IS NULL) OR (weight_kg >= (0)::numeric)))'),
    ('patients', 'ck_patients_first_name_nonempty', '((length(TRIM(BOTH FROM first_name)) > 0))'),
    ('patients', 'ck_patients_last_name_nonempty', '((length(TRIM(BOTH FROM last_name)) > 0))'),
    ('payments', 'ck_payments_amount_positive', '((amount > (0)::numeric))'),
    ('payroll_records', 'ck_payroll_base_salary_non_negative', '((base_salary >= (0)::numeric))'),
    ('payroll_records', 'ck_payroll_bonuses_non_negative', '((bonuses >= (0)::numeric))'),
    ('payroll_records', 'ck_payroll_deductions_non_negative', '((deductions >= (0)::numeric))'),
    ('payroll_records', 'ck_payroll_net_pay_non_negative', '((net_pay >= (0)::numeric))'),
    ('payroll_records', 'ck_payroll_valid_period', '((pay_period_start <= pay_period_end))'),
    ('prescription_items', 'ck_prescription_item_quantity_positive', '(((quantity IS NULL) OR (quantity > 0)))'),
    ('stock_movements', 'ck_stock_movement_quantity_positive', '((quantity > 0))'),
    ('ward_transfers', 'ck_ward_transfers_distinct_beds', '(((from_bed_id IS NULL) OR (from_bed_id <> to_bed_id)))'),
    ('wards', 'ck_wards_capacity_non_negative', '((capacity >= 0))'),
)

INDEXES = (
    ('consultations', 'ix_consultations_record_status', 'CREATE INDEX ix_consultations_record_status ON public.consultations USING btree (record_status)'),
    ('medication_administrations', 'ix_medication_administrations_record_status', 'CREATE INDEX ix_medication_administrations_record_status ON public.medication_administrations USING btree (record_status)'),
    ('nursing_notes', 'ix_nursing_notes_record_status', 'CREATE INDEX ix_nursing_notes_record_status ON public.nursing_notes USING btree (record_status)'),
)


def upgrade():
    bind = op.get_bind()
    if bind.dialect.name != 'postgresql':
        raise RuntimeError('MIG01 integrity reconciliation requires PostgreSQL')
    for table, name, expression in CHECKS:
        # Literal DDL from the reviewed PostgreSQL schema, not user input.
        op.execute(sa.text(f'ALTER TABLE public."{table}" ADD CONSTRAINT "{name}" CHECK {expression}'))
    for _, _, definition in INDEXES:
        op.execute(sa.text(definition))


def downgrade():
    raise RuntimeError('Reviewed recovery required; integrity safeguards must not be removed automatically')
