"""Exact outstanding lookups retain clinic and outstanding-state authority."""
from decimal import Decimal
import pytest
from pydantic import ValidationError as SchemaError
from app.extensions import db
from app.core.enums.billing_enums import InvoiceStatus
from app.core.exceptions import ValidationError
from app.modules.billing.models.billing_model import Invoice
from app.modules.billing.schemas.billing_schema import OutstandingInvoiceQuery
from app.modules.billing.services.billing_service import get_outstanding_invoices


def add_invoice(clinic, patient, number, status=InvoiceStatus.ISSUED):
    row = Invoice(clinic_id=clinic.id, patient_id=patient.id, invoice_number=number,
                  currency='NGN', total_amount=Decimal('100'), amount_paid=Decimal('100') if status == InvoiceStatus.PAID else Decimal('0'), status=status)
    db.session.add(row)
    db.session.flush()
    return row


def test_final_exact_scope(app, clinic, make_clinic, make_patient):
    local = make_patient(clinic)
    foreign = make_clinic()
    other = make_patient(foreign)
    a = add_invoice(clinic, local, 'CLOSE-EXACT-A')
    add_invoice(clinic, local, 'CLOSE-EXACT-B')
    b = add_invoice(foreign, other, 'CLOSE-EXACT-C')
    page = get_outstanding_invoices(clinic.id, page=1, per_page=20, exact_id=a.id)
    assert page.total == 1 and [x.id for x in page.items] == [a.id]
    assert get_outstanding_invoices(clinic.id, exact_id=b.id).total == 0


def test_final_exact_no_paid(app, clinic, make_patient):
    patient = make_patient(clinic)
    row = add_invoice(clinic, patient, 'CLOSE-EXACT-PAID', InvoiceStatus.PAID)
    row.amount_paid = row.total_amount
    db.session.flush()
    assert get_outstanding_invoices(clinic.id, exact_id=row.id).total == 0


def test_final_exact_validation(app, clinic):
    with pytest.raises(SchemaError):
        OutstandingInvoiceQuery(exact_id=0)
    with pytest.raises(SchemaError):
        OutstandingInvoiceQuery(exact_id=2147483648)
    with pytest.raises(ValidationError):
        get_outstanding_invoices(clinic.id, page=2, exact_id=1)
    with pytest.raises(ValidationError):
        get_outstanding_invoices(exact_id=1)


def test_final_department_parent(app, clinic, make_staff, make_clinic):
    from app.core.utils.administrative_selection import doctor_department_staff
    from app.modules.department.models.department_model import Department
    from app.modules.staff.models.staff_department_model import StaffDepartment
    from app.core.exceptions import NotFoundError
    staff = make_staff(clinic, first_name='Synthetic', last_name='Member')
    other = make_staff(clinic, first_name='Synthetic', last_name='Other')
    foreign = make_clinic()
    a = Department(clinic_id=clinic.id, code='FINAL-A', name='Final A')
    b = Department(clinic_id=clinic.id, code='FINAL-B', name='Final B')
    c = Department(clinic_id=foreign.id, code='FINAL-C', name='Final C')
    db.session.add_all([a,b,c]); db.session.flush()
    db.session.add_all([StaffDepartment(clinic_id=clinic.id, staff_id=staff.id, department_id=a.id),
                        StaffDepartment(clinic_id=clinic.id, staff_id=other.id, department_id=b.id)])
    db.session.flush()
    with app.test_request_context('/?q=Synthetic'):
        body = doctor_department_staff(clinic.id, a.id).get_json()['data']
        assert [x['id'] for x in body['items']] == [staff.id]
        assert body['items'][0]['department_id'] == a.id
    with app.test_request_context('/?exact_id='+str(other.id)):
        assert doctor_department_staff(clinic.id, a.id).get_json()['data']['items'] == []
    with app.test_request_context('/'):
        with pytest.raises(NotFoundError):
            doctor_department_staff(clinic.id, c.id)
