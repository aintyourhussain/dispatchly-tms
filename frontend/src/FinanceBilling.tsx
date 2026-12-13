import {useState, type FormEvent} from 'react'
import {useSearchParams} from 'react-router-dom'
import {Calculator, ReceiptText} from 'lucide-react'
import {Metric, StatusBadge} from './ArcticUI'
import {api, ApiError, formatDate as dateLabel, usd} from './api'
import {invoiceLabel, outstanding, parseCents, samePeriod, weekEnd, type BillingSelection, type Invoice} from './financeModel'
import {carrierName, FinanceDialog, FinanceStatus, FinanceTable, messageOf, saveDownload,
  useFinanceLifetime, useFinanceResource, type Carrier, type FinanceScope} from './FinanceUI'

const billingPath = '/api/cloud/billing/preview'
const invoicePath = '/api/cloud/invoices'
const reasonLabels: Record<string, string> = {
  period_overlaps_existing_invoice: 'An active invoice already overlaps this period.',
  load_already_invoiced: 'This load is already on an active invoice.',
  no_eligible_loads: 'No delivered loads with a verified proof of delivery were found.',
  requires_delivered_verified_attested_pod: 'The load must be delivered and its proof of delivery verified.',
}
const reasonLabel = (code?: string) => code && reasonLabels[code] || 'This item is not eligible for billing.'
const paymentMethods = [
  ['ach', 'ACH transfer'], ['wire', 'Wire transfer'], ['check', 'Check'],
  ['cash', 'Cash'], ['card', 'Card'], ['other', 'Other'],
]

type PreviewLine = {load_id?: string; description?: string; load_number?: string; delivery_date?: string;
  origin?: string; destination?: string; gross_cents: number; fee_cents: number}
type Excluded = {load_id?: string; load_number?: string; reason: string}
type Preview = BillingSelection & {
  agency_id: string; preview_only: true; can_create: boolean; block_reason?: string;
  total_gross_cents: number; fee_cents: number; fee_type: 'percentage' | 'flat';
  fee_bps: number; weekly_fee_cents: number; lines: PreviewLine[];
  excluded_loads: Excluded[]; blocked_loads: Excluded[]
}
type InvoiceDetails = {invoice: Invoice; lines: (PreviewLine & {id: string})[]; agency_name: string; carrier_name: string}
type InvoiceHistory = Invoice & {
  outstanding_cents: number | null
  payments: {id: string; method: string; received_date: string; amount_cents: number; reference?: string}[]
  issuance_event: {invoice_number: string; issued_date: string} | null
  void_event: {reason: string} | null
}
type InvoiceAction = 'details' | 'history' | 'issue' | 'payment' | 'void'

function PreviewResults({preview}: {preview: Preview}) {
  return <div className="finance-stack">
    <dl className="finance-metrics">
      <div><dt>Carrier freight revenue</dt><dd>{usd(preview.total_gross_cents)}</dd></div>
      <div><dt>{preview.fee_type === 'flat' ? 'Weekly flat fee' : 'Dispatch rate'}</dt>
        <dd>{preview.fee_type === 'flat' ? usd(preview.weekly_fee_cents) : `${preview.fee_bps / 100}%`}</dd></div>
      <div><dt>Draft invoice total</dt><dd>{usd(preview.fee_cents)}</dd></div>
    </dl>
    <FinanceTable columns={['Load or service', 'Delivery date', 'Route', 'Freight revenue', 'Dispatch fee']}
      rows={preview.lines.map((line, i) => ({id: line.load_id || String(i), cells: [
        line.load_number || line.description || 'Weekly dispatch service', dateLabel(line.delivery_date),
        [line.origin, line.destination].filter(Boolean).join(' → ') || '—', usd(line.gross_cents), usd(line.fee_cents),
      ]}))} empty="No billable lines for these dates."/>
    {([['Excluded loads', preview.excluded_loads], ['Blocked loads', preview.blocked_loads]] as const).map(([label, rows]) =>
      rows.length ? <div key={label}><h3>{label}</h3><ul>{rows.map((row, i) =>
        <li key={row.load_id || i}>{row.load_number || 'Load'} · {reasonLabel(row.reason)}</li>,
      )}</ul></div> : null,
    )}
    <p className={preview.can_create ? 'muted' : 'error'}>
      {preview.can_create ? 'This week is ready for a draft invoice.' : reasonLabel(preview.block_reason)}
    </p>
  </div>
}

function WeeklyBilling({scope, carriers, refreshRegister}: {
  scope: FinanceScope; carriers: Carrier[] | undefined; refreshRegister: () => void
}) {
  const lifetime = useFinanceLifetime()
  const [carrier, setCarrier] = useState('')
  const [start, setStart] = useState('')
  const [preview, setPreview] = useState<Preview>()
  const [pending, setPending] = useState<'preview' | 'draft'>()
  const [message, setMessage] = useState<{text: string; error?: boolean}>()
  const end = weekEnd(start)
  const selection = {carrier_id: carrier, period_start: start, period_end: end}
  const valid = !!end && !!carriers?.some(row => row.carrier_id === carrier)

  function invalidate() {
    setPreview(undefined)
    setMessage(undefined)
  }

  async function runPreview(event: FormEvent) {
    event.preventDefault()
    if (!valid || pending) return
    invalidate()
    setPending('preview')
    const signal = lifetime.current?.signal
    try {
      const query = new URLSearchParams(selection)
      const data = await api<Preview>(`${billingPath}?${query}`, {token: scope.token, agency: scope.agency, signal})
      if (signal?.aborted) return
      if (!data || !samePeriod(data, selection, scope.agency) || data.preview_only !== true ||
          typeof data.can_create !== 'boolean' || !Array.isArray(data.lines) ||
          !Array.isArray(data.excluded_loads) || !Array.isArray(data.blocked_loads) ||
          !['flat', 'percentage'].includes(data.fee_type) || !Number.isSafeInteger(data.fee_cents)) {
        throw new Error('We couldn’t confirm the billing preview. Try again.')
      }
      setPreview(data)
    } catch (error) {
      if (!signal?.aborted) setMessage({text: messageOf(error), error: true})
    } finally {
      if (!signal?.aborted) setPending(undefined)
    }
  }

  async function createDraft() {
    if (pending || !valid || !preview?.can_create || !samePeriod(preview, selection, scope.agency)) return
    invalidate()
    setPending('draft')
    const signal = lifetime.current?.signal
    try {
      const draft = await api<Invoice>(invoicePath, {token: scope.token, agency: scope.agency, signal,
        method: 'POST', body: selection})
      if (signal?.aborted) return
      if (!draft.id || draft.status !== 'draft' || !samePeriod(draft, selection, scope.agency)) {
        throw new Error('We couldn’t confirm creation. Review the invoice register before trying again.')
      }
      setMessage({text: `Draft created for ${usd(draft.fee_cents)}.`})
    } catch (error) {
      if (!signal?.aborted) setMessage({error: true, text: error instanceof ApiError && error.status < 500
        ? messageOf(error) : 'We couldn’t confirm creation. Review the invoice register before trying again.'})
    } finally {
      if (!signal?.aborted) {
        refreshRegister()
        setPending(undefined)
      }
    }
  }

  return <section id="weekly-billing" className="card finance-stack">
    <div><h2>Weekly billing</h2><p className="muted">Review eligible loads and dispatch fees for seven consecutive days.</p></div>
    <form className="fields finance-fields" onSubmit={runPreview}>
      <label>Carrier<select value={carrier} required disabled={!!pending} onChange={event => {
        setCarrier(event.target.value); invalidate()
      }}><option value="">Choose a carrier</option>{carriers?.map(row =>
        <option key={row.carrier_id} value={row.carrier_id}>{carrierName(row.carrier?.legal_name)}</option>,
      )}</select></label>
      <label>Period start<input type="date" value={start} required disabled={!!pending}
        onChange={event => {setStart(event.target.value); invalidate()}}/></label>
      <label>Period end<input type="date" readOnly value={end}/></label>
      <button className="button primary" disabled={!!pending || !valid}>Preview billing</button>
    </form>
    {pending && <p aria-live="polite" role="status">{pending === 'preview' ? 'Preparing preview…' : 'Creating draft…'}</p>}
    {message && <p className={message.error ? 'error' : undefined} role={message.error ? 'alert' : 'status'}>{message.text}</p>}
    {preview && <><PreviewResults preview={preview}/>
      <div><button className="button primary" type="button" disabled={!!pending || !preview.can_create}
        onClick={() => void createDraft()}>Create draft invoice</button></div></>}
  </section>
}

function DetailPanel({scope, item}: {scope: FinanceScope; item: Invoice}) {
  const {data, error} = useFinanceResource<InvoiceDetails>(`${invoicePath}/${encodeURIComponent(item.id)}`, scope)
  if (!data) return <FinanceStatus error={error} waiting="Loading invoice details…"/>
  if (data.invoice.id !== item.id || data.invoice.agency_id !== scope.agency) {
    return <FinanceStatus error="We couldn’t confirm the invoice details."/>
  }
  return <div className="finance-stack">
    <div className="finance-heading"><p>{data.carrier_name} · {dateLabel(data.invoice.period_start)} – {dateLabel(data.invoice.period_end)}</p>
      <StatusBadge status={invoiceLabel(data.invoice) === 'Partially Paid' ? 'partial' : data.invoice.status}>{invoiceLabel(data.invoice)}</StatusBadge></div>
    <dl className="finance-metrics"><div><dt>Carrier freight revenue</dt><dd>{usd(data.invoice.total_gross_cents)}</dd></div>
      <div><dt>Dispatch fees</dt><dd>{usd(data.invoice.fee_cents)}</dd></div>
      <div><dt>Recorded payments</dt><dd>{usd(data.invoice.recorded_payment_cents)}</dd></div>
      <div><dt>Known outstanding</dt><dd>{usd(outstanding(data.invoice))}</dd></div></dl>
    <FinanceTable columns={['Invoice line', 'Freight revenue', 'Dispatch fee']}
      rows={data.lines.map(line => ({id: line.id, cells: [line.description || 'Dispatch service', usd(line.gross_cents), usd(line.fee_cents)]}))}
      empty="No invoice lines found."/>
  </div>
}

function HistoryPanel({scope, item, onVerified}: {scope: FinanceScope; item: Invoice; onVerified: (id: string) => void}) {
  const {data, error} = useFinanceResource<InvoiceHistory>(`${invoicePath}/${encodeURIComponent(item.id)}/payments`, scope)
  if (!data) return <FinanceStatus error={error} waiting="Loading invoice history…"/>
  if (data.id !== item.id || data.agency_id !== scope.agency) return <FinanceStatus error="We couldn’t confirm the invoice history."/>
  return <div className="finance-stack">
    <dl className="finance-metrics"><div><dt>Invoice amount</dt><dd>{usd(data.fee_cents)}</dd></div>
      <div><dt>Recorded payments</dt><dd>{usd(data.recorded_payment_cents)}</dd></div>
      <div><dt>Known outstanding</dt><dd>{usd(data.outstanding_cents)}</dd></div></dl>
    <p><StatusBadge status={invoiceLabel(data) === 'Partially Paid' ? 'partial' : data.status}>{invoiceLabel(data)}</StatusBadge></p>
    {data.issuance_event && <p>{data.issuance_event.invoice_number} issued {dateLabel(data.issuance_event.issued_date)}.</p>}
    {data.void_event && <p><strong>Void reason:</strong> {data.void_event.reason}</p>}
    <FinanceTable columns={['Received', 'Method', 'Amount', 'Reference']}
      rows={data.payments.map(payment => ({id: payment.id, cells: [dateLabel(payment.received_date),
        paymentMethods.find(([key]) => key === payment.method)?.[1] || 'Other',
        usd(payment.amount_cents), payment.reference || '—',
      ]}))} empty="No payments recorded."/>
    <div><button className="button" type="button" onClick={() => onVerified(item.id)}>Refresh invoice register</button></div>
  </div>
}

function InvoiceDialog({scope, item, action, onClose, onSaved, onUncertain, onVerified}: {
  scope: FinanceScope; item: Invoice; action: InvoiceAction; onClose: () => void;
  onSaved: (text: string) => void; onUncertain: (id: string) => void; onVerified: (id: string) => void
}) {
  const lifetime = useFinanceLifetime()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string>()
  const title = {details: 'Invoice details', history: 'Invoice history', issue: 'Issue invoice',
    payment: 'Record payment', void: 'Void invoice'}[action]
  const due = outstanding(item)
  const today = new Date().toISOString().slice(0, 10)

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (busy) return
    setError(undefined)
    const form = new FormData(event.currentTarget)
    const read = (field: string) => String(form.get(field) ?? '').trim()
    let body: object | undefined
    try {
      if (action === 'payment') {
        const amount_cents = parseCents(read('amount'))
        if (due == null || amount_cents > due) throw new Error('The payment exceeds the outstanding balance.')
        const received_date = read('received_date')
        if (!received_date || received_date > today) throw new Error('Enter a valid payment date.')
        body = {amount_cents, request_id: crypto.randomUUID(), method: read('method'), reference: read('reference'), received_date}
      }
      if (action === 'void') {
        const reason = read('reason')
        if (reason.length < 5) throw new Error('Enter at least five characters to explain why this invoice is being voided.')
        body = {reason}
      }
    } catch (error) {setError(messageOf(error)); return}
    const signal = lifetime.current?.signal
    setBusy(true)
    try {
      const suffix = action === 'payment' ? 'payments' : action
      const result = await api<InvoiceHistory>(`${invoicePath}/${encodeURIComponent(item.id)}/${suffix}`,
        {method: 'POST', token: scope.token, agency: scope.agency, body, signal})
      if (signal?.aborted) return
      if (result.id !== item.id || result.agency_id !== scope.agency) throw new Error('Unconfirmed invoice action')
      onSaved(action === 'issue' ? `Invoice ${result.invoice_number} issued.`
        : action === 'payment' ? `Payment recorded. Outstanding balance ${usd(result.outstanding_cents)}.` : 'Invoice voided.')
    } catch (error) {
      if (signal?.aborted) return
      if (error instanceof ApiError && error.status < 500 && error.status >= 400) setError(messageOf(error))
      else onUncertain(item.id)
    } finally {
      if (!signal?.aborted) setBusy(false)
    }
  }

  return <FinanceDialog title={title} onClose={onClose} busy={busy}>
    {action === 'details' ? <DetailPanel scope={scope} item={item}/>
      : action === 'history' ? <HistoryPanel scope={scope} item={item} onVerified={onVerified}/>
      : <form onSubmit={submit} className="finance-stack">
        <p>{item.invoice_number || 'Draft invoice'}</p>
        {action === 'issue' && <p>Issue this invoice for <strong>{usd(item.fee_cents)}</strong>? This assigns an official invoice number and locks the charges.</p>}
        {action === 'void' && <label>Reason for voiding<textarea name="reason" rows={3} required minLength={5} maxLength={500} disabled={busy}/></label>}
        {action === 'payment' && <><p>Record funds already received. Leave bank and card numbers out of the reference.</p>
          <div className="fields finance-fields">
          <label>Amount received (USD)<input name="amount" autoComplete="off" inputMode="decimal" required
            defaultValue={due == null ? '' : (due / 100).toFixed(2)} disabled={busy}/></label>
          <label>Method<select name="method" disabled={busy}>{paymentMethods.map(([key, label]) =>
            <option value={key} key={key}>{label}</option>,
          )}</select></label>
          <label>Date received<input type="date" name="received_date" defaultValue={today} max={today} required disabled={busy}/></label>
          <label>Reference (optional)<input name="reference" maxLength={200} disabled={busy}/></label>
        </div></>}
        {error && <p className="error" role="alert">{error}</p>}
        <div><button className={action === 'void' ? 'button danger' : 'button primary'} disabled={busy}>
          {busy ? 'Saving…' : title}
        </button></div>
      </form>}
  </FinanceDialog>
}

export default function FinanceBilling({scope}: {scope: FinanceScope}) {
  const lifetime = useFinanceLifetime()
  const [revision, setRevision] = useState(0)
  const [status, setStatus] = useState('all')
  const [params] = useSearchParams()
  const [query, setQuery] = useState(params.get('search') || '')
  const [selectedCarrier, setSelectedCarrier] = useState(params.get('carrier') || '')
  const [dialog, setDialog] = useState<{action: InvoiceAction; item: Invoice}>()
  const [notice, setNotice] = useState<{text: string; error?: boolean}>()
  const [downloadId, setDownloadId] = useState<string>()
  const [uncertain, setUncertain] = useState<string[]>([])
  const carriers = useFinanceResource<Carrier[]>('/api/cloud/carriers', scope)
  const invoices = useFinanceResource<Invoice[]>(invoicePath, scope, revision)
  const names = new Map(carriers.data?.map(row => [row.carrier_id, carrierName(row.carrier?.legal_name)]))
  const rows = invoices.data?.filter(row => (status === 'all' || invoiceLabel(row) === status) &&
    (!selectedCarrier || row.carrier_id === selectedCarrier) && [
    row.invoice_number, names.get(row.carrier_id), invoiceLabel(row),
  ].some(value => value?.toLowerCase().includes(query.trim().toLowerCase())))
  const refreshRegister = () => setRevision(previous => previous + 1)
  const register = invoices.data || []
  const open = register.filter(item => item.status === 'issued')
  const knownOutstanding = open.reduce((total, item) => total + BigInt(outstanding(item) ?? 0), 0n)

  async function download(item: Invoice) {
    if (downloadId) return
    setDownloadId(item.id)
    setNotice(undefined)
    const signal = lifetime.current?.signal
    try {
      const blob = await api<Blob>(`${invoicePath}/${encodeURIComponent(item.id)}/pdf`,
        {token: scope.token, agency: scope.agency, signal, responseType: 'blob'})
      if (signal?.aborted) return
      if (!blob.type.startsWith('application/pdf')) throw new Error('We couldn’t confirm this invoice PDF.')
      const number = item.invoice_number?.replace(/[^A-Za-z0-9_-]/g, '')
      saveDownload(blob, number ? `${number}.pdf` : 'draft-invoice.pdf')
      setNotice({text: 'Invoice PDF downloaded.'})
    } catch (error) {
      if (!signal?.aborted) setNotice({error: true, text: messageOf(error)})
    } finally {
      if (!signal?.aborted) setDownloadId(undefined)
    }
  }

  const action = (item: Invoice, kind: InvoiceAction, label: string) => <button type="button" className={kind === 'void'
    ? 'button danger' : 'button'} onClick={() => setDialog({action: kind, item})}>{label}</button>
  return <div className="finance-stack">
    {invoices.data && <div className="metric-grid" aria-label="Invoice register summary">
      <div className="card"><Metric label="Draft invoices" value={register.filter(item => item.status === 'draft').length} detail="Current register" /></div>
      <div className="card"><Metric label="Open invoices" value={open.length} detail="Current register" /></div>
      <div className="card"><Metric label="Paid invoices" value={register.filter(item => item.status === 'paid').length} detail="Current register" /></div>
      <div className="card"><Metric label="Known outstanding" value={usd(knownOutstanding)} detail="Current register" /></div>
    </div>}
    <nav className="finance-jumps" aria-label="Billing sections">
      <a className="button" href="#weekly-billing"><Calculator size={15} aria-hidden="true" />Weekly billing</a>
      <a className="button" href="#invoice-register"><ReceiptText size={15} aria-hidden="true" />Invoice register</a>
    </nav>
    {carriers.error && <FinanceStatus error={carriers.error}/>}
    <section id="invoice-register" className="card finance-stack">
      <div className="finance-heading"><div><h2>Settlement ledger</h2><p className="muted">Search the 100 most recent invoices. See Reports for complete period totals.</p></div>
        <button className="button" type="button" onClick={refreshRegister}>Refresh</button></div>
      {notice && <p role={notice.error ? 'alert' : 'status'} className={'feedback ' + (notice.error ? 'error' : 'success')}>{notice.text}</p>}
      <div className="fields finance-fields">
        <label>Search invoices<input type="search" value={query} onChange={event => setQuery(event.target.value)} placeholder="Invoice number, carrier or status"/></label>
        <label>Carrier<select value={selectedCarrier} onChange={event => setSelectedCarrier(event.target.value)}><option value="">All carriers</option>
          {[...names].map(([id, name]) => <option key={id} value={id}>{name}</option>)}
        </select></label>
        <label>Status<select value={status} onChange={event => setStatus(event.target.value)}><option value="all">All statuses</option>
          {['Draft','Issued','Partially Paid','Paid','Void'].map(value => <option key={value}>{value}</option>)}
        </select></label>
      </div>
      {rows ? <FinanceTable columns={['Invoice / carrier', 'Billing period', 'Freight revenue', 'Dispatch fee', 'Payment / balance', 'Status', 'Actions']}
        rows={rows.map(item => {
          const ready = !uncertain.includes(item.id)
          const balance = outstanding(item)
          const canPdf = item.status === 'draft' || !!item.invoice_number
          const canVoid = (scope.role === 'owner' || scope.role === 'manager') &&
            (item.status === 'draft' || (item.status === 'issued' && item.recorded_payment_cents === 0))
          return {id: item.id, cells: [
            <><strong>{item.invoice_number || 'Draft invoice'}</strong><br /><small>{names.get(item.carrier_id) || 'Carrier name unavailable'}</small></>,
            <>{dateLabel(item.period_start)}<br /><small>to {dateLabel(item.period_end)}</small></>,
            usd(item.total_gross_cents), usd(item.fee_cents),
            <>{usd(item.recorded_payment_cents)} paid<br /><small>{usd(balance)} outstanding</small></>,
            <StatusBadge status={invoiceLabel(item) === 'Partially Paid' ? 'partial' : item.status}>{invoiceLabel(item)}</StatusBadge>,
            <div className="finance-actions">
              {canPdf && action(item, 'details', 'Details')}
              {canPdf && <button className="button" type="button" disabled={!!downloadId} onClick={() => void download(item)}>
                {downloadId === item.id ? 'Preparing…' : 'PDF'}</button>}
              {action(item, 'history', 'History')}
              {ready && item.status === 'draft' && action(item, 'issue', 'Issue')}
              {ready && item.status === 'issued' && balance != null && balance > 0 && action(item, 'payment', 'Record payment')}
              {ready && canVoid && action(item, 'void', 'Void')}
            </div>,
          ]}
        })} empty="No invoices match this view."/> : <FinanceStatus error={invoices.error} waiting="Loading invoices…"/>}
    </section>
    <WeeklyBilling scope={scope} carriers={carriers.data} refreshRegister={refreshRegister}/>
    {dialog && <InvoiceDialog {...dialog} scope={scope} onClose={() => setDialog(undefined)}
      onSaved={text => {setDialog(undefined); setNotice({text}); refreshRegister()}}
      onUncertain={id => {
        setUncertain(current => [...current, id]); setDialog(undefined)
        setNotice({error: true, text: 'We couldn’t confirm the result. Open invoice history and refresh the register before trying again.'})
      }}
      onVerified={id => {
        setUncertain(current => current.filter(value => value !== id)); setDialog(undefined); refreshRegister()
      }}/>}
  </div>
}
