from __future__ import annotations

from decimal import Decimal

from pydantic import BaseModel, ConfigDict, Field

from app.modules.dashboard.schemas.dashboard_schema import (
    DashboardContextSchema,
    DashboardPeriodSchema,
    DashboardMetricSchema,
)


from app.modules.dashboard.schemas.surgery_dashboard_schema import SurgeryDashboardWidgetSchema

class PatientDashboardOverviewSchema(BaseModel):
    upcoming_appointments: int = Field(
        ...,
        ge=0,
    )

    active_prescriptions: int = Field(
        ...,
        ge=0,
    )

    active_admissions: int = Field(
        ...,
        ge=0,
    )

    outstanding_balance_by_currency: dict[str, Decimal] = Field(default_factory=dict)
    outstanding_balance_unknown_count: int = Field(default=0, ge=0)
    outstanding_balance: Decimal | None = Field(
        ...,
        ge=0,
    )

    unread_notifications: int = Field(
        ...,
        ge=0,
    )

    model_config = ConfigDict(
        extra="forbid",
    )


class PatientDashboardSchema(BaseModel):
    context: DashboardContextSchema

    period: DashboardPeriodSchema

    overview: PatientDashboardOverviewSchema

    metrics: list[
        DashboardMetricSchema
    ] = Field(
        default_factory=list,
    )

    surgery: SurgeryDashboardWidgetSchema | None = None

    model_config = ConfigDict(
        extra="forbid",
    )