const assert=require('node:assert/strict');
const {parseCents,statusLabel,mount}=require('../static/cloud-invoice-actions.js');
for(const [v,c] of [['120',12000],[' 1.5 ',150],['0.01',1],['0002.09',209]])assert.equal(parseCents(v),c);
for(const v of ['-1','0','1.999','1e2','1,000','NaN','', '9007199254740992'])assert.throws(()=>parseCents(v));
assert.equal(statusLabel({status:'issued',fee_cents:12000,recorded_payment_cents:3000}),'Partially Paid');

function element(){
  return {
    dataset:{}, listeners:{}, classList:{toggle(){}}, open:false,
    addEventListener(name,fn){this.listeners[name]=fn;},
    replaceChildren(){this.innerHTML='';},
    showModal(){this.open=true;},
    close(){this.open=false;this.listeners.close?.();},
  };
}

(async()=>{
  const id='dddddddd-dddd-4ddd-8ddd-dddddddddddd', agency='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  let current=true, calls=0, refreshed=0, status='draft';
  const nodes = Object.fromEntries(['dialog','h2','form','.invoice-dialog-content','.invoice-dialog-message',
    '.invoice-notice','[data-invoice-cancel]','[type="submit"]'].map(selector=>[selector,element()]));
  nodes.form.elements=[];
  const button={dataset:{invoiceId:id,invoiceAction:'issue'},disabled:false,isConnected:true};
  const root={...element(),contains:()=>true,ownerDocument:{createElement:()=>({querySelector:key=>nodes[key]})},insertAdjacentElement(){}};
  global.fetch=async (url,opts)=>{
    calls++;
    assert.equal(opts.headers['X-Agency-ID'],agency);
    assert.equal(opts.headers.Authorization,'Bearer QA');
    assert.equal(opts.body,undefined);
    assert.equal(url,`/api/cloud/invoices/${id}/issue`);
    return {ok:true,status:200,json:async()=>({id,agency_id:agency,status:'issued',invoice_number:'INV-2026-000001'})};
  };
  mount(root,{isCurrent:()=>current,agencyId:agency,getToken:()=> 'QA',onUnauthorized:()=>{},
    refresh:async()=>{refreshed++;status='issued';},getInvoice:()=>({status,fee_cents:12000})});
  const event={target:{closest:()=>button}};
  await root.listeners.click(event);
  assert.equal(nodes.dialog.open,true);
  assert.equal(calls,0);
  nodes['[data-invoice-cancel]'].listeners.click();
  assert.equal(nodes.dialog.open,false);
  assert.equal(calls,0);
  await root.listeners.click(event);
  await nodes.form.listeners.submit({preventDefault(){}});
  assert.equal(calls,1);
  assert.equal(refreshed,1);
  assert.match(nodes['.invoice-notice'].textContent,/INV-2026-000001/);
  await root.listeners.click(event);
  assert.equal(nodes.dialog.open,false);
  current=false;
  await root.listeners.click(event);
  assert.equal(calls,1);
  console.log('PASS invoice cents, partial-payment label, confirmation, refresh and stale-workspace guard');
})().catch(e=>{console.error(e);process.exitCode=1;});
