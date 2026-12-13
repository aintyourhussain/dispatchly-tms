import { useCallback, useState } from 'react'
import { RefreshCw } from 'lucide-react'
import { Metric, PageHeader } from './ArcticUI'
import { activeTrip, FleetMap, TripMonitor } from './FleetMonitor'
import { display, type Fleet, type Load, type Scope, useOpsRequest, useRecords } from './ops-core'

export default function Tracking({ scope }: { scope: Scope }) {
  const request = useOpsRequest(scope)
  const records = useRecords(useCallback(signal => request<Load[]>('/loads', {signal}), [request]))
  const trucks = useRecords(useCallback(signal => request<Fleet[]>('/trucks', {signal}), [request]))
  const [status, setStatus] = useState('')
  const [shipment, setShipment] = useState('')
  const [truckId, setTruckId] = useState('')
  const trips = (records.data || []).filter(activeTrip)
  const filtered = trips.filter(trip => (!status || trip.status === status) && (!truckId || trip.truck_id === truckId))
  const selected = filtered.find(trip => trip.id === shipment)

  return <><PageHeader title="Live map" description="Monitor shipment milestones and fleet tracking."
    actions={<button className="button primary" type="button" onClick={() => { records.reload(); trucks.reload() }}
      disabled={records.loading || trucks.loading}>
      <RefreshCw size={15} aria-hidden="true" /> Refresh trips</button>} />
    <div className="stack">
      <div className="metric-grid">
        <div className="card"><Metric label="Online units" value="—" detail="GPS unavailable" /></div>
        <div className="card"><Metric label="In-transit shipments" value={records.data ? trips.filter(trip => trip.status === 'in_transit').length : '—'} detail="Current shipment list" /></div>
        <div className="card"><Metric label="Stopped vehicles" value="—" detail="GPS unavailable" /></div>
        <div className="card"><Metric label="GPS exceptions" value="—" detail="GPS unavailable" /></div>
      </div>
      <div className="ops-filters">
        <label>Trip status<select value={status} onChange={event => {setStatus(event.target.value); setShipment('')}}>
          <option value="">All active statuses</option>
          {['booked','dispatched','picked_up','in_transit'].map(value => <option value={value} key={value}>{display(value)}</option>)}
        </select></label>
        <label>Truck<select name="tracking-truck" value={truckId} disabled={!trucks.data || trucks.loading}
          onChange={event => {setTruckId(event.target.value); setShipment('')}}>
          <option value="">All trucks</option>
          {trucks.data?.map(unit => <option value={unit.id} key={unit.id}>{unit.unit_number || 'Truck'} · {display(unit.status)}</option>)}
        </select></label>
        <label>Shipment<select value={shipment} onChange={event => setShipment(event.target.value)}>
          <option value="">All visible shipments</option>
          {filtered.map(trip => <option key={trip.id} value={trip.id}>{trip.load_number}</option>)}
        </select></label>
      </div>
      {trucks.error && <p className="feedback" role="status">Truck records are unavailable. Refresh trips to retry.</p>}
      <div className="fleet-layout"><FleetMap variant="tracking" />
        <TripMonitor trips={selected ? [selected] : filtered.slice(0, 5)} pending={records.loading && !records.data} failure={records.error} />
      </div>
    </div>
  </>
}
