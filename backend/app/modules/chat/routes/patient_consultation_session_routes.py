"""Register patient-only communications contract on the existing chat blueprint."""
from typing import Literal
from flask import jsonify, request
from pydantic import BaseModel, ConfigDict, Field, StrictInt, ValidationError as SchemaError
from app.core.exceptions import DomainError, ValidationError
from app.core.utils.decorators import login_required
from app.modules.chat.services import patient_consultation_session_service as svc


class Create(BaseModel):
    model_config=ConfigDict(extra='forbid',strict=True)
    media_kind: Literal['audio','video']
    clinician_user_ids: list[StrictInt]=Field(max_length=6)


class Action(BaseModel):
    model_config=ConfigDict(extra='forbid',strict=True)
    action: Literal['consent','decline','withdraw','accept_invitation','decline_invitation','start','cancel','end']
    expected_version: StrictInt=Field(gt=0)
    consent_version: StrictInt | None=None


def register_patient_communication_routes(bp,user,clinic):
    def reply(data,status=200,success=True):
        response=jsonify({'success':success,'data':data})
        response.headers['Cache-Control']='private, no-store, max-age=0'
        return response,status
    def fail(exc):
        status=422 if isinstance(exc,SchemaError) else exc.status_code
        response=jsonify({'success':False,'error':'Invalid patient communication input' if isinstance(exc,SchemaError) else str(exc)})
        response.headers['Cache-Control']='private, no-store, max-age=0'
        return response,status
    def no_query():
        if request.args:raise ValidationError('Unsupported query parameters')

    @bp.post('/patient-communications/appointments/<int:appointment_id>')
    @login_required
    def create_patient_communication(appointment_id):
        try:
            no_query();p=Create.model_validate(request.get_json(silent=True))
            return reply(svc.create(clinic(),user(),appointment_id,**p.model_dump()))
        except (DomainError,SchemaError) as exc:return fail(exc)

    @bp.get('/patient-communications')
    @login_required
    def discover_patient_communications():
        try:
            if set(request.args)-{'limit','before_id'} or any(len(request.args.getlist(k))!=1 for k in request.args):raise ValidationError('Invalid pagination')
            params={}
            for k,v in request.args.items():
                if not v.isascii() or not v.isdecimal() or len(v)>10:raise ValidationError('Invalid pagination')
                params[k]=int(v)
            return reply(svc.discover(clinic(),user(),**params))
        except DomainError as exc:return fail(exc)

    @bp.get('/patient-communications/<int:session_id>')
    @login_required
    def read_patient_communication(session_id):
        try:
            no_query();return reply(svc.read(clinic(),user(),session_id))
        except DomainError as exc:return fail(exc)

    @bp.post('/patient-communications/<int:session_id>/actions')
    @login_required
    def change_patient_communication(session_id):
        try:
            no_query();p=Action.model_validate(request.get_json(silent=True))
            result=svc.action(clinic(),user(),session_id,**p.model_dump())
            return reply(result['session'],200 if result['applied'] else 409,result['applied'])
        except (DomainError,SchemaError) as exc:return fail(exc)
