"""Ordinary staff chat discovery and invitation decisions; no message access grant."""
from datetime import datetime, timezone

from app.core.auth.user.models.user_model import User
from app.core.audit.services.audit_service import create_audit_log
from app.core.enums.audit_enums import AuditAction
from app.core.enums.chat_enums import ConversationStatus, ConversationType, ParticipantRole, ParticipantStatus
from app.core.enums.role_enums import Role
from app.core.enums.staff_enums import StaffStatus
from app.core.exceptions import NotFoundError, ValidationError
from app.core.utils.decorators import transactional
from app.extensions import db
from app.modules.chat.models.admission_case_conversation_model import AdmissionCaseConversation
from app.modules.chat.models.conversation_model import Conversation
from app.modules.chat.models.conversation_participant_model import ConversationParticipant
from app.modules.chat.services.chat_policy_service import ChatPolicyService
from app.modules.chat.rule.rule_engine import ChatRule, ChatRuleEngine
from app.modules.chat.services.chat_security_service import ChatSecurityService
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import ClinicMembership, TenantMembership
from app.modules.clinic.services.clinic_service import ensure_clinic_active
from app.modules.staff.models.staff_model import Staff


def _eligible(clinic_id):
    return (db.select(User, Staff, ClinicMembership.role).select_from(User)
            .join(Staff, Staff.user_id == User.id)
            .join(ClinicMembership, ClinicMembership.user_id == User.id)
            .join(Clinic, Clinic.id == ClinicMembership.clinic_id)
            .join(TenantMembership, db.and_(
                TenantMembership.user_id == User.id,
                TenantMembership.organization_id == ClinicMembership.organization_id))
            .where(User.clinic_id == clinic_id, User.is_active.is_(True),
                   User.role.notin_([Role.SUPER_ADMIN, Role.PATIENT]),
                   Staff.clinic_id == clinic_id, Staff.status == StaffStatus.ACTIVE,
                   ClinicMembership.clinic_id == clinic_id,
                   ClinicMembership.organization_id == Clinic.organization_id,
                   ClinicMembership.is_active.is_(True), ClinicMembership.revoked_at.is_(None),
                   TenantMembership.is_active.is_(True), TenantMembership.status == 'active'))


def require_eligible_staff(clinic_id, user_id):
    row = db.session.execute(_eligible(clinic_id).where(User.id == user_id).execution_options(populate_existing=True)).one_or_none()
    if row is None or row[2] != row[0].role.value:
        raise NotFoundError('Chat contact unavailable')
    return row[0]


def _page(page, per_page):
    if type(page) is not int or type(per_page) is not int or page < 1 or page > 100000 or not 1 <= per_page <= 100:
        raise ValidationError('Invalid chat management pagination')


def contacts(clinic_id, actor_id, page, per_page, search=""):
    _page(page, per_page)
    ensure_clinic_active(clinic_id)
    ChatPolicyService.ensure_chat_enabled(clinic_id)
    require_eligible_staff(clinic_id, actor_id)
    # Role names in the grant are wire values, while the SQL enum uses names.
    # Filter eligibility before pagination; never return email or phone.
    role_match = db.or_(*(db.and_(User.role == r, ClinicMembership.role == r.value) for r in Role))
    if not isinstance(search, str) or len(search) > 100:
        raise ValidationError('Invalid chat contact search')
    stmt = _eligible(clinic_id).where(User.id != actor_id, role_match)
    search = search.strip()
    if search:
        # Literal matching, including SQL wildcard characters. Search only the
        # same eligible, tenant-scoped result set; never expose email or phone.
        literal = search.replace('!', '!!').replace('%', '!%').replace('_', '!_')
        pattern = '%' + literal + '%'
        stmt = stmt.where(db.or_(Staff.first_name.ilike(pattern, escape='!'),
                                 Staff.last_name.ilike(pattern, escape='!'),
                                 (Staff.first_name + ' ' + Staff.last_name).ilike(pattern, escape='!')))
    rows = db.session.execute(stmt.order_by(Staff.id).offset((page - 1) * per_page).limit(per_page + 1)).all()
    return {'items': [{'user_id': u.id, 'staff_id': s.id, 'clinic_id': clinic_id,
                       'name': f'{s.first_name} {s.last_name}', 'role': u.role.value}
                      for u, s, _ in rows[:per_page]], 'page': page, 'per_page': per_page,
            'has_next': len(rows) > per_page,
            'max_group_participants': ChatRuleEngine.resolve(clinic_id, ChatRule.MAX_GROUP_PARTICIPANTS)}


def _ordinary_conditions():
    return (Conversation.conversation_type.in_([ConversationType.DIRECT, ConversationType.GROUP]),
            Conversation.patient_id.is_(None), Conversation.appointment_id.is_(None),
            Conversation.consultation_id.is_(None),
            ~db.select(AdmissionCaseConversation.id).where(
                AdmissionCaseConversation.conversation_id == Conversation.id).exists())


def ordinary(conversation):
    return (conversation.conversation_type in (ConversationType.DIRECT, ConversationType.GROUP)
            and conversation.patient_id is None and conversation.appointment_id is None
            and conversation.consultation_id is None)


def lock_management(clinic_id, conversation_id):
    """Lock parent before membership checks. Canonical case membership is assignment-owned."""
    c = db.session.execute(db.select(Conversation).where(
        Conversation.id == conversation_id, Conversation.clinic_id == clinic_id
    ).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if c is None or db.session.scalar(db.select(AdmissionCaseConversation.id).where(
        AdmissionCaseConversation.conversation_id == conversation_id)) is not None:
        raise NotFoundError('Conversation management unavailable')
    return c


def group_management(clinic_id, actor_id, conversation_id):
    """Ordinary staff groups only; capabilities never grant message access."""
    ensure_clinic_active(clinic_id)
    ChatPolicyService.ensure_chat_enabled(clinic_id)
    require_eligible_staff(clinic_id, actor_id)
    c = lock_management(clinic_id, conversation_id)
    if not ordinary(c) or c.conversation_type != ConversationType.GROUP:
        raise NotFoundError('Group management unavailable')
    ChatSecurityService.ensure_user_can_access_conversation(actor_id, c.id)
    actor = db.session.execute(db.select(ConversationParticipant).where(
        ConversationParticipant.clinic_id == clinic_id,
        ConversationParticipant.conversation_id == c.id,
        ConversationParticipant.user_id == actor_id,
        ConversationParticipant.status == ParticipantStatus.ACCEPTED,
    )).scalar_one_or_none()
    if actor is None:
        raise NotFoundError('Group management unavailable')
    members = db.session.execute(db.select(ConversationParticipant).where(
        ConversationParticipant.clinic_id == clinic_id,
        ConversationParticipant.conversation_id == c.id,
        ConversationParticipant.status.in_((ParticipantStatus.PENDING, ParticipantStatus.ACCEPTED)),
    ).order_by(ConversationParticipant.id)).scalars().all()
    maximum = ChatRuleEngine.resolve(clinic_id, ChatRule.MAX_GROUP_PARTICIPANTS)
    active = c.status == ConversationStatus.ACTIVE
    admin = actor.role == ParticipantRole.ADMIN
    creator = actor_id == c.created_by_id
    return {'clinic_id': clinic_id, 'conversation_id': c.id,
            'created_by_id': c.created_by_id, 'actor_user_id': actor_id,
            'actor_role': actor.role.value, 'max_group_participants': maximum,
            'member_count': len(members), 'remaining_slots': max(0, maximum - len(members)),
            'can_invite': active and admin and len(members) < maximum,
            'can_delegate': active and admin and creator,
            'can_remove_members': active and admin,
            'participants': [{'id': p.id, 'user_id': p.user_id, 'role': p.role.value,
                              'status': p.status.value} for p in members]}


def _invitation_row(p, c):
    # No title, description, clinical context, message, or membership roster
    # prior to acceptance. An invite is not a conversation read receipt.
    return {'id': p.id, 'conversation_id': c.id, 'clinic_id': c.clinic_id,
            'user_id': p.user_id, 'conversation_type': c.conversation_type.value,
            'created_by_id': c.created_by_id, 'role': p.role.value, 'status': p.status.value}


def invitations(clinic_id, actor_id, page, per_page):
    _page(page, per_page)
    ensure_clinic_active(clinic_id)
    ChatPolicyService.ensure_chat_enabled(clinic_id)
    require_eligible_staff(clinic_id, actor_id)
    rows = db.session.execute(db.select(ConversationParticipant, Conversation)
        .join(Conversation, Conversation.id == ConversationParticipant.conversation_id)
        .where(Conversation.clinic_id == clinic_id, ConversationParticipant.clinic_id == clinic_id,
               ConversationParticipant.user_id == actor_id,
               ConversationParticipant.status == ParticipantStatus.PENDING,
               Conversation.status == ConversationStatus.ACTIVE, *_ordinary_conditions())
        .order_by(ConversationParticipant.id).offset((page - 1) * per_page).limit(per_page + 1)).all()
    return {'items': [_invitation_row(p, c) for p, c in rows[:per_page]],
            'page': page, 'per_page': per_page, 'has_next': len(rows) > per_page}


@transactional
def respond(clinic_id, actor_id, invitation_id, status):
    if status not in ('accepted', 'declined'):
        raise ValidationError('Invitation decision must be accepted or declined')
    ensure_clinic_active(clinic_id)
    ChatPolicyService.ensure_chat_enabled(clinic_id)
    require_eligible_staff(clinic_id, actor_id)
    cid = db.session.scalar(db.select(ConversationParticipant.conversation_id).where(
        ConversationParticipant.id == invitation_id, ConversationParticipant.clinic_id == clinic_id,
        ConversationParticipant.user_id == actor_id))
    if cid is None:
        raise NotFoundError('Invitation unavailable')
    c = lock_management(clinic_id, cid)
    if not ordinary(c) or c.status != ConversationStatus.ACTIVE:
        raise NotFoundError('Invitation unavailable')
    p = db.session.execute(db.select(ConversationParticipant).where(
        ConversationParticipant.id == invitation_id, ConversationParticipant.clinic_id == clinic_id,
        ConversationParticipant.conversation_id == c.id, ConversationParticipant.user_id == actor_id,
        ConversationParticipant.status == ParticipantStatus.PENDING
    ).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if p is None:
        raise NotFoundError('Invitation unavailable')
    # Recheck actor's eligibility after waiting for the parent lock.
    require_eligible_staff(clinic_id, actor_id)
    p.status = ParticipantStatus(status)
    if status == "accepted":
        p.inbox_hidden_at = None
    p.joined_at = datetime.now(timezone.utc) if status == 'accepted' else None
    p.left_at = None
    p.removed_at = None
    create_audit_log(action=AuditAction.UPDATE, entity_type='ConversationParticipant', entity_id=p.id,
                     user_id=actor_id, clinic_id=clinic_id, description='Responded to own ordinary chat invitation',
                     old_value={'status': 'pending'}, new_value={'status': status, 'conversation_id': c.id})
    from app.modules.chat.services.chat_g_notifications import ordinary_decided
    ordinary_decided(c, p, actor_id)
    db.session.flush()
    return _invitation_row(p, c)


@transactional
def set_inbox_visibility(clinic_id, actor_id, conversation_id, hidden):
    """Personal presentation only; never delete, revoke, mute or change other members."""
    if type(hidden) is not bool:
        raise ValidationError('Invalid inbox visibility')
    ensure_clinic_active(clinic_id)
    ChatPolicyService.ensure_chat_enabled(clinic_id)
    require_eligible_staff(clinic_id, actor_id)
    c = lock_management(clinic_id, conversation_id)
    if not ordinary(c):
        raise NotFoundError('Personal removal is unavailable for clinical conversations')
    ChatSecurityService.ensure_user_can_access_conversation(actor_id, c.id)
    p = db.session.execute(db.select(ConversationParticipant).where(
        ConversationParticipant.clinic_id == clinic_id, ConversationParticipant.conversation_id == c.id,
        ConversationParticipant.user_id == actor_id, ConversationParticipant.status == ParticipantStatus.ACCEPTED
    ).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if p is None:
        raise NotFoundError('Conversation unavailable')
    require_eligible_staff(clinic_id, actor_id)
    old = p.inbox_hidden_at is not None
    if old != hidden:
        p.inbox_hidden_at = datetime.now(timezone.utc) if hidden else None
        create_audit_log(action=AuditAction.UPDATE, entity_type='ConversationParticipant', entity_id=p.id,
                         user_id=actor_id, clinic_id=clinic_id, description='Personal chat inbox visibility changed',
                         old_value={'hidden': old}, new_value={'hidden': hidden})
    return {'conversation_id': c.id, 'hidden': hidden}
