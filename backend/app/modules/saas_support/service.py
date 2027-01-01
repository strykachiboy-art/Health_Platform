"""Staged private, two-way customer success records on existing S1 tickets.

No attachment ingestion, AI, arbitrary link/file access, external delivery,
clinical authority, live activation or commercial mutation. Text filter is
an obvious-secret guard, not DLP. All mutations serialize on canonical org.
"""
import hashlib
import json
import sqlalchemy as sa
from flask import current_app
from app.extensions import db
from app.core.exceptions import ConflictError, NotFoundError, ValidationError
from app.modules.saas_control import service as s
from app.modules.saas_commitments import service as commerce


def gate():
    if not current_app.testing or any(current_app.config.get(k) is not True for k in (
        'SAAS_S1B_CONTROL_STAGED_ENABLED','SAAS_S2A_CATALOG_STAGED_ENABLED',
        'SAAS_S2B_COMMITMENT_STAGED_ENABLED','SAAS_S2C_USAGE_STAGED_ENABLED','SAAS_S3A_SUPPORT_STAGED_ENABLED')):
        raise NotFoundError('Not found')


def roles_for(confidential):
    return {'incident_officer'} if confidential else {'support_officer','account_manager'}


def state(oid,tid):
    t=s.table('support_case_states')
    return s.one(t,t.c.organization_id==oid,t.c.ticket_id==tid,lock=True)


def summary(st):
    if st is None:return dict(status='acknowledged',revision=0,priority='normal',assigned=False)
    return dict(status=st['status'],revision=st['revision'],priority=st['priority'],assigned=True)


def assignment_grant(oid,user,gid,confidential):
    if not s.provider_eligible(user):s.deny()
    t=s.table('provider_grants')
    r=s.one(t,t.c.organization_id==oid,t.c.id==gid,t.c.user_id==user.id,
        t.c.user_version==user.token_version,t.c.revoked_at.is_(None),t.c.expires_at>s.utcnow(),
        t.c.provider_role.in_(roles_for(confidential)),lock=True)
    if r is None:s.deny()
    return r


def ticket(oid,tid,side):
    # Reuse S1's exact row and confidential visibility conditions; this takes
    # the org lock and checks current membership/site or provider grant.
    visible=s.tickets(oid,tid,provider_mode=side=='provider')
    if side=='provider':
        actor,_=s.provider(oid,roles_for(visible['confidential']))
    else:
        actor,_,_=s.tenant(oid)
    return visible,actor


def owner_ticket(oid,tid):
    actor=s.owner(oid)
    t=s.table('support_tickets')
    # Owner control supplies a reviewed reference; never return text or
    # confidential category/submitter. Assignment is not a ticket read grant.
    row=s.one(t,t.c.organization_id==oid,t.c.id==tid,lock=True)
    if row is None:raise NotFoundError('Ticket unavailable')
    return row,actor


def revision(value):
    if type(value) is not int or not 0<=value<2**31-1:raise ValidationError('Invalid revision')
    return value


def receipt(row):
    return s.serial({k:row[k] for k in ('id','kind','status','revision','created_at')})


def digest(data):
    # Exact normalized request binding; no passwords or provider credentials.
    return hashlib.sha256(json.dumps(data,sort_keys=True,separators=(',',':'),ensure_ascii=False).encode()).hexdigest()


def existing(oid,tid,actor,ident,side,kind,fingerprint):
    t=s.table('support_case_events')
    row=s.one(t,t.c.organization_id==oid,t.c.ticket_id==tid,t.c.id==ident,lock=True)
    if row is None:return None
    if (row['actor_id'],row['side'],row['kind'],row['fingerprint'])!=(actor.id,side,kind,fingerprint):
        raise ConflictError('Operation identifier already used')
    return receipt(row)


def append(oid,tid,actor,ident,side,kind,fp,st,visibility='customer',body=None,rating=None,assignment=None):
    t=s.table('support_case_events')
    seq=db.session.scalar(sa.select(sa.func.coalesce(sa.func.max(t.c.seq),0)).where(t.c.organization_id==oid,t.c.ticket_id==tid))+1
    data=dict(organization_id=oid,ticket_id=tid,id=ident,seq=seq,actor_id=actor.id,side=side,
        kind=kind,visibility=visibility,body=body,rating=rating,fingerprint=fp,status=st['status'],revision=st['revision'],created_at=s.utcnow())
    if assignment:data.update(assignment)
    db.session.execute(t.insert().values(**data))
    s.audit(oid,actor,'support_'+kind,tid)
    from app.modules.saas_support import notices
    notices.record(oid,tid,ident,side,kind,actor.id)
    return receipt(data)


def save(oid,tid,st,values):
    t=s.table('support_case_states')
    if st is None:db.session.execute(t.insert().values(organization_id=oid,ticket_id=tid,**values))
    else:db.session.execute(t.update().where(t.c.organization_id==oid,t.c.ticket_id==tid).values(**values))
    return values


def assign(oid,tid,data):
    gate();s.exact(data,('id','expected_revision','assignee_id','grant_id','priority','reason_ref','current_password'))
    row,actor=owner_ticket(oid,tid);commerce.password(actor,data['current_password'])
    ident=s.uuid(data['id']);gid=s.uuid(data['grant_id']);uid=s.integer(data['assignee_id'],2**31-1)
    rv=revision(data['expected_revision']);priority=s.choice(data['priority'],{'normal','high','urgent'});reason=s.reference(data['reason_ref'])
    target=s.get_user(uid,True);assignment_grant(oid,target,gid,row['confidential'])
    fp=digest(dict(assignee_id=uid,grant_id=str(gid),priority=priority,reason_ref=reason,expected_revision=rv))
    old=existing(oid,tid,actor,ident,'owner','assign',fp)
    if old:return old
    st=state(oid,tid);prev=summary(st)
    if rv!=prev['revision']:raise ConflictError('Ticket revision changed')
    if prev['status'] in ('resolved','confirmed','closed'):raise ConflictError('Ticket cannot be assigned in current state')
    values=dict(revision=rv+1,status='assigned' if st is None else prev['status'],priority=priority,assignee_id=uid,assignment_grant_id=gid,updated_at=s.utcnow())
    st=save(oid,tid,st,values)
    # Retain assignment target/grant/review reason in immutable event,
    # never project them to customers. No SLA or payment promise.
    return append(oid,tid,actor,ident,'owner','assign',fp,st,assignment=dict(assignment_user_id=uid,assignment_grant_id=gid,reason_ref=reason,assignment_priority=priority))


def provider_writer(oid,tid,actor,visible):
    st=state(oid,tid)
    if st is None or st['assignee_id']!=actor.id:s.deny()
    assignment_grant(oid,actor,st['assignment_grant_id'],visible['confidential'])
    return st


def customer_writer(actor,visible):
    # Read oversight is not permission to reply/accept on a reporter's behalf.
    if actor.id!=visible['created_by']:s.deny()


def message(oid,tid,data,side):
    gate();s.exact(data,('id','text','no_patient_data'),('internal',) if side=='provider' else ())
    visible,actor=ticket(oid,tid,side)
    if side=='provider':st=provider_writer(oid,tid,actor,visible)
    else:customer_writer(actor,visible);st=state(oid,tid)
    current=summary(st)
    if data['no_patient_data'] is not True:raise ValidationError('Confirm no patient data or credentials')
    internal=data.get('internal',False)
    if type(internal) is not bool:raise ValidationError('Invalid visibility')
    txt=s.ticket_text(data['text'],2000);ident=s.uuid(data['id']);kind='note' if internal else 'reply'
    fp=digest(dict(text=txt,internal=internal))
    old=existing(oid,tid,actor,ident,side,kind,fp)
    if old:return old
    if current['status'] in ('closed','confirmed','resolved'):raise ConflictError('Ticket requires reopen before reply')
    return append(oid,tid,actor,ident,side,kind,fp,current,'internal' if internal else 'customer',txt)


def transition(oid,tid,data,side):
    gate();s.exact(data,('id','expected_revision','action'),('resolution','no_patient_data','rating'))
    visible,actor=ticket(oid,tid,side)
    if side=='provider':st=provider_writer(oid,tid,actor,visible)
    else:customer_writer(actor,visible);st=state(oid,tid)
    current=summary(st);ident=s.uuid(data['id']);rv=revision(data['expected_revision']);action=s.choice(data['action'],
        {'investigate','resolve','close'} if side=='provider' else {'confirm','reopen'})
    txt=None;rating=None
    if action=='resolve':
        s.exact(data,('id','expected_revision','action','resolution','no_patient_data'))
        if data['no_patient_data'] is not True:raise ValidationError('Confirm no patient data or credentials')
        txt=s.ticket_text(data['resolution'],2000)
    elif action=='confirm':
        s.exact(data,('id','expected_revision','action'),('rating',))
        if 'rating' in data:rating=s.integer(data['rating'],5)
    else:s.exact(data,('id','expected_revision','action'))
    fp=digest(dict(action=action,expected_revision=rv,resolution=txt,rating=rating))
    old=existing(oid,tid,actor,ident,side,action,fp)
    if old:return old
    if st is None or rv!=current['revision']:raise ConflictError('Ticket revision changed')
    transitions={'investigate':({'assigned','reopened'},'investigating'),'resolve':({'investigating'},'resolved'),
        'confirm':({'resolved'},'confirmed'),'close':({'confirmed'},'closed'),'reopen':({'resolved','closed','confirmed'},'reopened')}
    allowed,new=transitions[action]
    if current['status'] not in allowed:raise ConflictError('Ticket transition unavailable')
    values=dict(revision=rv+1,status=new,priority=st['priority'],assignee_id=st['assignee_id'],assignment_grant_id=st['assignment_grant_id'],updated_at=s.utcnow())
    st=save(oid,tid,st,values)
    return append(oid,tid,actor,ident,side,action,fp,st,body=txt,rating=rating)


def detail(oid,tid,side,limit=50,offset=0):
    gate();limit=s.integer(limit,100)
    if type(offset) is not int or not 0<=offset<=10000:raise ValidationError('Invalid offset')
    visible,actor=ticket(oid,tid,side);st=state(oid,tid);t=s.table('support_case_events')
    allowed_internal=False
    if side=='provider' and st is not None and st['assignee_id']==actor.id:
        # Expired/revoked assignment must not reveal private notes, even if
        # the person has a second valid organization grant.
        g=s.table('provider_grants')
        allowed_internal=s.one(g,g.c.organization_id==oid,g.c.id==st['assignment_grant_id'],g.c.user_id==actor.id,
            g.c.user_version==actor.token_version,g.c.revoked_at.is_(None),g.c.expires_at>s.utcnow(),g.c.provider_role.in_(roles_for(visible['confidential']))) is not None
    conditions=[t.c.organization_id==oid,t.c.ticket_id==tid]
    if not allowed_internal:conditions.append(t.c.visibility=='customer')
    records=db.session.execute(sa.select(t).where(*conditions).order_by(t.c.seq).offset(offset).limit(limit+1)).mappings().all()
    events=[s.serial({k:r[k] for k in ('id','kind','side','body','rating','status','revision','created_at')}) for r in records[:limit]]
    # No internal sequence gaps, internal note counters, provider identities,
    # grant IDs, passwords, raw diagnostics or customer data beyond S1 ticket.
    return dict(ticket={**visible,'status':summary(st)['status']},state=summary(st),events=events,
        next_offset=offset+limit if len(records)>limit else None,can_provider_write=allowed_internal,
        can_customer_write=side=='customer' and actor.id==visible['created_by'])


def queue(oid,side,limit=50,offset=0):
    gate();limit=s.integer(limit,100)
    if type(offset) is not int or not 0<=offset<=10000:raise ValidationError('Invalid offset')
    # Existing audited S1 scoped ticket list, not a new privilege or cross-tenant join.
    records=s.tickets(oid,provider_mode=side=='provider',limit=limit,offset=offset)
    out=[]
    for record in records:
        st=summary(state(oid,s.uuid(record['id'])))
        out.append(dict(ticket={**record,'status':st['status']},state=st))
    return dict(items=out,next_offset=offset+limit if len(records)==limit and offset+limit<=10000 else None)
