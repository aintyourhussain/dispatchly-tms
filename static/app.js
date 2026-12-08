/* Dispatchly TMS single-workspace client. */
(() => {
'use strict';
const S={page:'overview',data:{},preview:null,period:{},filter:{},modalFocus:null,busy:false,navigation:0};
const root=document.getElementById('page-root'), modalRoot=document.getElementById('modal-root');
const paths={
  overview:'<rect x="3" y="3" width="7" height="7" rx="1"/><rect x="14" y="3" width="7" height="7" rx="1"/><rect x="3" y="14" width="7" height="7" rx="1"/><rect x="14" y="14" width="7" height="7" rx="1"/>',
  loads:'<rect x="4" y="4" width="16" height="16" rx="2"/><path d="M4 9h16M8 13h3M8 17h7"/>',
  dispatch:'<circle cx="5" cy="6" r="2"/><circle cx="19" cy="18" r="2"/><path d="M7 6h9a3 3 0 0 1 0 6H8a3 3 0 1 0 0 6h9"/>',
  carriers:'<path d="M3 21V5l9-3 9 3v16M3 10h18M7 14h2m6 0h2m-10 4h2m6 0h2M10 21v-5h4v5"/>',
  fleet:'<path d="M2 6h12v11H2zM14 10h4l4 4v3h-8M6 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4m12 0a2 2 0 1 0 0-4 2 2 0 0 0 0 4"/>',
  drivers:'<circle cx="9" cy="8" r="4"/><path d="M2 21v-2a7 7 0 0 1 14 0v2M17 5a4 4 0 0 1 0 7m1 3a6 6 0 0 1 4 6"/>',
  brokers:'<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M7 9h6m-6 4h10M7 17h7"/>',
  documents:'<path d="M6 2h8l5 5v15H6zM14 2v6h5M9 12h7m-7 4h7"/>',
  billing:'<rect x="3" y="5" width="18" height="15" rx="2"/><path d="M3 9h18M7 15h5M16 15h2"/>',
  reports:'<path d="M4 20V11m6 9V5m6 15v-8m5 8H2"/>',
  settings:'<circle cx="12" cy="12" r="3"/><path d="M19 13l2-1-2-1-1-3 1-2-3-2-2 2h-4L8 4 5 6l1 3-2 2-2 1 2 2 2 1-1 3 3 2 2-2h4l2 2 3-2-1-3z"/>',
  plus:'<path d="M12 5v14M5 12h14"/>',calendar:'<rect x="3" y="5" width="18" height="16" rx="2"/><path d="M7 3v4m10-4v4M3 10h18"/>',
  arrow:'<path d="M4 12h16m-7-7 7 7-7 7"/>',check:'<path d="m4 12 5 5L20 6"/>',file:'<path d="M6 2h9l4 4v16H6zM15 2v5h4M9 12h7m-7 4h7"/>',
  dollar:'<path d="M12 2v20m5-15H9a3 3 0 0 0 0 6h6a3 3 0 0 1 0 6H7"/>',
  warning:'<path d="m12 2 10 19H2zM12 9v5m0 4h.01"/>',close:'<path d="M5 5l14 14M19 5 5 19"/>',
  search:'<circle cx="11" cy="11" r="7"/><path d="m16 16 5 5"/>',view:'<path d="M2 12s4-7 10-7 10 7 10 7-4 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/>',
  clock:'<circle cx="12" cy="12" r="9"/><path d="M12 7v5l4 2"/>',filter:'<path d="M4 6h16M7 12h10m-7 6h4"/>'
};
const navGroups=[
  ['Overview',[['overview','Dashboard']]],
  ['Operations',[['loads','Loads'],['dispatch','Dispatch Board'],['carriers','Carriers'],['brokers','Brokers'],['fleet','Fleet Management'],['drivers','Drivers'],['documents','POD Management']]],
  ['Finance',[['billing','Billing & Invoices'],['reports','Reports & Analytics']]],
  ['Administration',[['settings','Settings']]]
];
const nav=navGroups.flatMap(([,items])=>items);
function ico(name,size=18){return `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${paths[name]||paths.file}</svg>`}
function e(s){return String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
const currency=new Intl.NumberFormat('en-US',{style:'currency',currency:'USD'});
const money=c=>currency.format(Number(c||0)/100);
const dateShort=d=>{if(!d)return '—';const value=new Date(d+'T12:00:00');return Number.isNaN(value.getTime())?'—':value.toLocaleDateString('en-US',{month:'short',day:'numeric',year:'numeric'});};
const dayfmt=d=>{if(!d)return '—';let x=new Date(d+'T00:00:00');return x.toLocaleDateString('en-US',{month:'short',day:'numeric'})};
const cap=s=>s==='cancelled'?'Canceled':String(s||'').replace(/_/g,' ').replace(/\b\w/g,c=>c.toUpperCase());
function badge(status){const colors={delivered:'green',paid:'green',verified:'green',active:'green',issued:'blue',dispatched:'blue',in_transit:'purple',picked_up:'purple',booked:'orange',uploaded:'blue',pending:'orange',draft:'orange',cancelled:'red',inactive:'red',void:'red'};return `<span class="tag ${colors[status]||''}">${e(cap(status))}</span>`}
function notify(message,type='success'){const n=document.createElement('div');n.className='toast '+(type==='error'?'error':'');n.textContent=message;document.getElementById('toast-region').appendChild(n);setTimeout(()=>n.remove(),4300)}
async function api(url,opts={}){
  let response;
  try{response=await fetch(url,opts);}catch{throw Error("We couldn’t connect. Check your connection and try again.");}
  let data;
  try{data=await response.json();}catch{if(response.ok)throw Error("We couldn’t read the response. Please try again.");}
  if(response.ok)return data;
  if(response.status>=500)throw Error("The service is temporarily unavailable. Please try again.");
  if(response.status===401)throw Error("Your session has expired. Please sign in again.");
  if(response.status===403)throw Error("You don’t have permission to perform this action.");
  if(response.status===404)throw Error("The selected record couldn’t be found.");
  if(typeof data?.detail==='string')throw Error(data.detail);
  throw Error(response.status===422?"Check the information you entered and try again.":"We couldn’t complete the request. Please try again.");
}
const post=(path,obj)=>api(path,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(obj)});
const get=path=>api(path);
const dropdown=(items,selected='',placeholder='Select')=>`<option value="">${e(placeholder)}</option>`+items.map(v=>`<option value="${e(v.id)}" ${String(v.id)===String(selected)?'selected':''}>${e(v.name)}</option>`).join('');
function toISO(d){return `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`}
function week(offset=0){const d=new Date();d.setHours(12,0,0,0);d.setDate(d.getDate()-((d.getDay()+6)%7)+(offset*7));const a=new Date(d),b=new Date(d);b.setDate(a.getDate()+6);return{period_start:toISO(a),period_end:toISO(b)}}
S.period=week();
function header(eyebrow,title,subtitle,buttons=''){return `<header class="page-header"><div><div class="eyebrow">${e(eyebrow)}</div><h1>${e(title)}</h1><p>${e(subtitle)}</p></div>${buttons?`<div class="header-actions">${buttons}</div>`:''}</header>`}
function button(label,action,cls='',attrs=''){return `<button type="button" class="btn ${cls}" data-action="${action}" ${attrs}>${label}</button>`}
function setNav(){
  const navigation=document.getElementById('primary-nav');
  navigation.innerHTML=navGroups.map(([group,items])=>`<div class="workspace-nav-group"><div class="workspace-nav-label">${e(group)}</div>${items.map(([key,label])=>`<button type="button" class="nav-btn ${key===S.page?'active':''}" data-page="${key}" title="${e(label)}" aria-label="${e(label)}" ${key===S.page?'aria-current="page"':''}>${ico(key,18)}<span>${e(label)}</span></button>`).join('')}</div>`).join('');
  const title=nav.find(([key])=>key===S.page)?.[1]||'Dashboard';
  document.getElementById('breadcrumb').textContent=title;
  document.title=`${title} | Dispatchly TMS`;
}
async function refresh(revision=S.navigation){
  const [carriers,drivers,trucks,brokers,loads,invoices,overview]=await Promise.all(['/api/carriers','/api/drivers','/api/trucks','/api/brokers','/api/loads','/api/invoices','/api/overview'].map(get));
  if(revision!==S.navigation)return false;
  S.data={carriers,drivers,trucks,brokers,loads,invoices,overview};
  document.getElementById('alert-count').style.display=overview.pending_pod?'block':'none';
  return true;
}
async function navigate(page,{focus=true}={}){
  closeModal();
  const revision=++S.navigation;
  S.page=page;S.preview=null;setNav();
  root.innerHTML='<div class="record-empty" role="status">Loading workspace…</div>';
  try{
    if(await refresh(revision)){
      render();
      window.scrollTo({top:0,behavior:'instant'});
      if(focus)root.focus({preventScroll:true});
    }
  }catch(ex){
    if(revision!==S.navigation)return;
    root.innerHTML=`<div class="notice" role="alert">${e(ex.message)}</div>${button('Try again','reload-page')}`;
  }
}
function render(){setNav();const fn={overview:overviewPage,loads:loadsPage,dispatch:dispatchPage,carriers:carriersPage,fleet:fleetPage,drivers:driversPage,brokers:brokersPage,documents:documentsPage,billing:billingPage,reports:reportsPage,settings:settingsPage}[S.page]||overviewPage;root.innerHTML=fn();}
function tableHead(cols){return '<thead><tr>'+cols.map(s=>`<th>${e(s)}</th>`).join('')+'</tr></thead>'}
function tableWrap(cols,body,empty='No matching results.'){return `<div class="card"><div class="table-wrap"><table class="data-table">${tableHead(cols)}<tbody>${body||`<tr><td colspan="${cols.length}"><div class="record-empty">${e(empty)}</div></td></tr>`}</tbody></table></div></div>`}
function overviewPage(){
  const {overview:o,loads,trucks,drivers,invoices}=S.data;
  const today=toISO(new Date());
  const activeStatuses=new Set(['booked','dispatched','picked_up','in_transit']);
  const routeSchedule=(date,statuses)=>loads.filter(load=>statuses.has(load.status)&&load[date]>=today)
    .sort((left,right)=>left[date].localeCompare(right[date])||left.id-right.id).slice(0,4);
  const recent=[...loads].sort((left,right)=>right.id-left.id).slice(0,6);
  const gross=loads.reduce((sum,load)=>sum+(load.status==='delivered'?load.gross_cents:0),0);
  const paid=invoices.reduce((sum,invoice)=>sum+(invoice.status==='paid'?invoice.fee_cents:0),0);
  const metrics=[
    ['loads','Active loads',o.active_loads],['check','Delivered loads',o.delivered],['file','Pending PODs',o.pending_pod],
    ['carriers','Active carriers',o.carriers],['fleet','Active trucks',trucks.filter(item=>['active','available'].includes(item.status)).length],
    ['drivers','Active drivers',drivers.filter(item=>['active','available'].includes(item.status)).length]
  ];
  const finance=[
    ['loads','Gross freight revenue',money(gross),'Delivered loads'],['billing','Dispatch earnings',money(o.billed_cents),'Issued and paid invoices'],
    ['clock','Outstanding invoices',money(o.receivable_cents),'Issued invoices awaiting payment'],['check','Recorded payments',money(paid),'Paid invoices']
  ];
  const cards=items=>`<div class="stat-grid">${items.map(([icon,label,value,detail])=>`<article class="card stat-card"><span class="mini-icon">${ico(icon)}</span><div class="stat-label">${label}</div><div class="stat-value">${value}</div>${detail?`<small>${detail}</small>`:''}</article>`).join('')}</div>`;
  const schedule=(title,items,date,empty)=>`<section class="card card-pad"><div class="card-title"><h3>${title}</h3></div>${items.length?items.map(load=>`<button type="button" class="priority-row" data-action="open-load" data-id="${load.id}"><span class="mini-icon">${ico('calendar')}</span><span><strong>${e(load.load_number)} ? ${dateShort(load[date])}</strong><small>${e(load.origin)} ? ${e(load.destination)}</small></span><span class="arrow" aria-hidden="true">?</span></button>`).join(''):`<p class="workspace-empty">${empty}</p>`}</section>`;
  return header('Overview','Dashboard','Track dispatch activity, deliveries, and agency revenue.',
    button('Dispatch Board','go-dispatch')+button(ico('plus')+' Create Load','new-load','primary'))+
    `<section aria-labelledby="dashboard-operations"><h2 class="workspace-section-title" id="dashboard-operations">Operations</h2>${cards(metrics)}</section>`+
    `<section aria-labelledby="dashboard-finance"><h2 class="workspace-section-title" id="dashboard-finance">Finance</h2>${cards(finance)}</section>`+
    `<div class="workspace-schedule">${schedule('Upcoming pickups',routeSchedule('pickup_date',new Set(['booked','dispatched'])),'pickup_date','No upcoming pickups scheduled.')}${schedule('Upcoming deliveries',routeSchedule('delivery_date',activeStatuses),'delivery_date','No upcoming deliveries scheduled.')}</div>`+
    `<section class="card bottom-panel"><div class="card-title"><h3>Recently added loads</h3>${button('View Loads','go-loads','small')}</div><div class="table-wrap"><table class="data-table">${tableHead(['Load / Carrier','Route','Broker','Delivery date','Gross freight','Status'])}<tbody>${recent.map(load=>`<tr><td><button class="click-link" type="button" data-action="open-load" data-id="${load.id}">${e(load.load_number)}</button><span class="secondary">${e(load.carrier_name)}</span></td><td>${e(load.origin)}<span class="secondary">? ${e(load.destination)}</span></td><td>${e(load.broker_name)}</td><td>${dateShort(load.delivery_date)}</td><td><strong>${money(load.gross_cents)}</strong></td><td>${badge(load.status)}</td></tr>`).join('')||'<tr><td colspan="6"><div class="record-empty">Create a load to start tracking dispatch activity.</div></td></tr>'}</tbody></table></div></section>`;
}
function filteredLoads(){let l=S.data.loads;const q=(S.filter.q||'').toLowerCase(),st=S.filter.status||'',ca=S.filter.carrier||'';return l.filter(x=>(!q||[x.load_number,x.carrier_name,x.broker_name,x.origin,x.destination].some(k=>String(k||'').toLowerCase().includes(q)))&&(!st||x.status===st)&&(!ca||String(x.carrier_id)===ca));}
function loadsPage(){const l=filteredLoads();return header('Operations','Loads','Manage shipments from booking through delivery.',button(ico('plus')+' Create Load','new-load','primary'))+
 `<div class="card" style="margin-bottom:16px"><div class="table-actions"><div class="filters"><input class="field wide-search" id="loads-search" type="search" aria-label="Search loads" placeholder="Search loads, routes or carriers" value="${e(S.filter.q||'')}"/><select id="loads-status" class="field-select" aria-label="Filter by status"><option value="">All statuses</option>${['booked','dispatched','picked_up','in_transit','delivered','cancelled'].map(x=>`<option ${S.filter.status===x?'selected':''} value="${x}">${cap(x)}</option>`).join('')}</select><select id="loads-carrier" class="field-select" aria-label="Filter by carrier">${dropdown(S.data.carriers,S.filter.carrier,'All carriers')}</select></div><span class="tag">${l.length} ${l.length===1?'load':'loads'}</span></div></div>`+
 tableWrap(['Load #','Carrier','Broker','Route','Pickup / Delivery','Gross','Status','Action'],l.map(x=>`<tr><td><strong>${e(x.load_number)}</strong><span class="secondary">${x.driver_name?e(x.driver_name):'Unassigned'}</span></td><td>${e(x.carrier_name)}</td><td>${e(x.broker_name)}</td><td>${e(x.origin)}<span class="secondary">→ ${e(x.destination)}</span></td><td>${dateShort(x.pickup_date)}<span class="secondary">${dateShort(x.delivery_date)}</span></td><td><strong>${money(x.gross_cents)}</strong></td><td>${badge(x.status)}</td><td>${button(ico('view')+' Details','open-load','small',`data-id="${x.id}"`)}</td></tr>`).join(''))}
function dispatchPage(){const stages=[{id:'booked',name:'Booked / Ready'},{id:'dispatched',name:'Dispatched'},{id:'picked_up',name:'Picked up / In transit',extra:'in_transit'},{id:'delivered',name:'Delivered'}];const list=S.data.loads;return header('Operations','Dispatch Board','Track loads through each dispatch stage.',button(ico('plus')+' Create Load','new-load','primary'))+
 `<div class="kpi-strip"><div class="card"><small>Bookings in pipeline</small><b>${list.filter(x=>['booked','dispatched'].includes(x.status)).length}</b></div><div class="card"><small>Currently on the road</small><b>${list.filter(x=>['picked_up','in_transit'].includes(x.status)).length}</b></div><div class="card"><small>Delivered / pending billing</small><b>${list.filter(x=>x.status==='delivered'&&!x.invoiced).length}</b></div></div>`+
 `<div class="kanban">${stages.map(s=>{let col=list.filter(l=>l.status===s.id||(s.extra&&l.status===s.extra));return `<section class="kanban-column"><div class="kanban-head">${s.name}<span>${col.length}</span></div>${col.map(l=>`<article class="kanban-card" data-action="open-load" data-id="${l.id}"><div class="line-spread"><strong style="font-size:11px">${e(l.load_number)}</strong>${badge(l.status)}</div><div class="lane">${e(l.origin)}<br/><span style="color:#4ea4e6">↓</span><br/>${e(l.destination)}</div><div class="sub">${e(l.carrier_name)}</div><div class="foot"><span class="amount">${money(l.gross_cents)}</span><span class="sub">${dayfmt(l.delivery_date)}</span></div></article>`).join('')||'<div class="record-empty" style="padding:22px 6px">No loads in this stage.</div>'}</section>`}).join('')}</div>`}
function carriersPage(){return header('Operations','Carriers','Find carrier contacts, equipment, and dispatch fee agreements.',button(ico('plus')+' Add Carrier','new-carrier','primary'))+
 `<div class="carrier-grid">${S.data.carriers.map(x=>`<article class="card carrier-card" data-action="show-carrier" data-id="${x.id}"><div class="line-spread"><div class="carrier-badge">${e(x.name.split(' ').map(s=>s[0]).slice(0,2).join('').toUpperCase())}</div>${badge(x.status)}</div><h3>${e(x.name)}</h3><p>USDOT ${e(x.usdot||'—')} · ${e(x.mc||'No MC entered')}</p><div class="info-row"><span>Equipment type</span><strong>${e(x.equipment)}</strong></div><div class="info-row"><span>Trucks / Drivers</span><strong>${x.truck_count} / ${x.driver_count}</strong></div><div class="info-row"><span>Total loads</span><strong>${x.load_count}</strong></div><div class="info-row"><span>Dispatch agreement</span><strong>${x.fee_type==='percentage'?`${x.fee_bps/100}% / load`:money(x.weekly_fee_cents)+' / week'}</strong></div></article>`).join('')||'<div class="record-empty" style="grid-column:1/-1">Add a carrier to start managing its loads, trucks, and drivers.</div>'}</div>`}
function simpleListPage(key,title,desc,addLabel,addAction,cols,formatter){return header('Operations',title,desc,button(ico('plus')+' '+addLabel,addAction,'primary'))+tableWrap(cols,S.data[key].map(formatter).join(''),`No ${key} have been added yet.`);}
function fleetPage(){return simpleListPage('trucks','Fleet Management','View trucks by carrier and equipment type.','Add Truck','new-truck',['Truck / Unit','Carrier','Equipment','Availability'],x=>`<tr><td><strong>${e(x.unit_number)}</strong></td><td>${e(x.carrier_name)}</td><td>${e(x.equipment)}</td><td>${badge(x.status)}</td></tr>`)}
function driversPage(){return simpleListPage('drivers','Drivers','View driver contacts and their carriers.','Add Driver','new-driver',['Driver','Carrier','Contact','Status'],x=>`<tr><td><strong>${e(x.name)}</strong></td><td>${e(x.carrier_name)}</td><td>${e(x.phone||'—')}</td><td>${badge(x.status)}</td></tr>`)}
function brokersPage(){return simpleListPage('brokers','Brokers','Manage freight broker contacts.','Add Broker','new-broker',['Broker company','MC number','Contact email','Phone'],x=>`<tr><td><strong>${e(x.name)}</strong></td><td>${e(x.mc||'—')}</td><td>${e(x.email||'—')}</td><td>${e(x.phone||'—')}</td></tr>`)}
function documentsPage(){let list=S.data.loads.filter(l=>l.status==='delivered');return header('Operations','POD Management','Review proof of delivery for completed loads.',button('Go to loads','go-loads'))+
 `<div class="notice">Upload a PDF, PNG, or JPG for a delivered load. Verify its proof of delivery before including it in billing.</div>`+
 tableWrap(['Load','Carrier','Delivery date','POD status','Open load'],list.map(l=>`<tr><td><strong>${e(l.load_number)}</strong></td><td>${e(l.carrier_name)}</td><td>${dateShort(l.delivery_date)}</td><td>${badge(l.pod_status)}</td><td>${button('Review POD','open-load','small',`data-id="${l.id}"`)}</td></tr>`).join(''))}
function billingPage(){const cars=S.data.carriers, b=S.preview, existing=S.data.invoices;const suggested=cars.find(c=>S.data.loads.some(l=>l.carrier_id===c.id && l.status==='delivered' && l.pod_status==='verified' && !l.invoiced && l.delivery_date>=S.period.period_start && l.delivery_date<=S.period.period_end));return header('Finance','Billing & Invoices','Preview weekly fees, issue invoices, and record payments.',button('View invoices ↓','scroll-invoices'))+
 `<div class="billing-layout"><section class="card billing-card"><div class="card-title"><div><h3>Build a weekly invoice</h3><p>Choose a carrier and seven consecutive billing dates.</p></div><span class="tag blue">Weekly billing</span></div><div class="form-group"><label for="invoice-carrier">Carrier to invoice</label><select id="invoice-carrier">${dropdown(cars,S.period.carrier_id||suggested?.id||cars[0]?.id,'Select carrier')}</select></div><div class="field-row"><div class="form-group"><label for="period-start">From date</label><input id="period-start" type="date" value="${S.period.period_start}" /></div><div class="form-group"><label for="period-end">To date</label><input id="period-end" type="date" value="${S.period.period_end}" /></div></div><div class="quick-dates"><button data-action="this-week">This week</button><button data-action="last-week">Last week</button><button data-action="prev-week">← Previous week</button><button data-action="next-week">Next week →</button></div>${button(ico('search')+' Preview billable loads','billing-preview','primary wide-full')}<div class="notice"><b>Billing rules:</b> Delivery date determines which week a load belongs to. Only delivered loads with verified POD qualify. A carrier can have a percentage fee or one flat weekly fee, never both. Each invoice covers seven consecutive dates; overlapping periods are blocked.</div></section>
 <section class="card billing-card"><div class="card-title"><div><h3>Billing preview</h3><p>Matched to the carrier agreement and selected dates</p></div><span class="tag">Review before creating</span></div>${b?billingPreviewHTML(b):`<div class="record-empty"><div class="mini-icon" style="margin:0 auto 10px">${ico('calendar')}</div><strong>Select your billing week</strong>Use the calendar on the left to preview completed loads and dispatch fees.</div>`}</section></div>
 <section class="card" id="invoice-register"><div class="table-actions"><div><h3 style="margin:0;font-size:15px">Invoice register</h3><p class="muted tiny">View draft, issued, and paid invoices.</p></div><span class="tag">${existing.length} invoices</span></div><div class="table-wrap"><table class="data-table">${tableHead(['Invoice','Carrier','Billing period','Loads','Gross','Dispatch fee','Status','Action'])}<tbody>${existing.map(i=>`<tr><td><strong>${e(i.invoice_number)}</strong></td><td>${e(i.carrier_name)}</td><td>${dateShort(i.period_start)} — ${dateShort(i.period_end)}</td><td>${i.load_count}</td><td>${money(i.total_gross_cents)}</td><td><strong>${money(i.fee_cents)}</strong></td><td>${badge(i.status)}</td><td>${button('View invoice','open-invoice','small',`data-id="${i.id}"`)}</td></tr>`).join('')||`<tr><td colspan="8"><div class="record-empty">No invoices have been generated. Preview a billing week to create your first.</div></td></tr>`}</tbody></table></div></section>`}
function billingPreviewHTML(p){const conflict=p.overlap.length>0;const can=(!conflict&&(p.eligible.length>0||p.fee_type==='flat'));return `<div class="line-spread"><div><div class="eyebrow">${e(p.carrier.name)}</div><div class="preview-number">${money(p.total_fee_cents)}</div><div class="muted tiny">Estimated dispatch amount due</div></div><span class="tag ${p.fee_type==='flat'?'purple':'blue'}">${p.fee_type==='flat'?'Flat weekly fee':p.fee_bps/100+'% rate'}</span></div><hr class="divider"/>
 <div class="preview-line"><span>Billing period</span><strong>${dateShort(p.period_start)} – ${dateShort(p.period_end)}</strong></div><div class="preview-line"><span>Eligible delivered loads</span><strong>${p.eligible.length}</strong></div><div class="preview-line"><span>Total gross revenue</span><strong>${money(p.total_gross_cents)}</strong></div><div class="preview-line"><span>Total dispatch fees</span><strong>${money(p.total_fee_cents)}</strong></div>
 ${p.eligible.length?`<div class="ready-list"><strong>Loads included in this invoice</strong>${p.eligible.map(l=>`<div><span>${e(l.load_number)} · ${e(l.broker_name)}</span><strong>${money(l.fee_cents)}</strong></div>`).join('')}</div>`:''}
 ${p.unready.length?`<div class="ready-list" style="background:#fffaf2;border-color:#ffe9cb"><strong>${p.unready.length} load(s) excluded</strong>${p.unready.map(l=>`<div class="unready"><span>${e(l.load_number)} — ${e(l.reason)}</span></div>`).join('')}</div>`:''}
 ${conflict?`<div class="form-error">An invoice already covers some or all of these dates. Open the existing invoice or select a different billing period.</div>`:''}
 <div style="margin-top:17px">${button(ico('file')+' Generate weekly invoice','create-invoice','primary wide-full',can?'':'disabled')}</div>`}
function reportsPage(){const l=S.data.loads, inv=S.data.invoices,cars=S.data.carriers;const per=cars.map(c=>({name:c.name,loads:l.filter(x=>x.carrier_id===c.id).length,earned:inv.filter(x=>x.carrier_id===c.id).reduce((s,x)=>s+(x.status!=='draft'?x.fee_cents:0),0)}));return header('Finance','Reports & Analytics','View load counts and issued dispatch fees across all saved dates.')+
 `<div class="stat-grid">${[['carriers','Managed carriers',cars.length,'All agency carrier accounts'],['loads','All loads',l.length,'Bookings across carriers'],['dollar','Invoiced fees',money(inv.filter(x=>x.status!=='draft').reduce((s,x)=>s+x.fee_cents,0)),'Issued + paid invoice amount'],['check','Paid invoice fees',money(inv.filter(x=>x.status==='paid').reduce((s,x)=>s+x.fee_cents,0)),'Recorded payments']].map(x=>`<div class="card stat-card"><div class="mini-icon">${ico(x[0])}</div><div class="stat-label">${x[1]}</div><div class="stat-value">${x[2]}</div><small>${x[3]}</small></div>`).join('')}</div>`+
 tableWrap(['Carrier','Loads managed','Issued/paid fees','Fee model'],per.map(x=>{let c=cars.find(c=>c.name===x.name);return `<tr><td><strong>${e(x.name)}</strong></td><td>${x.loads}</td><td>${money(x.earned)}</td><td>${c?.fee_type==='flat'?'Flat weekly':c?.fee_bps/100+'%'}</td></tr>`}).join(''))}
function settingsPage(){return header('Administration','Settings','Review workspace billing and access information.')+
 `<div class="two-column"><section class="card card-pad"><div class="card-title"><h3>Billing</h3></div><div class="detail-pair"><small>Billing schedule</small><strong>Weekly invoices per carrier</strong></div><p>Carrier fee agreements determine invoice pricing.</p>${button('View Billing &amp; Invoices','go-billing','small')}</section><section class="card card-pad"><div class="card-title"><h3>Workspace Security</h3></div><div class="notice"><strong>Access warning</strong><br>Anyone who can reach this workspace can view or change its information without signing in. Keep it private and use sample information only.</div></section></div>`}
function modal(title,body,footer='',wide=false){
  if(!modalRoot.firstElementChild)S.modalFocus=document.activeElement;
  document.querySelector('.shell').inert=true;
  modalRoot.innerHTML=`<div class="modal-backdrop" id="dialog-backdrop"><div role="dialog" aria-modal="true" aria-labelledby="dialog-title" class="modal ${wide?'wide':''}"><div class="modal-header"><h2 id="dialog-title" tabindex="-1">${e(title)}</h2><button type="button" class="modal-close" data-action="close-modal" aria-label="Close dialog">×</button></div><div class="modal-body">${body}</div>${footer?`<div class="modal-footer">${footer}</div>`:''}</div></div>`;
  modalRoot.querySelector('#dialog-title').focus();
}
function closeModal(){
  if(!modalRoot.firstElementChild)return;
  modalRoot.replaceChildren();
  document.querySelector('.shell').inert=false;
  if(S.modalFocus?.isConnected)S.modalFocus.focus();
  S.modalFocus=null;
}
const formField=(name,label,type='text',opts={})=>`<div class="form-group"><label for="${name}">${e(label)}</label>${type==='city'?`<div class="city-autocomplete"><input id="${name}" name="${name}" type="text" required autocomplete="off" spellcheck="false" placeholder="Type 2+ letters (e.g. Sav)" role="combobox" aria-autocomplete="list" aria-haspopup="listbox" aria-expanded="false" aria-controls="${name}-city-list" /><div class="city-suggestions" id="${name}-city-list" role="listbox" hidden></div></div>`:type==='select'?`<select id="${name}" name="${name}" ${opts.required?'required':''}>${opts.options||''}</select>`:`<input id="${name}" name="${name}" type="${type}" value="${e(opts.value??'')}" placeholder="${e(opts.placeholder??'')}" ${opts.required?'required':''} ${opts.min!==undefined?'min="'+opts.min+'"':''} ${opts.step?'step="'+opts.step+'"':''}/>`}</div>`;
// City autocomplete: prefix search, keyboard arrows/Enter/Escape, click selection.
const citySearchState = new WeakMap();
function closeCitySuggestions(input){
  if(!input)return;
  const popup=document.getElementById(input.id+'-city-list');
  if(popup){popup.hidden=true;popup.innerHTML='';}
  input.setAttribute('aria-expanded','false');input.removeAttribute('aria-activedescendant');
  const state=citySearchState.get(input);if(state){state.active=-1;state.results=[];}
}
function setCityActive(input,index){
  const state=citySearchState.get(input);if(!state||!state.results.length)return;
  state.active=(index+state.results.length)%state.results.length;
  const popup=document.getElementById(input.id+'-city-list');
  popup?.querySelectorAll('.city-suggestion').forEach((el,i)=>{
    const active=i===state.active;
    el.classList.toggle('active',active);el.setAttribute('aria-selected',String(active));
    if(active){input.setAttribute('aria-activedescendant',el.id);el.scrollIntoView({block:'nearest'});}
  });
}
function chooseCity(input,index){
  const state=citySearchState.get(input);if(!state||!state.results[index])return;
  input.value=state.results[index].label;
  closeCitySuggestions(input);input.focus();
}
function renderCityMatches(input,matches){
  const popup=document.getElementById(input.id+'-city-list');
  if(!popup)return;
  const state=citySearchState.get(input);
  state.results=matches;state.active=-1;
  if(!matches.length){popup.innerHTML='<div class="city-no-match">No city match. You can still enter the location manually.</div>';}
  else popup.innerHTML=matches.map((place,i)=>`<button type="button" class="city-suggestion" role="option" aria-selected="false" id="${input.id}-city-option-${i}" data-city-index="${i}" data-city-input="${e(input.id)}"><span class="city-marker">${ico('dispatch',16)}</span><span class="city-main">${e(place.city)}</span><span class="city-state">${e(place.state)}</span></button>`).join('');
  popup.hidden=false;input.setAttribute('aria-expanded','true');
}
function inputCitySearch(input){
  let state=citySearchState.get(input);
  if(!state){state={timer:null,request:0,active:-1,results:[]};citySearchState.set(input,state);}
  clearTimeout(state.timer);const text=input.value.trim();const request=++state.request;
  if(text.length<2){closeCitySuggestions(input);return;}
  state.timer=setTimeout(async()=>{
    try{
      const data=await get('/api/cities?q='+encodeURIComponent(text)+'&limit=10');
      if(!input.isConnected||state.request!==request||document.activeElement!==input||input.value.trim()!==text)return;
      renderCityMatches(input,data.results||[]);
    }catch(_err){closeCitySuggestions(input);}
  },130);
}
function formModal(title,fields,action){modal(title,`<form id="create-form" data-form="${action}"><div class="field-row">${fields.join('')}</div><div id="form-message" role="status"></div><div style="display:flex;justify-content:flex-end;gap:10px;margin-top:13px">${button('Cancel','close-modal')}<button class="btn primary" type="submit">${ico('plus')} Save</button></div></form>`)}
function newCarrier(){formModal('Add Carrier',[
  formField('name','Carrier legal name','text',{required:true,placeholder:'e.g. Lakeshore Trucking LLC'}),formField('usdot','USDOT number'),formField('mc','MC number'),formField('contact_name','Contact person'),formField('email','Business email','email'),formField('equipment','Primary equipment','select',{options:['Dry Van','Reefer','Flatbed','Hotshot','Box Truck','Power Only'].map(x=>`<option>${x}</option>`).join('')}),formField('fee_type','Dispatch fee method','select',{options:'<option value="percentage">Percentage per load</option><option value="flat">Flat weekly amount</option>'}),formField('fee_percent','Percentage rate (%)','number',{value:6,min:0,step:0.01}),formField('weekly_fee','Flat weekly fee (USD)','number',{value:300,min:0,step:0.01})
],'carriers')}
function newDriver(){formModal('Add Driver',[formField('carrier_id','Carrier','select',{required:true,options:dropdown(S.data.carriers,'','Select carrier')}),formField('name','Driver name','text',{required:true}),formField('phone','Phone number')],'drivers')}
function newTruck(){formModal('Add Truck',[formField('carrier_id','Carrier','select',{required:true,options:dropdown(S.data.carriers,'','Select carrier')}),formField('unit_number','Truck / Unit number','text',{required:true}),formField('equipment','Equipment type','select',{options:['Dry Van','Hotshot','Flatbed','Reefer','Box Truck','Power Only'].map(x=>`<option>${x}</option>`).join('')})],'trucks')}
function newBroker(){formModal('Add Broker',[formField('name','Broker company','text',{required:true}),formField('mc','MC number'),formField('email','Email','email'),formField('phone','Phone')],'brokers')}
function newLoad(){const today=toISO(new Date());formModal('Create Load',[
 formField('carrier_id','Authorized carrier','select',{required:true,options:dropdown(S.data.carriers,'','Select carrier')}),formField('broker_id','Broker','select',{required:true,options:dropdown(S.data.brokers,'','Select broker')}),formField('load_number','Broker load / reference #','text',{required:true,placeholder:'e.g. 48300219'}),formField('gross','Agreed gross rate (USD)','number',{required:true,min:0,step:.01,placeholder:'2500.00'}),formField('origin','Pickup city / state','city',{required:true}),formField('destination','Delivery city / state','city',{required:true}),formField('pickup_date','Pickup date','date',{value:today,required:true}),formField('delivery_date','Delivery date','date',{value:today,required:true})],'loads')}
async function openLoad(id){const l=await get('/api/loads/'+id);const c=S.data.carriers.find(c=>c.id===l.carrier_id);const d=S.data.drivers.filter(x=>x.carrier_id===l.carrier_id);const t=S.data.trucks.filter(x=>x.carrier_id===l.carrier_id);const next={booked:['dispatched','cancelled'],dispatched:['picked_up','cancelled'],picked_up:['in_transit','delivered'],in_transit:['delivered'],delivered:[],cancelled:[]}[l.status];
let assignment=`<div class="summary-box"><h3>Assigned equipment</h3><p>${e(l.truck_number||'No truck')} · ${e(l.driver_name||'No driver')}</p></div>`;
if(!['cancelled','delivered'].includes(l.status))assignment=`<div style="margin:16px 0"><div class="eyebrow" style="margin-bottom:10px">TRUCK & DRIVER ASSIGNMENT</div><div class="field-row">${formField('assign-truck','Carrier truck','select',{options:dropdown(t,l.truck_id,'Choose truck')})}${formField('assign-driver','Carrier driver','select',{options:dropdown(d,l.driver_id,'Choose driver')})}</div>${button('Save assignment','save-assignment','small lightblue',`data-id="${l.id}"`)}</div>`;
let podHTML=l.status==='delivered'?`<div class="summary-box"><div class="line-spread"><h3>Proof of Delivery</h3>${badge(l.pod_status)}</div><p>Only verified POD makes a delivered load eligible for weekly billing.</p>${l.documents.map(doc=>`<div class="docs-item"><span>${e(doc.filename)}</span><a href="/api/documents/${doc.id}" target="_blank" rel="noopener">Download</a></div>`).join('')}<input id="pod-file" aria-label="Choose proof of delivery" type="file" accept=".pdf,.png,.jpg,.jpeg" style="font-size:11px;margin:11px 0;max-width:100%"/><div class="filters">${button('Upload POD','upload-pod','small',`data-id="${l.id}"`)}${l.pod_status==='uploaded'?button('Verify POD','verify-pod','small primary',`data-id="${l.id}"`):''}</div></div>`:'<div class="notice">POD upload and verification become available once this shipment is delivered.</div>';
modal(`Load ${l.load_number}`,`<div class="line-spread" style="margin-bottom:15px"><div>${badge(l.status)} &nbsp; ${badge(l.pod_status)} <span class="muted tiny" style="margin-left:5px">${l.invoiced?'Already invoiced':'Not yet invoiced'}</span></div><strong>${money(l.gross_cents)}</strong></div>
 <div class="detail-top"><div class="detail-pair"><small>Carrier</small><strong>${e(l.carrier_name)}</strong></div><div class="detail-pair"><small>Broker</small><strong>${e(l.broker_name)}</strong></div><div class="detail-pair"><small>Pickup</small><strong>${e(l.origin)}<br>${dateShort(l.pickup_date)}</strong></div><div class="detail-pair"><small>Delivery</small><strong>${e(l.destination)}<br>${dateShort(l.delivery_date)}</strong></div><div class="detail-pair"><small>Dispatch fee rule</small><strong>${c?.fee_type==='flat'?money(c.weekly_fee_cents)+' / week':(c?.fee_bps||0)/100+'% / load'}</strong></div><div class="detail-pair"><small>Assigned unit</small><strong>${e(l.truck_number||'Not assigned')}</strong></div></div>
 ${assignment}<div style="margin:17px 0"><div class="eyebrow" style="margin-bottom:10px">LOAD WORKFLOW</div><div class="filters">${next.map(status=>button(status==='cancelled'?'Cancel load':ico('arrow')+' '+cap(status),'change-status','small '+(status==='cancelled'?'danger':'primary'),`data-id="${l.id}" data-status="${status}"`)).join('')||'<span class="tag green">Shipment workflow completed</span>'}</div></div>${podHTML}<hr class="divider"/><div class="eyebrow" style="margin-bottom:12px">LOAD ACTIVITY TIMELINE</div><div class="timeline">${l.events.map(ev=>`<div class="timeline-item"><strong>${e(ev.note)}</strong><p>${e(new Date(ev.created_at).toLocaleString())}</p></div>`).join('')}</div>`,button('Close','close-modal'));
}
async function openInvoice(id){const inv=await get('/api/invoices/'+id);modalRoot.dataset.invoice=String(id);const lines=inv.lines;const rows=lines.map(l=>`<tr><td><b>${e(l.load_number)}</b><div class="muted tiny">${e(l.broker_name)}</div></td><td>${e(l.origin)}</td><td>${e(l.destination)}</td><td>${dateShort(l.pickup_date)}</td><td>${dateShort(l.delivery_date)}</td><td>${money(l.gross_cents)}</td><td>${inv.fee_type==='flat'?'Flat':l.fee_bps/100+'%'}</td><td>${inv.fee_type==='flat'?'Not per load':money(l.fee_cents)}</td></tr>`).join('')||'<tr><td colspan="8">No delivered loads in this flat-fee week</td></tr>';
const content=`<div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:15px;gap:10px">${badge(inv.status)}<span class="tag blue">${e(inv.invoice_number)}</span></div><div class="invoice-preview"><img class="invoice-logo" src="/static/assets/original-logo-crop.png" alt="Dispatchly TMS"/><div class="invoice-title">Dispatcher Invoice</div><div class="invoice-info">${[['Invoice From:','Dispatchly TMS'],['Broker:','See broker listed with each load'],['Carrier:',inv.carrier_name],['Invoice Date:',inv.issued_date?dateShort(inv.issued_date):'Pending issuance'],['Invoice Number:',inv.invoice_number],['Billing Period:',dateShort(inv.period_start)+' – '+dateShort(inv.period_end)]].map(x=>`<div class="invoice-info-row"><span>${e(x[0])}</span><strong>${e(x[1])}</strong></div>`).join('')}</div><strong style="display:block;margin-bottom:10px;font-size:15px">Load Details</strong><div class="table-wrap"><table class="invoice-table"><thead><tr>${['Load # / Broker','Pickup','Delivery','Pickup date','Delivery date','Gross $','Fee %','Dispatch fee $'].map(x=>`<th>${x}</th>`).join('')}</tr></thead><tbody>${rows}</tbody></table></div><table class="invoice-summary"><thead><tr><th>Description</th><th>Amount</th></tr></thead><tbody><tr><td>Total Gross Revenue</td><td><b>${money(inv.total_gross_cents)}</b></td></tr><tr><td>Total Dispatch Fees</td><td><b>${money(inv.fee_cents)}</b></td></tr><tr><td><b>Total Amount Due</b></td><td><b>${money(inv.fee_cents)}</b></td></tr></tbody></table><div class="invoice-thanks">Dispatchly TMS</div></div>`;
const actions=`<a class="btn" href="/api/invoices/${id}/pdf" target="_blank" rel="noopener">${ico('file')} Open PDF</a>${inv.status==='draft'?button('Delete draft','delete-invoice','danger',`data-id="${id}"`)+button('Issue invoice','issue-invoice','primary',`data-id="${id}"`):''}${inv.status==='issued'?button('Record payment','paid-invoice','primary',`data-id="${id}"`):''}`;
modal(`Invoice ${inv.invoice_number}`,content,actions,true)}
async function showCarrier(id){const c=S.data.carriers.find(x=>x.id===id);if(!c)return;const l=S.data.loads.filter(x=>x.carrier_id===id);modal(c.name,`<div class="detail-top"><div class="detail-pair"><small>USDOT number</small><strong>${e(c.usdot||'—')}</strong></div><div class="detail-pair"><small>MC number</small><strong>${e(c.mc||'—')}</strong></div><div class="detail-pair"><small>Contact person</small><strong>${e(c.contact_name||'—')}</strong></div><div class="detail-pair"><small>Business email</small><strong>${e(c.email||'—')}</strong></div><div class="detail-pair"><small>Primary equipment</small><strong>${e(c.equipment)}</strong></div><div class="detail-pair"><small>Dispatch fee agreement</small><strong>${c.fee_type==='flat'?money(c.weekly_fee_cents)+' / week':c.fee_bps/100+'% per load'}</strong></div></div><div class="card-title"><h3>Related loads</h3><span class="tag">${l.length}</span></div><div class="docs-list">${l.map(x=>`<div class="docs-item"><span><b>${e(x.load_number)}</b> · ${e(x.origin)} → ${e(x.destination)}</span>${badge(x.status)}</div>`).join('')||'No loads yet.'}</div>`,button('Close','close-modal'));}
function formBody(form){const obj=Object.fromEntries(new FormData(form).entries());for(const k of ['carrier_id','broker_id'])if(k in obj)obj[k]=Number(obj[k]);for(const k of ['gross','fee_percent','weekly_fee'])if(k in obj)obj[k]=Number(obj[k]);return obj}
async function saveForm(form){
  if(S.busy)return;
  S.busy=true;
  const submit=form.querySelector('[type="submit"]');
  submit.disabled=true;
  const name=form.dataset.form;
  const message=document.getElementById('form-message');
  message.textContent='Saving…';
  try{
    await post('/api/'+name,formBody(form));
    closeModal();
    notify(({carriers:'Carrier',drivers:'Driver',trucks:'Truck',brokers:'Broker',loads:'Load'})[name]+' saved.');
    await navigate(name==='trucks'?'fleet':name);
  }catch(ex){
    if(message.isConnected)message.innerHTML=`<div class="form-error">${e(ex.message)}</div>`;
    else notify(ex.message,'error');
  }finally{
    S.busy=false;
    submit.disabled=false;
  }
}
async function updateAndOpen(url,id,obj){
  const revision=S.navigation;
  await post(url,obj);
  notify('Changes saved.');
  if(await refresh(revision)){
    render();
    await openLoad(id);
  }
}
async function performAction(action,el){let id=Number(el.dataset.id);try{
 switch(action){
 case 'new-load':newLoad();break;case 'new-carrier':newCarrier();break;case 'new-truck':newTruck();break;case 'new-driver':newDriver();break;case 'new-broker':newBroker();break;
 case 'open-load':await openLoad(id);break;case 'show-carrier':showCarrier(id);break;case 'open-invoice':await openInvoice(id);break;
 case 'close-modal':closeModal();break;
 case 'go-loads':await navigate('loads');break;case 'go-dispatch':await navigate('dispatch');break;
 case 'go-billing':await navigate('billing');break;case 'reload-page':await navigate(S.page);break;
 case 'scroll-invoices':document.getElementById('invoice-register')?.scrollIntoView({behavior:'smooth'});break;
 case 'save-assignment':{const truck=Number(document.getElementById('assign-truck').value),driver=Number(document.getElementById('assign-driver').value);if(!truck||!driver)throw Error('Select a truck and driver');await updateAndOpen('/api/loads/'+id+'/assign',id,{truck_id:truck,driver_id:driver});break;}
 case 'change-status':if(el.dataset.status==='cancelled'&&!confirm('Cancel this load?'))break;await updateAndOpen('/api/loads/'+id+'/status',id,{status:el.dataset.status});break;
 case 'upload-pod':{const f=document.getElementById('pod-file')?.files?.[0];if(!f)throw Error('Choose a POD document first');const data=new FormData();data.append('file',f);await api('/api/loads/'+id+'/pod',{method:'POST',body:data});notify('POD uploaded for verification');await refresh();await openLoad(id);break;}
 case 'verify-pod':await updateAndOpen('/api/loads/'+id+'/pod-verify',id,{});break;
 case 'this-week':S.period={...week(),carrier_id:document.getElementById('invoice-carrier')?.value};S.preview=null;render();break;
 case 'last-week':S.period={...week(-1),carrier_id:document.getElementById('invoice-carrier')?.value};S.preview=null;render();break;
 case 'prev-week':case 'next-week':{const a=new Date(document.getElementById('period-start').value+'T12:00:00'),b=new Date(document.getElementById('period-end').value+'T12:00:00');const delta=action==='prev-week'?-7:7;a.setDate(a.getDate()+delta);b.setDate(b.getDate()+delta);S.period={period_start:toISO(a),period_end:toISO(b),carrier_id:document.getElementById('invoice-carrier')?.value};S.preview=null;render();break;}
 case 'billing-preview':{S.period={carrier_id:document.getElementById('invoice-carrier').value,period_start:document.getElementById('period-start').value,period_end:document.getElementById('period-end').value};if(!S.period.carrier_id)throw Error('Select a carrier');S.preview=await get(`/api/billing/preview?carrier_id=${encodeURIComponent(S.period.carrier_id)}&period_start=${S.period.period_start}&period_end=${S.period.period_end}`);render();notify('Billing week calculated');break;}
 case 'create-invoice':{if(!S.preview)throw Error('Preview the billing period first');const res=await post('/api/invoices',{carrier_id:Number(S.period.carrier_id),period_start:S.period.period_start,period_end:S.period.period_end});notify('Weekly draft '+res.invoice_number+' created');S.preview=null;await navigate('billing');await openInvoice(res.id);break;}
 case 'issue-invoice':await post('/api/invoices/'+id+'/issue',{});notify('Invoice issued');await navigate('billing');await openInvoice(id);break;
 case 'paid-invoice':if(!confirm('Confirm that payment was received for this invoice?'))break;await post('/api/invoices/'+id+'/mark-paid',{});notify('Payment recorded');await navigate('billing');await openInvoice(id);break;
 case 'delete-invoice':if(!confirm('Delete this draft and release its load items for billing?'))break;await api('/api/invoices/'+id,{method:'DELETE'});closeModal();notify('Draft deleted');await navigate('billing');break;
 default:break;
 }
 }catch(ex){notify(ex.message,'error')}}
document.addEventListener('click',async ev=>{
  const cityOption=ev.target.closest('[data-city-input]');
  if(cityOption){const input=document.getElementById(cityOption.dataset.cityInput);if(input)chooseCity(input,Number(cityOption.dataset.cityIndex));return;}
  if(!ev.target.closest('.city-autocomplete')){
    modalRoot.querySelectorAll('.city-autocomplete input').forEach(closeCitySuggestions);
  }
  const pageEl=ev.target.closest('[data-page]');if(pageEl){await navigate(pageEl.dataset.page);return}const action=ev.target.closest('[data-action]');if(action){ev.preventDefault();await performAction(action.dataset.action,action)}});
document.addEventListener('submit',async ev=>{if(ev.target.id==='create-form'){ev.preventDefault();await saveForm(ev.target)}});
document.addEventListener('change',ev=>{
  const id=ev.target.id;
  if(id==='loads-status'||id==='loads-carrier'){
    S.filter[id==='loads-status'?'status':'carrier']=ev.target.value;
    render();
    document.getElementById(id)?.focus();
  }
  if(['invoice-carrier','period-start','period-end'].includes(id)&&S.preview){
    S.period={
      carrier_id:document.getElementById('invoice-carrier').value,
      period_start:document.getElementById('period-start').value,
      period_end:document.getElementById('period-end').value,
    };
    S.preview=null;
    render();
    document.getElementById(id)?.focus();
  }
});
let searchDebounce=null;
document.addEventListener('input',ev=>{if(ev.target.matches?.('.city-autocomplete input')){inputCitySearch(ev.target);return;}if(ev.target.id==='loads-search'){S.filter.q=ev.target.value;clearTimeout(searchDebounce);searchDebounce=setTimeout(()=>{const pos=document.activeElement?.selectionStart;render();const input=document.getElementById('loads-search');input?.focus();if(pos!=null)input?.setSelectionRange(pos,pos)},180)}});
document.getElementById('global-search').addEventListener('keydown',async ev=>{if(ev.key==='Enter'){S.filter.q=ev.target.value;await navigate('loads')}});
document.addEventListener('keydown',ev=>{
  const input=ev.target.closest?.('.city-autocomplete input');
  if(input){const state=citySearchState.get(input);const popup=document.getElementById(input.id+'-city-list');
    if(popup&&!popup.hidden){
      if(ev.key==='ArrowDown'||ev.key==='ArrowUp'){
        if(state?.results.length){ev.preventDefault();setCityActive(input,(state.active===-1?(ev.key==='ArrowDown'?0:state.results.length-1):state.active+(ev.key==='ArrowDown'?1:-1)));}
        return;
      }
      if(ev.key==='Enter'&&state?.active>=0){ev.preventDefault();chooseCity(input,state.active);return;}
      if(ev.key==='Escape'){ev.preventDefault();ev.stopPropagation();closeCitySuggestions(input);return;}
    }
  }
  if(ev.key==='Escape'){closeModal();return;}
  if(ev.key==='Tab'&&modalRoot.firstElementChild){
    const items=[...modalRoot.querySelectorAll('button:not(:disabled), input:not(:disabled), select:not(:disabled), a[href]')]
      .filter(item=>item.getClientRects().length);
    if(ev.shiftKey&&[items[0],modalRoot.querySelector('#dialog-title')].includes(document.activeElement)){
      ev.preventDefault();
      items.at(-1)?.focus();
    }else if(!ev.shiftKey&&document.activeElement===items.at(-1)){
      ev.preventDefault();
      items[0]?.focus();
    }
    return;
  }
  if(!modalRoot.firstElementChild&&(ev.ctrlKey||ev.metaKey)&&ev.key==='k'){ev.preventDefault();document.getElementById('global-search').focus();}
});
document.getElementById('home-logo').addEventListener('click',()=>navigate('overview'));
document.getElementById('alert-button').addEventListener('click',()=>navigate('documents'));
modalRoot.addEventListener('click',ev=>{if(ev.target.id==='dialog-backdrop')closeModal()});
navigate('overview',{focus:false});
})();
