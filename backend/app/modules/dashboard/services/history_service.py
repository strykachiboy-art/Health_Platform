"""Read-only historical events, independent of mutable dashboard snapshots.
No raw rows, clinical payloads, patient identifiers, or cross-currency totals.
"""
from datetime import datetime, timezone
from sqlalchemy import select
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.currency_catalogue import CURRENCIES
from app.core.enums.staff_enums import StaffStatus
from app.core.enums.billing_enums import PaymentStatus
from app.core.enums.pharmacy_enums import DispenseStatus
from app.core.exceptions import ValidationError
from app.modules.clinic.services.session_authority import TenantContextDenied, context_from_claims, platform_context_from_claims
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.patient.models.patient_model import Patient
from app.modules.staff.models.staff_model import Staff
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.consultation.models.consultation_model import Consultation
from app.modules.nursing.models.nursing_model import NursingNote, NursingCareTask
from app.modules.billing.models.billing_model import Invoice, Payment
from app.modules.lab.models.lab_model import LabOrder
from app.modules.pharmacy.models.pharmacy_model import DispenseRecord, DrugBatch
from app.modules.prescription.models.prescription_model import Prescription
from app.modules.ambulance.models.ambulance_model import AmbulanceTrip, AmbulanceOperationalMember, AmbulanceOperationalTeam
from app.modules.ward.models.ward_model import Admission, Bed, Ward
from app.modules.dashboard.services.dashboard_widget_service import _period_timezone
from app.modules.dashboard.services.history_period import windows
from app.modules.dashboard.services.history_aggregation import _series, _wire

# Each metric is a count of retained records with a recorded event timestamp,
# not a reconstruction of deleted records or past mutable state.
ROLE_UNAVAILABLE={
 'super_admin':['historical_storage_usage','subscription_revenue','clinical_analytics'],
 'admin':['historical_occupancy','historical_staff_attendance','historical_storage_usage'],
 'doctor':['historical_patient_census'], 'nurse':['historical_ward_occupancy','historical_emar'],
 'receptionist':['historical_check_in_queue'], 'accountant':['historical_receivables','historical_expenses','net_revenue'],
 'pharmacist':['historical_stock_balance','dispensed_quantity_history'], 'lab_technician':['historical_turnaround','historical_release_events'],
 'driver':['historical_assignment_history'], 'paramedic':['historical_assignment_history'], 'emt':['historical_assignment_history'],
 'ambulance_dispatcher':['historical_fleet_availability'], 'ambulance_coordinator':['historical_fleet_availability'],
 'patient':['historical_outstanding_balance','historical_released_results'], 'support_staff':['approved_profile_metrics'],
}

def get_history(actor_id,claims,preset='today',date_from=None,date_to=None,*,expanded=False):
    actor=db.session.get(User,actor_id)
    if actor is None or not actor.is_active:raise TenantContextDenied('Historical dashboard unavailable')
    role=actor.role;clinic_id=None;staff_id=None;patient_id=None
    if role is Role.SUPER_ADMIN:
        selected=platform_context_from_claims(actor_id,claims)
        if selected is not None:raise TenantContextDenied('Use a platform session for platform-only analytics')
    else:
        tenant,clinic_id=context_from_claims(actor_id,claims)
        if tenant is None or type(clinic_id) is not int or clinic_id!=actor.clinic_id:
            raise TenantContextDenied('Explicit matching clinic session required')
        if role is Role.PATIENT:
            p=actor.patient
            if p is None or not p.is_active or p.clinic_id!=clinic_id or p.user_id!=actor.id:
                raise TenantContextDenied('Verified patient profile required')
            patient_id=p.id
        elif role is not Role.SUPPORT_STAFF:
            s=actor.staff
            if s is None or s.clinic_id!=clinic_id or s.user_id!=actor.id or s.status is not StaffStatus.ACTIVE:
                raise TenantContextDenied('Active clinic staff required')
            staff_id=s.id
    zone=_period_timezone(clinic_id);now=datetime.now(timezone.utc)
    try:current,prior=windows(preset,now.astimezone(zone).date(),date_from,date_to)
    except (ValueError,OverflowError,TypeError) as exc:raise ValidationError(str(exc)) from exc
    items=[];unavailable=list(ROLE_UNAVAILABLE[role.value])
    def count(key,label,source,query,col):
        rows,cb,pb=_series(db.session,query,col,current,prior,zone,now)
        items.append(_wire(key,label,source,rows[0],cb,pb))
    def record(key,label,model,col,*predicates):
        count(key,label,f'{model.__tablename__}.{col.key}',select(model.id).where(*predicates),col)
    def clinic(key,label,model,col,*predicates):
        record(key,label,model,col,model.clinic_id==clinic_id,*predicates)
    def appointment(*predicates):
        clinic('appointments_created','Appointment records created',Appointment,Appointment.created_at,*predicates)
        clinic('appointments_cancelled','Recorded appointment cancellations',Appointment,Appointment.cancelled_at,*predicates)
    if role is Role.SUPER_ADMIN:
        # Platform provisioning metadata only, never clinical tables.
        record('clinics_created','Clinic records created',Clinic,Clinic.created_at,Clinic.organization_id.is_not(None))
    elif role in (Role.ADMIN,Role.RECEPTIONIST):
        clinic('patients_registered','Patient records created',Patient,Patient.created_at)
        appointment()
        if role is Role.ADMIN:
            clinic('staff_registered','Staff records created',Staff,Staff.created_at)
            count('admissions','Recorded admissions','admissions.admitted_at',select(Admission.id).join(Patient,Patient.id==Admission.patient_id).join(Bed,Bed.id==Admission.bed_id).join(Ward,Ward.id==Bed.ward_id).where(Patient.clinic_id==clinic_id,Ward.clinic_id==clinic_id),Admission.admitted_at)
    elif role is Role.DOCTOR:
        appointment(Appointment.staff_id==staff_id)
        clinic('consultations_started','Own consultation starts',Consultation,Consultation.started_at,Consultation.staff_id==staff_id)
        clinic('consultations_finalized','Own consultation finalizations',Consultation,Consultation.finalized_at,Consultation.staff_id==staff_id)
        clinic('lab_orders_created','Own lab orders created',LabOrder,LabOrder.created_at,LabOrder.ordered_by_id==staff_id)
        clinic('prescriptions_issued','Own recorded prescription issues',Prescription,Prescription.issued_at,Prescription.prescribed_by_id==staff_id)
    elif role is Role.NURSE:
        # Own authorship/completion contributions only; no unrelated patient lists.
        clinic('notes_signed','Own signed nursing notes',NursingNote,NursingNote.signed_at,NursingNote.author_staff_id==staff_id,NursingNote.finalized_by_staff_id==staff_id)
        clinic('tasks_completed','Own completed nursing tasks',NursingCareTask,NursingCareTask.completed_at,NursingCareTask.completed_by_staff_id==staff_id)
    elif role is Role.PHARMACIST:
        clinic('batches_received','Recorded drug batch receipts',DrugBatch,DrugBatch.received_at)
        count('dispensing_retained','Currently non-cancelled recorded dispenses','dispense_records.dispensed_at',select(DispenseRecord.id).join(Prescription,Prescription.id==DispenseRecord.prescription_id).where(Prescription.clinic_id==clinic_id,DispenseRecord.status.in_((DispenseStatus.DISPENSED,DispenseStatus.PARTIALLY_DISPENSED))),DispenseRecord.dispensed_at)
    elif role is Role.LAB_TECHNICIAN:
        clinic('lab_orders_created','Lab order records created',LabOrder,LabOrder.created_at)
        clinic('lab_orders_completed','Recorded lab completions',LabOrder,LabOrder.completed_at)
    elif role in (Role.AMBULANCE_DISPATCHER,Role.AMBULANCE_COORDINATOR,Role.DRIVER,Role.PARAMEDIC,Role.EMT):
        predicates=[]
        assigned=role in (Role.DRIVER,Role.PARAMEDIC,Role.EMT)
        if role is Role.DRIVER:
            predicates.append(AmbulanceTrip.driver_id==staff_id)
        elif role in (Role.PARAMEDIC,Role.EMT):
            # Current canonical primary crew or additional crew membership only.
            extra=select(AmbulanceOperationalMember.trip_id).join(AmbulanceOperationalTeam,AmbulanceOperationalTeam.trip_id==AmbulanceOperationalMember.trip_id).where(AmbulanceOperationalTeam.clinic_id==clinic_id,AmbulanceOperationalMember.trip_id==AmbulanceTrip.id,AmbulanceOperationalMember.staff_id==staff_id,AmbulanceOperationalMember.position=='additional_crew').exists()
            predicates.append((AmbulanceTrip.paramedic_id==staff_id)|extra)
        prefix='Currently assigned: ' if assigned else ''
        clinic('trips_requested',prefix+'Recorded trip requests',AmbulanceTrip,AmbulanceTrip.requested_at,*predicates)
        clinic('trips_completed',prefix+'Recorded trip completions',AmbulanceTrip,AmbulanceTrip.completed_at,*predicates)
    elif role in (Role.ACCOUNTANT,Role.PATIENT):
        inv=[Invoice.clinic_id==clinic_id]
        if patient_id is not None:
            inv.append(Invoice.patient_id==patient_id);appointment(Appointment.patient_id==patient_id)
            clinic('visits_started','Own recorded consultation starts',Consultation,Consultation.started_at,Consultation.patient_id==patient_id)
        record('invoices_created','Invoice records created (all statuses)',Invoice,Invoice.created_at,*inv)
        q=select(Payment.id).join(Invoice,Invoice.id==Payment.invoice_id).where(*inv,Payment.status==PaymentStatus.SUCCESSFUL)
        count('successful_payments','Currently successful payments with recorded paid time','payments.paid_at',q,Payment.paid_at)
        from app.modules.billing.services.role_gap_finance_service import net_payment_expr
        from app.modules.inventory.services.role_gap_business_common import enabled as _rg3_enabled
        rows,cb,pb=_series(db.session,q,Payment.paid_at,current,prior,zone,now,amount=net_payment_expr(),currency=Payment.currency)
        for row in rows:
            code=row[0]
            if code not in CURRENCIES:
                if 'payment_currency_unknown' not in unavailable:unavailable.append('payment_currency_unknown')
                continue
            items.append(_wire('successful_payments_'+code,('Currently retained successful paid amount ' if _rg3_enabled() else 'Currently successful paid amount ')+code,('payments.paid_at + net retained amount' if _rg3_enabled() else 'payments.paid_at + payments.amount'),row[1:],cb,pb,currency=code))
        items.sort(key=lambda x:x['key'])
    # SUPPORT_STAFF remains explicitly unavailable; no implicit grant.
    result = {'schema_version':1,'role':role.value,'clinic_id':clinic_id,'timezone':str(zone),'preset':preset,
            'current_period':current.wire(),'previous_period':prior.wire(),'comparison':'immediately_preceding_equal_calendar_days',
            'as_of_utc':now.isoformat(),'current_period_includes_partial_day':current.end>now.astimezone(zone).date(),'coverage':'retained_records_only_not_point_in_time_snapshots',
            'metrics':items,'unavailable':unavailable}
    if expanded:
        _expand_history(role, clinic_id, staff_id, patient_id, record, clinic, count, items)
        result['detail'] = 'expanded'
        result['refresh_revision'] = revision_for(result, scope=('dashboard', actor_id, clinic_id), volatile=('as_of_utc',))
    return result

# Expanded opt-in reporting; legacy v1 metric key sets remain unchanged.
from app.core.refresh_revision import revision_for
from app.modules.clinic.models.organization_model import HospitalOrganization
from app.modules.nursing.models.nursing_model import NursingCarePlan, NursingHandoff
from app.modules.patient.models.patient_model import PatientVitals
from app.modules.pharmacy.models.pharmacy_model import Drug


def _expand_history(role, clinic_id, staff_id, patient_id, record, clinic, count, items):
    """Retained timestamp counts only; no clinical payloads or inferred snapshots.

    Query closures are supplied only after get_history has authenticated role,
    clinic and linked staff/patient. Existing scope predicates are not weakened.
    """
    if role is Role.SUPER_ADMIN:
        record('organizations_created', 'Organization records created', HospitalOrganization, HospitalOrganization.created_at)
    elif role is Role.ADMIN:
        clinic('lab_orders_created', 'Lab order records created', LabOrder, LabOrder.created_at)
        clinic('lab_orders_completed', 'Recorded lab completions', LabOrder, LabOrder.completed_at)
        clinic('wards_created', 'Ward records created', Ward, Ward.created_at)
        count('discharges','Recorded discharges','admissions.discharged_at',select(Admission.id).join(Patient,Patient.id==Admission.patient_id).join(Bed,Bed.id==Admission.bed_id).join(Ward,Ward.id==Bed.ward_id).where(Patient.clinic_id==clinic_id,Ward.clinic_id==clinic_id),Admission.discharged_at)
        count('vitals_recorded','Vital recording events (counts only)','patient_vitals.recorded_at',select(PatientVitals.id).join(Patient,Patient.id==PatientVitals.patient_id).where(Patient.clinic_id==clinic_id),PatientVitals.recorded_at)
    elif role is Role.DOCTOR:
        clinic('lab_orders_completed','Own lab orders with recorded completion',LabOrder,LabOrder.completed_at,LabOrder.ordered_by_id==staff_id)
        count('vitals_recorded','Own vital recording events','patient_vitals.recorded_at',select(PatientVitals.id).join(Patient,Patient.id==PatientVitals.patient_id).where(Patient.clinic_id==clinic_id,PatientVitals.recorded_by_id==staff_id),PatientVitals.recorded_at)
    elif role is Role.NURSE:
        clinic('care_plans_created','Own care plan records created',NursingCarePlan,NursingCarePlan.created_at,NursingCarePlan.created_by_staff_id==staff_id)
        clinic('handoffs_acknowledged','Own recorded handoff acknowledgements',NursingHandoff,NursingHandoff.acknowledged_at,NursingHandoff.acknowledged_by_staff_id==staff_id)
        count('vitals_recorded','Own vital recording events','patient_vitals.recorded_at',select(PatientVitals.id).join(Patient,Patient.id==PatientVitals.patient_id).where(Patient.clinic_id==clinic_id,PatientVitals.recorded_by_id==staff_id),PatientVitals.recorded_at)
    elif role is Role.RECEPTIONIST:
        # Scheduling records currently retained with scheduled start in period,
        # not evidence of attendance, completion, or past schedule state.
        # Keep the event-only history semantics: no new receptionist metric until
        # a genuine additional administrative event timestamp is verified.
        pass
    elif role is Role.PHARMACIST:
        clinic('drug_records_created','Drug registry records created',Drug,Drug.created_at)
    elif role is Role.LAB_TECHNICIAN:
        clinic('specimens_collected','Recorded specimen collections',LabOrder,LabOrder.sample_collected_at)
        clinic('lab_orders_processed','Recorded lab processing events',LabOrder,LabOrder.processed_at)
        clinic('lab_orders_verified','Recorded lab verification events',LabOrder,LabOrder.verified_at)
    elif role in (Role.AMBULANCE_DISPATCHER,Role.AMBULANCE_COORDINATOR,Role.DRIVER,Role.PARAMEDIC,Role.EMT):
        predicates=[]
        if role is Role.DRIVER:
            predicates.append(AmbulanceTrip.driver_id==staff_id)
        elif role in (Role.PARAMEDIC,Role.EMT):
            extra=select(AmbulanceOperationalMember.trip_id).join(AmbulanceOperationalTeam,AmbulanceOperationalTeam.trip_id==AmbulanceOperationalMember.trip_id).where(AmbulanceOperationalTeam.clinic_id==clinic_id,AmbulanceOperationalMember.trip_id==AmbulanceTrip.id,AmbulanceOperationalMember.staff_id==staff_id,AmbulanceOperationalMember.position=='additional_crew').exists()
            predicates.append((AmbulanceTrip.paramedic_id==staff_id)|extra)
        prefix='Currently assigned: ' if role in (Role.DRIVER,Role.PARAMEDIC,Role.EMT) else ''
        for key,label,col in (('trips_dispatched','Recorded trip dispatches',AmbulanceTrip.dispatched_at),('trips_picked_up','Recorded trip pickups',AmbulanceTrip.pickup_at),('trips_cancelled','Recorded trip cancellations',AmbulanceTrip.cancelled_at)):
            clinic(key,prefix+label,AmbulanceTrip,col,*predicates)
    elif role in (Role.ACCOUNTANT,Role.PATIENT):
        predicates=[Invoice.clinic_id==clinic_id]
        if role is Role.PATIENT:
            predicates.append(Invoice.patient_id==patient_id)
        count('payment_records_created','Payment records created (all statuses)','payments.created_at',select(Payment.id).join(Invoice,Invoice.id==Payment.invoice_id).where(*predicates),Payment.created_at)
    # All existing unavailable indicators retained. No new authority for support.
    items.sort(key=lambda m:m['key'])
