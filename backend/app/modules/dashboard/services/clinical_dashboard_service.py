from __future__ import annotations

from sqlalchemy import and_, case, literal, union_all

from app.extensions import db

from app.modules.patient.models.patient_model import (
    Patient,
)

from app.core.auth.user.models.user_model import User
from app.core.enums.appointment_enums import (
    AppointmentStatus,
)
from app.core.enums.consultation_enums import (
    ConsultationStatus,
)
from app.core.enums.lab_enums import (
    LabOrderStatus,
)
from app.core.enums.nursing_enums import (
    NursingCareTaskPriority,
    NursingCareTaskStatus,
)
from app.core.enums.prescription_enums import (
    PrescriptionStatus,
)
from app.core.enums.role_enums import Role
from app.core.enums.staff_department_enums import StaffDepartmentStatus
from app.core.enums.staff_enums import (
    StaffStatus,
)
from app.core.enums.ward_enums import (
    AdmissionStatus,
)
from app.core.exceptions import ValidationError

from app.modules.appointment.models.appointment_model import (
    Appointment,
)
from app.modules.consultation.models.consultation_model import (
    Consultation,
)
from app.modules.lab.models.lab_model import (
    LabOrder,
)
from app.modules.nursing.models.nursing_model import (
    NursingCareTask,
)
from app.modules.prescription.models.prescription_model import (
    Prescription,
)
from app.modules.department.models.department_model import (
    Department,
)
from app.modules.staff.models.staff_department_model import (
    StaffDepartment,
)
from app.modules.staff.models.staff_model import (
    Staff,
)
from app.modules.ward.models.ward_model import (
    Admission,
    Bed,
    Ward,
)

from app.modules.dashboard.schemas.department_dashboard_schema import (
    ClinicalDepartmentSchema,
)

from app.modules.dashboard.schemas.dashboard_schema import (
    DashboardAlertSchema,
    DashboardMetricSchema,
    DashboardQuerySchema,
)

from app.modules.dashboard.schemas.clinical_dashboard_schema import (
    ClinicalAIDashboardSchema,
    ClinicalAIOverviewSchema,
    ClinicalAIFeatureUsageSchema,
    ClinicalAIReviewSummarySchema,
    ClinicalAIRiskSummarySchema,
    ClinicalDashboardOverviewSchema,
    ClinicalDashboardSchema,
    ClinicalEMARWorkloadSchema,
    ClinicalHospitalAdmissionsSchema,
    ClinicalHospitalDashboardSchema,
    ClinicalMedicationReconciliationSchema,
    ClinicalMyPatientSchema,
    ClinicalMyPatientsSchema,
    ClinicalNursingWorkloadSchema,
)

from app.modules.dashboard.services.dashboard_widget_service import (
    build_ai_aggregates,
    build_chat_summary,
    build_dashboard_context,
    build_metric,
    build_recent_activity,
    period_bounds,
    resolve_dashboard_period,
)
from app.modules.dashboard.services.hospital_dashboard_widget_service import (
    build_hospital_read_model,
    build_reconciliation_aggregates,
)


CLINICAL_ROLES = {
    Role.DOCTOR,
    Role.NURSE,
    Role.PHARMACIST,
    Role.LAB_TECHNICIAN,
    Role.PARAMEDIC,
    Role.EMT,
}


HOSPITAL_DASHBOARD_ROLES = {
    Role.DOCTOR,
    Role.NURSE,
    Role.PHARMACIST,
}


MY_PATIENTS_PREVIEW_LIMIT = 20

DOCTOR_MY_PATIENT_SOURCE_ORDER = (
    "active_consultation",
    "scheduled_appointment",
    "pending_lab_order",
    "active_prescription",
)


def _build_hospital_dashboard(
    *,
    role: Role,
    clinic_id: int,
) -> ClinicalHospitalDashboardSchema | None:
    if role not in HOSPITAL_DASHBOARD_ROLES:
        return None

    if role is Role.PHARMACIST:
        return ClinicalHospitalDashboardSchema(
            medication_reconciliation=(
                ClinicalMedicationReconciliationSchema(
                    **build_reconciliation_aggregates(
                        clinic_id=clinic_id,
                    )
                )
            ),
        )

    data = build_hospital_read_model(
        clinic_id=clinic_id,
    )

    return ClinicalHospitalDashboardSchema(
        admissions=ClinicalHospitalAdmissionsSchema(
            **data["admissions"],
        ),
        nursing=ClinicalNursingWorkloadSchema(
            **data["nursing"],
        ),
        emar=ClinicalEMARWorkloadSchema(
            **data["emar"],
        ),
        medication_reconciliation=(
            ClinicalMedicationReconciliationSchema(
                **data["medication_reconciliation"],
            )
        ),
    )


def _hospital_workflow_presentation(
    *,
    role: Role,
    hospital: ClinicalHospitalDashboardSchema | None,
) -> tuple[
    list[DashboardMetricSchema],
    list[DashboardAlertSchema],
]:
    if hospital is None:
        return [], []

    metrics: list[DashboardMetricSchema] = []
    alerts: list[DashboardAlertSchema] = []

    if role is Role.DOCTOR:
        if hospital.admissions is not None:
            metrics.append(
                build_metric(
                    key="active_admissions",
                    label="Active admissions",
                    value=hospital.admissions.active_admissions,
                    unit="admissions",
                )
            )

        reconciliation = hospital.medication_reconciliation

        if reconciliation is not None:
            metrics.append(
                build_metric(
                    key="draft_discharge_reconciliations",
                    label="Draft discharge reconciliations",
                    value=reconciliation.draft_discharge,
                    unit="reconciliations",
                )
            )

            if reconciliation.draft_discharge:
                alerts.append(
                    DashboardAlertSchema(
                        key="draft_discharge_reconciliations",
                        severity="warning",
                        title="Discharge reconciliations need finalization",
                        count=reconciliation.draft_discharge,
                        description=(
                            "Draft discharge medication reconciliations "
                            "remain open."
                        ),
                    )
                )

        if hospital.emar is not None and hospital.emar.missed:
            alerts.append(
                DashboardAlertSchema(
                    key="missed_medication_administrations",
                    severity="critical",
                    title="Missed medication administrations",
                    count=hospital.emar.missed,
                    description=(
                        "Missed eMAR administrations require clinical "
                        "review."
                    ),
                )
            )

    elif role is Role.NURSE:
        if hospital.nursing is not None:
            metrics.append(
                build_metric(
                    key="pending_nursing_tasks",
                    label="Pending nursing tasks",
                    value=hospital.nursing.pending_tasks,
                    unit="tasks",
                )
            )

            if hospital.nursing.urgent_open_tasks:
                alerts.append(
                    DashboardAlertSchema(
                        key="urgent_nursing_tasks",
                        severity="critical",
                        title="Urgent nursing tasks",
                        count=hospital.nursing.urgent_open_tasks,
                        description="Urgent nursing tasks remain open.",
                    )
                )

            if hospital.nursing.overdue_open_tasks:
                alerts.append(
                    DashboardAlertSchema(
                        key="overdue_nursing_tasks",
                        severity="warning",
                        title="Overdue nursing tasks",
                        count=hospital.nursing.overdue_open_tasks,
                        description="Nursing tasks are past their due time.",
                    )
                )

        if hospital.emar is not None:
            metrics.append(
                build_metric(
                    key="emar_due",
                    label="Medications due",
                    value=hospital.emar.due,
                    unit="administrations",
                )
            )

            if hospital.emar.missed:
                alerts.append(
                    DashboardAlertSchema(
                        key="missed_medication_administrations",
                        severity="critical",
                        title="Missed medication administrations",
                        count=hospital.emar.missed,
                        description=(
                            "Missed eMAR administrations require nursing "
                            "follow-up."
                        ),
                    )
                )

    elif role is Role.PHARMACIST:
        reconciliation = hospital.medication_reconciliation

        if reconciliation is not None:
            metrics.append(
                build_metric(
                    key="draft_medication_reconciliations",
                    label="Draft medication reconciliations",
                    value=reconciliation.draft,
                    unit="reconciliations",
                )
            )

            if reconciliation.draft_discharge:
                alerts.append(
                    DashboardAlertSchema(
                        key="draft_discharge_reconciliations",
                        severity="warning",
                        title="Discharge reconciliations need finalization",
                        count=reconciliation.draft_discharge,
                        description=(
                            "Draft discharge medication reconciliations "
                            "remain open."
                        ),
                    )
                )

    return metrics, alerts


def _get_my_departments(
    staff_id: int,
    clinic_id: int,
) -> list[ClinicalDepartmentSchema]:
    rows = db.session.execute(
        db.select(
            Department.id,
            Department.code,
            Department.name,
            StaffDepartment.status,
            StaffDepartment.is_primary,
        )
        .join(
            StaffDepartment,
            and_(
                StaffDepartment.department_id
                == Department.id,
                StaffDepartment.clinic_id
                == Department.clinic_id,
            ),
        )
        .where(
            Department.clinic_id == clinic_id,
            StaffDepartment.staff_id == staff_id,
            StaffDepartment.status
            != StaffDepartmentStatus.ENDED,
        )
        .order_by(
            StaffDepartment.is_primary.desc(),
            StaffDepartment.status.asc(),
            StaffDepartment.assigned_at.asc(),
            StaffDepartment.id.asc(),
        )
    ).all()

    return [
        ClinicalDepartmentSchema(
            department_id=department_id,
            code=code,
            name=name,
            status=status,
            is_primary=is_primary,
        )
        for (
            department_id,
            code,
            name,
            status,
            is_primary,
        ) in rows
    ]


def _doctor_my_patient_source_ids(
    *,
    clinic_id: int,
    staff_id: int,
    start,
    end,
):
    active_consultations = (
        db.select(
            Consultation.patient_id.label("patient_id")
        )
        .join(
            Patient,
            Patient.id == Consultation.patient_id,
        )
        .where(
            Patient.clinic_id == clinic_id,
            Patient.is_active.is_(True),
            Consultation.clinic_id == clinic_id,
            Consultation.staff_id == staff_id,
            Consultation.status
            == ConsultationStatus.IN_PROGRESS,
        )
    )

    scheduled_appointments = (
        db.select(
            Appointment.patient_id.label("patient_id")
        )
        .join(
            Patient,
            Patient.id == Appointment.patient_id,
        )
        .where(
            Patient.clinic_id == clinic_id,
            Patient.is_active.is_(True),
            Appointment.clinic_id == clinic_id,
            Appointment.staff_id == staff_id,
            Appointment.status.in_(
                [
                    AppointmentStatus.SCHEDULED,
                    AppointmentStatus.CONFIRMED,
                ]
            ),
            Appointment.scheduled_start >= start,
            Appointment.scheduled_start < end,
        )
    )

    pending_labs = (
        db.select(
            LabOrder.patient_id.label("patient_id")
        )
        .join(
            Patient,
            Patient.id == LabOrder.patient_id,
        )
        .where(
            Patient.clinic_id == clinic_id,
            Patient.is_active.is_(True),
            LabOrder.clinic_id == clinic_id,
            LabOrder.ordered_by_id == staff_id,
            LabOrder.status.in_(
                [
                    LabOrderStatus.ORDERED,
                    LabOrderStatus.SAMPLE_COLLECTED,
                    LabOrderStatus.IN_PROGRESS,
                ]
            ),
        )
    )

    active_prescriptions = (
        db.select(
            Prescription.patient_id.label("patient_id")
        )
        .join(
            Patient,
            Patient.id == Prescription.patient_id,
        )
        .where(
            Patient.clinic_id == clinic_id,
            Patient.is_active.is_(True),
            Prescription.clinic_id == clinic_id,
            Prescription.prescribed_by_id == staff_id,
            Prescription.status
            == PrescriptionStatus.ACTIVE,
        )
    )

    return (
        active_consultations,
        scheduled_appointments,
        pending_labs,
        active_prescriptions,
    )


def _doctor_my_patient_rows(
    *,
    clinic_id: int,
    staff_id: int,
    start,
    end,
    preview_limit: int,
):
    group_columns = (
        Patient.id,
        Patient.patient_number,
        Patient.first_name,
        Patient.last_name,
    )

    consultation_event = db.func.min(
        Consultation.started_at
    ).label("event_at")

    consultation_rows = db.session.execute(
        db.select(
            *group_columns,
            consultation_event,
        )
        .join(
            Consultation,
            Consultation.patient_id == Patient.id,
        )
        .where(
            Patient.clinic_id == clinic_id,
            Patient.is_active.is_(True),
            Consultation.clinic_id == clinic_id,
            Consultation.staff_id == staff_id,
            Consultation.status
            == ConsultationStatus.IN_PROGRESS,
        )
        .group_by(*group_columns)
        .order_by(
            consultation_event.asc(),
            Patient.id.asc(),
        )
        .limit(preview_limit)
    ).all()

    appointment_event = db.func.min(
        Appointment.scheduled_start
    ).label("event_at")

    appointment_rows = db.session.execute(
        db.select(
            *group_columns,
            appointment_event,
        )
        .join(
            Appointment,
            Appointment.patient_id == Patient.id,
        )
        .where(
            Patient.clinic_id == clinic_id,
            Patient.is_active.is_(True),
            Appointment.clinic_id == clinic_id,
            Appointment.staff_id == staff_id,
            Appointment.status.in_(
                [
                    AppointmentStatus.SCHEDULED,
                    AppointmentStatus.CONFIRMED,
                ]
            ),
            Appointment.scheduled_start >= start,
            Appointment.scheduled_start < end,
        )
        .group_by(*group_columns)
        .order_by(
            appointment_event.asc(),
            Patient.id.asc(),
        )
        .limit(preview_limit)
    ).all()

    lab_event = db.func.min(
        LabOrder.created_at
    ).label("event_at")

    lab_rows = db.session.execute(
        db.select(
            *group_columns,
            lab_event,
        )
        .join(
            LabOrder,
            LabOrder.patient_id == Patient.id,
        )
        .where(
            Patient.clinic_id == clinic_id,
            Patient.is_active.is_(True),
            LabOrder.clinic_id == clinic_id,
            LabOrder.ordered_by_id == staff_id,
            LabOrder.status.in_(
                [
                    LabOrderStatus.ORDERED,
                    LabOrderStatus.SAMPLE_COLLECTED,
                    LabOrderStatus.IN_PROGRESS,
                ]
            ),
        )
        .group_by(*group_columns)
        .order_by(
            lab_event.asc(),
            Patient.id.asc(),
        )
        .limit(preview_limit)
    ).all()

    prescription_event = db.func.max(
        Prescription.issued_at
    ).label("event_at")

    prescription_rows = db.session.execute(
        db.select(
            *group_columns,
            prescription_event,
        )
        .join(
            Prescription,
            Prescription.patient_id == Patient.id,
        )
        .where(
            Patient.clinic_id == clinic_id,
            Patient.is_active.is_(True),
            Prescription.clinic_id == clinic_id,
            Prescription.prescribed_by_id == staff_id,
            Prescription.status
            == PrescriptionStatus.ACTIVE,
        )
        .group_by(*group_columns)
        .order_by(
            prescription_event.desc(),
            Patient.id.asc(),
        )
        .limit(preview_limit)
    ).all()

    return (
        consultation_rows,
        appointment_rows,
        lab_rows,
        prescription_rows,
    )


def _get_doctor_my_patients(
    *,
    clinic_id: int,
    staff_id: int,
    start,
    end,
    preview_limit: int,
) -> ClinicalMyPatientsSchema:
    source_ids = _doctor_my_patient_source_ids(
        clinic_id=clinic_id,
        staff_id=staff_id,
        start=start,
        end=end,
    )

    all_source_ids = union_all(
        *source_ids
    ).subquery()

    total = int(
        db.session.execute(
            db.select(
                db.func.count(
                    db.distinct(
                        all_source_ids.c.patient_id
                    )
                )
            )
        ).scalar_one()
        or 0
    )

    rows_by_source = _doctor_my_patient_rows(
        clinic_id=clinic_id,
        staff_id=staff_id,
        start=start,
        end=end,
        preview_limit=preview_limit,
    )

    source_specs = (
        (
            "active_consultation",
            "continue_consultation",
            rows_by_source[0],
        ),
        (
            "scheduled_appointment",
            "prepare_for_appointment",
            rows_by_source[1],
        ),
        (
            "pending_lab_order",
            "follow_up_lab_order",
            rows_by_source[2],
        ),
        (
            "active_prescription",
            "review_medication_plan",
            rows_by_source[3],
        ),
    )

    candidates: dict[int, dict] = {}

    for source, next_action, rows in source_specs:
        for (
            patient_id,
            patient_number,
            first_name,
            last_name,
            event_at,
        ) in rows:
            candidate = candidates.get(patient_id)

            if candidate is None:
                candidates[patient_id] = {
                    "patient_id": patient_id,
                    "patient_number": patient_number,
                    "first_name": first_name,
                    "last_name": last_name,
                    "primary_source": source,
                    "care_sources": [source],
                    "next_action": next_action,
                    "next_action_at": event_at,
                }
            elif source not in candidate["care_sources"]:
                candidate["care_sources"].append(source)

    visible = list(candidates.values())[:preview_limit]
    visible_ids = [item["patient_id"] for item in visible]

    tag_queries = []

    tag_specs = (
        (
            Consultation.patient_id,
            "active_consultation",
            [
                Consultation.clinic_id == clinic_id,
                Consultation.staff_id == staff_id,
                Consultation.status
                == ConsultationStatus.IN_PROGRESS,
            ],
        ),
        (
            Appointment.patient_id,
            "scheduled_appointment",
            [
                Appointment.clinic_id == clinic_id,
                Appointment.staff_id == staff_id,
                Appointment.status.in_(
                    [
                        AppointmentStatus.SCHEDULED,
                        AppointmentStatus.CONFIRMED,
                    ]
                ),
                Appointment.scheduled_start >= start,
                Appointment.scheduled_start < end,
            ],
        ),
        (
            LabOrder.patient_id,
            "pending_lab_order",
            [
                LabOrder.clinic_id == clinic_id,
                LabOrder.ordered_by_id == staff_id,
                LabOrder.status.in_(
                    [
                        LabOrderStatus.ORDERED,
                        LabOrderStatus.SAMPLE_COLLECTED,
                        LabOrderStatus.IN_PROGRESS,
                    ]
                ),
            ],
        ),
        (
            Prescription.patient_id,
            "active_prescription",
            [
                Prescription.clinic_id == clinic_id,
                Prescription.prescribed_by_id == staff_id,
                Prescription.status
                == PrescriptionStatus.ACTIVE,
            ],
        ),
    )

    for patient_column, source, filters in tag_specs:
        tag_queries.append(
            db.select(
                patient_column.label("patient_id"),
                literal(source).label("care_source"),
            )
            .join(
                Patient,
                Patient.id == patient_column,
            )
            .where(
                Patient.clinic_id == clinic_id,
                Patient.is_active.is_(True),
                patient_column.in_(visible_ids),
                *filters,
            )
        )

    tags = db.session.execute(
        union_all(*tag_queries)
    ).all()

    by_patient = {
        item["patient_id"]: item
        for item in visible
    }

    for patient_id, source in tags:
        item = by_patient.get(patient_id)

        if (
            item is not None
            and source not in item["care_sources"]
        ):
            item["care_sources"].append(source)

    order = {
        source: index
        for index, source in enumerate(
            DOCTOR_MY_PATIENT_SOURCE_ORDER
        )
    }

    items = []

    for candidate in visible:
        candidate["care_sources"] = sorted(
            candidate["care_sources"],
            key=order.__getitem__,
        )

        items.append(
            ClinicalMyPatientSchema(
                **candidate
            )
        )

    return ClinicalMyPatientsSchema(
        total=total,
        preview_limit=preview_limit,
        items=items,
    )


def _get_nurse_my_patients(
    *,
    clinic_id: int,
    staff_id: int,
    preview_limit: int,
) -> ClinicalMyPatientsSchema:
    open_statuses = (
        NursingCareTaskStatus.PENDING,
        NursingCareTaskStatus.IN_PROGRESS,
    )

    base_filters = (
        Patient.clinic_id == clinic_id,
        Patient.is_active.is_(True),
        NursingCareTask.clinic_id == clinic_id,
        NursingCareTask.assigned_to_staff_id == staff_id,
        NursingCareTask.status.in_(open_statuses),
        Admission.status == AdmissionStatus.ADMITTED,
        Ward.clinic_id == clinic_id,
    )

    total = int(
        db.session.execute(
            db.select(
                db.func.count(
                    db.distinct(
                        NursingCareTask.patient_id
                    )
                )
            )
            .select_from(NursingCareTask)
            .join(
                Patient,
                Patient.id
                == NursingCareTask.patient_id,
            )
            .join(
                Admission,
                Admission.id
                == NursingCareTask.admission_id,
            )
            .join(
                Bed,
                Bed.id == Admission.bed_id,
            )
            .join(
                Ward,
                Ward.id == Bed.ward_id,
            )
            .where(*base_filters)
        ).scalar_one()
        or 0
    )

    priority_rank = case(
        (
            NursingCareTask.priority
            == NursingCareTaskPriority.URGENT,
            0,
        ),
        (
            NursingCareTask.priority
            == NursingCareTaskPriority.HIGH,
            1,
        ),
        else_=2,
    )

    due_missing = case(
        (
            NursingCareTask.due_at.is_(None),
            1,
        ),
        else_=0,
    )

    ranked = (
        db.select(
            Patient.id.label("patient_id"),
            Patient.patient_number.label(
                "patient_number"
            ),
            Patient.first_name.label("first_name"),
            Patient.last_name.label("last_name"),
            Admission.id.label("admission_id"),
            Ward.name.label("ward_name"),
            Bed.bed_number.label("bed_number"),
            NursingCareTask.priority.label(
                "task_priority"
            ),
            NursingCareTask.due_at.label("due_at"),
            priority_rank.label("priority_rank"),
            due_missing.label("due_missing"),
            db.func.count(NursingCareTask.id)
            .over(
                partition_by=Patient.id,
            )
            .label("open_task_count"),
            db.func.row_number()
            .over(
                partition_by=Patient.id,
                order_by=[
                    priority_rank.asc(),
                    due_missing.asc(),
                    NursingCareTask.due_at.asc(),
                    NursingCareTask.id.asc(),
                ],
            )
            .label("row_number"),
        )
        .select_from(NursingCareTask)
        .join(
            Patient,
            Patient.id == NursingCareTask.patient_id,
        )
        .join(
            Admission,
            Admission.id == NursingCareTask.admission_id,
        )
        .join(
            Bed,
            Bed.id == Admission.bed_id,
        )
        .join(
            Ward,
            Ward.id == Bed.ward_id,
        )
        .where(*base_filters)
        .subquery()
    )

    rows = db.session.execute(
        db.select(
            ranked.c.patient_id,
            ranked.c.patient_number,
            ranked.c.first_name,
            ranked.c.last_name,
            ranked.c.admission_id,
            ranked.c.ward_name,
            ranked.c.bed_number,
            ranked.c.task_priority,
            ranked.c.due_at,
            ranked.c.open_task_count,
        )
        .where(
            ranked.c.row_number == 1,
        )
        .order_by(
            ranked.c.priority_rank.asc(),
            ranked.c.due_missing.asc(),
            ranked.c.due_at.asc(),
            ranked.c.patient_id.asc(),
        )
        .limit(preview_limit)
    ).all()

    items = [
        ClinicalMyPatientSchema(
            patient_id=patient_id,
            patient_number=patient_number,
            first_name=first_name,
            last_name=last_name,
            primary_source="assigned_nursing_task",
            care_sources=["assigned_nursing_task"],
            next_action="complete_nursing_task",
            next_action_at=due_at,
            admission_id=admission_id,
            ward_name=ward_name,
            bed_number=bed_number,
            nursing_task_priority=task_priority,
            open_nursing_tasks=int(
                open_task_count or 0
            ),
        )
        for (
            patient_id,
            patient_number,
            first_name,
            last_name,
            admission_id,
            ward_name,
            bed_number,
            task_priority,
            due_at,
            open_task_count,
        ) in rows
    ]

    return ClinicalMyPatientsSchema(
        total=total,
        preview_limit=preview_limit,
        items=items,
    )


def _get_my_patients(
    *,
    role: Role,
    staff_id: int,
    clinic_id: int,
    start,
    end,
    preview_limit: int = MY_PATIENTS_PREVIEW_LIMIT,
) -> ClinicalMyPatientsSchema:
    if role is Role.DOCTOR:
        return _get_doctor_my_patients(
            clinic_id=clinic_id,
            staff_id=staff_id,
            start=start,
            end=end,
            preview_limit=preview_limit,
        )

    if role is Role.NURSE:
        return _get_nurse_my_patients(
            clinic_id=clinic_id,
            staff_id=staff_id,
            preview_limit=preview_limit,
        )

    return ClinicalMyPatientsSchema(
        preview_limit=preview_limit,
    )


def get_clinical_dashboard(
    *,
    actor: User,
    query: DashboardQuerySchema | None = None,
) -> ClinicalDashboardSchema:
    if actor.role not in CLINICAL_ROLES:
        raise ValidationError(
            "Clinical dashboard is not available "
            "to this user"
        )

    if not actor.is_active:
        raise ValidationError(
            "User account is inactive"
        )

    if actor.clinic_id is None or actor.clinic_id <= 0:
        raise ValidationError(
            "Clinical user is not associated "
            "with a valid clinic"
        )

    staff = actor.staff

    if staff is None:
        raise ValidationError(
            "Clinical user is not associated "
            "with a staff profile"
        )

    if staff.status is not StaffStatus.ACTIVE:
        raise ValidationError(
            "Clinical staff profile is not active"
        )

    clinic_id = actor.clinic_id

    period = resolve_dashboard_period(
        query, clinic_id=clinic_id,
    )

    start, end = period_bounds(
        period, clinic_id=clinic_id,
    )

    my_departments = _get_my_departments(
        staff_id=staff.id,
        clinic_id=clinic_id,
    )

    my_patients = _get_my_patients(
        role=actor.role,
        staff_id=staff.id,
        clinic_id=clinic_id,
        start=start,
        end=end,
    )

    appointments_today_count = (
        db.select(
            db.func.count(
                Appointment.id,
            )
        )
        .where(
            Appointment.clinic_id == clinic_id,
            Appointment.staff_id == staff.id,
            Appointment.status.in_(
                [
                    AppointmentStatus.SCHEDULED,
                    AppointmentStatus.CONFIRMED,
                ]
            ),
            Appointment.scheduled_start >= start,
            Appointment.scheduled_start < end,
        )
        .scalar_subquery()
    )

    confirmed_appointments_today_count = (
        db.select(
            db.func.count(
                Appointment.id,
            )
        )
        .where(
            Appointment.clinic_id == clinic_id,
            Appointment.staff_id == staff.id,
            Appointment.status
            == AppointmentStatus.CONFIRMED,
            Appointment.scheduled_start >= start,
            Appointment.scheduled_start < end,
        )
        .scalar_subquery()
    )

    pending_consultations_count = (
        db.select(
            db.func.count(
                Consultation.id,
            )
        )
        .where(
            Consultation.clinic_id == clinic_id,
            Consultation.staff_id == staff.id,
            Consultation.status
            == ConsultationStatus.IN_PROGRESS,
        )
        .scalar_subquery()
    )

    lab_count_statement = (
        db.select(
            db.func.count(
                LabOrder.id,
            )
        )
        .where(
            LabOrder.clinic_id == clinic_id,
            LabOrder.status.in_(
                [
                    LabOrderStatus.ORDERED,
                    LabOrderStatus.SAMPLE_COLLECTED,
                    LabOrderStatus.IN_PROGRESS,
                ]
            ),
        )
    )

    if actor.role is not Role.LAB_TECHNICIAN:
        lab_count_statement = (
            lab_count_statement.where(
                LabOrder.ordered_by_id == staff.id,
            )
        )

    pending_lab_orders_count = (
        lab_count_statement.scalar_subquery()
    )

    prescription_count_statement = (
        db.select(
            db.func.count(
                Prescription.id,
            )
        )
        .where(
            Prescription.clinic_id == clinic_id,
            Prescription.status
            == PrescriptionStatus.ACTIVE,
        )
    )

    if actor.role is not Role.PHARMACIST:
        prescription_count_statement = (
            prescription_count_statement.where(
                Prescription.prescribed_by_id
                == staff.id,
            )
        )

    active_prescriptions_count = (
        prescription_count_statement.scalar_subquery()
    )

    active_admissions_count = (
        db.select(
            db.func.count(
                Admission.id,
            )
        )
        .select_from(
            Admission,
        )
        .join(
            Patient,
            Admission.patient_id == Patient.id,
        )
        .where(
            Patient.clinic_id == clinic_id,
            Admission.status
            == AdmissionStatus.ADMITTED,
        )
        .scalar_subquery()
    )

    overview_counts = (
        db.session.execute(
            db.select(
                appointments_today_count.label(
                    "appointments_today"
                ),
                confirmed_appointments_today_count.label(
                    "confirmed_appointments_today"
                ),
                pending_consultations_count.label(
                    "pending_consultations"
                ),
                pending_lab_orders_count.label(
                    "pending_lab_orders"
                ),
                active_prescriptions_count.label(
                    "active_prescriptions"
                ),
                active_admissions_count.label(
                    "active_admissions"
                ),
            )
        )
        .mappings()
        .one()
    )

    appointments_today = int(
        overview_counts["appointments_today"] or 0
    )
    confirmed_appointments_today = int(
        overview_counts[
            "confirmed_appointments_today"
        ]
        or 0
    )
    pending_consultations = int(
        overview_counts["pending_consultations"] or 0
    )
    pending_lab_orders = int(
        overview_counts["pending_lab_orders"] or 0
    )
    active_prescriptions = int(
        overview_counts["active_prescriptions"] or 0
    )
    active_admissions = int(
        overview_counts["active_admissions"] or 0
    )

    overview = ClinicalDashboardOverviewSchema(
        appointments_today=int(
            appointments_today
        ),
        confirmed_appointments_today=int(
            confirmed_appointments_today
        ),
        pending_consultations=int(
            pending_consultations
        ),
        pending_lab_orders=int(
            pending_lab_orders
        ),
        active_prescriptions=int(
            active_prescriptions
        ),
        active_admissions=int(
            active_admissions
        ),
    )

    hospital = _build_hospital_dashboard(
        role=actor.role,
        clinic_id=clinic_id,
    )

    (
        hospital_metrics,
        hospital_alerts,
    ) = _hospital_workflow_presentation(
        role=actor.role,
        hospital=hospital,
    )

    ai_data = build_ai_aggregates(
        clinic_id=clinic_id,
        user_id=actor.id,
        period=period,
    )

    ai = ClinicalAIDashboardSchema(
        overview=ClinicalAIOverviewSchema(
            ai_requests=ai_data[
                "total_ai_requests"
            ],
            pending_reviews=ai_data[
                "pending_reviews"
            ],
            high_risk_results=ai_data[
                "high_risk_results"
            ],
            critical_risk_results=ai_data[
                "critical_risk_results"
            ],
            approved_results=ai_data[
                "approved_reviews"
            ],
            rejected_results=ai_data[
                "rejected_reviews"
            ],
        ),
        feature_usage=[
            ClinicalAIFeatureUsageSchema(
                feature=item[
                    "feature"
                ],
                request_count=item[
                    "request_count"
                ],
            )
            for item in ai_data[
                "feature_usage"
            ]
        ],
        risk_summary=[
            ClinicalAIRiskSummarySchema(
                **item,
            )
            for item in ai_data[
                "risk_summary"
            ]
        ],
        review_summary=[
            ClinicalAIReviewSummarySchema(
                **item,
            )
            for item in ai_data[
                "approval_summary"
            ]
        ],
    )

    chat = build_chat_summary(
        user_id=actor.id,
        clinic_id=clinic_id,
        period=period,
    )

    metrics = [
        build_metric(
            key="appointments",
            label="Appointments",
            value=int(
                appointments_today
            ),
            unit="appointments",
        ),
        build_metric(
            key="my_patients",
            label="My patients",
            value=my_patients.total,
            unit="patients",
        ),
        build_metric(
            key="pending_consultations",
            label="Pending consultations",
            value=int(
                pending_consultations
            ),
            unit="consultations",
        ),
        build_metric(
            key="pending_labs",
            label="Pending laboratory orders",
            value=int(
                pending_lab_orders
            ),
            unit="orders",
        ),
        build_metric(
            key="ai_requests",
            label="My AI requests",
            value=ai_data[
                "total_ai_requests"
            ],
            unit="requests",
        ),
        build_metric(
            key="unread_chat",
            label="Unread chat messages",
            value=chat.unread_messages,
            unit="messages",
        ),
    ]

    metrics.extend(
        hospital_metrics,
    )

    alerts = []
    alerts.extend(
        hospital_alerts,
    )

    if ai_data[
        "critical_risk_results"
    ]:
        alerts.append(
            DashboardAlertSchema(
                key="critical_ai_results",
                severity="critical",
                title="Critical AI results",
                count=ai_data[
                    "critical_risk_results"
                ],
                description=(
                    "Critical-risk AI results "
                    "generated under your account."
                ),
            )
        )

    if ai_data[
        "pending_reviews"
    ]:
        alerts.append(
            DashboardAlertSchema(
                key="pending_ai_reviews",
                severity="warning",
                title="Pending AI reviews",
                count=ai_data[
                    "pending_reviews"
                ],
                description=(
                    "Your AI results awaiting review."
                ),
            )
        )

    if chat.priority_messages:
        alerts.append(
            DashboardAlertSchema(
                key="priority_chat_messages",
                severity="critical",
                title="Priority chat messages",
                count=chat.priority_messages,
                description=(
                    "Urgent or STAT messages "
                    "in active conversations."
                ),
            )
        )

    return ClinicalDashboardSchema(
        context=build_dashboard_context(
            role=actor.role,
            scope="clinic",
            clinic_id=clinic_id,
        ),
        period=period,
        overview=overview,
        hospital=hospital,
        my_departments=my_departments,
        my_patients=my_patients,
        ai=ai,
        chat=chat,
        metrics=metrics,
        alerts=alerts,
        recent_activity=build_recent_activity(
            clinic_id=clinic_id,
        ),
    )