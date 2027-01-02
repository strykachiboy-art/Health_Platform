"""Genuine Flask models/validators. No service mocks or clinical side effects."""
from dataclasses import asdict, replace
from datetime import date
from decimal import Decimal
from uuid import uuid4
import hashlib

import pytest
from sqlalchemy import event, select, func

from app.core.enums.role_enums import Role
from app.core.enums.clinic_enums import ClinicStatus
from app.modules.clinic.models.organization_model import HospitalOrganization
from app.modules.patient.models.patient_model import PatientAllergy
from app.modules.department.models.department_model import Department
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.pharmacy.models.pharmacy_model import Drug
from app.modules.lab.models.lab_model import LabTest, LabOrder, LabOrderItem
from app.modules.billing.models.billing_model import Invoice
from app.modules.inventory.models.inventory_model import InventoryItem, InventoryBatch
from app.modules.white_glove_migration.domain_validation import FixtureBindings, validate_fixture

GOLD = {
    "patient": dict(first_name="Synthetic",last_name="Patient",date_of_birth="1990-01-01",umrn="P-MRN"),
    "staff": dict(first_name="Synthetic",last_name="Staff",email="staff@fixture.invalid"),
    "department": dict(code="DEMO",name="Synthetic Department"),
    "consultation": dict(patient_source_key="P-1",staff_source_key="S-1",consultation_type="general",
        started_at="2026-12-20T10:00:00+01:00",ended_at="2026-12-20T09:30:00Z",
        diagnosis="Synthetic historical text",icd10_code="SYN-CODE"),
    "prescription": dict(patient_source_key="P-1",consultation_source_key="C-1",drug_source_key="DRUG-FIXTURE",
        dose_value="1.250",dose_unit="mg",route_code="SYN-ROUTE",frequency_code="SYN-FREQ",
        frequency_interval="2",frequency_interval_unit="day",is_prn="false",max_single_dose="2.000",
        max_daily_dose="3.000",start_at="2026-12-20T10:00:00+01:00",end_at="2026-12-20T09:30:00Z",
        quantity="1",order_type="outpatient"),
    "allergy": dict(patient_source_key="P-1",allergen_name="Synthetic substance",allergen_code="SYN-ALLERGEN",
        allergen_type="drug",severity="moderate",clinical_status="active",verification_status="confirmed",
        reaction="Fixture reaction",onset_at="2026-12-20T09:00:00Z"),
    "lab_result": dict(patient_source_key="P-1",order_source_key="O-1",test_code="SYN-TEST",
        result_value="5.020",unit="mg/dL",reference_low="1.00",reference_high="10.00",
        critical_low="0.1",critical_high="20",flag="normal",observed_at="2026-12-20T10:00:00+01:00"),
    "invoice": dict(patient_source_key="P-1",invoice_number="INV-FIXTURE",currency="NGN",
        description="Synthetic service",quantity="3",unit_price="12.34",total_amount="37.02",
        amount_paid="10.00",due_date="2027-01-15"),
    "inventory": dict(item_source_key="ITEM-1",location_source_key="LOC-1",name="Synthetic stock",
        category="consumable",unit="box",batch_number="BATCH-1",quantity_on_hand="12",
        expiry_date="2099-06-01",unit_cost="3.50",currency="USD"),
    "document": dict(patient_source_key="P-1",document_upload="docs",member_sha256=hashlib.sha256(
        b"%PDF-1.4\nsynthetic opaque bytes").hexdigest(), media_type="pdf",byte_count=str(len(b"%PDF-1.4\nsynthetic opaque bytes")),
        title="Synthetic historical document",captured_at="2026-12-20T09:00:00Z"),
}

@pytest.fixture
def world(app,db,make_clinic,make_patient,make_staff):
    app.config["WG_D2A_SYNTHETIC"]=True
    a=make_clinic(); same=make_clinic()
    foreign_org=HospitalOrganization(id=uuid4(),name="WG synthetic foreign org")
    db.session.add(foreign_org);db.session.flush()
    foreign=make_clinic(organization_id=foreign_org.id)
    p=make_patient(a,first_name="Destination",last_name="Fixture",umrn="DEST-MRN")
    other_p=make_patient(a); same_p=make_patient(same); foreign_p=make_patient(foreign)
    s=make_staff(a,role=Role.DOCTOR,email="existing@fixture.invalid")
    foreign_s=make_staff(foreign,role=Role.DOCTOR)
    c=Consultation(clinic_id=a.id,patient_id=p.id,staff_id=s.id)
    other_c=Consultation(clinic_id=a.id,patient_id=other_p.id,staff_id=s.id)
    d=Drug(clinic_id=a.id,name="Synthetic fixture drug")
    global_d=Drug(name="Shared synthetic fixture drug")
    foreign_d=Drug(clinic_id=foreign.id,name="Foreign synthetic fixture drug")
    t=LabTest(clinic_id=a.id,name="Synthetic fixture test",code="SYN-TEST",unit="mg/dL",
              reference_range="1.00-10.00",critical_low=Decimal(".1"),critical_high=Decimal("20"))
    foreign_t=LabTest(clinic_id=foreign.id,name="Foreign fixture test",code="FOREIGN-TEST",unit="mg/dL")
    item=InventoryItem(clinic_id=a.id,name="Synthetic stock",category="CONSUMABLE",unit="box",quantity_on_hand=10)
    other_item=InventoryItem(clinic_id=foreign.id,name="Synthetic stock",category="CONSUMABLE",unit="box")
    dep=Department(clinic_id=a.id,code="DEST-DEPT",name="Destination fixture")
    db.session.add_all([c,other_c,d,global_d,foreign_d,t,foreign_t,item,other_item,dep])
    db.session.flush()
    order=LabOrder(clinic_id=a.id,patient_id=p.id,ordered_by_id=s.id)
    other_order=LabOrder(clinic_id=a.id,patient_id=other_p.id,ordered_by_id=s.id)
    foreign_order=LabOrder(clinic_id=foreign.id,patient_id=foreign_p.id,ordered_by_id=foreign_s.id)
    db.session.add_all([order,other_order,foreign_order]);db.session.flush()
    oi=LabOrderItem(order_id=order.id,test_id=t.id)
    db.session.add(oi);db.session.flush()
    ids=(
        ("patient","P-1",p.id),("patient","P-OTHER",other_p.id),("patient","P-SITE",same_p.id),("patient","P-FOREIGN",foreign_p.id),
        ("staff","S-1",s.id),("staff","S-FOREIGN",foreign_s.id),("consultation","C-1",c.id),("consultation","C-OTHER",other_c.id),
        ("drug","DRUG-FIXTURE",d.id),("drug","DRUG-GLOBAL",global_d.id),("drug","DRUG-FOREIGN",foreign_d.id),
        ("lab_test","SYN-TEST",t.id),("lab_test","FOREIGN-TEST",foreign_t.id),
        ("order","O-1",order.id),("order","O-OTHER",other_order.id),("order","O-FOREIGN",foreign_order.id),
        ("inventory_item","ITEM-1",item.id),("inventory_item","ITEM-FOREIGN",other_item.id),
    )
    b=FixtureBindings(a.organization_id,a.id,ids,("LOC-1","LOC-2"))
    db.session.commit()
    return dict(b=b,clinic=a,p=p,staff=s,foreign=foreign,foreign_p=foreign_p,drug=d,test=t,item=item,order_item=oi)

def check(db,w,entity,status="rejected",reason=None,bindings=None,**overrides):
    row={**GOLD[entity],**overrides}
    # Independently forbid DML and transaction commit while validation runs.
    def readonly(conn,cursor,statement,parameters,context,executemany):
        assert statement.lstrip().upper().startswith("SELECT"), "validation executed non-read SQL"
    def no_commit(conn):
        raise AssertionError("validator committed a transaction")
    event.listen(db.engine,"before_cursor_execute",readonly)
    event.listen(db.engine,"commit",no_commit)
    try:
        result=validate_fixture(entity,row,bindings or w["b"])
    finally:
        event.remove(db.engine,"before_cursor_execute",readonly)
        event.remove(db.engine,"commit",no_commit)
    assert result.status==status, result
    if reason: assert result.reason==reason
    assert not result.ready_for_import and not result.clinical_writes and not result.manifest_authenticated
    assert not (db.session.new or db.session.dirty or db.session.deleted)
    return asdict(result)

def test_golden_all_ten_actual_csp_checks_twice(db,world):
    holds = {"consultation":"historical_attestation_pending","prescription":"prescriber_and_safety_review_pending",
        "allergy":"allergy_attestation_pending","lab_result":"result_verification_and_release_pending",
        "invoice":"historical_balance_reconciliation_pending","inventory":"location_and_stock_reconciliation_pending",
        "document":"protected_document_ingest_pending"}
    reports=[]
    for _ in range(2):
        reports.append([check(db,world,k,"held" if k in holds else "domain_checked",holds.get(k)) for k in GOLD])
        db.session.rollback()
    assert reports[0]==reports[1]
    assert len(reports[0])==10
    assert db.session.scalar(select(func.count()).select_from(Invoice))==0
    assert db.session.scalar(select(func.count()).select_from(PatientAllergy))==0
    assert db.session.scalar(select(func.count()).select_from(InventoryBatch))==0
    assert db.session.get(LabOrderItem,world["order_item"].id).result_value is None

def test_patient_empty_future_bad_email_and_existing_mrn(db,world):
    check(db,world,"patient",first_name=" ")
    check(db,world,"patient",date_of_birth="2099-01-01")
    check(db,world,"patient",email="not-an-email")
    check(db,world,"patient",blood_type="O+",reason="unknown_field_or_domain")
    check(db,world,"patient",reason="destination_identity_collision",umrn="dest-mrn")

def test_patient_identity_not_merged(db,world):
    world["p"].date_of_birth=date(1990,1,1);db.session.commit()
    check(db,world,"patient",reason="destination_identity_collision",first_name="Destination",last_name="Fixture")

def test_staff_no_account_role_or_existing_email(db,world):
    check(db,world,"staff",reason="unknown_field_or_domain",user_id="1")
    check(db,world,"staff",reason="unknown_field_or_domain",role="super_admin")
    check(db,world,"staff",reason="destination_identity_collision",email="EXISTING@fixture.invalid")
    check(db,world,"staff",first_name=" ")

def test_department_actual_unique_constraints(db,world):
    check(db,world,"department",code=" dest-dept ")
    check(db,world,"department",name="Destination fixture")
    check(db,world,"department",code=" ")
    check(db,world,"department","domain_checked",code="NEW-DEPT")

def test_consultation_foreign_patient_and_same_org_site_denied(db,world):
    check(db,world,"consultation",patient_source_key="P-FOREIGN")
    check(db,world,"consultation",patient_source_key="P-SITE")
    check(db,world,"consultation",staff_source_key="S-FOREIGN")
    check(db,world,"consultation",patient_source_key="1",reason="unresolved_reference")

def test_consultation_invalid_time_and_blank_diagnosis(db,world):
    check(db,world,"consultation",ended_at="2026-12-20T08:59:00Z",reason="reversed_time")
    check(db,world,"consultation",started_at="2026-12-20T09:00:00",reason="timestamp_requires_offset")
    check(db,world,"consultation",diagnosis=" ")
    check(db,world,"consultation",consultation_type="invented")

def test_prescription_actual_catalogue_scope_and_global(db,world):
    check(db,world,"prescription",drug_source_key="DRUG-FOREIGN")
    check(db,world,"prescription","held",drug_source_key="DRUG-GLOBAL")
    check(db,world,"prescription",consultation_source_key="C-OTHER")
    check(db,world,"prescription",patient_source_key="P-FOREIGN")
    world["drug"].is_active=False;db.session.commit()
    check(db,world,"prescription")

def test_prescription_structured_schema_and_service(db,world):
    check(db,world,"prescription",dose_value="0")
    check(db,world,"prescription",frequency_interval_unit=None)
    check(db,world,"prescription",max_single_dose="0.5")
    check(db,world,"prescription",is_prn="true",prn_reason=None)
    check(db,world,"prescription",is_prn="false",prn_reason="fixture only")
    check(db,world,"prescription",route_code="!not-code")
    check(db,world,"prescription",scheduled_times="10:00",reason="unknown_field_or_domain")

def test_allergy_status_and_actual_duplicate(db,world):
    check(db,world,"allergy",verification_status="refuted",reason="allergy_status_conflict")
    check(db,world,"allergy",severity="invented")
    check(db,world,"allergy",onset_at="2026-12-20T09:00:00")
    check(db,world,"allergy",patient_source_key="P-FOREIGN")
    db.session.add(PatientAllergy(clinic_id=world["clinic"].id,patient_id=world["p"].id,
        allergen_name="Synthetic substance",allergen_code="SYN-ALLERGEN",allergen_type="drug"))
    db.session.commit()
    check(db,world,"allergy",reason="duplicate_active_allergy")

def test_lab_actual_critical_boundary_and_no_silent_reclassification(db,world):
    check(db,world,"lab_result",result_value="20",flag="normal",reason="lab_flag_mismatch")
    check(db,world,"lab_result","held",result_value="20",flag="critical")
    check(db,world,"lab_result","held",result_value="1",flag="normal")
    check(db,world,"lab_result","held",result_value="0.1",flag="critical")
    check(db,world,"lab_result",result_value="NaN",reason="invalid_decimal")

def test_lab_exact_catalogue_and_patient_order(db,world):
    check(db,world,"lab_result",unit="mmol/L",reason="lab_catalogue_mismatch")
    check(db,world,"lab_result",reference_high="9",reason="lab_reference_mismatch")
    check(db,world,"lab_result",critical_high="21",reason="lab_critical_mismatch")
    check(db,world,"lab_result",order_source_key="O-OTHER",reason="wrong_patient_order")
    check(db,world,"lab_result",order_source_key="O-FOREIGN")
    check(db,world,"lab_result",test_code="FOREIGN-TEST")

def test_lab_already_resulted_never_overwritten(db,world):
    world["order_item"].result_value="5";db.session.commit()
    check(db,world,"lab_result",reason="order_item_unavailable")
    assert world["order_item"].result_value=="5"

def test_invoice_actual_precision_and_independent_paid_total(db,world):
    check(db,world,"invoice",total_amount="37.03",reason="invoice_reconciliation")
    check(db,world,"invoice",amount_paid="37.03",reason="invoice_reconciliation")
    check(db,world,"invoice",unit_price="12.341",total_amount="37.023")
    check(db,world,"invoice",currency="JPY")
    check(db,world,"invoice","held",currency="JPY",unit_price="12",total_amount="36",amount_paid="0")
    check(db,world,"invoice","held",currency="KWD",unit_price="12.341",total_amount="37.023",amount_paid="0")
    check(db,world,"invoice",quantity="0")
    check(db,world,"invoice",patient_source_key="P-FOREIGN")

def test_invoice_global_unique_conflict_metadata_only(db,world):
    db.session.add(Invoice(clinic_id=world["foreign"].id,patient_id=world["foreign_p"].id,
        invoice_number="INV-FIXTURE",currency="NGN",total_amount=Decimal("37.02"),amount_paid=0))
    db.session.commit()
    result=check(db,world,"invoice",reason="invoice_reference_unavailable")
    assert "INV-FIXTURE" not in str(result) and set(result)=={"domain","status","reason","ready_for_import","clinical_writes","manifest_authenticated"}

def test_stock_scope_unit_location_and_quantity(db,world):
    check(db,world,"inventory",item_source_key="ITEM-FOREIGN")
    check(db,world,"inventory",location_source_key="LOC-UNKNOWN",reason="unresolved_location")
    check(db,world,"inventory",unit="piece",reason="stock_catalogue_mismatch")
    check(db,world,"inventory",quantity_on_hand="-1")
    check(db,world,"inventory",quantity_on_hand="2147483648")
    assert world["item"].quantity_on_hand==10

def test_stock_actual_batch_precision_expiry_and_collision(db,world):
    check(db,world,"inventory",unit_cost="3.501",currency="KWD")
    check(db,world,"inventory",expiry_date="2000-01-01")
    check(db,world,"inventory",currency=None)
    db.session.add(InventoryBatch(item_id=world["item"].id,batch_number="BATCH-1",quantity_on_hand=1))
    db.session.commit()
    check(db,world,"inventory",reason="stock_batch_collision")

def test_document_never_claims_content_or_release(db,world):
    check(db,world,"document","held","protected_document_ingest_pending")
    check(db,world,"document",member_sha256="not-a-digest")
    check(db,world,"document",byte_count="0")
    check(db,world,"document",media_type="exe")
    check(db,world,"document",patient_source_key="P-FOREIGN")

def test_scope_generation_unauthenticated_do_not_claim_import(db,world):
    check(db,world,"patient",bindings=replace(world["b"],organization_id=uuid4()),reason="scope_unavailable")
    check(db,world,"patient",ready_for_import="true",reason="unknown_field_or_domain")
    check(db,world,"prescription",bindings=replace(world["b"],ids=world["b"].ids+(("drug","DRUG-FIXTURE",world["drug"].id),)),reason="unresolved_reference")
    world["clinic"].status=ClinicStatus.SUSPENDED;db.session.commit()
    check(db,world,"patient")

def test_guard_not_exposed_in_request_or_non_testing(app,db,world):
    with app.test_request_context():
        with pytest.raises(RuntimeError,match="synthetic sandbox only"):
            validate_fixture("patient",GOLD["patient"],world["b"])
    app.config["WG_D2A_SYNTHETIC"]=False
    with pytest.raises(RuntimeError,match="synthetic sandbox only"):
        validate_fixture("patient",GOLD["patient"],world["b"])
    app.config["WG_D2A_SYNTHETIC"]=True
    app.config["TESTING"]=False
    try:
        with pytest.raises(RuntimeError,match="synthetic sandbox only"):
            validate_fixture("patient",GOLD["patient"],world["b"])
    finally: app.config["TESTING"]=True
    assert not any("wg-d2a" in r.rule for r in app.url_map.iter_rules())
    assert app.config.get("WG_E2_STAGED_ENABLED") is False
    assert app.test_client().post("/api/v1/white-glove/migration/grants",json={}).status_code==404

def test_guard_dirty_unit_of_work(db,world):
    world["p"].first_name="Changed"
    with pytest.raises(RuntimeError,match="clean ORM"):
        validate_fixture("patient",GOLD["patient"],world["b"])
    db.session.rollback()
