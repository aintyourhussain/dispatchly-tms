/* Settings, finance reports and rate-confirmation helpers. All authority stays on the server. */
(function(global){
'use strict';
const esc=x=>String(x??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const roles=['manager','dispatcher','accountant','viewer'];
const roleLabel=role=>({owner:'Owner',manager:'Manager',dispatcher:'Dispatcher',accountant:'Accountant',viewer:'Viewer'})[role]||'Team Member';
const roleOptions=r=>roles.map(x=>`<option value="${x}" ${x===r?'selected':''}>${roleLabel(x)}</option>`).join('');
const calendar=new Intl.DateTimeFormat('en-US',{dateStyle:'medium',timeZone:'UTC'});
const moment=new Intl.DateTimeFormat('en-US',{dateStyle:'medium',timeStyle:'short'});
const date=(value,format=calendar)=>{const d=new Date(String(value??''));return Number.isFinite(d.valueOf())?format.format(d):'Date unavailable';};
const identifier=/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const carrierName=value=>value&&!identifier.test(value)?value:'Carrier name unavailable';
const norm=x=>String(x??'').toLowerCase().replace(/[^a-z0-9]/g,'');
const digits=x=>String(x??'').replace(/[^0-9]/g,'');
function matchRecord(records, hints, get){
  // All available identifiers must agree. Never pick from multiple matches.
  const pairs=Object.entries(hints).filter(([k,v])=>k==='name'?norm(v):digits(v));
  if(!pairs.length)return '';
  const matches=records.filter(r=>pairs.every(([k,v])=>{const a=get(r,k);return k==='name'?norm(a)===norm(v):digits(a)!==''&&digits(a)===digits(v);}));
  return matches.length===1?matches[0].carrier_id||matches[0].id:'';
}
function matchParties(fields,carriers,brokers){
 return {
  carrier:matchRecord(carriers.filter(c=>c.status==='active'),{name:fields.carrier_name,mc:fields.carrier_mc,usdot:fields.carrier_usdot},(r,k)=>r.carrier?.[k==='name'?'legal_name':k]),
  broker:matchRecord(brokers,{name:fields.broker_name,mc:fields.broker_mc},(r,k)=>r[k])
 };
}
async function request(ctx,path,method='GET',body){
 if(!ctx.current())throw Error('Switch back to the agency and try again.');
 const token=ctx.token();if(!token){ctx.unauthorized();throw Error('Your session has expired. Please sign in again.');}
 const headers={Authorization:'Bearer '+token,'X-Agency-ID':ctx.agency};
 if(body!==undefined)headers['Content-Type']='application/json';
 let response;
 try {response=await global.fetch(path,{method,headers,cache:'no-store',...(body!==undefined?{body:JSON.stringify(body)}:{})});}
 catch(_){throw Error('We couldn’t connect. Please try again.');}
 const data=await response.json().catch(()=>null);
 if(!ctx.current())throw Error('Switch back to the agency and try again.');
 if(response.status===401){ctx.unauthorized();throw Error('Your session has expired. Please sign in again.');}
 const status=response.status;
 if(!response.ok){
  const join=path==='/api/cloud/onboarding/accept';
  if(join&&[403,404,409,422].includes(status))throw Error('This invitation couldn’t be used. Check the code and the email it was sent to, or ask the agency owner for a new invitation.');
  if(status===403)throw Error('You don’t have permission to perform this action.');
  if(status===404)throw Error('This item is no longer available. Refresh and try again.');
  if(status===409)throw Error('This change conflicts with existing access or settings. Review your selections and try again.');
  if(status===422)throw Error('Check the information you entered and try again.');
  throw Error('We couldn’t complete your request. Please try again.');
 }
 if(!data||typeof data!=='object')throw Error('We couldn’t load the information. Please try again.');
 return data;
}

function roleGuide() {
 const descriptions=[
  ['Owner','Manage agency settings, invite team members, assign roles and oversee operations and billing.'],
  ['Manager','Manage operations, review proof of delivery, and handle invoices and payments.'],
  ['Dispatcher','View assigned carrier loads, update their status and upload proof of delivery.'],
  ['Accountant','Review operations, prepare billing, issue invoices, record payments and export reports.'],
  ['Viewer','View agency membership and account settings.']
 ];
 return `<section class="final-card"><h2>Roles &amp; Permissions</h2><div class="final-role-grid">${descriptions.map(([name,detail])=>`<div><h3>${name}</h3><p>${detail}</p></div>`).join('')}</div></section>`;
}
function teamPage() {
 return `<section class="final-card"><h2>Invite a Team Member</h2>
  <p class="final-note">Create a one-time invitation for a specific email address. It expires in seven days.</p>
  <form data-final-form="invite" class="final-form"><label>Email address<input name="email" type="email" required maxlength="254" placeholder="name@company.com"></label>
  <label>Role<select name="role">${roleOptions('dispatcher')}</select></label><button type="submit" class="btn primary">Create Invitation</button></form>
  <div id="final-invite-result" hidden><span>Share this code privately with the invited team member.</span><code id="final-invite-code"></code></div>
  </section><div id="final-team-list" aria-live="polite"><p class="record-empty">Loading team members…</p></div>${roleGuide()}`;
}
function subscriptionMarkup(subscription) {
 if(!subscription)return '';
 const status={legacy:'Active',trial:'Trial',active:'Active',cancelled:'Canceled',none:'Unavailable'}[subscription.subscription_status];
 if(!status)return '';
 return `<section class="final-card"><div class="final-section-title"><h2>Subscription &amp; Billing</h2><span class="final-pill">${status}</span></div>
 <dl class="final-definition"><div><dt>Plan</dt><dd>${esc(subscription.plan_name||'Current plan')}</dd></div>
 ${subscription.access_until?`<div><dt>Access through</dt><dd>${date(subscription.access_until,moment)}</dd></div>`:''}</dl></section>`;
}
function settingsMarkup(ctx){
 return `<div class="final-settings-grid">
   <section class="final-card"><h2>Agency Profile</h2>
    ${ctx.role==='owner'?`<form data-final-form="rename" class="final-form"><label>Agency name<input name="name" required minlength="2" maxlength="120" value="${esc(ctx.name)}"></label><button class="btn primary" type="submit">Save Name</button></form>`
    :`<p>${esc(ctx.name)}</p>`}
   </section>
   <section class="final-card"><h2>My Account</h2>
    <dl class="final-definition">${ctx.email?`<div><dt>Email</dt><dd>${esc(ctx.email)}</dd></div>`:''}<div><dt>Agency role</dt><dd>${roleLabel(ctx.role)}</dd></div></dl>
   </section>
   ${subscriptionMarkup(ctx.subscription)}
   <section class="final-card"><h2>Security</h2><p class="final-note">Keep your invitation codes private. Each invitation can be accepted only by the invited email address.</p></section>
  </div>
  <section class="final-card"><h2>Join Another Agency</h2><p class="final-note">Enter the invitation code shared by the agency owner.</p>
    <form data-final-form="join" class="final-form"><label>Invitation code<input name="code" required pattern="[A-Fa-f0-9]{64}" maxlength="64" autocomplete="off" spellcheck="false"></label>
    <button class="btn" type="submit">Join Agency</button></form></section>${roleGuide()}`;
}
function teamMarkup(data,ctx){
 if(!Array.isArray(data.members)||!Array.isArray(data.invites)||!Array.isArray(data.events))throw Error('We couldn’t load your team. Refresh the page to try again.');
 const carrierById=new Map((ctx.carriers||[]).map(c=>[c.carrier_id,c]));
 const actions={agency_application_submitted:'Agency application submitted',agency_created:'Agency created',agency_renamed:'Agency renamed',invite_created:'Invitation created',invite_accepted:'Invitation accepted',invite_revoked:'Invitation revoked',member_updated:'Team access updated',dispatcher_carrier_assigned:'Carrier access granted',dispatcher_carrier_unassigned:'Carrier access removed',dispatcher_assignment_changed:'Carrier assignments updated'};
 const members=data.members.map(m=>{
  const protectedOwner=m.role==='owner';
  const assignments=Array.isArray(m.carrier_ids)?m.carrier_ids:[];
  const selectable=(ctx.carriers||[]).filter(c=>c.status==='active'||assignments.includes(c.carrier_id));
  const assignedNames=assignments.map(id=>carrierById.get(id)?.carrier?.legal_name).filter(Boolean);
  const otherCount=assignments.length-assignedNames.length;
  return `<article class="final-member"><div class="final-section-title"><div><strong>${esc(m.email||'Team member')}</strong>
    <p class="final-note">${roleLabel(m.role)} · ${m.status==='active'?'Active':'Inactive'}</p></div>
    ${protectedOwner?'<span class="final-pill">Protected owner</span>':''}</div>
    ${protectedOwner?'':`<form data-final-form="member" data-user="${esc(m.user_id)}" class="final-form">
     <label>Role<select name="role">${roleOptions(m.role)}</select></label>
     <label>Status<select name="status"><option value="active" ${m.status==='active'?'selected':''}>Active</option><option value="inactive" ${m.status==='inactive'?'selected':''}>Inactive</option></select></label>
     <button class="btn" type="submit">Save Access</button></form>`}
    ${m.role==='dispatcher'&&m.status==='active'?`<details class="final-assignments"><summary>Carrier Assignments (${assignments.length})</summary>
     <p class="final-note">${assignedNames.map(esc).join(', ')||'No listed carrier assignments.'}${otherCount?` ${otherCount} outside this list.`:''}</p>
     ${selectable.length?`<form data-final-form="assignment" data-user="${esc(m.user_id)}" class="final-form">
      <label>Carrier<select name="carrier_id" required><option value="">Choose carrier</option>${selectable.map(c=>`<option value="${esc(c.carrier_id)}">${esc(carrierName(c.carrier?.legal_name))}${assignments.includes(c.carrier_id)?' (assigned)':''}</option>`).join('')}</select></label>
      <label>Action<select name="assigned"><option value="yes">Grant access</option><option value="no">Remove access</option></select></label>
      <button class="btn" type="submit">Update Assignment</button></form>`:'<p class="final-note">Add an active carrier to assign it here.</p>'}
     </details>`:''}</article>`;
 }).join('');
 return `<section class="final-card"><h2>Team Members <span class="final-pill">${data.members.length}</span></h2>
  ${members||'<p>No team members found.</p>'}</section>
  <section class="final-card"><h2>Pending Invitations</h2>${data.invites.map(invite=>`<div class="final-list-row">
  <div><strong>${esc(invite.email)}</strong><p class="final-note">${roleLabel(invite.role)} · Expires ${date(invite.expires_at)}</p></div>
  <button type="button" class="btn final-danger" data-final-revoke="${esc(invite.id)}">Revoke</button></div>`).join('')||'<p class="final-note">No pending invitations.</p>'}</section>
  <section class="final-card"><h2>Recent Access Changes</h2>${data.events.map(event=>`<div class="final-list-row"><span>${actions[event.action]||'Agency access changed'}</span>
  <span class="final-note">${date(event.created_at,moment)}</span></div>`).join('')||'<p class="final-note">No access changes yet.</p>'}</section>`;
}
function mountSettings(root,ctx){
 const team=ctx.page==='team'&&ctx.role==='owner';
 root.innerHTML=`<p class="final-message" id="final-settings-message" role="status" aria-live="polite"></p>${team?teamPage():settingsMarkup(ctx)}`;
 const msg=root.querySelector('#final-settings-message');let busy=false;
 const notice=(s,err=false)=>{if(ctx.current()){msg.textContent=s;msg.dataset.error=String(err);}};
 async function refresh(){if(!team)return;const data=await request(ctx,'/api/cloud/settings/team');if(ctx.current())root.querySelector('#final-team-list').innerHTML=teamMarkup(data,ctx);}
 refresh().catch(e=>{if(ctx.current()){root.querySelector('#final-team-list').textContent=e.message;notice(e.message,true);}});
 async function run(action){if(busy||!ctx.current())return;busy=true;const inputs=[...root.querySelectorAll('button,input,select')].filter(e=>!e.disabled);inputs.forEach(e=>e.disabled=true);notice('Saving…');try{await action();}catch(e){notice(e.message,true);}finally{busy=false;if(ctx.current())inputs.forEach(e=>e.disabled=false);}}
 root.addEventListener('submit',event=>{const f=event.target.closest('[data-final-form]');if(!f)return;event.preventDefault();const v=Object.fromEntries(new FormData(f));run(async()=>{
  const action=f.dataset.finalForm;
  if(action==='join'){await request(ctx,'/api/cloud/onboarding/accept','POST',{code:v.code.trim().toLowerCase()});f.reset();if(ctx.onJoin){await ctx.onJoin();}else{notice('Agency joined. Sign in again to see it in your agency list.');}return;}
  if(action==='rename'){const r=await request(ctx,'/api/cloud/settings/agency','PATCH',{name:v.name.trim()});if(!ctx.current())return;const name=r.name||v.name.trim();f.elements.name.value=name;ctx.onRename?.(name);notice('Agency name updated.');return;}
  if(action==='invite'){const r=await request(ctx,'/api/cloud/settings/invites','POST',{email:v.email.trim(),role:v.role});if(!ctx.current())return;if(!/^[0-9a-f]{64}$/.test(r.code||''))throw Error('We couldn’t load the invitation code. Review pending invitations before creating another.');root.querySelector('#final-invite-code').textContent=r.code;root.querySelector('#final-invite-result').hidden=false;f.reset();}
  if(action==='member'){if(!global.confirm('Update this team member’s agency access?')){notice('');return;}await request(ctx,'/api/cloud/settings/members/'+encodeURIComponent(f.dataset.user),'PATCH',{role:v.role,status:v.status});}
  if(action==='assignment'){await request(ctx,'/api/cloud/settings/members/'+encodeURIComponent(f.dataset.user)+'/carrier','PUT',{carrier_id:v.carrier_id,assigned:v.assigned==='yes'});}
  notice(action==='invite'?'Invitation created.':action==='assignment'?'Carrier access updated.':'Team access updated.');
  try{await refresh();}catch(_){notice('Your change was saved. Refresh the page to see the updated team.',true);}
 });});
 root.addEventListener('click',e=>{const b=e.target.closest('[data-final-revoke]');if(!b||!global.confirm('Revoke this invitation? The invitation code can no longer be used.'))return;run(async()=>{await request(ctx,'/api/cloud/settings/invites/'+encodeURIComponent(b.dataset.finalRevoke)+'/revoke','POST');notice('Invitation revoked.');try{await refresh();}catch(_){notice('The invitation was revoked. Refresh the page to update the list.',true);}});});
}
function money(s){const n=BigInt(String(s));const value=n<0n?-n:n;const a=value/100n,b=(value%100n).toString().padStart(2,'0');return (n<0n?'−$':'$')+a.toLocaleString('en-US')+'.'+b;}
function csvCell(v){let s=String(v??'');if(/^[\s]*[=+@\-\t\r]/.test(s))s="'"+s;return '"'+s.replaceAll('"','""')+'"';}
function csvReport(rows){const fields=['carrier_name','draft_count','issued_count','paid_count','void_count','draft_cents','issued_cents','recorded_cents','outstanding_cents','unknown_balance_count'];return [fields.join(','),...rows.map(r=>fields.map(k=>csvCell(r[k])).join(','))].join('\r\n');}
function outstandingChart(rows) {
 const balances=rows.map(row=>({name:carrierName(row.carrier_name),cents:BigInt(row.outstanding_cents)}))
  .filter(row=>row.cents>0n).sort((a,b)=>a.cents>b.cents?-1:a.cents<b.cents?1:0).slice(0,5);
 if(!balances.length)return '';
 const largest=balances[0].cents;
 return `<section class="final-card"><h2>Largest outstanding balances</h2>
  <p class="final-note">Up to five carriers with a known balance in this report.</p>
  <ul class="report-bars">${balances.map(row=>`<li><div><strong>${esc(row.name)}</strong><span>${money(row.cents)}</span></div>
   <meter min="0" max="10000" value="${row.cents*10000n/largest}" aria-label="${esc(row.name)} outstanding balance"></meter></li>`).join('')}</ul></section>`;
}
function mountReports(root,ctx){
 const end=new Date().toISOString().slice(0,10);const start=end.slice(0,8)+'01';let report=null,busy=false;
 root.innerHTML=`<section class="final-card"><h2>Billing period report</h2><p class="final-note">Includes invoices whose billing period ends within the chosen range and loads with delivery dates in the range. Recorded payments are current totals for those invoices, not cash received during the period.</p><form class="final-form" id="final-report-form"><label>From<input name="start" type="date" required value="${start}"></label><label>Through<input name="end" type="date" required value="${end}"></label><button class="btn primary" type="submit">Run report</button><button class="btn" type="button" id="final-export" disabled>Export CSV</button></form><p class="final-message" role="status" id="final-report-message"></p></section><div id="final-report-results"></div>`;
 const form=root.querySelector('form'),msg=root.querySelector('#final-report-message'),results=root.querySelector('#final-report-results'),exp=root.querySelector('#final-export');
 form.addEventListener('input',()=>{report=null;exp.disabled=true;results.replaceChildren();});
 form.addEventListener('submit',async e=>{e.preventDefault();if(busy)return;busy=true;report=null;exp.disabled=true;results.replaceChildren();msg.textContent='Loading report…';const params=new URLSearchParams(new FormData(form));[...form.elements].forEach(x=>x.disabled=true);try{
  const data=await request(ctx,'/api/cloud/reports/billing?'+params);if(!Array.isArray(data.rows)||!data.loads)throw Error('We couldn’t load this report. Please try again.');
  const sum=k=>data.rows.reduce((t,r)=>t+BigInt(r[k]),0n);
  const stats=[['Agency dispatch earnings',money(sum('issued_cents'))],['Recorded payments',money(sum('recorded_cents'))],['Known outstanding',money(sum('outstanding_cents'))],['Draft fees',money(sum('draft_cents'))],['Delivered loads',esc(data.loads.delivered)],['Carrier gross freight',money(data.loads.delivered_gross_cents)]];
  results.innerHTML=`<div class="final-kpis">${stats.map(([k,v])=>`<div class="final-card"><small>${k}</small><strong>${v}</strong></div>`).join('')}</div><section class="final-card"><h2>Carrier breakdown</h2><p class="final-note">${esc(sum('unknown_balance_count').toString())} historical invoices have an unknown payment balance and are excluded from known outstanding totals.</p><div class="table-wrap"><table class="data-table"><thead><tr>${['Carrier','Draft','Issued','Paid','Void','Draft fees','Issued fees','Recorded','Outstanding','Unknown balances'].map(v=>`<th>${v}</th>`).join('')}</tr></thead><tbody>${data.rows.map(r=>`<tr><td>${esc(r.carrier_name)}</td>${['draft_count','issued_count','paid_count','void_count'].map(k=>`<td>${esc(r[k])}</td>`).join('')}${['draft_cents','issued_cents','recorded_cents','outstanding_cents'].map(k=>`<td>${money(r[k])}</td>`).join('')}<td>${esc(r.unknown_balance_count)}</td></tr>`).join('')||'<tr><td colspan="10">No invoices in this period.</td></tr>'}</tbody></table></div></section>`;
  results.insertAdjacentHTML('afterbegin',`<div class="cloud-section-head"><h2>${date(data.start)} – ${date(data.end)}</h2></div>`);
  results.insertAdjacentHTML('beforeend',outstandingChart(data.rows));
  report=data;msg.textContent='Report ready.';
 }catch(e){if(ctx.current()){msg.textContent=e.message;results.replaceChildren();}}finally{busy=false;if(ctx.current()){[...form.elements].forEach(x=>x.disabled=false);exp.disabled=!report;}}});
 exp.addEventListener('click',()=>{if(!report||!ctx.current())return;const url=URL.createObjectURL(new Blob(['\ufeff'+csvReport(report.rows)],{type:'text/csv;charset=utf-8'}));const a=document.createElement('a');a.href=url;a.download=`billing-${report.start}-${report.end}.csv`;a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);});
 form.requestSubmit();
}
const api={mountSettings,mountReports,matchParties,csvReport,money};if(typeof module!=='undefined'&&module.exports)module.exports=api;else global.DispatchlyFinal=api;
})(typeof window!=='undefined'?window:globalThis);
