"""Staged case-meeting routes; no second blueprint or clinical write API."""
from typing import Literal
from flask import jsonify, request
from pydantic import BaseModel, ConfigDict, Field, StrictInt, ValidationError as SchemaError
from app.core.exceptions import DomainError, ValidationError
from app.core.utils.decorators import login_required
from app.modules.chat.services import case_meeting_service as svc

class Invite(BaseModel):
    model_config=ConfigDict(extra='forbid',strict=True)
    target_user_id: StrictInt=Field(gt=0)
    expires_at: StrictInt=Field(gt=0)
    reason: str=Field(min_length=1,max_length=500)
    expected_version: StrictInt=Field(gt=0)

class Entry(BaseModel):
    model_config=ConfigDict(extra='forbid',strict=True)
    kind: Literal['patient','lab_order','imaging_order','prescription','radiology_exam','decision','followup']
    resource_id: StrictInt | None=Field(default=None,gt=0)
    body: str | None=Field(default=None,max_length=1000)
    expected_version: StrictInt=Field(gt=0)


def register_case_meeting_routes(bp,user,clinic):
    def fail(exc):
        if isinstance(exc,SchemaError):return jsonify({'success':False,'error':'Invalid collaboration input'}),422
        return jsonify({'success':False,'error':str(exc)}),exc.status_code
    def ok(data):return jsonify({'success':True,'data':data}),200
    @bp.post('/live-sessions/<int:session_id>/specialists')
    @login_required
    def invite_case_meeting_specialist(session_id):
        try:
            if request.args:raise ValidationError('Invalid query')
            result=svc.invite(clinic(),user(),session_id,**Invite.model_validate(request.get_json(silent=True)).model_dump())
            return jsonify({'success':result['applied'],'data':result['session']}),200 if result['applied'] else 409
        except (DomainError,SchemaError) as exc:return fail(exc)
    @bp.post('/live-sessions/<int:session_id>/entries')
    @login_required
    def append_case_meeting_entry(session_id):
        try:
            if request.args:raise ValidationError('Invalid query')
            return ok(svc.add_entry(clinic(),user(),session_id,**Entry.model_validate(request.get_json(silent=True)).model_dump()))
        except (DomainError,SchemaError) as exc:return fail(exc)
    @bp.get('/live-sessions/<int:session_id>/entries')
    @login_required
    def list_case_meeting_entries(session_id):
        try:
            if request.args:raise ValidationError('Invalid query')
            return ok(svc.entries(clinic(),user(),session_id))
        except DomainError as exc:return fail(exc)
    @bp.get('/live-sessions/<int:session_id>/entries/<int:entry_id>')
    @login_required
    def resolve_case_meeting_entry(session_id,entry_id):
        try:
            if request.args:raise ValidationError('Invalid query')
            return ok(svc.read_entry(clinic(),user(),session_id,entry_id))
        except DomainError as exc:return fail(exc)
