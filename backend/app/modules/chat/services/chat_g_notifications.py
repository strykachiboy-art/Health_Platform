"""Transactional generic IN_APP alerts on existing notification rows.
No push provider, clinical payload, new queue, or access grant. Staged-only.
"""
from flask import current_app
from app.modules.chat.services.media_operational_policy import staged_enabled
from app.core.enums.notification_enums import NotificationType, NotificationPriority
from app.core.enums.chat_enums import ParticipantStatus, ConversationStatus
from app.core.exceptions import NotFoundError
from app.extensions import db


def enabled():
    return staged_enabled(current_app, 'CHAT_G_NOTIFICATIONS_STAGED_ENABLED')


def eligible(clinic, user):
    from app.modules.chat.services.chat_management_service import require_eligible_staff
    try:
        require_eligible_staff(clinic, user)
        return True
    except NotFoundError:
        return False


def notify(clinic, user, actor, title, reference, reference_id, urgent=False, unique=False):
    if not enabled() or user == actor or not eligible(clinic, user):
        return
    from app.core.notifications.services.notification_service import create_notification_in_transaction
    if unique:
        from app.core.notifications.models.notification_models import Notification
        if db.session.scalar(db.select(Notification.id).where(
                Notification.clinic_id == clinic, Notification.user_id == user,
                Notification.reference_type == reference, Notification.reference_id == reference_id).limit(1)) is not None:
            return
    create_notification_in_transaction(clinic_id=clinic, user_id=user,
        title=title, message='Open Clinic System Pro to verify the current status.',
        notification_type=NotificationType.GENERAL,
        priority=NotificationPriority.HIGH if urgent else NotificationPriority.NORMAL,
        reference_type=reference, reference_id=reference_id, actor_user_id=actor)


def ordinary(conversation):
    from app.modules.chat.services.chat_management_service import ordinary as is_ordinary
    from app.modules.chat.models.admission_case_conversation_model import AdmissionCaseConversation
    return (is_ordinary(conversation) and conversation.status == ConversationStatus.ACTIVE
        and db.session.scalar(db.select(AdmissionCaseConversation.id).where(
            AdmissionCaseConversation.conversation_id == conversation.id).limit(1)) is None)


def ordinary_invited(conversation, member, actor):
    if not enabled() or not ordinary(conversation) or not eligible(conversation.clinic_id, actor):
        return
    if member.status == ParticipantStatus.PENDING:
        notify(conversation.clinic_id, member.user_id, actor, 'Clinic chat invitation', 'chat_invitation', member.id)


def ordinary_decided(conversation, member, actor):
    if not enabled() or not ordinary(conversation):
        return
    notify(conversation.clinic_id, conversation.created_by_id, actor,
        'Clinic chat invitation updated', 'chat_invitation_update', conversation.id)


def live_invited(session, user, actor):
    if not enabled():
        return
    from app.modules.ambulance.services import ambulance_call_service as ambulance
    emergency = ambulance.room_for_conversation(session.conversation_id) is not None
    notify(session.clinic_id, user, actor,
        'Incoming ambulance call' if emergency else
        ('Incoming clinic call' if session.kind == 'call' else 'Clinic meeting invitation'),
        'chat_live_session', session.id, urgent=session.kind == 'call', unique=emergency)


def live_changed(session, members, actor, action):
    if not enabled():
        return
    if action in ('accept','decline','leave'):
        notify(session.clinic_id, session.creator_id, actor, 'Clinic session updated', 'chat_live_session', session.id)
    elif action in ('reschedule','start','cancel','end'):
        for member in members:
            if member.status in ('invited','accepted','cancelled'):
                notify(session.clinic_id, member.user_id, actor, 'Clinic session updated', 'chat_live_session', session.id)


def reconciled(session, members, previous_status, previous_members):
    if not enabled() or session.kind != 'call':
        return
    for member in members:
        if member.status == 'missed' and previous_members.get(member.user_id) == 'invited':
            notify(session.clinic_id, member.user_id, None, 'Missed clinic call', 'chat_missed_call', session.id, unique=True)
    if session.status == 'missed' and previous_status != 'missed':
        notify(session.clinic_id, session.creator_id, None, 'Clinic call unanswered', 'chat_missed_call', session.id, unique=True)


def message_created(clinic, message_id):
    if not enabled():
        return
    from app.modules.chat.models.message_model import Message
    from app.modules.chat.models.conversation_model import Conversation
    from app.modules.chat.models.conversation_participant_model import ConversationParticipant
    from app.modules.chat.services.chat_security_service import ChatSecurityService
    # Serialize notification deduplication for the same canonical message.
    msg = db.session.scalar(db.select(Message).where(Message.id == message_id,
        Message.clinic_id == clinic).with_for_update(of=Message))
    if msg is None:
        return
    conv = db.session.get(Conversation, msg.conversation_id)
    if conv is None or conv.clinic_id != clinic or not ordinary(conv):
        return
    members = db.session.scalars(db.select(ConversationParticipant).where(
        ConversationParticipant.clinic_id == clinic,
        ConversationParticipant.conversation_id == conv.id,
        ConversationParticipant.user_id != msg.sender_id,
        ConversationParticipant.status == ParticipantStatus.ACCEPTED)).all()
    for member in members:
        try:
            ChatSecurityService.ensure_user_is_participant(member.user_id, conv)
        except NotFoundError:
            continue
        notify(clinic, member.user_id, msg.sender_id, 'New clinic message', 'chat_message', msg.id, unique=True)
