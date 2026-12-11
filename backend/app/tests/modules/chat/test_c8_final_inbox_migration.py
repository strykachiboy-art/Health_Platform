"""Exercise only the additive revision on an isolated pre-existing representative table."""
import importlib.util
from pathlib import Path
import sqlalchemy as sa
import pytest
from alembic.migration import MigrationContext
from alembic.operations import Operations


def test_c8_inbox_additive_migration(app, db):
    path=Path(__file__).resolve().parents[4]/'migrations'/'versions'/'c8261211c8_inbox_visibility.py'
    spec=importlib.util.spec_from_file_location('c8_inbox_revision',path)
    rev=importlib.util.module_from_spec(spec);spec.loader.exec_module(rev)
    assert rev.down_revision=='storage20261209b4'
    with db.engine.begin() as conn:
        schema='pg_temp' if conn.dialect.name=='postgresql' else 'temp'
        name='chat_conversation_participants'
        # A temporary table shadows the generated disposable schema table, never a live database.
        conn.execute(sa.text(f'CREATE TEMP TABLE {name} (id INTEGER PRIMARY KEY, marker VARCHAR(30))'))
        try:
            conn.execute(sa.text(f"INSERT INTO {schema}.{name} VALUES (1, 'preserve')"))
            with Operations.context(MigrationContext.configure(conn)):
                rev.upgrade()
                assert tuple(conn.execute(sa.text(f'SELECT id,marker,inbox_hidden_at FROM {schema}.{name}')).one())==(1,'preserve',None)
                with pytest.raises(RuntimeError,match='destructive downgrade denied'):rev.downgrade()
        finally:
            conn.execute(sa.text(f'DROP TABLE {schema}.{name}'))
