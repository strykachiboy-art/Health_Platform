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

# S2C control plane: no HTTP metering, synthetic provider or storage writes.
from app.modules.saas_usage import service as usage

@saas_control_bp.post('/organizations/<uuid:oid>/usage/periods')
@limiter.limit("10 per minute")
@transactional
def usage_open(oid):
    no_query();return result(usage.open_period(oid,body()),201)

@saas_control_bp.get('/organizations/<uuid:oid>/usage/periods')
@transactional
def usage_list(oid):
    no_query();return result(usage.list_periods(oid))

@saas_control_bp.get('/organizations/<uuid:oid>/usage/periods/<uuid:pid>')
@transactional
def usage_detail(oid,pid):
    no_query();return result(usage.inspect(oid,pid))

@saas_control_bp.post('/organizations/<uuid:oid>/usage/periods/<uuid:pid>/transition')
@limiter.limit("10 per minute")
@transactional
def usage_transition(oid,pid):
    no_query();return result(usage.transition(oid,pid,body()))

@saas_control_bp.post('/organizations/<uuid:oid>/usage/periods/<uuid:pid>/purchases/<uuid:qid>')
@limiter.limit("10 per minute")
@transactional
def usage_purchase(oid,pid,qid):
    no_query();return result(usage.apply_purchase(oid,pid,qid,body()))

@saas_control_bp.put('/organizations/<uuid:oid>/usage/periods/<uuid:pid>/sites/<int:cid>/allocation')
@limiter.limit("10 per minute")
@transactional
def usage_allocate(oid,pid,cid):
    no_query();return result(usage.allocate(oid,pid,cid,body()))

@saas_control_bp.get('/organizations/<uuid:oid>/usage/periods/<uuid:pid>/history')
@transactional
def usage_history(oid,pid):
    if set(request.args)-{'offset'} or len(request.args.getlist('offset'))>1:
        raise ValidationError('Invalid history query')
    raw=request.args.get('offset','0')
    if not raw.isascii() or not raw.isdecimal() or len(raw)>6:
        raise ValidationError('Invalid history offset')
    return result(usage.export_history(oid,pid,int(raw)))


# S3A private support operations; legacy S1 ticket receipt remains immutable.
def support_page():
    if set(request.args)-{'limit','offset'} or any(len(request.args.getlist(k))!=1 for k in request.args):
        raise ValidationError('Unexpected query fields')
    try:return int(request.args.get('limit','50')),int(request.args.get('offset','0'))
    except ValueError:raise ValidationError('Invalid page')

@saas_control_bp.get('/organizations/<uuid:oid>/support/cases')
@transactional
def support_customer_queue(oid):
    from app.modules.saas_support import service as support
    return result(support.queue(oid,'customer',*support_page()))

@saas_control_bp.get('/provider/organizations/<uuid:oid>/support/cases')
@transactional
def support_provider_queue(oid):
    from app.modules.saas_support import service as support
    return result(support.queue(oid,'provider',*support_page()))

@saas_control_bp.get('/organizations/<uuid:oid>/support/cases/<uuid:tid>')
@transactional
def support_customer_case(oid,tid):
    from app.modules.saas_support import service as support
    return result(support.detail(oid,tid,'customer',*support_page()))

@saas_control_bp.get('/provider/organizations/<uuid:oid>/support/cases/<uuid:tid>')
@transactional
def support_provider_case(oid,tid):
    from app.modules.saas_support import service as support
    return result(support.detail(oid,tid,'provider',*support_page()))

@saas_control_bp.post('/organizations/<uuid:oid>/support/cases/<uuid:tid>/assignment')
@transactional
def support_assign(oid,tid):
    from app.modules.saas_support import service as support
    no_query();return result(support.assign(oid,tid,body()),201)

@saas_control_bp.post('/organizations/<uuid:oid>/support/cases/<uuid:tid>/messages')
@transactional
def support_customer_message(oid,tid):
    from app.modules.saas_support import service as support
    no_query();return result(support.message(oid,tid,body(),'customer'),201)

@saas_control_bp.post('/provider/organizations/<uuid:oid>/support/cases/<uuid:tid>/messages')
@transactional
def support_provider_message(oid,tid):
    from app.modules.saas_support import service as support
    no_query();return result(support.message(oid,tid,body(),'provider'),201)

@saas_control_bp.post('/organizations/<uuid:oid>/support/cases/<uuid:tid>/transition')
@transactional
def support_customer_transition(oid,tid):
    from app.modules.saas_support import service as support
    no_query();return result(support.transition(oid,tid,body(),'customer'),201)

@saas_control_bp.post('/provider/organizations/<uuid:oid>/support/cases/<uuid:tid>/transition')
@transactional
def support_provider_transition(oid,tid):
    from app.modules.saas_support import service as support
    no_query();return result(support.transition(oid,tid,body(),'provider'),201)


# S3B: dedicated ticket-scoped support data; no public media routes.
def support_access_response(oid,tid,aid,side):
    from app.modules.saas_support import media
    no_query();s.exact(body(),());res,status=result(media.authorize(oid,tid,aid,side));res.headers['Cache-Control']='private, no-store';return res,status

@saas_control_bp.post('/organizations/<uuid:oid>/support/cases/<uuid:tid>/attachments')
@transactional
def support_customer_upload(oid,tid):
    from app.modules.saas_support import media
    no_query();return result(media.upload(oid,tid,'customer'),201)

@saas_control_bp.post('/provider/organizations/<uuid:oid>/support/cases/<uuid:tid>/attachments')
@transactional
def support_provider_upload(oid,tid):
    from app.modules.saas_support import media
    no_query();return result(media.upload(oid,tid,'provider'),201)

@saas_control_bp.get('/organizations/<uuid:oid>/support/cases/<uuid:tid>/attachments')
@transactional
def support_customer_files(oid,tid):
    from app.modules.saas_support import media
    no_query();return result(media.list_files(oid,tid,'customer'))

@saas_control_bp.get('/provider/organizations/<uuid:oid>/support/cases/<uuid:tid>/attachments')
@transactional
def support_provider_files(oid,tid):
    from app.modules.saas_support import media
    no_query();return result(media.list_files(oid,tid,'provider'))

@saas_control_bp.post('/organizations/<uuid:oid>/support/cases/<uuid:tid>/attachments/<uuid:aid>/access')
@transactional
def support_customer_access(oid,tid,aid):return support_access_response(oid,tid,aid,'customer')

@saas_control_bp.post('/provider/organizations/<uuid:oid>/support/cases/<uuid:tid>/attachments/<uuid:aid>/access')
@transactional
def support_provider_access(oid,tid,aid):return support_access_response(oid,tid,aid,'provider')

@saas_control_bp.post('/organizations/<uuid:oid>/support/cases/<uuid:tid>/attachments/<uuid:aid>/read')
@transactional
def support_customer_read(oid,tid,aid):
    from app.modules.saas_support import media
    no_query();return media.read(oid,tid,aid,'customer',body)

@saas_control_bp.post('/provider/organizations/<uuid:oid>/support/cases/<uuid:tid>/attachments/<uuid:aid>/read')
@transactional
def support_provider_read(oid,tid,aid):
    from app.modules.saas_support import media
    no_query();return media.read(oid,tid,aid,'provider',body)

@saas_control_bp.post('/organizations/<uuid:oid>/support/cases/<uuid:tid>/attachments/<uuid:aid>/withdraw')
@transactional
def support_customer_withdraw(oid,tid,aid):
    from app.modules.saas_support import media
    no_query();s.exact(body(),());return result(media.withdraw(oid,tid,aid,'customer'))

@saas_control_bp.post('/provider/organizations/<uuid:oid>/support/cases/<uuid:tid>/attachments/<uuid:aid>/withdraw')
@transactional
def support_provider_withdraw(oid,tid,aid):
    from app.modules.saas_support import media
    no_query();s.exact(body(),());return result(media.withdraw(oid,tid,aid,'provider'))

@saas_control_bp.get('/organizations/<uuid:oid>/support/notices')
@transactional
def support_customer_inbox(oid):
    from app.modules.saas_support import notices
    return result(notices.inbox(oid,'customer',*support_page()))

@saas_control_bp.get('/provider/organizations/<uuid:oid>/support/notices')
@transactional
def support_provider_inbox(oid):
    from app.modules.saas_support import notices
    return result(notices.inbox(oid,'provider',*support_page()))

@saas_control_bp.post('/organizations/<uuid:oid>/support/cases/<uuid:tid>/notices/<uuid:ident>/read')
@transactional
def support_customer_notice_read(oid,tid,ident):
    from app.modules.saas_support import notices
    no_query();s.exact(body(),());return result(notices.mark(oid,'customer',tid,ident))

@saas_control_bp.post('/provider/organizations/<uuid:oid>/support/cases/<uuid:tid>/notices/<uuid:ident>/read')
@transactional
def support_provider_notice_read(oid,tid,ident):
    from app.modules.saas_support import notices
    no_query();s.exact(body(),());return result(notices.mark(oid,'provider',tid,ident))


# S3C: private moderation, anonymous product roadmap, organization ballots and relationship metrics.
@saas_control_bp.post('/provider/organizations/<uuid:oid>/support/cases/<uuid:tid>/product-proposal')
@transactional
def success_propose(oid,tid):
    from app.modules.saas_success import service
    no_query();return result(service.propose(oid,tid,body()),201)

@saas_control_bp.get('/product/moderation')
@transactional
def success_moderation_queue():
    from app.modules.saas_success import service
    return result(service.queue(*support_page()))

@saas_control_bp.post('/product/moderation/<uuid:ident>/decision')
@transactional
def success_moderate(ident):
    from app.modules.saas_success import service
    no_query();return result(service.moderate(ident,body()),201)

@saas_control_bp.post('/product/ideas/<uuid:ident>/revision')
@transactional
def success_roadmap_update(ident):
    from app.modules.saas_success import service
    no_query();return result(service.roadmap_update(ident,body()),201)

@saas_control_bp.get('/organizations/<uuid:oid>/product/ideas')
@transactional
def success_customer_board(oid):
    from app.modules.saas_success import service
    return result(service.board(oid,*support_page()))

@saas_control_bp.put('/organizations/<uuid:oid>/product/ideas/<uuid:ident>/vote')
@transactional
def success_vote(oid,ident):
    from app.modules.saas_success import service
    no_query();return result(service.vote(oid,ident,body()))

@saas_control_bp.post('/product/surveys')
@transactional
def success_survey_create():
    from app.modules.saas_success import service
    no_query();return result(service.survey_create(body()),201)

@saas_control_bp.get('/product/surveys/<uuid:ident>/results')
@transactional
def success_survey_results(ident):
    from app.modules.saas_success import service
    no_query();return result(service.survey_results(ident))

@saas_control_bp.get('/organizations/<uuid:oid>/product/surveys')
@transactional
def success_survey_list(oid):
    from app.modules.saas_success import service
    return result(service.survey_list(oid,*support_page()))

@saas_control_bp.post('/organizations/<uuid:oid>/product/surveys/<uuid:ident>/response')
@transactional
def success_survey_response(oid,ident):
    from app.modules.saas_success import service
    no_query();return result(service.survey_respond(oid,ident,body()),201)

@saas_control_bp.post('/organizations/<uuid:oid>/support/sla-review')
@transactional
def success_sla_review(oid):
    from app.modules.saas_success import service
    no_query();return result(service.sla_review(oid,body()),201)

def success_days():
    if set(request.args)-{'days'} or len(request.args.getlist('days'))>1:raise ValidationError('Unexpected query fields')
    try:return int(request.args.get('days','30'))
    except ValueError:raise ValidationError('Invalid report window')

@saas_control_bp.get('/organizations/<uuid:oid>/support/relationship')
@transactional
def success_customer_relationship(oid):
    from app.modules.saas_success import service
    return result(service.relationship(oid,'customer',success_days()))

@saas_control_bp.get('/provider/organizations/<uuid:oid>/support/relationship')
@transactional
def success_provider_relationship(oid):
    from app.modules.saas_success import service
    return result(service.relationship(oid,'provider',success_days()))

# S3D: separated management readers and versioned optional-resource budgets.
from app.modules.saas_management import service as management

@saas_control_bp.get('/organizations/<uuid:oid>/management')
@transactional
def management_customer_console(oid):
    no_query();return result(management.customer_console(oid))

@saas_control_bp.get('/provider/organizations/<uuid:oid>/management')
@transactional
def management_provider_console(oid):
    no_query();return result(management.provider_console(oid))

@saas_control_bp.get('/platform/organizations/<uuid:oid>/management')
@transactional
def management_owner_console(oid):
    no_query();return result(management.owner_console(oid))

@saas_control_bp.get('/platform/organizations')
@transactional
def management_owner_directory():
    if set(request.args)-{'cursor','limit'} or any(len(request.args.getlist(k))!=1 for k in request.args):raise ValidationError('Unexpected query fields')
    cursor=s.uuid(request.args['cursor']) if 'cursor' in request.args else None
    try:n=int(request.args.get('limit','25'))
    except ValueError:raise ValidationError('Invalid page limit')
    return result(management.owner_directory(cursor,n))

@saas_control_bp.put('/organizations/<uuid:oid>/usage/periods/<uuid:pid>/budget')
@limiter.limit('10 per minute')
@transactional
def management_budget(oid,pid):
    no_query();return result(management.revise_budget(oid,pid,body()))

@saas_control_bp.get('/organizations/<uuid:oid>/usage/periods/<uuid:pid>/budget')
@transactional
def management_budget_history(oid,pid):
    if set(request.args)-{'resource','before_revision'} or any(len(request.args.getlist(k))!=1 for k in request.args):
        raise ValidationError('Unexpected query fields')
    before=None
    if 'before_revision' in request.args:
        try:before=int(request.args['before_revision'])
        except ValueError:raise ValidationError('Invalid budget revision')
        s.integer(before,2**31-1)
    return result(management.budget_history(oid,pid,request.args.get('resource'),before))

# S3E: no automatic payment, no new clinical authority.
from app.modules.saas_governance import service as governance

@saas_control_bp.get('/organizations/<uuid:oid>/usage/periods/<uuid:pid>/spend-cap')
@transactional
def governance_spend_view(oid,pid):
    if set(request.args)!={'currency'} or len(request.args.getlist('currency'))!=1:raise ValidationError('Select one native currency')
    return result(governance.view(oid,pid,request.args['currency']))

@saas_control_bp.put('/organizations/<uuid:oid>/usage/periods/<uuid:pid>/spend-cap')
@limiter.limit('10 per minute')
@transactional
def governance_spend_revise(oid,pid):
    no_query();return result(governance.revise(oid,pid,body()))

@saas_control_bp.get('/organizations/<uuid:oid>/governance/members')
@transactional
def governance_roster(oid):
    if set(request.args)-{'after','limit'} or any(len(request.args.getlist(k))!=1 for k in request.args):raise ValidationError('Unexpected query fields')
    try:after,n=int(request.args.get('after','0')),int(request.args.get('limit','25'))
    except ValueError:raise ValidationError('Invalid page')
    return result(governance.roster(oid,after,n))

@saas_control_bp.put('/organizations/<uuid:oid>/governance/members/<int:uid>/commercial-role')
@limiter.limit('10 per minute')
@transactional
def governance_member_change(oid,uid):
    no_query();return result(governance.member_change(oid,uid,body()))

@saas_control_bp.get('/organizations/<uuid:oid>/governance/delegates')
@transactional
def governance_delegates(oid):
    no_query();return result(governance.delegates(oid))

@saas_control_bp.post('/organizations/<uuid:oid>/governance/delegates/<uuid:ident>/revoke')
@limiter.limit('10 per minute')
@transactional
def governance_delegate_revoke(oid,ident):
    no_query();return result(governance.revoke_delegate(oid,ident,body()))

@saas_control_bp.get('/organizations/<uuid:oid>/usage/periods/<uuid:pid>/spend-cap/history')
@transactional
def governance_spend_history(oid,pid):
    if set(request.args)-{'currency','before_revision'} or any(len(request.args.getlist(k))!=1 for k in request.args):raise ValidationError('Unexpected query fields')
    before=None
    if 'before_revision' in request.args:
        try:before=int(request.args['before_revision'])
        except ValueError:raise ValidationError('Invalid cursor')
    return result(governance.history(oid,pid,request.args.get('currency'),before))

# S3F: commercial-only export / retention / reversible commercial freeze.
from app.modules.saas_lifecycle import service as lifecycle

@saas_control_bp.get('/organizations/<uuid:oid>/lifecycle/retention')
@transactional
def lifecycle_retention_view(oid):
    no_query();return result(lifecycle.retention_view(oid))

@saas_control_bp.put('/organizations/<uuid:oid>/lifecycle/retention')
@limiter.limit('10 per minute')
@transactional
def lifecycle_retention_revise(oid):
    no_query();return result(lifecycle.retention_revise(oid,body()))

@saas_control_bp.post('/organizations/<uuid:oid>/lifecycle/exports')
@limiter.limit('10 per minute')
@transactional
def lifecycle_export_request(oid):
    no_query();r=result(lifecycle.request_export(oid,body()),201)
    r[0].headers['Cache-Control']='private, no-store';return r

@saas_control_bp.get('/organizations/<uuid:oid>/lifecycle/exports')
@transactional
def lifecycle_export_list(oid):
    no_query();r=result(lifecycle.list_exports(oid))
    r[0].headers['Cache-Control']='private, no-store';return r

@saas_control_bp.post('/organizations/<uuid:oid>/lifecycle/exports/<uuid:ident>/approve')
@limiter.limit('10 per minute')
@transactional
def lifecycle_export_approve(oid,ident):
    no_query();return result(lifecycle.approve_export(oid,ident,body()))

@saas_control_bp.post('/organizations/<uuid:oid>/lifecycle/exports/<uuid:ident>/download')
@limiter.limit('10 per minute')
@transactional
def lifecycle_export_download(oid,ident):
    no_query();return lifecycle.download(oid,ident,body())

@saas_control_bp.post('/organizations/<uuid:oid>/lifecycle/exports/<uuid:ident>/withdraw')
@limiter.limit('10 per minute')
@transactional
def lifecycle_export_withdraw(oid,ident):
    no_query();return result(lifecycle.withdraw_export(oid,ident,body()))

@saas_control_bp.get('/organizations/<uuid:oid>/lifecycle/offboarding')
@transactional
def lifecycle_offboarding_view(oid):
    no_query();return result(lifecycle.view_offboard(oid))

@saas_control_bp.post('/organizations/<uuid:oid>/lifecycle/offboarding')
@limiter.limit('10 per minute')
@transactional
def lifecycle_offboarding_transition(oid):
    no_query();return result(lifecycle.offboard(oid,body()))


@saas_control_bp.get('/console/entry')
@transactional
def console_entry():
    from app.modules.saas_console.service import entry
    no_query()
    return result(entry())


@saas_control_bp.after_request
def private_control_responses(response):
    response.headers['Cache-Control'] = 'private, no-store'
    response.headers['Pragma'] = 'no-cache'
    return response
