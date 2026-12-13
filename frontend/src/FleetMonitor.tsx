import { Link } from 'react-router-dom'
import { ArrowRight } from 'lucide-react'
import { StatusBadge } from './ArcticUI'
import { formatDate } from './api'
import dashboardMap from './midnight-fleet-illustration.svg'
import trackingMap from './midnight-tracking-illustration.svg'
import shipmentMap from './midnight-shipment-illustration.svg'

const maps = { dashboard: dashboardMap, tracking: trackingMap, shipment: shipmentMap }

type Trip = {
  id: string; load_number: string; origin?: string; destination?: string; status: string; delivery_date?: string
}

export const activeTrip = (trip: Trip) => ['booked', 'dispatched', 'picked_up', 'in_transit'].includes(trip.status)
const tripStatus: Record<string, string> = { booked: 'Booked', dispatched: 'Dispatched', picked_up: 'Picked up', in_transit: 'In transit' }

export function FleetMap({ variant }: { variant: keyof typeof maps }) {
  return <section className="card fleet-map">
    <div className="section-heading"><h2>Live fleet</h2><StatusBadge status="pending">GPS unavailable</StatusBadge></div>
    <figure>
      <img src={maps[variant]} alt="" />
      <figcaption>Design illustration • No live vehicle positions or ETAs</figcaption>
    </figure>
  </section>
}

export function TripMonitor({ trips, pending, failure, onRetry }: {
  trips: Trip[]; pending: boolean; failure?: string; onRetry?: () => void
}) {
  return <section className="card trip-monitor">
    <h2>Trip monitor</h2>
    {pending && <p className="muted" role="status">Loading shipment milestones…</p>}
    {failure && <p className="feedback error" role="alert">{failure} {onRetry &&
      <button type="button" className="button" onClick={onRetry}>Try again</button>}</p>}
    {!pending && !failure && !trips.length && <p className="muted">No active trips in the current list.</p>}
    <ul>{trips.map(trip => <li key={trip.id}>
      <div className="section-heading">
        <Link to={'/loads?' + new URLSearchParams({load: trip.id})}>{trip.load_number}</Link>
        <StatusBadge status={trip.status}>{tripStatus[trip.status] || trip.status}</StatusBadge>
      </div>
      <strong>{trip.origin} → {trip.destination}</strong>
      <small>Scheduled delivery {formatDate(trip.delivery_date)}</small>
    </li>)}</ul>
    <Link className="inline-action" to="/dispatch">View dispatch board <ArrowRight size={14} aria-hidden="true" /></Link>
  </section>
}
