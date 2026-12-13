"""Offline API contract tests; no actual OpenAI/Supabase requests."""
import os,sys,json,copy
from io import BytesIO
from PIL import Image, ImageDraw
from PyPDF2 import PdfReader, PdfWriter
from reportlab.pdfgen import canvas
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
state={'role':'owner','mode':'ok','shared_retry':0};calls=[];provider_calls=[]
async def authorize(request,roles):
    if request.headers.get('authorization')!='Bearer mock-token':raise HTTPException(401,'Invalid JWT')
    agency=request.headers.get('x-agency-id')
    if agency not in (A,state.get('second_agency')) or not agency or state['role'] not in roles:raise HTTPException(403,'Denied')
    return {'agency':{'id':agency,'role':state['role']},'user_id':U}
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
        provider_calls.append(req)
        assert req.url.path=='/openai/v1/chat/completions'
        assert req.headers['authorization']=='Bearer gsk_fixture'
        assert body['model']==ai.GROQ_MODEL and body['response_format']=={'type':'json_object'}
        images=[part for part in body['messages'][1]['content'] if part['type']=='image_url']
        page_count=len(images)
        assert 0 <= page_count <= 3
        assert body['max_completion_tokens'] == ai.GROQ_COMPLETION_BUDGET[page_count]
        if images:
            assert images[0]['image_url']['url'].startswith('data:image/jpeg;base64,')
        assert 'tools' not in body
        if state['mode']=='groq_limit':
            return httpx.Response(413,json={'error':{'code':'rate_limit_exceeded'}})
        if state['mode']=='groq_tpm_oversize':
            return httpx.Response(429,json={'error':{'message':'Request too large for model on tokens per minute'}})
        if state['mode']=='groq_bad_model':
            return httpx.Response(404,json={'error':{'code':'model_not_found'}})
        if state['mode']=='groq_bad_key':
            return httpx.Response(401,json={'error':{'code':'invalid_api_key'}})
        if state['mode']=='groq_timeout':
            raise httpx.ReadTimeout('mock timeout', request=req)
        if state['mode']=='groq_daily':
            return httpx.Response(429,headers={'x-request-id':'request-fixture'},json={'error':{'message':'Daily requests limit reached','code':'rate_limit_exceeded'}})
        if state['mode']=='groq_wait':
            return httpx.Response(429,headers={'retry-after':'120'},json={})
        if state['mode']=='groq_single_retry' and not state['rate_limited']:
            state['rate_limited'] = True
            return httpx.Response(429,headers={'retry-after':'0'},json={})
        data={**raw} if state['mode']!='bad' else {'load_number':'invalid-schema'}
        if state['mode'] == 'groq_long':
            page_text = body['messages'][1]['content'][0]['text']
            state['page_batches'].append(page_text)
            if 'pages 13 through 14' in page_text:
                if state['throttle_count'] < 2:
                    state['throttle_count'] += 1
                    return httpx.Response(429, headers={'retry-after': '0'}, json={})
                data.update(broker_name='Last Page Brokerage', gross_usd='2100.00')
        if state['mode'] == 'groq_text':
            state['text_batches'].append({
                'text':'\n'.join(part.get('text','') for part in body['messages'][1]['content'] if part['type']=='text'),
                'images':sum(part['type']=='image_url' for part in body['messages'][1]['content']),
            })
        return httpx.Response(200,json={'choices':[{'finish_reason':'stop','message':{'content':json.dumps(data)}}]})
    if req.url.host=='api.openai.com':
        provider_calls.append(req)
        assert req.headers['authorization']=='Bearer qa-ai-key' and body['store'] is False
        assert 'tools' not in body and body['text']['format']['strict'] is True
        assert body['input'][1]['content'][1]['type'] in ('input_text','input_image')
        if state['mode'] == 'openai_text':
            state['openai_content_types'].append([part['type'] for part in body['input'][1]['content']])
            state['openai_text_batches'].append('\n'.join(
                part.get('text','') for part in body['input'][1]['content'] if part['type']=='input_text'
            ))
        data=copy.copy(raw)
        if state['mode']=='bad': data['gross_usd']='-2.00';data['delivery_date']='2025-01-01'
        if state['mode']=='provider_error':return httpx.Response(500,json={})
        return httpx.Response(200,json={'status':'completed','output':[{'type':'message','content':[{'type':'output_text','text':json.dumps(data)}]}]})
    if req.url.path.endswith('/rpc/dispatchly_begin_ai_extraction'):
        assert req.headers['authorization']=='Bearer mock-token'
        assert body['p_agency_id'] in (A,state.get('second_agency'))
        assert len(body['p_fingerprint'])==64 and body['p_lease_seconds']==ai.MAX_EXTRACTION_SECONDS+10
        if state.get('missing_lease'):
            return httpx.Response(404,json={'code':'PGRST202'})
        return httpx.Response(200,json=state['shared_retry'])
    if req.url.path.endswith('/rpc/dispatchly_reserve_ai_extraction'):
        assert req.headers['authorization']=='Bearer mock-token' and body=={'p_agency_id':A}
        if state.get('missing_quota'):
            return httpx.Response(404,json={'code':'PGRST202'})
        return httpx.Response(200,json=state['shared_retry'])
    if req.url.path.endswith('/rpc/dispatchly_end_ai_extraction'):
        assert set(body)=={'p_agency_id','p_fingerprint','p_lease_id'}
        return httpx.Response(200,json=True)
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
with patch.dict(os.environ,{'DISPATCHLY_AUTH_MODE':'supabase','DISPATCHLY_AI_PROVIDER':'openai','DISPATCHLY_AI_API_KEY':'qa-ai-key'}),patch.object(auth_client,'authorized_agency',side_effect=authorize),patch.object(auth_client,'_supabase_get',side_effect=get),patch.object(auth_client,'supabase_settings',return_value=('https://example.supabase.co','qa-public')),patch.object(httpx,'AsyncClient',side_effect=mock),TestClient(app,client=('127.0.0.1',50000)) as c:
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
    before=len(provider_calls)
    assert c.post(ep,content=pdf,headers=h).json()==r.json()
    assert len(provider_calls)==before
    fingerprint=next(iter(ai._completed_documents))
    ai._active_documents.add(fingerprint)
    try:
        duplicate=c.post(ep,content=pdf,headers=h)
        assert duplicate.status_code==429 and duplicate.json()['detail']['code']=='ai_extraction_duplicate'
        assert len(provider_calls)==before and 'retry-after' not in duplicate.headers
    finally:
        ai._active_documents.remove(fingerprint)
    state['second_agency']=C
    assert c.post(ep,content=pdf,headers={**h,'X-Agency-ID':C}).status_code==200
    assert len(provider_calls)==before+1
    del state['second_agency']
    ai._recent.clear()
    h={**h,'X-AI-Reextract':'yes'}
    assert c.post(ep,content=pdf,headers=h).status_code==200
    state['mode']='bad';r=c.post(ep,content=pdf,headers=h);assert r.status_code==200 and r.json()['fields']['gross_usd'] is None and r.json()['fields']['delivery_date'] is None
    state['mode']='provider_error';assert c.post(ep,content=pdf,headers=h).status_code==503
    assert c.post(ep,content=pdf,headers=h).status_code==503
    limited = c.post(ep,content=pdf,headers=h)
    assert limited.status_code==429 and limited.json()['detail']['code']=='ai_upload_rate_limit'
    assert 1 <= int(limited.headers['retry-after']) <= 60
    ai._recent.clear()
    with patch.object(ai, '_slots') as slots:
        slots.locked.return_value = True
        busy = c.post(ep,content=pdf,headers=h)
        assert busy.json()['detail']=={'code':'ai_extraction_busy','retry_after':10}
        assert busy.status_code==429 and busy.headers['retry-after']=='10'
    assert not ai._recent
    scan=BytesIO()
    with Image.new('RGB',(320,120),'white') as image:
        ImageDraw.Draw(image).text((12,12),'Scanned rate confirmation QA',fill='black')
        image.save(scan,format='PDF')
    state['mode']='ok'
    assert c.post(ep,content=scan.getvalue(),headers=h).status_code==200
    text_pdf=BytesIO()
    pdf_canvas=canvas.Canvas(text_pdf)
    for page_number in range(1,4):
        for line_number in range(100):
            pdf_canvas.drawString(10,780-line_number*7, f"PAGE_MARKER_{page_number} " + ("readable rate confirmation " * 3))
        pdf_canvas.showPage()
    pdf_canvas.save()
    text_pdf_data=text_pdf.getvalue()
    ai._recent.clear()
    state.update(mode='openai_text',openai_content_types=[],openai_text_batches=[])
    assert c.post(ep,content=text_pdf_data,headers=h).status_code==200
    openai_text = '\n'.join(state['openai_text_batches'])
    assert 'PAGE_MARKER_1' in openai_text and 'PAGE_MARKER_3' in openai_text
    assert all('input_file' not in types for types in state['openai_content_types'])
    state['mode']='ok'
    assert c.post(ep,content=b'%PDF-1.4\ncorrupt\n%%EOF',headers=h).status_code==415
    unknown=ai.clean_fields({**raw,'load_number':None,'broker_name':None,'broker_mc':None})
    assert unknown['fields']['broker_name'] is None and 'load_number' in unknown['missing_required_fields']
    intermediate={key:None for key in ai.STOP_FIELDS}
    intermediate.update(kind='delivery',facility='Memphis DC',address='Memphis, TN')
    with_stop=ai.clean_fields({**raw,'additional_stops':[intermediate]})
    assert with_stop['additional_stops'][0]['kind']=='delivery'
    assert any('sequence' in warning for warning in with_stop['warnings'])
    repeated_pickups=[
        dict(intermediate,kind='pickup',facility='Dallas Warehouse',address='Dallas, TX'),
        dict(intermediate,kind='pickup',facility='Dallas Warehouse',address='Dallas, TX'),
        dict(intermediate,kind='delivery',facility='Memphis DC',address='Memphis, TN'),
        dict(intermediate,kind='delivery',facility='Memphis DC',address='Memphis, TN'),
    ]
    repeated=ai.clean_fields({**raw,'additional_stops':repeated_pickups})
    assert [stop['kind'] for stop in repeated['additional_stops']] == ['pickup','pickup','delivery','delivery']
    invalid_stop=dict(intermediate,kind='drop-off')
    try:
        ai.clean_fields({**raw,'additional_stops':[invalid_stop]})
        raise AssertionError('Invalid stop kind must not be accepted')
    except ValueError:
        pass
    ai._recent.clear()
    with patch.dict(os.environ,{'DISPATCHLY_AI_PROVIDER':'groq','GROQ_API_KEY':'gsk_fixture','GROQ_MODEL':ai.GROQ_MODEL}):
        assert c.post(ep,content=scan.getvalue(),headers=h).json()['fields']['gross_usd']=='2000.00'
        ai._recent.clear()
        state['shared_retry']=17
        before_provider=len(provider_calls)
        shared_limited=c.post(ep,content=pdf,headers=h)
        assert shared_limited.status_code==429
        assert shared_limited.json()['detail']=={'code':'ai_upload_rate_limit','retry_after':17}
        assert len(provider_calls)==before_provider
        state['shared_retry']=0
        state['missing_lease']=True
        before_provider=len(provider_calls)
        with patch.dict(os.environ,{'DISPATCHLY_ENV':'development'}):
            ai._recent.clear()
            start=len(calls)
            assert c.post(ep,content=pdf,headers=h).status_code==200
            rpc_names=[req.url.path.rsplit('/',1)[-1] for req in calls[start:] if '/rpc/' in req.url.path]
            assert rpc_names==['dispatchly_begin_ai_extraction','dispatchly_reserve_ai_extraction']
            state['shared_retry']=17
            limited=c.post(ep,content=pdf,headers=h)
            assert limited.status_code==429 and limited.headers['retry-after']=='17'
            state['shared_retry']=0
            state['missing_quota']=True
            assert c.post(ep,content=pdf,headers=h).json()['detail']=={'code':'ai_extraction_quota_setup_incomplete'}
            state['missing_quota']=False
            ai._recent.clear()
            with TestClient(app,client=('192.0.2.10',50000)) as remote:
                assert remote.post(ep,content=pdf,headers=h).json()['detail']=={'code':'ai_extraction_quota_setup_incomplete'}
        with patch.dict(os.environ,{'DISPATCHLY_ENV':'production'}):
            ai._recent.clear()
            assert c.post(ep,content=pdf,headers=h).json()['detail']=={'code':'ai_extraction_quota_setup_incomplete'}
        assert len(provider_calls)==before_provider+1
        state['missing_lease']=False
        ai._recent.clear()
        state['mode']='groq_daily'
        n=len(provider_calls)
        daily=c.post(ep,content=pdf,headers=h)
        assert daily.status_code==429 and daily.json()['detail']=={'code':'ai_provider_quota_exhausted'}
        assert len(provider_calls)==n+1
        state['mode']='ok'
        ai._recent.clear()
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
        state['mode']='groq_tpm_oversize'
        before_provider=len(provider_calls)
        assert c.post(ep,content=pdf,headers=h).status_code==413
        assert len(provider_calls)==before_provider+1
        ai._recent.clear()
        long_document=BytesIO()
        writer=PdfWriter()
        for _ in range(14): writer.add_blank_page(612,792)
        writer.write(long_document)
        state.update(mode='groq_long', page_batches=[], throttle_count=0)
        result = c.post(ep,content=long_document.getvalue(),headers=h)
        assert result.status_code==200, result.text
        assert result.json()['fields']['broker_name']=='Last Page Brokerage'
        assert result.json()['fields']['gross_usd'] is None
        assert any('Conflicting values' in warning and 'gross usd' in warning for warning in result.json()['warnings'])
        assert [message.split(' of ')[0] for message in state['page_batches']] == [
            *(f'Extract from pages {page} through {page+1}' for page in range(1, 15, 2)),
            'Extract from pages 13 through 14', 'Extract from pages 13 through 14',
        ]
        ai._recent.clear()
        state.update(mode='groq_text',text_batches=[])
        text_result=c.post(ep,content=text_pdf_data,headers=h)
        assert text_result.status_code==200,text_result.text
        assert len(state['text_batches'])==3
        assert all(f'PAGE_MARKER_{page}' in '\n'.join(batch['text'] for batch in state['text_batches']) for page in range(1,4))
        assert all(batch['images']==0 for batch in state['text_batches'])
        state.update(mode='groq_single_retry', rate_limited=False)
        assert c.post(ep,content=pdf,headers=h).status_code==200 and state['rate_limited']
        state['mode'] = 'groq_wait'
        n=len(provider_calls)
        unavailable = c.post(ep,content=pdf,headers=h)
        assert unavailable.status_code==429 and unavailable.headers['retry-after']=='120'
        assert unavailable.json()['detail']=={'code':'ai_provider_rate_limit','retry_after':120}
        assert len(provider_calls)==n+1
        for mode, code in [('groq_bad_model','ai_model_unavailable'),('groq_bad_key','ai_credentials_rejected')]:
            ai._recent.clear()
            state['mode']=mode
            assert c.post(ep,content=pdf,headers=h).json()['detail']=={'code':code}
        state['mode']='groq_timeout'
        assert c.post(ep,content=pdf,headers=h).status_code==504
        for pages in (1, 3, 4, 5, 10, 25):
            out=BytesIO()
            document=canvas.Canvas(out)
            for page in range(1,pages+1):
                document.drawString(10,700,f"Test shipment page {page}: appointment reference synthetic {page:02}")
                document.showPage()
            document.save()
            ai._recent.clear()
            state.update(mode='groq_text',text_batches=[])
            assert c.post(ep,content=out.getvalue(),headers=h).status_code==200
            assert len(state['text_batches'])==1
            assert f'synthetic {pages:02}' in state['text_batches'][0]['text']
        mixed=PdfWriter()
        for source in (out.getvalue(), scan.getvalue()):
            mixed.add_page(PdfReader(BytesIO(source)).pages[0])
        out=BytesIO()
        mixed.write(out)
        ai._recent.clear()
        state.update(mode='groq_text',text_batches=[])
        assert c.post(ep,content=out.getvalue(),headers=h).status_code==200
        assert len(state['text_batches'])==1 and state['text_batches'][0]['images']==1
        assert 'synthetic 01' in state['text_batches'][0]['text'] and '[Page 2]' in state['text_batches'][0]['text']
        with patch.dict(os.environ,{'GROQ_API_KEY':''}):
            assert c.post(ep,content=pdf,headers=h).json()['detail']=={'code':'ai_groq_setup_incomplete'}
    state['mode'] = 'ok'
    assert c.post(ep,content=long_document.getvalue(),headers=h).status_code==200
    print('PASS: Groq and OpenAI long PDFs, ordered batches, retry, field reconciliation and scanned PDF rendering')
    print('PASS: AI consent, role checks, missing key, size, extraction validation, provider failure, quota')
    with patch.dict(os.environ,{'DISPATCHLY_AUTH_MODE':'local'}):assert c.get('/api/cloud/settings/team',headers=headers).status_code==404
    print('PASS: local SQLite isolation')
print('ALL FINAL ADMIN/AI API MOCK TESTS PASSED')
