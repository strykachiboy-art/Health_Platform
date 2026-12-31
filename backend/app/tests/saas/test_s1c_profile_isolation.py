"""Public-style projection must not enumerate another hospital or patient."""
from uuid import uuid4
import pytest

from app.core.auth.user.services.user_service import issue_auth_tokens
from app.core.enums.role_enums import Role
from app.core.exceptions import NotFoundError
from app.modules.clinic.models.organization_model import HospitalOrganization
from app.modules.profile.services.profile_service import get_public_profile
from app.tests.modules.chat.test_chat_management_boundary import grant


@pytest.fixture
def world(db,make_clinic,make_staff,make_user):
    orgs=[HospitalOrganization(id=uuid4(),name="Profile synthetic "+n) for n in ("A","B")]
    db.session.add_all(orgs);db.session.flush()
    a=make_clinic(organization_id=orgs[0].id)
    a2=make_clinic(organization_id=orgs[0].id)
    b=make_clinic(organization_id=orgs[1].id)
    actor=make_staff(a,role=Role.DOCTOR).user
    own=make_staff(a,role=Role.NURSE).user
    other=make_staff(a2,role=Role.NURSE).user
    foreign=make_staff(b,role=Role.NURSE).user
    patient=make_user(a,role=Role.PATIENT)
    grants=[grant(db,c,u) for c,u in ((a,actor),(a,own),(a2,other),(b,foreign),(a,patient))]
    db.session.commit()
    h={"Authorization":"Bearer "+issue_auth_tokens(actor)["access_token"]}
    return locals()


def test_profile_missing_auth_does_not_enumerate_existing_account(client,world):
    for ident in (world["own"].id,world["patient"].id,999999):
        assert client.get(f"/api/v1/profile/{ident}").status_code==401


def test_minimal_same_clinic_professional_projection_and_self(client,world):
    for user in (world["actor"],world["own"]):
        r=client.get(f"/api/v1/profile/{user.id}",headers=world["h"])
        assert r.status_code==200,r.get_json()
        data=r.get_json()["data"]
        assert data["user"]["id"]==user.id
        assert set(data["user"])=={"id","profile_image_url"}
        assert set(data["staff"])=={"id","user_id","first_name","last_name","specialty","status"}


def test_foreign_site_tenant_patient_and_missing_are_indistinguishable(client,world):
    body=[]
    for ident in (world["other"].id,world["foreign"].id,world["patient"].id,999999):
        r=client.get(f"/api/v1/profile/{ident}",headers=world["h"])
        assert r.status_code==404,r.get_json()
        body.append(r.get_json())
    assert all(x==body[0] for x in body)


def test_revoked_target_no_longer_visible(client,world,db):
    target=world["own"]
    assert client.get(f"/api/v1/profile/{target.id}",headers=world["h"]).status_code==200
    world["grants"][1].is_active=False;db.session.commit()
    assert client.get(f"/api/v1/profile/{target.id}",headers=world["h"]).status_code==404


def test_non_http_profile_requires_explicit_grants(world):
    assert get_public_profile(world["own"].id,actor_user_id=world["actor"].id,clinic_id=world["a"].id).user.id==world["own"].id
    for target,clinic in ((world["foreign"],world["b"].id),(world["other"],world["a2"].id),(world["patient"],world["a"].id)):
        with pytest.raises(NotFoundError,match="Profile unavailable"):
            get_public_profile(target.id,actor_user_id=world["actor"].id,clinic_id=clinic)
