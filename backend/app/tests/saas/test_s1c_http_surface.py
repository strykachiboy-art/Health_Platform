"""Runtime route census plus adversarial missing/forged JWT boundary sweep.

This measures entry denial, not full object-level policy or clinical readiness.
Feature-disabled routes are reported separately; no public route is invoked.
"""
import ast
import inspect
import json
import os
import re
from pathlib import Path
from uuid import uuid4

import pytest
from flask_jwt_extended import create_access_token, create_refresh_token

from app.extensions import limiter
from app.core.enums.role_enums import Role
from app.modules.clinic.models.organization_model import HospitalOrganization
from app.tests.modules.chat.test_chat_management_boundary import grant


GUARDS = {"role_required", "login_required", "jwt_required",
          "active_staff_required", "emergency_aware_role_required",
          "_win09_role_required", "_surgery_role_required", "_surgery_active_staff"}


def guarded_rules(app):
    parsed={}
    for rule in sorted(app.url_map.iter_rules(),key=lambda r:(r.rule,r.endpoint)):
        if not rule.rule.startswith("/api/v1/"):
            continue
        fn=inspect.unwrap(app.view_functions[rule.endpoint])
        file=inspect.getsourcefile(fn)
        if not file:
            continue
        lineno=inspect.getsourcelines(fn)[1]
        if file not in parsed:
            parsed[file]=ast.parse(Path(file).read_bytes())
        node=next((n for n in ast.walk(parsed[file]) if isinstance(n,ast.FunctionDef)
                   and min([n.lineno]+[d.lineno for d in n.decorator_list])==lineno),None)
        if node is None:
            continue
        names=set()
        for d in node.decorator_list:
            target=d.func if isinstance(d,ast.Call) else d
            name=getattr(target,"id",getattr(target,"attr",None))
            if name=="jwt_required" and isinstance(d,ast.Call) and any(
                k.arg=="optional" and isinstance(k.value,ast.Constant) and k.value.value is True for k in d.keywords):
                continue
            names.add(name)
        if not names&GUARDS:
            continue
        def substitute(match):
            converter=match.group(1) or "string"
            return {"int":"999999999","uuid":"00000000-0000-4000-8000-000000000001",
                    "float":"1.25","string":"s1c-synthetic","path":"s1c-synthetic"}.get(converter,"s1c-synthetic")
        path=re.sub(r"<(?:(\w+)(?:\([^>]*\))?:)?\w+>",substitute,rule.rule)
        for method in sorted(set(rule.methods)-{"HEAD","OPTIONS"}):
            yield rule,method,path


@pytest.fixture
def world(app,db,make_clinic,make_staff,monkeypatch):
    alpha=HospitalOrganization(id=uuid4(),name="S1C sweep alpha")
    beta=HospitalOrganization(id=uuid4(),name="S1C sweep beta")
    db.session.add_all([alpha,beta]);db.session.flush()
    own=make_clinic(organization_id=alpha.id);foreign=make_clinic(organization_id=beta.id)
    actor=make_staff(own,role=Role.ADMIN).user;grant(db,own,actor)
    db.session.commit()
    forged_claims={"role":actor.role.value,"token_version":actor.token_version,
                   "tenant_id":str(beta.id),"clinic_context_id":foreign.id}
    access=create_access_token(identity=str(actor.id),additional_claims=forged_claims)
    refresh=create_refresh_token(identity=str(actor.id),additional_claims=forged_claims)
    # Rate budgets are not authorization. Disable only the test limiter to
    # avoid a 429 masking an accidentally unguarded endpoint in this sweep.
    monkeypatch.setattr(limiter,"enabled",False)
    return access,refresh


@pytest.mark.parametrize("mode",["missing","forged"])
def test_all_declared_guarded_http_methods_deny_invalid_authority(app,client,world,mode):
    results=[]
    adapter=app.url_map.bind("localhost")
    for rule,method,path in guarded_rules(app):
        matched,_=adapter.match(path,method=method,return_rule=True)
        assert matched.endpoint==rule.endpoint,(path,method,rule.endpoint,matched.endpoint)
        token=world[1] if rule.endpoint.endswith(".refresh") else world[0]
        headers={} if mode=="missing" else {"Authorization":"Bearer "+token}
        response=client.open(path,method=method,headers=headers,json={} if method in {"POST","PUT","PATCH","DELETE"} else None)
        results.append({"rule":rule.rule,"endpoint":rule.endpoint,"method":method,
                        "status":response.status_code,"mode":mode,
                        "auth_denial":response.status_code == 401})
    assert len(results)==790
    report=os.environ.get("CSP_S1C_REPORT")
    if report:
        target=Path(report).with_name(Path(report).name+"."+mode+".http_denials.json")
        target.write_text(json.dumps(results,indent=2),encoding="utf-8")
    bad=[r for r in results if r["status"] != 401]
    assert not bad,bad
