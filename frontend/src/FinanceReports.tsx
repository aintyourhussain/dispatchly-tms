import {useState, type FormEvent} from 'react'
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
const dateToday = () => new Date().toISOString().slice(0, 10)

export default function FinanceReports({scope}: {scope: FinanceScope}) {
  const [period, setPeriod] = useState<Period>(() => {
    const end = dateToday()
    return {start: end.slice(0, 8) + '01', end}
  })
  const [draft, setDraft] = useState(period)
  const [error, setError] = useState('')
  const [revision, setRevision] = useState(0)
  const {data, error: requestError} = useFinanceResource<BillingReport>(
    '/api/cloud/reports/billing?' + new URLSearchParams(period), scope, revision,
  )
  const report = data && data.start === period.start && data.end === period.end ? data : undefined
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
    setRevision(value => value + 1)
  }

  function download() {
    if (report && !changed) saveDownload(new Blob(['\ufeff' + reportCsv(report.rows)], {type: 'text/csv;charset=utf-8'}),
      `billing-${report.start}-${report.end}.csv`)
  }

  return <div className="finance-stack">
    <section className="card finance-stack">
      <h2>Billing period report</h2>
      <p className="muted">Invoices are grouped by billing period end and loads by delivery date. Recorded payments are the current totals on those invoices.</p>
      <form className="fields finance-fields" onSubmit={run}>
        <label>From<input type="date" required value={draft.start} onChange={event => setDraft({...draft, start: event.target.value})}/></label>
        <label>Through<input type="date" required value={draft.end} onChange={event => setDraft({...draft, end: event.target.value})}/></label>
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
