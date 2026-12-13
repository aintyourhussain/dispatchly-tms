"""Offline endpoint contracts; actual role and entitlement enforcement is in PostgreSQL."""
import os,sys,json
from pathlib import Path
from unittest.mock import patch
from datetime import datetime,timezone,timedelta
import httpx
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import auth_client,cloud_platform
A='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'; U='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
state={'admin':False,'mode':'ok'}; calls=[]
async def get(path,token,params=None):
    assert path=='/auth/v1/user'
    if token!='mock-token':raise HTTPException(401,'Invalid JWT')
    return {'id':U}
def handler(req):
    calls.append(req);body=json.loads(req.content);name=req.url.path.split('/')[-1]
    assert req.headers['authorization']=='Bearer mock-token' and req.headers['apikey']=='qa-public'
    if name=='dispatchly_platform_context':
        if state['mode']=='missing':return httpx.Response(404,json={'code':'PGRST202','message':'private upstream schema detail'})
        if state['mode']=='db_missing':return httpx.Response(400,json={'code':'42703','message':'private upstream schema detail'})
        return httpx.Response(200,json={'platform_admin':state['admin'],'memberships':[]})
    if not state['admin']:return httpx.Response(403,json={'code':'42501','message':'private upstream'})
    if name=='dispatchly_platform_search_agencies':
        if state['mode']=='missing':return httpx.Response(404,json={'code':'PGRST202','message':'private upstream schema detail'})
        assert body=={'p_search':'owner@example.invalid','p_review':'pending','p_after':A}
        return httpx.Response(200,json={'rows':[],'next_cursor':None,'summary':{'agencies':1}})
    if state['mode']=='stale':return httpx.Response(400,json={'code':'P0001'})
    if name=='dispatchly_platform_change':assert body['p_agency_id']==A and body['p_revision']==0 and body['p_action'] in ('approve','activate_subscription')
    if name=='dispatchly_platform_list':
        assert body=={'p_after':None} or body=={'p_after':A}
        return httpx.Response(200,json={'rows':[],'summary':{'agencies':1}})
    return httpx.Response(200,json={'ok':True})
real=httpx.AsyncClient
def mock(*a,**kw):return real(*a,transport=httpx.MockTransport(handler),**kw)
app=FastAPI();app.include_router(cloud_platform.router);p='/api/cloud/platform';h={'Authorization':'Bearer mock-token'};url=f'{p}/agencies/{A}/change';body={'action':'approve','reason':'QA approved','revision':0}
with patch.dict(os.environ,{'DISPATCHLY_AUTH_MODE':'supabase'}),patch.object(auth_client,'_supabase_get',side_effect=get),patch.object(auth_client,'supabase_settings',return_value=('https://example.supabase.co','qa-public')),patch.object(httpx,'AsyncClient',side_effect=mock),TestClient(app) as c:
    assert c.get(p+'/context').status_code==401
    assert c.get(p+'/context',headers=h).json()=={'platform_admin':False,'memberships':[],'user_id':U,'email':None}
    state['mode']='missing';before=len(calls)
    missing=c.get(p+'/context',headers=h)
    assert missing.status_code==503 and missing.json()=={'detail':'Workspace setup incomplete. Contact the platform administrator.'}
    assert len(calls)==before+1 and 'private upstream' not in missing.text
    state['mode']='db_missing'
    database=c.get(p+'/context',headers=h)
    assert database.status_code==503 and database.json()=={'detail':{'code':'workspace_database_unavailable'}}
    state['mode']='ok'
    for path in ['/agencies',f'/agencies/{A}/history','/plans']:
        r=c.get(p+path,headers=h);assert r.status_code==403 and 'private upstream' not in r.text
    assert c.post(url,json=body,headers=h).status_code==403
    search_path=p+'/agency-search'
    search={'query':'  owner@example.invalid  ','review_status':'pending','after':A}
    assert c.post(search_path,json=search).status_code==401
    assert c.post(search_path,json=search,headers=h).status_code==403
    plan={'name':'Standard','monthly_cents':4900,'enabled':True};receipt={'reference':'QA-REF','amount_cents':4900,'received_date':datetime.now(timezone.utc).date().isoformat()}
    assert c.post(p+'/plans',json=plan,headers=h).status_code==403
    assert c.post(p+f'/agencies/{A}/receipts',json=receipt,headers=h).status_code==403
    state['admin']=True
    assert c.get(p+'/context',headers=h).json()['platform_admin'] is True
    assert c.get(p+'/agencies',headers=h).status_code==200
    assert c.get(p+'/agencies?after='+A,headers=h).status_code==200
    assert c.post(search_path,json=search,headers=h).json()=={'rows':[],'next_cursor':None,'summary':{'agencies':1}}
    for invalid_search in [{**search,'review_status':'all'},{**search,'after':'bad'},{**search,'query':'x'*255},{**search,'role':'admin'}]:
        assert c.post(search_path,json=invalid_search,headers=h).status_code==422
    state['mode']='missing'
    result=c.post(search_path,json=search,headers=h)
    assert result.status_code==503 and result.json()['detail']=={'code':'platform_agency_search_setup_incomplete'}
    assert c.post(search_path,json={},headers=h).json()=={'rows':[],'summary':{'agencies':1},'next_cursor':None}
    assert 'private upstream' not in result.text
    state['mode']='ok'
    assert c.get(p+f'/agencies/{A}/history',headers=h).status_code==200
    assert c.post(url,json=body,headers=h).status_code==200
    assert c.post(url,json={**body,'platform_admin':True},headers=h).status_code==422
    assert c.post(url,json={**body,'monthly_cents':1},headers=h).status_code==422
    renewal={**body,'action':'activate_subscription','plan':'Standard','monthly_cents':4900,'access_until':(datetime.now(timezone.utc)+timedelta(days=30)).isoformat()}
    assert c.post(url,json=renewal,headers=h).status_code==200
    assert c.get(p+'/plans',headers=h).status_code==200
    assert c.post(p+'/plans',json=plan,headers=h).status_code==200
    assert c.post(p+'/plans',json={**plan,'id':A},headers=h).status_code==422
    assert c.post(p+'/plans',json={**plan,'id':A,'revision':1},headers=h).status_code==200
    assert c.post(p+f'/agencies/{A}/receipts',json=receipt,headers=h).status_code==200
    assert c.post(p+f'/agencies/{A}/receipts',json={**receipt,'amount_cents':0},headers=h).status_code==422
    assert c.post(p+f'/agencies/{A}/receipts',json={**receipt,'received_date':'2099-01-01'},headers=h).status_code==422
    assert c.post(p+f'/agencies/{A}/receipts',json={**receipt,'agency_id':A},headers=h).status_code==422
    for invalid in [{**renewal,'monthly_cents':-1},{**renewal,'monthly_cents':True},{**renewal,'access_until':'2020-01-01T00:00:00Z'},{**renewal,'access_until':'2099-01-01T00:00:00'},{**renewal,'action':'set_trial'}]:assert c.post(url,json=invalid,headers=h).status_code==422,invalid
    state['mode']='stale';assert c.post(url,json=body,headers=h).status_code==409
    with patch.dict(os.environ,{'DISPATCHLY_AUTH_MODE':'local'}):assert c.get(p+'/context',headers=h).status_code==404
print('PASS: platform API JWT, independent RPC permission denial, pagination, strict input, subscription validation, stale revision and local-mode isolation (mocked)')
