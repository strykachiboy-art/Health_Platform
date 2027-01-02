"""D2B internal synthetic-only D1 -> Flask validation; never clinical import.

The only input bytes are consumed directly from our owned Rust process, not
from a web request or saved approval blob. The destination models materialized
for dependency validation are disposable SAVEPOINT fixtures, always rolled
back. No patient/staff account, clinical attestation, payment, release or
stock movement is created. D2B validates the qualified A11 synthetic site.
"""
from collections import Counter, defaultdict
from dataclasses import replace
from datetime import timezone
from decimal import Decimal
import hashlib
import json
import os
from pathlib import Path
import subprocess

from flask import current_app, has_request_context
from sqlalchemy import func, select
from app.extensions import db
from app.core.currency_catalogue import currency_minor_units
from app.modules.patient.models.patient_model import Patient
from app.modules.staff.models.staff_model import Staff
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.lab.models.lab_model import LabOrder, LabOrderItem
from app.modules.patient.schemas.patient_schema import PatientCreateSchema
from app.modules.staff.schemas.staff_schema import StaffCreateSchema
from .domain_validation import FixtureBindings, _guard, moment, validate_fixture

CONTRACT = "wg-d2b-handoff.v1"
TENANT = "00000000-0000-4000-8000-000000000001"
MAX_BYTES = 13 * 1024 * 1024
DOMAINS = ("patient", "staff", "department", "consultation", "prescription",
           "allergy", "lab_result", "invoice", "inventory", "document")


def _require(ok):
    if not ok:
        raise RuntimeError("D2B authenticated fixture reconciliation failed")


def _json(v):
    return json.dumps(v, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def _hash(v):
    return hashlib.sha256(_json(v).encode()).hexdigest()


def _guard_bridge(bindings):
    _require(current_app.testing and not has_request_context()
             and current_app.config.get("WG_D2B_SYNTHETIC") is True)
    _require(type(bindings) is FixtureBindings)
    _guard(bindings)
    # Server-owned catalogue bindings only; no caller-supplied clinical IDs.
    _require(set((k, s) for k, s, _ in bindings.ids) ==
             {("drug","DRUG-FIXTURE"),("lab_test","SYN-TEST"),("inventory_item","ITEM-1")}
             and len(bindings.ids) == 3 and bindings.location_keys == ("LOC-1","LOC-2"))


def _run_pipe(directory, key):
    """Read current approval only; keys/rows never written to log or report."""
    root = Path(directory).resolve(strict=True)
    binary = Path(current_app.config["WG_D2B_BINARY"]).resolve(strict=True)
    _require(binary.is_file() and (root/"fixture.sqlite").is_file()
             and not (root/"fixture.sqlite").is_symlink())
    req = (root/"request.json").read_bytes()
    _require(len(req) <= 65536)
    request = json.loads(req)
    _require(set(request) == {"contract","scope","workspace","manifest","manifest_sha256",
                             "report_sha256","review_sha256","job","epoch"})
    _require(request["contract"] == CONTRACT and request["scope"]["tenant"] == TENANT
             and request["scope"]["clinic"] == 11)
    allowed = {"PATH","SYSTEMROOT","WINDIR","TEMP","TMP","USERPROFILE","HOME","PATHEXT","COMSPEC"}
    env = {k:v for k,v in os.environ.items() if k.upper() in allowed}
    env.update(CSP_WG_D2B_SYNTHETIC_PIPE="1", CSP_WG_SYNTHETIC_KEY_BASE64=key)
    completed = subprocess.run([str(binary),"--synthetic-only","domain-handoff",str(root/"fixture.sqlite")],
                               input=req, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               env=env, timeout=60, check=False)
    _require(completed.returncode == 0 and len(completed.stdout) <= MAX_BYTES+1)
    proof = json.loads(completed.stdout)
    _require(all(proof.get(k) == v for k,v in request.items())
             and proof.get("synthetic_only") is True
             and all(proof.get(k) is False for k in ("destination_validated","ready_for_import","clinical_writes")))
    return proof


def _fact(c):
    v = c["values"]
    if c["entity"] == "invoice":
        n = currency_minor_units(v["currency"])
        scale = Decimal(10)**n
        amounts = [Decimal(v[k])*scale for k in ("total_amount","amount_paid")]
        _require(all(x.is_finite() and x == x.to_integral_value() for x in amounts))
        return ("invoice",v["currency"],n), int(amounts[0]), int(amounts[1])
    if c["entity"] == "inventory":
        return ("stock",_json([v[k] for k in ("item_source_key","location_source_key","batch_number","unit")]),0), int(v["quantity_on_hand"]), 0
    if c["entity"] == "document":
        e = c["document_evidence"]
        _require(e["member_sha256"] == v["member_sha256"] and e["media_type"] == v["media_type"]
                 and e["upload"] == v["document_upload"] and e["bytes"] == int(v["byte_count"]))
        return ("document_bytes",e["media_type"],0), e["bytes"], 0
    return None


def _totals(rows):
    grouped = defaultdict(lambda:[0,0,0])
    for c in rows:
        fact = _fact(c)
        if fact is not None:
            key,a,b = fact
            v=grouped[key]; v[0]+=1; v[1]+=a; v[2]+=b
    return [{"kind":k[0],"key":k[1],"minor_units":k[2],"records":v[0],"primary":str(v[1]),"secondary":str(v[2])}
            for k,v in sorted(grouped.items())]


def _partition(proof):
    report = proof["report"]
    candidates = proof["candidates"]
    outcomes = report["outcomes"]
    _require(report["manifest_sha256"] == proof["manifest_sha256"]
             and report["exact_partition"] is True and report["foreign_keys_verified"] is True
             and report["destination_validated"] is False and report["ready_for_import"] is False
             and 0 < len(candidates) == len(outcomes) <= 4096)
    by_id = {}
    for c in candidates:
        _require(c["tenant"]==TENANT and c["clinic"]==11 and c["workspace"]==proof["workspace"]
                 and c["entity"] in DOMAINS)
        k = _hash([proof["manifest_sha256"],c["dataset"],c["mapping_sha256"],c["source_sha256"],c["source_row_sha256"],c["row"]])
        _require(k not in by_id);by_id[k]=c
    result = []
    seen=set()
    for o in outcomes:
        k=o["row_id"];_require(k in by_id and k not in seen);seen.add(k)
        c=by_id[k]
        _require(all(o[x]==c[x] for x in ("dataset","entity","mapping_version","mapping_sha256","source_sha256","source_row_sha256","row")))
        _require(o["disposition"]==("excluded" if c["excluded"] is not None else "accepted"))
        result.append((o,c))
    accepted=[c for o,c in result if o["disposition"]=="accepted"]
    excluded=[c for o,c in result if o["disposition"]=="excluded"]
    _require(report["counts"]==dict(source=len(result),accepted=len(accepted),excluded=len(excluded),rejected=0)
             and bool(accepted) and report["source_totals"]==_totals(accepted)
             and report["accepted_totals"]==report["source_totals"] and report["rejected_totals"]==[]
             and report["excluded_finance_or_stock_rows"]==sum(c["entity"] in ("invoice","inventory") for c in excluded)
             and report["excluded_document_rows"]==sum(c["entity"]=="document" for c in excluded))
    by_entity={}
    for o,c in result:
        k=c["entity"];n=by_entity.setdefault(k,dict(source=0,accepted=0,rejected=0,excluded=0))
        n["source"]+=1;n[o["disposition"]]+=1
    _require(by_entity==report["by_entity"] and report["relation_edges"]==sum(len(o["dependency_row_ids"]) for o,_ in result))
    return sorted(result,key=lambda pair:(DOMAINS.index(pair[1]["entity"]),pair[0]["row_id"]))


def _materialize(entity, c, bindings):
    """Test only: create exact dependency stubs, never a real import."""
    v=c["values"]; key=c["source_key"];_require(isinstance(key,str))
    clinic=bindings.clinic_id
    if entity=="patient":
        obj=Patient(clinic_id=clinic,patient_number="WG-FIX-"+_hash([clinic,key])[:32],**PatientCreateSchema.model_validate(v).model_dump(exclude_unset=True))
    elif entity=="staff":
        obj=Staff(clinic_id=clinic,**StaffCreateSchema.model_validate(v).model_dump(exclude_unset=True))
    elif entity=="consultation":
        obj=Consultation(clinic_id=clinic,patient_id=bindings.resolve("patient",v["patient_source_key"]),
                         staff_id=bindings.resolve("staff",v["staff_source_key"]),
                         started_at=moment(v["started_at"]).astimezone(timezone.utc).replace(tzinfo=None),
                         ended_at=moment(v["ended_at"]).astimezone(timezone.utc).replace(tzinfo=None))
    else:
        return bindings
    db.session.add(obj);db.session.flush()
    if entity in ("patient","staff"):_require(obj.user_id is None)
    return replace(bindings,ids=bindings.ids+((entity,key,obj.id),))


def _lab_fixture(bindings):
    # The exact D1 A11 fixture registry qualifies O-1 for P-1 and SYN-TEST.
    # Never remap an existing destination order or fabricate an attestation.
    if not any(k=="patient" and s=="P-1" for k,s,_ in bindings.ids):
        return bindings
    if not any(k=="staff" and s=="S-1" for k,s,_ in bindings.ids):
        return bindings
    order=LabOrder(clinic_id=bindings.clinic_id,patient_id=bindings.resolve("patient","P-1"),
                   ordered_by_id=bindings.resolve("staff","S-1"))
    db.session.add(order);db.session.flush()
    db.session.add(LabOrderItem(order_id=order.id,test_id=bindings.resolve("lab_test","SYN-TEST")))
    db.session.flush()
    return replace(bindings,ids=bindings.ids+(("order","O-1",order.id),))


def validate_current_manifest(directory, key, bindings):
    """Only the owned synthetic test lane can call this. No saved proof replay."""
    _guard_bridge(bindings)
    proof=_run_pipe(directory,key)
    rows=_partition(proof)
    result=[]; buckets=defaultdict(list); dispositions={}
    tx=db.session.begin_nested()
    try:
        bound=bindings
        for o,c in rows:
            entity=c["entity"];v=c["values"]; rid=o["row_id"]
            if o["disposition"]=="excluded":
                status, reason="excluded","explicit_reviewed_source_exclusion"
            elif any(dispositions.get(x)=="rejected" for x in o["dependency_row_ids"]):
                status,reason="rejected","dependency_domain_rejected"
            else:
                if entity=="lab_result" and not any(k=="order" for k,_,_ in bound.ids):
                    bound=_lab_fixture(bound)
                outcome=validate_fixture(entity,v,bound)
                status,reason=outcome.status,outcome.reason
                # Actual patient UMRN is globally unique. Never reveal another
                # clinic's identity or let a dependency silently bind to it.
                if entity=="patient" and status=="domain_checked" and v.get("umrn") is not None:
                    collision=db.session.scalar(select(Patient.id).where(
                        func.lower(func.trim(Patient.umrn))==v["umrn"].strip().lower()).limit(1))
                    if collision is not None: status,reason="rejected","patient_reference_unavailable"
                if status!="rejected" and entity in ("patient","staff","consultation"):
                    bound=_materialize(entity,c,bound)
            dispositions[rid]=status
            result.append(dict(row_id=rid,domain=entity,status=status,reason=reason))
            if status!="excluded":buckets[status].append(c)
    finally:
        tx.rollback()
    # Reauthenticate after domain checks to fence changed source, review,
    # worker generation or lease. No later import authority is implied.
    _require(proof==_run_pipe(directory,key))
    totals={k:_totals(buckets[k]) for k in ("domain_checked","held","rejected")}
    _require(_totals([c for k in buckets for c in buckets[k]])==proof["report"]["source_totals"])
    # Stock grouping keys may contain source identifiers; expose only hashes.
    for groups in totals.values():
        for group in groups:
            if group["kind"]=="stock":group["key"]=_hash(group["key"])
    counts=dict(Counter(r["status"] for r in result))
    return dict(contract=CONTRACT,manifest_sha256=proof["manifest_sha256"],
                report_sha256=proof["report_sha256"],review_sha256=proof["review_sha256"],
                manifest_authenticated=True,counts=counts,rows=result,totals=totals,
                synthetic_fixture_rollback=True,ready_for_import=False,clinical_writes=False)
