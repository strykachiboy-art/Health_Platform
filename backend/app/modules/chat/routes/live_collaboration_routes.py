"""C2B1 routes on existing chat blueprint. No production activation."""
from typing import Literal
from flask import jsonify, request
from pydantic import BaseModel, ConfigDict, Field, StrictInt, ValidationError as SchemaError
from app.core.exceptions import DomainError, ValidationError
from app.core.utils.decorators import login_required
from app.modules.chat.services import live_collaboration_service as svc


class ParticipantAction(BaseModel):
    model_config = ConfigDict(extra='forbid', strict=True)
    target_user_id: StrictInt = Field(gt=0)
    action: Literal['invite', 'revoke']
    expected_version: StrictInt = Field(ge=1)


def register_live_collaboration_routes(blueprint, current_user_id, current_clinic_id):
    def fail(exc):
        if isinstance(exc, SchemaError):
            return jsonify({'success': False, 'error': 'Invalid collaboration input'}), 422
        return jsonify({'success': False, 'error': str(exc)}), exc.status_code

    @blueprint.get('/live-sessions/discovery')
    @login_required
    def discover_chat_live_sessions():
        try:
            if set(request.args) - {'limit', 'before_id'} or any(len(request.args.getlist(k)) != 1 for k in request.args):
                raise ValidationError('Invalid pagination')
            try:
                limit = int(request.args.get('limit', '20'))
                before = int(request.args['before_id']) if 'before_id' in request.args else None
            except ValueError:
                raise ValidationError('Invalid pagination') from None
            result = svc.discover(current_clinic_id(), current_user_id(), limit=limit, before_id=before)
            return jsonify({'success': True, 'data': result}), 200
        except DomainError as exc:
            return fail(exc)

    @blueprint.get('/live-sessions/<int:session_id>/participants')
    @login_required
    def read_live_session_participants(session_id):
        try:
            if request.args:
                raise ValidationError('Invalid query')
            return jsonify({'success': True, 'data': svc.roster(current_clinic_id(), current_user_id(), session_id)}), 200
        except DomainError as exc:
            return fail(exc)

    @blueprint.post('/live-sessions/<int:session_id>/participants/actions')
    @login_required
    def manage_live_session_participants(session_id):
        try:
            body = ParticipantAction.model_validate(request.get_json(silent=True))
            result = svc.manage(current_clinic_id(), current_user_id(), session_id, **body.model_dump())
            return jsonify({'success': result['applied'], 'data': result['session']}), 200 if result['applied'] else 409
        except (DomainError, SchemaError) as exc:
            return fail(exc)
