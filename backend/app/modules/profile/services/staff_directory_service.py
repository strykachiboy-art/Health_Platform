"""Minimal professional directory. Explicit operational membership, no HR or account grants."""
from flask import request
from flask_jwt_extended import get_jwt_identity
from sqlalchemy import select, func, or_, and_
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.enums.department_enums import DepartmentStatus
from app.core.enums.staff_department_enums import StaffDepartmentStatus
from app.core.exceptions import NotFoundError, ValidationError
from app.core.utils.decorators import get_current_clinic_id
from app.core.utils.specialized_selection import query
from app.core.utils.record_selection import positive_int
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import ClinicMembership, TenantMembership
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.staff.models.staff_model import Staff
from app.modules.staff.models.staff_department_model import StaffDepartment
from app.modules.department.models.department_model import Department
from app.modules.profile.services import win09_private_avatar as avatar
from app.modules.profile.services.profile_service import update_profile

ROLES = tuple(r for r in Role if r not in (Role.PATIENT, Role.SUPER_ADMIN, Role.OTHER, Role.SUPPORT_STAFF))


def scope(cid):
    role_match = or_(*(and_(User.role == r, ClinicMembership.role == r.value) for r in ROLES))
    return (select(Staff, User).select_from(Staff).join(User, Staff.user_id == User.id)
            .join(ClinicMembership, ClinicMembership.user_id == User.id)
            .join(Clinic, Clinic.id == ClinicMembership.clinic_id)
            .join(TenantMembership, and_(TenantMembership.user_id == User.id,
                                       TenantMembership.organization_id == ClinicMembership.organization_id))
            .where(Staff.clinic_id == cid, User.clinic_id == cid, User.is_active.is_(True),
                   Staff.status.in_((StaffStatus.ACTIVE, StaffStatus.ON_LEAVE)),
                   ClinicMembership.clinic_id == cid,
                   ClinicMembership.organization_id == Clinic.organization_id,
                   ClinicMembership.is_active.is_(True), ClinicMembership.revoked_at.is_(None),
                   TenantMembership.is_active.is_(True), TenantMembership.status == 'active', role_match)
            .execution_options(populate_existing=True))


def actor():
    if request.headers.get('X-Emergency-Access-ID') is not None:
        raise ValidationError('Emergency access does not authorize staff directory access')
    cid = get_current_clinic_id(required=True)
    ensure_clinic_active(cid)
    uid = int(get_jwt_identity())
    row = db.session.execute(scope(cid).where(User.id == uid)).one_or_none()
    if row is None:
        raise NotFoundError('Staff directory unavailable')
    return cid, uid


def memberships(cid):
    return (select(StaffDepartment.staff_id, Department.name)
            .join(Department, and_(Department.id == StaffDepartment.department_id,
                                   Department.clinic_id == cid))
            .where(StaffDepartment.clinic_id == cid, StaffDepartment.status == StaffDepartmentStatus.ACTIVE,
                   Department.status == DepartmentStatus.ACTIVE))


def serialize(cid, uid, rows):
    names = {}
    ids = [s.id for s, _ in rows]
    if ids:
        for staff_id, name in db.session.execute(memberships(cid).where(StaffDepartment.staff_id.in_(ids)).order_by(Department.name)):
            names.setdefault(staff_id, []).append(name)
    return [{'id': s.id, 'clinic_id': cid, 'first_name': s.first_name, 'last_name': s.last_name,
             'role': u.role.value, 'specialty': s.specialty, 'status': s.status.value,
             'departments': names.get(s.id, []), 'is_self': u.id == uid,
             'phone': s.phone if u.id == uid else None,
             'has_avatar': bool(avatar.enabled() and u.profile_image_storage_key and
                                u.profile_image_storage_key.startswith(avatar.PREFIX))}
            for s, u in rows]


def directory():
    cid, uid = actor()
    q, exact, page, limit = query(('role', 'department'))
    stmt = scope(cid)
    if exact is not None:
        stmt = stmt.where(Staff.id == exact)
    if q:
        stmt = stmt.where(or_(func.lower(Staff.first_name).contains(q, autoescape=True),
                              func.lower(Staff.last_name).contains(q, autoescape=True),
                              func.lower(Staff.first_name + ' ' + Staff.last_name).contains(q, autoescape=True),
                              func.lower(Staff.specialty).contains(q, autoescape=True)))
    if 'role' in request.args:
        role = request.args['role']
        if role not in {r.value for r in ROLES}:
            raise ValidationError('Invalid staff role')
        stmt = stmt.where(User.role == Role(role))
    if 'department' in request.args:
        term = request.args['department'].strip().lower()
        if not term or len(term) > 150 or any(ord(c) < 32 or ord(c) == 127 for c in term):
            raise ValidationError('Invalid department search')
        stmt = stmt.where(Staff.id.in_(memberships(cid).with_only_columns(StaffDepartment.staff_id)
                                     .where(func.lower(Department.name).contains(term, autoescape=True))))
    rows = db.session.execute(stmt.order_by(Staff.last_name, Staff.first_name, Staff.id)
                              .offset((page - 1) * limit).limit(limit + 1)).all()
    return {'clinic_id': cid, 'page': page, 'per_page': limit, 'has_next': len(rows) > limit,
            'items': serialize(cid, uid, rows[:limit])}


def selected(staff_id):
    cid, uid = actor()
    if request.args:
        raise ValidationError('Unexpected profile parameters')
    row = db.session.execute(scope(cid).where(Staff.id == positive_int(staff_id, 'staff_id'))).one_or_none()
    if row is None:
        raise NotFoundError('Staff profile unavailable')
    return cid, uid, row


def profile(staff_id):
    cid, uid, row = selected(staff_id)
    return serialize(cid, uid, [row])[0]


def edit(staff_id):
    cid, uid, (staff, user) = selected(staff_id)
    if user.id != uid:
        raise NotFoundError('Staff profile unavailable')
    body = request.get_json(silent=True)
    if not isinstance(body, dict) or not body or set(body) - {'first_name', 'last_name', 'phone'}:
        raise ValidationError('Only personal profile fields can be edited')
    normalized = {}
    for k, v in body.items():
        if k == 'phone' and v is None:
            normalized[k] = None
            continue
        if not isinstance(v, str) or len(v.strip()) > (30 if k == 'phone' else 80) or any(ord(c) < 32 or ord(c) == 127 for c in v):
            raise ValidationError('Invalid personal profile field')
        if k != 'phone' and not v.strip():
            raise ValidationError('Name is required')
        normalized[k] = v.strip() or None
    # Existing audited profile service; no role, specialty, employment or department writes.
    update_profile(uid, **normalized)
    return profile(staff_id)


def picture(staff_id):
    _, _, (_, user) = selected(staff_id)
    # Authorization above is independent of the owner's JWT. Only decrypt the
    # exact eligible target's existing private image, never a client storage key.
    return avatar._read_authorized_user(user)
