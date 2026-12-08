import { useCallback, useState } from 'react'
import { Link, useLocation } from 'react-router-dom'
import { ArrowDown, FileUp, MapPin, Plus } from 'lucide-react'
import { PageHeader, StatusBadge, SuccessToast } from './ArcticUI'
import { saveDownload } from './FinanceUI'
import { carrierName, dateLabel, Dialog, display, editor, money, Table, useMutation, useOpsRequest, useRecords } from './ops-core'
import type { Broker, Carrier, Fleet, Load, LoadStatus, RequestData, Scope } from './ops-core'
import { Directory } from './ops-directories'
import type { DirectoryPage } from './ops-directories'
import { LoadEditor } from './ops-load-editor'
import { allowedTargets, Assignment, History, PodPanel, StatusChange } from './ops-load-details'
import './ops.css'

export type OperationsPage = DirectoryPage | 'loads' | 'pod'
type Action =
  | { kind:'manual'|'import' }
  | { kind:'details'|'edit'|'assign'|'history'|'pod'; id:string; returnToDetails?:boolean }
  | { kind:'status'; id:string; next:LoadStatus; returnToDetails?:boolean }

function ConfirmationDownload({ load, request }: { load:Load; request:RequestData }) {
  const download = useMutation()
  return <><button type="button" className="button" disabled={download.busy} onClick={() => {
    void download.run(async signal => {
      const file = await request<Blob>('/loads/' + load.id + '/rate-confirmation', {signal,responseType:'blob'})
      if (signal.aborted) return
      const extension = {'application/pdf':'pdf','image/jpeg':'jpg','image/png':'png'}[file.type]
      if (!extension) throw new Error('The saved confirmation has an unsupported file type.')
      saveDownload(file, 'rate-confirmation-' + load.load_number.replace(/[^A-Za-z0-9_-]/g,'-') + '.' + extension)
    })
  }}>{download.busy?'Downloading…':'Download rate confirmation'}</button>
    {download.error && <p className="feedback error" role="alert">{download.error}</p>}</>
}

function Shipments({ page, scope, query }: { page:'loads'|'pod'; scope:Scope; query:string }) {
  const request = useOpsRequest(scope)
  const incoming = useRecords(useCallback(async signal => {
    const [loads,carriers,brokers,trucks,drivers] = await Promise.all([
      request<Load[]>('/loads',{signal}), request<Carrier[]>('/carriers',{signal}),
      page==='loads' ? request<Broker[]>('/brokers',{signal}) : Promise.resolve([] as Broker[]),
      page==='loads' ? request<Fleet[]>('/trucks',{signal}) : Promise.resolve([] as Fleet[]),
      page==='loads' ? request<Fleet[]>('/drivers',{signal}) : Promise.resolve([] as Fleet[]),
    ])
    return {loads,carriers,brokers,trucks,drivers}
  },[request,page]))
  const params = new URLSearchParams(query)
  const [search,setSearch]=useState(params.get('search') || '')
  const [filter,setFilter]=useState(params.get('status') || '')
  const [carrier,setCarrier]=useState(params.get('carrier') || '')
  const [assigned,setAssigned]=useState('')
  const [from,setFrom]=useState('')
  const [through,setThrough]=useState('')
  const [action,setAction]=useState<Action|null>(page === 'loads' && params.get('action') === 'new' ? {kind:'manual'} : null)
  const [notice,setNotice]=useState('')
  const canEdit=editor(scope.role)
  const {loads=[],carriers=[],brokers=[],trucks=[],drivers=[]}=incoming.data || {}
  const selected=action && 'id' in action ? loads.find(load => load.id===action.id) : undefined
  const close=() => setAction(action && 'id' in action && action.returnToDetails ? {kind:'details',id:action.id} : null)
  function changed(text:string) { setNotice(text);close();incoming.reload() }
  const names = new Map(carriers.map(c => [c.carrier_id,carrierName(c)]))
  const brokerNames = new Map(brokers.map(b => [b.id,b.name]))
  const truckNames = new Map(trucks.map(item => [item.id,item.unit_number]))
  const driverNames = new Map(drivers.map(item => [item.id,item.name]))
  const missingParties = !carriers.some(c => c.status==='active') || !brokers.length
  const missingCarrier = !carriers.some(c => c.status==='active')
  const visible = page==='pod' ? loads.filter(load => load.status==='delivered') : loads
  const namespace=page==='pod' ? 'POD Management' : 'Loads'
  const choices=page==='pod' ? ['needs_attention','pending','uploaded','verified'] : ['booked','dispatched','picked_up','in_transit','delivered','cancelled']
  const dateFor = (load:Load) => page === 'pod' ? load.delivery_date : load.pickup_date
  const matchesStatus = (load:Load) => !filter || (page === 'pod'
    ? filter === 'needs_attention' ? load.pod_status !== 'verified' : load.pod_status === filter
    : load.status === filter)
  const rows = visible.filter(load => matchesStatus(load) &&
    (!carrier || load.carrier_id === carrier) && (!from || dateFor(load) >= from) &&
    (!through || dateFor(load) <= through) &&
    (!assigned || (assigned === 'yes') === Boolean(load.truck_id && load.driver_id)) &&
    [load.load_number,load.origin,load.destination,names.get(load.carrier_id),brokerNames.get(load.broker_id)]
      .some(label => label?.toLowerCase().includes(search.trim().toLowerCase())))
  const assignment = (load:Load) => [truckNames.get(load.truck_id || '') || (load.truck_id?'Assigned truck':''),
    driverNames.get(load.driver_id || '') || (load.driver_id?'Assigned driver':'')].filter(Boolean).join(' · ') || 'Unassigned'
  const loadCarrier = selected && carriers.find(row => row.carrier_id === selected.carrier_id)
  const loadBroker = selected && brokers.find(row => row.id === selected.broker_id)
  const targets = selected ? allowedTargets(selected.status, scope.role) : []
  const canDispatch = Boolean(selected?.truck_id && selected.driver_id)
  const nextStatus = targets.find(status => status !== 'cancelled' && (status !== 'dispatched' || canDispatch))
  return <>
    <PageHeader title={namespace} description={page==='pod'
      ? 'Upload and review proof of delivery for completed loads.' : 'Manage shipments from booking through delivery.'}
      actions={page==='loads' && canEdit && <>
        <button className="button" type="button" disabled={missingCarrier || incoming.loading} onClick={() => setAction({kind:'import'})}><FileUp size={16} aria-hidden="true" />Import Rate Confirmation with AI</button>
        <button className="button primary" type="button" disabled={missingParties || incoming.loading} onClick={() => setAction({kind:'manual'})}><Plus size={16} aria-hidden="true" />Create Load Manually</button>
      </>} />
    {incoming.loading && !incoming.data && <div className="skeleton-stack" role="status" aria-label={page==='pod'?'Loading deliveries':'Loading loads'}><span /><span /></div>}
    {incoming.error && <p className="feedback error" role="alert">{incoming.error} <button className="button" onClick={incoming.reload}>Try again</button></p>}
    {notice && <SuccessToast onDismiss={() => setNotice('')}>{notice}</SuccessToast>}
    {incoming.data && <>
      {page==='loads' && canEdit && missingParties && <p className="muted">{missingCarrier
        ? 'Add an active carrier before creating a load.' : 'Choose AI import to review a new broker, or add a broker before manual entry.'}</p>}
      <div className="ops-filters">
        <label className="ops-search">Search {page==='pod'?'deliveries':'loads'}<input type="search" placeholder="Load number, route or carrier" value={search} onChange={event=>setSearch(event.target.value)} /></label>
        <label>{page==='pod'?'POD status':'Load status'}<select value={filter} onChange={event=>setFilter(event.target.value)}>
          <option value="">All statuses</option>{choices.map(choice=><option key={choice} value={choice}>{display(choice)}</option>)}
        </select></label>
        <label>Carrier<select value={carrier} onChange={event=>setCarrier(event.target.value)}>
          <option value="">All carriers</option>{carriers.map(item=><option key={item.carrier_id} value={item.carrier_id}>{carrierName(item)}</option>)}
        </select></label>
        {page==='loads' && <label>Assignment<select value={assigned} onChange={event=>setAssigned(event.target.value)}>
          <option value="">Any assignment</option><option value="yes">Truck and driver assigned</option><option value="no">Needs assignment</option>
        </select></label>}
        <label>{page==='pod'?'Delivery':'Pickup'} from<input type="date" value={from} max={through || undefined} onChange={event=>setFrom(event.target.value)} /></label>
        <label>Through<input type="date" value={through} min={from || undefined} onChange={event=>setThrough(event.target.value)} /></label>
      </div>
      <p className="ops-result-count" role="status">{rows.length} of {visible.length} {page==='pod'?'delivered loads':'loads'} in the current list</p>
      <Table key={JSON.stringify([search,filter,carrier,assigned,from,through])} rows={rows} rowId={row=>row.id} empty={page==='pod'?'No delivered loads match your filters.':'No loads match your filters.'}
        columns={page==='pod' ? [
          {label:'Load',render:load=>load.load_number,sort:load=>load.load_number},
          {label:'Carrier',render:load=>names.get(load.carrier_id)||'Unavailable'}, {label:'Delivery',render:load=>dateLabel(load.delivery_date),sort:load=>load.delivery_date},
          {label:'POD status',render:load=><StatusBadge status={load.pod_status === 'uploaded' ? 'in_review' : load.pod_status}>{display(load.pod_status)}</StatusBadge>},
          {label:'Actions',render:load=><button type="button" className="button" onClick={()=>setAction({kind:'pod',id:load.id})}>Manage POD</button>},
        ] : [
          {label:'Load',render:load=><button type="button" className="ops-link" onClick={()=>setAction({kind:'details',id:load.id})}>{load.load_number}</button>,
            sort:load=>load.load_number},
          {label:'Route',render:load=><div className="load-route"><strong>{load.origin}</strong><span><ArrowDown size={13} aria-hidden="true" />{load.destination}</span></div>},
          {label:'Dates',render:load=><>{dateLabel(load.pickup_date)}<br/><small>to {dateLabel(load.delivery_date)}</small></>,sort:load=>load.pickup_date},
          {label:'Carrier / broker',render:load=><>{names.get(load.carrier_id)||'Unavailable'}<br/><small>{brokerNames.get(load.broker_id)||'Unavailable'}</small></>},
          {label:'Truck / driver',render:assignment}, {label:'Gross',render:load=>money(load.gross_cents),sort:load=>load.gross_cents},
          {label:'Status',render:load=><><StatusBadge status={load.status}>{display(load.status)}</StatusBadge><br/><small>{display(load.pod_status)}</small></>},
          {label:'Actions',render:load=><button type="button" className="button" aria-label={'View load '+load.load_number}
            onClick={()=>setAction({kind:'details',id:load.id})}>View details</button>},
        ]} />
    </>}
    {canEdit && ((!missingCarrier && action?.kind==='import') || (!missingParties &&
      (action?.kind==='manual'||(action?.kind==='edit'&&selected?.status==='booked')))) && (
      <LoadEditor key={action.kind} mode={action.kind} load={selected} carriers={carriers} brokers={brokers} request={request} close={close} changed={changed} />
    )}
    {selected && action?.kind==='details' && <Dialog title={'Load · '+selected.load_number} onClose={close} className="detail-drawer load-details">
      <div className="section-heading"><strong>{names.get(selected.carrier_id) || 'Carrier unavailable'}</strong>
        <div className="actions"><StatusBadge status={selected.status}>{display(selected.status)}</StatusBadge>
          <StatusBadge status={selected.pod_status}>POD · {display(selected.pod_status)}</StatusBadge></div></div>
      <div className="ops-actions load-actions">
        {nextStatus && <button type="button" className="button primary" onClick={()=>setAction({kind:'status',id:selected.id,next:nextStatus,returnToDetails:true})}>
          Mark {display(nextStatus).toLowerCase()}</button>}
        {!nextStatus && canEdit && selected.status==='booked' &&
          <button type="button" className="button primary" onClick={()=>setAction({kind:'assign',id:selected.id,returnToDetails:true})}>Assign truck and driver</button>}
        <button type="button" className={selected.status==='delivered'?'button primary':'button'}
          onClick={()=>setAction({kind:'pod',id:selected.id,returnToDetails:true})}>Proof of delivery</button>
        <ConfirmationDownload key={selected.id} load={selected} request={request} />
        <details className="load-action-menu"><summary className="button">More actions</summary>
          <div className="card load-action-items">
            {canEdit && selected.status==='booked' && <button type="button" className="button" disabled={missingParties}
              onClick={()=>setAction({kind:'edit',id:selected.id,returnToDetails:true})}>Edit load</button>}
            {canEdit && selected.status==='booked' && nextStatus && <button type="button" className="button"
              onClick={()=>setAction({kind:'assign',id:selected.id,returnToDetails:true})}>Assign truck and driver</button>}
            <button type="button" className="button" onClick={()=>setAction({kind:'history',id:selected.id,returnToDetails:true})}>Activity history</button>
            {targets.filter(next=>next!==nextStatus && (next!=='dispatched' || canDispatch)).map(next=><button key={next} type="button"
              className={next==='cancelled'?'button danger':'button'} onClick={()=>setAction({kind:'status',id:selected.id,next,returnToDetails:true})}>
              {next==='cancelled'?'Cancel load':'Mark '+display(next).toLowerCase()}</button>)}
          </div></details>
      </div>
      <section className="card route-card"><h3>Route</h3><ol className="load-stops">
        <li><MapPin size={18} aria-hidden="true"/><div><small>Pickup</small><strong>{selected.origin}</strong><time>{dateLabel(selected.pickup_date)}</time></div></li>
        <li><MapPin size={18} aria-hidden="true"/><div><small>Delivery</small><strong>{selected.destination}</strong><time>{dateLabel(selected.delivery_date)}</time></div></li>
      </ol></section>
      <div className="fields load-detail-grid">
        <section className="card"><h3>Carrier</h3>{loadCarrier ? <><Link to={'/carriers?search='+encodeURIComponent(carrierName(loadCarrier))}>{carrierName(loadCarrier)}</Link>
          {loadCarrier.carrier?.mc && <p className="muted">MC {loadCarrier.carrier.mc}</p>}</> : <p>Carrier unavailable</p>}</section>
        <section className="card"><h3>Broker</h3>{loadBroker ? <><Link to={'/brokers?search='+encodeURIComponent(loadBroker.name)}>{loadBroker.name}</Link>
          {loadBroker.phone && <p>{loadBroker.phone}</p>}{loadBroker.email && <p>{loadBroker.email}</p>}</> : <p>Broker unavailable</p>}</section>
        <section className="card"><h3>Assignment</h3><dl className="finance-role-list">
          <div><dt>Truck</dt><dd>{selected.truck_id ? truckNames.get(selected.truck_id) || 'Assigned truck' : 'Unassigned'}</dd></div>
          <div><dt>Driver</dt><dd>{selected.driver_id ? driverNames.get(selected.driver_id) || 'Assigned driver' : 'Unassigned'}</dd></div>
        </dl></section>
        <section className="card"><h3>Financial overview</h3><dl className="finance-role-list">
          <div><dt>Gross freight</dt><dd>{money(selected.gross_cents)}</dd></div>
          {loadCarrier && ['owner','manager','accountant'].includes(scope.role) && <div><dt>Current carrier terms</dt>
            <dd>{loadCarrier.fee_type==='flat' ? money(loadCarrier.weekly_fee_cents)+' / week' : loadCarrier.fee_bps/100+'%'}</dd></div>}
        </dl></section>
      </div>
    </Dialog>}
    {selected && action?.kind==='assign' && canEdit && selected.status==='booked' && <Assignment load={selected} trucks={trucks} drivers={drivers} request={request} close={close} changed={changed} />}
    {selected && action?.kind==='status' && allowedTargets(selected.status,scope.role).includes(action.next) &&
      <StatusChange load={selected} next={action.next} request={request} close={close} changed={changed} />}
    {selected && action?.kind==='history' && <History load={selected} request={request} close={close} />}
    {selected && action?.kind==='pod' && <PodPanel load={selected} scope={scope} request={request} close={close} refreshLoads={incoming.reload} />}
  </>
}

export default function Operations({ page, scope }: { page:OperationsPage; scope:Scope }) {
  const { search } = useLocation()
  if (!['owner','manager','dispatcher','accountant'].includes(scope.role)) return <p role="alert">You don’t have access to this page.</p>
  // Switching the authenticated user or agency unmounts protected lists, open forms, and in-flight requests.
  const key = [scope.userId,scope.agency,scope.role,page].join(':')
  return page==='loads'||page==='pod' ? <Shipments key={key + search} page={page} scope={scope} query={search} /> : <Directory key={key + search} page={page} scope={scope} />
}
