"""End-to-end local API checks, including weekly invoice PDF export."""
import os, tempfile, sys, io
from pathlib import Path
from datetime import date,timedelta
from fastapi.testclient import TestClient
from reportlab.pdfgen import canvas
from pypdf import PdfReader

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
with tempfile.TemporaryDirectory() as directory:
    os.environ['DISPATCHLY_DATA_DIR']=directory
    from app import app
    cl=TestClient(app)
    def call(method,url,expected=200,**kwargs):
        res=getattr(cl,method)(url,**kwargs)
        assert res.status_code==expected, (method,url,res.status_code,res.text[:400])
        return res
    assert call('get','/api/health').json()['status']=='ok'
    carriers=call('get','/api/carriers').json()
    assert len(carriers)==0
    ca=call('post','/api/carriers',201,json={'name':'HarborLine Carrier LLC','fee_type':'percentage','fee_percent':8.5}).json()['id']
    dr=call('post','/api/drivers',201,json={'name':'Jan Parker','carrier_id':ca}).json()['id']
    tr=call('post','/api/trucks',201,json={'unit_number':'UNIT-88','carrier_id':ca,'equipment':'Dry Van'}).json()['id']
    bk=call('post','/api/brokers',201,json={'name':'Lakeside Broker LLC'}).json()['id']
    today=date.today();mon=today-timedelta(days=today.weekday());sun=mon+timedelta(days=6)
    ld=call('post','/api/loads',201,json={'carrier_id':ca,'broker_id':bk,'load_number':'UNIT-TEST-1001','origin':'Savannah, GA','destination':'Tallahassee, FL','pickup_date':mon.isoformat(),'delivery_date':today.isoformat(),'gross':2300}).json()['id']
    ca_other=call('post','/api/carriers',201,json={'name':'Other Fleet LLC','fee_type':'percentage','fee_percent':5}).json()['id']
    wrongTruck=call('post','/api/trucks',201,json={'unit_number':'OTHER-99','carrier_id':ca_other,'equipment':'Dry Van'}).json()['id']
    call('post',f'/api/loads/{ld}/assign',422,json={'truck_id':wrongTruck,'driver_id':dr})
    call('post',f'/api/loads/{ld}/status',422,json={'status':'dispatched'})
    call('post',f'/api/loads/{ld}/assign',json={'truck_id':tr,'driver_id':dr})
    for st in ['dispatched','picked_up','in_transit','delivered']:
        call('post',f'/api/loads/{ld}/status',json={'status':st})
    query=f'/api/billing/preview?carrier_id={ca}&period_start={mon}&period_end={sun}'
    pre=call('get',query).json()
    assert len(pre['eligible'])==0 and pre['unready'][0]['reason']=='POD not verified'
    pdf=io.BytesIO();cv=canvas.Canvas(pdf);cv.drawString(30,750,'Sample POD for automated test only');cv.save();pdf.seek(0)
    call('post',f'/api/loads/{ld}/pod',files={'file':('POD.pdf',pdf.getvalue(),'application/pdf')})
    call('post',f'/api/loads/{ld}/pod-verify')
    # Second delivered load from a different broker in the same billing week.
    dr2=call('post','/api/drivers',201,json={'name':'Morgan Lee','carrier_id':ca}).json()['id']
    tr2=call('post','/api/trucks',201,json={'unit_number':'UNIT-89','carrier_id':ca,'equipment':'Dry Van'}).json()['id']
    bk2=call('post','/api/brokers',201,json={'name':'Second Broker LLC'}).json()['id']
    ld2=call('post','/api/loads',201,json={'carrier_id':ca,'broker_id':bk2,'load_number':'UNIT-TEST-1002','origin':'Miami, FL','destination':'Tampa, FL','pickup_date':mon.isoformat(),'delivery_date':today.isoformat(),'gross':1200}).json()['id']
    call('post',f'/api/loads/{ld2}/assign',json={'truck_id':tr2,'driver_id':dr2})
    for st in ['dispatched','picked_up','delivered']:
        call('post',f'/api/loads/{ld2}/status',json={'status':st})
    call('post',f'/api/loads/{ld2}/pod',files={'file':('SecondPOD.pdf',pdf.getvalue(),'application/pdf')})
    call('post',f'/api/loads/{ld2}/pod-verify')
    pre=call('get',query).json()
    assert len(pre['eligible'])==2 and pre['total_gross_cents']==350000
    assert pre['total_fee_cents']==29750,pre['total_fee_cents']
    created=call('post','/api/invoices',201,json={'carrier_id':ca,'period_start':mon.isoformat(),'period_end':sun.isoformat()}).json()
    inv=created['id']
    call('post','/api/invoices',409,json={'carrier_id':ca,'period_start':mon.isoformat(),'period_end':sun.isoformat()})
    details=call('get',f'/api/invoices/{inv}').json()
    assert details['fee_cents']==29750 and len(details['lines'])==2
    pdf_response=call('get',f'/api/invoices/{inv}/pdf')
    (Path(directory)/'test-invoice.pdf').write_bytes(pdf_response.content)
    assert pdf_response.content.startswith(b'%PDF')
    text=' '.join(p.extract_text() or '' for p in PdfReader(io.BytesIO(pdf_response.content)).pages)
    for term in ['Dispatcher Invoice','Billing Period:','HarborLine Carrier LLC','UNIT-TEST-1001','UNIT-TEST-1002','Second Broker LLC','297.50']:
        assert term in text, (term,text[:1800])
    call('post',f'/api/invoices/{inv}/issue')
    call('post',f'/api/invoices/{inv}/mark-paid')
    assert call('get','/api/overview').json()['billed_cents']==29750
    # Flat weekly: percentage must NOT be added on top of weekly amount.
    flat_ca=call('post','/api/carriers',201,json={'name':'Flatline Freight LLC','fee_type':'flat','weekly_fee':300}).json()['id']
    flat=call('get',f'/api/billing/preview?carrier_id={flat_ca}&period_start={mon}&period_end={sun}').json()
    assert flat['total_fee_cents']==30000 and flat['fee_type']=='flat'
    created_flat=call('post','/api/invoices',201,json={'carrier_id':flat_ca,'period_start':mon.isoformat(),'period_end':sun.isoformat()}).json()
    assert call('get',f'/api/invoices/{created_flat["id"]}').json()['fee_cents']==30000
    print('PASS: carrier → fleet → broker → load → dispatch → POD → weekly billing → PDF → paid')
    print('PASS: carrier-bound equipment; double-invoicing blocked; flat weekly fee not double-charged')
