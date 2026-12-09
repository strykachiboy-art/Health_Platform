"""Database-scoped staged gateway ownership (not operational activation).

The PostgreSQL session owns a fixed advisory lock for its database. Never return
that session to a pool, reconnect it, or release ownership before native stop.
This is not distributed fencing of a public media plane; operational release
remains held. All cooperating gateway versions must use the same lock.
"""
from __future__ import annotations

import os
import threading

import sqlalchemy as sa

# Two positive int32 keys; fixed namespace shared by all staged owners.
_NAMESPACE = 0x4353504D
_RESOURCE = 0x45444941
_KEYS = {'namespace': _NAMESPACE, 'resource': _RESOURCE}
_ACQUIRE = sa.text('SELECT pg_try_advisory_lock(:namespace, :resource)')
_HEALTH = sa.text('''SELECT pg_backend_pid(), EXISTS (
    SELECT 1 FROM pg_locks WHERE locktype = 'advisory' AND granted
      AND pid = pg_backend_pid() AND mode = 'ExclusiveLock'
      AND database = (SELECT oid FROM pg_database WHERE datname = current_database())
      AND classid = CAST(:namespace AS oid) AND objid = CAST(:resource AS oid)
      AND objsubid = 2)''')


class DatabaseOwnerUnavailable(RuntimeError):
    pass


class PostgresMediaOwner:
    def __init__(self, engine):
        if engine.dialect.name != 'postgresql':
            raise DatabaseOwnerUnavailable('PostgreSQL ownership required')
        self._pid = os.getpid()
        self._lock = threading.RLock()
        self._connection = None
        self._backend_pid = None
        self._lost = False
        connection = engine.connect()
        try:
            # Detach before taking a session-scoped lock. close() physically
            # closes this session rather than returning a locked connection.
            connection.detach()
            connection.exec_driver_sql("SET statement_timeout = '2000ms'")
            if connection.execute(_ACQUIRE, _KEYS).scalar_one() is not True:
                raise DatabaseOwnerUnavailable('Media database already owned')
            self._backend_pid = connection.execute(sa.text('SELECT pg_backend_pid()')).scalar_one()
            connection.commit()
            self._connection = connection
        except BaseException:
            connection.close()
            raise

    def _checked(self):
        if self._pid != os.getpid() or self._lost or self._connection is None:
            raise DatabaseOwnerUnavailable('Media database ownership unavailable')
        c = self._connection
        if c.closed or c.invalidated:
            self._lost = True
            raise DatabaseOwnerUnavailable('Media database ownership lost')
        try:
            pid, held = c.execute(_HEALTH, _KEYS).one()
            if pid != self._backend_pid or held is not True:
                raise DatabaseOwnerUnavailable('Media database ownership lost')
            return c
        except Exception:
            self._lost = True
            raise DatabaseOwnerUnavailable('Media database ownership lost') from None

    def healthy(self):
        with self._lock:
            try:
                self._checked().commit()
                return True
            except Exception:
                self._lost = True
                return False

    def recover(self, table, now):
        """Only the locked database/session can close abandoned attendance.

        Never rewrite closed rows or move a close time before the last observed
        timestamp. Recovery and its ownership check use the same DB session.
        """
        with self._lock:
            c = self._checked()
            try:
                result = c.execute(abandoned_attendance_update(table, now))
                c.commit()
                return result.rowcount
            except Exception:
                self._lost = True
                c.rollback()
                raise

    def release(self):
        """Caller must already have stopped native forwarding."""
        if self._pid != os.getpid():
            raise DatabaseOwnerUnavailable('Foreign media database owner')
        with self._lock:
            c = self._connection
            if c is not None:
                c.close()
                self._connection = None
            self._lost = True


def abandoned_attendance_update(table, now):
    if type(now) is not int or now < 0:
        raise ValueError('Invalid recovery timestamp')
    return table.update().where(table.c.closed_at.is_(None)).values(
        closed_at=sa.case((table.c.last_seen_at > now, table.c.last_seen_at), else_=now),
        close_reason='engine_lost')
