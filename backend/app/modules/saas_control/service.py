"""Staged commercial and support authority; no clinical access or financial mutation.

A verification is deliberately bound to the reviewed user's security generation.
A security/session rotation invalidates it: explicit re-verification, never resurrection.
The Central S2 engine must check within its transaction, not use a preview as approval.
"""
from datetime import datetime, timedelta, timezone
from uuid import UUID, uuid4
import re
import sqlalchemy as sa
from flask import current_app, has_request_context, request
from flask_jwt_extended import get_jwt, get_jwt_identity, verify_jwt_in_request
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.enums.role_enums import Role
from app.core.exceptions import DomainError, NotFoundError, ValidationError, ConflictError
from app.modules.clinic.models.organization_model import HospitalOrganization, TenantMembership, ClinicMembership
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.services.tenant_boundary import require_tenant_clinic_access, TenantAccessDenied

class Denied(DomainError):
    status_code = 403

def deny():
    raise Denied('SaaS authority unavailable')

def utcnow():
    return datetime.now(timezone.utc)

def utc(value):
    return value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value.astimezone(timezone.utc)

def table(name):
    return db.metadata.tables['saas_'+name]

def one(t, *conditions, lock=False):
    q=sa.select(t).where(*conditions)
    if lock:q=q.with_for_update()
    return db.session.execute(q).mappings().one_or_none()

def uuid(value):
    try:
        if isinstance(value,UUID):return value
        if not isinstance(value,str):raise ValueError
        result=UUID(value)
        if str(result)!=value:raise ValueError
        return result
    except (ValueError,TypeError):raise ValidationError('Invalid identifier')

def integer(value,maximum=10**15):
    if type(value) is not int or not 0<value<=maximum:raise ValidationError('Invalid positive integer')
    return value

def exact(data, required, optional=()):
    if not isinstance(data,dict) or not set(required)<=set(data) or not set(data)<=set(required)|set(optional):
        raise ValidationError('Unexpected or missing fields')
    return data

def plain(value,limit):
    if not isinstance(value,str) or not 0<len(value.strip())<=limit or any(ord(c)<32 and c not in '\n\t' for c in value) or '<' in value or '>' in value:
        raise ValidationError('Invalid text')
    return value.strip()

def reference(value):
    if not isinstance(value,str) or not re.fullmatch('[A-Za-z0-9][A-Za-z0-9_.:-]{3,79}',value):
        raise ValidationError('Invalid verification reference')
    return value

def expiry(value,days):
    try:
        if not isinstance(value,str):raise ValueError
        d=datetime.fromisoformat(value.replace('Z','+00:00'))
        if d.tzinfo is None or not utcnow()<d<=utcnow()+timedelta(days=days):raise ValueError
        return d.astimezone(timezone.utc)
    except (TypeError,ValueError):raise ValidationError('Invalid or excessive validity period')

def choice(v,allowed):
    if not isinstance(v,str) or v not in allowed:raise ValidationError('Invalid value')
    return v

def get_user(uid,lock=False):
    q=sa.select(User).where(User.id==uid).execution_options(populate_existing=True)
    if lock:q=q.with_for_update()
    user=db.session.execute(q).scalar_one_or_none()
    if user is None or not user.is_active:deny()
    return user

def actor(*,lock=False):
    # No caller-supplied identity or worker bypass.
    if not has_request_context() or not current_app.testing or current_app.config.get('SAAS_S1B_CONTROL_STAGED_ENABLED') is not True or request.headers.get('X-Emergency-Access-ID') is not None:deny()
    verify_jwt_in_request()
    claims=get_jwt()
    try:uid=int(get_jwt_identity())
    except (TypeError,ValueError):deny()
    user=get_user(uid,lock)
    if str(uid)!=get_jwt_identity() or claims.get('role')!=user.role.value or claims.get('token_version')!=user.token_version:deny()
    return user,claims

def lock_org(oid):
    q=sa.select(HospitalOrganization).where(HospitalOrganization.id==oid).with_for_update()
    if db.session.execute(q).scalar_one_or_none() is None:deny()

def member_for(uid,oid):
    m=db.session.execute(sa.select(TenantMembership).where(TenantMembership.organization_id==oid,
          TenantMembership.user_id==uid).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if m is None or not m.is_active or m.status!='active':deny()
    return m

def site_grant(user,oid,cid):
    # Locks grant and current clinic, then uses the canonical tenant boundary.
    c=db.session.execute(sa.select(Clinic).where(Clinic.id==cid,Clinic.organization_id==oid).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if c is None:deny()
    g=db.session.execute(sa.select(ClinicMembership).where(ClinicMembership.clinic_id==cid,ClinicMembership.organization_id==oid,ClinicMembership.user_id==user.id).with_for_update().execution_options(populate_existing=True)).scalar_one_or_none()
    if g is None or not g.is_active or g.role!=user.role.value:deny()
    try:require_tenant_clinic_access(user_id=user.id,organization_id=oid,clinic_id=cid)
    except TenantAccessDenied:deny()
    return c

def owner(oid):
    user,claims=actor()
    if user.role is not Role.SUPER_ADMIN or any(k in claims for k in ('tenant_id','clinic_context_id','platform_clinic_id')):deny()
    lock_org(oid)
    user,claims=actor(lock=True)
    if user.role is not Role.SUPER_ADMIN or any(k in claims for k in ('tenant_id','clinic_context_id','platform_clinic_id')):deny()
    return user

def tenant(oid):
    user,claims=actor()
    if user.role in (Role.SUPER_ADMIN,Role.PATIENT) or claims.get('tenant_id')!=str(oid) or 'platform_clinic_id' in claims:deny()
    lock_org(oid)
    user,claims=actor(lock=True)
    if user.role in (Role.SUPER_ADMIN,Role.PATIENT) or claims.get('tenant_id')!=str(oid):deny()
    member=member_for(user.id,oid)
    cid=claims.get('clinic_context_id')
    if cid is not None:site_grant(user,oid,cid)
    return user,member,cid

def provider_eligible(user):
    # Dedicated unassigned provider support identity, never a hospital staff
    # identity, clinical membership, patient or platform Super Admin.
    if user.role is not Role.SUPPORT_STAFF or user.clinic_id is not None or user.staff is not None or user.patient is not None or not user.is_active:
        return False
    any_tenant=db.session.scalar(sa.select(sa.func.count()).select_from(TenantMembership).where(TenantMembership.user_id==user.id,TenantMembership.is_active.is_(True)))
    any_clinic=db.session.scalar(sa.select(sa.func.count()).select_from(ClinicMembership).where(ClinicMembership.user_id==user.id,ClinicMembership.is_active.is_(True)))
    return not any_tenant and not any_clinic

def provider_session_allowed(user):
    # Used ONLY by the existing Support Staff JWT endpoint fence, and only
    # for explicitly enumerated provider routes. It grants no other endpoint.
    if not provider_eligible(user):return False
    t=table('provider_grants')
    return db.session.execute(sa.select(t.c.id).where(t.c.user_id==user.id,t.c.user_version==user.token_version,
                         t.c.revoked_at.is_(None),t.c.expires_at>utcnow()).limit(1)).scalar_one_or_none() is not None

def provider(oid,roles):
    user,claims=actor()
    if any(k in claims for k in ('tenant_id','clinic_context_id','platform_clinic_id')) or not provider_eligible(user):deny()
    lock_org(oid)
    user,claims=actor(lock=True)
    if any(k in claims for k in ('tenant_id','clinic_context_id','platform_clinic_id')) or not provider_eligible(user):deny()
    t=table('provider_grants')
    rows=db.session.execute(sa.select(t).where(t.c.organization_id==oid,t.c.user_id==user.id,t.c.user_version==user.token_version,
             t.c.revoked_at.is_(None),t.c.expires_at>utcnow(),t.c.provider_role.in_(roles)).with_for_update()).mappings().all()
    if not rows:deny()
    return user,{r['provider_role'] for r in rows}

def audit(oid,user,event,ref):
    # Metadata only: no ticket content, identity documents, patient IDs,
    # passwords, credentials, finance payloads, or clinic-assignment fallback.
    db.session.execute(table('control_audit').insert().values(organization_id=oid,actor_id=user.id,
            event=event,subject_ref=str(ref),created_at=utcnow()))

def serial(row):
    return {k:(str(v) if isinstance(v,UUID) else utc(v).isoformat() if isinstance(v,datetime) else v) for k,v in row.items()}

def profile(oid,cid,data):
    user=owner(oid)
    if cid is None:
        exact(data,('legal_name','legal_country','business_address','verification_ref','expected_version'))
        values=dict(legal_name=plain(data['legal_name'],150),legal_country=choice(data['legal_country'],COUNTRIES),
                    business_address=plain(data['business_address'],250))
        t=table('region_profiles');filters=[t.c.organization_id==oid];identity={'organization_id':oid}
    else:
        exact(data,('physical_country','verification_ref','expected_version'))
        if db.session.execute(sa.select(Clinic.id).where(Clinic.id==cid,Clinic.organization_id==oid).with_for_update()).scalar_one_or_none() is None:deny()
        values=dict(physical_country=choice(data['physical_country'],COUNTRIES))
        t=table('site_regions');filters=[t.c.organization_id==oid,t.c.clinic_id==cid];identity={'organization_id':oid,'clinic_id':cid}
    ref=reference(data['verification_ref']);expected=data['expected_version']
    if type(expected) is not int or expected<0:raise ValidationError('Invalid version')
    row=one(t,*filters,lock=True);version=row['version'] if row else 0
    if expected!=version:raise ConflictError('Verification profile changed')
    values.update(verification_ref=ref,verified_by=user.id,verified_at=utcnow(),version=version+1)
    if row:db.session.execute(t.update().where(*filters).values(**values))
    else:db.session.execute(t.insert().values(**identity,**values))
    audit(oid,user,'site_region_verified' if cid else 'organization_region_verified',cid or oid)
    return serial(one(t,*filters))

def active_region(oid,cid=None):
    t=table('region_profiles');row=one(t,t.c.organization_id==oid,lock=True)
    if row is None:deny()
    site=None
    if cid is not None:
        s=table('site_regions');site=one(s,s.c.organization_id==oid,s.c.clinic_id==cid,lock=True)
        if site is None:deny()
    return row,site

def region_read(oid):
    user,_=provider(oid,{'commercial_admin'})
    row,_=active_region(oid)
    audit(oid,user,'region_view',oid)
    return serial(row)

ACTIONS={'subscription','expansion','usage_purchase'}
PROVIDER_ROLES={'commercial_admin','support_officer','account_manager','incident_officer'}

def issue_grant(oid,data,kind):
    user=owner(oid)
    common=('id','user_id','verification_ref','expires_at')
    exact(data,common+('action','currency','maximum_minor') if kind=='buyer' else common+('provider_role',),('clinic_id',) if kind=='buyer' else ())
    ident=uuid(data['id']);uid=integer(data['user_id'],2**31-1)
    if uid==user.id:deny()
    target=get_user(uid,True)
    values=dict(organization_id=oid,id=ident,user_id=uid,verified_by=user.id,user_version=target.token_version,
                verification_ref=reference(data['verification_ref']),expires_at=expiry(data['expires_at'],366 if kind=='buyer' else 30))
    if kind=='buyer':
        if target.role in (Role.SUPER_ADMIN,Role.PATIENT,Role.SUPPORT_STAFF):deny()
        member=member_for(uid,oid);cid=data.get('clinic_id')
        if cid is None:
            if member.role not in ('billing_admin','organization_admin'):deny()
        else:
            cid=integer(cid,2**31-1)
            if target.role is not Role.ADMIN:deny()
            site_grant(target,oid,cid)
        region,site=active_region(oid,cid)
        values.update(clinic_id=cid,membership_role=member.role,clinical_role=target.role.value,
                      action=choice(data['action'],ACTIONS),currency=choice(data['currency'],CURRENCIES),
                      maximum_minor=integer(data['maximum_minor']),region_version=region['version'],
                      site_region_version=site['version'] if site else None)
    else:
        if not provider_eligible(target):deny()
        values['provider_role']=choice(data['provider_role'],PROVIDER_ROLES)
    t=table(kind+'_grants');row=one(t,t.c.organization_id==oid,t.c.id==ident,lock=True)
    if row is not None:
        if all((utc(row[k])==v if isinstance(v,datetime) else row[k]==v) for k,v in values.items()):
            return serial(row)
        raise ConflictError('Grant identifier already used')
    db.session.execute(t.insert().values(**values,created_at=utcnow()))
    audit(oid,user,kind+'_grant_verified',ident)
    return serial(one(t,t.c.organization_id==oid,t.c.id==ident))

def revoke_grant(oid,ident,kind):
    user=owner(oid);t=table(kind+'_grants');filters=(t.c.organization_id==oid,t.c.id==ident)
    row=one(t,*filters,lock=True)
    if row is None:raise NotFoundError('Grant unavailable')
    if row['revoked_at'] is None:
        db.session.execute(t.update().where(*filters).values(revoked_at=utcnow(),revoked_by=user.id))
        audit(oid,user,kind+'_grant_revoked',ident)
    return serial(one(t,*filters))

def buyer_authority(oid,data):
    """Check in the caller's transaction, no commitment/reservation/payment."""
    exact(data,('grant_id','action','currency','amount_minor'))
    user,member,cid=tenant(oid);ident=uuid(data['grant_id'])
    action=choice(data['action'],ACTIONS);currency=choice(data['currency'],CURRENCIES);amount=integer(data['amount_minor'])
    t=table('buyer_grants')
    g=one(t,t.c.organization_id==oid,t.c.id==ident,t.c.user_id==user.id,lock=True)
    if g is None or g['revoked_at'] is not None or utc(g['expires_at'])<=utcnow() or g['user_version']!=user.token_version or g['membership_role']!=member.role or g['clinical_role']!=user.role.value or g['clinic_id']!=cid or g['currency']!=currency or g['action']!=action or amount>g['maximum_minor']:deny()
    region,site=active_region(oid,cid)
    if region['version']!=g['region_version'] or (site['version'] if site else None)!=g['site_region_version']:deny()
    audit(oid,user,'buyer_authority_checked',ident)
    return {'authorized_for_review':True,'grant_id':str(ident),'action':action,'currency':currency,'maximum_minor':g['maximum_minor'],'commitment_created':False}

CATEGORIES={'feedback','feature','bug','technical','billing','training','security_safety'}
def ticket_text(v,n):
    v=plain(v,n)
    # A deliberately small, fail-closed obvious secret/export filter, not DLP.
    # No attachments, structured diagnostics or clinical IDs accepted in S1-B.
    if re.search(r'(?i)(authorization:|bearer\s+|password\s*[:=]|api[_ -]?key\s*[:=]|-----BEGIN |<\?xml|patient[_ -]?id\s*[:=]|mrn\s*[:=])',v):raise ValidationError('Remove sensitive data before submitting')
    return v

def submit(oid,data):
    exact(data,('id','category','subject','description','no_patient_data'))
    user,member,cid=tenant(oid)
    category=choice(data['category'],CATEGORIES)
    if cid is None and member.role not in ('organization_admin','billing_admin') and category!='security_safety':deny()
    if cid is None and member.role=='billing_admin' and category not in ('billing','security_safety','technical'):deny()
    if data['no_patient_data'] is not True:raise ValidationError('Confirm no patient data or credentials')
    request_id=uuid(data['id']);t=table('support_tickets')
    vals=dict(organization_id=oid,request_id=request_id,clinic_id=cid,created_by=user.id,category=category,
              subject=ticket_text(data['subject'],160),description=ticket_text(data['description'],2000),confidential=category=='security_safety',status='acknowledged')
    row=one(t,t.c.organization_id==oid,t.c.created_by==user.id,t.c.request_id==request_id,lock=True)
    if row is not None:
        if all(row[k]==v for k,v in vals.items()):return ticket_result(row)
        raise ConflictError('Ticket request identifier already used')
    ident=uuid4()
    db.session.execute(t.insert().values(**vals,id=ident,created_at=utcnow()))
    audit(oid,user,'ticket_acknowledged',ident)
    from app.modules.saas_support import notices
    notices.record(oid,ident,ident,'customer','acknowledge',user.id)
    return ticket_result(one(t,t.c.organization_id==oid,t.c.id==ident))

def ticket_result(row):
    return serial({k:v for k,v in row.items() if k!="request_id"})

def tickets(oid,ident=None,*,provider_mode=False,limit=50,offset=0):
    t=table('support_tickets');conditions=[t.c.organization_id==oid]
    if provider_mode:
        user,roles=provider(oid,{'support_officer','account_manager','incident_officer'})
        if 'incident_officer' not in roles:conditions.append(t.c.confidential.is_(False))
        elif not roles&{'support_officer','account_manager'}:conditions.append(t.c.confidential.is_(True))
    else:
        user,m,cid=tenant(oid)
        # Organization-wide oversight is only for explicit tenant-only org
        # admin sessions; confidential incidents always remain submitter-only.
        if cid is not None:
            conditions.append(t.c.clinic_id==cid)
            if user.role is Role.ADMIN:
                conditions.append(sa.or_(t.c.created_by==user.id,t.c.confidential.is_(False)))
            else:conditions.append(t.c.created_by==user.id)
        elif m.role=='organization_admin':
            conditions.append(sa.or_(t.c.created_by==user.id,t.c.confidential.is_(False)))
        elif m.role=='billing_admin':
            conditions.extend([t.c.clinic_id.is_(None),t.c.created_by==user.id])
        else:conditions.extend([t.c.clinic_id.is_(None),t.c.created_by==user.id,t.c.confidential.is_(True)])
    if ident is not None:
        r=one(t,*conditions,t.c.id==ident)
        if r is None:raise NotFoundError('Ticket unavailable')
        audit(oid,user,'ticket_view',ident);return ticket_result(r)
    limit=integer(limit,100)
    if type(offset) is not int or not 0<=offset<=10000:raise ValidationError('Invalid offset')
    rows=db.session.execute(sa.select(t).where(*conditions).order_by(t.c.created_at.desc(),t.c.id).offset(offset).limit(limit)).mappings().all()
    audit(oid,user,'ticket_list',oid)
    return [ticket_result(r) for r in rows]

# Identifier validation only (ISO identifier snapshot, no commercial approval).
COUNTRIES=frozenset('AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BV BW BY BZ CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY UZ VA VC VE VG VI VN VU WF WS YE YT ZA ZM ZW'.split())
CURRENCIES=frozenset('AED AFN ALL AMD ANG AOA ARS AUD AWG AZN BAM BBD BDT BGN BHD BIF BMD BND BOB BOV BRL BSD BTN BWP BYN BZD CAD CDF CHE CHF CHW CLF CLP CNY COP COU CRC CUC CUP CVE CZK DJF DKK DOP DZD EGP ERN ETB EUR FJD FKP GBP GEL GHS GIP GMD GNF GTQ GYD HKD HNL HRK HTG HUF IDR ILS INR IQD IRR ISK JMD JOD JPY KES KGS KHR KMF KPW KRW KWD KYD KZT LAK LBP LKR LRD LSL LYD MAD MDL MGA MKD MMK MNT MOP MRU MUR MVR MWK MXN MXV MYR MZN NAD NGN NIO NOK NPR NZD OMR PAB PEN PGK PHP PKR PLN PYG QAR RON RSD RUB RWF SAR SBD SCR SDG SEK SGD SHP SLE SLL SOS SRD SSP STN SVC SYP SZL THB TJS TMT TND TOP TRY TTD TWD TZS UAH UGX USD USN UYI UYU UYW UZS VED VES VND VUV WST XAF XAG XAU XBA XBB XBC XBD XCD XDR XOF XPD XPF XPT XSU XUA YER ZAR ZMW ZWL'.split())
