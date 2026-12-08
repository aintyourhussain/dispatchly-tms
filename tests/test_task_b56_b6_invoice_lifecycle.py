"""Offline mock contract + PDF tests for B56/B6. No live requests."""
import os,sys,io,json
from pathlib import Path
from unittest.mock import patch
import httpx
from fastapi import FastAPI,HTTPException
from fastapi.testclient import TestClient
from pypdf import PdfReader
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import auth_client,cloud_invoice_lifecycle as life,cloud_invoice_pdf as pdf
A='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'; B='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'; C='cccccccc-cccc-4ccc-8ccc-cccccccccccc'; I='dddddddd-dddd-4ddd-8ddd-dddddddddddd'; P='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'; R='ffffffff-ffff-4fff-8fff-ffffffffffff'
H={'Authorization':'Bearer qa','X-Agency-ID':A}; root='/api/cloud/invoices/'+I
role='owner'; fault=None; calls=[]; status='issued'; amount=6000
async def authorize(request,roles):
 if request.headers.get('authorization')!='Bearer qa': raise HTTPException(401)
 if request.headers.get('x-agency-id')!=A or role not in roles: raise HTTPException(403)
 return {'agency':{'id':A,'role':role}}
def mock(req):
 calls.append(req); assert req.method=='POST'; assert req.headers['Authorization']=='Bearer qa' and req.headers['apikey']=='qa-public'
 body=json.loads(req.content); assert body['p_agency_id']==A and body['p_invoice_id']==I
 if fault=='network': raise httpx.ConnectError('QA',request=req)
 if fault=='conflict': return httpx.Response(400,json={'code':'P0001'})
 if fault=='missing': return httpx.Response(400,json={'code':'P0002'})
 data={'id':I,'agency_id':B if fault=='identity' else A,'status':status,'fee_cents':12000,'recorded_payment_cents':amount,'outstanding_cents':12000-amount}
 if req.url.path.endswith('/dispatchly_issue_invoice'):
  assert set(body)=={'p_agency_id','p_invoice_id'}
  data.update(status='issued',carrier_id=C,invoice_number='INV-2026-000001',issued_at='2026-11-24T00:00:00+00:00',issued_date='2026-11-24',total_gross_cents=200000)
 elif req.url.path.endswith('/dispatchly_record_invoice_payment'):
  assert body['p_request_id']==R and body['p_amount_cents']==6000 and body['p_method']=='ach'
  data['payment_id']=P
 elif req.url.path.endswith('/dispatchly_invoice_payment_history'):
  data.update(payments=[{'id':P,'invoice_id':I,'agency_id':A,'amount_cents':amount if fault!='bad-history' else 1}],void_event=None)
 elif req.url.path.endswith('/dispatchly_void_invoice'):
  assert body['p_reason']=='QA cancellation'; data.update(status='void')
 else: raise AssertionError(req.url)
 if fault=='bad-balance': data['outstanding_cents']=1
 return httpx.Response(200,json=data)
app=FastAPI();app.include_router(life.router)
real=httpx.AsyncClient
body={'request_id':R,'amount_cents':6000,'method':'ach','reference':'QA','received_date':'2026-11-24'}
with patch.dict(os.environ,{'DISPATCHLY_AUTH_MODE':'supabase'}),patch.object(auth_client,'authorized_agency',side_effect=authorize),patch.object(auth_client,'supabase_settings',return_value=('https://qa.supabase.co','qa-public')),patch.object(httpx,'AsyncClient',side_effect=lambda *a,**k:real(*a,transport=httpx.MockTransport(mock),**k)),TestClient(app) as cl:
 assert cl.post(root+'/issue',headers=H).json()['invoice_number']=='INV-2026-000001'
 assert cl.post(root+'/issue',headers=H,json={'fee_cents':1}).status_code==422
 print('PASS: issuance forwards identity only; no client invoice number or price')
 for role in ('owner','manager','accountant'):
  assert cl.post(root+'/issue',headers=H).status_code==200
  assert cl.get(root+'/payments',headers=H).status_code==200
 role='dispatcher'; n=len(calls);assert cl.post(root+'/issue',headers=H).status_code==403;assert cl.post(root+'/payments',headers=H,json=body).status_code==403;assert cl.get(root+'/payments',headers=H).status_code==403;assert len(calls)==n
 role='accountant';assert cl.post(root+'/void',headers=H,json={'reason':'QA cancellation'}).status_code==403
 role='owner';assert cl.post(root+'/issue',headers={**H,'X-Agency-ID':B}).status_code==403;assert cl.post(root+'/issue').status_code==401
 print('PASS: finance permissions, owner/manager void restriction, agency/session rejection')
 assert cl.post(root+'/payments',headers=H,json=body).json()['outstanding_cents']==6000
 status='paid';amount=12000;assert cl.post(root+'/payments',headers=H,json=body).json()['status']=='paid'
 for invalid in [0,-1,1.2,'6000',True]: assert cl.post(root+'/payments',headers=H,json={**body,'amount_cents':invalid}).status_code==422
 assert cl.post(root+'/payments',headers=H,json={**body,'agency_id':B}).status_code==422
 print('PASS: partial/full payment contract, strict cents and extra fields')
 status='issued';amount=6000
 assert cl.get(root+'/payments',headers=H).json()['payments'][0]['amount_cents']==6000
 assert cl.post(root+'/void',headers=H,json={'reason':'QA cancellation'}).json()['status']=='void'
 print('PASS: history and void contract')
 for fault,expected in [('network',503),('conflict',409),('missing',404),('identity',503),('bad-balance',503)]:
  assert cl.post(root+'/payments',headers=H,json=body).status_code==expected,(fault,expected)
 fault='bad-history';assert cl.get(root+'/payments',headers=H).status_code==503
 fault=None
 with patch.dict(os.environ,{'DISPATCHLY_AUTH_MODE':'local'}): assert cl.post(root+'/issue',headers=H).status_code==404
 print('PASS: uncertain results, conflicts, invalid responses, history reconciliation, SQLite isolation')
for status in ('draft','issued','paid','void'):
 inv={'id':I,'status':status,'invoice_number':None if status=='draft' else 'INV-2026-000001','issued_date':'2026-11-24','period_start':'2026-11-17','period_end':'2026-11-23','fee_type':'percentage','fee_bps':600,'total_gross_cents':200000,'fee_cents':12000,'recorded_payment_cents':12000 if status=='paid' else 0}
 data={'invoice':inv,'lines':[{'description':'Load QA','gross_cents':200000,'fee_bps':600,'fee_cents':12000,'line_type':'load_fee'}],'agency_name':'QA Agency','carrier_name':'QA Carrier'}
 content=pdf.render_pdf(data); text=' '.join(p.extract_text() for p in PdfReader(io.BytesIO(content)).pages)
 assert '$120.00' in text and '$2,000.00' in text
 if status=='draft': assert 'DRAFT INVOICE' in text
 else: assert 'INV-2026-000001' in text and 'DRAFT' not in text
 if status=='paid': assert 'PAID INVOICE' in text and 'Outstanding: $0.00' in text
 if status=='void': assert 'VOID INVOICE' in text and 'not payable' in text
 print('PASS: PDF '+status)
print('ALL B56/B6 MOCK API AND PDF CHECKS PASSED')
