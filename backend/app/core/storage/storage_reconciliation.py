"""STORAGE-01 B4: bounded, read-only observations. Not a second quota ledger.

Only a trusted synthetic maintenance caller may collect an observation. Writers
must be quiesced; this is not a live, transactional filesystem inventory. No
path, filename, checksum, patient identity or credential is in the receipt.
Unknown categories are never treated as measured zero or billable capacity.
"""
from collections import Counter
from hashlib import sha256
from pathlib import Path
from uuid import UUID, uuid4
import os
import re
import stat
import time

import sqlalchemy as sa
from cryptography.fernet import InvalidToken
from app.core.storage.quota_ledger import register_tables, SCOPE, MAX_BYTES

TABLE = 'clinic_storage_observations'
MAX_ROWS = 512
MAX_DIRECTORY_ENTRIES = 4096
MAX_MEDIA_BYTES = 256 * 1024 * 1024
MAX_ATTACHMENT_BYTES = 25 * 1024 * 1024
HISTORY_LIMIT = 30
HEX = re.compile(r'[0-9a-f]{64}')


def register_observations(md):
    if TABLE in md.tables:
        return md.tables[TABLE]
    return sa.Table(TABLE, md,
        sa.Column('id', sa.String(32), primary_key=True),
        sa.Column('clinic_id', sa.Integer, sa.ForeignKey('clinics.id'), nullable=False),
        sa.Column('organization_id', sa.Uuid, sa.ForeignKey('hospital_organizations.id'), nullable=False),
        sa.Column('observed_at', sa.BigInteger, nullable=False),
        sa.Column('summary', sa.JSON, nullable=False),
        sa.CheckConstraint('length(id) = 32 AND observed_at >= 0', name='ck_cso_identity'),
        sa.Index('ix_cso_scope_time', 'organization_id', 'clinic_id', 'observed_at', 'id'))


def _scope(session, md, clinic_id):
    if type(clinic_id) is not int or clinic_id <= 0:
        raise ValueError('Invalid clinic scope')
    c = md.tables['clinics']
    owner = session.execute(sa.select(c.c.organization_id).where(c.c.id == clinic_id)).scalar_one_or_none()
    if not isinstance(owner, UUID):
        raise ValueError('Clinic storage ownership unavailable')
    return owner


def _bounded(session, query):
    rows = session.execute(query.limit(MAX_ROWS + 1)).mappings().all()
    return rows[:MAX_ROWS], len(rows) > MAX_ROWS


def _nonlink(path):
    """Reject symlinks, Windows reparse points and nonregular data later."""
    info = path.lstat()
    if stat.S_ISLNK(info.st_mode) or getattr(info, 'st_file_attributes', 0) & 0x400:
        raise ValueError('Linked storage refused')
    return info


def _root(raw):
    if raw is None:
        return None
    try:
        p = Path(raw)
        if not p.is_absolute() or '..' in p.parts or p.resolve(strict=True) != p:
            return None
        if not stat.S_ISDIR(_nonlink(p).st_mode):
            return None
        for parent in p.parents:
            _nonlink(parent)
        return p
    except (OSError, ValueError, RuntimeError):
        return None


def _regular(root, path):
    if root is None or not path.is_absolute() or root not in path.parents or '..' in path.parts:
        raise ValueError('Invalid storage location')
    if path.resolve(strict=True) != path:
        raise ValueError('Noncanonical location')
    for parent in path.parents:
        _nonlink(parent)
        if parent == root:
            break
    info = _nonlink(path)
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not 0 <= info.st_size <= MAX_BYTES:
        raise ValueError('Unsupported storage object')
    return info


def _bucket(basis, *, measured=True):
    return {'basis': basis, 'measured_bytes': 0 if measured else None,
            'verified_objects': 0, 'unresolved_references': 0,
            'missing_files': 0, 'invalid_or_conflicting': 0, 'unmatched_files': 0,
            'scan_limited': False, 'root_available': None}


def _failure(bucket, *, missing=False):
    bucket['unresolved_references'] += 1
    bucket['missing_files' if missing else 'invalid_or_conflicting'] += 1


def _orphan_count(root, directory, known, predicate, bucket):
    if root is None:
        return
    try:
        if directory != root:
            if not directory.exists():
                return
            if directory.resolve(strict=True) != directory or not stat.S_ISDIR(_nonlink(directory).st_mode):
                bucket['scan_limited'] = True
                return
        with os.scandir(directory) as entries:
            for index, entry in enumerate(entries):
                if index >= MAX_DIRECTORY_ENTRIES:
                    bucket['scan_limited'] = True
                    break
                if predicate(entry.name) and entry.name not in known:
                    # Count candidate names only. No file read, delete or charge.
                    bucket['unmatched_files'] += 1
    except (OSError, ValueError, RuntimeError):
        bucket['scan_limited'] = True


def _verified_chat(root, cipher, clinic_id, row, budget):
    key, size, checksum = row['storage_key'], row['file_size_bytes'], row['checksum']
    match = re.fullmatch(rf'{clinic_id}/([0-9a-f]{{64}})\.bin', key or '')
    if (root is None or cipher is None or not match or type(size) is not int
            or not 0 < size <= MAX_ATTACHMENT_BYTES or not isinstance(checksum, str) or not HEX.fullmatch(checksum)):
        raise ValueError('Unverified media reference')
    bound = 4 * ((57 + (size // 16 + 1) * 16 + 2) // 3)
    if bound > budget:
        raise OverflowError('Observation budget exhausted')
    path = root / str(clinic_id) / (match.group(1) + '.bin')
    before = _regular(root, path)
    if before.st_size != bound:
        raise ValueError('Encrypted length mismatch')
    with path.open('rb') as stream:
        raw = stream.read(bound + 1)
        opened = os.fstat(stream.fileno())
    after = _regular(root, path)
    if (before.st_dev, before.st_ino, before.st_mtime_ns, before.st_size) != (after.st_dev, after.st_ino, after.st_mtime_ns, after.st_size) or (opened.st_dev, opened.st_ino) != (before.st_dev, before.st_ino):
        raise ValueError('Storage changed during observation')
    if len(raw) != bound:
        raise ValueError('Encrypted length mismatch')
    data = cipher.decrypt(raw)
    if len(data) != size or sha256(data).hexdigest() != checksum:
        raise ValueError('Attachment integrity mismatch')
    return match.group(1), size


def _quota(session, md, clinic_id):
    a, e, _ = register_tables(md)
    row = session.execute(sa.select(a).where(a.c.clinic_id == clinic_id)).mappings().one_or_none()
    entries, limited = _bounded(session, sa.select(e).where(e.c.clinic_id == clinic_id, e.c.released_at.is_(None)).order_by(e.c.object_id))
    if row is None:
        return {'scope': SCOPE, 'status': 'not_allocated', 'allocated_bytes': None,
                'accounted_bytes': None, 'remaining_bytes': None, 'overage_bytes': None,
                'warning_percent': None, 'revision': None, 'receipt_mismatches': None}, {}, limited
    # Aggregate in the database, separately from the bounded file scan.
    total = session.execute(sa.select(sa.func.sum(e.c.logical_bytes)).where(e.c.clinic_id == clinic_id, e.c.released_at.is_(None))).scalar_one()
    total = int(total or 0)
    used, allocation = row['used_bytes'], row['allocated_bytes']
    valid = row['scope'] == SCOPE and total == used and 0 <= used <= MAX_BYTES and 0 <= allocation <= MAX_BYTES
    warning = next((x for x in (100, 90, 75, 50) if used * 100 >= allocation * x), None) if allocation else (100 if used else None)
    quota = {'scope': SCOPE, 'status': 'counter_consistent' if valid else 'counter_mismatch',
             'allocated_bytes': allocation, 'accounted_bytes': used, 'remaining_bytes': max(0, allocation-used) if valid else None,
             'overage_bytes': max(0, used-allocation) if valid else None, 'warning_percent': warning if valid else None,
             'revision': row['revision'], 'receipt_mismatches': None}
    return quota, {r['object_id']:r for r in entries}, limited


def observe(session, md, clinic_id, *, chat_root=None, cipher=None, report_root=None):
    """Internal synthetic measurement primitive. Caller controls quiescence.

    No financial operations, no cleanup, no network I/O, no file writes.
    """
    owner = _scope(session, md, clinic_id)
    t = md.tables
    chat_root, report_root = _root(chat_root), _root(report_root)
    buckets = {name:_bucket(basis, measured=measured) for name,basis,measured in (
        ('chat_attachment','authenticated_plaintext_receipt',True),
        ('approved_capture','authenticated_plaintext_receipt',True),
        ('unclassified_private_media','authenticated_plaintext_without_matching_receipt',True),
        ('private_media_review','reference_anomalies_only',False),
        ('generated_reports','confined_regular_file_length_no_content_digest',True),
        ('clinic_branding','database_blob_digest',True),
        ('organization_branding','organization_shared_not_clinic_billable',False),
        ('profile_images','user_scoped_ownership_unresolved',False),
        ('laboratory_documents','reference_only_no_managed_file_provenance',False),
        ('radiology_pacs','external_archive_not_measured',False),
        ('other_clinical_documents','writer_coverage_unverified',False),
        ('backups','separate_physical_capacity_not_measured',False),
        ('temporary_files','excluded_from_logical_usage',False))}
    review = buckets['private_media_review']; review['root_available'] = chat_root is not None and cipher is not None
    quota, entries, entry_limited = _quota(session, md, clinic_id)
    a,m,c = t['chat_message_attachments'],t['chat_messages'],t['chat_conversations']
    rows, limited = _bounded(session, sa.select(a.c.id,a.c.storage_key,a.c.file_size_bytes,a.c.checksum,
        m.c.clinic_id.label('message_clinic'),c.c.clinic_id.label('conversation_clinic')).select_from(
        a.outerjoin(m,a.c.message_id==m.c.id).outerjoin(c,m.c.conversation_id==c.c.id)).where(a.c.clinic_id==clinic_id).order_by(a.c.id))
    keys=Counter(r['storage_key'] for r in rows);known=set();matched=set();budget=MAX_MEDIA_BYTES
    review['scan_limited']=limited or entry_limited
    for r in rows:
        k=r['storage_key'];match=re.fullmatch(rf'{clinic_id}/([0-9a-f]{{64}})\.bin',k or '')
        if match:known.add(match.group(1)+'.bin')
        if not match or r['message_clinic']!=clinic_id or r['conversation_clinic']!=clinic_id or keys[k]!=1:
            _failure(review);continue
        count=session.scalar(sa.select(sa.func.count()).select_from(a).where(a.c.storage_key==k))
        if count!=1:
            _failure(review);continue
        size=r['file_size_bytes']
        # Charge the observation budget even for corrupted media, not just success.
        cost=4*((57+(size//16+1)*16+2)//3) if type(size) is int and 0<size<=MAX_ATTACHMENT_BYTES else 0
        if cost>budget:
            review['scan_limited']=True;review['unresolved_references']+=1;continue
        budget-=cost
        try:
            key,size=_verified_chat(chat_root,cipher,clinic_id,r,cost)
        except FileNotFoundError:
            _failure(review,missing=True);continue
        except (OSError,ValueError,InvalidToken,OverflowError,RuntimeError):
            _failure(review);continue
        entry=entries.get(key)
        if entry and entry['logical_bytes']==size and entry['category'] in ('chat_attachment','approved_capture'):
            matched.add(key);category=entry['category']
        else:
            category='unclassified_private_media'
        b=buckets[category];b['measured_bytes']+=size;b['verified_objects']+=1
    # A limited scan cannot prove that unseen receipts are mismatched.
    if not review['scan_limited']:
        quota['receipt_mismatches']=len(set(entries)-matched) if review['root_available'] and quota['status']!='not_allocated' else None
        _orphan_count(chat_root,chat_root/str(clinic_id) if chat_root else None,known,
                      lambda n: re.fullmatch(r'[0-9a-f]{64}\.bin',n) is not None,review)
    for category in ('chat_attachment','approved_capture','unclassified_private_media'):
        buckets[category]['root_available']=review['root_available'];buckets[category]['scan_limited']=review['scan_limited']
    if not review['root_available']:
        for category in ('chat_attachment','approved_capture','unclassified_private_media'):
            buckets[category]['measured_bytes']=None
    # Generated reports: only exact server-generated names under the managed root.
    r=t['generated_reports'];b=buckets['generated_reports'];b['root_available']=report_root is not None
    rows,limited=_bounded(session,sa.select(r.c.id,r.c.file_url,r.c.report_type,r.c.report_format).where(r.c.clinic_id==clinic_id,r.c.file_url.is_not(None)).order_by(r.c.id))
    b['scan_limited']=limited;known=set();keys=Counter(x['file_url'] for x in rows)
    for row in rows:
        value=row['file_url'];typ=getattr(row['report_type'],'value',row['report_type']);ext=getattr(row['report_format'],'value',row['report_format'])
        if not isinstance(value,str) or not isinstance(typ,str) or not isinstance(ext,str) or report_root is None:
            _failure(b);continue
        path=Path(value);name=path.name
        if not re.fullmatch(rf'clinic_{clinic_id}_{re.escape(typ)}_[0-9a-f]{{32}}\.{re.escape(ext)}',name) or str(report_root/name)!=value:
            _failure(b);continue
        known.add(name)
        if keys[value]!=1 or session.scalar(sa.select(sa.func.count()).select_from(r).where(r.c.file_url==value))!=1:
            _failure(b);continue
        try:info=_regular(report_root,path)
        except FileNotFoundError:_failure(b,missing=True);continue
        except (OSError,ValueError,RuntimeError):_failure(b);continue
        b['measured_bytes']+=info.st_size;b['verified_objects']+=1
    if report_root is None:b['measured_bytes']=None
    elif not limited:_orphan_count(report_root,report_root,known,lambda n:re.fullmatch(rf'clinic_{clinic_id}_[A-Za-z0-9_]+_[0-9a-f]{{32}}\.[A-Za-z0-9]+',n) is not None,b)
    brand=t['clinic_branding'];b=buckets['clinic_branding']
    row=session.execute(sa.select(brand.c.organization_id,brand.c.logo_png,brand.c.logo_sha256).where(brand.c.clinic_id==clinic_id)).mappings().one_or_none()
    if row is not None:
        data=row['logo_png'];digest=row['logo_sha256']
        if row['organization_id']!=owner:_failure(b)
        elif data is not None or digest is not None:
            if isinstance(data,bytes) and 0<len(data)<=2097152 and sha256(data).hexdigest()==digest:
                b['measured_bytes']=len(data);b['verified_objects']=1
            else:_failure(b)
    # Count only known references; never dereference user, lab or archive URLs.
    org=t['organization_branding'];shared=buckets['organization_branding']
    shared['organization_shared_bytes']=0
    logo=session.execute(sa.select(org.c.logo_png,org.c.logo_sha256).where(org.c.organization_id==owner)).mappings().one_or_none()
    if logo is not None and (logo['logo_png'] is not None or logo['logo_sha256'] is not None):
        raw=logo['logo_png']
        if isinstance(raw,bytes) and 0<len(raw)<=2097152 and sha256(raw).hexdigest()==logo['logo_sha256']:
            shared['organization_shared_bytes']=len(raw);shared['verified_objects']=1
        else:
            shared['organization_shared_bytes']=None;_failure(shared)
    u=t['users'];buckets['profile_images']['unresolved_references']=session.scalar(sa.select(sa.func.count()).select_from(u).where(u.c.clinic_id==clinic_id,u.c.profile_image_storage_key.is_not(None)))
    lo,li=t['lab_orders'],t['lab_order_items'];buckets['laboratory_documents']['unresolved_references']=session.scalar(sa.select(sa.func.count()).select_from(li.join(lo,li.c.order_id==lo.c.id)).where(lo.c.clinic_id==clinic_id,li.c.result_file_url.is_not(None)))
    ra,rx,io=t['radiology_study_associations'],t['radiology_exams'],t['imaging_orders'];buckets['radiology_pacs']['unresolved_references']=session.scalar(sa.select(sa.func.count()).select_from(ra.join(rx,ra.c.exam_id==rx.c.id).join(io,rx.c.imaging_order_id==io.c.id)).where(io.c.clinic_id==clinic_id))
    # Only a lower bound; not the billable usage or physical device usage.
    return {'schema_version':1,'clinic_id':clinic_id,'scope':'partial_clinic_observation_v1',
        'full_clinic_usage_verified':False,'commercial_enforcement_ready':False,
        'known_measured_bytes':sum(x['measured_bytes'] for x in buckets.values() if x['measured_bytes'] is not None),
        'categories':buckets,'pilot_quota':quota}


def record(session, md, clinic_id, *, quiescent=False, **sources):
    if quiescent is not True:
        raise ValueError('Quiesced synthetic storage required')
    owner=_scope(session,md,clinic_id);summary=observe(session,md,clinic_id,**sources)
    table=register_observations(md);stamp=int(time.time());ident=uuid4().hex
    session.execute(sa.insert(table).values(id=ident,clinic_id=clinic_id,organization_id=owner,observed_at=stamp,summary=summary))
    return {'observed_at':stamp, 'observation_id':ident, **summary}


def history(session,md,clinic_id):
    owner=_scope(session,md,clinic_id);table=register_observations(md)
    rows=session.execute(sa.select(table.c.id,table.c.observed_at,table.c.summary).where(table.c.clinic_id==clinic_id,table.c.organization_id==owner).order_by(table.c.observed_at.desc(),table.c.id.desc()).limit(HISTORY_LIMIT)).mappings().all()
    return {'clinic_id':clinic_id,'status':'historical_partial' if rows else 'not_measured',
            'full_clinic_usage_verified':False,'commercial_enforcement_ready':False,
            'observations':[{'observation_id':r['id'],'observed_at':r['observed_at'],**r['summary']} for r in rows]}

def history_range(session, md, clinic_id, start, end):
    """Bounded read of existing observations; never collect or reconstruct history."""
    if type(start) is not int or type(end) is not int or start>=end or end-start>367*86400:
        raise ValueError('Invalid observation range')
    owner=_scope(session,md,clinic_id);table=register_observations(md)
    rows=session.execute(sa.select(table.c.id,table.c.observed_at,table.c.summary).where(
        table.c.clinic_id==clinic_id,table.c.organization_id==owner,
        table.c.observed_at>=start,table.c.observed_at<end).order_by(
        table.c.observed_at.desc(),table.c.id.desc()).limit(HISTORY_LIMIT+1)).mappings().all()
    return {'status':'historical_partial' if rows else 'not_measured',
            'truncated':len(rows)>HISTORY_LIMIT,
            'observations':[{'observation_id':r['id'],'observed_at':r['observed_at'],**r['summary']} for r in rows[:HISTORY_LIMIT]]}
