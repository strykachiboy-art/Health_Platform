"""Bounded calendar reporting windows. Pure, no Flask or database dependencies."""
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta, timezone
import re

PRESETS=('today','yesterday','last_7_days','last_30_days','current_month','previous_month','current_year','previous_year','custom')
MIN_DATE=date(2000,1,1)
DAY=timedelta(days=1)
@dataclass(frozen=True)
class Window:
    start: date
    end: date  # exclusive local date
    def wire(self):
        return {'date_from':self.start.isoformat(),'date_to':(self.end-DAY).isoformat(),'days':(self.end-self.start).days}
    def utc(self,zone):
        return tuple(datetime.combine(d,time.min,tzinfo=zone).astimezone(timezone.utc) for d in (self.start,self.end))
    def buckets(self):
        days=(self.end-self.start).days
        step=1 if days<=31 else 7 if days<=93 else 14
        return [Window(self.start+timedelta(days=i),min(self.end,self.start+timedelta(days=i+step))) for i in range(0,days,step)]

def parse_date(value):
    if not isinstance(value,str) or not re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}',value):raise ValueError('Expected YYYY-MM-DD date')
    return date.fromisoformat(value)

def windows(preset,today,date_from=None,date_to=None):
    if preset not in PRESETS:raise ValueError('Unknown historical period preset')
    if preset!='custom' and (date_from is not None or date_to is not None):raise ValueError('Explicit dates require custom preset')
    month=today.replace(day=1);year=today.replace(month=1,day=1)
    if preset=='custom':
        start=parse_date(date_from);last=parse_date(date_to)
    elif preset=='today':start=last=today
    elif preset=='yesterday':start=last=today-DAY
    elif preset=='last_7_days':start,last=today-6*DAY,today
    elif preset=='last_30_days':start,last=today-29*DAY,today
    elif preset=='current_month':start,last=month,today
    elif preset=='previous_month':last=month-DAY;start=last.replace(day=1)
    elif preset=='current_year':start,last=year,today
    else:last=year-DAY;start=last.replace(month=1,day=1)
    if not MIN_DATE<=start<=last<=today or (last-start).days>=366:raise ValueError('Historical date range must be ordered, at most 366 days, and not in the future')
    current=Window(start,last+DAY);prior=Window(start-(current.end-start),start)
    return current,prior
