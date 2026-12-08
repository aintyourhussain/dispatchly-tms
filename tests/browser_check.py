from playwright.sync_api import sync_playwright
from pathlib import Path
import time
p=Path(__file__).resolve().parents[1]
with sync_playwright() as x:
    browser=x.chromium.launch(headless=True,executable_path='/usr/bin/chromium',args=['--no-sandbox'])
    page=browser.new_page(viewport={'width':1450,'height':980},device_scale_factor=1)
    errors=[]
    page.on('pageerror',lambda exc:errors.append(str(exc)))
    page.goto('http://127.0.0.1:8000/',wait_until='networkidle')
    page.screenshot(path=str(p/'preview-executive-dashboard.png'),full_page=True)
    print('TITLE',page.title(),'OVERVIEW',page.locator('h1').first.inner_text(),'ERRORS',errors)
    for label in ['Loads','Dispatch board','Carriers','Fleet','Drivers','Brokers','Documents','Billing','Reports','Settings']:
        page.get_by_role('button',name=label,exact=True).first.click()
        page.wait_for_timeout(200)
        print(label,'h1=',page.locator('h1').first.inner_text(),'pageerrors=',len(errors))
        if label=='Billing':
            page.screenshot(path=str(p/'preview-weekly-billing.png'),full_page=True)
            page.get_by_role('button',name='Preview billable loads').click()
            page.wait_for_timeout(300)
            print('Billing preview:',page.get_by_text('Estimated dispatch amount due').count(),page.get_by_text('Generate weekly invoice').count())
            page.screenshot(path=str(p/'preview-billing-calendar.png'),full_page=True)
    print('FINAL ERRORS',errors)
    browser.close()
