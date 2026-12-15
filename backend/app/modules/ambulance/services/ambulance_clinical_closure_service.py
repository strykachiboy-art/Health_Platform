"""Signed ePCR and medication evidence; no automatic clinical decisions.
The doctor authorizes an exact single-use instruction. The assigned clinical
recorder confirms the actual administration or a terminal nonadministration.
Existing inpatient eMAR and documentary verbal order semantics stay unchanged.
"""
from datetime import datetime, timezone
from decimal import Decimal
import re
import time
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.ambulance_enums import TripStatus
from app.core.exceptions import ConflictError, ValidationError
from app.core.utils.decorators import transactional
from app.core.audit.services.audit_service import create_audit_log
from app.core.enums.audit_enums import AuditAction
from app.modules.ambulance.models.ambulance_model import (AmbulanceTrip,AmbulanceTripRecord,AmbulanceClosureEvent,
    AmbulanceClinicalSeal,AmbulanceChartPublication,AmbulanceVerbalOrder)
from app.modules.ambulance.services import ambulance_record_service as records, ambulance_closure_common as c
from app.modules.ambulance.services import operational_team_service as team
from app.modules.patient.models.patient_model import Patient
from app.modules.staff.models.staff_model import Staff
from app.modules.pharmacy.models.pharmacy_model import Drug
from app.modules.chat.services.chat_management_service import require_eligible_staff

CARE={TripStatus.AT_PICKUP,TripStatus.PATIENT_ON_BOARD,TripStatus.EN_ROUTE_TO_DESTINATION}
TERMINAL={'administered','held','refused','cancelled','expired'}


def dose(value):
    if type(value) is not str or not re.fullmatch(r'(?:0|[1-9][0-9]{0,7})(?:\.[0-9]{1,4})?',value) or Decimal(value)<=0:
        records.invalid()
    return format(Decimal(value).normalize(),'f')


def patient(trip,active=True):
    p=db.session.get(Patient,trip.patient_id) if trip.patient_id else None
    if p is None or p.clinic_id!=trip.clinic_id or (active and not p.is_active): records.deny()
    return p


def crew(trip,sid):
    s=db.session.get(Staff,sid)
    if s is None or s.clinic_id!=trip.clinic_id or s.user_id is None: records.deny()
    a=require_eligible_staff(trip.clinic_id,s.user_id)
    if a.staff is None or a.staff.id!=sid or not c.clinical_crew(trip,a): records.deny()
    return a


def med_safety(trip, drug_id, payload, *, allow_ack):
    # Reuse the actual patient context and existing safety evaluators. Existing
    # inpatient administration/dispensing contracts are not repurposed.
    from app.core.clinical_safety.services.clinical_safety_context_service import build_clinical_safety_context
    from app.core.clinical_safety.services.medication_safety_service import evaluate_medication_safety, evaluate_structured_medication_items
    from app.modules.prescription.services.prescription_service import _enforce_required_clinical_safety_actions, _matched_clinical_rule_summaries
    at=c.now()
    ctx=build_clinical_safety_context(clinic_id=trip.clinic_id,patient_id=trip.patient_id,evaluation_at=at).to_dict()
    # Consider previously administered medications as well as current chart meds.
    given=c.meds(trip).filter_by(action='administered').all()
    ctx['medication_ids']=sorted(set(ctx.get('medication_ids',[]))|{g.drug_id for g in given})
    proposed={'drug_id':drug_id,'dose_value':float(Decimal(payload['dose_value'])),'dose_unit':payload['dose_unit'],
              'route_code':payload['route_code'],'frequency_occurrences':1,'frequency_code':'once'}
    overall=evaluate_medication_safety(clinic_id=trip.clinic_id,medication_ids=[drug_id],context=ctx,evaluation_at=at)
    items=evaluate_structured_medication_items(clinic_id=trip.clinic_id,medication_ids=[drug_id],context=ctx,proposed_medications=[proposed],evaluation_at=at)
    if overall.blocked or any(i.blocked for i in items): raise ValidationError('Medication blocked by clinical safety rules')
    # Match the rule evidence, not a timestamp or a generic 'approved' bit.
    fingerprint=c.digest({'medication_ids':list(overall.medication_ids),'interactions':list(overall.known_interactions),
        'overall':_matched_clinical_rule_summaries(overall),
        'items':[_matched_clinical_rule_summaries(i) for i in items],
        'outcome':overall.outcome,'item_outcomes':[str(i.outcome) for i in items]})
    if not allow_ack and payload.get('safety_result',{}).get('fingerprint')!=fingerprint:
        raise ConflictError('Medication safety evidence changed; physician review required')
    _enforce_required_clinical_safety_actions(prescription_evaluation=overall,item_evaluations=items,
        acknowledged=payload.get('safety_acknowledged') is True,justification=payload.get('safety_justification'))
    return {'overall':overall.outcome,'items':[str(i.outcome) for i in items],'fingerprint':fingerprint}


def drug_for(trip,drug_id):
    drug=db.session.get(Drug,drug_id,populate_existing=True)
    if drug is None or not drug.is_active or drug.clinic_id not in (None,trip.clinic_id): records.deny()
    # Controlled-drug authority is not silently granted by this feature.
    # The dedicated controlled prescribing contract belongs to ROLE-GAP01 B2.
    from app.modules.appointment.services import role_gap_controlled_service as controlled
    if controlled.controlled(drug) and not controlled.enabled(): controlled.deny()
    return drug


def med_read_scope(clinic,tid,uid,lock=False):
    a,t=c.scoped_trip(clinic,tid,uid,lock=lock)
    patient(t,active=False)
    if not (c.clinical_crew(t,a) or c.position(t,a,{'lead_doctor','support_doctor','receiving_nurse'})):
        records.deny()
    if t.status not in CARE|{TripStatus.COMPLETED,TripStatus.CANCELLED}: records.deny()
    return a,t


def medication_history(clinic,tid,uid,after):
    a,t=med_read_scope(clinic,tid,uid)
    rows=c.meds(t).filter(AmbulanceClosureEvent.revision>after).order_by(AmbulanceClosureEvent.revision).limit(31).all()
    return {'trip_id':t.id,'patient_id':t.patient_id,'latest_revision':c.latest(t),'items':[c.wire(r) for r in rows[:30]],
        'has_next':len(rows)>30,'next_after_revision':rows[29].revision if len(rows)>30 else None,
        'allowed_actions':(['authorize','cancelled','expired','correct'] if c.lead(t,a) and t.status in CARE else
            ['administered','held','refused'] if c.clinical_crew(t,a) and t.status in CARE else ['correct'] if c.lead(t,a) and t.status==TripStatus.COMPLETED else [])}


@transactional
def medication_write(clinic,tid,uid,raw):
    a,t=med_read_scope(clinic,tid,uid,lock=True)
    action,rev,rkey,rsha=c.envelope(raw)
    physician=c.lead(t,a);clinical=c.clinical_crew(t,a)
    if action not in TERMINAL|{'authorize','correct'}: records.invalid()
    if (action in ('authorize','cancelled','expired','correct') and not physician) or (action in ('administered','held','refused') and not clinical): records.deny()
    old=c.replay(t,a,rkey,rsha)
    if old is not None:
        if old.action!=action or old.patient_id!=t.patient_id or (clinical and old.actor_staff_id!=a.staff.id): records.deny()
        return c.wire(old),200
    if t.status not in CARE and not (action=='correct' and t.status==TripStatus.COMPLETED): records.deny()
    if action!='correct': patient(t)
    p=raw['payload'];now=int(time.time());target=None
    if action=='authorize':
        records.exact(p,{'drug_id','dose_value','dose_unit','route_code','instructions','crew_staff_id','expires_at','verbal_order_id',
                         'safety_acknowledged','safety_justification','attested'})
        if raw['target_id'] is not None or p['attested'] is not True or type(p['safety_acknowledged']) is not bool: records.invalid()
        drug=drug_for(t,records.integer(p['drug_id']));drug_id=drug.id
        assigned=crew(t,records.integer(p['crew_staff_id']))
        from app.modules.appointment.services import role_gap_controlled_service as controlled
        controlled_revision=controlled.ambulance_authorization(t,drug,a,assigned)
        if c.meds(t).filter_by(action='authorize').count()>=200: raise ConflictError('Medication record limit reached; clinical review required')
        # Prevent two outstanding orders for the same drug in this trip.
        if any(o.drug_id==drug.id for o in c.pending(t)): raise ConflictError('An unresolved order exists for this medication')
        verbal=p['verbal_order_id']
        if verbal is not None:
            v=db.session.get(AmbulanceVerbalOrder,records.integer(verbal))
            if v is None or (v.clinic_id,v.trip_id,v.patient_id,v.doctor_user_id,v.recorder_user_id)!=(clinic,t.id,t.patient_id,a.id,assigned.id) or v.confirmed_at is None: records.deny()
            if any(o.payload.get('verbal_order_id')==verbal for o in c.meds(t).filter_by(action='authorize').all()): raise ConflictError('Verbal documentation already linked to an order')
        justification=p['safety_justification']
        if justification is not None: justification=records.text(justification)
        p={'drug_id':drug.id,'drug_name':drug.name,'drug_strength':drug.strength,'dose_value':dose(p['dose_value']),
           'dose_unit':records.text(p['dose_unit'],32),'route_code':records.text(p['route_code'],64),
           'instructions':records.text(p['instructions'],1000),'crew_staff_id':assigned.staff.id,'expires_at':records.integer(p['expires_at'],now+1,now+86400),
           'verbal_order_id':verbal,'safety_acknowledged':p['safety_acknowledged'],'safety_justification':justification,'attested':True}
        if controlled_revision is not None: p['controlled_policy_revision']=controlled_revision
        p['safety_result']=med_safety(t,drug_id,p,allow_ack=True)
    else:
        target=c.meds(t).filter_by(id=records.integer(raw['target_id'])).one_or_none()
        if target is None: records.deny()
        drug_id=target.drug_id
        if action=='correct':
            # Documentary corrections never create another dose or alter the
            # disposition/authorized drug. Original evidence remains intact.
            if target.action not in TERMINAL: raise ConflictError('Correct a terminal medication event only')
            records.exact(p,{'reason','corrected_note','attested'})
            if p['attested'] is not True: records.invalid()
            p={'reason':records.text(p['reason']),'corrected_note':records.text(p['corrected_note']),'attested':True}
        else:
            if target.action!='authorize' or c.terminal(t,target) is not None: raise ConflictError('Medication order already resolved')
            if clinical and target.payload['crew_staff_id']!=a.staff.id: records.deny()
            if action=='expired':
                if now<target.payload['expires_at']: raise ConflictError('Medication order has not expired')
            if action=='administered':
                records.exact(p,{'patient_id','drug_id','dose_value','dose_unit','route_code','observed_at','lot_number','expires_on','identity_verified','attested'})
                if p['identity_verified'] is not True or p['attested'] is not True or p['patient_id']!=t.patient_id or type(p['patient_id']) is not int or p['drug_id']!=drug_id or type(p['drug_id']) is not int: records.invalid()
                if (dose(p['dose_value']),p['dose_unit'],p['route_code'])!=(target.payload['dose_value'],target.payload['dose_unit'],target.payload['route_code']):
                    raise ConflictError('Administration differs from authorized order')
                if now>target.payload['expires_at']: raise ConflictError('Medication order expired; clinical review required')
                issuer=require_eligible_staff(clinic,target.actor_user_id)
                if issuer.staff is None or not c.lead(t,issuer): raise ConflictError('Prescribing authority changed; new review required')
                drug=drug_for(t,drug_id)
                from app.modules.appointment.services import role_gap_controlled_service as controlled
                controlled_revision=controlled.ambulance_administer(t,drug,issuer,a,target.payload)
                if (drug.name,drug.strength)!=(target.payload['drug_name'],target.payload['drug_strength']): raise ConflictError('Medication catalog changed; new authorization required')
                # Re-evaluate current safety at administration. A fresh warning
                # requires physician review, never a crew override.
                safety=med_safety(t,drug_id,target.payload,allow_ack=False)
                from datetime import date
                if not isinstance(p['expires_on'],str) or not re.fullmatch(r'\d{4}-\d{2}-\d{2}',p['expires_on']): records.invalid()
                try: expiry=date.fromisoformat(p['expires_on'])
                except ValueError: records.invalid()
                if expiry<=c.now().date(): raise ConflictError('Medication expiry requires clinical review')
                p={'patient_id':t.patient_id,'drug_id':drug_id,'dose_value':target.payload['dose_value'],'dose_unit':target.payload['dose_unit'],
                   'route_code':target.payload['route_code'],'observed_at':records.integer(p['observed_at'],target.recorded_at,now),
                   'lot_number':records.text(p['lot_number'],80),'expires_on':expiry.isoformat(),'identity_verified':True,'attested':True,'safety_result':safety}
                if controlled_revision is not None: p['controlled_policy_revision']=controlled_revision
            else:
                records.exact(p,{'reason','attested'})
                if p['attested'] is not True: records.invalid()
                p={'reason':records.text(p['reason']),'attested':True}
    row=c.append(t,a,action,rev,rkey,rsha,p,target,drug_id)
    c.withdraw(t,'medication_record_changed')
    return c.wire(row),201


def require_no_pending(trip):
    if c.enabled() and c.pending(trip): raise ConflictError('Resolve outstanding pre-hospital medication orders first')


def record_wire(row):
    return {**records.row(row),'actor_user_id':row.actor_user_id}


def snapshot(trip,signed,med_revision):
    rows=records.query(trip,'epcr').filter(AmbulanceTripRecord.revision<=signed.revision).order_by(AmbulanceTripRecord.revision).all()
    meds=c.meds(trip).filter(AmbulanceClosureEvent.revision<=med_revision).order_by(AmbulanceClosureEvent.revision).all()
    return {'schema':'ambulance-epcr-v1','clinic_id':trip.clinic_id,'trip_id':trip.id,'patient_id':trip.patient_id,
            'signed_record_id':signed.id,'signed_revision':signed.revision,'records':[record_wire(r) for r in rows],
            'medication_revision':med_revision,'medication_records':[c.wire(r) for r in meds]}


def attest(trip,signed):
    revision=c.med_revision(trip);value=snapshot(trip,signed,revision)
    kid,sha,signature=c.seal('ambulance-epcr-v1',value)
    db.session.add(AmbulanceClinicalSeal(record_id=signed.id,clinic_id=trip.clinic_id,trip_id=trip.id,patient_id=trip.patient_id,
        medication_revision=revision,key_id=kid,content_sha256=sha,signature=signature))
    db.session.flush()
    create_audit_log(action=AuditAction.CREATE,entity_type='AmbulanceClinicalSeal',entity_id=signed.id,clinic_id=trip.clinic_id,user_id=signed.actor_user_id,
        description='Authenticated clinical report integrity attested',new_value={'record_id':signed.id,'key_id':kid,'content_sha256':sha})


def verified_snapshot(trip,signed):
    seal=db.session.get(AmbulanceClinicalSeal,signed.id)
    if seal is None or (seal.clinic_id,seal.trip_id,seal.patient_id)!=(trip.clinic_id,trip.id,trip.patient_id):
        raise ConflictError('Clinical report requires authenticated integrity attestation')
    value=snapshot(trip,signed,seal.medication_revision)
    if not c.verified('ambulance-epcr-v1',value,seal.key_id,seal.content_sha256,seal.signature):
        raise ConflictError('Clinical report integrity verification failed')
    return seal,value


def release_envelope(pub,release,seal):
    return {'schema':'ambulance-release-v1','clinic_id':pub.clinic_id,'trip_id':pub.trip_id,'patient_id':pub.patient_id,
            'record_version':pub.record_version,'signed_record_id':pub.signed_record_id,'release_record_id':pub.release_record_id,
            'published_by_staff_id':pub.published_by_staff_id,'published_at':int((pub.published_at.replace(tzinfo=timezone.utc) if pub.published_at.tzinfo is None else pub.published_at).timestamp()),'release_record':record_wire(release),'signed_content_sha256':seal.content_sha256}


def publish(trip,release,target):
    seal,_=verified_snapshot(trip,target)
    if seal.medication_revision!=c.med_revision(trip): raise ConflictError('Medication record changed; sign amended report')
    require_no_pending(trip)
    c.withdraw(trip,'superseded_release')
    pub=AmbulanceChartPublication(clinic_id=trip.clinic_id,trip_id=trip.id,patient_id=trip.patient_id,signed_record_id=target.id,
        release_record_id=release.id,published_by_staff_id=release.actor_staff_id,published_at=datetime.fromtimestamp(release.recorded_at,timezone.utc),record_version=target.revision)
    pub.key_id,pub.content_sha256,pub.signature=c.seal('ambulance-release-v1',release_envelope(pub,release,seal))
    db.session.add(pub);db.session.flush()
    create_audit_log(action=AuditAction.CREATE,entity_type='AmbulanceChartPublication',entity_id=pub.id,clinic_id=trip.clinic_id,user_id=release.actor_user_id,
        description='Released ambulance report published to clinical chart',new_value={'trip_id':trip.id,'signed_record_id':target.id,'content_sha256':pub.content_sha256})


def on_record(trip,record,target):
    if not c.enabled() or record.stream!='epcr': return
    if record.action in ('observe','amend','sign'): c.withdraw(trip,'clinical_record_changed')
    if record.action in ('sign','amend'): attest(trip,record)
    if record.action=='release': publish(trip,record,target)
    if record.action in ('acknowledge','exception') and not release_valid(trip,target):
        raise ConflictError('Verified current clinical publication required before handover')


def release_valid(trip,signed):
    try:
        pub=AmbulanceChartPublication.query.filter_by(clinic_id=trip.clinic_id,trip_id=trip.id,patient_id=trip.patient_id,
            signed_record_id=signed.id,withdrawn_at=None).one_or_none()
        if pub is None: return False
        seal,_=verified_snapshot(trip,signed)
        if seal.medication_revision!=c.med_revision(trip) or c.pending(trip): return False
        release=records.query(trip,'epcr').filter_by(id=pub.release_record_id,action='release',target_id=signed.id).one_or_none()
        if release is None or pub.record_version!=signed.revision or pub.published_by_staff_id!=release.actor_staff_id: return False
        return c.verified('ambulance-release-v1',release_envelope(pub,release,seal),pub.key_id,pub.content_sha256,pub.signature)
    except ConflictError: return False


def chart_detail(clinic,patient_id,pub_id,actor_id):
    # Called only after existing clinical timeline scope checks. Revalidate the
    # effective staff membership and the exact patient/trip/publication lineage.
    c.require_enabled();actor=require_eligible_staff(clinic,actor_id)
    if actor.role not in (Role.DOCTOR,Role.NURSE): records.deny()
    pub=AmbulanceChartPublication.query.filter_by(id=pub_id,clinic_id=clinic,patient_id=patient_id,withdrawn_at=None).one_or_none()
    if pub is None: records.deny()
    trip=db.session.scalar(db.select(AmbulanceTrip).where(AmbulanceTrip.id==pub.trip_id,AmbulanceTrip.clinic_id==clinic,AmbulanceTrip.patient_id==patient_id).with_for_update().execution_options(populate_existing=True))
    db.session.refresh(pub)
    if pub.withdrawn_at is not None: records.deny()
    if trip is None: records.deny()
    signed=records.query(trip,'epcr').filter_by(id=pub.signed_record_id).one_or_none()
    if signed is None or not release_valid(trip,signed): raise ConflictError('Current clinical publication unavailable')
    if records.query(trip,'epcr').filter(AmbulanceTripRecord.revision>signed.revision,AmbulanceTripRecord.action.in_(('sign','amend','observe'))).first() is not None:
        raise ConflictError('Current clinical publication unavailable')
    seal,value=verified_snapshot(trip,signed)
    return {'publication_id':pub.id,'clinic_id':clinic,'patient_id':patient_id,'trip_id':trip.id,'record_version':signed.revision,
            'published_at':pub.published_at.replace(tzinfo=timezone.utc).isoformat() if pub.published_at.tzinfo is None else pub.published_at.isoformat(),
            'published_by_staff_id':pub.published_by_staff_id,'signature_type':'authenticated_server_attestation','signature_verified':True,
            'content_sha256':seal.content_sha256,'signature_key_id':seal.key_id,'release_sha256':pub.content_sha256,'document':value}


def integrity_status(clinic,tid,uid):
    c.require_enabled()
    actor,trip,_=records.context(clinic,tid,uid,'epcr',lock=True)
    signed=records.query(trip,'epcr').filter(AmbulanceTripRecord.action.in_(('sign','amend'))).order_by(AmbulanceTripRecord.revision.desc()).first()
    if signed is None: return {'trip_id':tid,'signed_record_id':None,'signature_verified':False,'current':False,'released':False}
    seal=db.session.get(AmbulanceClinicalSeal,signed.id)
    verified=False
    try: verified_snapshot(trip,signed);verified=True
    except ConflictError: pass
    current=verified and seal.medication_revision==c.med_revision(trip) and records.query(trip,'epcr').filter(AmbulanceTripRecord.action=='observe',AmbulanceTripRecord.revision>signed.revision).first() is None
    return {'trip_id':tid,'signed_record_id':signed.id,'signed_revision':signed.revision,'actor_staff_id':signed.actor_staff_id,
            'signature_type':'authenticated_server_attestation','signature_verified':verified,'current':current,
            'content_sha256':seal.content_sha256 if verified else None,'signature_key_id':seal.key_id if verified else None,
            'released':bool(current and release_valid(trip,signed))}


def medication_options(clinic,tid,uid,after,q):
    a,t=med_read_scope(clinic,tid,uid)
    if not c.lead(t,a) or t.status not in CARE: records.deny()
    q=records.text(q,120,empty=True)
    from app.modules.appointment.services import role_gap_controlled_service as controlled
    allowed_controlled=controlled.ambulance_catalog_ids(t,a)
    query=Drug.query.filter(Drug.is_active.is_(True),db.or_(Drug.is_controlled.is_(False),Drug.id.in_(allowed_controlled)),db.or_(Drug.clinic_id==clinic,Drug.clinic_id.is_(None)),Drug.id>after)
    if q:
        from sqlalchemy import func
        query=query.filter(db.or_(func.lower(Drug.name).contains(q.lower(),autoescape=True),func.lower(Drug.generic_name).contains(q.lower(),autoescape=True)))
    rows=query.order_by(Drug.id).limit(31).all()
    ids={t.paramedic_id} if t.paramedic_id is not None else set()
    if team.enabled(): ids.update(m.staff_id for m in team.members(t) if m.position=='additional_crew')
    candidates=[]
    from app.core.exceptions import NotFoundError
    for sid in sorted(ids):
        try: member=crew(t,sid)
        except NotFoundError: continue
        candidates.append({'id':sid,'label':f'{member.staff.first_name} {member.staff.last_name}','role':member.role.value})
    return {'trip_id':tid,'patient_id':t.patient_id,'latest_revision':c.latest(t),'crew':candidates,
        'drugs':[{'id':d.id,'name':d.name,'strength':d.strength,'dosage_form':d.dosage_form,**({'is_controlled':d.is_controlled} if controlled.enabled() else {})} for d in rows[:30]],
        'has_next':len(rows)>30,'next_after_drug_id':rows[29].id if len(rows)>30 else None}
