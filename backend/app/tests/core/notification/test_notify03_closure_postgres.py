"""Disposable PostgreSQL only: new revision guard and atomic live hint dedup."""
from pathlib import Path
import importlib.util
import sqlalchemy as sa
import pytest
from alembic.migration import MigrationContext
from alembic.operations import Operations
from app.extensions import db
from app.core.auth.user.models.user_model import UserLoginInstallation
from app.core.enums.role_enums import Role
from app.core.notifications.models.notification_models import Notification
from app.core.notifications.services import business_event_service as events, live_notification_service as live
from app.modules.chat.models.chat_outbox_model import ChatOutbox
from app.tests.modules.chat.test_chat_management_boundary import grant
from app.tests.modules.chat.test_chat_management_postgres import app, race


def test_migration_guard(db,clinic,make_user):
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'n8261129n001_login_installations.py'
    spec=importlib.util.spec_from_file_location('notify03_revision',path)
    rev=importlib.util.module_from_spec(spec);spec.loader.exec_module(rev)
    assert rev.down_revision=='a8261129a001'
    user=make_user(clinic,role=Role.PATIENT);uid=user.id;db.session.commit()
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            rev.downgrade();assert not sa.inspect(conn).has_table('user_login_installations')
            rev.upgrade();assert sa.inspect(conn).has_table('user_login_installations')
    db.session.add(UserLoginInstallation(user_id=uid,installation_digest='a'*64));db.session.commit()
    with db.engine.begin() as conn:
        with Operations.context(MigrationContext.configure(conn)):
            with pytest.raises(RuntimeError,match='destructive downgrade denied'):
                rev.downgrade()
    assert db.session.query(UserLoginInstallation).count()==1


def test_concurrent_live_hint_dedup(app,clinic,make_staff):
    app.config['NOTIFY_01_STAGED_ENABLED']=True
    app.config['NOTIFY_03_LIVE_ENABLED']=True
    staff=make_staff(clinic,role=Role.PHARMACIST);grant(db,clinic,staff.user)
    cid,uid=clinic.id,staff.user_id;db.session.commit()
    def op(i):
        count=len(events.emit('inventory_low_stock',cid,456));db.session.commit();return count
    result=race(app,op)
    assert all(x.error is None for x in result),repr(result)
    assert sorted(x.value for x in result)==[0,1]
    db.session.expire_all()
    row=db.session.query(Notification).filter_by(clinic_id=cid,user_id=uid,reference_type='inventory_low_stock',reference_id=456).one()
    event=db.session.query(ChatOutbox).filter_by(clinic_id=cid,event_type=live.EVENT).one()
    assert event.payload=={'notification_id':row.id}
