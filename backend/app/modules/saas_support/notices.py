"""Opaque support update inbox, with existing clinic IN_APP hint where appropriate.
Organization-only and provider identities have no invented clinic assignment.
"""
from uuid import uuid5,NAMESPACE_URL
import sqlalchemy as sa
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.exceptions import NotFoundError,ValidationError
from app.core.enums.role_enums import Role
from app.modules.clinic.models.organization_model import TenantMembership,ClinicMembership
from app.modules.clinic.models.clinic_model import Clinic
from app.core.enums.clinic_enums import ClinicStatus
from app.modules.clinic.services.tenant_boundary import require_tenant_clinic_access,TenantAccessDenied
from app.modules.saas_control import service as s
from app.modules.saas_support import service as support
from app.modules.saas_support.media import enabled,gate

TITLE='Support update'
MESSAGE='An update is available in your private support center.'


def current_customer(oid,ticket):
    uid=ticket['created_by'];u=db.session.get(User,uid,populate_existing=True)
    if u is None or not u.is_active or u.role in (Role.PATIENT,Role.SUPER_ADMIN):return None
    member=db.session.execute(sa.select(TenantMembership).where(TenantMembership.organization_id==oid,TenantMembership.user_id==uid,TenantMembership.is_active.is_(True),TenantMembership.status=='active')).scalar_one_or_none()
    if member is None:return None
    if ticket['clinic_id'] is not None:
        try:require_tenant_clinic_access(user_id=uid,organization_id=str(oid),clinic_id=ticket['clinic_id'])
        except TenantAccessDenied:return None
    elif not (member.role=='organization_admin' or (member.role=='billing_admin' and ticket['category'] in ('billing','technical','security_safety')) or ticket['confidential']):return None
    return u


def current_provider(oid,ticket,st):
    if st is None:return None
    u=db.session.get(User,st['assignee_id'],populate_existing=True)
    if u is None or not s.provider_eligible(u):return None
    t=s.table('provider_grants');g=s.one(t,t.c.organization_id==oid,t.c.id==st['assignment_grant_id'],t.c.user_id==u.id,t.c.user_version==u.token_version,t.c.revoked_at.is_(None),t.c.expires_at>s.utcnow(),t.c.provider_role.in_(support.roles_for(ticket['confidential'])))
    return (u,g['id']) if g is not None else None


def record(oid,tid,ref,side,kind,actor_id):
    # Only invoked by a successful newly appended operation, in its transaction.
    if not enabled() or kind=='note':return
    t=s.table('support_tickets');row=s.one(t,t.c.organization_id==oid,t.c.id==tid,lock=True)
    if row is None:raise RuntimeError('Support notice source unavailable')
    targets=[]
    if side in ('provider','owner') or kind=='acknowledge':
        u=current_customer(oid,row)
        if u is not None:targets.append((u,'customer',None))
    if side in ('customer','owner') and kind!='acknowledge':
        target=current_provider(oid,row,support.state(oid,tid))
        if target:targets.append((target[0],'provider',target[1]))
    n=s.table('support_notices');ident=uuid5(NAMESPACE_URL,f'csp-support-notice:{oid}:{tid}:{kind}:{ref}')
    for user,destination,gid in targets:
        if user.id==actor_id and kind!='acknowledge':continue
        if s.one(n,n.c.organization_id==oid,n.c.ticket_id==tid,n.c.id==ident,n.c.recipient_id==user.id,lock=True):continue
        native_id=None
        if destination=='customer' and not row['confidential'] and row['clinic_id'] is not None and user.clinic_id==row['clinic_id']:
            # Existing clinic-only notification endpoint/worker semantics. Text
            # and source IDs never propagate to generic notification surfaces.
            from app.core.notifications.services.notification_service import create_notification_in_transaction
            from app.core.enums.notification_enums import NotificationType,NotificationChannel
            native=create_notification_in_transaction(row['clinic_id'],user.id,TITLE,MESSAGE,NotificationType.GENERAL,channel=NotificationChannel.IN_APP)
            native_id=native.id
        db.session.execute(n.insert().values(organization_id=oid,ticket_id=tid,id=ident,recipient_id=user.id,side=destination,assignment_grant_id=gid,native_notification_id=native_id,created_at=s.utcnow()))


def scoped(oid,side):
    gate();n=s.table('support_notices');t=s.table('support_tickets');st=s.table('support_case_states')
    joined=n.join(t,sa.and_(n.c.organization_id==t.c.organization_id,n.c.ticket_id==t.c.id))
    if side=='provider':
        u,roles=s.provider(oid,{'support_officer','account_manager','incident_officer'});g=s.table('provider_grants')
        joined=joined.join(st,sa.and_(st.c.organization_id==n.c.organization_id,st.c.ticket_id==n.c.ticket_id)).join(g,sa.and_(g.c.organization_id==n.c.organization_id,g.c.id==n.c.assignment_grant_id))
        scope=[st.c.assignee_id==u.id,st.c.assignment_grant_id==n.c.assignment_grant_id,g.c.user_id==u.id,g.c.user_version==u.token_version,g.c.revoked_at.is_(None),g.c.expires_at>s.utcnow(),sa.or_(sa.and_(t.c.confidential.is_(True),g.c.provider_role=='incident_officer'),sa.and_(t.c.confidential.is_(False),g.c.provider_role.in_(['support_officer','account_manager'])))]
    else:
        u,m,cid=s.tenant(oid);scope=[t.c.created_by==u.id]
        if cid is not None:scope.append(t.c.clinic_id==cid)
        elif m.role=='organization_admin':
            site_ok=sa.select(ClinicMembership.clinic_id).join(Clinic,Clinic.id==ClinicMembership.clinic_id).where(ClinicMembership.organization_id==oid,ClinicMembership.user_id==u.id,ClinicMembership.is_active.is_(True),ClinicMembership.role==u.role.value,Clinic.organization_id==oid,Clinic.status==ClinicStatus.ACTIVE)
            scope.append(sa.or_(t.c.clinic_id.is_(None),t.c.clinic_id.in_(site_ok)))
        elif m.role=='billing_admin':scope.append(t.c.clinic_id.is_(None))
        else:scope.extend([t.c.clinic_id.is_(None),t.c.confidential.is_(True)])
    return u,n,joined,[n.c.organization_id==oid,n.c.recipient_id==u.id,n.c.side==side,*scope]


def view(r):return s.serial({**{k:r[k] for k in ('id','ticket_id','created_at','read_at')},'title':TITLE,'message':MESSAGE})


def inbox(oid,side,limit=50,offset=0):
    limit=s.integer(limit,100)
    if type(offset) is not int or not 0<=offset<=10000:raise ValidationError('Invalid offset')
    actor,n,joined,conds=scoped(oid,side)
    rows=db.session.execute(sa.select(n).select_from(joined).where(*conds).order_by(n.c.created_at.desc(),n.c.id).offset(offset).limit(limit+1)).mappings().all()
    s.audit(oid,actor,'support_notice_list',oid);return dict(items=[view(r) for r in rows[:limit]],next_offset=offset+limit if len(rows)>limit and offset+limit<=10000 else None)


def mark(oid,side,tid,ident):
    actor,n,joined,conds=scoped(oid,side)
    row=db.session.execute(sa.select(n).select_from(joined).where(*conds,n.c.ticket_id==tid,n.c.id==ident)).mappings().one_or_none()
    if row is None:raise NotFoundError('Support update unavailable')
    if row['read_at'] is None:
        db.session.execute(n.update().where(n.c.organization_id==oid,n.c.ticket_id==tid,n.c.id==ident,n.c.recipient_id==actor.id).values(read_at=s.utcnow()))
        s.audit(oid,actor,'support_notice_read',ident)
        # Existing native inbox is independent: leave its standard read
        # action intact instead of forging a clinic session from SaaS scope.
    return view(s.one(n,n.c.organization_id==oid,n.c.ticket_id==tid,n.c.id==ident,n.c.recipient_id==actor.id))
