"""CS01 staged HTTP entrypoints. No payment, patient, attachment or live provisioning."""
from flask import Blueprint, current_app, jsonify, request
from app.core.utils.decorators import transactional
from app.core.exceptions import ValidationError
from app.modules.saas_control import service as s

saas_control_bp=Blueprint('saas_control',__name__,url_prefix='/saas/control')

@saas_control_bp.before_request
def staged_only():
    if not current_app.testing or current_app.config.get('SAAS_S1B_CONTROL_STAGED_ENABLED') is not True:
        return jsonify({'success':False,'error':'Not found'}),404
    if request.headers.get('X-Emergency-Access-ID') is not None:s.deny()

def body():
    if request.content_length is not None and request.content_length>8192:raise ValidationError('Request too large')
    if not request.is_json:raise ValidationError('JSON required')
    data=request.get_json(silent=True)
    if not isinstance(data,dict):raise ValidationError('JSON object required')
    return data

def result(value,status=200):
    return jsonify({'success':True,'data':value}),status

def no_query():
    if request.args:raise ValidationError('Unexpected query fields')

@saas_control_bp.put('/organizations/<uuid:oid>/region')
@transactional
def verify_region(oid):
    no_query();return result(s.profile(oid,None,body()))

@saas_control_bp.put('/organizations/<uuid:oid>/sites/<int:cid>/region')
@transactional
def verify_site_region(oid,cid):
    no_query();return result(s.profile(oid,cid,body()))

@saas_control_bp.post('/organizations/<uuid:oid>/buyer-grants')
@transactional
def buyer_grant(oid):
    no_query();return result(s.issue_grant(oid,body(),'buyer'),201)

@saas_control_bp.post('/organizations/<uuid:oid>/provider-grants')
@transactional
def provider_grant(oid):
    no_query();return result(s.issue_grant(oid,body(),'provider'),201)

@saas_control_bp.post('/organizations/<uuid:oid>/buyer-grants/<uuid:ident>/revoke')
@transactional
def buyer_revoke(oid,ident):
    no_query();s.exact(body(),());return result(s.revoke_grant(oid,ident,'buyer'))

@saas_control_bp.post('/organizations/<uuid:oid>/provider-grants/<uuid:ident>/revoke')
@transactional
def provider_revoke(oid,ident):
    no_query();s.exact(body(),());return result(s.revoke_grant(oid,ident,'provider'))

@saas_control_bp.post('/organizations/<uuid:oid>/buyer-authority/check')
@transactional
def buyer_check(oid):
    no_query();return result(s.buyer_authority(oid,body()))

@saas_control_bp.post('/organizations/<uuid:oid>/tickets')
@transactional
def create_ticket(oid):
    no_query();return result(s.submit(oid,body()),201)

def limit():
    if set(request.args)-{'limit'} or len(request.args.getlist('limit'))>1:
        raise ValidationError('Unexpected query fields')
    try:return int(request.args.get('limit','50'))
    except ValueError:raise ValidationError('Invalid list limit')

@saas_control_bp.get('/organizations/<uuid:oid>/tickets')
@transactional
def list_tickets(oid):
    return result(s.tickets(oid,limit=limit()))

@saas_control_bp.get('/organizations/<uuid:oid>/tickets/<uuid:ident>')
@transactional
def ticket_detail(oid,ident):
    no_query();return result(s.tickets(oid,ident))

@saas_control_bp.get('/provider/organizations/<uuid:oid>/tickets')
@transactional
def provider_list(oid):
    return result(s.tickets(oid,provider_mode=True,limit=limit()))

@saas_control_bp.get('/provider/organizations/<uuid:oid>/tickets/<uuid:ident>')
@transactional
def provider_detail(oid,ident):
    no_query();return result(s.tickets(oid,ident,provider_mode=True))

@saas_control_bp.get('/provider/organizations/<uuid:oid>/region')
@transactional
def provider_region(oid):
    no_query();return result(s.region_read(oid))

# S2A: separate staged commercial review gate; no payment or clinical activation.
@saas_control_bp.post('/catalog/plans')
@transactional
def catalog_plan():
    from app.modules.saas_catalog import service
    no_query();return result(service.publish_plan(body()),201)

@saas_control_bp.post('/catalog/price-books')
@transactional
def catalog_price_book():
    from app.modules.saas_catalog import service
    no_query();return result(service.publish_book(body()),201)

@saas_control_bp.post('/organizations/<uuid:oid>/entitlement-revisions')
@transactional
def entitlement_revision(oid):
    from app.modules.saas_catalog import service
    no_query();return result(service.revise(oid,body()),201)

@saas_control_bp.get('/organizations/<uuid:oid>/entitlement-review')
@transactional
def entitlement_review(oid):
    from app.modules.saas_catalog import service
    no_query();return result(service.review(oid))

# S2B: staged commerce only. Patient invoices/payment webhooks remain separate.
from app.modules.saas_commitments import service as commerce
from app.extensions import limiter

@saas_control_bp.post('/organizations/<uuid:oid>/commercial/requests')
@transactional
def commercial_request(oid):
    no_query();return result(commerce.request_quote(oid,body()),201)

@saas_control_bp.post('/organizations/<uuid:oid>/commercial/requests/<uuid:ident>/quote')
@transactional
def commercial_quote(oid,ident):
    no_query();return result(commerce.new_quote(oid,ident,body()),201)

@saas_control_bp.get('/organizations/<uuid:oid>/commercial')
@transactional
def commercial_overview(oid):
    no_query();return result(commerce.overview(oid))

@saas_control_bp.get('/organizations/<uuid:oid>/commercial/quotes/<uuid:ident>')
@transactional
def commercial_detail(oid,ident):
    no_query();return result(commerce.inspect_quote(oid,ident))

@saas_control_bp.post('/organizations/<uuid:oid>/commercial/quotes/<uuid:ident>/customer-approval')
@limiter.limit("10 per minute")
@transactional
def commercial_customer_approve(oid,ident):
    no_query();return result(commerce.approve_customer(oid,ident,body()))

@saas_control_bp.post('/organizations/<uuid:oid>/commercial/quotes/<uuid:ident>/provider-approval')
@limiter.limit("10 per minute")
@transactional
def commercial_provider_approve(oid,ident):
    no_query();return result(commerce.approve_provider(oid,ident,body()))

@saas_control_bp.post('/organizations/<uuid:oid>/commercial/quotes/<uuid:ident>/checkout')
@limiter.limit("10 per minute")
@transactional
def commercial_checkout(oid,ident):
    no_query();return result(commerce.checkout(oid,ident,body()))

@saas_control_bp.post('/organizations/<uuid:oid>/commercial/quotes/<uuid:ident>/cancel')
@limiter.limit("10 per minute")
@transactional
def commercial_cancel(oid,ident):
    no_query();return result(commerce.cancel(oid,ident,body()))

@saas_control_bp.post('/organizations/<uuid:oid>/commercial/quotes/<uuid:ident>/fulfill')
@limiter.limit("10 per minute")
@transactional
def commercial_fulfill(oid,ident):
    no_query();return result(commerce.fulfill(oid,ident,body()))

@saas_control_bp.post('/commercial/synthetic-payment-events')
@limiter.limit("120 per minute")
@transactional
def commercial_payment_event():
    no_query()
    if request.content_length is None or request.content_length>8192:raise ValidationError('Invalid event size')
    if not request.is_json:raise ValidationError('JSON required')
    return result(commerce.payment_event(request.get_data(cache=False),request.headers.get('X-Paystack-Signature')))

@saas_control_bp.post('/organizations/<uuid:oid>/commercial/quotes/<uuid:ident>/reject')
@limiter.limit("10 per minute")
@transactional
def commercial_reject(oid,ident):
    no_query();return result(commerce.reject(oid,ident,body()))

@saas_control_bp.post('/organizations/<uuid:oid>/commercial/expire')
@transactional
def commercial_expire(oid):
    no_query();s.exact(body(),());return result(commerce.expire_due(oid))
