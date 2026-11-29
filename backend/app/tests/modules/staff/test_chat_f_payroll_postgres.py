"""Disposable PostgreSQL migration and row-lock proof, not production migration."""
from pathlib import Path
import importlib.util
from decimal import Decimal
import sqlalchemy as sa
from alembic.migration import MigrationContext
from alembic.operations import Operations
import pytest
from app.tests.modules.chat.test_chat_management_postgres import app,race
from app.tests.modules.chat.test_chat_management_boundary import grant
from app.tests.modules.staff.test_chat_f_payroll_completion import legacy
from app.core.enums.role_enums import Role
from app.core.exceptions import ConflictError
from app.modules.staff.models.staff_model import PayrollRecord
from app.modules.staff.services import staff_service as svc


def test_payroll_currency_pg_migration_roundtrip(db,clinic,make_staff):
    p=make_staff(clinic,role=Role.DOCTOR);r=legacy(db,p);rid=r.id;db.session.commit()
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'c8261128c005_payroll_currency.py'
    spec=importlib.util.spec_from_file_location('payroll_currency_pg',path);mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)
    successor=path.with_name('cur0120261129_payroll_catalogue.py')
    child_spec=importlib.util.spec_from_file_location('cur01b1_pg',successor);child=importlib.util.module_from_spec(child_spec);child_spec.loader.exec_module(child)
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            child.downgrade()
            mod.downgrade();assert 'currency' not in {x['name'] for x in sa.inspect(conn).get_columns('payroll_records')}
            mod.upgrade();row=conn.execute(sa.text('select net_pay,currency from payroll_records where id=:id'),{'id':rid}).one();assert tuple(row)==(Decimal('103.00'),None)
            conn.execute(sa.text("update payroll_records set currency='USD' where id=:id"),{'id':rid})
            with pytest.raises(RuntimeError,match='Cannot downgrade'):mod.downgrade()
            child.upgrade()
    db.session.expire_all();assert db.session.get(PayrollRecord,rid).currency=='USD'


def test_competing_legacy_annotations_only_one_wins(app,db,clinic,make_staff):
    admin=make_staff(clinic,role=Role.ADMIN);p=make_staff(clinic,role=Role.DOCTOR);grant(db,clinic,admin.user);db.session.commit()
    r=legacy(db,p);cid,rid,uid=clinic.id,r.id,admin.user_id;db.session.commit()
    out=race(app,lambda i:svc.annotate_legacy_payroll_currency(clinic_id=cid,record_id=rid,actor_user_id=uid,currency=['NGN','USD'][i],reason='Verified original salary contract').currency)
    assert sum(x.error is None for x in out)==1 and sum(isinstance(x.error,ConflictError) for x in out)==1,repr(out)
    db.session.expire_all();assert db.session.get(PayrollRecord,rid).currency==next(x.value for x in out if x.error is None)
