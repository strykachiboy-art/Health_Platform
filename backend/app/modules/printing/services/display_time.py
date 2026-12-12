"""Print presentation only. Never rewrite canonical snapshots or UTC ledger fields."""
from datetime import datetime, date, timezone
import re
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

MONTHS='Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec'.split()
ISO=re.compile(r'\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})?\Z')
# Existing hospital_grade.stamp emits this exact grammar. It is already human-readable;
# interpret only explicitly recorded offsets or known UTC database field contracts.
STAMP=re.compile(r'(\d{2}) ([A-Z][a-z]{2}) (\d{4}), (\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,6}))?)? (AM|PM) (UTC[+-]\d{2}:\d{2}|\(offset not recorded\))\Z')
UTC_FIELDS={
 'invoice': {'Created Date'}, 'appointment': {'Scheduled Start','Scheduled End'},
 'lab_order': {'Created At','Sample Collected At'},
 'released_lab_result': {'Verified At','Completed At','Released At'},
 'staged_radiology_copy': {'Released At'},
 'prescription_record': {'Issued At','Expires At'}, 'payment_record': {'Recorded Paid At'},
}
DATE_FIELDS={'Pay Period Start','Pay Period End'}

def zone_for(clinic_id):
    from flask import has_app_context
    if not has_app_context():return None
    from app.extensions import db
    from app.modules.clinic.models.clinic_model import Clinic
    row=db.session.get(Clinic,clinic_id)
    try:
        return ZoneInfo(row.timezone) if row is not None and isinstance(row.timezone,str) else None
    except (ValueError,ZoneInfoNotFoundError):
        return None

def _parse(value):
    if ISO.fullmatch(value):
        try:return datetime.fromisoformat(value)
        except ValueError:return None
    m=STAMP.fullmatch(value)
    if m is None:return None
    d,mo,y,h,minute,sec,frac,ampm,offset=m.groups()
    try:
        if not 1<=int(h)<=12:return None
        hour=int(h)%12+(12 if ampm=='PM' else 0)
        raw=f'{y}-{MONTHS.index(mo)+1:02d}-{d}T{hour:02d}:{minute}:{sec or "00"}'
        if frac:raw+='.'+frac
        if offset.startswith('UTC'):raw+=offset[3:]
        return datetime.fromisoformat(raw)
    except ValueError:return None

def readable(value,zone=None,*,known_utc=False):
    """Exact typed values only; malformed/legacy strings are unchanged, not guessed."""
    if isinstance(value,str):
        if re.fullmatch(r'\d{4}-\d{2}-\d{2}',value):
            try:return readable(date.fromisoformat(value),zone)
            except ValueError:return value
        parsed=_parse(value)
        if parsed is None:return value
        value=parsed
    if isinstance(value,datetime):
        if value.tzinfo is None and known_utc:value=value.replace(tzinfo=timezone.utc)
        if value.tzinfo is not None and zone is not None:value=value.astimezone(zone)
        clock=f'{value.hour%12 or 12}:{value.minute:02d}:{value.second:02d} {"AM" if value.hour<12 else "PM"}'
        offset=value.strftime('%z')
        label='UTC'+offset[:3]+':'+offset[3:] if offset else 'offset not recorded'
        return f'{value.day:02d} {MONTHS[value.month-1]} {value.year}, {clock} ({label})'
    if isinstance(value,date):return f'{value.day:02d} {MONTHS[value.month-1]} {value.year}'
    return value

def field(kind,key,value,zone):
    if key in UTC_FIELDS.get(kind,()):return readable(value,zone,known_utc=True)
    if kind=='payroll' and key in DATE_FIELDS:return readable(value,zone)
    return value
