/* Separate platform governance workspace. User JWT only, never a service-role key. */
(()=>{
'use strict';
const $=id=>document.getElementById(id), esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const labels={approve:'Approve · start 14-day trial',reject:'Reject application',suspend:'Suspend agency',resume:'Resume agency',activate_subscription:'Activate / renew subscription',set_trial:'Set trial',cancel_subscription:'Cancel subscription'};
let ctx=null, rows=[], cursor=null, selected=null, generation=0, plans=[], editingPlan=null, receiptAgency=null;
let listRequest=null, filters={query:null,review_status:null};
const money=v=>{try{const n=BigInt(v??0);return '$'+(n/100n).toLocaleString('en-US')+'.'+String(n%100n).padStart(2,'0');}catch(_){return '—';}};
const dates = new Intl.DateTimeFormat('en-US',{month:'short',day:'numeric',year:'numeric'});
function date(value) {
 const parsed = new Date(/^\d{4}-\d{2}-\d{2}$/.test(value||'') ? value+'T12:00:00' : value);
 return !value || !Number.isFinite(parsed.getTime()) ? '—' : dates.format(parsed);
}
const labelsForStatus = {pending:'Pending',approved:'Approved',rejected:'Rejected',legacy:'Active',active:'Active',none:'No subscription',trial:'Trial',cancelled:'Canceled',suspended:'Suspended'};
const statusLabel = value => labelsForStatus[value] || '—';
function failure(status) {
 if(status===401)return 'Your session has expired. Please sign in again.';
 if(status===403)return 'You don’t have permission to perform this action.';
 if(status===404)return 'This agency or record is no longer available.';
 if(status===409)return 'This record changed or is no longer eligible. Refresh before retrying.';
 if(status===422)return 'Check the information you entered and try again.';
 return 'We couldn’t complete your request. Please try again.';
}
function msg(t,e=false){$('platform-message').textContent=t;$('platform-message').dataset.error=String(e);}
async function api(path,options={}){const token=ctx?.getToken();if(!token)throw Error('Sign in again');let res;try{res=await fetch('/api/cloud/platform'+path,{cache:'no-store',...options,headers:{Authorization:'Bearer '+token,'Content-Type':'application/json'}});}catch(error){if(error.name==='AbortError')throw error;throw Error('We couldn’t connect. Please try again.');}const data=await res.json().catch(()=>({}));if(!res.ok){const e=Error(failure(res.status));e.status=res.status;throw e;}return data;}
function access(r){return r.review_status==='pending'?'Pending approval':r.review_status==='rejected'?'Rejected':r.status==='suspended'?'Suspended':!r.entitled?'Subscription inactive':'Active';}
function applicationDetails(applicants){
 return '<h3>Applicant details</h3>'+((applicants||[]).map(a=>`<article><strong>${esc(a.name||'Name unavailable')}</strong><p>${esc([a.company,a.job_title].filter(Boolean).join(' · ')||'Company details unavailable')}</p></article>`).join('')||'<p>No signup profile is available.</p>');
}
function render(){
 $('platform-rows').innerHTML=rows.map(r=>`<tr><td><strong>${esc(r.name)}</strong><small>${esc((r.owner_emails||[]).join(', '))}</small></td><td>${statusLabel(r.review_status)}</td><td>${esc(access(r))}</td><td>${esc(r.plan_name||'No plan')} · ${statusLabel(r.subscription_status)}<small>${money(r.monthly_cents)}/mo · ${r.access_until?esc(date(r.access_until)):'No expiry'}</small></td><td>${esc(r.member_count)}</td><td><button data-change="${esc(r.id)}">Manage</button> <button data-history="${esc(r.id)}">Details and activity</button> <button data-receipt="${esc(r.id)}">Record Payment</button></td></tr>`).join('')||'<tr><td colspan="6">No matching agencies.</td></tr>';
}
async function load(more=false){
 if(!ctx||(more&&!cursor))return;
 listRequest?.abort();
 const controller=new AbortController(), g=generation;
 listRequest=controller;
 $('platform-refresh').disabled=true;
 $('platform-more').disabled=true;
 msg('Loading agencies…');
 try{
  const data=await api('/agency-search',{method:'POST',signal:controller.signal,body:JSON.stringify({...filters,after:more?cursor:null})});
  if(g!==generation||listRequest!==controller)return;
  if(!Array.isArray(data.rows)||!data.summary||(data.next_cursor!==null&&typeof data.next_cursor!=='string'))throw Error('We couldn’t load your agencies. Please try again.');
  rows=more?[...rows,...data.rows]:data.rows;
  cursor=data.next_cursor;
  const s=data.summary;
  $('platform-summary').innerHTML=[['Registered agencies',s.agencies],['Pending review',s.pending],['Active access',s.active],['Blocked access',s.blocked],['Estimated monthly recurring revenue',money(s.estimated_mrr_cents)],['Payments received this month (UTC)',money(s.recorded_receipts_month_cents)]].map(([k,v])=>`<article><small>${esc(k)}</small><strong>${esc(v)}</strong></article>`).join('');
  $('platform-more').hidden=!cursor;
  render();
  msg(`${rows.length} ${rows.length===1?'agency':'agencies'} shown.`);
 }catch(e){
  if(g===generation&&listRequest===controller){msg(e.message,true);if(e.status===401)ctx?.onSignOut();}
 }finally{
  if(g===generation&&listRequest===controller){listRequest=null;$('platform-refresh').disabled=false;$('platform-more').disabled=false;}
 }
}
$('platform-filters').onsubmit=e=>{
 e.preventDefault();
 filters={query:$('platform-search').value.trim()||null,review_status:$('platform-review-filter').value||null};
 rows=[];cursor=null;$('platform-rows').replaceChildren();$('platform-more').hidden=true;
 load();
};
function fields(){const action=$('platform-action').value;const sub=['activate_subscription','set_trial'].includes(action);$('platform-subscription-fields').hidden=!sub;for(const id of ['platform-plan','platform-price','platform-until'])$(id).required=sub;if(action==='set_trial')$('platform-price').value='0';$('platform-price').readOnly=action==='set_trial';}
function manage(r){selected=r;$('platform-preset').innerHTML='<option value="">Custom plan</option>'+plans.filter(p=>p.enabled).map(p=>`<option value="${esc(p.id)}">${esc(p.name)} — ${money(p.monthly_cents)}/mo</option>`).join('');const actions=r.review_status==='pending'?['approve','reject']:r.review_status==='rejected'?['approve']:[r.status==='active'?'suspend':'resume','activate_subscription','set_trial',...(['active','trial','legacy'].includes(r.subscription_status)?['cancel_subscription']:[])];$('platform-dialog-title').textContent=r.name;$('platform-dialog-info').textContent='Access changes take effect as soon as they are saved. Enter a reason for the activity history.';$('platform-action').innerHTML=actions.map(a=>`<option value="${a}">${esc(labels[a])}</option>`).join('');$('platform-reason').value='';$('platform-plan').value=r.plan_name||'';$('platform-price').value=String(Number(r.monthly_cents||0)/100);const dt=new Date(Date.now()+30*86400000);$('platform-until').value=new Date(dt-dt.getTimezoneOffset()*60000).toISOString().slice(0,16);$('platform-dialog-message').textContent='';fields();$('platform-dialog').showModal();}
$('platform-action').onchange=fields;$('platform-refresh').onclick=()=>load();$('platform-more').onclick=()=>load(true);$('platform-signout').onclick=()=>ctx?.onSignOut();$('platform-workspace').onclick=()=>ctx?.openWorkspace();$('platform-cancel').onclick=()=>{if(!$('platform-save').disabled)$('platform-dialog').close();};$('platform-dialog').addEventListener('cancel',e=>{if($('platform-save').disabled)e.preventDefault();});$('platform-history-close').onclick=()=>$('platform-history-dialog').close();
$('platform-rows').onclick=async e=>{const b=e.target.closest('button');if(!b||!ctx)return;const r=rows.find(x=>x.id===(b.dataset.change||b.dataset.history||b.dataset.receipt));if(!r)return;if(b.dataset.change){manage(r);return;}if(b.dataset.receipt){receiptAgency=r;$('platform-receipt-agency').textContent=r.name;$('platform-receipt-form').reset();$('platform-receipt-date').value=new Date().toISOString().slice(0,10);$('platform-receipt-msg').textContent='';$('platform-receipt-dialog').showModal();return;}const g=generation;$('platform-history-content').textContent='Loading…';$('platform-history-dialog').showModal();try{const d=await api('/agencies/'+encodeURIComponent(r.id)+'/history');if(g!==generation)return;const history=(d.events||[]).map(x=>`<article><strong>${esc(labels[x.action]||'Agency updated')}</strong><p>${esc(x.reason)}</p><small>${date(x.created_at)}</small><p>${statusLabel(x.before_state?.subscription_status)} → ${statusLabel(x.after_state?.subscription_status)} · ${statusLabel(x.before_state?.agency_status)} → ${statusLabel(x.after_state?.agency_status)}</p></article>`).join('')||'<p>No platform changes recorded.</p>';$('platform-history-content').innerHTML=applicationDetails(d.applicants)+'<h3>Platform changes</h3>'+history;$('platform-history-content').insertAdjacentHTML('beforeend','<h3>Recorded subscription receipts</h3>'+((d.receipts||[]).map(x=>`<article><strong>${money(x.amount_cents)}</strong><p>${date(x.received_date)} · ${esc(x.reference)}</p></article>`).join('')||'<p>No recorded receipts.</p>'));}catch(err){if(g===generation)$('platform-history-content').textContent=err.message;}};
$('platform-change').onsubmit=async e=>{e.preventDefault();if(!selected||!ctx||$('platform-save').disabled)return;const r=selected,g=generation,action=$('platform-action').value,body={revision:r.revision,action,reason:$('platform-reason').value.trim()};if(['activate_subscription','set_trial'].includes(action)){const price=$('platform-price').value;if(!/^\d+(\.\d{1,2})?$/.test(price)){ $('platform-dialog-message').textContent='Enter a valid USD amount.';return;}body.plan=$('platform-plan').value.trim();body.monthly_cents=Math.round(Number(price)*100);const dt=new Date($('platform-until').value);if(!Number.isFinite(dt.getTime()))return;body.access_until=dt.toISOString();}if(!confirm('Apply '+labels[action]+' to '+r.name+'?'))return;$('platform-save').disabled=true;try{await api('/agencies/'+encodeURIComponent(r.id)+'/change',{method:'POST',body:JSON.stringify(body)});if(g!==generation)return;$('platform-dialog').close();await load();}catch(err){if(g===generation)$('platform-dialog-message').textContent=err.message+'; close and refresh before retrying.';}finally{if(g===generation)$('platform-save').disabled=false;}};
function cents(v){if(!/^\d+(\.\d{1,2})?$/.test(v))throw Error('Enter a valid USD amount.');return Math.round(Number(v)*100);}
function planForm(p=null){editingPlan=p;$('platform-plan-name').value=p?.name||'';$('platform-plan-monthly').value=p?String(Number(p.monthly_cents)/100):'';$('platform-plan-enabled').checked=p?p.enabled:true;$('platform-plan-msg').textContent='';}
async function getPlans(){const g=generation;const d=await api('/plans');if(g!==generation)return;if(!Array.isArray(d.plans))throw Error('We couldn’t load subscription plans. Please try again.');plans=d.plans;$('platform-plans-list').innerHTML=plans.map(p=>`<article><strong>${esc(p.name)}</strong> · ${money(p.monthly_cents)}/mo · ${p.enabled?'Available':'Disabled'} <button data-edit-plan="${esc(p.id)}" type="button">Edit</button></article>`).join('')||'<p>No templates yet. Create your first plan.</p>';}
$('platform-plans').onclick=async()=>{planForm();$('platform-plans-dialog').showModal();try{await getPlans();}catch(e){$('platform-plan-msg').textContent=e.message;}};
$('platform-plans-list').onclick=e=>{const b=e.target.closest('[data-edit-plan]');if(b)planForm(plans.find(p=>p.id===b.dataset.editPlan)||null);};$('platform-new-plan').onclick=()=>planForm();$('platform-plan-close').onclick=()=>{if(!$('platform-plan-save').disabled)$('platform-plans-dialog').close();};$('platform-preset').onchange=()=>{const p=plans.find(x=>x.id===$('platform-preset').value&&x.enabled);if(p){$('platform-plan').value=p.name;$('platform-price').value=String(Number(p.monthly_cents)/100);if($('platform-action').value==='set_trial')$('platform-price').value='0';}};
$('platform-plan-form').onsubmit=async e=>{e.preventDefault();if(!ctx||$('platform-plan-save').disabled)return;const g=generation;try{const body={id:editingPlan?.id||null,revision:editingPlan?.revision??null,name:$('platform-plan-name').value.trim(),monthly_cents:cents($('platform-plan-monthly').value),enabled:$('platform-plan-enabled').checked};$('platform-plan-save').disabled=true;await api('/plans',{method:'POST',body:JSON.stringify(body)});if(g!==generation)return;await getPlans();planForm();$('platform-plan-msg').textContent='Plan saved.';}catch(err){if(g===generation)$('platform-plan-msg').textContent=err.message;}finally{if(g===generation)$('platform-plan-save').disabled=false;}};
$('platform-receipt-close').onclick=()=>{if(!$('platform-receipt-save').disabled)$('platform-receipt-dialog').close();};$('platform-receipt-form').onsubmit=async e=>{e.preventDefault();if(!ctx||!receiptAgency||$('platform-receipt-save').disabled)return;const g=generation;try{const body={reference:$('platform-receipt-ref').value.trim(),amount_cents:cents($('platform-receipt-amount').value),received_date:$('platform-receipt-date').value};if(!confirm('Record this received subscription payment?'))return;$('platform-receipt-save').disabled=true;await api('/agencies/'+encodeURIComponent(receiptAgency.id)+'/receipts',{method:'POST',body:JSON.stringify(body)});if(g!==generation)return;$('platform-receipt-dialog').close();await load();}catch(err){if(g===generation)$('platform-receipt-msg').textContent=err.message;}finally{if(g===generation)$('platform-receipt-save').disabled=false;}};
for(const [d,b] of [['platform-plans-dialog','platform-plan-save'],['platform-receipt-dialog','platform-receipt-save']])$(d).addEventListener('cancel',e=>{if($(b).disabled)e.preventDefault();});
window.DispatchlyPlatform={open(options){document.title='Platform Administration | Dispatchly TMS';ctx=options;generation++;rows=[];cursor=null;listRequest?.abort();listRequest=null;selected=null;$('platform-save').disabled=false;filters={query:null,review_status:null};$('platform-filters').reset();$('platform-more').hidden=true;$('platform-workspace').hidden=!options.hasWorkspace;document.body.classList.add('platform-active');$('platform-shell').hidden=false;getPlans().catch(()=>{});return load();},close(){generation++;ctx=null;rows=[];cursor=null;listRequest?.abort();listRequest=null;selected=null;plans=[];editingPlan=null;receiptAgency=null;$('platform-plans-list').textContent='';$('platform-plan-save').disabled=false;$('platform-receipt-save').disabled=false;$('platform-plans-dialog').close();$('platform-receipt-dialog').close();$('platform-rows').textContent='';$('platform-summary').textContent='';$('platform-history-content').textContent='';$('platform-reason').value='';$('platform-dialog').close();$('platform-history-dialog').close();$('platform-shell').hidden=true;document.body.classList.remove('platform-active');}};
})();
