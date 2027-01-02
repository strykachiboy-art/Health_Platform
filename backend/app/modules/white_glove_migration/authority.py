"""Synthetic-only dedicated Flask grant/lease authority.

HTTP dispatch uses an isolated app context, not a copied request or a bypass
of D2A/D2B's request-context prohibition. Actual JWT claims are rechecked
against the current token generation, JTI and locked destination scope.
"""
from dataclasses import dataclass
from datetime import timedelta
from pathlib import Path
from uuid import UUID,uuid4
from flask import current_app,has_request_context
from sqlalchemy import and_,func,select,update
from sqlalchemy.exc import IntegrityError
from app.extensions import db
from app.core.auth.user.models.user_model import User
from app.core.auth.user.services.token_service import is_token_revoked
from app.core.enums.role_enums import Role
from app.core.enums.clinic_enums import ClinicStatus
from app.modules.clinic.models.clinic_model import Clinic
from app.modules.clinic.models.organization_model import TenantMembership,ClinicMembership
from .core_import import (ScopedAuthority,ImportDenied,need,_uuid,_utc,_now,_tables as core_tables,
                         open_session,approve_session,submit_core,receipt,abort_before_cutover)
from .manifest_bridge import _guard_bridge,_run_pipe,_hash
from .domain_validation import FixtureBindings

@dataclass(frozen=True)
class SourceFixture:
    """Server-owned ephemeral fixture registry. Never an HTTP input."""
    directory: Path
    key: str
    bindings: FixtureBindings

@dataclass(frozen=True)
class Principal:
    actor: int
    organization_id: UUID
    clinic_id: int
    generation: int
    claims: dict

def enabled():
    return current_app.testing and current_app.config.get("WG_E2_STAGED_ENABLED") is True

def tables():
    return tuple(db.metadata.tables["wg_e2_"+k] for k in ("grant","event","session"))

def scope_of(p):
    return dict(organization_id=p.organization_id,clinic_id=p.clinic_id)

def match(t,scope,gid):
    return and_(t.c.organization_id==scope["organization_id"],t.c.clinic_id==scope["clinic_id"],t.c.grant_id==gid)

def row(t,scope,gid):
    return db.session.execute(select(t).where(match(t,scope,gid)).with_for_update()).mappings().one_or_none()

def lock_site(scope):
    c=db.session.scalar(select(Clinic).where(Clinic.id==scope["clinic_id"],Clinic.organization_id==scope["organization_id"])
                         .with_for_update().execution_options(populate_existing=True))
    need(c is not None and c.status is ClinicStatus.ACTIVE)

def lock_users(scope,expected):
    # All users, organization and site grants are rechecked under row locks,
    # in a fixed order. Explicit migration permission is separate from role.
    result={}
    for uid,generation in sorted(expected.items()):
        need(type(uid) is int and uid>0)
        u=db.session.scalar(select(User).where(User.id==uid).with_for_update().execution_options(populate_existing=True))
        need(u is not None and u.is_active and u.role is Role.ADMIN and u.clinic_id==scope["clinic_id"]
             and (generation is None or generation==u.token_version))
        t=db.session.scalar(select(TenantMembership).where(TenantMembership.organization_id==scope["organization_id"],TenantMembership.user_id==uid)
                            .with_for_update().execution_options(populate_existing=True))
        g=db.session.scalar(select(ClinicMembership).where(ClinicMembership.organization_id==scope["organization_id"],ClinicMembership.clinic_id==scope["clinic_id"],
                           ClinicMembership.user_id==uid).with_for_update().execution_options(populate_existing=True))
        need(t is not None and t.is_active and t.status=="active" and g is not None and g.is_active
             and g.revoked_at is None and g.role=="admin")
        result[uid]=u.token_version
    return result

def actor_pairs(g):
    return {g[k+"_id"]:g[k+"_generation"] for k in ("owner","reviewer","worker")}

def caller(p,scope):
    need(type(p) is Principal and p.claims.get("sub")==str(p.actor)
         and p.claims.get("role")=="admin" and p.claims.get("token_version")==p.generation
         and p.claims.get("tenant_id")==str(scope["organization_id"]) and p.claims.get("clinic_context_id")==scope["clinic_id"]
         and p.claims.get("type")=="access" and p.claims.get("exp",0)>_now().timestamp()
         and not is_token_revoked(p.claims))

def event(scope,gid,p,action,epoch):
    _,t,_=tables()
    seq=db.session.scalar(select(func.coalesce(func.max(t.c.seq),0)).where(match(t,scope,gid)))+1
    need(seq<=1024)
    db.session.execute(t.insert().values(**scope,grant_id=gid,seq=seq,actor_id=p.actor,
        actor_generation=p.generation,action=action,epoch=epoch,occurred_at=_now()))

def source(scope,source_id,expected=None,read=True):
    _uuid(source_id)
    reg=current_app.config.get("WG_E2_SOURCE_FIXTURES",{})
    need(type(reg) is dict and source_id in reg)
    f=reg[source_id]
    need(type(f) is SourceFixture and f.bindings.organization_id==scope["organization_id"] and f.bindings.clinic_id==scope["clinic_id"])
    _guard_bridge(f.bindings)
    if read:
        proof=_run_pipe(f.directory,f.key)
        values={k:proof[k+"_sha256"] for k in ("manifest","report","review")}
        if expected is not None:need(all(expected[k+"_sha"]==v for k,v in values.items()))
        return f,values
    return f,None

def view(g):
    return dict(grant_id=g["grant_id"],grant_sha=g["grant_sha"],source_id=g["source_id"],state=g["state"],
                epoch=g["epoch"],lease_until=_utc(g["lease_until"]).isoformat() if g["lease_until"] else None,
                expires_at=_utc(g["expires_at"]).isoformat(),production_activation=False,scope="synthetic_core_only")

def current(g):
    need(g["state"]=="approved" and _utc(g["expires_at"])>_now())

def live_lease(g,epoch):
    current(g)
    need(type(epoch) is int and epoch==g["epoch"] and g["lease_until"] is not None and _utc(g["lease_until"])>_now())

def check_core_authority(auth,actor,allowed):
    """Called inside E1 before any mutation; same DB transaction/locks."""
    need(enabled() and not has_request_context())
    scope=dict(organization_id=auth.bindings.organization_id,clinic_id=auth.bindings.clinic_id)
    g=row(tables()[0],scope,auth.grant_id)
    need(g is not None and all((g[k+"_id"],g[k+"_generation"])==getattr(auth,k) for k in ("owner","reviewer","worker")))
    need(auth.intent in ("open","approve","submit","receipt","abort"))
    if auth.intent=="submit":live_lease(g,auth.epoch);need(actor==g["worker_id"])
    elif auth.intent=="receipt":
        need(g["state"] in ("approved","paused","revoked") and (g["state"]!="revoked" or actor!=g["worker_id"]))
    elif auth.intent=="abort":
        need(actor==g["owner_id"] and g["state"] in ("approved","paused","revoked"))
    else:current(g)

def _set(g,scope,**values):
    t=tables()[0];updated=db.session.execute(update(t).where(match(t,scope,g["grant_id"])).values(**values))
    need(updated.rowcount==1)
    return row(t,scope,g["grant_id"])

def _match_session_source(scope,g,sid):
    s=core_tables()[0]
    found=db.session.execute(select(s).where(s.c.organization_id==scope["organization_id"],
        s.c.clinic_id==scope["clinic_id"],s.c.session_id==sid)).mappings().one_or_none()
    need(found is not None and all(found[k]==g[k] for k in
         ("manifest_sha","report_sha","review_sha","owner_id","owner_generation","reviewer_id","reviewer_generation","worker_id","worker_generation")))

def _bound(scope,g,sid):
    _uuid(sid);b=row(tables()[2],scope,g["grant_id"]);need(b is not None and b["session_id"]==sid)
    _match_session_source(scope,g,sid)

def _auth(g,f,intent):
    return ScopedAuthority(f.bindings,
        (g["owner_id"],g["owner_generation"]),(g["reviewer_id"],g["reviewer_generation"]),
        (g["worker_id"],g["worker_generation"]),g["grant_id"],g["epoch"],intent)

def _new(p,scope,data):
    need(set(data)=={"source_id","reviewer_id","worker_id"})
    reviewer=data["reviewer_id"];worker=data["worker_id"]
    need(type(reviewer) is int and type(worker) is int and len({p.actor,reviewer,worker})==3)
    gens=lock_users(scope,{p.actor:p.generation,reviewer:None,worker:None});caller(p,scope)
    f,values=source(scope,data["source_id"])
    now=_now();gid=str(uuid4())
    grant_sha=_hash([str(scope["organization_id"]),scope["clinic_id"],data["source_id"],values,
                     [p.actor,gens[p.actor]],[reviewer,gens[reviewer]],[worker,gens[worker]]])
    grant,_,_=tables()
    db.session.execute(grant.insert().values(**scope,grant_id=gid,source_id=data["source_id"],
        **{k+"_sha":v for k,v in values.items()},grant_sha=grant_sha,owner_id=p.actor,owner_generation=p.generation,
        reviewer_id=reviewer,reviewer_generation=gens[reviewer],worker_id=worker,worker_generation=gens[worker],
        state="requested",epoch=0,created_at=now,expires_at=now+timedelta(minutes=5)))
    event(scope,gid,p,"requested",0)
    return view(row(grant,scope,gid))

def dispatch(p,action,gid=None,sid=None,operation=None,data=None):
    """Execute one explicit command; E2 owns the only final commit."""
    need(enabled() and not has_request_context() and type(p) is Principal)
    scope=scope_of(p);data={} if data is None else data
    try:
        lock_site(scope)
        if action=="new":result=_new(p,scope,data)
        else:
            _uuid(gid);g=row(tables()[0],scope,gid)
            need(g is not None and p.actor in actor_pairs(g))
            lock_users(scope,actor_pairs(g));caller(p,scope)
            need(p.generation==actor_pairs(g)[p.actor])
            if action=="view":
                need(set(data)==set());result=view(g)
            elif action=="approve_grant":
                need(set(data)=={"grant_sha"} and data["grant_sha"]==g["grant_sha"] and p.actor==g["reviewer_id"]
                     and g["state"] in ("requested","approved") and _utc(g["expires_at"])>_now())
                source(scope,g["source_id"],g)
                if g["state"]=="requested":
                    g=_set(g,scope,state="approved");event(scope,gid,p,"approved",g["epoch"])
                result=view(g)
            elif action=="lease":
                need(set(data)=={"expected_epoch"} and type(data["expected_epoch"]) is int
                     and data["expected_epoch"]==g["epoch"] and p.actor==g["worker_id"])
                current(g);source(scope,g["source_id"],g)
                g=_set(g,scope,epoch=g["epoch"]+1,lease_until=min(_now()+timedelta(seconds=120),_utc(g["expires_at"])))
                event(scope,gid,p,"leased",g["epoch"]);result=view(g)
            elif action in ("pause","resume","revoke"):
                need(set(data)=={"expected_epoch"} and type(data["expected_epoch"]) is int and data["expected_epoch"]==g["epoch"]
                     and p.actor in (g["owner_id"],g["reviewer_id"]) and g["state"]!="revoked")
                if action=="pause":current(g);state="paused"
                elif action=="resume":
                    need(g["state"]=="paused" and p.actor==g["owner_id"] and _utc(g["expires_at"])>_now());state="approved"
                else:state="revoked"
                g=_set(g,scope,state=state,epoch=g["epoch"]+1,lease_until=None)
                event(scope,gid,p,action,g["epoch"]);result=view(g)
            elif action=="open":
                need(set(data)==set() and p.actor==g["owner_id"]);current(g)
                f,_=source(scope,g["source_id"],g)
                a=_auth(g,f,"open");result=open_session(a,p.actor,f.directory,f.key)
                _match_session_source(scope,g,result["session_id"])
                b=row(tables()[2],scope,gid)
                if b is None:
                    db.session.execute(tables()[2].insert().values(**scope,grant_id=gid,session_id=result["session_id"],created_at=_now()))
                    event(scope,gid,p,"session_bound",g["epoch"])
                else:need(b["session_id"]==result["session_id"])
            else:
                need(action in ("approve_session","submit","receipt","abort"))
                _bound(scope,g,sid)
                if action=="approve_session":
                    need(set(data)=={"plan_sha"} and p.actor==g["reviewer_id"]);current(g)
                    f,_=source(scope,g["source_id"],g)
                    prior=core_tables()[1];exists=db.session.execute(select(prior.c.session_id).where(prior.c.organization_id==scope["organization_id"],prior.c.clinic_id==scope["clinic_id"],prior.c.session_id==sid)).scalar_one_or_none()
                    result=approve_session(_auth(g,f,"approve"),p.actor,sid,data["plan_sha"],f.directory,f.key)
                    if exists is None:event(scope,gid,p,"session_approved",g["epoch"])
                elif action=="submit":
                    need(set(data)=={"plan_sha","operation_id","epoch"} and p.actor==g["worker_id"]);live_lease(g,data["epoch"])
                    # On replay do not require the source to be alive; E1 returns
                    # only the already immutable receipt. A fresh submit must re-read it.
                    t=core_tables()[2];existing=db.session.execute(select(t.c.session_id).where(t.c.organization_id==scope["organization_id"],t.c.clinic_id==scope["clinic_id"],t.c.session_id==sid)).scalar_one_or_none()
                    f,_=source(scope,g["source_id"],g,read=existing is None)
                    result=submit_core(_auth(g,f,"submit"),p.actor,sid,data["operation_id"],data["plan_sha"],f.directory,f.key)
                    if existing is None:
                        live_lease(g,data["epoch"])
                        event(scope,gid,p,"core_committed",g["epoch"])
                elif action=="receipt":
                    need(set(data)==set())
                    f,_=source(scope,g["source_id"],g,read=False)
                    result=receipt(_auth(g,f,"receipt"),p.actor,sid,operation)
                else:
                    need(set(data)=={"plan_sha","operation_id"} and p.actor==g["owner_id"])
                    f,_=source(scope,g["source_id"],g,read=False)
                    t=core_tables()[2];existing=db.session.execute(select(t.c.session_id).where(t.c.organization_id==scope["organization_id"],t.c.clinic_id==scope["clinic_id"],t.c.session_id==sid)).scalar_one_or_none()
                    result=abort_before_cutover(_auth(g,f,"abort"),p.actor,sid,data["operation_id"],data["plan_sha"])
                    if existing is None:event(scope,gid,p,"session_aborted",g["epoch"])
        # Recheck JTI/token generation while actual grant and user rows are locked.
        caller(p,scope)
        db.session.commit()
        return result
    except IntegrityError:
        db.session.rollback();raise ImportDenied() from None
    except BaseException:
        db.session.rollback();raise
