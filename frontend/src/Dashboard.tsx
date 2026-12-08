import { useEffect, useState } from 'react'
import { Link } from 'react-router-dom'
import { ArrowRight, ClipboardList, FileCheck2, Plus, Truck, Users } from 'lucide-react'
import { api, ApiError, formatDate, usd, type Scope } from './api'
import { EmptyState, Metric, PageHeader, StatusBadge } from './ArcticUI'

type Stop = { id: string; load_number: string; origin?: string; destination?: string; pickup_date?: string; delivery_date?: string }
type Activity = { id: string; load_number: string; event_type: string; new_status?: string; created_at: string }
type Totals = {
  active_carriers: number; active_trucks: number; active_drivers: number
  active_loads: number; delivered_loads: number; pending_pods: number; awaiting_review: number
  pickups: Stop[]; deliveries: Stop[]; activity: Activity[]
}
type Recent = Stop & { status: string; gross_cents: number }
type Report = {
  rows: { issued_cents: string; recorded_cents: string; outstanding_cents: string; unknown_balance_count: number }[]
  loads: { delivered_gross_cents: string }
}
const names: Record<string,string> = {
  booked:'Booked', dispatched:'Dispatched', picked_up:'Picked Up', in_transit:'In Transit', delivered:'Delivered', cancelled:'Canceled',
  assignment_changed:'Assignment updated', pod_uploaded:'POD uploaded', pod_verified:'POD verified', pod_rejected:'POD rejected',
}
const today = () => new Date().toISOString().slice(0, 10)

function Schedule({ title, stops, pickup }: { title: string; stops: Stop[]; pickup?: boolean }) {
  return <section className="card"><h2>{title}</h2>{stops.length ? <ul className="clean-list">
    {stops.map(stop => <li key={stop.id}><div><strong>{stop.load_number}</strong><small>{pickup ? stop.origin : stop.destination}</small></div>
      <time>{formatDate(pickup ? stop.pickup_date : stop.delivery_date)}</time></li>)}</ul> : <p className="muted">No stops scheduled.</p>}</section>
}

export default function Dashboard({ scope, agencyName }: { scope: Scope; agencyName: string }) {
  const [totals, setTotals] = useState<Totals>()
  const [recent, setRecent] = useState<Recent[]>()
  const [totalsError, setTotalsError] = useState<'setup' | 'unavailable'>()
  const [totalsRevision, setTotalsRevision] = useState(0)
  const [recentUnavailable, setRecentUnavailable] = useState(false)
  const [range, setRange] = useState({ start: today().slice(0, 7) + '-01', end: today() })
  const [period, setPeriod] = useState(range)
  const [report, setReport] = useState<Report>()
  const [reportError, setReportError] = useState('')
  const operational = scope.role !== 'viewer'
  const financial = ['owner','manager','accountant'].includes(scope.role)
  const canCreate = scope.role === 'owner' || scope.role === 'manager'
  const { token, agency } = scope
  useEffect(() => {
    if (!operational) return
    const control = new AbortController()
    api<Totals>('/api/cloud/dashboard', { token, agency, signal: control.signal })
      .then(value => { if (!control.signal.aborted) setTotals(value) })
      .catch((error: unknown) => {
        if (control.signal.aborted) return
        const detail = error instanceof ApiError && error.status === 503 ? error.detail : null
        setTotalsError(detail && typeof detail === 'object' && 'code' in detail &&
          detail.code === 'agency_dashboard_setup_incomplete' ? 'setup' : 'unavailable')
      })
    return () => control.abort()
  }, [token, agency, operational, totalsRevision])
  useEffect(() => {
    if (!operational) return
    const control = new AbortController()
    api<Recent[]>('/api/cloud/loads', { token, agency, signal: control.signal })
      .then(setRecent).catch(() => { if (!control.signal.aborted) setRecentUnavailable(true) })
    return () => control.abort()
  }, [token, agency, operational])
  useEffect(() => {
    if (!financial) return
    const control = new AbortController()
    api<Report>('/api/cloud/reports/billing?' + new URLSearchParams(period), { token, agency, signal: control.signal })
      .then(setReport).catch((error: Error) => { if (!control.signal.aborted) setReportError(error.message) })
    return () => control.abort()
  }, [token, agency, period, financial])
  if (!operational) return <><PageHeader title="Overview" description={agencyName} /><section className="card"><h2>Your agency workspace</h2><p>View your account details or contact your agency owner for access to operations.</p><Link to="/settings">Open Settings</Link></section></>
  const metrics = totals && [
    { title: 'Active loads', value: totals.active_loads, icon: ClipboardList, path: '/loads' },
    { title: 'Delivered loads', value: totals.delivered_loads, icon: Truck, path: '/loads?status=delivered' },
    { title: 'Pending PODs', value: totals.pending_pods, icon: FileCheck2, path: '/pod?status=needs_attention' },
    { title: 'Active carriers', value: totals.active_carriers, icon: Users, path: '/carriers' },
  ]
  const sum = (key: 'issued_cents' | 'recorded_cents' | 'outstanding_cents') =>
    report?.rows.reduce((total, row) => total + BigInt(row[key]), 0n)
  const receipts = sum('recorded_cents') ?? 0n
  const balance = sum('outstanding_cents') ?? 0n
  const known = receipts + balance
  const paidShare = known > 0n ? Number(receipts * 1000n / known) / 10 : 0
  return <><PageHeader title="Overview" description={agencyName} actions={canCreate
    ? <Link className="button primary" to="/loads?action=new"><Plus size={16} aria-hidden="true" />New load</Link>
    : <Link className="button" to="/loads">View loads <ArrowRight size={16} aria-hidden="true" /></Link>} />
  <div className="stack dashboard">
    {metrics ? <section className="metric-grid" aria-label="Operations totals">{metrics.map(({ title, value, icon, path }) =>
      <Link to={path} className="card metric" key={title}><Metric label={title} value={value.toLocaleString('en-US')} icon={icon} /></Link>)}</section>
      : totalsError ? <div className="feedback section-heading">
        <p role="status">{totalsError === 'setup'
          ? 'Operations totals need a database setup update. Contact your platform administrator.'
          : 'Operations totals are temporarily unavailable.'}</p>
        <button className="button" type="button" onClick={() => {
          setTotalsError(undefined)
          setTotalsRevision(current => current + 1)
        }}>Retry operations totals</button>
      </div>
        : <div className="skeleton-stack" role="status" aria-label="Loading operations"><span /></div>}
    {financial && <section className="card"><div className="section-heading"><h2>Financial overview</h2><Link to="/reports">Full report <ArrowRight size={14} /></Link></div>
      <form className="fields compact" onSubmit={event => {
        event.preventDefault()
        setReport(undefined); setReportError(''); setPeriod({ ...range })
      }}><label>From<input type="date" required value={range.start} max={range.end} onChange={e => setRange({ ...range, start: e.target.value })} /></label>
        <label>Through<input type="date" required value={range.end} min={range.start} onChange={e => setRange({ ...range, end: e.target.value })} /></label>
        <button className="button">Apply</button></form>
      {report ? <><dl className="metric-grid finance-values">
        <div><dt>Carrier gross freight</dt><dd>{usd(report.loads.delivered_gross_cents)}</dd></div>
        <div><dt>Agency dispatch earnings</dt><dd>{usd(sum('issued_cents'))}</dd></div>
        <div><dt>Recorded payments</dt><dd>{usd(receipts)}</dd></div>
        <div><dt>Known outstanding balance</dt><dd>{usd(balance)}</dd></div>
      </dl>{known > 0n && <figure className="payment-progress">
        <figcaption>Recorded share of known invoice balances <strong>{paidShare.toLocaleString('en-US')}%</strong></figcaption>
        <meter min={0} max={100} value={paidShare} aria-label="Recorded payments as a share of known invoice balances" />
      </figure>}<p className="muted">{formatDate(period.start)} – {formatDate(period.end)} · Loads by delivery date and invoices by billing-period end. Unknown balances are excluded from the outstanding total.</p></>
        : <p role="status" className="muted">{reportError || 'Loading financial totals…'}</p>}</section>}
    {totals && <div className="dashboard-attention">
      <section className="card"><h2>Needs attention</h2><ul className="clean-list">
        <li><Link to="/pod?status=needs_attention">Unverified PODs</Link><strong>{totals.pending_pods}</strong></li>
        <li><Link to="/pod?status=uploaded">PODs awaiting review</Link><strong>{totals.awaiting_review}</strong></li>
        {financial && report && <li><Link to="/billing">Known outstanding balance</Link><strong>{usd(balance)}</strong></li>}
      </ul></section>
      <div className="dashboard-grid"><Schedule title="Upcoming pickups" stops={totals.pickups} pickup />
        <Schedule title="Upcoming deliveries" stops={totals.deliveries} /></div>
    </div>}
    <section className="card"><div className="section-heading"><h2>Recent loads</h2><Link to="/loads">All loads <ArrowRight size={14} /></Link></div>
      {recent?.length ? <div className="table-wrap"><table><thead><tr>{['Load','Route','Delivery','Gross freight','Status'].map(title => <th key={title} scope="col">{title}</th>)}</tr></thead>
        <tbody>{recent.slice(0, 6).map(load => <tr key={load.id}><th scope="row"><Link to={'/loads?search=' + encodeURIComponent(load.load_number)}>{load.load_number}</Link></th><td>{load.origin} → {load.destination}</td>
          <td>{formatDate(load.delivery_date)}</td><td>{usd(load.gross_cents)}</td><td><StatusBadge status={load.status}>{names[load.status] || 'Unknown'}</StatusBadge></td></tr>)}</tbody></table></div>
        : recent ? <EmptyState>Your recent loads will appear here.</EmptyState>
          : <p className="muted" role="status">{recentUnavailable ? 'Recent loads are temporarily unavailable.' : 'Loading recent loads…'}</p>}</section>
    {totals && <details className="card dashboard-activity"><summary>Fleet and review activity</summary>
      <p className="muted">{totals.active_trucks} active trucks · {totals.active_drivers} active drivers</p>
      <ul className="clean-list">{totals.activity.map(event => <li key={event.id}><div><strong>{event.load_number}</strong><small>{names[event.new_status || ''] || names[event.event_type] || 'Status updated'}</small></div><time>{formatDate(event.created_at)}</time></li>)}</ul>
      {!totals.activity.length && <p className="muted">No recent activity.</p>}</details>}
  </div></>
}
