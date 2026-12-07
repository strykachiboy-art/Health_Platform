"""B2 synthetic HTTP contracts; real memberships and server-issued tokens."""
from datetime import datetime, timedelta, timezone
import pytest
from app.extensions import db
from app.core.enums.role_enums import Role
from app.core.enums.pharmacy_enums import DrugCategory
from app.core.enums.staff_enums import StaffStatus
from app.modules.pharmacy.models.pharmacy_model import Drug, DrugBatch
from app.modules.prescription.models.prescription_model import Prescription, PrescriptionItem
from app.modules.lab.models.lab_model import LabTest, LabOrder, LabOrderItem
from app.modules.inventory.models.inventory_model import InventorySupplier
from app.modules.surgery.models.theatre_model import OperatingTheatre
from app.modules.pharmacy.services import pharmacy_service as pharmacy
from app.core.exceptions import ValidationError

BASE='/api/v1'

@pytest.fixture
def bound(app):
    from app.modules.clinic.models.clinic_model import Clinic
    from app.modules.clinic.models.organization_model import TenantMembership, ClinicMembership
    from app.core.auth.user.services.user_service import issue_auth_tokens
    def headers(user):
        clinic=db.session.get(Clinic,user.clinic_id)
        assert user.is_active and clinic and clinic.organization_id is not None
        t=db.session.execute(db.select(TenantMembership).where(TenantMembership.user_id==user.id,TenantMembership.organization_id==clinic.organization_id)).scalar_one_or_none()
        if t is None:
            t=TenantMembership(user_id=user.id,organization_id=clinic.organization_id,role='member',is_active=True,status='active');db.session.add(t);db.session.flush()
        assert t.is_active and t.status=='active'
        c=db.session.execute(db.select(ClinicMembership).where(ClinicMembership.user_id==user.id,ClinicMembership.clinic_id==clinic.id)).scalar_one_or_none()
        if c is None:
            c=ClinicMembership(user_id=user.id,organization_id=clinic.organization_id,clinic_id=clinic.id,role=user.role.value,is_active=True);db.session.add(c);db.session.flush()
        assert c.is_active and c.revoked_at is None and c.role==user.role.value and c.organization_id==clinic.organization_id
        with app.test_request_context(): token=issue_auth_tokens(user,clinic_context_id=clinic.id)['access_token']
        return {'Authorization':'Bearer '+token}
    return headers

@pytest.fixture
def actors(clinic,make_staff,bound):
    return {role:(s,bound(s.user)) for role in (Role.DOCTOR,Role.PHARMACIST,Role.ADMIN,Role.NURSE,Role.LAB_TECHNICIAN) for s in [make_staff(clinic,role=role)]}

def get(client,path,headers,**params):
    return client.get(BASE+path,headers=headers,query_string=params)

def data(r):
    assert r.status_code==200,r.get_json()
    assert r.headers.get('Cache-Control')=='no-store'
    assert r.json['success'] is True
    return r.json['data']

def ids(r):return [x['id'] for x in data(r)['items']]

def save(*rows):
    db.session.add_all(rows);db.session.flush();return rows

@pytest.fixture
def drugs(clinic,make_clinic):
    return save(Drug(clinic_id=clinic.id,name='Alpha drug',generic_name='Synthetic A',category=DrugCategory.ANTIBIOTIC),
        Drug(clinic_id=clinic.id,name='Zulu% drug',generic_name='Target generic',barcode='B2%000',category=DrugCategory.OTHER),
        Drug(clinic_id=None,name='Global target',category=DrugCategory.OTHER),
        Drug(clinic_id=clinic.id,name='Inactive target',is_active=False),
        Drug(clinic_id=make_clinic().id,name='Foreign target'),
        Drug(clinic_id=clinic.id,name='Review target',category=DrugCategory.CONTROLLED_SUBSTANCE,is_controlled=False))


def test_b2_doctor_catalogue_scope_search_and_paging(client,actors,drugs):
    a,b,g,i,f,c=drugs; h=actors[Role.DOCTOR][1];p='/prescriptions/selection/drugs'
    assert ids(get(client,p,h,q='target generic',per_page=1))==[b.id]
    assert ids(get(client,p,h,q='B2%'))==[b.id]
    assert ids(get(client,p,h,category='antibiotic'))==[a.id]
    for row in (a,b,g):assert ids(get(client,p,h,exact_id=row.id))==[row.id]
    for row in (i,f,c):assert ids(get(client,p,h,exact_id=row.id))==[]
    first=data(get(client,p,h,per_page=1));second=data(get(client,p,h,per_page=1,page=2))
    assert first['has_next'] and first['items'][0]['id']!=second['items'][0]['id']
    assert 'unit_price' not in first['items'][0] and 'quantity_on_hand' not in first['items'][0]


def test_b2_doctor_catalogue_role_boundaries(client,actors,drugs):
    p='/prescriptions/selection/drugs';doctor=actors[Role.DOCTOR][1]
    assert client.get(BASE+p).status_code==401
    for role in (Role.PHARMACIST,Role.ADMIN,Role.NURSE):assert get(client,p,actors[role][1]).status_code==403
    assert get(client,'/pharmacy/selection/drugs',doctor).status_code==403
    assert client.post(BASE+'/pharmacy/drugs',headers=doctor,json={'name':'denied','category':'other'}).status_code==403
    for role in (Role.ADMIN,Role.PHARMACIST):
        rows=data(get(client,'/pharmacy/selection/drugs',actors[role][1],exact_id=drugs[-1].id))['items'];assert rows[0]['classification_review_required'] is True


@pytest.mark.parametrize('params',[{'page':0},{'per_page':51},{'exact_id':2147483648},{'q':'a','exact_id':1},{'category':'bad'},{'clinic_id':1},[('q','a'),('q','b')],{'q':'x'*151}])
def test_b2_strict_query(client,actors,drugs,params):
    h=actors[Role.DOCTOR][1];p=BASE+'/prescriptions/selection/drugs'
    assert client.get(p,headers=h).status_code==200
    assert client.get(p,headers=h,query_string=params).status_code==422


def test_b2_emergency_header_rejected(client,actors):
    h=actors[Role.DOCTOR][1];p='/prescriptions/selection/drugs'
    assert get(client,p,h).status_code==200
    assert get(client,p,{**h,'X-Emergency-Access-ID':'1'}).status_code in (403,422)


def test_b2_controlled_classification_and_registry(client,clinic,actors):
    h=actors[Role.PHARMACIST][1];p=BASE+'/pharmacy/drugs'
    # Persist synthetic actors and genuine memberships before a service rollback.
    db.session.commit()
    drug_count=db.session.query(Drug).count()
    batch_count=db.session.query(DrugBatch).count()
    invalid=client.post(p,headers=h,json={'name':'Synthetic controlled','category':'controlled_substance','is_controlled':False})
    assert invalid.status_code==422,invalid.json
    assert "Controlled substance category requires controlled flag" in str(invalid.json)
    assert db.session.query(Drug).count()==drug_count
    valid=client.post(p,headers=h,json={'name':'Synthetic controlled','category':'controlled_substance','is_controlled':True,'dosage_form':'tablet'})
    assert valid.status_code==201,valid.json
    d=valid.json['data'];assert d['is_controlled'] and d['dosage_form']=='tablet'
    assert db.session.query(Drug).count()==drug_count+1
    rejected=client.patch(p+'/'+str(d['id']),headers=h,json={'is_controlled':False});assert rejected.status_code==422,rejected.json
    assert 'Controlled substance category requires controlled flag' in str(rejected.json)
    assert db.session.get(Drug,d['id']).is_controlled is True
    expiry=(datetime.now(timezone.utc).date()+timedelta(days=100)).isoformat()
    batch=client.post(BASE+'/pharmacy/batches',headers=h,json={'drug_id':d['id'],'batch_number':'B2-REG','quantity_on_hand':7,'expiry_date':expiry,'reorder_level':3})
    assert batch.status_code==201,batch.json
    assert batch.json['data']['quantity_on_hand']==7
    assert client.post(p,headers=h,json={'name':'invalid','reorder_level':10}).status_code==422
    assert client.post(BASE+'/pharmacy/batches',headers=h,json={'drug_id':d['id'],'batch_number':'bad','quantity':7,'expiry_date':expiry}).status_code==422

    assert db.session.query(Drug).count()==drug_count+1
    assert db.session.query(DrugBatch).count()==batch_count+1


def test_b2_supplier_selection(client,clinic,make_clinic,actors):
    a,b,c,d=save(InventorySupplier(clinic_id=clinic.id,name='Local B2'),InventorySupplier(clinic_id=None,name='Shared B2'),InventorySupplier(clinic_id=make_clinic().id,name='Foreign B2'),InventorySupplier(clinic_id=clinic.id,name='Inactive B2',is_active=False))
    p='/pharmacy/selection/suppliers';h=actors[Role.PHARMACIST][1]
    assert set(ids(get(client,p,h,q='B2')))=={a.id,b.id}
    for x in (c,d):assert ids(get(client,p,h,exact_id=x.id))==[]
    assert get(client,p,actors[Role.DOCTOR][1]).status_code==403


@pytest.fixture
def rx_fixture(clinic,make_clinic,make_patient,actors,drugs):
    p1,p2=make_patient(clinic),make_patient(clinic); doctor=actors[Role.DOCTOR][0];a,b,*_=drugs
    r1,r2=save(Prescription(clinic_id=clinic.id,patient_id=p1.id,prescribed_by_id=doctor.id),Prescription(clinic_id=clinic.id,patient_id=p2.id,prescribed_by_id=doctor.id))
    i1,i2,i3=save(PrescriptionItem(prescription_id=r1.id,drug_id=a.id,quantity=6),PrescriptionItem(prescription_id=r1.id,drug_id=b.id,quantity=4),PrescriptionItem(prescription_id=r2.id,drug_id=a.id,quantity=8))
    today=datetime.now(timezone.utc).date();future=today+timedelta(days=90)
    bs=save(DrugBatch(clinic_id=clinic.id,drug_id=a.id,batch_number='ELIGIBLE',quantity_on_hand=8,expiry_date=future),DrugBatch(clinic_id=clinic.id,drug_id=a.id,batch_number='SMALL',quantity_on_hand=2,expiry_date=future),DrugBatch(clinic_id=clinic.id,drug_id=a.id,batch_number='EXPIRED',quantity_on_hand=10,expiry_date=today-timedelta(days=1)),DrugBatch(clinic_id=clinic.id,drug_id=b.id,batch_number='WRONG',quantity_on_hand=20,expiry_date=future),DrugBatch(clinic_id=make_clinic().id,drug_id=a.id,batch_number='FOREIGN',quantity_on_hand=20,expiry_date=future),DrugBatch(clinic_id=clinic.id,drug_id=a.id,batch_number='EMPTY',quantity_on_hand=0,expiry_date=future))
    return p1,p2,r1,r2,i1,i2,i3,bs


def test_b2_prescription_queue_items_and_batches(client,actors,rx_fixture):
    p1,p2,r1,r2,i1,i2,i3,bs=rx_fixture;h=actors[Role.PHARMACIST][1]
    p=f'/pharmacy/selection/patients/{p1.id}/prescriptions'
    assert ids(get(client,p,h))==[r1.id]
    assert ids(get(client,p,h,exact_id=r2.id))==[]
    p=f'/pharmacy/selection/prescriptions/{r1.id}/items'
    assert set(ids(get(client,p,h)))=={i1.id,i2.id}
    assert ids(get(client,p,h,exact_id=i3.id))==[]
    p+=f'/{i1.id}/batches'
    assert set(ids(get(client,p,h)))=={bs[0].id,bs[1].id}
    assert ids(get(client,p,h,minimum_quantity=6))==[bs[0].id]
    assert ids(get(client,p,h,minimum_quantity=7))==[]
    for x in bs[2:]:assert ids(get(client,p,h,exact_id=x.id))==[]
    assert get(client,f'/pharmacy/selection/prescriptions/{r1.id}/items/{i3.id}/batches',h).status_code==404
    assert get(client,p,actors[Role.DOCTOR][1]).status_code==403


def test_b2_lab_catalogue_and_patient_parent(client,clinic,make_clinic,make_patient,actors):
    h=actors[Role.DOCTOR][1];doctor=actors[Role.DOCTOR][0]
    t,u,v=save(LabTest(clinic_id=clinic.id,name='B2% test',code='B2-TEST'),LabTest(clinic_id=make_clinic().id,name='B2 foreign'),LabTest(clinic_id=None,name='B2 global'))
    p='/lab/selection/tests';assert ids(get(client,p,h,q='%'))==[t.id];assert ids(get(client,p,h,exact_id=u.id))==[];assert ids(get(client,p,h,exact_id=v.id))==[v.id]
    a,b=make_patient(clinic),make_patient(clinic)
    o1,o2=save(LabOrder(clinic_id=clinic.id,patient_id=a.id,ordered_by_id=doctor.id,qr_code='B2-QR'),LabOrder(clinic_id=clinic.id,patient_id=b.id,ordered_by_id=doctor.id,qr_code='B2-OTHER'))
    i1,i2=save(LabOrderItem(order_id=o1.id,test_id=t.id),LabOrderItem(order_id=o2.id,test_id=t.id))
    p=f'/lab/selection/patients/{a.id}/orders';assert ids(get(client,p,h,q='B2-QR',status='ordered'))==[o1.id];assert ids(get(client,p,h,exact_id=o2.id))==[]
    p=f'/lab/selection/orders/{o1.id}/items';assert ids(get(client,p,h))==[i1.id];assert ids(get(client,p,h,exact_id=i2.id))==[]
    assert get(client,p,actors[Role.PHARMACIST][1]).status_code==403


def test_b2_ris_and_surgical_case_owner_scope(client,clinic,make_patient,make_staff,bound):
    from app.tests.modules.nursing.test_nursing_service_invariants import _setup_admission,_db_now
    from app.modules.clinical_orders.services import imaging_order_service,procedure_order_service
    from app.modules.radiology.services import ris_service
    from app.modules.surgery.services import surgical_case_service
    patient,nurse,doctor,ward,bed,admission=_setup_admission(clinic=clinic,make_patient=make_patient,make_staff=make_staff)
    h=bound(doctor.user);other=bound(make_staff(clinic,role=Role.DOCTOR).user)
    o=imaging_order_service.create_imaging_order(admission_id=admission.id,clinic_id=clinic.id,actor_staff_id=doctor.id,study_name='Synthetic test',modality='xray',body_site='chest',indication='Synthetic only',priority='routine',scheduled_at=_db_now()+timedelta(days=1))
    exam=ris_service.establish_exam(imaging_order_id=o.id,clinic_id=clinic.id,actor_staff_id=doctor.id)
    p=f'/radiology/selection/patients/{patient.id}/exams';assert ids(get(client,p,h,exact_id=exam['exam_id']))==[exam['exam_id']];assert ids(get(client,p,other))==[]
    proc=procedure_order_service.create_procedure_order(admission_id=admission.id,clinic_id=clinic.id,actor_staff_id=doctor.id,procedure_name='Synthetic procedure',procedure_type='surgical',indication='Synthetic only',consent_required=True)
    case=surgical_case_service.plan_surgical_case(procedure_order_id=proc.id,clinic_id=clinic.id,actor_staff_id=doctor.id)
    p=f'/surgery/selection/patients/{patient.id}/cases';assert ids(get(client,p,h,exact_id=case.id))==[case.id];assert ids(get(client,p,other))==[]


def test_b2_theatre_scope_and_dates(client,clinic,make_clinic,actors):
    a,b,c=save(OperatingTheatre(clinic_id=clinic.id,code='B2-T1',display_name='Local Theatre'),OperatingTheatre(clinic_id=clinic.id,code='B2-T2',display_name='Inactive',is_active=False),OperatingTheatre(clinic_id=make_clinic().id,code='B2-T3',display_name='Foreign'))
    p='/surgery/selection/theatres';h=actors[Role.DOCTOR][1]
    assert ids(get(client,p,h,q='local'))==[a.id]
    for row in (b,c):assert ids(get(client,p,h,exact_id=row.id))==[]
    now=datetime.now(timezone.utc);assert ids(get(client,p,h,starts_at=now.isoformat(),ends_at=(now+timedelta(hours=1)).isoformat()))==[a.id]
    assert get(client,p,h,starts_at='2028-01-01').status_code==422
    assert get(client,p,actors[Role.NURSE][1]).status_code==403


def test_b2_blood_bank_hold_and_supplier_scope(client,app,clinic,make_clinic,actors,monkeypatch):
    from app.modules.blood_bank.models_extra import BloodSupplier
    h=actors[Role.LAB_TECHNICIAN][1];staff=actors[Role.LAB_TECHNICIAN][0]
    p='/blood-bank/selection/suppliers'
    monkeypatch.setitem(app.config,'BLOOD_BANK_INVENTORY_ENABLED',False)
    assert get(client,p,h).status_code==409
    monkeypatch.setitem(app.config,'BLOOD_BANK_INVENTORY_ENABLED',True)
    monkeypatch.setitem(app.config,'BLOOD_BANK_POLICIES',{str(clinic.id):{'approved':True,'version':'synthetic-b2-only','donor_intake_staff_ids':[staff.id]}})
    a,b=save(BloodSupplier(clinic_id=clinic.id,supplier_code='B2-1',name='Synthetic B2',approval_reference='fixture',active=True,created_by_staff_id=staff.id),BloodSupplier(clinic_id=clinic.id,supplier_code='B2-2',name='Inactive B2',approval_reference='fixture',active=False,created_by_staff_id=staff.id))
    assert ids(get(client,p,h,q='B2'))==[a.id];assert ids(get(client,p,h,exact_id=b.id))==[]
    assert ids(get(client,'/blood-bank/selection/donors',h))==[]
    assert ids(get(client,'/blood-bank/selection/units',h))==[]
    assert get(client,'/blood-bank/selection/donors',actors[Role.NURSE][1]).status_code==422


def test_b2_multi_item_prescription_actual_write_and_revalidation(client,clinic,make_patient,actors,drugs):
    from app.modules.consultation.models.consultation_model import Consultation
    doctor,h=actors[Role.DOCTOR];p1,p2=make_patient(clinic),make_patient(clinic);a,b,g,i,f,c=drugs
    c1,c2=save(Consultation(clinic_id=clinic.id,patient_id=p1.id,staff_id=doctor.id),Consultation(clinic_id=clinic.id,patient_id=p2.id,staff_id=doctor.id))
    def item(d):return {'drug_id':d.id,'dosage':'500 mg','frequency':'twice daily','duration':'1 day','quantity':2}
    path=BASE+'/prescriptions'
    body={'patient_id':p1.id,'consultation_id':c1.id,'items':[item(a),item(b)]}
    r=client.post(path,headers=h,json=body);assert r.status_code==201,r.json
    rxs=db.session.execute(db.select(Prescription).where(Prescription.patient_id==p1.id)).scalars().all()
    assert len(rxs)==1 and rxs[0].consultation_id==c1.id and {x.drug_id for x in rxs[0].items}=={a.id,b.id}
    for bad in ({**body,'consultation_id':c2.id},{**body,'items':[item(a),item(a)]},{**body,'items':[item(i)]},{**body,'items':[item(f)]},{**body,'items':[item(c)]}):
        denied=client.post(path,headers=h,json=bad)
        assert denied.status_code in (404,409,422),denied.json
    assert len(db.session.execute(db.select(Prescription).where(Prescription.patient_id==p1.id)).scalars().all())==1
