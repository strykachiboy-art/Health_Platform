"""CHAT-C internal conversation eligibility check, not a room admission grant.

Called inside the future control-plane transaction after authenticated session
resolution. Never creates conversation memberships, clinical relationships,
media grants or rooms. The eventual media gateway must revalidate live access.
"""
from dataclasses import dataclass

from app.core.enums.chat_enums import ConversationStatus, ConversationType, ParticipantStatus
from app.core.exceptions import DomainError, NotFoundError
from app.extensions import db
from app.modules.chat.models.admission_case_conversation_model import AdmissionCaseConversation
from app.modules.chat.models.conversation_model import Conversation
from app.modules.chat.models.conversation_participant_model import ConversationParticipant
from app.modules.chat.services.chat_management_service import require_eligible_staff
from app.modules.chat.services.chat_policy_service import ChatPolicyService
from app.modules.chat.services.chat_security_service import ChatSecurityService
from app.modules.clinic.services.clinic_service import ensure_clinic_active


@dataclass(frozen=True)
class CollaborationContext:
    clinic_id: int
    conversation_id: int
    user_id: int
    participant_id: int | None
    admission_id: int | None
    patient_id: int | None


def require_collaboration_context(*, clinic_id: int, conversation_id: int,
                                  user_id: int) -> CollaborationContext:
    """Require live ordinary membership or canonical assigned case membership.

    Legacy patient/appointment/consultation links and other conversation types
    are denied until their own clinical admission policy is proven. This is a
    point-in-time check, not a cached capability or a media grant.
    """
    if any(type(value) is not int or value <= 0
           for value in (clinic_id, conversation_id, user_id)):
        raise NotFoundError('Collaboration unavailable')
    try:
        ensure_clinic_active(clinic_id)
        ChatPolicyService.ensure_chat_enabled(clinic_id)
        require_eligible_staff(clinic_id, user_id)
        conversation = db.session.execute(db.select(Conversation).where(
            Conversation.id == conversation_id, Conversation.clinic_id == clinic_id,
            Conversation.status == ConversationStatus.ACTIVE,
        ).execution_options(populate_existing=True)).scalar_one_or_none()
        if conversation is None:
            raise NotFoundError('Collaboration unavailable')
        from app.modules.ambulance.services import ambulance_call_service as ambulance
        room = ambulance.room_for_conversation(conversation_id)
        if room is not None:
            return ambulance.context_for_room(room, conversation, clinic_id, user_id)
        participant = db.session.execute(db.select(ConversationParticipant).where(
            ConversationParticipant.conversation_id == conversation_id,
            ConversationParticipant.clinic_id == clinic_id,
            ConversationParticipant.user_id == user_id,
            ConversationParticipant.status == ParticipantStatus.ACCEPTED,
        ).execution_options(populate_existing=True)).scalar_one_or_none()
        if participant is None:
            raise NotFoundError('Collaboration unavailable')
        # Query by globally unique conversation id first, not clinic: a malformed
        # cross-clinic case link must not silently fall back to an ordinary group.
        link = db.session.execute(db.select(AdmissionCaseConversation).where(
            AdmissionCaseConversation.conversation_id == conversation_id,
        ).execution_options(populate_existing=True)).scalar_one_or_none()
        if link is not None:
            if (link.clinic_id != clinic_id or link.patient_id != conversation.patient_id
                    or conversation.conversation_type != ConversationType.PATIENT
                    or conversation.appointment_id is not None
                    or conversation.consultation_id is not None):
                raise NotFoundError('Collaboration unavailable')
        elif (conversation.conversation_type not in (ConversationType.DIRECT, ConversationType.GROUP)
              or any(value is not None for value in (conversation.patient_id,
                      conversation.appointment_id, conversation.consultation_id))):
            raise NotFoundError('Collaboration unavailable')
        # Existing canonical access check re-evaluates active case assignment,
        # including stale accepted participants and discharged admissions.
        ChatSecurityService.ensure_user_is_participant(user_id, conversation)
        return CollaborationContext(clinic_id, conversation_id, user_id, participant.id,
                                    link.admission_id if link is not None else None,
                                    link.patient_id if link is not None else None)
    except DomainError as exc:
        # Same response for unavailable resources; infrastructure errors propagate.
        raise NotFoundError('Collaboration unavailable') from exc
