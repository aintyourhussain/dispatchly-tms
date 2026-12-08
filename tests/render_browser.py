from playwright.sync_api import sync_playwright
from pathlib import Path
import httpx, base64
p=Path(__file__).resolve().parents[1]
html=(p/'static/index.html').read_text()
css=(p/'static/styles.css').read_text()
js=(p/'static/app.js').read_text()
logo='data:image/png;base64,'+base64.b64encode((p/'static/assets/original-truck-mark.png').read_bytes()).decode('ascii')
html=html.replace('<link rel="stylesheet" href="/static/styles.css" />','<style>'+css+'</style>')
html=html.replace('/static/assets/original-truck-mark.png',logo)
logofull='data:image/png;base64,'+base64.b64encode((p/'static/assets/original-logo-crop.png').read_bytes()).decode('ascii')
js=js.replace('/static/assets/original-logo-crop.png',logofull)
shim='''<script>
window.fetch=async function(url,opts={}) {
  const result=await window.pyRequest(String(url),{method:opts.method||'GET',body:typeof opts.body==='string'?opts.body:null,headers:opts.headers||{}});
  return new Response(result.body,{status:result.status,headers:{'Content-Type':result.contentType}});
};
</script>'''
html=html.replace('<script src="/static/app.js"></script>',shim+'<script>'+js+'</script>')

def pyrequest(url,opts):
    # Browser networking is restricted in this environment, so proxy test fetches via Python.
    with httpx.Client(base_url='http://127.0.0.1:8000',timeout=10) as c:
        r=c.request(opts.get('method','GET'),url,content=opts.get('body'),headers=opts.get('headers') or {})
        return {'status':r.status_code,'body':r.text,'contentType':r.headers.get('content-type','application/json')}

with sync_playwright() as x:
    b=x.chromium.launch(headless=True,executable_path='/usr/bin/chromium',args=['--no-sandbox'])
    page=b.new_page(viewport={'width':1440,'height':1000},device_scale_factor=1)
    page.expose_function('pyRequest',pyrequest)
    errors=[]
    page.on('pageerror',lambda exc:errors.append(str(exc)))
    page.set_content(html,wait_until='load')
    page.wait_for_timeout(1400)
    print('DASHBOARD:',page.locator('h1').all_inner_texts(), 'ERRORS',errors[:5]);
    page.screenshot(path=str(p/'preview-executive-dashboard.png'),full_page=True)
    for label in ['Loads','Dispatch board','Carriers','Fleet','Drivers','Brokers','Documents','Billing','Reports','Settings']:
        page.get_by_role('button',name=label,exact=True).first.click()
        page.wait_for_timeout(350)
        print(label,':',page.locator('h1').first.inner_text(),'errors',len(errors))
        if label=='Billing':
            page.screenshot(path=str(p/'preview-weekly-billing.png'),full_page=True)
            page.get_by_role('button',name='Preview billable loads').click()
            page.wait_for_timeout(400)
            print('PREVIEW TEXT',page.locator('.billing-layout').inner_text()[-500:])
            page.screenshot(path=str(p/'preview-billing-calendar.png'),full_page=True)
            page.get_by_role('button',name='Generate weekly invoice').click()
            page.wait_for_timeout(700)
            if page.locator('.modal h2').count():
                print('CREATED INVOICE:',page.locator('.modal h2').first.inner_text())
                page.screenshot(path=str(p/'preview-invoice-modal.png'),full_page=False)
                page.once('dialog',lambda d:d.accept())
                page.get_by_role('button',name='Delete draft').click()
                page.wait_for_timeout(450)
                print('DRAFT CLEANUP',page.locator('#invoice-register .data-table tbody tr').count())
        if label=='Loads':page.screenshot(path=str(p/'preview-load-register.png'),full_page=True)
    page.get_by_role('button',name='Loads',exact=True).first.click();page.wait_for_timeout(400)
    page.get_by_role('button',name='Details').first.click();page.wait_for_timeout(450)
    print('LOAD DETAIL',page.locator('.modal h2').first.inner_text())
    page.screenshot(path=str(p/'preview-load-details.png'),full_page=False)
    print('ERRORS',errors)
    b.close()
