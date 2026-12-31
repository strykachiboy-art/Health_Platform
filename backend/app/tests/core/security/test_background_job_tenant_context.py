from __future__ import annotations

from datetime import datetime, timedelta, timezone

from app.core.enums.appointment_enums import (
    AppointmentStatus,
    AppointmentType,
)
from app.core.enums.notification_enums import (
    NotificationChannel,
    NotificationStatus,
)
from app.modules.appointment.models.appointment_model import Appointment
from app.modules.appointment.services import appointment_service
from app.core.notifications.services import notification_service


def test_appointment_background_job_requires_matching_clinic(
    db,
    make_clinic,
    make_patient,
    make_staff,
    app,
    monkeypatch,
):
    from app.core.enums.role_enums import Role
    from app.core.notifications.models.notification_models import Notification
    from app.tests.modules.chat.test_chat_management_boundary import grant
    monkeypatch.setitem(app.config, "C8_APPOINTMENT_INBOX_ENABLED", True)
    clinic_a = make_clinic(name="Background Job Clinic A")
    clinic_b = make_clinic(name="Background Job Clinic B")
    patient_b = make_patient(clinic_b)
    staff_b = make_staff(clinic_b, role=Role.DOCTOR)
    grant(db, clinic_b, staff_b.user)

    appointment = Appointment(
        clinic_id=clinic_b.id,
        patient_id=patient_b.id,
        staff_id=staff_b.id,
        scheduled_start=datetime.now(timezone.utc) + timedelta(hours=1),
        scheduled_end=datetime.now(timezone.utc) + timedelta(hours=2),
        status=AppointmentStatus.SCHEDULED,
        appointment_type=AppointmentType.IN_PERSON,
        reminder_sent=False,
    )

    db.session.add(appointment)
    db.session.flush()

    appointment_service.send_appointment_reminder(
        clinic_a.id,
        appointment.id,
    )

    db.session.refresh(appointment)

    assert appointment.clinic_id == clinic_b.id
    assert appointment.reminder_sent is False
    assert db.session.query(Notification).count() == 0

    appointment_service.send_appointment_reminder(
        clinic_b.id,
        appointment.id,
    )

    db.session.refresh(appointment)

    assert appointment.reminder_sent is True
    notices = db.session.query(Notification).all()
    assert len(notices) == 1 and notices[0].clinic_id == clinic_b.id and notices[0].user_id == staff_b.user_id


def test_notification_background_job_requires_matching_clinic(
    make_clinic,
    make_staff,
    make_notification,
    monkeypatch,
    db_session,
):
    clinic_a = make_clinic(name="Notification Clinic A")
    clinic_b = make_clinic(name="Notification Clinic B")
    staff_b = make_staff(clinic_b)

    notification = make_notification(
        clinic_id=clinic_b.id,
        user_id=staff_b.user.id,
        channel=NotificationChannel.EMAIL,
        status=NotificationStatus.PENDING,
    )

    delivered = []

    def fake_delivery(notification_obj):
        delivered.append(
            (
                notification_obj.id,
                notification_obj.clinic_id,
            )
        )
        return True

    monkeypatch.setattr(
        notification_service,
        "_deliver_with_provider",
        fake_delivery,
    )

    result = notification_service.deliver_notification(
        clinic_a.id,
        notification.id,
    )

    db_session.refresh(notification)

    assert result is False
    assert delivered == []
    assert notification.status == NotificationStatus.PENDING

    result = notification_service.deliver_notification(
        clinic_b.id,
        notification.id,
    )

    db_session.refresh(notification)

    assert result is True
    assert delivered == [
        (notification.id, clinic_b.id),
    ]
    assert notification.status == NotificationStatus.DELIVERED