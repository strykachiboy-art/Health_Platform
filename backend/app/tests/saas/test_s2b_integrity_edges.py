"""Actual route boundary and patient-billing isolation, synthetic fixtures."""
import sqlalchemy as sa
from app.modules.billing.models.billing_model import Invoice,Payment,PaymentWebhookEvent
from app.modules.clinic.models.clinic_model import Clinic
from app.tests.saas.test_s1b_control_authority import world,token
from app.tests.saas.test_s2a_catalog_policy import configured
from app.tests.saas.test_s2b_commercial_commitments import live,pending,good,event,event_payload,fulfill,count,info

def test_staged_legacy_http_expansion_guards_and_root_authority(app,client,db,live):
    w,p,b,d=live;oid=w['a'].id
    admin=token(app,w['admin'],oid,w['ca'].id)
    platform=token(app,w['owner'])
    r=client.post(f"/api/v1/clinics/{w['ca'].id}/branches",headers=admin,json={'name':'Unpaid branch'})
    assert r.status_code==409,r.json
    r=client.post('/api/v1/clinics',headers=platform,json={'name':'Unpaid branch','parent_clinic_id':w['ca'].id})
    assert r.status_code==409,r.json
    r=client.post('/api/v1/clinics',headers=admin,json={'name':'Disallowed root'})
    assert r.status_code==403,r.json
    r=client.post('/api/v1/clinics',headers=platform,json={'name':'Synthetic bootstrap root'})
    assert r.status_code==201,r.json
    new=db.session.get(Clinic,r.json['data']['id'])
    assert new.organization_id!=oid and new.parent_clinic_id is None
    assert count(db,oid)==2

def test_saas_fulfillment_never_writes_patient_billing(app,client,db,pending):
    w,p,b,d,q,g,c=pending
    def snapshot():
        return [db.session.scalar(sa.select(sa.func.count()).select_from(model)) for model in (Invoice,Payment,PaymentWebhookEvent)]
    before=snapshot()
    good(event(client,event_payload(w,q,c)))
    assert info(good(fulfill(client,app,w,q)))['status']=='fulfilled'
    assert snapshot()==before
