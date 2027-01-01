"""Synthetic, staged customer-success/product control plane. No clinical authority,
public internet publication, commitments, pricing mutation, AI, or live activation.
"""
import re
from datetime import timedelta
from uuid import uuid4
import sqlalchemy as sa
from sqlalchemy.exc import IntegrityError
from flask import current_app
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError,NotFoundError,ValidationError
from app.modules.clinic.models.organization_model import HospitalOrganization
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.saas_control import service as s
from app.modules.saas_support import service as support
from app.modules.saas_support import notices
from app.modules.saas_catalog import service as catalog
from app.modules.saas_commitments import service as commerce
from app.modules.saas_usage import service as usage

MIN_AGGREGATE=3
MAX_WINDOW_CASES=1000
THEMES={'onboarding':'How satisfied are you with onboarding?', 'support':'How satisfied are you with support?', 'training':'How satisfied are you with training?', 'usability':'How satisfied are you with usability?'}


def gate():
    support.gate()
    if any(current_app.config.get(k) is not True for k in ('SAAS_S3B_SUPPORT_MEDIA_STAGED_ENABLED','SAAS_S3C_SUCCESS_STAGED_ENABLED')):raise NotFoundError('Not found')


def t(name):return s.table('success_'+name)


def orgadmin(oid):
    gate();u,m,cid=s.tenant(oid)
    if cid is not None or u.role is not Role.ADMIN or m.role!='organization_admin':s.deny()
    return u


def global_owner():
    gate();return catalog.owner_global()


def review_actor():
    gate();u,c=s.actor()
    if u.role is not Role.SUPER_ADMIN or any(k in c for k in ('tenant_id','clinic_context_id','platform_clinic_id')):s.deny()
    return u


def random_id(x):
    ident=s.uuid(x)
    if ident.version!=4:raise ValidationError('Random operation UUID required')
    return ident


def public_text(x,n,oid=None):
    x=s.ticket_text(x,n)
    if re.search(r'(?i)(@|https?://|www\.|\b\d{6,}\b|\b(?:password|mrn|patient[_ -]?id|token|secret)\s*[:=])',x):raise ValidationError('Remove identifying or sensitive content')
    if oid is not None:
        org=db.session.get(HospitalOrganization,oid)
        names=[org.name] if org is not None else []
        names+=list(db.session.scalars(sa.select(Clinic.name).where(Clinic.organization_id==oid)))
        if any(len(n.strip())>=4 and n.strip().casefold() in x.casefold() for n in names if isinstance(n,str)):raise ValidationError('Remove organization and clinic identifiers')
    return x


def proposal_view(r):return s.serial({k:r[k] for k in ('id','title','summary','digest','created_at')})


def propose(oid,tid,data):
    gate();s.exact(data,('id','title','summary','confirm_anonymous'))
    visible,actor=support.ticket(oid,tid,'provider');support.provider_writer(oid,tid,actor,visible)
    if visible['category']!='feature' or visible['confidential']:s.deny()
    if data['confirm_anonymous'] is not True:raise ValidationError('Confirm anonymized product idea, no patient or organization identifiers')
    ident=random_id(data['id']);title=public_text(data['title'],100,oid);desc=public_text(data['summary'],800,oid)
    if title.casefold()==visible['subject'].strip().casefold() or desc.casefold()==visible['description'].strip().casefold():raise ValidationError('Write a curated product idea, not the original private ticket')
    fp=support.digest(dict(id=str(ident),title=title,summary=desc))
    tbl=t('proposals');existing=s.one(tbl,tbl.c.organization_id==oid,tbl.c.ticket_id==tid,lock=True)
    if existing is not None:
        if existing['id']==ident and existing['actor_id']==actor.id and existing['digest']==fp:return proposal_view(existing)
        raise ConflictError('Ticket already has a reviewed proposal')
    if s.one(tbl,tbl.c.id==ident):raise ConflictError('Operation identifier already used')
    vals=dict(id=ident,organization_id=oid,ticket_id=tid,actor_id=actor.id,title=title,summary=desc,digest=fp,created_at=s.utcnow())
    try:db.session.execute(tbl.insert().values(**vals))
    except IntegrityError:raise ConflictError('Proposal identifier or ticket already used') from None
    s.audit(oid,actor,'product_proposal_created',ident);return proposal_view(vals)


def page(limit,offset):
    s.integer(limit,100)
    if type(offset) is not int or not 0<=offset<=10000:raise ValidationError('Invalid page offset')
    return limit,offset


def queue(limit=50,offset=0):
    global_owner();page(limit,offset);p=t('proposals');d=t('decisions')
    rows=db.session.execute(sa.select(p).outerjoin(d,d.c.proposal_id==p.c.id).where(d.c.proposal_id.is_(None)).order_by(p.c.created_at,p.c.id).offset(offset).limit(limit+1)).mappings().all()
    return dict(items=[proposal_view(r) for r in rows[:limit]],next_offset=offset+limit if len(rows)>limit and offset+limit<=10000 else None)


def current_idea(ident,lock=True):
    i=t('ideas');row=s.one(i,i.c.id==ident,lock=lock)
    if row is None:raise NotFoundError('Product idea unavailable')
    r=t('idea_revisions');rev=db.session.execute(sa.select(r).where(r.c.idea_id==ident).order_by(r.c.revision.desc()).limit(1)).mappings().one()
    return row,rev


def decision_view(r):return s.serial({k:r[k] for k in ('proposal_id','idea_id','decision','created_at')})


def moderate(ident,data):
    review_actor();s.exact(data,('reviewed_digest','decision','confirm_anonymous','reason_ref','current_password'),('merge_idea_id',))
    p=t('proposals');row=s.one(p,p.c.id==ident)
    if row is None:raise NotFoundError('Product proposal unavailable')
    oid=row['organization_id'];owner=s.owner(oid);commerce.password(owner,data['current_password']);row=s.one(p,p.c.id==ident,lock=True)
    if data['reviewed_digest']!=row['digest'] or data['confirm_anonymous'] is not True:raise ValidationError('Review and confirm the exact anonymous draft')
    action=s.choice(data['decision'],{'publish','merge','reject'});reason=s.reference(data['reason_ref'])
    target=s.uuid(data['merge_idea_id']) if action=='merge' and 'merge_idea_id' in data else None
    if (action=='merge')!=(target is not None) or (action!='merge' and 'merge_idea_id' in data):raise ValidationError('Invalid moderation target')
    d=t('decisions');prior=s.one(d,d.c.proposal_id==ident,lock=True)
    if prior:
        if prior['approved_by']==owner.id and prior['decision']==action and prior['reason_ref']==reason and prior['reviewed_digest']==row['digest'] and (action!='merge' or prior['idea_id']==target):return decision_view(prior)
        raise ConflictError('Proposal moderation already decided')
    if action!='reject':
        ticket=s.one(s.table('support_tickets'),s.table('support_tickets').c.organization_id==oid,s.table('support_tickets').c.id==row['ticket_id'],lock=True)
        assignment=notices.current_provider(oid,ticket,support.state(oid,row['ticket_id']))
        if ticket['confidential'] or ticket['category']!='feature' or not assignment or assignment[0].id!=row['actor_id']:s.deny()
        public_text(row['title'],100,oid);public_text(row['summary'],800,oid)
    if action=='merge':
        _,state=current_idea(target)
        if state['status']=='withdrawn':raise ConflictError('Merge target unavailable')
    elif action=='publish':
        target=uuid4();db.session.execute(t('ideas').insert().values(id=target,title=row['title'],summary=row['summary'],approved_by=owner.id,created_at=s.utcnow()))
        db.session.execute(t('idea_revisions').insert().values(idea_id=target,revision=1,status='under_review',release_note=None,approved_by=owner.id,reason_ref=reason,created_at=s.utcnow()))
    elif action=='reject':target=None
    vals=dict(proposal_id=ident,idea_id=target,decision=action,approved_by=owner.id,reason_ref=reason,reviewed_digest=row['digest'],created_at=s.utcnow())
    db.session.execute(d.insert().values(**vals));s.audit(oid,owner,'product_proposal_'+action,ident);return decision_view(vals)


def idea_public(row,rev):return s.serial(dict(id=row['id'],title=row['title'],summary=row['summary'],status=rev['status'],revision=rev['revision'],release_note=rev['release_note'],created_at=row['created_at']))


def roadmap_update(ident,data):
    owner=global_owner();s.exact(data,('expected_revision','status','reason_ref','confirm_anonymous','current_password'),('release_note',));commerce.password(owner,data['current_password'])
    row,r=current_idea(ident);rv=support.revision(data['expected_revision']);state=s.choice(data['status'],{'planned','in_development','released','withdrawn'});reason=s.reference(data['reason_ref'])
    if data['confirm_anonymous'] is not True:raise ValidationError('Confirm anonymous public release note')
    note=public_text(data['release_note'],300) if 'release_note' in data else None
    if (state=='released')!=(note is not None):raise ValidationError('Release note required only for released idea')
    if rv!=r['revision']:raise ConflictError('Roadmap revision changed')
    allowed={'under_review':{'planned','withdrawn'},'planned':{'in_development','withdrawn'},'in_development':{'released','withdrawn'},'released':{'withdrawn'},'withdrawn':set()}
    if state not in allowed[r['status']]:raise ConflictError('Roadmap transition unavailable')
    vals=dict(idea_id=ident,revision=rv+1,status=state,release_note=note,approved_by=owner.id,reason_ref=reason,created_at=s.utcnow())
    db.session.execute(t('idea_revisions').insert().values(**vals));return idea_public(row,vals)


def board(oid,limit=50,offset=0):
    gate();u,m,cid=s.tenant(oid);page(limit,offset)
    i=t('ideas');r=t('idea_revisions');b=t('ballots')
    latest=sa.select(r.c.idea_id,sa.func.max(r.c.revision).label('rev')).group_by(r.c.idea_id).subquery()
    current=i.join(latest,latest.c.idea_id==i.c.id).join(r,sa.and_(r.c.idea_id==i.c.id,r.c.revision==latest.c.rev))
    entries=db.session.execute(sa.select(i.c.id).select_from(current).where(r.c.status!='withdrawn').order_by(i.c.created_at.desc(),i.c.id).offset(offset).limit(limit+1)).scalars().all()
    out=[]
    for ident in entries[:limit]:
        row,rev=current_idea(ident,False)
        if rev['status']=='withdrawn':continue
        mine=s.one(b,b.c.organization_id==oid,b.c.idea_id==ident);total=db.session.scalar(sa.select(sa.func.count()).select_from(b).where(b.c.idea_id==ident,b.c.active.is_(True)))
        out.append({**idea_public(row,rev),'my_organization_vote':bool(mine and mine['active']),'vote_revision':mine['revision'] if mine else 0,'community_votes':total if total>=MIN_AGGREGATE else None})
    s.audit(oid,u,'product_roadmap_view',oid);return dict(items=out,next_offset=offset+limit if len(entries)>limit and offset+limit<=10000 else None,can_vote=cid is None and m.role=='organization_admin' and u.role is Role.ADMIN)


def vote(oid,ident,data):
    actor=orgadmin(oid);s.exact(data,('id','expected_revision','active'));op=random_id(data['id']);rv=support.revision(data['expected_revision']);active=data['active']
    if type(active) is not bool:raise ValidationError('Vote choice must be boolean')
    _,state=current_idea(ident)
    if state['status']=='withdrawn':raise NotFoundError('Product idea unavailable')
    events=t('vote_events');prior=s.one(events,events.c.organization_id==oid,events.c.id==op,lock=True)
    def out(r):return dict(idea_id=str(r['idea_id']),active=r['active'],revision=r['revision'])
    if prior:
        if prior['actor_id']==actor.id and prior['idea_id']==ident and prior['expected_revision']==rv and prior['active']==active:return out(prior)
        raise ConflictError('Vote operation identifier already used')
    b=t('ballots');old=s.one(b,b.c.organization_id==oid,b.c.idea_id==ident,lock=True)
    if rv!=(old['revision'] if old else 0):raise ConflictError('Vote revision changed')
    if active==bool(old and old['active']):raise ConflictError('Vote choice unchanged')
    vals=dict(active=active,revision=rv+1,actor_id=actor.id,updated_at=s.utcnow())
    if old:db.session.execute(b.update().where(b.c.organization_id==oid,b.c.idea_id==ident).values(**vals))
    else:db.session.execute(b.insert().values(organization_id=oid,idea_id=ident,**vals))
    record=dict(organization_id=oid,id=op,idea_id=ident,actor_id=actor.id,expected_revision=rv,revision=rv+1,active=active,created_at=s.utcnow());db.session.execute(events.insert().values(**record));s.audit(oid,actor,'product_vote_changed',ident);return out(record)


def survey_create(data):
    owner=global_owner();s.exact(data,('id','theme','closes_at','review_ref','current_password'));commerce.password(owner,data['current_password']);ident=random_id(data['id']);theme=s.choice(data['theme'],set(THEMES));until=s.expiry(data['closes_at'],90);ref=s.reference(data['review_ref']);tbl=t('surveys')
    prior=s.one(tbl,tbl.c.id==ident,lock=True)
    if prior:
        if prior['approved_by']==owner.id and prior['theme']==theme and s.utc(prior['closes_at'])==until and prior['review_ref']==ref:return survey_public(prior)
        raise ConflictError('Survey identifier already used')
    row=dict(id=ident,theme=theme,closes_at=until,review_ref=ref,approved_by=owner.id,created_at=s.utcnow())
    try:db.session.execute(tbl.insert().values(**row))
    except IntegrityError:raise ConflictError('Survey identifier already used') from None
    return survey_public(row)


def survey_public(r):return s.serial(dict(id=r['id'],theme=r['theme'],question=THEMES[r['theme']],created_at=r['created_at'],closes_at=r['closes_at']))


def survey_list(oid,limit=50,offset=0):
    actor=orgadmin(oid);page(limit,offset);t1=t('surveys');resp=t('survey_responses')
    rs=db.session.execute(sa.select(t1).where(t1.c.closes_at>s.utcnow()).order_by(t1.c.created_at.desc(),t1.c.id).offset(offset).limit(limit+1)).mappings().all();out=[]
    for r in rs[:limit]:
        mine=s.one(resp,resp.c.organization_id==oid,resp.c.survey_id==r['id']);out.append({**survey_public(r),'response':'declined' if mine and mine['declined'] else 'submitted' if mine else 'unanswered'})
    s.audit(oid,actor,'survey_list',oid);return dict(items=out,next_offset=offset+limit if len(rs)>limit and offset+limit<=10000 else None)


def survey_respond(oid,ident,data):
    actor=orgadmin(oid);s.exact(data,('id','declined'),('rating',));op=random_id(data['id']);declined=data['declined']
    if type(declined) is not bool or declined==('rating' in data):raise ValidationError('Choose decline or one rating')
    rating=None if declined else s.integer(data['rating'],5);survey=t('surveys');row=s.one(survey,survey.c.id==ident,lock=True)
    if row is None:raise NotFoundError('Survey unavailable')
    resp=t('survey_responses');prior=s.one(resp,resp.c.organization_id==oid,resp.c.survey_id==ident,lock=True)
    result=dict(id=str(ident),response='declined' if declined else 'submitted')
    if prior:
        if prior['actor_id']==actor.id and prior['request_id']==op and prior['declined']==declined and prior['rating']==rating:return result
        raise ConflictError('Organization survey response already recorded')
    if s.utc(row['closes_at'])<=s.utcnow():raise ConflictError('Survey closed')
    if s.one(resp,resp.c.organization_id==oid,resp.c.request_id==op):raise ConflictError('Survey operation identifier already used')
    db.session.execute(resp.insert().values(organization_id=oid,survey_id=ident,actor_id=actor.id,request_id=op,declined=declined,rating=rating,created_at=s.utcnow()));s.audit(oid,actor,'survey_response_recorded',ident);return result


def survey_results(ident):
    global_owner();t1=t('surveys');r=s.one(t1,t1.c.id==ident)
    if r is None:raise NotFoundError('Survey unavailable')
    resp=t('survey_responses');n,total=db.session.execute(sa.select(sa.func.count(),sa.func.sum(resp.c.rating)).where(resp.c.survey_id==ident,resp.c.declined.is_(False))).one()
    return {**survey_public(r),'response_count':n if n>=MIN_AGGREGATE else None,'rating_sum':int(total) if n>=MIN_AGGREGATE else None,'minimum_aggregate':MIN_AGGREGATE,'closed':s.utc(r['closes_at'])<=s.utcnow()}


def entitlement(oid):
    # Missing, expired, grace, disputed or stale policy never fabricates SLA.
    try:
        p=usage.active_period(oid);review=usage.usable(oid,p)
        if usage.effective(p)!='active':return None
    except (ConflictError,s.Denied):return None
    return p,review


def current_sla(oid,locked=False):
    tbl=t('sla_revisions');q=sa.select(tbl).where(tbl.c.organization_id==oid).order_by(tbl.c.revision.desc()).limit(1)
    if locked:q=q.with_for_update()
    return db.session.execute(q).mappings().one_or_none()


def sla_review(oid,data):
    gate();owner=s.owner(oid);s.exact(data,('expected_revision','period_id','expected_policy_revision','response_minutes','resolution_minutes','review_ref','current_password'));commerce.password(owner,data['current_password'])
    e=entitlement(oid)
    if e is None:s.deny()
    p,review=e;pid=s.uuid(data['period_id']);rv=support.revision(data['expected_revision']);policy=s.integer(data['expected_policy_revision'],2**31-1)
    if pid!=p['id'] or policy!=review['revision'] or 'priority_support' not in p['features'] or 'priority_support' in review['disabled_features']:s.deny()
    old=current_sla(oid,True)
    if rv!=(old['revision'] if old else 0):raise ConflictError('SLA revision changed')
    response=s.integer(data['response_minutes'],43200);resolution=s.integer(data['resolution_minutes'],43200)
    if resolution<response:raise ValidationError('Resolution target shorter than response target')
    vals=dict(organization_id=oid,revision=rv+1,period_id=pid,policy_revision=policy,response_minutes=response,resolution_minutes=resolution,approved_by=owner.id,review_ref=s.reference(data['review_ref']),created_at=s.utcnow())
    db.session.execute(t('sla_revisions').insert().values(**vals));s.audit(oid,owner,'support_sla_reviewed',rv+1);return s.serial({k:vals[k] for k in ('revision','period_id','policy_revision','response_minutes','resolution_minutes','created_at')})


def seconds(start,end):return max(0,int((s.utc(end)-s.utc(start)).total_seconds()))


def relationship(oid,side,days=30):
    gate();s.integer(days,90)
    if side=='provider':actor,_=s.provider(oid,{'support_officer','account_manager'});cid=None
    else:
        actor,m,cid=s.tenant(oid)
        if actor.role is not Role.ADMIN or (cid is None and m.role!='organization_admin'):s.deny()
    now=s.utcnow();start=now-timedelta(days=days);ticket=s.table('support_tickets');state=s.table('support_case_states');events=s.table('support_case_events')
    conditions=[ticket.c.organization_id==oid,ticket.c.confidential.is_(False),ticket.c.created_at>=start,ticket.c.created_at<=now]
    if cid is not None:conditions.append(ticket.c.clinic_id==cid)
    items=db.session.execute(sa.select(ticket.c.id,ticket.c.created_at,state.c.status).select_from(ticket.outerjoin(state,sa.and_(state.c.organization_id==ticket.c.organization_id,state.c.ticket_id==ticket.c.id))).where(*conditions).order_by(ticket.c.created_at,ticket.c.id).limit(MAX_WINDOW_CASES+1)).all()
    if len(items)>MAX_WINDOW_CASES:raise ValidationError('Reduce relationship reporting window')
    e=entitlement(oid) if cid is None else None;policy=current_sla(oid) if cid is None else None
    priority=account=False;active_sla=None
    if e:
        p,r=e;features=set(p['features'])-set(r['disabled_features']);priority='priority_support' in features;account='account_manager' in features
        if priority and policy and policy['period_id']==p['id'] and policy['policy_revision']==r['revision']:active_sla=policy
    statuses={k:0 for k in ('acknowledged','assigned','investigating','resolved','confirmed','closed','reopened')};responses=[];resolutions=[];ratings=[];reopened=0;response_overdue=resolution_overdue=sla_cases=0
    # Fetch event metadata, never text/actors/notes. Bound by window and case count;
    # aggregate in SQL per case to avoid N+1 content reads or unbounded histories.
    ids=[x.id for x in items];first_reply={};first_res={};reopens={};latest_rating={}
    if ids:
        base=[events.c.organization_id==oid,events.c.ticket_id.in_(ids),events.c.visibility=='customer',events.c.created_at<=now]
        def first(kinds):return dict(db.session.execute(sa.select(events.c.ticket_id,sa.func.min(events.c.created_at)).where(*base,events.c.side=='provider',events.c.kind.in_(kinds)).group_by(events.c.ticket_id)).all())
        first_reply=first(('reply','resolve'));first_res=first(('resolve',))
        reopens=dict(db.session.execute(sa.select(events.c.ticket_id,sa.func.count()).where(*base,events.c.kind=='reopen').group_by(events.c.ticket_id)).all())
        last=sa.select(events.c.ticket_id,sa.func.max(events.c.seq).label('seq')).where(*base,events.c.kind=='confirm').group_by(events.c.ticket_id).subquery()
        latest_rating=dict(db.session.execute(sa.select(events.c.ticket_id,events.c.rating).join(last,sa.and_(last.c.ticket_id==events.c.ticket_id,last.c.seq==events.c.seq)).where(events.c.organization_id==oid)).all())
    for x in items:
        statuses[x.status or 'acknowledged']+=1;fr=first_reply.get(x.id);fz=first_res.get(x.id)
        if fr:responses.append(seconds(x.created_at,fr))
        if fz:resolutions.append(seconds(x.created_at,fz))
        if latest_rating.get(x.id) is not None:ratings.append(latest_rating[x.id])
        if reopens.get(x.id):reopened+=1
        if active_sla and s.utc(x.created_at)>=s.utc(active_sla['created_at']):
            sla_cases+=1;response_overdue+=int(seconds(x.created_at,fr or now)>active_sla['response_minutes']*60);resolution_overdue+=int(seconds(x.created_at,fz or now)>active_sla['resolution_minutes']*60)
    s.audit(oid,actor,'support_relationship_metrics',oid)
    return dict(cohort='tickets_created_in_window',current_open_in_cohort=sum(statuses[k] for k in ('acknowledged','assigned','investigating','reopened')),window_start=start.isoformat(),as_of=now.isoformat(),scope='site' if cid is not None else 'organization',ticket_count=len(items),statuses=statuses,first_response_count=len(responses),first_response_total_seconds=sum(responses),first_resolution_count=len(resolutions),first_resolution_total_seconds=sum(resolutions),reopened_cases=reopened,csat_count=len(ratings),csat_sum=sum(ratings),confidential_excluded=True,
        entitlement_verified=e is not None,priority_support=priority if e else None,account_manager=account if e else None,sla=dict(revision=active_sla['revision'],response_minutes=active_sla['response_minutes'],resolution_minutes=active_sla['resolution_minutes'],covered_cases=sla_cases,response_overdue=response_overdue,first_resolution_overdue=resolution_overdue) if active_sla else None,clinical_access_unchanged=True,commercial_mutation=False)
