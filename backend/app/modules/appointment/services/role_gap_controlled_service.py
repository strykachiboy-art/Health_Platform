"""Controlled medication attestation policy; never a legal licence or generic role grant.
The synthetic candidate requires an explicit per-clinic policy with drug and
credentialed staff allowlists. Existing safety/stock/order services remain in charge.
"""
import hashlib,json
from datetime import datetime, timezone
from decimal import Decimal
from flask import current_app,has_app_context,g,has_request_context
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.audit_enums import AuditAction
from app.core.exceptions import ConflictError,ValidationError
from app.core.audit.services.audit_service import create_audit_log
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.appointment.models.role_gap_clinical_models import ControlledPrescriptionAttestation
from app.modules.staff.models.staff_model import Staff
from app.modules.pharmacy.models.pharmacy_model import Drug
from app.modules.prescription.models.prescription_model import PrescriptionItem


def enabled():return has_app_context() and current_app.testing and current_app.config.get('ROLE_GAP01_CONTROLLED_ATTESTATION_ENABLED') is True

def controlled(drug):
    if drug is None:raise ConflictError('Medication catalog unavailable')
    if getattr(getattr(drug,'category',None),'value',getattr(drug,'category',None))=='controlled_substance' and drug.is_controlled is not True:
        raise ConflictError('Medication classification requires review')
    return drug.is_controlled is True

def deny():raise ConflictError('Controlled medication authority or attestation unavailable')

def policy(clinic):
    if not enabled():deny()
    configs=current_app.config.get('ROLE_GAP01_CONTROLLED_POLICIES')
    if type(configs) is not dict:deny()
    p=configs.get(str(clinic))
    if type(p) is not dict or set(p)!={'revision','drug_ids','prescriber_staff_ids','pharmacist_staff_ids','ambulance_prescriber_staff_ids','ambulance_crew_staff_ids'}:deny()
    rev=p['revision']
    if type(rev) is not str or not 1<=len(rev)<=64 or not rev.strip():deny()
    for k in set(p)-{'revision'}:
        if type(p[k]) is not list or any(type(i) is not int or i<=0 for i in p[k]):deny()
    return p

def require(clinic,staff_id,role,key,drugs,*,request_actor=True):
    p=policy(clinic)
    if staff_id not in p[key] or not set(drugs)<=set(p['drug_ids']):deny()
    staff=db.session.get(Staff,staff_id,populate_existing=True)
    if staff is None or staff.clinic_id!=clinic or staff.user_id is None:deny()
    u=require_eligible_staff(clinic,staff.user_id)
    if u.role not in role or u.staff is None or u.staff.id!=staff_id:deny()
    if request_actor and (not has_request_context() or getattr(g,'current_user_id',None)!=u.id):deny()
    return p,u

def pre_prescription(clinic,staff_id,drugs,items,attested,expires_at):
    if not enabled():
        if attested is not None:deny()
        return None
    ids=[d.id for d in drugs if controlled(d)]
    if not ids:
        if attested is not None:raise ValidationError('No controlled medication to attest')
        return None
    if attested is not True or expires_at is None:deny()
    p,u=require(clinic,staff_id,(Role.DOCTOR,),'prescriber_staff_ids',ids)
    for entry in items:
        if entry['drug_id'] in ids and any(entry.get(k) is None or entry.get(k)=='' for k in ('dose_value','dose_unit','route_code','frequency_code','quantity')):deny()
    return p['revision'],u.id

def normalize(v):
    if isinstance(v,Decimal):return format(v.normalize(),'f')
    if isinstance(v,datetime):return (v.replace(tzinfo=timezone.utc) if v.tzinfo is None else v.astimezone(timezone.utc)).isoformat()
    if isinstance(v,list):return [normalize(x) for x in v]
    if isinstance(v,dict):return {k:normalize(x) for k,x in v.items()}
    return v

def rx_digest(rx):
    # Bind all medication fields and catalogue classification, not only drug ID.
    rows=PrescriptionItem.query.filter_by(prescription_id=rx.id).order_by(PrescriptionItem.id).all()
    items=[]
    for row in rows:
        db.session.refresh(row)
        drug=db.session.get(Drug,row.drug_id,populate_existing=True)
        if drug is None:deny()
        items.append({'fields':{col.name:normalize(getattr(row,col.name)) for col in row.__table__.columns},
                      'controlled':controlled(drug),'name':drug.name,'strength':drug.strength})
    return hashlib.sha256(json.dumps({'clinic_id':rx.clinic_id,'patient_id':rx.patient_id,'prescribed_by_id':rx.prescribed_by_id,
        'id':rx.id,'consultation_id':rx.consultation_id,'expires_at':normalize(rx.expires_at),'notes':rx.notes,'items':items},sort_keys=True,separators=(',',':'),allow_nan=False).encode()).hexdigest()

def seal_rx(rx,authorization):
    if authorization is None:return
    revision,uid=authorization;sha=rx_digest(rx)
    db.session.add(ControlledPrescriptionAttestation(prescription_id=rx.id,clinic_id=rx.clinic_id,patient_id=rx.patient_id,staff_id=rx.prescribed_by_id,
        user_id=uid,policy_revision=revision,content_sha256=sha,attested_at=datetime.now(timezone.utc)))
    create_audit_log(action=AuditAction.CREATE,entity_type='ControlledPrescriptionAttestation',entity_id=rx.id,clinic_id=rx.clinic_id,patient_id=rx.patient_id,user_id=uid,
        description='Authenticated controlled prescription attestation',new_value={'policy_revision':revision,'content_sha256':sha})

def dispense_check(rx,staff,items_by_id,attested):
    if not enabled():
        if attested is not None:deny()
        # Never bypass staged authorization by turning the test flag off.
        if has_app_context() and current_app.testing and db.session.get(ControlledPrescriptionAttestation,rx.id) is not None:deny()
        return None
    proof=db.session.get(ControlledPrescriptionAttestation,rx.id)
    ids=[i.drug_id for i in items_by_id.values() if controlled(db.session.get(Drug,i.drug_id,populate_existing=True))]
    if not ids and proof is None:
        if attested is not None:raise ValidationError('No controlled medication to attest')
        return None
    # Mixed prescriptions and changed catalogue classifications cannot bypass the seal.
    if attested is not True or proof is None or proof.content_sha256!=rx_digest(rx):deny()
    all_ids=[i.drug_id for i in PrescriptionItem.query.filter_by(prescription_id=rx.id).all() if controlled(db.session.get(Drug,i.drug_id,populate_existing=True))]
    if not all_ids:deny()
    p,u=require(rx.clinic_id,staff.id,(Role.PHARMACIST,),'pharmacist_staff_ids',all_ids)
    if (proof.clinic_id,proof.patient_id,proof.staff_id,proof.policy_revision)!=(rx.clinic_id,rx.patient_id,rx.prescribed_by_id,p['revision']):deny()
    _,issuer=require(rx.clinic_id,rx.prescribed_by_id,(Role.DOCTOR,),'prescriber_staff_ids',all_ids,request_actor=False)
    if proof.user_id!=issuer.id or proof.user_id==u.id:deny()
    return {'policy_revision':p['revision'],'prescription_sha256':proof.content_sha256,'pharmacist_user_id':u.id}

def ambulance_authorization(trip,drug,doctor,crew):
    if not controlled(drug):return None
    p,_=require(trip.clinic_id,doctor.staff.id,(Role.DOCTOR,),'ambulance_prescriber_staff_ids',[drug.id],request_actor=False)
    require(trip.clinic_id,crew.staff.id,(Role.PARAMEDIC,Role.EMT),'ambulance_crew_staff_ids',[drug.id],request_actor=False)
    return p['revision']

def ambulance_administer(trip,drug,doctor,crew,record):
    revision=ambulance_authorization(trip,drug,doctor,crew)
    if revision!=record.get('controlled_policy_revision'):deny()
    return revision

def ambulance_catalog_ids(trip,doctor):
    if not enabled():return []
    try:p,_=require(trip.clinic_id,doctor.staff.id,(Role.DOCTOR,),'ambulance_prescriber_staff_ids',[],request_actor=False)
    except ConflictError:return []
    return p['drug_ids']
