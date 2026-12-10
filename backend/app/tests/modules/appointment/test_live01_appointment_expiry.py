from datetime import datetime, timedelta, timezone

import pytest

from app.core.enums.appointment_enums import AppointmentStatus
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError
from app.modules.appointment.services import appointment_service as service

NOW = datetime(2026, 12, 10, 12, 0, tzinfo=timezone.utc)

@pytest.mark.parametrize('status', [AppointmentStatus.SCHEDULED, AppointmentStatus.CONFIRMED])
@pytest.mark.parametrize('offset_seconds', [-1, 0, 1])
def test_cancel_expiry_boundary_persisted(app, db, clinic, make_patient, make_staff,
                                          make_appointment, monkeypatch, status, offset_seconds):
    patient = make_patient(clinic)
    staff = make_staff(clinic, role=Role.DOCTOR)
    end = NOW + timedelta(seconds=offset_seconds)
    appointment = make_appointment(clinic, patient, staff, status=status,
                                   scheduled_start=end-timedelta(hours=1), scheduled_end=end)
    db.session.commit()
    aid, cid = appointment.id, clinic.id
    monkeypatch.setattr(service, '_utcnow', lambda: NOW)
    if offset_seconds <= 0:
        with pytest.raises(ConflictError, match='Appointment has expired'):
            service.cancel_appointment(aid, reason='Synthetic expiry proof', clinic_id=cid)
        db.session.expire_all()
        row = db.session.get(service.Appointment, aid)
        assert row.status == status
        assert row.cancelled_at is None
        assert row.cancellation_reason is None
    else:
        result = service.cancel_appointment(aid, reason='Synthetic future control', clinic_id=cid)
        assert result.status == AppointmentStatus.CANCELLED
        db.session.expire_all()
        row = db.session.get(service.Appointment, aid)
        assert row.status == AppointmentStatus.CANCELLED
        assert row.cancelled_at is not None

@pytest.mark.parametrize('aware', [True, False])
def test_cancel_normalizes_database_utc(app, monkeypatch, aware):
    from types import SimpleNamespace
    from app.core.notifications.services import business_event_service
    end = NOW.astimezone(timezone(timedelta(hours=1))) if aware else NOW.replace(tzinfo=None)
    row = SimpleNamespace(id=1, clinic_id=1, status=AppointmentStatus.SCHEDULED,
                          scheduled_end=end, cancelled_at=None, cancellation_reason=None)
    monkeypatch.setattr(service, '_get_appointment', lambda **kwargs: row)
    monkeypatch.setattr(service, 'ensure_clinic_active', lambda *args: None)
    monkeypatch.setattr(service, '_utcnow', lambda: NOW)
    monkeypatch.setattr(service, 'create_audit_log', lambda **kwargs: pytest.fail('Unexpected audit write'))
    monkeypatch.setattr(business_event_service, 'emit', lambda *args, **kwargs: pytest.fail('Unexpected event'))
    with pytest.raises(ConflictError, match='Appointment has expired'):
        service.cancel_appointment(1, clinic_id=1)
    assert row.status == AppointmentStatus.SCHEDULED and row.cancelled_at is None
