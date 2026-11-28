from decimal import Decimal
import pytest

from app.modules.printing.services.print_policy import (
    PrintDenied,
    PrintDocument,
    authorize,
    build_document,
)


def _valid_payroll_source():
    return {
        "staff_id": "101",
        "pay_period_start": "2026-11-01",
        "pay_period_end": "2026-11-30",
        "base_salary": "500000.00",
        "bonuses": "50000.00",
        "deductions": "25000.00",
        "net_pay": "525000.00",
        "status": "PAID",
        "paid_at": "2026-11-28T10:00:00Z",
        "payment_method": "BANK_TRANSFER",
        "transaction_reference": "TXN-PAYROLL-202611-101",
        "employee_name": "Dr. Sarah Jenkins",
        "employee_role": "DOCTOR",
        "department_name": "Emergency Department",
        "bank_name": "First Medical Bank",
        "account_number": "ACC-****8821",
    }


def test_build_payroll_payslip_document_success():
    source = _valid_payroll_source()
    doc = build_document(
        kind="payroll_payslip",
        clinic_id=1,
        record_id=501,
        source_version=1,
        source=source,
    )

    assert isinstance(doc, PrintDocument)
    assert doc.kind == "payroll_payslip"
    assert doc.clinic_id == 1
    assert doc.record_id == 501
    assert doc.title == "Payroll Payslip"
    assert doc.watermark == "OFFICIAL SALARY PAYSLIP - CONFIDENTIAL COMPENSATION RECORD"
    assert len(doc.source_digest) == 64


def test_payroll_payslip_invalid_net_pay_math_rejected():
    source = _valid_payroll_source()
    source["net_pay"] = "999999.00"  # Invalid math!

    with pytest.raises(PrintDenied, match="Invalid payroll net pay math"):
        build_document(
            kind="payroll_payslip",
            clinic_id=1,
            record_id=501,
            source_version=1,
            source=source,
        )


def test_payroll_payslip_negative_salary_rejected():
    source = _valid_payroll_source()
    source["base_salary"] = "-500000.00"  # Invalid negative salary!

    with pytest.raises(PrintDenied, match="Invalid payroll amount"):
        build_document(
            kind="payroll_payslip",
            clinic_id=1,
            record_id=501,
            source_version=1,
            source=source,
        )


def test_payroll_payslip_authorization_matrix():
    # Admin / Super Admin / Accountant can access any payslip in their clinic
    authorize(
        kind="payroll_payslip",
        actor_clinic_id=1,
        record_clinic_id=1,
        actor_role="ADMIN",
    )
    authorize(
        kind="payroll_payslip",
        actor_clinic_id=1,
        record_clinic_id=1,
        actor_role="ACCOUNTANT",
    )
    authorize(
        kind="payroll_payslip",
        actor_clinic_id=1,
        record_clinic_id=1,
        actor_role="SUPER_ADMIN",
    )

    # Staff can view their own payslip
    authorize(
        kind="payroll_payslip",
        actor_clinic_id=1,
        record_clinic_id=1,
        actor_role="STAFF",
        actor_staff_id=101,
        owner_staff_id=101,
    )

    # Staff CANNOT view another staff member's payslip
    with pytest.raises(PrintDenied, match="Print unavailable"):
        authorize(
            kind="payroll_payslip",
            actor_clinic_id=1,
            record_clinic_id=1,
            actor_role="STAFF",
            actor_staff_id=101,
            owner_staff_id=202,
        )

    # Receptionist / Paramedic CANNOT view payslips
    with pytest.raises(PrintDenied, match="Print unavailable"):
        authorize(
            kind="payroll_payslip",
            actor_clinic_id=1,
            record_clinic_id=1,
            actor_role="RECEPTIONIST",
        )
