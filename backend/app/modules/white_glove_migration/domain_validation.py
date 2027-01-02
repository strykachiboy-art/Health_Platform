"""WG-D2A: actual CSP domain checks on a disposable synthetic destination.

Internal only. The input is a canonical field dictionary, not an approved
manifest. An authenticated D1 bridge is a separate gate. Nothing here creates
or updates clinical objects, grants roles, verifies historical attestations,
releases results, moves stock, records payments, or grants import authority.
"""
from dataclasses import dataclass
from datetime import datetime
from decimal import Decimal, InvalidOperation
import re

from flask import current_app, has_request_context
from pydantic import ValidationError as SchemaError
from sqlalchemy import func, select

from app.extensions import db
from app.core.exceptions import DomainError, ValidationError
from app.core.enums.patient_enums import AllergyClinicalStatus, AllergyVerificationStatus
from app.core.enums.lab_enums import LabResultFlag
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.patient.models.patient_model import Patient
from app.modules.patient.schemas.patient_schema import PatientCreateSchema
from app.modules.patient.schemas.patient_allergy_schema import PatientAllergyCreateSchema
from app.modules.patient.services import patient_service as patient
from app.modules.staff.models.staff_model import Staff
from app.modules.staff.schemas.staff_schema import StaffCreateSchema
from app.modules.staff.services import staff_service as staff
from app.modules.department.schemas.department_schema import DepartmentCreateSchema
from app.modules.department.services import department_service as department
from app.modules.consultation.schemas.consultation_schema import (
    ConsultationStartSchema, ConsultationUpdateSchema,
)
from app.modules.consultation.services import consultation_service as consultation
from app.modules.prescription.schemas.prescription_schema import PrescriptionItemSchema
from app.modules.prescription.services import prescription_service as prescription
from app.modules.lab.models.lab_model import LabOrderItem
from app.modules.lab.schemas.lab_schema import LabResultCreateSchema
from app.modules.lab.services import lab_service as lab
from app.modules.billing.models.billing_model import Invoice
from app.modules.billing.schemas.billing_schema import CreateInvoiceRequest
from app.modules.billing.services import billing_service as billing
from app.modules.inventory.models.inventory_model import InventoryBatch
from app.modules.inventory.schemas.inventory_schema import InventoryItemCreateSchema, InventoryBatchCreateSchema
from app.modules.inventory.services import inventory_service as inventory

CONTRACT = "wg-d2a-domain-check.v1"
FIELDS = {
    "patient": "first_name last_name date_of_birth gender phone email address umrn",
    "staff": "first_name last_name specialty phone email hired_at",
    "department": "code name description",
    "consultation": "patient_source_key staff_source_key consultation_type started_at ended_at chief_complaint symptoms treatment_plan diagnosis icd10_code notes",
    "prescription": "patient_source_key consultation_source_key drug_source_key dose_value dose_unit route_code frequency_code frequency_interval frequency_interval_unit is_prn prn_reason max_single_dose max_daily_dose start_at end_at quantity instructions dosage frequency duration route_display administration_instructions order_priority order_type",
    "allergy": "patient_source_key allergen_name allergen_code allergen_type reaction severity onset_at clinical_status verification_status notes",
    "lab_result": "patient_source_key order_source_key test_code result_value unit reference_low reference_high critical_low critical_high observed_at flag notes",
    "invoice": "patient_source_key invoice_number currency description quantity unit_price total_amount amount_paid due_date",
    "inventory": "item_source_key location_source_key name category sku unit batch_number quantity_on_hand expiry_date unit_cost currency",
    "document": "patient_source_key document_upload member_sha256 media_type byte_count title captured_at",
}
REQUIRED = {
    "patient":"first_name last_name",
    "staff":"first_name last_name",
    "department":"code name",
    "consultation":"patient_source_key staff_source_key consultation_type started_at ended_at diagnosis",
    "prescription":"patient_source_key drug_source_key dose_value dose_unit route_code frequency_code is_prn order_type",
    "allergy":"patient_source_key allergen_name allergen_type severity clinical_status verification_status",
    "lab_result":"patient_source_key order_source_key test_code result_value unit reference_low reference_high observed_at flag",
    "invoice":"patient_source_key invoice_number currency description quantity unit_price total_amount amount_paid",
    "inventory":"item_source_key location_source_key name category unit batch_number quantity_on_hand",
    "document":"patient_source_key document_upload member_sha256 media_type byte_count title",
}

class Rejected(Exception):
    """Only fixed reason codes can leave this module."""

def need(condition, code):
    if not condition:
        raise Rejected(code)

def pick(row, names):
    return {k: row[k] for k in names.split() if k in row}

def decimal(value):
    need(isinstance(value, str) and re.fullmatch(r"-?[0-9]{1,15}(?:\.[0-9]{1,12})?", value), "invalid_decimal")
    return Decimal(value)

def integer(value):
    need(isinstance(value, str) and re.fullmatch(r"[0-9]{1,10}", value), "invalid_integer")
    result = int(value)
    need(result <= 2147483647, "integer_range")
    return result

def moment(value):
    need(isinstance(value, str) and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,6})?(?:Z|[+-][0-9]{2}:[0-9]{2})", value), "timestamp_requires_offset")
    return datetime.fromisoformat(value.replace("Z", "+00:00"))

def check_fields(entity, row):
    need(entity in FIELDS and isinstance(row, dict) and set(row) <= set(FIELDS[entity].split()), "unknown_field_or_domain")
    need(all(v is None or (isinstance(v, str) and 0 < len(v) <= 10000 and "\x00" not in v) for v in row.values()), "invalid_canonical_value")
    need(all(row.get(k) is not None for k in REQUIRED[entity].split()), "missing_required_field")

@dataclass(frozen=True)
class FixtureBindings:
    """Constructed only by the owned test harness; not a wire DTO."""
    organization_id: object
    clinic_id: int
    ids: tuple
    location_keys: tuple

    def resolve(self, kind, key):
        hits = [i for k, s, i in self.ids if k == kind and s == key]
        need(len(hits) == 1 and type(hits[0]) is int and hits[0] > 0, "unresolved_reference")
        return hits[0]

@dataclass(frozen=True)
class Result:
    domain: str
    status: str
    reason: str
    ready_for_import: bool = False
    clinical_writes: bool = False
    manifest_authenticated: bool = False

def _guard(bindings):
    # No route/production path. The runner independently owns the DB process.
    if (not current_app.testing or has_request_context()
            or current_app.config.get("WG_D2A_SYNTHETIC") is not True
            or type(bindings) is not FixtureBindings):
        raise RuntimeError("WG-D2A synthetic sandbox only")
    url = db.engine.url
    if not (url.get_backend_name() == "sqlite" and url.database == ":memory:"
            or url.get_backend_name() == "postgresql" and url.host == "127.0.0.1"
            and url.username == "csp_wgd2" and url.database == "postgres"):
        raise RuntimeError("WG-D2A destination is not an owned test lane")
    if db.session.new or db.session.dirty or db.session.deleted:
        raise RuntimeError("WG-D2A requires clean ORM unit of work")
    clinic = ensure_clinic_active(bindings.clinic_id)
    need(clinic.organization_id == bindings.organization_id, "scope_unavailable")
    return clinic.id

def _patient_ref(b, row):
    return prescription._validate_patient_for_clinic(
        b.resolve("patient", row["patient_source_key"]), b.clinic_id
    )

def _collision(model, clinic_id, field, value):
    if value is not None:
        ident = getattr(model, field)
        need(db.session.scalar(select(model.id).where(
            model.clinic_id == clinic_id, func.lower(func.trim(ident)) == value.strip().lower()
        ).limit(1)) is None, "destination_identity_collision")

def _check_lab_values(row, t):
    """Shared exact numerical and catalogue rules; never release a result."""
    need(t.is_active and t.code == row["test_code"] and t.unit == row["unit"], "lab_catalogue_mismatch")
    lo, hi = decimal(row["reference_low"]), decimal(row["reference_high"])
    need(lo <= hi and t.reference_range is not None, "lab_reference_mismatch")
    match = re.fullmatch(r"\s*(-?[0-9]+(?:\.[0-9]+)?)\s*-\s*(-?[0-9]+(?:\.[0-9]+)?)\s*", t.reference_range)
    need(match is not None and (Decimal(match[1]),Decimal(match[2])) == (lo,hi), "lab_reference_mismatch")
    for k in ("critical_low","critical_high"):
        source = decimal(row[k]) if row.get(k) is not None else None
        need(source == getattr(t,k), "lab_critical_mismatch")
    moment(row["observed_at"]); decimal(row["result_value"])
    s = LabResultCreateSchema.model_validate(dict(result_value=row["result_value"],flag=row["flag"],result_notes=row.get("notes")))
    flag, automatic = lab._resolve_result_flag(test=t,result_value=s.result_value,supplied_flag=LabResultFlag(row["flag"]))
    need(automatic and flag == s.flag, "lab_flag_mismatch")

def _check_invoice_values(row, p, clinic_id):
    """Validate the exact source amounts against CSP billing without posting."""
    qty = integer(row["quantity"])
    price, total, paid = (decimal(row[k]) for k in ("unit_price","total_amount","amount_paid"))
    req = CreateInvoiceRequest.model_validate(dict(patient_id=p.id,currency=row["currency"],
        due_date=row.get("due_date"),items=[dict(description=row["description"],quantity=qty,unit_price=price)]))
    billing._validate_invoice_relationships(clinic_id,p.id)
    billing._validate_invoice_items([x.model_dump() for x in req.items])
    for value in (price,total,paid): billing._validate_money(req.currency,value)
    need(total == qty * price and 0 <= paid <= total, "invoice_reconciliation")
    n=row["invoice_number"]
    need(n.strip()==n and len(n)<=50, "invoice_number_invalid")
    # Invoice number uniqueness is global in the actual DB. Don't disclose
    # whether collision is another tenant's row.
    need(db.session.scalar(select(Invoice.id).where(Invoice.invoice_number==n).limit(1)) is None, "invoice_reference_unavailable")
    need(req.currency == row["currency"], "invoice_currency_invalid")
    return req.currency, qty, price, total, paid

def _check(entity, row, b, clinic_id):
    if entity == "patient":
        p = PatientCreateSchema.model_validate(row)
        patient._validate_fields(p.model_dump(exclude_unset=True), patient._EDITABLE_PATIENT_FIELDS)
        patient._validate_patient_names(p.first_name, p.last_name)
        patient._validate_date_of_birth(p.date_of_birth)
        _collision(Patient, clinic_id, "umrn", p.umrn)
        if p.date_of_birth is not None:
            need(db.session.scalar(select(Patient.id).where(
                Patient.clinic_id == clinic_id, func.lower(func.trim(Patient.first_name)) == p.first_name.strip().lower(),
                func.lower(func.trim(Patient.last_name)) == p.last_name.strip().lower(),
                Patient.date_of_birth == p.date_of_birth).limit(1)) is None, "destination_identity_collision")
    elif entity == "staff":
        s = StaffCreateSchema.model_validate(row)
        staff._ensure_active_clinic(clinic_id)
        need(s.first_name.strip() and s.last_name.strip() and s.user_id is None, "invalid_staff_profile")
        _collision(Staff, clinic_id, "email", s.email)
        if s.phone is not None:
            need(db.session.scalar(select(Staff.id).where(
                Staff.clinic_id == clinic_id, func.lower(func.trim(Staff.first_name)) == s.first_name.strip().lower(),
                func.lower(func.trim(Staff.last_name)) == s.last_name.strip().lower(),
                Staff.phone == s.phone).limit(1)) is None, "destination_identity_collision")
    elif entity == "department":
        d = DepartmentCreateSchema.model_validate(row)
        department._ensure_active_clinic(department._get_clinic(clinic_id))
        department._ensure_unique_code(clinic_id, department._normalize_code(d.code))
        department._ensure_unique_name(clinic_id, department._normalize_name(d.name))
        department._normalize_description(d.description)
    elif entity == "consultation":
        p = _patient_ref(b, row)
        s = b.resolve("staff", row["staff_source_key"])
        start = ConsultationStartSchema.model_validate(dict(
            patient_id=p.id, staff_id=s, **pick(row, "consultation_type chief_complaint symptoms")))
        consultation._validate_consultation_participants(clinic_id=clinic_id,
            patient_id=start.patient_id, staff_id=start.staff_id)
        ConsultationUpdateSchema.model_validate(pick(row, "chief_complaint symptoms diagnosis treatment_plan notes icd10_code"))
        need(bool(row["diagnosis"].strip()), "missing_diagnosis")
        need(moment(row["started_at"]) <= moment(row["ended_at"]), "reversed_time")
        return "historical_attestation_pending"
    elif entity == "prescription":
        p = _patient_ref(b, row)
        c = row.get("consultation_source_key")
        if c is not None:
            prescription._validate_consultation(b.resolve("consultation", c), clinic_id, p.id)
        data = {k: v for k, v in row.items() if not k.endswith("_source_key")}
        for k in ("dose_value", "max_single_dose", "max_daily_dose"):
            if data.get(k) is not None:
                d = decimal(data[k])
                need(d > 0 and Decimal(str(float(d))) == d, "dose_precision")
        for k in ("quantity", "frequency_interval"):
            if data.get(k) is not None: data[k] = integer(data[k])
        for k in ("start_at", "end_at"):
            if data.get(k) is not None: data[k] = moment(data[k])
        need(data["is_prn"] in ("true","false"), "invalid_boolean")
        data["is_prn"] = data["is_prn"] == "true"
        # Existing CSP validates structure; retain the narrower D1 historical
        # invariant explicitly rather than silently relaxing reviewed doses.
        dose = decimal(data["dose_value"])
        single = decimal(data["max_single_dose"]) if data.get("max_single_dose") is not None else None
        daily = decimal(data["max_daily_dose"]) if data.get("max_daily_dose") is not None else None
        need((single is None or single >= dose) and (daily is None or daily >= dose)
             and (single is None or daily is None or daily >= single), "dose_limit_conflict")
        need(bool(data.get("prn_reason")) == data["is_prn"], "prn_reason_conflict")
        drug_id = b.resolve("drug", row["drug_source_key"])
        schema = PrescriptionItemSchema.model_validate(dict(data, drug_id=drug_id))
        prescription._validate_items([schema.model_dump()], clinic_id)
        return "prescriber_and_safety_review_pending"
    elif entity == "allergy":
        p = _patient_ref(b, row)
        s = PatientAllergyCreateSchema.model_validate(pick(row, "allergen_name allergen_code allergen_type reaction severity onset_at notes"))
        if row.get("onset_at") is not None: moment(row["onset_at"])
        clinical = AllergyClinicalStatus(row["clinical_status"])
        verification = AllergyVerificationStatus(row["verification_status"])
        need(not (clinical.value == "active" and verification.value == "refuted"), "allergy_status_conflict")
        name, code, kind = patient._normalized_allergy_identity(
            allergen_name=s.allergen_name, allergen_code=s.allergen_code, allergen_type=s.allergen_type)
        need(patient._find_duplicate_active_allergy(clinic_id=clinic_id, patient_id=p.id,
            allergen_name=name, allergen_code=code, allergen_type=kind) is None, "duplicate_active_allergy")
        return "allergy_attestation_pending"
    elif entity == "lab_result":
        p = _patient_ref(b, row)
        order = lab._get_lab_order(b.resolve("order", row["order_source_key"]), clinic_id)
        need(order.patient_id == p.id, "wrong_patient_order")
        t = lab._get_lab_test(b.resolve("lab_test", row["test_code"]), clinic_id)
        need(t.is_active and t.code == row["test_code"] and t.unit == row["unit"], "lab_catalogue_mismatch")
        i = db.session.scalar(select(LabOrderItem).where(LabOrderItem.order_id == order.id,LabOrderItem.test_id == t.id))
        need(i is not None and i.result_value is None, "order_item_unavailable")
        _check_lab_values(row,t)
        return "result_verification_and_release_pending"
    elif entity == "invoice":
        p = _patient_ref(b, row)
        _check_invoice_values(row,p,clinic_id)
        return "historical_balance_reconciliation_pending"
    elif entity == "inventory":
        item = inventory._validate_item_clinic(inventory._get_item(b.resolve("inventory_item",row["item_source_key"])),clinic_id)
        qty=integer(row["quantity_on_hand"])
        s=InventoryItemCreateSchema.model_validate(dict(**pick(row,"name category sku unit"),initial_quantity=qty))
        need(item.is_active and s.unit==item.unit and s.category==item.category and s.name==item.name
             and (s.sku is None or s.sku==item.sku), "stock_catalogue_mismatch")
        need(row["location_source_key"] in b.location_keys,"unresolved_location")
        data=pick(row,"batch_number expiry_date unit_cost")
        if row.get("unit_cost") is not None:
            cost=decimal(row["unit_cost"])
            need(cost<Decimal("10000000000") and row.get("currency") is not None,"stock_cost_currency")
            billing._validate_money(row["currency"],cost)
        else: need(row.get("currency") is None,"stock_cost_currency")
        batch=InventoryBatchCreateSchema.model_validate(dict(data,item_id=item.id))
        inventory._validate_batch_expiry(batch.expiry_date)
        inventory._validate_non_negative(qty,"quantity_on_hand")
        inventory._validate_stock_invariants(item=item)
        need(db.session.scalar(select(InventoryBatch.id).where(InventoryBatch.item_id==item.id,
            InventoryBatch.batch_number==batch.batch_number).limit(1)) is None,"stock_batch_collision")
        return "location_and_stock_reconciliation_pending"
    elif entity == "document":
        _patient_ref(b,row)
        need(re.fullmatch("[0-9a-f]{64}",row["member_sha256"]) and integer(row["byte_count"])>0
             and row["media_type"] in {"pdf","png","jpeg","tiff"} and row["title"].strip(), "document_metadata_invalid")
        if row.get("captured_at") is not None: moment(row["captured_at"])
        # No generic clinical-document ingest service exists. Metadata is NOT
        # proof of safe bytes, scanner clearance, authorization or storage.
        return "protected_document_ingest_pending"
    return None

def validate_fixture(entity, row, bindings):
    """Run read-only CSP rules; return only fixed result labels.

    Caller cannot obtain import approval. Unexpected database/programming
    errors intentionally propagate as a failed run rather than false GREEN.
    """
    domain = entity if isinstance(entity, str) and entity in FIELDS else "unknown"
    try:
        with db.session.no_autoflush:
            clinic_id = _guard(bindings)
            check_fields(domain,row)
            hold = _check(domain,row,bindings,clinic_id)
        if db.session.new or db.session.dirty or db.session.deleted:
            raise RuntimeError("Validator produced pending mutation")
        return Result(domain,"held" if hold else "domain_checked",hold or "domain_rules_passed")
    except Rejected as exc:
        return Result(domain,"rejected",str(exc))
    except (DomainError,SchemaError,InvalidOperation,ValueError):
        # No exception strings, personal fields or cross-tenant identifiers.
        return Result(domain,"rejected","domain_rule_rejected")
