"""Genuine separate PostgreSQL connections for idempotency and capacity."""
from app.tests.saas.test_s1b_control_authority import world,rows
from app.tests.saas.test_s3a_support import case,assign
from app.tests.saas.test_s3b_support_media import protected,h,path,payload
from app.tests.saas.test_s2b_commercial_commitments import good
from app.tests.saas.test_s2b_postgres_payment_races import race
from app.modules.saas_support import media


def test_postgres_duplicate_attachment_and_notice_once(app,client,db,protected):
    c,_=protected;good(assign(client,app,c),201);head=h(app,c);target=path(c);data=payload()
    def run(cli):return cli.post(target,headers=head,json=data)
    a,b=race(app,db,run,run)
    assert a[1]==b[1]==201 and a[2]==b[2]
    assert len(rows(db,'support_attachments'))==1
    assert len([r for r in rows(db,'control_audit') if r['event']=='support_attachment_added'])==1
    assert len(rows(db,'support_notices'))==3 # assignment customer/provider, one attachment provider


def test_postgres_competing_capacity_no_overcommit(app,client,db,protected,monkeypatch):
    c,_=protected;monkeypatch.setattr(media,'MAX_TICKET_COUNT',1);head=h(app,c);target=path(c);a=payload(b'One');b=payload(b'Two')
    out=race(app,db,lambda cli:cli.post(target,headers=head,json=a),lambda cli:cli.post(target,headers=head,json=b))
    assert sorted(x[1] for x in out)==[201,409] and len(rows(db,'support_attachments'))==1
