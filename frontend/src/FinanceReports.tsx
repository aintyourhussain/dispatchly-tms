import {useState, type FormEvent} from 'react'
import {Metric} from './ArcticUI'
import {formatDate as dateLabel, usd} from './api'
import {reportCsv, type ReportRow} from './financeModel'
import {carrierName, FinanceStatus, FinanceTable, saveDownload, useFinanceResource, type FinanceScope} from './FinanceUI'

export type BillingReport = {
  start: string
  end: string
  rows: ReportRow[]
  loads: {total: number; delivered: number; pod_verified: number; delivered_gross_cents: string}
}

type Period = {start: string; end: string}
type OperationsReport = Period & {
  buckets: (Period & {delivered: number; freight_cents: string})[]
  carriers: {id: string; name: string}[]
  rows: {carrier_id: string; carrier_name: string; total: number; delivered: number; pod_verified: number; freight_cents: string}[]
}
const dateToday = () => new Date().toISOString().slice(0, 10)

export default function FinanceReports({scope}: {scope: FinanceScope}) {
  const [period, setPeriod] = useState<Period>(() => {
    const end = dateToday()
    return {start: end.slice(0, 8) + '01', end}
  })
  const [draft, setDraft] = useState(period)
  const [error, setError] = useState('')
  const [revision, setRevision] = useState(0)
  const [carrier, setCarrier] = useState('')
  const [operationsCarrier, setOperationsCarrier] = useState('')
  const [chart, setChart] = useState<'delivered' | 'freight'>('delivered')
  const {data, error: requestError} = useFinanceResource<BillingReport>(
    '/api/cloud/reports/billing?' + new URLSearchParams(period), scope, revision,
  )
  const report = data && data.start === period.start && data.end === period.end ? data : undefined
  const operationsParams = new URLSearchParams({...period, ...(operationsCarrier ? {carrier_id: operationsCarrier} : {})})
  const operations = useFinanceResource<OperationsReport>('/api/cloud/reports/operations?' + operationsParams, scope, revision)
  const operationsRows = operations.data?.rows || []
  const delivered = operationsRows.reduce((total, row) => total + row.delivered, 0)
  const freight = operationsRows.reduce((total, row) => total + BigInt(row.freight_cents), 0n)
  const buckets = operations.data?.buckets || []
  const barValues = buckets.map(bucket => chart === 'delivered' ? BigInt(bucket.delivered) : BigInt(bucket.freight_cents))
  const peak = barValues.reduce((maximum, value) => value > maximum ? value : maximum, 1n)
  const changed = draft.start !== period.start || draft.end !== period.end
  const sum = (field: 'issued_cents' | 'recorded_cents' | 'outstanding_cents' | 'draft_cents' | 'unknown_balance_count') =>
    report?.rows.reduce((total, row) => total + BigInt(row[field]), 0n) ?? 0n
  const balances = (report?.rows || []).filter(row => BigInt(row.outstanding_cents) > 0n)
    .sort((a, b) => BigInt(a.outstanding_cents) > BigInt(b.outstanding_cents) ? -1 : BigInt(a.outstanding_cents) < BigInt(b.outstanding_cents) ? 1 : 0)
    .slice(0, 5)
  const largest = balances.length ? BigInt(balances[0].outstanding_cents) : 1n

  function run(event: FormEvent) {
    event.preventDefault()
    const first = Date.parse(draft.start + 'T00:00:00Z')
    const last = Date.parse(draft.end + 'T00:00:00Z')
    if (!Number.isFinite(first) || !Number.isFinite(last) || last < first || last - first > 365 * 86400000) {
      setError('Choose a valid report period of up to 366 days.')
      return
    }
    setError('')
    setPeriod(draft)
    setOperationsCarrier(carrier)
    setRevision(value => value + 1)
  }

  function download() {
    if (report && !changed) saveDownload(new Blob(['\ufeff' + reportCsv(report.rows)], {type: 'text/csv;charset=utf-8'}),
      `billing-${report.start}-${report.end}.csv`)
  }

  return <div className="finance-stack">
    {operations.data ? <>
      <div className="metric-grid">
        <div className="card"><Metric label="Deliveries" value={delivered} detail="By scheduled delivery date" /></div>
        <div className="card"><Metric label="Freight revenue per delivered load" value={delivered ? usd((freight + BigInt(delivered) / 2n) / BigInt(delivered)) : '—'} /></div>
        <div className="card"><Metric label="On-time delivery" value="—" detail="Actual delivery times unavailable" /></div>
        <div className="card"><Metric label="Equipment utilization" value="—" detail="Equipment activity unavailable" /></div>
      </div>
      <section className="card finance-stack">
        <div className="section-heading"><h2>{chart === 'delivered' ? 'Loads completed' : 'Freight revenue trend'}</h2>
          <label>Chart metric<select value={chart} onChange={event => setChart(event.target.value === 'freight' ? 'freight' : 'delivered')}>
            <option value="delivered">Deliveries</option><option value="freight">Freight revenue</option>
          </select></label></div>
        <div className="report-chart-scroll" tabIndex={0} role="region" aria-label="Shipment activity chart">
          <ol className="report-bars">{buckets.map((bucket, index) => {
            const amount = chart === 'delivered' ? bucket.delivered.toLocaleString() : usd(bucket.freight_cents)
            const label = dateLabel(bucket.start) + (bucket.start === bucket.end ? '' : ' – ' + dateLabel(bucket.end))
            return <li key={bucket.start} title={label + ' · ' + amount}>
              <span className="report-bar-value">{amount}</span>
              <span className="report-bar-track"><span style={{height: Number(barValues[index] * 100n / peak) + '%'}} /></span>
              <small><time dateTime={bucket.start}>{bucket.start.slice(5)}</time><span className="sr-only"> {label}</span></small>
            </li>
          })}</ol>
        </div>
        <p className="muted">By scheduled delivery date, for shipments recorded as delivered.</p>
      </section>
      <section className="card finance-stack"><h2>Carrier delivery performance</h2>
        <FinanceTable columns={['Carrier', 'Loads in period', 'Delivered', 'Verified PODs', 'Delivered freight']}
          rows={operationsRows.map(row => ({id: row.carrier_id, cells: [row.carrier_name, row.total, row.delivered,
            row.pod_verified, usd(row.freight_cents)]}))} empty="No carrier loads in this period." />
      </section>
    </> : operations.error
      ? <p className="feedback" role="status">Shipment analytics are unavailable. Billing reports remain available below.</p>
      : <FinanceStatus waiting="Loading shipment analytics…" />}
    <section className="card finance-stack">
      <h2>Billing period report</h2>
      <p className="muted">Invoices are grouped by billing period end and loads by delivery date. Recorded payments are the current totals on those invoices.</p>
      <form className="fields finance-fields" onSubmit={run}>
        <label>From<input type="date" required value={draft.start} onChange={event => setDraft({...draft, start: event.target.value})}/></label>
        <label>Through<input type="date" required value={draft.end} onChange={event => setDraft({...draft, end: event.target.value})}/></label>
        <label>Shipment analytics carrier<select value={carrier} onChange={event => setCarrier(event.target.value)}>
          <option value="">All carriers</option>
          {carrier && !operations.data?.carriers.some(item => item.id === carrier) && <option value={carrier}>Selected carrier</option>}
          {operations.data?.carriers.map(item => <option value={item.id} key={item.id}>{item.name}</option>)}
        </select></label>
        <button className="button primary" type="submit">Run report</button>
        <button className="button" type="button" disabled={!report || changed} onClick={download}>Export CSV</button>
      </form>
      {error && <FinanceStatus error={error}/>}
    </section>
    {!report ? <FinanceStatus error={requestError || (data ? 'We couldn’t confirm the reporting period.' : undefined)}
      waiting="Loading report…"/> : <>
      <section className="card finance-stack">
        <div className="finance-heading"><h2>Period totals</h2><span className="muted">{dateLabel(report.start)} – {dateLabel(report.end)}</span></div>
        <dl className="finance-metrics">
          <div><dt>Agency dispatch earnings</dt><dd>{usd(sum('issued_cents'))}</dd></div>
          <div><dt>Recorded payments</dt><dd>{usd(sum('recorded_cents'))}</dd></div>
          <div><dt>Known outstanding</dt><dd>{usd(sum('outstanding_cents'))}</dd></div>
          <div><dt>Draft fees</dt><dd>{usd(sum('draft_cents'))}</dd></div>
        </dl>
        <h3>Freight and delivery</h3>
        <dl className="finance-metrics">
          <div><dt>Delivered freight revenue</dt><dd>{usd(report.loads.delivered_gross_cents)}</dd></div>
          <div><dt>Loads in period</dt><dd>{report.loads.total}</dd></div>
          <div><dt>Delivered loads</dt><dd>{report.loads.delivered}</dd></div>
          <div><dt>Delivered with verified POD</dt><dd>{report.loads.pod_verified}</dd></div>
        </dl>
      </section>
      <section className="card finance-stack">
        <h2>Carrier breakdown</h2>
        {sum('unknown_balance_count') > 0n && <p className="muted">{sum('unknown_balance_count').toString()} historical
          invoices have an unknown payment balance and are excluded from the known outstanding total.</p>}
        <FinanceTable
          columns={['Carrier', 'Draft', 'Issued', 'Paid', 'Void', 'Draft fees', 'Issued fees', 'Recorded', 'Outstanding', 'Unknown balances']}
          rows={report.rows.map((row, index) => ({id: String(index), cells: [
            carrierName(row.carrier_name), row.draft_count, row.issued_count, row.paid_count, row.void_count,
            usd(row.draft_cents), usd(row.issued_cents), usd(row.recorded_cents), usd(row.outstanding_cents), row.unknown_balance_count,
          ]}))} empty="No invoices in this period."/>
      </section>
      {balances.length > 0 && <section className="card finance-stack"><h2>Largest known balances</h2>
        <ul className="finance-chart">{balances.map((row, index) => <li key={index}>
          <div className="finance-heading"><strong>{carrierName(row.carrier_name)}</strong><span>{usd(row.outstanding_cents)}</span></div>
          <meter min={0} max={10000} value={Number(BigInt(row.outstanding_cents) * 10000n / largest)}
            aria-label={`${carrierName(row.carrier_name)} outstanding balance relative to the largest`}/>
        </li>)}</ul>
      </section>}
    </>}
  </div>
}
