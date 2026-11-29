"""Authenticated staged signaling on the existing chat blueprint."""
from flask import jsonify,request
from flask_jwt_extended import get_jwt
from pydantic import BaseModel,ConfigDict,Field,StrictBool,StrictInt,ValidationError as SchemaError
from app.core.exceptions import DomainError,ValidationError
from app.core.utils.decorators import login_required
from app.modules.chat.services.media_runtime_service import runtime
from app.modules.chat.services.capture_security import denied


class Empty(BaseModel):
    model_config=ConfigDict(extra='forbid',strict=True)


class Offer(Empty):
    video_user_ids:list[StrictInt]|None=Field(default=None,max_length=4)


class Connection(Empty):
    connection_id:str=Field(pattern='^[0-9a-f]{32}$')


class Answer(Connection):
    sdp:str=Field(min_length=3,max_length=524288)


class AudioOnly(Connection):
    enabled:StrictBool


def register_media_gateway_routes(bp,user,clinic):
    def respond(op,kind,sid,schema):
        try:
            if request.args or (request.content_length is not None and request.content_length>1100000):raise ValidationError('Invalid media input')
            payload=schema.model_validate(request.get_json(silent=True))
            result=getattr(runtime(),op)(kind,clinic(),user(),sid,**dict(payload.model_dump(),claims=get_jwt())) if op=='offer' else getattr(runtime(),op)(kind,clinic(),user(),sid,ident=payload.connection_id,claims=get_jwt(),**payload.model_dump(exclude={'connection_id'}))
            response=jsonify({'success':True,'data':result});status=200
        except (DomainError,SchemaError) as e:
            denied('LIVE_MEDIA_REQUEST_DENIED',clinic(),user())
            response=jsonify({'success':False,'error':'Invalid media input' if isinstance(e,SchemaError) else str(e)});status=422 if isinstance(e,SchemaError) else e.status_code
        response.headers['Cache-Control']='private, no-store, max-age=0';return response,status

    @bp.post('/media/<kind>/<int:sid>/offer')
    @login_required
    def media_offer(sid,kind):return respond('offer',kind,sid,Offer)

    @bp.post('/media/<kind>/<int:sid>/answer')
    @login_required
    def media_answer(sid,kind):return respond('answer',kind,sid,Answer)

    @bp.post('/media/<kind>/<int:sid>/status')
    @login_required
    def media_status(sid,kind):return respond('status',kind,sid,Connection)

    @bp.post('/media/<kind>/<int:sid>/audio-only')
    @login_required
    def media_audio_only(sid,kind):return respond('audio_only',kind,sid,AudioOnly)

    @bp.post('/media/<kind>/<int:sid>/leave')
    @login_required
    def media_leave(sid,kind):return respond('leave',kind,sid,Connection)
