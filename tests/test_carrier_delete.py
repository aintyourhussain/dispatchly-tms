"""Offline API test of carrier deletion. No live Supabase access."""
import os
import sys
from pathlib import Path
from unittest.mock import patch
import json
import httpx
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import auth_client
import cloud_carrier_write
A='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
B='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
C='cccccccc-cccc-4ccc-8ccc-cccccccccccc'
role='owner'; upstream='ok'; calls=[]
headers={'Authorization':'Bearer qa-token','X-Agency-ID':A}
async def authorize(req,roles):
    assert roles=={'owner','manager'}
    if req.headers.get('authorization')!='Bearer qa-token': raise HTTPException(401,'Missing JWT')
    if req.headers.get('x-agency-id')!=A or role not in roles: raise HTTPException(403,'Forbidden')
    return {'agency':{'id':A,'role':role}}
def handle(req):
    calls.append(req)
    assert req.method=='POST' and req.url.path=='/rest/v1/rpc/dispatchly_delete_unused_carrier'
    assert req.headers['Authorization']=='Bearer qa-token' and req.headers['apikey']=='qa-public'
    assert json.loads(req.content)=={'p_agency_id':A,'p_carrier_id':C}
    if upstream=='linked': return httpx.Response(409,json={'code':'23503'})
    if upstream=='missing': return httpx.Response(400,json={'code':'P0002'})
    if upstream=='denied': return httpx.Response(403,json={'code':'42501'})
    if upstream=='expired': return httpx.Response(401,json={})
    if upstream=='wrong': return httpx.Response(200,json=B)
    if upstream=='network': raise httpx.ConnectError('offline',request=req)
    return httpx.Response(200,json=C)
real=httpx.AsyncClient
app=FastAPI();app.include_router(cloud_carrier_write.router)
path='/api/cloud/carriers/'+C
with patch.dict(os.environ,{'DISPATCHLY_AUTH_MODE':'supabase'}), patch.object(auth_client,'authorized_agency',side_effect=authorize), patch.object(auth_client,'supabase_settings',return_value=('https://example.supabase.co','qa-public')), patch.object(httpx,'AsyncClient',side_effect=lambda *a,**kw:real(*a,transport=httpx.MockTransport(handle),**kw)), TestClient(app) as client:
    for role in ('owner','manager'):
        r=client.delete(path,headers=headers);assert r.status_code==200 and r.json()['id']==C,r.text
    print('PASS: Owner and Manager use agency-scoped deletion RPC')
    n=len(calls)
    for role in ('dispatcher','accountant','viewer'):
        assert client.delete(path,headers=headers).status_code==403
    role='owner'
    assert client.delete(path,headers={**headers,'X-Agency-ID':B}).status_code==403
    assert client.delete(path).status_code==401
    assert client.delete(path+'?agency_id='+B,headers=headers).status_code==422
    assert client.request('DELETE',path,headers=headers,json={'agency_id':B}).status_code==422
    assert len(calls)==n
    print('PASS: Other roles, wrong agency, missing JWT and injected parameters denied before RPC')
    for upstream,code in [('linked',409),('missing',404),('denied',403),('expired',401),('wrong',503),('network',503)]:
        r=client.delete(path,headers=headers);assert r.status_code==code,(upstream,r.status_code,r.text)
    print('PASS: Linked records blocked; missing, permission, expired, inconsistent and uncertain outcomes handled')
    with patch.dict(os.environ,{'DISPATCHLY_AUTH_MODE':'local'}):
        n=len(calls);assert client.delete(path,headers=headers).status_code==404;assert len(calls)==n
    print('PASS: Local SQLite mode isolated')
print('ALL CARRIER DELETION API MOCK TESTS PASSED')
