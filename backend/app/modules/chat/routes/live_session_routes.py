"""Staged endpoints on the existing chat blueprint; disabled outside testing."""
from flask import jsonify, request
from pydantic import BaseModel, ConfigDict, Field, StrictInt, ValidationError as SchemaError
from typing import Literal
from app.core.exceptions import DomainError, ValidationError
from app.core.utils.decorators import login_required
from app.modules.chat.services import live_session_service as svc


class CreateSession(BaseModel):
    model_config = ConfigDict(extra='forbid', strict=True)
    kind: Literal['call','meeting']
    media_kind: Literal['audio','video']
    invitee_ids: list[StrictInt] = Field(min_length=1,max_length=99)
    request_key: str = Field(min_length=16,max_length=64)
    scheduled_time: str | None = Field(default=None,max_length=40)
    agenda: str | None = Field(default=None,max_length=1000)


class ChangeSession(BaseModel):
    model_config = ConfigDict(extra='forbid', strict=True)
    action: Literal['accept','decline','leave','start','cancel','end','reschedule']
    expected_version: StrictInt = Field(ge=1)
    scheduled_time: str | None = Field(default=None,max_length=40)


def register_live_session_routes(blueprint,current_user_id,current_clinic_id):
    def fail(exc):
        if isinstance(exc, SchemaError):
            return jsonify({'success':False,'error':'Invalid collaboration input'}),422
        return jsonify({'success':False,'error':str(exc)}),exc.status_code

    @blueprint.get('/conversations/<int:conversation_id>/live-capabilities')
    @login_required
    def chat_live_capabilities(conversation_id):
        try:
            svc.staged()
            if request.args:
                raise ValidationError('Invalid capability query')
            svc.context(current_clinic_id(), conversation_id, current_user_id())
            response=jsonify({'success':True,'data':svc.gpolicy.capabilities()})
            response.headers['Cache-Control']='private, no-store, max-age=0'
            return response,200
        except DomainError as exc:
            return fail(exc)

    @blueprint.post('/conversations/<int:conversation_id>/live-sessions')
    @login_required
    def create_chat_live_session(conversation_id):
        try:
            svc.staged()
            body=CreateSession.model_validate(request.get_json(silent=True))
            result=svc.create_session(current_clinic_id(),conversation_id,current_user_id(),**body.model_dump())
            # Same status for idempotent readback; no promise of a newly created room.
            return jsonify({'success':True,'data':result}),200
        except (DomainError,SchemaError) as exc:
            return fail(exc)

    @blueprint.get('/conversations/<int:conversation_id>/live-sessions')
    @login_required
    def list_chat_live_sessions(conversation_id):
        try:
            svc.staged()
            if set(request.args)-{'limit','before_id'} or any(len(request.args.getlist(k))!=1 for k in request.args):
                raise ValidationError('Invalid pagination')
            try:
                limit=int(request.args.get('limit','50'))
                before=int(request.args['before_id']) if 'before_id' in request.args else None
            except (TypeError,ValueError):
                raise ValidationError('Invalid pagination') from None
            result=svc.list_sessions(current_clinic_id(),conversation_id,current_user_id(),limit=limit,before_id=before)
            return jsonify({'success':True,'data':result}),200
        except DomainError as exc:
            return fail(exc)

    @blueprint.get('/live-sessions/incoming')
    @login_required
    def incoming_chat_calls():
        try:
            if request.args:
                raise ValidationError('Invalid incoming call query')
            response=jsonify({'success':True,'data':svc.incoming_calls(current_clinic_id(),current_user_id())})
            response.headers['Cache-Control']='private, no-store, max-age=0'
            return response,200
        except DomainError as exc:
            return fail(exc)

    @blueprint.get('/live-sessions/<int:session_id>')
    @login_required
    def read_chat_live_session(session_id):
        try:
            svc.staged()
            return jsonify({'success':True,'data':svc.read_session(current_clinic_id(),current_user_id(),session_id)}),200
        except DomainError as exc:
            return fail(exc)

    @blueprint.post('/live-sessions/<int:session_id>/actions')
    @login_required
    def change_chat_live_session(session_id):
        try:
            svc.staged()
            body=ChangeSession.model_validate(request.get_json(silent=True))
            result=svc.change_session(current_clinic_id(),current_user_id(),session_id,**body.model_dump())
            return jsonify({'success':result['applied'],'data':result['session']}),200 if result['applied'] else 409
        except (DomainError,SchemaError) as exc:
            return fail(exc)
