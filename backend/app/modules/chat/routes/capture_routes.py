"""Narrow capture authority and reported OS security telemetry on the chat blueprint."""
from flask import jsonify, request
from flask_jwt_extended import get_jwt
from app.core.exceptions import DomainError, ValidationError
from app.core.utils.decorators import login_required
from app.extensions import db
from app.modules.chat.services import capture_security as security


def register_capture_routes(bp, user, clinic, error):
    @bp.post('/conversations/<int:conversation_id>/capture-authorizations')
    @login_required
    def authorize_still_capture(conversation_id):
        uid,cid=user(),clinic()
        try:
            if request.query_string or request.content_length is None or request.content_length>32 or request.get_json(silent=True)!={}:
                raise ValidationError('Invalid capture request')
            result=security.issue(cid,uid,conversation_id,get_jwt())
            response=jsonify({'success':True,'data':result});response.headers['Cache-Control']='private, no-store, max-age=0'
            return response,201
        except DomainError as exc:
            security.denied('MEDIA_CAPTURE_DENIED',cid,uid)
            return error(exc)
        except Exception:
            db.session.rollback();raise

    @bp.post('/conversations/<int:conversation_id>/capture-security-events')
    @login_required
    def report_capture_security(conversation_id):
        uid,cid=user(),clinic()
        try:
            if request.query_string or request.content_length is None or request.content_length>128:
                raise ValidationError('Invalid security event')
            body=request.get_json(silent=True)
            if not isinstance(body,dict) or set(body)!={'event'} or not isinstance(body['event'],str) or body['event'] not in security.CLIENT_EVENTS:
                raise ValidationError('Invalid security event')
            security._signer();security._binding(cid,uid,conversation_id,get_jwt());security.authorize(cid,uid,conversation_id)
            security.audit('CLIENT_REPORTED_'+body['event'],cid,uid,conversation_id=conversation_id)
            db.session.commit()
            response=jsonify({'success':True,'data':{'reported':True}});response.headers['Cache-Control']='private, no-store, max-age=0'
            return response,200
        except DomainError as exc:
            security.denied('MEDIA_SECURITY_EVENT_DENIED',cid,uid)
            return error(exc)
        except Exception:
            db.session.rollback();raise
