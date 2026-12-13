"""Doctor-only read boundary for reviewed clinical routes (LIVE01 C3).

Existing role/tenant gates remain authoritative. A raw booking request is not
an assignment. A confirmed/completed appointment or non-cancelled encounter
is evidence of a treatment relationship. No emergency grant is inferred here.
"""
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.enums.appointment_enums import AppointmentStatus
from app.core.enums.consultation_enums import ConsultationStatus
from app.core.exceptions import NotFoundError
from app.extensions import db
from app.modules.staff.models.staff_model import Staff
from app.modules.patient.models.patient_model import Patient
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.consultation.models.consultation_model import Consultation


def _doctor_staff(user, clinic_id):
    if user.role != Role.DOCTOR:
        return None
    if not user.is_active or type(clinic_id) is not int or clinic_id <= 0:
        raise NotFoundError('Clinical record unavailable')
    ids = db.session.scalars(db.select(Staff.id).where(
        Staff.user_id == user.id, Staff.clinic_id == clinic_id,
        Staff.status == StaffStatus.ACTIVE,
    ).limit(2)).all()
    if len(ids) != 1:
        raise NotFoundError('Clinical record unavailable')
    return ids[0]


def require_doctor_patient_read(user, clinic_id, patient_id):
    staff_id = _doctor_staff(user, clinic_id)
    if staff_id is None:
        return
    if type(patient_id) is not int or patient_id <= 0 or db.session.scalar(
        db.select(Patient.id).where(Patient.id == patient_id, Patient.clinic_id == clinic_id)
    ) is None:
        raise NotFoundError('Clinical record unavailable')
    if db.session.scalar(db.select(Consultation.id).where(
        Consultation.clinic_id == clinic_id, Consultation.patient_id == patient_id,
        Consultation.staff_id == staff_id,
        Consultation.status.in_((ConsultationStatus.IN_PROGRESS, ConsultationStatus.COMPLETED)),
    ).limit(1)) is not None:
        return
    if db.session.scalar(db.select(Appointment.id).where(
        Appointment.clinic_id == clinic_id, Appointment.patient_id == patient_id,
        Appointment.staff_id == staff_id,
        Appointment.status.in_((AppointmentStatus.CONFIRMED, AppointmentStatus.COMPLETED)),
    ).limit(1)) is not None:
        return
    raise NotFoundError('Clinical record unavailable')


def require_doctor_own_staff_read(user, clinic_id, staff_id):
    own = _doctor_staff(user, clinic_id)
    if own is not None and own != staff_id:
        raise NotFoundError('Clinical record unavailable')


# Explicit nursing relationships; no clinic-wide authority from the Nurse role.
def _nurse_staff(user, clinic_id):
    if user.role is not Role.NURSE:
        return None
    if not user.is_active or type(clinic_id) is not int or clinic_id <= 0 or user.clinic_id != clinic_id:
        raise NotFoundError('Clinical record unavailable')
    ids = db.session.scalars(db.select(Staff.id).where(
        Staff.user_id == user.id, Staff.clinic_id == clinic_id,
        Staff.status == StaffStatus.ACTIVE,
    ).limit(2)).all()
    if len(ids) != 1:
        raise NotFoundError('Clinical record unavailable')
    return ids[0]


def require_nurse_patient_read(user, clinic_id, patient_id):
    staff_id = _nurse_staff(user, clinic_id)
    if staff_id is None:
        return
    if type(patient_id) is not int or patient_id <= 0 or db.session.scalar(
        db.select(Patient.id).where(Patient.id == patient_id, Patient.clinic_id == clinic_id)
    ) is None:
        raise NotFoundError('Clinical record unavailable')
    from app.modules.nursing.models.admission_care_assignment_model import AdmissionCareAssignment as A
    from app.modules.ward.models.ward_model import Admission, Bed, Ward
    from app.core.enums.ward_enums import AdmissionStatus
    if db.session.scalar(db.select(A.id).join(Admission, Admission.id == A.admission_id)
        .join(Bed, Bed.id == Admission.bed_id).join(Ward, Ward.id == Bed.ward_id)
        .where(A.clinic_id == clinic_id, A.patient_id == patient_id, A.staff_id == staff_id,
               A.assignment_kind == 'primary_nurse', A.ended_at.is_(None),
               Admission.patient_id == patient_id, Admission.status == AdmissionStatus.ADMITTED,
               Ward.clinic_id == clinic_id).limit(1)) is not None:
        return
    if db.session.scalar(db.select(Appointment.id).where(
        Appointment.clinic_id == clinic_id, Appointment.patient_id == patient_id,
        Appointment.staff_id == staff_id,
        Appointment.status == AppointmentStatus.CONFIRMED,
    ).limit(1)) is not None:
        return
    raise NotFoundError('Clinical record unavailable')


def require_nurse_own_staff_read(user, clinic_id, staff_id):
    own = _nurse_staff(user, clinic_id)
    if own is not None and own != staff_id:
        raise NotFoundError('Clinical record unavailable')
