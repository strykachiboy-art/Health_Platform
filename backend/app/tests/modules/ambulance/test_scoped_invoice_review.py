"""Two-record review with the real issuer, roles, staff and tenant binding."""
from datetime import datetime, timezone
from decimal import Decimal

import pytest

from app.core.auth.user.models.user_model import User
from app.core.auth.user.services.user_service import issue_auth_tokens
from app.core.enums.ambulance_enums import TripStatus
from app.core.enums.billing_enums import InvoiceStatus
from app.core.enums.role_enums import Role
from app.modules.billing.models.billing_model import Invoice
from app.modules.clinic.models.organization_model import ClinicMembership, TenantMembership


@pytest.fixture
def graph(app, db, make_clinic, make_patient, make_ambulance_trip, make_staff):
    clinic = make_clinic()
    foreign = make_clinic()
    patient = make_patient(clinic)
    other_patient = make_patient(clinic)
    external_patient = make_patient(foreign)
    stamp = datetime.now(timezone.utc)
    trip = make_ambulance_trip(
        clinic, status=TripStatus.COMPLETED, patient=patient, completed_at=stamp,
    )
    pending = make_ambulance_trip(clinic, patient=patient)
    foreign_trip = make_ambulance_trip(
        foreign, status=TripStatus.COMPLETED, patient=external_patient,
        completed_at=stamp,
    )

    def invoice(name, owner, subject, status=InvoiceStatus.ISSUED):
        row = Invoice(
            invoice_number=name, clinic_id=owner.id, patient_id=subject.id,
            total_amount=Decimal("100.00"),
            amount_paid=Decimal("100.00") if status == InvoiceStatus.PAID else Decimal("0.00"),
            currency="NGN", status=status,
        )
        db.session.add(row)
        db.session.flush()
        return row

    valid = invoice("SYN-REVIEW", clinic, patient)
    wrong = invoice("SYN-PATIENT", clinic, other_patient)
    cross = invoice("SYN-CLINIC", foreign, external_patient)
    paid = invoice("SYN-PAID", clinic, patient, InvoiceStatus.PAID)

    def actor(role):
        staff = make_staff(clinic, role=role)
        user = db.session.get(User, staff.user_id)
        db.session.add(TenantMembership(
            user_id=user.id, organization_id=clinic.organization_id,
            role="member", is_active=True, status="active",
        ))
        db.session.flush()
        db.session.add(ClinicMembership(
            user_id=user.id, organization_id=clinic.organization_id,
            clinic_id=clinic.id, role=role.value, is_active=True,
        ))
        # The production mutation rolls back on a stale review. Keep fixtures
        # outside that transaction so denial doesn't roll back the test users.
        db.session.commit()
        with app.test_request_context():
            token = issue_auth_tokens(user, clinic_context_id=clinic.id)["access_token"]
        return {"Authorization": f"Bearer {token}"}

    return trip, pending, foreign_trip, valid, wrong, cross, paid, actor


def _review(trip, invoice):
    return f"/api/v1/ambulance/trips/{trip.id}/invoice-review/{invoice.id}"


def test_scoped_invoice_review_returns_one_reference_and_links_once(client, graph):
    trip, _, _, invoice, _, _, _, actor = graph
    admin = actor(Role.ADMIN)
    review = client.get(_review(trip, invoice), headers=admin)
    assert review.status_code == 200
    assert "no-store" in review.headers["Cache-Control"]
    data = review.json["data"]
    assert data == {
        "trip_id": trip.id, "invoice_id": invoice.id,
        "clinic_id": trip.clinic_id, "patient_id": trip.patient_id,
        "invoice_number": "SYN-REVIEW", "review_token": data["review_token"],
    }
    assert len(data["review_token"]) == 64
    assert trip.invoice_id is None
    assert client.get("/api/v1/billing/invoices/outstanding", headers=admin).status_code == 403
    url = f"/api/v1/ambulance/trips/{trip.id}/invoice"
    body = {"invoice_id": invoice.id, "review_token": data["review_token"]}
    saved = client.post(url, json=body, headers=admin)
    assert saved.status_code == 200
    assert saved.json["data"]["invoice_id"] == invoice.id
    assert client.post(url, json=body, headers=admin).status_code == 409


def test_scoped_invoice_review_denies_foreign_or_ineligible_pairs(client, graph):
    trip, pending, foreign_trip, valid, wrong, cross, paid, actor = graph
    admin = actor(Role.ADMIN)
    for a, b in [(trip, wrong), (trip, cross), (trip, paid),
                 (pending, valid), (foreign_trip, cross)]:
        response = client.get(_review(a, b), headers=admin)
        assert response.status_code == 404
        assert response.json == {"success": False, "error": "Invoice review unavailable"}
    assert client.get(_review(trip, valid) + "?page=1", headers=admin).status_code == 400
    assert trip.invoice_id is None


def test_scoped_invoice_review_does_not_grant_other_roles_access(client, graph):
    trip, _, _, valid, _, _, _, actor = graph
    assert client.get(_review(trip, valid)).status_code == 401
    for role in (Role.ACCOUNTANT, Role.AMBULANCE_COORDINATOR, Role.DOCTOR):
        assert client.get(_review(trip, valid), headers=actor(role)).status_code == 403
    assert trip.invoice_id is None


def test_scoped_invoice_review_rechecks_actor_and_balance_at_commit(client, db, graph):
    trip, _, _, invoice, _, _, _, actor = graph
    admin, another = actor(Role.ADMIN), actor(Role.ADMIN)
    read = client.get(_review(trip, invoice), headers=admin)
    assert read.status_code == 200
    body = {"invoice_id": invoice.id, "review_token": read.json["data"]["review_token"]}
    url = f"/api/v1/ambulance/trips/{trip.id}/invoice"
    assert client.post(url, json=body, headers=another).status_code == 409
    assert trip.invoice_id is None
    invoice.amount_paid = Decimal("10.00")
    invoice.status = InvoiceStatus.PARTIALLY_PAID
    db.session.commit()
    assert client.post(url, json=body, headers=admin).status_code == 409
    assert trip.invoice_id is None
