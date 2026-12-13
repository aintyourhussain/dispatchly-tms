import { lazy, Suspense, useCallback, useDeferredValue, useState } from 'react'
import { Link, useLocation } from 'react-router-dom'
import { ArrowDown, FileUp, MapPin, Plus } from 'lucide-react'
import { Metric, PageHeader, StatusBadge, SuccessToast } from './ArcticUI'
import { FleetMap } from './FleetMonitor'
import { saveDownload } from './FinanceUI'
import { carrierName, dateLabel, Dialog, display, editor, money, Table, useMutation, useOpsRequest, useRecords } from './ops-core'
import type { Broker, Carrier, Fleet, Load, LoadStatus, LoadStop, RequestData, Scope } from './ops-core'
import { allowedTargets, Assignment, History, PodPanel, StatusChange } from './ops-load-details'

export type OperationsPage = 'dispatch' | 'loads' | 'pod'
const LoadEditor = lazy(() => import('./ops-load-editor').then(module => ({ default: module.LoadEditor })))
const TruckRoutePlanner = lazy(() => import('./TruckRoutePlanner'))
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

const dispatchStages = ['Unassigned', 'Assigned', 'Picked up', 'In transit', 'Delivered'] as const
function dispatchStage(load: Load): typeof dispatchStages[number] | undefined {
  if (load.status === 'booked') return load.truck_id && load.driver_id ? 'Assigned' : 'Unassigned'
  if (load.status === 'dispatched') return 'Assigned'
  if (load.status === 'picked_up') return 'Picked up'
  if (load.status === 'in_transit') return 'In transit'
  if (load.status === 'delivered') return 'Delivered'
}

function DispatchColumns({ rows, assignment, open, canEdit }: {
  rows: Load[]; assignment: (load: Load) => string; open: (load: Load, assign?: boolean) => void; canEdit: boolean
}) {
  return <div className="dispatch-columns" aria-label="Dispatch stages">{dispatchStages.map(stage => {
    const loads = rows.filter(load => dispatchStage(load) === stage)
    return <section className="card dispatch-column" key={stage}>
      <div className="section-heading"><h2>{stage}</h2><StatusBadge status="active">{loads.length}</StatusBadge></div>
      {loads.length ? <ul>{loads.map(load => <li key={load.id}>
        <button type="button" className="ops-link" onClick={() => open(load)}>{load.load_number}</button>
        <strong>{load.origin} → {load.destination}</strong>
        <small>{assignment(load)}</small>
        <small>Pickup {dateLabel(load.pickup_date)}</small>
        <small>Delivery {dateLabel(load.delivery_date)}</small>
        <span className="dispatch-rate">{money(load.gross_cents)}</span>
        {load.status === 'delivered' && load.pod_status !== 'verified' && <StatusBadge status="pending">POD due</StatusBadge>}
        {canEdit && stage === 'Unassigned' && <button type="button" className="ops-link" onClick={() => open(load, true)}>Assign truck and driver</button>}
      </li>)}</ul> : <p className="muted">No matching shipments.</p>}
    </section>
  })}</div>
}

function useShipmentRecords<T>(request: RequestData, path: string, label: string, enabled = true) {
  return useRecords(useCallback(async signal => {
    if (!enabled) return [] as T[]
    const records = await request<T[]>(path, { signal, timeoutMs: 15_000 })
    if (!Array.isArray(records)) throw new Error(`The server returned an invalid ${label} list.`)
    return records
  }, [request, path, label, enabled]))
}

function Shipments({ page, scope, query }: { page:'loads'|'pod'|'dispatch'; scope:Scope; query:string }) {
  const request = useOpsRequest(scope)
  const isPod = page === 'pod'
  const isBoard = page === 'dispatch'
  const [planningLoad, setPlanningLoad] = useState<string>()
  const incoming = useShipmentRecords<Load>(request, '/loads', 'shipment')
  const carrierList = useShipmentRecords<Carrier>(request, '/carriers', 'carrier')
  const brokerList = useShipmentRecords<Broker>(request, '/brokers', 'broker', !isPod)
  const truckList = useShipmentRecords<Fleet>(request, '/trucks', 'truck', !isPod)
  const driverList = useShipmentRecords<Fleet>(request, '/drivers', 'driver', !isPod)
  const params = new URLSearchParams(query)
  const [search,setSearch]=useState(params.get('search') || '')
  const deferredSearch = useDeferredValue(search).trim().toLowerCase()
  const [filter,setFilter]=useState(params.get('status') || '')
  const [carrier,setCarrier]=useState(params.get('carrier') || '')
  const [assigned,setAssigned]=useState('')
  const [from,setFrom]=useState('')
  const [through,setThrough]=useState('')
  const loadId = params.get('load')
  const [action,setAction]=useState<Action|null>(() => !isPod && loadId ? {kind:'details',id:loadId}
    : !isPod && params.get('action') === 'new' ? {kind:'manual'} : null)
  const [notice,setNotice]=useState('')
  const canEdit=editor(scope.role)
  const loads = incoming.data || []
  const carriers = carrierList.data || []
  const brokers = brokerList.data || []
  const trucks = truckList.data || []
  const drivers = driverList.data || []
  const selected=action && 'id' in action ? loads.find(load => load.id===action.id) : undefined
  const selectedStops: LoadStop[] = selected?.stops?.length ? [...selected.stops].sort((a,b) => a.sequence_no-b.sequence_no) : selected ? [
    {id:'pickup',sequence_no:1,stop_type:'pickup',facility:null,location:selected.origin,address:null,
      scheduled_date:selected.pickup_date,scheduled_time:null,instructions:null,status:'pending',pod_status:'not_required'},
    {id:'delivery',sequence_no:2,stop_type:'delivery',facility:null,location:selected.destination,address:null,
      scheduled_date:selected.delivery_date,scheduled_time:null,instructions:null,status:'pending',pod_status:selected.pod_status},
  ] : []
  const close=() => setAction(action && 'id' in action && action.returnToDetails ? {kind:'details',id:action.id} : null)
  function changed(text:string) { setNotice(text);close();incoming.reload();brokerList.reload() }
  const names = new Map(carriers.map(c => [c.carrier_id,carrierName(c)]))
  const brokerNames = new Map(brokers.map(b => [b.id,b.name]))
  const truckNames = new Map(trucks.map(item => [item.id,item.unit_number]))
  const driverNames = new Map(drivers.map(item => [item.id,item.name]))
  const missingParties = !carriers.some(c => c.status==='active') || !brokers.length
  const missingCarrier = !carriers.some(c => c.status==='active')
  const canAssign = canEdit && !isPod && Boolean(truckList.data && driverList.data)
  const directories = [
    { label: 'Carrier', ...carrierList }, { label: 'Broker', ...brokerList },
    { label: 'Truck', ...truckList }, { label: 'Driver', ...driverList },
  ]
  const unavailableDirectories = directories.filter(directory => directory.error)
  const visible = page==='pod' ? loads.filter(load => load.status==='delivered') : loads
  const namespace=isPod ? 'Documents' : isBoard ? 'Dispatch board' : 'Shipments'
  const choices=isPod ? ['needs_attention','pending','uploaded','verified'] : ['booked','dispatched','picked_up','in_transit','delivered','cancelled','pod_due']
  const dateFor = (load:Load) => page === 'pod' ? load.delivery_date : load.pickup_date
  const matchesStatus = (load:Load) => !filter || (page === 'pod'
    ? filter === 'needs_attention' ? load.pod_status !== 'verified' : load.pod_status === filter
    : filter === 'pod_due' ? load.status === 'delivered' && load.pod_status !== 'verified' : load.status === filter)
  const rows = visible.filter(load => matchesStatus(load) &&
    (!carrier || load.carrier_id === carrier) && (!from || dateFor(load) >= from) &&
    (!through || dateFor(load) <= through) &&
    (!assigned || (assigned === 'yes') === Boolean(load.truck_id && load.driver_id)) &&
    [load.load_number,load.origin,load.destination,names.get(load.carrier_id),brokerNames.get(load.broker_id)]
      .some(label => label?.toLowerCase().includes(deferredSearch)))
  const assignment = (load:Load) => [truckNames.get(load.truck_id || '') || (load.truck_id?'Assigned truck':''),
    driverNames.get(load.driver_id || '') || (load.driver_id?'Assigned driver':'')].filter(Boolean).join(' · ') || 'Unassigned'
  const loadCarrier = selected && carriers.find(row => row.carrier_id === selected.carrier_id)
  const loadBroker = selected && brokers.find(row => row.id === selected.broker_id)
  const targets = selected ? allowedTargets(selected.status, scope.role) : []
  const canDispatch = Boolean(selected?.truck_id && selected.driver_id)
  const nextStatus = targets.find(status => status !== 'cancelled' && (status !== 'dispatched' || canDispatch))
  return <>
    <PageHeader title={namespace} description={isPod ? 'Upload and review proof of delivery for completed loads.'
      : isBoard ? 'Assign loads, monitor milestones and resolve dispatch exceptions.' : 'Manage shipments from booking through delivery.'}
      actions={!isPod && canEdit && <>
        <button className="button" type="button" disabled={missingCarrier || !brokerList.data || incoming.loading} onClick={() => setAction({kind:'import'})}><FileUp size={16} aria-hidden="true" />Import Rate Confirmation with AI</button>
        <button className="button primary" type="button" disabled={missingParties || incoming.loading} onClick={() => setAction({kind:'manual'})}><Plus size={16} aria-hidden="true" />{isBoard ? 'New shipment' : 'Create Load Manually'}</button>
      </>} />
    {incoming.loading && !incoming.data && <div className="skeleton-stack" role="status" aria-label={page==='pod'?'Loading deliveries':'Loading loads'}><span /><span /></div>}
    {incoming.error && <p className="feedback error" role="alert">Shipments could not be loaded. {incoming.error}{' '}
      <button className="button" type="button" onClick={incoming.reload}>Try again</button></p>}
    {unavailableDirectories.length > 0 && <p className="feedback" role="status">
      Unavailable directories: {unavailableDirectories.map(directory => directory.label).join(', ')}.{' '}
      <button className="button" type="button" onClick={() => unavailableDirectories.forEach(directory => directory.reload())}>
        Retry directories
      </button>
    </p>}
    {notice && <SuccessToast onDismiss={() => setNotice('')}>{notice}</SuccessToast>}
    {incoming.data && <>
      {loads.some(load => load.multi_stop_available === false) &&
        <p className="feedback" role="status">
          Some shipment routes could not be fully loaded. Check the saved rate confirmation for any missing stops.
        </p>}
      {!isPod && canEdit && carrierList.data && brokerList.data && missingParties && <p className="muted">{missingCarrier
        ? 'Add an active carrier before creating a load.' : 'Choose AI import to review a new broker, or add a broker before manual entry.'}</p>}
      {isBoard && <div className="metric-grid directory-metrics" aria-label="Dispatch board summary">
        {(['Unassigned','Picked up','In transit','Delivered'] as const).map(stage => <div className="card" key={stage}>
          <Metric label={stage} value={visible.filter(load => dispatchStage(load) === stage).length} detail="Current shipment list" />
        </div>)}
      </div>}
      {page === 'loads' && <div className="actions shipment-shortcuts" aria-label="Quick shipment filters">
        {[['', 'All shipments'], ['in_transit', 'In transit'], ['pod_due', 'POD due']].map(([key, label]) =>
          <button type="button" className="button" key={key} aria-pressed={filter === key} onClick={() => setFilter(key)}>{label}</button>)}
      </div>}
      <div className="ops-filters">
        <label className="ops-search">Search {page==='pod'?'deliveries':'loads'}<input type="search" placeholder="Load number, route or carrier" value={search} onChange={event=>setSearch(event.target.value)} /></label>
        <label>{page==='pod'?'POD status':'Load status'}<select value={filter} onChange={event=>setFilter(event.target.value)}>
          <option value="">All statuses</option>{choices.map(choice=><option key={choice} value={choice}>{display(choice)}</option>)}
        </select></label>
        <label>Carrier<select value={carrier} onChange={event=>setCarrier(event.target.value)}>
          <option value="">All carriers</option>{carriers.map(item=><option key={item.carrier_id} value={item.carrier_id}>{carrierName(item)}</option>)}
        </select></label>
        {!isPod && <label>Assignment<select value={assigned} onChange={event=>setAssigned(event.target.value)}>
          <option value="">Any assignment</option><option value="yes">Truck and driver assigned</option><option value="no">Needs assignment</option>
        </select></label>}
        <label>{page==='pod'?'Delivery':'Pickup'} from<input type="date" value={from} max={through || undefined} onChange={event=>setFrom(event.target.value)} /></label>
        <label>Through<input type="date" value={through} min={from || undefined} onChange={event=>setThrough(event.target.value)} /></label>
      </div>
      {loadId && !loads.some(load => load.id === loadId) && <p className="feedback" role="status">This shipment is unavailable in the current list.</p>}
      {isBoard && <DispatchColumns rows={rows} assignment={assignment} canEdit={canAssign}
        open={(load, assign) => setAction({kind:assign ? 'assign' : 'details',id:load.id})} />}
      {isPod && <section className="metric-grid" aria-label="Proof of delivery queue">
        <div className="card"><Metric label="Delivered loads" value={visible.length} detail="Current delivery list" /></div>
        {(['pending','uploaded','verified'] as const).map(status => <div className="card" key={status}>
          <Metric label={display(status)} value={visible.filter(load => load.pod_status === status).length} detail="Current delivery list" />
        </div>)}
      </section>}
      {isPod && <p className="ops-result-count">Saved rate confirmations are available in <Link to="/loads">shipment details</Link>.</p>}
      <p className="ops-result-count" role="status">{rows.length} of {visible.length} {page==='pod'?'delivered loads':'loads'} in the current list</p>
      <Table title={isPod ? 'Document inbox' : isBoard ? 'Dispatch queue' : 'Shipment register'}
        key={JSON.stringify([deferredSearch,filter,carrier,assigned,from,through])} rows={rows} rowId={row=>row.id} empty={page==='pod'?'No delivered loads match your filters.':'No loads match your filters.'}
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
      {page === 'loads' && rows[0] && <div className="shipment-summary">
        <section className="card">
          <h2>{rows[0].load_number} · {rows[0].origin} → {rows[0].destination}</h2>
          <p className="muted">{assignment(rows[0])}</p>
          <ul className="clean-list"><li>Pickup <time>{dateLabel(rows[0].pickup_date)}</time></li>
            <li>Delivery <time>{dateLabel(rows[0].delivery_date)}</time></li></ul>
          <button type="button" className="button primary" onClick={() => setAction({kind:'details',id:rows[0].id})}>Open shipment</button>
        </section>
        <FleetMap variant="shipment" />
      </div>}
    </>}
    {canEdit && ((!missingCarrier && brokerList.data && action?.kind==='import') || (!missingParties &&
      (action?.kind==='manual'||(action?.kind==='edit'&&selected?.status==='booked'&&selected.multi_stop_available!==false)))) && (
      <LoadEditor key={action.kind} mode={action.kind} load={selected} carriers={carriers} brokers={brokers} request={request} close={close} changed={changed} />
    )}
    {selected && action?.kind==='details' && <Dialog title={'Load · '+selected.load_number} onClose={close} className="detail-drawer load-details">
      <div className="section-heading"><strong>{names.get(selected.carrier_id) || 'Carrier unavailable'}</strong>
        <div className="actions"><StatusBadge status={selected.status}>{display(selected.status)}</StatusBadge>
          <StatusBadge status={selected.pod_status}>POD · {display(selected.pod_status)}</StatusBadge></div></div>
      <div className="ops-actions load-actions">
        {nextStatus && <button type="button" className="button primary" onClick={()=>setAction({kind:'status',id:selected.id,next:nextStatus,returnToDetails:true})}>
          Mark {display(nextStatus).toLowerCase()}</button>}
        {!nextStatus && canAssign && selected.status==='booked' &&
          <button type="button" className="button primary" onClick={()=>setAction({kind:'assign',id:selected.id,returnToDetails:true})}>Assign truck and driver</button>}
        <button type="button" className={selected.status==='delivered'?'button primary':'button'}
          onClick={()=>setAction({kind:'pod',id:selected.id,returnToDetails:true})}>Proof of delivery</button>
        <ConfirmationDownload key={selected.id} load={selected} request={request} />
        <details className="load-action-menu"><summary className="button">More actions</summary>
          <div className="card load-action-items">
            {canEdit && selected.status==='booked' && <button type="button" className="button" disabled={missingParties || selected.multi_stop_available===false}
              onClick={()=>setAction({kind:'edit',id:selected.id,returnToDetails:true})}>Edit load</button>}
            {canAssign && selected.status==='booked' && nextStatus && <button type="button" className="button"
              onClick={()=>setAction({kind:'assign',id:selected.id,returnToDetails:true})}>Assign truck and driver</button>}
            <button type="button" className="button" onClick={()=>setAction({kind:'history',id:selected.id,returnToDetails:true})}>Activity history</button>
            {targets.filter(next=>next!==nextStatus && (next!=='dispatched' || canDispatch)).map(next=><button key={next} type="button"
              className={next==='cancelled'?'button danger':'button'} onClick={()=>setAction({kind:'status',id:selected.id,next,returnToDetails:true})}>
              {next==='cancelled'?'Cancel load':'Mark '+display(next).toLowerCase()}</button>)}
          </div></details>
      </div>
      <section className="card route-card"><h3>Route stops ({selectedStops.length})</h3><ol className="load-stops">
        {selectedStops.map(stop => <li key={stop.id}><MapPin size={18} aria-hidden="true"/><div>
          <small>{stop.sequence_no}. {display(stop.stop_type)}{stop.facility ? ' · '+stop.facility : ''}</small>
          <strong>{stop.location}</strong>
          {stop.address && <span>{stop.address}</span>}
          {stop.scheduled_date && <time>{dateLabel(stop.scheduled_date)}{stop.scheduled_time ? ' · '+stop.scheduled_time : ''}</time>}
          {stop.instructions && <span>{stop.instructions}</span>}
        </div></li>)}
      </ol></section>
      {['owner', 'manager', 'dispatcher'].includes(scope.role) &&
        <button className="button" type="button" aria-expanded={planningLoad === selected.id}
          onClick={() => setPlanningLoad(planningLoad === selected.id ? undefined : selected.id)}>
          {planningLoad === selected.id ? 'Hide truck route planner' : 'Plan truck route'}
        </button>}
      {planningLoad === selected.id && ['owner', 'manager', 'dispatcher'].includes(scope.role) &&
        <Suspense fallback={<p role="status">Loading route planner…</p>}>
          <TruckRoutePlanner key={selected.id} load={selected} request={request}
            truckNumber={truckNames.get(selected.truck_id || '') || (selected.truck_id ? 'Assigned unit' : undefined)} />
        </Suspense>}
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
    {selected && action?.kind==='assign' && canAssign && selected.status==='booked' && <Assignment load={selected} trucks={trucks} drivers={drivers} request={request} close={close} changed={changed} />}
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
  return <Shipments key={key + search} page={page} scope={scope} query={search} />
}
