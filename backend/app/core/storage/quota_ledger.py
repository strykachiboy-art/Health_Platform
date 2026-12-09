"""STORAGE-01 B3: transaction-bound logical quota ledger, private chat pilot.

Trusted internal service only: no HTTP/admin authority is implied. Caller owns
transaction and authorization. Do not turn on the pilot until the covered
writer population has been reconciled. Physical bytes and backups are separate.
"""
import re
import time
import sqlalchemy as sa

MAX_BYTES = 2**63 - 1
SCOPE = 'private_chat_v1'
CATEGORIES = ('chat_attachment', 'approved_capture')
A = 'clinic_storage_allocations'
E = 'clinic_storage_entries'
H = 'clinic_storage_allocation_history'


class QuotaError(ValueError):
    pass


class CapacityExceeded(QuotaError):
    pass


def register_tables(metadata):
    if A in metadata.tables:
        return tuple(metadata.tables[n] for n in (A, E, H))
    a = sa.Table(A, metadata,
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), primary_key=True, autoincrement=False),
        sa.Column('scope', sa.String(32), nullable=False),
        sa.Column('allocated_bytes', sa.BigInteger, nullable=False),
        sa.Column('used_bytes', sa.BigInteger, nullable=False),
        sa.Column('revision', sa.BigInteger, nullable=False),
        sa.CheckConstraint("scope = 'private_chat_v1'", name='ck_csa_scope'),
        sa.CheckConstraint('allocated_bytes >= 0 AND used_bytes >= 0 AND revision > 0', name='ck_csa_values'))
    e = sa.Table(E, metadata,
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey(A+'.clinic_id'), primary_key=True, autoincrement=False),
        sa.Column('object_id', sa.String(64), primary_key=True),
        sa.Column('category', sa.String(32), nullable=False),
        sa.Column('logical_bytes', sa.BigInteger, nullable=False),
        sa.Column('created_at', sa.BigInteger, nullable=False),
        sa.Column('released_at', sa.BigInteger),
        sa.Column('release_ref', sa.String(64)),
        sa.CheckConstraint("category IN ('chat_attachment','approved_capture')", name='ck_cse_category'),
        sa.CheckConstraint('logical_bytes > 0 AND created_at >= 0', name='ck_cse_size_time'),
        sa.CheckConstraint('(released_at IS NULL AND release_ref IS NULL) OR (released_at IS NOT NULL AND release_ref IS NOT NULL AND released_at >= created_at)', name='ck_cse_release'),
        sa.Index('ix_cse_clinic_category', 'clinic_id', 'category', 'released_at'))
    h = sa.Table(H, metadata,
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey(A+'.clinic_id'), primary_key=True, autoincrement=False),
        sa.Column('revision', sa.BigInteger, primary_key=True, autoincrement=False),
        sa.Column('prior_bytes', sa.BigInteger),
        sa.Column('allocated_bytes', sa.BigInteger, nullable=False),
        sa.Column('allocation_ref', sa.String(64), nullable=False),
        sa.Column('changed_at', sa.BigInteger, nullable=False),
        sa.CheckConstraint('revision > 0 AND allocated_bytes >= 0 AND (prior_bytes IS NULL OR prior_bytes >= 0) AND changed_at >= 0', name='ck_csah_values'))
    return a, e, h


def _int(value, minimum=0):
    if type(value) is not int or not minimum <= value <= MAX_BYTES:
        raise QuotaError('Invalid storage quantity or identity')
    return value


def _ref(value):
    if not isinstance(value, str) or re.fullmatch(r'[0-9a-f]{64}', value) is None:
        raise QuotaError('Invalid opaque storage reference')
    return value


def _category(value):
    if value not in CATEGORIES:
        raise QuotaError('Unsupported pilot storage category')
    return value


class Ledger:
    def __init__(self, session, metadata):
        self.session = session
        self.a, self.e, self.h = register_tables(metadata)

    def _lock(self, clinic_id):
        _int(clinic_id, 1)
        # A write lock is also required on SQLite (FOR UPDATE is a no-op there).
        # PostgreSQL serializes all operations for this allocation row. No
        # external I/O or commit is performed by the ledger itself.
        result = self.session.execute(sa.update(self.a).where(self.a.c.clinic_id == clinic_id)
                                      .values(used_bytes=self.a.c.used_bytes))
        if result.rowcount != 1:
            raise QuotaError('Reviewed storage allocation unavailable')
        return self.session.execute(sa.select(self.a).where(self.a.c.clinic_id == clinic_id)).mappings().one()

    def _entry(self, clinic_id, object_id):
        return self.session.execute(sa.select(self.e).where(self.e.c.clinic_id == clinic_id,
            self.e.c.object_id == object_id)).mappings().one_or_none()

    def open_empty(self, clinic_id, allocated_bytes, allocation_ref):
        """Internal empty-pilot initialization; caller must verify no prior objects.

        No upsert or implicit allocation: duplicate initialization is rejected.
        The application wrapper additionally checks existing chat references.
        """
        _int(clinic_id, 1); _int(allocated_bytes); _ref(allocation_ref)
        if self.session.execute(sa.select(self.a.c.clinic_id).where(self.a.c.clinic_id == clinic_id)).first():
            raise QuotaError('Allocation already initialized')
        self.session.execute(sa.insert(self.a).values(clinic_id=clinic_id, scope=SCOPE,
            allocated_bytes=allocated_bytes, used_bytes=0, revision=1))
        self.session.execute(sa.insert(self.h).values(clinic_id=clinic_id, revision=1,
            prior_bytes=None, allocated_bytes=allocated_bytes, allocation_ref=allocation_ref,
            changed_at=int(time.time())))

    def set_limit(self, clinic_id, allocated_bytes, allocation_ref, expected_revision):
        _int(allocated_bytes); _ref(allocation_ref); _int(expected_revision, 1)
        row = self._lock(clinic_id)
        if row['revision'] != expected_revision or expected_revision == MAX_BYTES:
            raise QuotaError('Storage allocation revision changed')
        revision = expected_revision + 1
        self.session.execute(sa.update(self.a).where(self.a.c.clinic_id == clinic_id).values(
            allocated_bytes=allocated_bytes, revision=revision))
        self.session.execute(sa.insert(self.h).values(clinic_id=clinic_id, revision=revision,
            prior_bytes=row['allocated_bytes'], allocated_bytes=allocated_bytes,
            allocation_ref=allocation_ref, changed_at=int(time.time())))
        return revision

    def require_charge(self, clinic_id, object_id, category, logical_bytes):
        _ref(object_id); _category(category); _int(logical_bytes, 1)
        self._lock(clinic_id)
        row = self._entry(clinic_id, object_id)
        if row is None or row['released_at'] is not None or row['category'] != category or row['logical_bytes'] != logical_bytes:
            raise QuotaError('Storage receipt requires reconciliation')

    def charge(self, clinic_id, object_id, category, logical_bytes):
        """Reserve/account within the caller's upload transaction, before disk write."""
        _ref(object_id); _category(category); _int(logical_bytes, 1)
        row = self._lock(clinic_id)
        existing = self._entry(clinic_id, object_id)
        if existing is not None:
            if existing['released_at'] is not None or existing['category'] != category or existing['logical_bytes'] != logical_bytes:
                raise QuotaError('Storage object identity conflict')
            return False
        # Subtraction avoids signed BIGINT overflow at the boundary.
        if logical_bytes > row['allocated_bytes'] - row['used_bytes']:
            raise CapacityExceeded('Clinic private media allocation exhausted')
        result = self.session.execute(sa.update(self.a).where(self.a.c.clinic_id == clinic_id,
            self.a.c.used_bytes <= self.a.c.allocated_bytes - logical_bytes).values(
            used_bytes=self.a.c.used_bytes + logical_bytes))
        if result.rowcount != 1:
            raise CapacityExceeded('Clinic private media allocation exhausted')
        self.session.execute(sa.insert(self.e).values(clinic_id=clinic_id, object_id=object_id,
            category=category, logical_bytes=logical_bytes, created_at=int(time.time())))
        return True

    def release_reconciled(self, clinic_id, object_id, release_ref):
        """Internal reconciliation primitive, not deletion authorization.

        Caller must verify retired DB reference, retention/legal hold and file
        disposition. Missing files alone must never authorize this operation.
        No automatic cleanup path invokes this method in B3.
        """
        _ref(object_id); _ref(release_ref)
        row = self._lock(clinic_id)
        item = self._entry(clinic_id, object_id)
        if item is None:
            raise QuotaError('Unknown storage object')
        if item['released_at'] is not None:
            if item['release_ref'] != release_ref:
                raise QuotaError('Conflicting storage release receipt')
            return False
        if row['used_bytes'] < item['logical_bytes']:
            raise QuotaError('Storage ledger requires reconciliation')
        self.session.execute(sa.update(self.e).where(self.e.c.clinic_id == clinic_id,
            self.e.c.object_id == object_id).values(released_at=max(int(time.time()), item['created_at']), release_ref=release_ref))
        self.session.execute(sa.update(self.a).where(self.a.c.clinic_id == clinic_id).values(
            used_bytes=self.a.c.used_bytes - item['logical_bytes']))
        return True

    def snapshot(self, clinic_id):
        """Aggregate only; lock makes counter and category totals consistent."""
        row = self._lock(clinic_id)
        totals = dict(self.session.execute(sa.select(self.e.c.category, sa.func.sum(self.e.c.logical_bytes))
            .where(self.e.c.clinic_id == clinic_id, self.e.c.released_at.is_(None)).group_by(self.e.c.category)).all())
        total = sum(int(v) for v in totals.values())
        if total != row['used_bytes']:
            raise QuotaError('Storage ledger requires reconciliation')
        return {'scope': SCOPE, 'clinic_id': clinic_id, 'allocated_bytes': row['allocated_bytes'],
                'used_bytes': total, 'remaining_bytes': max(0, row['allocated_bytes'] - total),
                'overage_bytes': max(0, total - row['allocated_bytes']), 'revision': row['revision'],
                'categories': {c: int(totals.get(c, 0)) for c in CATEGORIES},
                'full_clinic_usage_verified': False}
