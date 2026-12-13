"""Portable bounded SQL aggregate mechanics; no raw record return."""
from decimal import Decimal
from sqlalchemy import case, func

def _bound(column, instant):
    # Legacy naive timestamps are persisted as UTC; timezone-aware columns
    # retain the UTC offset. Avoid database/session timezone coercion.
    return instant if column.type.timezone else instant.replace(tzinfo=None)

def _range(column, window, zone, now):
    start,end=window.utc(zone);end=min(end,now)
    return (column>=_bound(column,start)) & (column<_bound(column,end))

def _series(session, query, column, current, prior, zone, now, *, amount=None, currency=None):
    cb,pb=current.buckets(),prior.buckets()
    conditions=[_range(column,b,zone,now) for b in cb+pb]
    # One bounded aggregate SQL statement per metric, no per-day round trips.
    value=1 if amount is None else amount
    expressions=[func.coalesce(func.sum(case((cond,value),else_=0)),0) for cond in conditions]
    query=query.with_only_columns(*(([currency] if currency is not None else [])+expressions),maintain_column_froms=True)
    query=query.where(_range(column,prior,zone,now)|_range(column,current,zone,now))
    if currency is not None:query=query.group_by(currency)
    return session.execute(query).all(),cb,pb

def _wire(key,label,source,values,cb,pb,*,currency=None):
    a=list(values[:len(cb)]);b=list(values[len(cb):]);money=currency is not None
    encode=(lambda x:format(Decimal(str(x)),'f')) if money else int
    x,y=sum(a),sum(b)
    return {'key':key,'label':label,'source':source,'kind':'recorded_event','currency':currency,
            'current':encode(x),'previous':encode(y),'difference':encode(x-y),
            'change_percent':None if not y else str(round(Decimal(str(x-y))*100/Decimal(str(y)),2)),
            'current_series':[dict(w.wire(),value=encode(v)) for w,v in zip(cb,a)],
            'previous_series':[dict(w.wire(),value=encode(v)) for w,v in zip(pb,b)]}

