"""Browser integration test with synthetic data; intercepts every network API call.
Requires Playwright and Chromium. No real accounts, cloud writes or AI calls.
"""
import os, json, mimetypes, re, base64
from pathlib import Path
from urllib.parse import parse_qs, urlparse
from playwright.sync_api import sync_playwright, expect
ROOT=Path(__file__).resolve().parents[1]
A='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'; U='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'; C='cccccccc-cccc-4ccc-8ccc-cccccccccccc'; B='dddddddd-dddd-4ddd-8ddd-dddddddddddd'; L='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
I='11111111-1111-4111-8111-111111111111'
DELIVERED='22222222-2222-4222-8222-222222222222'
base='https://dispatchly.test'
role='owner'; joined=True; pending=False; platform=False; platform_missing=False; saved=[];calls=[]; deleted=False; platform_plans=[]; platform_receipts=[]; platform_row={'id':A,'name':'Demo Dispatch Agency','status':'suspended','review_status':'pending','subscription_status':'none','plan_name':None,'monthly_cents':0,'access_until':None,'revision':0,'entitled':False,'member_count':1}
UNUSED='ffffffff-ffff-4fff-8fff-ffffffffffff'
unused={'carrier_id':UNUSED,'status':'active','fee_type':'flat','fee_bps':0,'weekly_fee_cents':30000,'carrier':{'id':UNUSED,'legal_name':'Incorrect Carrier QA','mc':'000','usdot':'000'}}
carrier={'carrier_id':C,'status':'active','fee_type':'percentage','fee_bps':600,'weekly_fee_cents':0,'carrier':{'id':C,'legal_name':'Demo Freight LLC','mc':'123','usdot':'456'}}
carrier_account_email='driver@example.test'
carrier_account_view={'accounts':[],'history':[]}
broker={'id':B,'name':'Demo Broker Inc','mc':'789','email':'demo@example.test','phone':''}
agency=lambda:{'id':A,'name':'Demo Dispatch Agency','role':role}
fields={'load_number':'AI-100','origin':'Dallas, TX','destination':'Atlanta, GA','pickup_date':'2026-11-17','delivery_date':'2026-11-18','gross_usd':'2000.00','carrier_name':'Demo Freight LLC','carrier_mc':'123','carrier_usdot':'456','broker_name':'Demo Broker Inc','broker_mc':'789'}
report={'start':'2026-11-01','end':'2026-11-30','rows':[{'carrier_name':'Demo Freight LLC','draft_count':0,'issued_count':1,'paid_count':0,'void_count':0,'draft_cents':'0','issued_cents':'12000','recorded_cents':'6000','outstanding_cents':'6000','unknown_balance_count':0}],'loads':{'delivered':1,'delivered_gross_cents':'200000'}}
invoice={'id':I,'agency_id':A,'carrier_id':C,'invoice_number':None,'status':'draft',
         'period_start':'2026-11-16','period_end':'2026-11-22','total_gross_cents':200000,
         'fee_cents':12000,'recorded_payment_cents':None}
def handle(req):
    global joined, deleted, pending, platform_row
    url=urlparse(req['url']);p=url.path;method=req['method']
    status=200;data={}
    calls.append((method,p))
    if p=='/api/auth/config':data={'url':'https://mock.supabase.co','publishable_key':'mock-public','password_recovery':True}
    elif p=='/auth/v1/signup':
        assert json.loads(req['body'])['data']['company_name']=='Demo Dispatch Agency'
        data={'id':U}
    elif p=='/auth/v1/recover':
        assert json.loads(req['body'])=={'email':'demo@example.test'}
    elif p=='/auth/v1/verify':
        assert json.loads(req['body'])=={'email':'demo@example.test','token':'123456','type':'recovery'}
        data={'access_token':'mock-recovery-session'}
    elif p=='/auth/v1/user' and method=='PUT':
        assert req['auth']=='Bearer mock-recovery-session'
        assert json.loads(req['body'])=={'password':'mock-new-password'}
    elif p=='/auth/v1/token':data={'access_token':'mock-token'}
    elif p=='/auth/v1/logout':data={}
    elif p=='/api/cloud/platform/context' and platform_missing:status=503;data={'detail':'Workspace setup incomplete. Contact the platform administrator.'}
    elif p=='/api/cloud/platform/context':data={'platform_admin':platform,'memberships':[{'id':A,'name':'Demo Dispatch Agency','role':role,'membership_status':'active','agency_status':'suspended' if pending else 'active','review_status':'pending' if pending else 'approved','subscription_status':'none' if pending else 'legacy','accessible':not pending}] if joined else []}
    elif p=='/api/cloud/platform/agency-search' and method=='POST':
        if not platform:status=403;data={'detail':'Permission denied'}
        else:data={'summary':{'agencies':1,'pending':int(platform_row['review_status']=='pending'),'active':int(platform_row['entitled']),'blocked':int(not platform_row['entitled']),'estimated_mrr_cents':'0','recorded_receipts_month_cents':str(sum(x['amount_cents'] for x in platform_receipts))},'rows':[platform_row],'next_cursor':None}
    elif p=='/api/cloud/platform/plans':
        assert platform
        if method=='POST':
            body=json.loads(req['body']);platform_plans.append({'id':B,'name':body['name'],'monthly_cents':body['monthly_cents'],'enabled':body['enabled'],'revision':0});data={'ok':True}
        else:data={'plans':platform_plans}
    elif p==f'/api/cloud/platform/agencies/{A}/receipts':
        assert platform;body=json.loads(req['body']);platform_receipts.append({**body,'recorded_by':U});data={'ok':True}
    elif p==f'/api/cloud/platform/agencies/{A}/change':
        body=json.loads(req['body']);assert platform and body['revision']==platform_row['revision'];assert body['action']=='approve';platform_row.update(status='active',review_status='approved',subscription_status='trial',plan_name='Trial',entitled=True,revision=1);pending=False;data={'ok':True,'revision':1}
    elif p==f'/api/cloud/platform/agencies/{A}/history':data={'receipts':platform_receipts,'events':[{'action':'approve','reason':'Approved test agency','actor_id':U,'created_at':'2026-11-25','before_state':{'agency_status':'suspended'},'after_state':{'agency_status':'active'}}]}
    elif p=='/api/auth/me':
        if joined and not pending:data={'user_id':U,'email':'demo@example.test','agencies':[agency()]}
        else:status=403;data={'detail':'No active agency membership'}
    elif p=='/api/cloud/onboarding/agency':joined=True;pending=True;data={'agency_id':A,'review_status':'pending'}
    elif p=='/api/auth/agency-check':data={'agency':agency(),'user_id':U}
    elif p=='/api/cloud/carriers':data=[carrier]+([] if deleted else [unused])
    elif p in (f'/api/cloud/carriers/{C}/app-access',f'/api/cloud/carriers/{C}/app-access/{U}'):
        assert role in ('owner','manager') and req['auth']=='Bearer mock-token' and req['agency']==A
        if method=='POST':
            assert json.loads(req['body'])=={'email':carrier_account_email}
            carrier_account_view['accounts']=[{'user_id':U,'email':carrier_account_email,'status':'active','granted_at':'2026-11-25T00:00:00Z','revoked_at':None}]
            carrier_account_view['history'].insert(0,{'user_id':U,'email':carrier_account_email,'action':'granted','at':'2026-11-25T00:00:00Z','actor_id':U})
        elif method=='DELETE':
            carrier_account_view['accounts'][0].update(status='revoked',revoked_at='2026-11-25T00:30:00Z')
            carrier_account_view['history'].insert(0,{'user_id':U,'email':carrier_account_email,'action':'revoked','at':'2026-11-25T00:30:00Z','actor_id':U})
        else:assert method=='GET'
        data=carrier_account_view
    elif method=='DELETE' and p=='/api/cloud/carriers/'+C:status=409;data={'detail':'Carrier has linked records and cannot be deleted'}
    elif method=='DELETE' and p=='/api/cloud/carriers/'+UNUSED:deleted=True;data={'id':UNUSED,'agency_id':A}
    elif p=='/api/cloud/brokers':data=[broker]
    elif p=='/api/cloud/loads':
        if method=='POST':saved.append(json.loads(req['body']));data={'id':L,'agency_id':A};status=201
        else:
            data=[{'id':DELIVERED,'load_number':'QA-DELIVERY','carrier_id':C,'broker_id':B,'origin':'Dallas, TX','destination':'Atlanta, GA','pickup_date':'2026-11-17','delivery_date':'2026-11-18','gross_cents':200000,'status':'delivered','pod_status':'pending'}]
            if saved: data.append({**data[0],'id':L,'load_number':'AI-100','status':'booked'})
    elif p in (f'/api/cloud/loads/{DELIVERED}/pod',f'/api/cloud/loads/{DELIVERED}/events'):data=[]
    elif p=='/api/cloud/rate-confirmation/extract':data={'fields':fields,'warnings':[],'review_required':True}
    elif p=='/api/cloud/settings/team':data={'members':[{'user_id':U,'email':'demo@example.test','role':'owner','status':'active','carrier_ids':[]}],'invites':[],'events':[]}
    elif p=='/api/cloud/settings/invites':data={'id':L,'code':'a'*64}
    elif p=='/api/cloud/reports/billing':
        params=parse_qs(url.query)
        data={**report,'start':params['start'][0],'end':params['end'][0]}
    elif p=='/api/cloud/invoices':data=[invoice]
    elif p==f'/api/cloud/invoices/{I}/issue':
        invoice.update(status='issued',invoice_number='INV-2026-000001',recorded_payment_cents=0)
        data={**invoice}
    elif p==f'/api/cloud/invoices/{I}/payments':
        if method=='POST':
            amount=json.loads(req['body'])['amount_cents']
            invoice.update(recorded_payment_cents=amount)
        data={**invoice,'outstanding_cents':12000-invoice['recorded_payment_cents'],'payments':[]}
    elif p in ('/api/cloud/trucks','/api/cloud/drivers'):data=[]
    elif p=='/api/cities':data=[]
    else:status=404;data={'detail':'Mock missing '+p}
    return {'status':status,'data':data}
try:
 with sync_playwright() as pw:
    browser=pw.chromium.launch(executable_path=os.getenv('CHROMIUM_PATH','/usr/bin/chromium'),headless=True,args=['--no-sandbox'])
    page=browser.new_page(viewport={'width':1440,'height':950});errors=[];page.on('pageerror',lambda exc:errors.append(str(exc)))
    # Pure offline DOM test: inline the actual release assets; mock fetch, with no network navigation.
    page.expose_function('mockFetch',handle)
    page.add_init_script("""window.fetch=async (url,options={})=>{const headers=new Headers(options.headers);const r=await window.mockFetch({url:String(url),method:options.method||'GET',body:typeof options.body==='string'?options.body:null,auth:headers.get('Authorization'),agency:headers.get('X-Agency-Id')});return new Response(JSON.stringify(r.data),{status:r.status,headers:{'Content-Type':'application/json'}});}""")
    html=(ROOT/'static/login.html').read_text(encoding='utf-8')
    html=re.sub(r'<link rel="stylesheet" href="(/static/[^"?]+)(?:\?[^"\s]+)?">',lambda m:'<style>'+ (ROOT/m[1].lstrip('/')).read_text(encoding='utf-8')+'</style>',html)
    html=re.sub(r'<script src="(/static/[^"?]+)(?:\?[^"\s]+)?"></script>',lambda m:'<script>'+ (ROOT/m[1].lstrip('/')).read_text(encoding='utf-8').replace('</script','<\\/script')+'</script>',html)
    html=re.sub(r'src="(/static/assets/[^"?]+)"',lambda m:'src="data:'+str(mimetypes.guess_type(m[1])[0])+';base64,'+base64.b64encode((ROOT/m[1].lstrip('/')).read_bytes()).decode()+'"',html)
    page.route("**/*",lambda route:route.fulfill(status=404,body=""))
    page.route(base+"/",lambda route:route.fulfill(status=200,body=html,content_type="text/html; charset=utf-8"))
    page.goto(base+"/")
    out=Path(os.environ['TMS_PREVIEW_DIR']) if os.getenv('TMS_PREVIEW_DIR') else None
    if out:
        out.mkdir(exist_ok=True,parents=True)
        page.screenshot(path=str(out/'sign-in.png'),full_page=True)
    page.get_by_role('button',name='Sign up',exact=True).click()
    expect(page.locator('#auth-heading')).to_have_text('Create your account')
    page.locator('#email').fill('demo@example.test')
    page.locator('#password').fill('demo-password')
    page.locator('#signup-name').fill('Demo Owner')
    page.locator('#signup-company').fill('Demo Dispatch Agency')
    page.locator('#login').click()
    expect(page.locator('#message')).to_contain_text('Check your email')
    print('PASS: signup confirmation UI')
    page.locator('#open-password-reset').click()
    expect(page.locator('#reset-email')).to_have_value('demo@example.test')
    page.locator('#reset-send').click()
    expect(page.locator('#message')).to_contain_text('check your inbox')
    page.locator('#reset-code').fill('123456')
    page.locator('#reset-password').fill('mock-new-password')
    page.locator('#reset-password-confirm').fill('mock-new-password')
    page.locator('#reset-submit').click()
    expect(page.locator('#message')).to_contain_text('Password updated')
    expect(page.locator('#sign-in')).to_be_visible()
    expect(page.locator('#cloud-shell')).to_be_hidden()
    print('PASS: password recovery code, password update and return to sign-in')
    platform_missing=True;before=len(calls);page.locator('#password').fill('demo-password');page.locator('#login').click();expect(page.locator('#message')).to_contain_text('We couldn’t open your workspace');expect(page.locator('#cloud-shell')).to_be_hidden();expect(page.locator('#platform-shell')).to_be_hidden();assert ('GET','/api/auth/me') not in calls[before:];platform_missing=False;print('PASS: missing platform schema fails closed without fallback')
    joined=False;page.locator('#password').fill('demo-password');page.locator('#login').click();expect(page.locator('#onboarding')).to_be_visible();page.locator('#new-agency-name').fill('Demo Dispatch Agency');page.locator('#create-agency button').click();expect(page.locator('#membership-status')).to_contain_text('Pending approval');expect(page.locator('#cloud-shell')).to_be_hidden();expect(page.locator('#create-agency')).to_be_hidden();page.locator('#onboard-logout').click();platform=True;page.locator('#password').fill('demo-password');page.locator('#login').click();expect(page.locator('#platform-shell')).to_be_visible();expect(page.locator('#platform-rows')).to_contain_text('Pending approval');assert page.locator('#platform-shell').bounding_box()['width'] >= 1400;out and page.screenshot(path=str(out/'platform-administration.png'),full_page=True);page.locator('[data-change]').click();page.locator('#platform-reason').fill('Approved test agency');page.once('dialog',lambda d:d.accept());page.locator('#platform-save').click();expect(page.locator('#platform-rows')).to_contain_text('Trial');page.locator('#platform-plans').click();page.locator('#platform-plan-name').fill('Standard');page.locator('#platform-plan-monthly').fill('49');page.locator('#platform-plan-save').click();expect(page.locator('#platform-plans-list')).to_contain_text('Standard');page.locator('#platform-plan-close').click();page.locator('[data-receipt]').click();page.locator('#platform-receipt-ref').fill('QA-REF');page.locator('#platform-receipt-amount').fill('49');page.once('dialog',lambda d:d.accept());page.locator('#platform-receipt-save').click();expect(page.locator('#platform-summary')).to_contain_text('$49.00');page.locator('[data-history]').click();expect(page.locator('#platform-history-content')).to_contain_text('QA-REF');expect(page.locator('#platform-history-content')).to_contain_text('Approved test agency');page.locator('#platform-history-close').click();page.locator('#platform-signout').click();platform=False;page.locator('#password').fill('demo-password');page.locator('#login').click();expect(page.locator('#cloud-shell')).to_be_visible();expect(page.locator('#cloud-nav [data-cloud-page="loads"]')).to_be_visible();print('PASS: sign-in, pending approval, platform approval, plan catalog, subscription receipts, audit history and agency onboarding')
    expect(page.locator('.overview-metrics')).to_contain_text('Active carriers')
    if out: page.screenshot(path=str(out/'dashboard-desktop.png'),full_page=True)
    for module,heading in [('brokers','Brokers'),('trucks','Fleet Management'),('drivers','Drivers'),('pod','POD Management'),('help','Help & Support'),('settings','Settings')]:
        page.locator(f'#cloud-nav [data-cloud-page="{module}"]').click()
        expect(page.locator('#cloud-page-root h1')).to_have_text(heading)
        assert not re.search(r"\b(?:Supabase|FastAPI|SQLite|JWT|RLS|RPC)\b|Cloud Development|Executive Workspace",
                             page.locator("body").inner_text(),re.IGNORECASE), module
    page.locator('#cloud-nav [data-cloud-page="pod"]').click()
    page.locator('[data-pod-filter="pending"]').click()
    expect(page.locator('#cloud-page-root')).to_contain_text('QA-DELIVERY')
    page.locator(f'[data-cloud-pod-open="{DELIVERED}"]').click()
    expect(page.locator('#cloud-pod-dialog')).to_be_visible()
    page.keyboard.press('Escape')
    expect(page.locator('#cloud-pod-dialog')).to_be_hidden()
    page.locator('#cloud-nav [data-cloud-page="loads"]').click();expect(page.locator('[data-cloud-rate-import]')).to_be_visible();page.locator('[data-cloud-load-add]').click();expect(page.locator('#cloud-load-dialog')).to_be_visible();expect(page.locator('#final-rate-panel')).to_be_hidden();page.locator('#cloud-load-close').click();page.locator('[data-cloud-rate-import]').click();expect(page.locator('#final-rate-panel')).to_be_visible()
    page.locator('#final-rate-file').set_input_files({'name':'demo.pdf','mimeType':'application/pdf','buffer':b'%PDF-1.4\nMock\n%%EOF'});expect(page.locator('#final-rate-preview a')).to_be_visible();page.locator('#final-rate-consent').check();page.locator('#final-rate-extract').click();expect(page.locator('#cloud-load-number')).to_have_value('AI-100');expect(page.locator('#cloud-load-carrier')).to_have_value(C);expect(page.locator('#cloud-load-broker')).to_have_value(B);assert not saved;page.locator('#cloud-load-save').click();expect(page.locator('#final-rate-message')).to_contain_text('Review all extracted details');assert not saved;page.locator('#final-rate-reviewed').check();page.locator('#cloud-load-save').click();expect(page.locator('#cloud-load-dialog')).to_be_hidden();assert saved[0]['gross_cents']==200000 and saved[0]['carrier_id']==C;print('PASS: both load modes, AI extraction review gate and existing load-save integration')
    page.locator('#cloud-nav [data-cloud-page="team"]').click();expect(page.locator('#final-team-list')).to_contain_text('Protected owner');f=page.locator('[data-final-form="invite"]');f.locator('[name=email]').fill('staff@example.test');f.get_by_role('button',name='Create Invitation').click();expect(page.locator('#final-invite-result')).to_contain_text('a'*64);print('PASS: owner settings and invitation display')
    page.locator('#cloud-nav [data-cloud-page="reports"]').click();expect(page.locator('#final-report-results')).to_contain_text('$60.00');expect(page.locator('#final-export')).to_be_enabled();expect(page.locator('.report-bars meter')).to_be_visible();print('PASS: reports, exact display, balance chart and export enabled')
    if out: page.screenshot(path=str(out/'reports.png'),full_page=True)
    page.locator('#cloud-nav [data-cloud-page="billing"]').click();expect(page.locator('#cloud-billing-composer')).to_be_visible();print('PASS: existing billing composer remains available')
    page.locator('#cloud-nav [data-cloud-page="carriers"]').click();expect(page.locator('[data-cloud-carrier-delete="'+UNUSED+'"]').first).to_be_visible()
    access=page.locator('#cloud-carrier-access-dialog')
    page.locator(f'[data-cloud-carrier-app-access="{C}"]').click()
    expect(access.locator('[data-app-access="accounts"]')).to_contain_text('No linked accounts.')
    access.locator('[data-app-access="email"]').fill(carrier_account_email)
    page.once('dialog',lambda dialog:dialog.accept())
    access.get_by_role('button',name='Grant access').click()
    expect(access.locator('[data-app-access="accounts"]')).to_contain_text(carrier_account_email)
    expect(access.locator('[data-app-access="history"]')).to_contain_text('Access granted')
    page.once('dialog',lambda dialog:dialog.accept())
    access.get_by_role('button',name=f'Revoke access for {carrier_account_email}').click()
    expect(access.locator('[data-app-access="history"]')).to_contain_text('Access revoked')
    expect(access.locator('[data-app-access="accounts"]')).to_contain_text('Revoked')
    access.get_by_role('button',name='Close mobile app access').click()
    expect(access).to_be_hidden()
    print('PASS: app access dialog, verified-email grant, linked status, revoke and history')
    page.once('dialog',lambda dialog:dialog.dismiss());n=len([c for c in calls if c[0]=='DELETE']);page.locator('[data-cloud-carrier-delete="'+UNUSED+'"]').click();assert len([c for c in calls if c[0]=='DELETE'])==n;assert not deleted
    page.once('dialog',lambda dialog:dialog.accept());page.locator('[data-cloud-carrier-delete="'+C+'"]').click();expect(page.locator('#cloud-carrier-action-error')).to_contain_text('linked records');expect(page.locator('[data-cloud-carrier-delete="'+C+'"]').first).to_be_visible()
    page.once('dialog',lambda dialog:dialog.accept());page.locator('[data-cloud-carrier-delete="'+UNUSED+'"]').click();expect(page.locator('[data-cloud-carrier-delete="'+UNUSED+'"]')).to_have_count(0);expect(page.locator('[data-cloud-carrier-delete="'+C+'"]').first).to_be_visible();assert deleted;print('PASS: carrier delete confirmation, cancel, linked-record rejection and successful refresh')
    page.locator('#cloud-nav [data-cloud-page="billing"]').click();expect(page.locator('#cloud-billing-composer')).to_be_visible()
    page.locator('[data-invoice-action="issue"]').click()
    confirm=page.locator('.invoice-dialog')
    expect(confirm).to_be_visible()
    confirm.locator('button[type="submit"]').click()
    expect(page.locator('#cloud-billing-invoice-list')).to_contain_text('INV-2026-000001')
    page.locator('[data-invoice-action="payment"]').click()
    expect(confirm.locator('[name="amount"]')).to_have_value('120.00')
    confirm.locator('[name="amount"]').fill('60.00')
    confirm.locator('button[type="submit"]').click()
    expect(page.locator('#cloud-billing-invoice-list')).to_contain_text('Partially Paid')
    if out: page.screenshot(path=str(out/'billing.png'),full_page=True)
    for width in (768,390):
        page.set_viewport_size({'width':width,'height':844})
        expect(page.locator('#cloud-menu-toggle')).to_be_visible()
        page.locator('#cloud-menu-toggle').click()
        expect(page.locator('#cloud-nav [data-cloud-page="pod"]')).to_be_visible()
        page.locator('#cloud-nav [data-cloud-page="pod"]').click()
        expect(page.locator('#cloud-page-root h1')).to_have_text('POD Management')
        expect(page.locator('#cloud-menu-toggle')).to_have_attribute('aria-expanded','false')
        assert page.evaluate('document.documentElement.scrollWidth <= innerWidth'), page.evaluate("""() => ({
            width: innerWidth, full: document.documentElement.scrollWidth,
            overflowing: Array.from(document.querySelectorAll('body *'))
                .filter(e => e.getBoundingClientRect().right > innerWidth + 1)
                .slice(0, 10).map(e => [e.tagName, e.id, e.className, Math.round(e.getBoundingClientRect().right)])
        })""")
        page.locator('#cloud-home').click()
        expect(page.locator('#cloud-page-root h1')).to_have_text('Dashboard')
        assert page.evaluate('document.documentElement.scrollWidth <= innerWidth'), width
        if out: page.screenshot(path=str(out/('dashboard-mobile.png' if width==390 else 'dashboard-tablet.png')),full_page=True)
    page.set_viewport_size({'width':1440,'height':950})
    print('PASS: grouped navigation and viewport fit at desktop, tablet, and mobile sizes')
    page.locator('#cloud-account-menu summary').click();page.locator('#cloud-signout').click();expect(page.locator('#sign-in')).to_be_visible();role='viewer';page.locator('#password').fill('demo-password');page.locator('#login').click();expect(page.locator('#cloud-nav [data-cloud-page="settings"]')).to_be_visible();expect(page.locator('#cloud-nav [data-cloud-page="billing"]')).to_have_count(0);page.locator('#cloud-nav [data-cloud-page="settings"]').click();expect(page.locator('#final-page-content')).to_contain_text('My Account');expect(page.locator('[data-final-form="invite"]')).to_have_count(0);print('PASS: viewer permission UI')
    assert not errors,errors
    page.locator('#cloud-account-menu summary').click();page.locator('#cloud-signout').click()
    for role,expected in [('manager',{'billing','loads','pod'}),('dispatcher',{'loads','pod'}),('accountant',{'billing','reports','loads','pod'})]:
        page.locator('#password').fill('demo-password')
        page.locator('#login').click()
        expect(page.locator('#cloud-page-root h1')).to_have_text('Dashboard')
        actual=set(page.locator('#cloud-nav [data-cloud-page]').evaluate_all('(buttons) => buttons.map(b=>b.dataset.cloudPage)'))
        assert expected<=actual and 'team' not in actual and ('billing' in actual)==('billing' in expected), role
        page.locator('#cloud-account-menu summary').click()
        page.locator('#cloud-signout').click()
    page.set_viewport_size({'width':390,'height':844});expect(page.locator('#login-panel')).to_be_visible()
    assert page.evaluate('document.documentElement.scrollWidth <= innerWidth')
    assert not errors,errors
    if out: page.screenshot(path=str(out/'sign-in-mobile.png'),full_page=True)
    print('PASS: Manager, Dispatcher and Accountant navigation, mobile sign-in and no JavaScript page errors')
    if os.getenv('TMS_CHECK_RUNNING_SIGNIN')=='1':
        live=browser.new_page()
        live.goto('http://127.0.0.1:8000/')
        expect(live.locator('#auth-heading')).to_have_text('Sign in to Dispatchly')
        expect(live.locator('#login')).to_be_visible()
        print('PASS: sign-in markup and assets served by running TMS')
    browser.close()
finally:pass
