"""Offline API contract tests; no actual OpenAI/Supabase requests."""
import os,sys,json,copy
from io import BytesIO
from PIL import Image, ImageDraw
from PyPDF2 import PdfWriter
from pathlib import Path
from unittest.mock import patch
import httpx
from fastapi import FastAPI,HTTPException
from fastapi.testclient import TestClient
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import auth_client,cloud_admin,cloud_rate_confirmation as ai
A='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';U='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';C='cccccccc-cccc-4ccc-8ccc-cccccccccccc'
headers={'Authorization':'Bearer mock-token','X-Agency-ID':A}; raw={k:None for k in ai.FIELDS};raw.update(load_number='L-100',origin='Dallas, TX',destination='Atlanta, GA',pickup_date='2026-11-17',delivery_date='2026-11-18',gross_usd='2000.00')
raw['additional_stops']=[]
state={'role':'owner','mode':'ok'};calls=[]
async def authorize(request,roles):
    if request.headers.get('authorization')!='Bearer mock-token':raise HTTPException(401,'Invalid JWT')
    if request.headers.get('x-agency-id')!=A or state['role'] not in roles:raise HTTPException(403,'Denied')
    return {'agency':{'id':A,'role':state['role']},'user_id':U}
async def get(path,token,params=None):
    assert path=='/auth/v1/user'
    if token!='mock-token':raise HTTPException(401,'Invalid JWT')
    return {'id':U,'email':'qa@example.test'}
def handler(req):
    calls.append(req)
    body=json.loads(req.content)
    if req.url.path=='/auth/v1/invite':
        assert req.headers['apikey']=='sb_secret_fixture'
        assert set(body)=={'email','data'} and body['data']['dispatchly_employee_code']=='a'*64
        return httpx.Response(422 if state['mode']=='identity_exists' else 200,json={})
    if req.url.host=='api.groq.com':
        assert req.url.path=='/openai/v1/chat/completions'
        assert req.headers['authorization']=='Bearer gsk_fixture'
        assert body['model']==ai.GROQ_MODEL and body['response_format']=={'type':'json_object'}
        page_count=len(body['messages'][1]['content'])-1
        assert page_count in (1,3)
        assert body['max_completion_tokens']==(4500 if page_count==1 else 1200)
        assert body['messages'][1]['content'][1]['image_url']['url'].startswith('data:image/jpeg;base64,')
        assert 'tools' not in body
        if state['mode']=='groq_limit':
            return httpx.Response(413,json={'error':{'code':'rate_limit_exceeded'}})
        data={**raw} if state['mode']!='bad' else {'load_number':'invalid-schema'}
        return httpx.Response(200,json={'choices':[{'finish_reason':'stop','message':{'content':json.dumps(data)}}]})
    if req.url.host=='api.openai.com':
        assert req.headers['authorization']=='Bearer qa-ai-key' and body['store'] is False
        assert 'tools' not in body and body['text']['format']['strict'] is True
        assert body['input'][1]['content'][1]['type']=='input_file'
        data=copy.copy(raw)
        if state['mode']=='bad': data['gross_usd']='-2.00';data['delivery_date']='2025-01-01'
        if state['mode']=='provider_error':return httpx.Response(500,json={})
        return httpx.Response(200,json={'status':'completed','output':[{'type':'message','content':[{'type':'output_text','text':json.dumps(data)}]}]})
    assert req.headers['authorization']=='Bearer mock-token' and req.headers['apikey']=='qa-public'
    if state['mode']=='conflict':return httpx.Response(400,json={'code':'P0001','message':'private upstream'})
    if req.url.path.endswith('dispatchly_create_agency') or req.url.path.endswith('dispatchly_accept_team_invite'):assert 'p_agency_id' not in body
    else:assert body['p_agency_id']==A
    if req.url.path.endswith('dispatchly_agency_dashboard') and state['mode']=='dashboard_missing':
        return httpx.Response(404,json={'code':'PGRST202','message':'private upstream'})
    return httpx.Response(200,json={'ok':True,'agency_id':A,'code':'a'*64})
real=httpx.AsyncClient
def mock(*a,**kw):return real(*a,transport=httpx.MockTransport(handler),**kw)
app=FastAPI();app.include_router(cloud_admin.router);app.include_router(ai.router)
with patch.dict(os.environ,{'DISPATCHLY_AUTH_MODE':'supabase','DISPATCHLY_AI_PROVIDER':'openai','DISPATCHLY_AI_API_KEY':'qa-ai-key'}),patch.object(auth_client,'authorized_agency',side_effect=authorize),patch.object(auth_client,'_supabase_get',side_effect=get),patch.object(auth_client,'supabase_settings',return_value=('https://example.supabase.co','qa-public')),patch.object(httpx,'AsyncClient',side_effect=mock),TestClient(app) as c:
    for method,path,body in [('post','/onboarding/agency',{'name':'QA Agency'}),('post','/onboarding/accept',{'code':'a'*64}),('get','/settings/team',None),('post','/settings/invites',{'email':'staff@example.test','role':'dispatcher'}),('patch',f'/settings/members/{U}',{'role':'viewer','status':'inactive'}),('put',f'/settings/members/{U}/carrier',{'carrier_id':C,'assigned':True}),('post',f'/settings/invites/{U}/revoke',None),('patch','/settings/agency',{'name':'New Name'})]:
        response=c.request(method,'/api/cloud'+path,headers=headers,**({'json':body} if body is not None else {}));assert response.status_code==200,(path,response.text)
    print('PASS: onboarding and all owner RPC contracts')
    n=len(calls)
    assert c.post('/api/cloud/settings/invites',headers=headers,json={'email':'a@b.test','role':'owner'}).status_code==422
    assert c.post('/api/cloud/onboarding/agency',headers=headers,json={'name':'QA','role':'owner'}).status_code==422
    assert c.get('/api/cloud/settings/team').status_code==401
    assert c.get('/api/cloud/settings/team',headers={**headers,'X-Agency-ID':C}).status_code==403
    state['role']='manager';assert c.get('/api/cloud/settings/team',headers=headers).status_code==403
    assert len(calls)==n
    state['role']='accountant';assert c.get('/api/cloud/reports/billing?start=2026-11-01&end=2026-11-30',headers=headers).status_code==200
    assert c.get('/api/cloud/reports/billing?start=2025-01-01&end=2026-11-30',headers=headers).status_code==422
    state['role']='dispatcher';assert c.get('/api/cloud/reports/billing?start=2026-11-01&end=2026-11-30',headers=headers).status_code==403
    print('PASS: strict roles, agency boundary, no client-selected agency, finance report range')
    state['mode']='dashboard_missing'
    dashboard=c.get('/api/cloud/dashboard',headers=headers)
    assert dashboard.status_code==503 and dashboard.json()=={'detail':{'code':'agency_dashboard_setup_incomplete'}}
    assert c.get('/api/cloud/dashboard',headers={**headers,'X-Agency-ID':C}).status_code==403
    state['mode']='ok'
    state['role']='owner';state['mode']='conflict';r=c.post('/api/cloud/settings/invites',headers=headers,json={'email':'a@b.test','role':'viewer'});assert r.status_code==409 and 'private upstream' not in r.text;state['mode']='ok'
    print('PASS: database conflict sanitized')
    employee={'name':'Test Employee','email':'employee@example.invalid','role':'dispatcher','carrier_ids':[C]}
    route='/api/cloud/settings/employees'
    with patch.dict(os.environ,{'DISPATCHLY_SUPABASE_AUTH_ADMIN_KEY':'sb_secret_fixture','DISPATCHLY_EMPLOYEE_SETUP_URL':'https://app.example.invalid/'}):
        assert c.post(route,headers=headers,json=employee).status_code==202
        state['mode']='identity_exists'
        assert c.post(route,headers=headers,json=employee).json()=={'code':'a'*64}
        state['mode']='ok'
        assert c.post(route,headers=headers,json={**employee,'role':'manager','carrier_ids':[]}).status_code==202
        state['role']='manager'
        assert c.post(route,headers=headers,json=employee).status_code==202
        assert c.post(route,headers=headers,json={**employee,'role':'manager'}).status_code==403
        assert c.post(route,headers=headers,json={**employee,'role':'owner'}).status_code==422
        assert c.post(route,headers=headers,json={**employee,'platform_admin':True}).status_code==422
        state['role']='dispatcher'
        assert c.post(route,headers=headers,json=employee).status_code==403
        assert c.post(route,headers={**headers,'X-Agency-ID':C},json=employee).status_code==403
        state['role']='owner'
    print('PASS: employee setup role checks, same response for existing identity and no shared password')
    ep='/api/cloud/rate-confirmation/extract';out=BytesIO();writer=PdfWriter();writer.add_blank_page(612,792);writer.write(out);pdf=out.getvalue();h={**headers,'Content-Type':'application/pdf','X-AI-Consent':'yes'}
    n=len(calls);assert c.post(ep,content=pdf,headers={**h,'X-AI-Consent':'no'}).status_code==422
    with patch.dict(os.environ,{'DISPATCHLY_AI_API_KEY':''}):assert c.post(ep,content=pdf,headers=h).status_code==503
    state['role']='dispatcher';assert c.post(ep,content=pdf,headers=h).status_code==403;state['role']='owner'
    assert c.post(ep,content=b'bad',headers={**h,'Content-Type':'text/plain'}).status_code==415
    assert c.post(ep,content=b'x'*(ai.MAX_BYTES+1),headers=h).status_code==413
    assert len(calls)==n
    r=c.post(ep,content=pdf,headers=h);assert r.status_code==200,r.text;assert r.json()['fields']['gross_usd']=='2000.00' and r.json()['review_required'] is True
    state['mode']='bad';r=c.post(ep,content=pdf,headers=h);assert r.status_code==200 and r.json()['fields']['gross_usd'] is None and r.json()['fields']['delivery_date'] is None
    state['mode']='provider_error';assert c.post(ep,content=pdf,headers=h).status_code==503
    assert c.post(ep,content=pdf,headers=h).status_code==503
    assert c.post(ep,content=pdf,headers=h).status_code==429
    ai._recent.clear()
    scan=BytesIO()
    with Image.new('RGB',(320,120),'white') as image:
        ImageDraw.Draw(image).text((12,12),'Scanned rate confirmation QA',fill='black')
        image.save(scan,format='PDF')
    state['mode']='ok'
    assert c.post(ep,content=scan.getvalue(),headers=h).status_code==200
    assert c.post(ep,content=b'%PDF-1.4\ncorrupt\n%%EOF',headers=h).status_code==415
    unknown=ai.clean_fields({**raw,'load_number':None,'broker_name':None,'broker_mc':None})
    assert unknown['fields']['broker_name'] is None and 'load_number' in unknown['missing_required_fields']
    ai._recent.clear()
    with patch.dict(os.environ,{'DISPATCHLY_AI_PROVIDER':'groq','GROQ_API_KEY':'gsk_fixture','GROQ_MODEL':ai.GROQ_MODEL}):
        assert c.post(ep,content=scan.getvalue(),headers=h).json()['fields']['gross_usd']=='2000.00'
        state['mode']='bad'
        assert c.post(ep,content=pdf,headers=h).status_code==502
        three_pages=BytesIO()
        writer=PdfWriter()
        for _ in range(3): writer.add_blank_page(612,792)
        writer.write(three_pages)
        state['mode']='ok'
        assert c.post(ep,content=three_pages.getvalue(),headers=h).status_code==200
        state['mode']='groq_limit'
        assert c.post(ep,content=pdf,headers=h).status_code==413
        ai._recent.clear()
        too_long=BytesIO()
        writer=PdfWriter()
        for _ in range(ai.GROQ_MAX_PAGES+1): writer.add_blank_page(612,792)
        writer.write(too_long)
        assert c.post(ep,content=too_long.getvalue(),headers=h).status_code==413
        with patch.dict(os.environ,{'GROQ_API_KEY':''}):
            assert c.post(ep,content=pdf,headers=h).json()['detail']=={'code':'ai_groq_setup_incomplete'}
    print('PASS: Groq vision request, scanned PDF rendering, JSON validation and page limit')
    print('PASS: AI consent, role checks, missing key, size, extraction validation, provider failure, quota')
    with patch.dict(os.environ,{'DISPATCHLY_AUTH_MODE':'local'}):assert c.get('/api/cloud/settings/team',headers=headers).status_code==404
    print('PASS: local SQLite isolation')
print('ALL FINAL ADMIN/AI API MOCK TESTS PASSED')
