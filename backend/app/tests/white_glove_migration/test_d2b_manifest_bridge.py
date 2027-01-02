"""Real Rust CLI + actual CSP SQLAlchemy destination, on owned test DB only."""
import base64
import json
import os
from pathlib import Path
import sqlite3
import subprocess
from dataclasses import replace

import pytest
from sqlalchemy import select,func,event
from app.modules.white_glove_migration.manifest_bridge import validate_current_manifest
from app.modules.patient.models.patient_model import Patient,PatientAllergy
from app.modules.staff.models.staff_model import Staff
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.lab.models.lab_model import LabOrder,LabOrderItem
from app.modules.inventory.models.inventory_model import InventoryBatch
from app.modules.billing.models.billing_model import Invoice
from app.tests.white_glove_migration.test_d2a_domain_validation import world

KEY=base64.b64encode(bytes([7])*32).decode()
MODELS=(Patient,Staff,Consultation,LabOrder,LabOrderItem,Invoice,PatientAllergy,InventoryBatch)

@pytest.fixture
def bridge(app,world,tmp_path,request):
    binary=Path(os.environ["CSP_WG_D2B_RUST_BIN"])
    helper=Path(os.environ["CSP_WG_D2B_RUST_TEST"])
    app.config.update(WG_D2B_SYNTHETIC=True,WG_D2B_BINARY=str(binary))
    fixture=tmp_path/"owned";fixture.mkdir()
    keep={"PATH","SYSTEMROOT","WINDIR","TEMP","TMP","USERPROFILE","HOME","PATHEXT","COMSPEC"}
    env={k:v for k,v in os.environ.items() if k.upper() in keep}
    env["CSP_WG_D2B_FIXTURE_DIR"]=str(fixture)
    if getattr(request,"param",None)=="excluded":env["CSP_WG_D2B_EXCLUSION_FIXTURE"]="1"
    p=subprocess.run([str(helper),"--exact","d2b_fixture_helper","--ignored","--test-threads=1"],
                     env=env,capture_output=True,timeout=60)
    assert p.returncode==0 and b"1 passed; 0 failed" in p.stdout, "Rust owned fixture creation failed"
    assert {x.name for x in fixture.iterdir()}=={"fixture.sqlite","request.json"}
    b=replace(world["b"],ids=tuple(x for x in world["b"].ids if (x[0],x[1]) in {
        ("drug","DRUG-FIXTURE"),("lab_test","SYN-TEST"),("inventory_item","ITEM-1")}))
    return fixture,b

def run(bridge,key=KEY):
    return validate_current_manifest(bridge[0],key,bridge[1])

def counts(db):
    return [db.session.scalar(select(func.count()).select_from(m)) for m in MODELS]

def test_two_real_d1_to_flask_passes_rollback_and_reconcile(db,bridge):
    before=counts(db)
    def no_commit(_):
        raise AssertionError("No commit during bridge validation")
    event.listen(db.engine,"commit",no_commit)
    try:
        a=run(bridge);b=run(bridge)
    finally:
        event.remove(db.engine,"commit",no_commit)
    assert a==b
    assert a["counts"]=={"domain_checked":3,"held":7},a
    assert a["manifest_authenticated"] and a["synthetic_fixture_rollback"]
    assert not a["ready_for_import"] and not a["clinical_writes"]
    assert counts(db)==before
    assert a["totals"]["domain_checked"]==[] and a["totals"]["rejected"]==[]
    g={x["kind"]:x for x in a["totals"]["held"]}
    assert (g["invoice"]["key"],g["invoice"]["primary"],g["invoice"]["secondary"])==("NGN","3702","1000")
    assert g["stock"]["primary"]=="12" and len(g["stock"]["key"])==64
    assert g["document_bytes"]["primary"]==str(len(b"%PDF-1.4\nsynthetic opaque bytes"))
    assert "Synthetic Patient" not in str(a) and "P-MRN" not in str(a)
    assert db.session.scalar(select(func.count()).select_from(Patient).where(Patient.umrn=="P-MRN"))==0

def test_foreign_global_patient_mrn_and_dependencies_held(db,world,bridge):
    world["foreign_p"].umrn="P-MRN";db.session.commit()
    before=counts(db);r=run(bridge)
    status={x["domain"]:x for x in r["rows"]}
    assert status["patient"]["reason"]=="patient_reference_unavailable"
    for domain in ("consultation","prescription","allergy","lab_result","invoice","document"):
        assert status[domain]["reason"]=="dependency_domain_rejected"
    assert counts(db)==before and not r["ready_for_import"]

def test_actual_catalogue_drift_is_rejected(db,world,bridge):
    world["test"].unit="mmol/L";world["drug"].is_active=False;db.session.commit()
    before=counts(db);r=run(bridge)
    outcome={x["domain"]:x["status"] for x in r["rows"]}
    assert outcome["lab_result"]==outcome["prescription"]=="rejected"
    assert r["counts"]=={"domain_checked":3,"held":5,"rejected":2}
    assert counts(db)==before

def test_wrong_key_and_modified_review_fail(db,bridge):
    before=counts(db)
    with pytest.raises(RuntimeError,match="reconciliation failed"):
        run(bridge,base64.b64encode(bytes([8])*32).decode())
    p=bridge[0]/"request.json";r=json.loads(p.read_bytes())
    r["review_sha256"]="0"*64;p.write_text(json.dumps(r),encoding="utf-8")
    with pytest.raises(RuntimeError,match="reconciliation failed"):run(bridge)
    assert counts(db)==before

def test_revoked_reviewer_and_no_plaintext_replay(db,bridge):
    before=counts(db);run(bridge)
    with sqlite3.connect(bridge[0]/"fixture.sqlite") as conn:
        conn.execute("UPDATE authority SET active=0 WHERE actor=103")
    with pytest.raises(RuntimeError,match="reconciliation failed"):run(bridge)
    assert counts(db)==before

def test_denies_prebound_clinical_ids_and_request_context(app,db,world,bridge):
    before=counts(db)
    with pytest.raises(RuntimeError,match="reconciliation failed"):
        validate_current_manifest(bridge[0],KEY,world["b"])
    with app.test_request_context():
        with pytest.raises(RuntimeError,match="reconciliation failed"):run(bridge)
    app.config["WG_D2B_SYNTHETIC"]=False
    with pytest.raises(RuntimeError,match="reconciliation failed"):run(bridge)
    assert counts(db)==before

@pytest.mark.parametrize("bridge",["excluded"],indirect=True)
def test_reviewed_excluded_invoice_never_counted_as_known_amount(db,bridge):
    before=counts(db);r=run(bridge)
    assert r["counts"]=={"domain_checked":1,"held":1,"excluded":1}
    assert r["totals"]["held"]==[dict(kind="invoice",key="NGN",minor_units=2,records=1,primary="3702",secondary="1000")]
    assert counts(db)==before
