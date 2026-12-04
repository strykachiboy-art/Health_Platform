import pytest

from app.core.audit.models.audit_model import AuditLog
from app.core.audit.queries.entity_queries import (
    count_entity_audit_logs,
    get_entity_audit_logs,
    get_entity_audit_page,
)
from app.core.enums.audit_enums import AuditAction
from app.core.enums.role_enums import Role


def make_log(
    *,
    clinic_id,
    user_id=None,
    entity_type="Patient",
    entity_id=100,
    action=AuditAction.CREATE,
):
    return AuditLog(
        clinic_id=clinic_id,
        user_id=user_id,
        entity_type=entity_type,
        entity_id=entity_id,
        action=action,
    )


def test_get_entity_audit_logs_returns_entity_history(
    db_session,
):
    db_session.add(
        make_log(
            clinic_id=1,
            entity_type="Patient",
            entity_id=100,
        )
    )

    db_session.add(
        make_log(
            clinic_id=1,
            entity_type="Patient",
            entity_id=100,
            action=AuditAction.UPDATE,
        )
    )

    db_session.add(
        make_log(
            clinic_id=1,
            entity_type="Patient",
            entity_id=101,
        )
    )

    db_session.flush()

    result = get_entity_audit_logs(
        actor_role=Role.ADMIN,
        actor_clinic_id=1,
        entity_type="Patient",
        entity_id=100,
    )

    assert len(result) == 2
    assert all(log.clinic_id == 1 for log in result)
    assert all(log.entity_type == "Patient" for log in result)
    assert all(log.entity_id == 100 for log in result)


def test_get_entity_audit_logs_is_tenant_scoped(
    db_session,
):
    db_session.add(
        make_log(
            clinic_id=1,
            entity_type="Patient",
            entity_id=100,
        )
    )

    db_session.add(
        make_log(
            clinic_id=2,
            entity_type="Patient",
            entity_id=100,
        )
    )

    db_session.flush()

    result = get_entity_audit_logs(
        actor_role=Role.ADMIN,
        actor_clinic_id=1,
        entity_type="Patient",
        entity_id=100,
    )

    assert len(result) == 1
    assert result[0].clinic_id == 1


def test_super_admin_can_query_entity_across_clinics(
    db_session,
):
    db_session.add(
        make_log(
            clinic_id=1,
            entity_type="Patient",
            entity_id=100,
        )
    )

    db_session.add(
        make_log(
            clinic_id=2,
            entity_type="Patient",
            entity_id=100,
        )
    )

    db_session.flush()

    # Historical node ID retained; current platform scope is explicit, never global.
    with pytest.raises(PermissionError, match="An authorized clinic context is required"):
        get_entity_audit_logs(actor_role=Role.SUPER_ADMIN, actor_clinic_id=None, entity_type="Patient", entity_id=100)
    with pytest.raises(PermissionError, match="Audit clinic scope is not permitted"):
        get_entity_audit_logs(actor_role=Role.SUPER_ADMIN, actor_clinic_id=1, target_clinic_id=2, entity_type="Patient", entity_id=100)
    for clinic_id in (1, 2):
        result = get_entity_audit_logs(actor_role=Role.SUPER_ADMIN, actor_clinic_id=clinic_id, entity_type="Patient", entity_id=100)
        assert len(result) == 1
        assert result[0].clinic_id == clinic_id


def test_get_entity_audit_logs_supports_action_filter(
    db_session,
):
    db_session.add(
        make_log(
            clinic_id=1,
            entity_type="Patient",
            entity_id=100,
            action=AuditAction.CREATE,
        )
    )

    db_session.add(
        make_log(
            clinic_id=1,
            entity_type="Patient",
            entity_id=100,
            action=AuditAction.UPDATE,
        )
    )

    db_session.flush()

    result = get_entity_audit_logs(
        actor_role=Role.ADMIN,
        actor_clinic_id=1,
        entity_type="Patient",
        entity_id=100,
        action=AuditAction.UPDATE,
    )

    assert len(result) == 1
    assert result[0].action == AuditAction.UPDATE


def test_get_entity_audit_page_preserves_pagination(
    db_session,
):
    for index in range(5):
        db_session.add(
            make_log(
                clinic_id=1,
                entity_type="Patient",
                entity_id=100,
                action=(
                    AuditAction.CREATE
                    if index == 0
                    else AuditAction.UPDATE
                ),
            )
        )

    db_session.flush()

    result = get_entity_audit_page(
        actor_role=Role.ADMIN,
        actor_clinic_id=1,
        entity_type="Patient",
        entity_id=100,
        page=1,
        per_page=2,
    )

    assert result.total == 5
    assert result.page == 1
    assert result.per_page == 2
    assert len(result.items) == 2
    assert result.has_next is True


def test_count_entity_audit_logs_is_tenant_scoped(
    db_session,
):
    db_session.add(
        make_log(
            clinic_id=1,
            entity_type="Patient",
            entity_id=100,
        )
    )

    db_session.add(
        make_log(
            clinic_id=1,
            entity_type="Patient",
            entity_id=100,
        )
    )

    db_session.add(
        make_log(
            clinic_id=2,
            entity_type="Patient",
            entity_id=100,
        )
    )

    db_session.flush()

    count = count_entity_audit_logs(
        actor_role=Role.ADMIN,
        actor_clinic_id=1,
        entity_type="Patient",
        entity_id=100,
    )

    assert count == 2


@pytest.mark.parametrize(
    "entity_type",
    [
        "",
        "   ",
        "A" * 81,
        123,
    ],
)
def test_entity_type_validation(
    entity_type,
):
    with pytest.raises(
        ValueError,
    ):
        get_entity_audit_logs(
            actor_role=Role.ADMIN,
            actor_clinic_id=1,
            entity_type=entity_type,
            entity_id=100,
        )


@pytest.mark.parametrize(
    "role",
    [
        Role.DOCTOR,
        Role.NURSE,
        Role.PATIENT,
        Role.RECEPTIONIST,
        Role.ACCOUNTANT,
    ],
)
def test_non_admin_cannot_query_entity_history(
    role,
):
    with pytest.raises(
        PermissionError,
        match="Insufficient audit permissions",
    ):
        get_entity_audit_logs(
            actor_role=role,
            actor_clinic_id=1,
            entity_type="Patient",
            entity_id=100,
        )