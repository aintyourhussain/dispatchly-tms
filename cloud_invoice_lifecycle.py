"""B5.6/B6 invoice operations: verified user JWT, agency scoped, no service key."""
from datetime import date, datetime
from typing import Literal
from uuid import UUID
import os
import re
import httpx
from supabase_http import supabase_client
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field
import auth_client

router = APIRouter(prefix='/api/cloud', tags=['Cloud Invoice Lifecycle'])
FINANCE = {'owner','manager','accountant'}
NO_CACHE = {'Cache-Control':'no-store, private','X-Content-Type-Options':'nosniff'}

class PaymentBody(BaseModel):
    model_config = ConfigDict(extra='forbid')
    request_id: UUID
    amount_cents: int = Field(strict=True, gt=0, le=9223372036854775807)
    method: Literal['ach','wire','check','cash','card','other']
    reference: str = Field(max_length=200)
    received_date: date

class VoidBody(BaseModel):
    model_config = ConfigDict(extra='forbid')
    reason: str = Field(min_length=5, max_length=500)

async def rpc(request, invoice_id, name, roles, args=None, *, write=False):
    if os.getenv('DISPATCHLY_AUTH_MODE','local').strip().lower()!='supabase':
        raise HTTPException(404,'Cloud invoice lifecycle unavailable')
    ctx = await auth_client.authorized_agency(request,roles)
    agency = str(UUID(str(ctx['agency']['id'])))
    scheme,_,token = request.headers.get('authorization','').partition(' ')
    if scheme.lower()!='bearer' or not token.strip():
        raise HTTPException(401,'Valid session required')
    url,key=auth_client.supabase_settings()
    payload={'p_agency_id':agency,'p_invoice_id':str(invoice_id),**(args or {})}
    uncertain='Invoice operation result uncertain; refresh invoice list and payment history before retrying' if write else 'Invoice history unavailable'
    try:
        async with supabase_client(30) as client:
            r=await client.post(f"{url.rstrip('/')}/rest/v1/rpc/{name}",json=payload,headers={'apikey':key,'Authorization':f'Bearer {token.strip()}','Accept':'application/json','Content-Type':'application/json','Cache-Control':'no-store'})
    except httpx.RequestError:
        raise HTTPException(503,uncertain) from None
    try: data=r.json()
    except ValueError: data=None
    if r.status_code!=200:
        code=data.get('code') if isinstance(data,dict) else None
        if r.status_code==401: raise HTTPException(401,'Session expired')
        if r.status_code==403 or code=='42501': raise HTTPException(403,'Invoice operation denied')
        if code=='P0002': raise HTTPException(404,'Invoice not found')
        if code=='22023': raise HTTPException(422,'Invalid invoice operation details')
        if code in ('P0001','23505','23514','40001','40P01') or r.status_code==409:
            raise HTTPException(409,'Invoice operation conflicts with current billing rules; refresh and review')
        raise HTTPException(503,uncertain)
    if not isinstance(data,dict) or data.get('id')!=str(invoice_id) or data.get('agency_id')!=agency:
        raise HTTPException(503,uncertain)
    return data

def cents(v):
    if type(v) is not int or not 0<=v<=9223372036854775807: raise ValueError('Invalid cents')
    return v

def check_balance(d):
    fee=cents(d['fee_cents']); paid=d['recorded_payment_cents']; balance=d['outstanding_cents']; status=d['status']
    if paid is None:
        if balance != (0 if status=='void' else None): raise ValueError('Unknown balance mismatch')
    else:
        paid=cents(paid)
        if paid>fee or cents(balance)!=(0 if status=='void' else fee-paid): raise ValueError('Balance mismatch')
        if status=='paid' and paid!=fee: raise ValueError('Paid mismatch')
    if status not in ('draft','issued','paid','void'): raise ValueError('Invalid status')

@router.post('/invoices/{invoice_id}/issue')
async def issue_invoice(invoice_id: UUID,request: Request):
    if await request.body(): raise HTTPException(422,'Issuance does not accept a request body')
    data=await rpc(request,invoice_id,'dispatchly_issue_invoice',FINANCE,write=True)
    try:
        if data['status']!='issued' or not re.fullmatch(r'INV-[0-9]{4}-[0-9]{6}',data['invoice_number']): raise ValueError()
        issued=date.fromisoformat(data['issued_date']); stamp=datetime.fromisoformat(data['issued_at'].replace('Z','+00:00'))
        if stamp.tzinfo is None or int(data['invoice_number'][4:8])!=issued.year: raise ValueError()
        UUID(data['carrier_id']); cents(data['fee_cents']); cents(data['total_gross_cents'])
    except (KeyError,ValueError,TypeError,AttributeError): raise HTTPException(503,'Issuance result uncertain; refresh invoice list before retrying') from None
    return JSONResponse(data,headers=NO_CACHE)

@router.post('/invoices/{invoice_id}/payments')
async def record_payment(invoice_id: UUID,body: PaymentBody,request: Request):
    data=await rpc(request,invoice_id,'dispatchly_record_invoice_payment',FINANCE,{'p_request_id':str(body.request_id),'p_amount_cents':body.amount_cents,'p_method':body.method,'p_reference':body.reference,'p_received_date':body.received_date.isoformat()},write=True)
    try:
        check_balance(data); UUID(data['payment_id'])
        if data['status'] not in ('issued','paid') or data['recorded_payment_cents'] is None: raise ValueError()
    except (KeyError,ValueError,TypeError): raise HTTPException(503,'Payment result uncertain; refresh history before retrying') from None
    return JSONResponse(data,headers=NO_CACHE)

@router.get('/invoices/{invoice_id}/payments')
async def payment_history(invoice_id: UUID,request: Request):
    data=await rpc(request,invoice_id,'dispatchly_invoice_payment_history',FINANCE)
    try:
        check_balance(data); rows=data['payments']; seen=set()
        if not isinstance(rows,list): raise ValueError()
        total=0
        for p in rows:
            if p['agency_id']!=data['agency_id'] or p['invoice_id']!=data['id'] or p['id'] in seen: raise ValueError()
            seen.add(p['id']); total+=cents(p['amount_cents'])
        if total!=(data['recorded_payment_cents'] or 0): raise ValueError()
        issuance=data.get('issuance_event')
        if issuance is not None and (issuance['agency_id']!=data['agency_id'] or issuance['invoice_id']!=data['id']): raise ValueError()
        e=data['void_event']
        if e is not None and (e['agency_id']!=data['agency_id'] or e['invoice_id']!=data['id'] or data['status']!='void'): raise ValueError()
    except (KeyError,ValueError,TypeError,AttributeError): raise HTTPException(503,'Payment history failed integrity checks') from None
    return JSONResponse(data,headers=NO_CACHE)

@router.post('/invoices/{invoice_id}/void')
async def void_invoice(invoice_id: UUID,body: VoidBody,request: Request):
    if len(body.reason.strip())<5: raise HTTPException(422,'Provide a void reason')
    data=await rpc(request,invoice_id,'dispatchly_void_invoice',{'owner','manager'},{'p_reason':body.reason.strip()},write=True)
    if data.get('status')!='void': raise HTTPException(503,'Void result uncertain; refresh invoice list')
    return JSONResponse(data,headers=NO_CACHE)
