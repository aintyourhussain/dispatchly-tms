import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { Building2, ChevronRight, ClipboardCheck, CreditCard, LayoutDashboard, Menu, Receipt, ShieldCheck, ShieldOff, Wallet } from 'lucide-react'
import { api, ApiError, formatDate, usd } from './api'
import { useAuth } from './Auth'
import { EmptyState, Metric, Modal as ArcticModal, PageHeader, StatusBadge, SuccessToast } from './ArcticUI'
import { SidebarAccount } from './SidebarAccount'

type Review = 'pending' | 'approved' | 'rejected'
type Subscription = 'none' | 'trial' | 'active' | 'cancelled' | 'legacy'
type Action = 'approve' | 'reject' | 'suspend' | 'resume' | 'activate_subscription' | 'set_trial' | 'cancel_subscription'
type PlatformAgency = {
  id: string; name: string; status: 'active' | 'suspended'; created_at: string
  review_status: Review; subscription_status: Subscription; plan_name: string | null
  monthly_cents: number; access_until: string | null; revision: number; entitled: boolean
  member_count: number; owner_emails: string[]
}
type Summary = {
  agencies: number; pending: number; active: number; blocked: number
  estimated_mrr_cents: string; recorded_receipts_month_cents: string
}
type Page = { rows: PlatformAgency[]; summary: Summary; next_cursor: string | null }
type Plan = { id: string; revision: number; name: string; monthly_cents: number; enabled: boolean }
type History = {
  applicants?: { name: string | null; company: string | null; job_title: string | null }[]
  events: { action: Action; reason: string; created_at: string; before_state?: Partial<AuditState>; after_state?: Partial<AuditState> }[]
  receipts: { id: string; reference: string; amount_cents: number; received_date: string }[]
}
type AuditState = { agency_status: string; review_status: string; subscription_status: string; plan_name: string }
type Filters = { query: string | null; review_status: Review | null }
type Modal = { kind: 'manage' | 'history' | 'receipt'; agency: PlatformAgency } | { kind: 'plans' }

const platformPath = '/api/cloud/platform'
const emptyFilters: Filters = { query: null, review_status: null }
const views = [
  { id: 'overview', label: 'Overview', icon: LayoutDashboard },
  { id: 'agencies', label: 'Agencies', icon: Building2 },
  { id: 'applications', label: 'Applications', icon: ClipboardCheck },
  { id: 'subscriptions', label: 'Subscriptions', icon: CreditCard },
] as const
type PlatformView = (typeof views)[number]['id']
const actionLabels: Record<Action, string> = {
  approve: 'Approve and start a 14-day trial',
  reject: 'Reject application',
  suspend: 'Suspend agency',
  resume: 'Reactivate agency',
  activate_subscription: 'Activate or renew subscription',
  set_trial: 'Set trial',
  cancel_subscription: 'Cancel subscription',
}
const statuses: Record<string, string> = {
  pending: 'Pending', approved: 'Approved', rejected: 'Rejected', legacy: 'Active',
  active: 'Active', none: 'No subscription', trial: 'Trial', cancelled: 'Canceled', suspended: 'Suspended',
}
const statusLabel = (value?: string) => (value && statuses[value]) || '—'

function subscriptionState(agency: PlatformAgency) {
  return !agency.entitled && agency.access_until && ['active', 'trial'].includes(agency.subscription_status) &&
    Date.parse(agency.access_until) <= Date.now() ? 'expired' : agency.subscription_status
}

function accessLabel(agency: PlatformAgency) {
  if (agency.review_status === 'pending') return 'Pending approval'
  if (agency.review_status === 'rejected') return 'Rejected'
  if (agency.status === 'suspended') return 'Suspended'
  return agency.entitled ? 'Active' : subscriptionState(agency) === 'expired' ? 'Subscription expired' : 'Subscription inactive'
}

function availableActions(agency: PlatformAgency): Action[] {
  if (agency.review_status === 'pending') return ['approve', 'reject']
  if (agency.review_status === 'rejected') return ['approve']
  return [
    ...(agency.status === 'active' ? ['suspend' as const] : agency.entitled ? ['resume' as const] : []),
    'activate_subscription', 'set_trial',
    ...(['active', 'trial', 'legacy'].includes(agency.subscription_status) ? ['cancel_subscription' as const] : []),
  ]
}

export function parsePlatformAmount(value: string, minimum = 0) {
  const match = /^(\d{1,7})(?:\.(\d{1,2}))?$/.exec(value.trim())
  const cents = match ? Number(match[1]) * 100 + Number((match[2] || '').padEnd(2, '0')) : NaN
  if (!Number.isSafeInteger(cents) || cents < minimum || cents > 100_000_000) {
    throw new Error(minimum ? 'Enter a payment from $0.01 to $1,000,000.00.' : 'Enter an amount from $0.00 to $1,000,000.00.')
  }
  return cents
}

const dollars = (cents: number) => (cents / 100).toFixed(2)
const todayUtc = () => new Date().toISOString().slice(0, 10)

function localInputDate(daysFromNow: number) {
  const date = new Date()
  date.setDate(date.getDate() + daysFromNow)
  return new Date(date.getTime() - date.getTimezoneOffset() * 60_000).toISOString().slice(0, 16)
}

function platformMessage(error: unknown) {
  if (error instanceof ApiError) {
    if (error.status === 503 && error.detail && typeof error.detail === 'object' && 'code' in error.detail &&
        error.detail.code === 'platform_agency_search_setup_incomplete') {
      return 'Agency filters need a database setup update. The unfiltered Agencies view is available.'
    }
    if (error.status === 409) return 'This record changed or is no longer eligible. Refresh it before trying again.'
    if (error.status === 403) return 'Your account does not have permission for this action.'
    if (error.status === 404) return 'This record is no longer available.'
    if (error.status === 422) return 'Check the information you entered and try again.'
    return 'We couldn’t complete the request. Refresh before retrying.'
  }
  return error instanceof Error ? error.message : 'We couldn’t complete the request. Please try again.'
}

function PlatformDialog(props: Parameters<typeof ArcticModal>[0]) {
  return <ArcticModal {...props} className={['platform-dialog', props.className].filter(Boolean).join(' ')} />
}

function useAgencyHistory(agencyId: string | undefined, token: string) {
  const [history, setHistory] = useState<History | null>(null)
  const [error, setError] = useState('')
  useEffect(() => {
    if (!agencyId) return
    const controller = new AbortController()
    api<History>(platformPath + '/agencies/' + encodeURIComponent(agencyId) + '/history', { token, signal: controller.signal })
      .then(value => { if (!controller.signal.aborted) setHistory(value) })
      .catch(failure => { if (!controller.signal.aborted) setError(platformMessage(failure)) })
    return () => controller.abort()
  }, [agencyId, token])
  return { history, error }
}

function ApplicantDetails({ applicants }: { applicants: History['applicants'] }) {
  return <section className="platform-history">
    <h3>Applicants</h3>
    {applicants?.length ? applicants.map((applicant, index) => <article key={index}>
      <strong>{applicant.name || 'Name unavailable'}</strong>
      <p>{[applicant.company, applicant.job_title].filter(Boolean).join(' · ') || 'Company details unavailable'}</p>
    </article>) : <p className="muted">No applicant details are available.</p>}
  </section>
}

function ManageDialog({ agency, token, plans, onClose, onSaved }: {
  agency: PlatformAgency; token: string; plans: Plan[]; onClose: () => void; onSaved: () => void
}) {
  const actions = availableActions(agency)
  const [action, setAction] = useState<Action>(actions[0])
  const [reason, setReason] = useState('')
  const [plan, setPlan] = useState(agency.plan_name ?? '')
  const [price, setPrice] = useState(dollars(agency.monthly_cents))
  const [expires, setExpires] = useState(localInputDate(30))
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const subscription = action === 'activate_subscription' || action === 'set_trial'
  const { history, error: historyError } = useAgencyHistory(agency.review_status === 'approved' ? undefined : agency.id, token)

  async function save(event: FormEvent) {
    event.preventDefault()
    if (busy) return
    setError('')
    const trimmed = reason.trim()
    if (trimmed.length < 5) { setError('Enter a reason containing at least five characters.'); return }
    try {
      let extra = {}
      if (subscription) {
        const ends = new Date(expires)
        if (!plan.trim() || !Number.isFinite(ends.getTime()) || ends.getTime() <= Date.now()) {
          throw new Error('Enter a plan name and a future access end date.')
        }
        extra = { plan: plan.trim(), monthly_cents: action === 'set_trial' ? 0 : parsePlatformAmount(price), access_until: ends.toISOString() }
      }
      setBusy(true)
      await api(platformPath + '/agencies/' + encodeURIComponent(agency.id) + '/change', {
        token, method: 'POST', body: { revision: agency.revision, action, reason: trimmed, ...extra },
      })
      onSaved()
    } catch (failure) { setError(platformMessage(failure)) } finally { setBusy(false) }
  }
  return <PlatformDialog title={`Manage ${agency.name}`} onClose={onClose} busy={busy}>
    <div className="fields record-facts"><p><strong>Registered</strong><br />{formatDate(agency.created_at)}</p>
      <p><strong>Agency access</strong><br />{accessLabel(agency)}</p>
      <p><strong>Subscription</strong><br />{agency.plan_name || statusLabel(agency.subscription_status)}</p></div>
    {agency.owner_emails.length > 0 && <p className="muted">{agency.owner_emails.join(', ')}</p>}
    {agency.review_status !== 'approved' && (history ? <ApplicantDetails applicants={history.applicants} />
      : <p className={historyError ? 'feedback error' : 'muted'} role={historyError ? 'alert' : 'status'}>
        {historyError || 'Loading applicant details…'}
      </p>)}
    <p className="muted">Saved changes apply immediately. The reason is recorded in agency activity.</p>
    {agency.status === 'suspended' && agency.review_status === 'approved' && !agency.entitled &&
      <p className="muted">Renew the subscription before reactivating this agency.</p>}
    <form className="fields" onSubmit={event => void save(event)}>
      <label>Action<select value={action} disabled={busy} onChange={event => setAction(event.target.value as Action)}>
        {actions.map(value => <option key={value} value={value}>{actionLabels[value]}</option>)}
      </select></label>
      {subscription && <>
        {action === 'activate_subscription' && plans.some(item => item.enabled) &&
          <label>Plan template<select defaultValue="" disabled={busy} onChange={event => {
            const selected = plans.find(item => item.id === event.target.value)
            if (selected) { setPlan(selected.name); setPrice(dollars(selected.monthly_cents)) }
          }}><option value="">Custom plan</option>
            {plans.filter(item => item.enabled).map(item => <option key={item.id} value={item.id}>{item.name} · {usd(item.monthly_cents)}/mo</option>)}
          </select></label>}
        <label>Plan name<input required maxLength={80} value={plan} disabled={busy} onChange={event => setPlan(event.target.value)} /></label>
        <label>Monthly amount (USD)<input required inputMode="decimal" value={action === 'set_trial' ? '0.00' : price}
          readOnly={action === 'set_trial'} disabled={busy} onChange={event => setPrice(event.target.value)} /></label>
        <label>Access ends (local time)<input type="datetime-local" required value={expires} disabled={busy} onChange={event => setExpires(event.target.value)} /></label>
      </>}
      <label>Reason<textarea required minLength={5} maxLength={500} rows={3} value={reason} disabled={busy} onChange={event => setReason(event.target.value)} /></label>
      {error && <p className="error" role="alert">{error}</p>}
      <button className="button primary" disabled={busy}>{busy ? 'Saving…' : 'Confirm change'}</button>
    </form>
  </PlatformDialog>
}

function ReceiptDialog({ agency, token, onClose, onSaved }: {
  agency: PlatformAgency; token: string; onClose: () => void; onSaved: (message: string) => void
}) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (busy) return
    const form = new FormData(event.currentTarget)
    setError('')
    try {
      const reference = String(form.get('reference') || '').trim()
      const received_date = String(form.get('received_date') || '')
      if (!reference || !received_date || received_date > todayUtc()) throw new Error('Enter a reference and a valid received date.')
      const amount_cents = parsePlatformAmount(String(form.get('amount') || ''), 1)
      setBusy(true)
      const result = await api<{ duplicate: boolean }>(platformPath + '/agencies/' + encodeURIComponent(agency.id) + '/receipts', {
        token, method: 'POST', body: { reference, received_date, amount_cents },
      })
      onSaved(result.duplicate ? 'This payment was already recorded.' : 'Payment recorded.')
    } catch (failure) { setError(platformMessage(failure)) } finally { setBusy(false) }
  }
  return <PlatformDialog title={`Record payment for ${agency.name}`} onClose={onClose} busy={busy}>
    <p className="muted">Record a subscription payment already received.</p>
    <form className="fields" onSubmit={event => void save(event)}>
      <label>Payment reference<input name="reference" required maxLength={120} disabled={busy} /></label>
      <label>Amount received (USD)<input name="amount" inputMode="decimal" required disabled={busy} /></label>
      <label>Date received (UTC)<input name="received_date" type="date" defaultValue={todayUtc()} max={todayUtc()} required disabled={busy} /></label>
      {error && <p className="error" role="alert">{error}</p>}
      <button className="button primary" disabled={busy}>{busy ? 'Saving…' : 'Record payment'}</button>
    </form>
  </PlatformDialog>
}

function HistoryDialog({ agency, token, onClose }: { agency: PlatformAgency; token: string; onClose: () => void }) {
  const { history, error } = useAgencyHistory(agency.id, token)
  return <PlatformDialog className="detail-drawer" title={`Activity · ${agency.name}`} onClose={onClose}>
    {error ? <p className="error" role="alert">{error}</p> : !history ? <p className="muted" role="status">Loading activity…</p> : <>
      <ApplicantDetails applicants={history.applicants} />
      <section className="platform-history">
        <h3>Administrative changes</h3>
        {history.events.length ? history.events.map((event, index) => <article key={`${event.created_at}-${index}`}>
          <strong>{actionLabels[event.action] || 'Agency updated'}</strong>
          <p>{event.reason}</p>
          <small>{formatDate(event.created_at)} · Subscription {statusLabel(event.before_state?.subscription_status)} → {statusLabel(event.after_state?.subscription_status)} · Access {statusLabel(event.before_state?.agency_status)} → {statusLabel(event.after_state?.agency_status)}</small>
        </article>) : <p className="muted">No administrative changes recorded.</p>}
      </section>
      <section className="platform-history">
        <h3>Recorded payments</h3>
        {history.receipts.length ? history.receipts.map(receipt => <article key={receipt.id}>
          <strong>{usd(receipt.amount_cents)}</strong><p>{formatDate(receipt.received_date)} · {receipt.reference}</p>
        </article>) : <p className="muted">No payments recorded.</p>}
      </section>
    </>}
  </PlatformDialog>
}

function PlanDialog({ plans, loading, token, reload, onClose }: {
  plans: Plan[]; loading: boolean; token: string; reload: () => Promise<void>; onClose: () => void
}) {
  const [selected, setSelected] = useState<Plan | null>(null)
  const [name, setName] = useState('')
  const [price, setPrice] = useState('')
  const [enabled, setEnabled] = useState(true)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [message, setMessage] = useState('')
  function select(plan: Plan | null) {
    setSelected(plan)
    setName(plan?.name || '')
    setPrice(plan ? dollars(plan.monthly_cents) : '')
    setEnabled(plan?.enabled ?? true)
    setError('')
    setMessage('')
  }
  async function save(event: FormEvent) {
    event.preventDefault()
    if (busy) return
    setError('')
    setMessage('')
    try {
      if (!name.trim()) throw new Error('Enter a plan name.')
      const monthly_cents = parsePlatformAmount(price)
      setBusy(true)
      await api(platformPath + '/plans', {
        token, method: 'POST',
        body: { id: selected?.id ?? null, revision: selected?.revision ?? null, name: name.trim(), monthly_cents, enabled },
      })
      try {
        await reload()
        select(null)
        setMessage('Plan saved.')
      } catch { setError('The plan was saved. Refresh the plan list before making another change.') }
    } catch (failure) { setError(platformMessage(failure)) } finally { setBusy(false) }
  }
  return <PlatformDialog title="Subscription plans" onClose={onClose} busy={busy}>
    <fieldset disabled={busy}>
      <legend>Plan catalog</legend>
      {loading ? <p className="muted" role="status">Loading plans…</p> :
        plans.length ? <ul className="platform-plan-list">{plans.map(plan => <li key={plan.id}>
          <div><strong>{plan.name}</strong><p>{usd(plan.monthly_cents)}/mo · {plan.enabled ? 'Available' : 'Disabled'}</p></div>
          <button className="button" type="button" onClick={() => select(plan)}>Edit</button>
        </li>)}</ul> : <p className="muted">No plans created yet.</p>}
      <button type="button" className="button" onClick={() => select(null)}>New plan</button>
      <button type="button" className="button" onClick={() => void reload().catch(failure => setError(platformMessage(failure)))}>Refresh plans</button>
    </fieldset>
    <form className="fields" onSubmit={event => void save(event)}>
      <h3>{selected ? 'Edit plan' : 'New plan'}</h3>
      <label>Plan name<input required maxLength={80} value={name} disabled={busy} onChange={event => setName(event.target.value)} /></label>
      <label>Monthly amount (USD)<input inputMode="decimal" required value={price} disabled={busy} onChange={event => setPrice(event.target.value)} /></label>
      <label><input type="checkbox" checked={enabled} disabled={busy} onChange={event => setEnabled(event.target.checked)} /> Available for new subscriptions</label>
      {error && <p className="error" role="alert">{error}</p>}
      {message && <p className="muted" role="status">{message}</p>}
      <button className="button primary" disabled={busy}>{busy ? 'Saving…' : 'Save plan'}</button>
    </form>
  </PlatformDialog>
}

function PlatformWorkspace({ token, workspaceUnavailable, view }: {
  token: string; workspaceUnavailable?: string; view: PlatformView
}) {
  const [filters, setFilters] = useState<Filters>(view === 'applications' ? { query: null, review_status: 'pending' } : emptyFilters)
  const [mobile, setMobile] = useState(false)
  const [showWorkspaceAccess, setShowWorkspaceAccess] = useState(false)
  const [page, setPage] = useState<Page | null>(null)
  const [busy, setBusy] = useState(true)
  const [plansBusy, setPlansBusy] = useState(false)
  const [plans, setPlans] = useState<Plan[]>([])
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const [modal, setModal] = useState<Modal | null>(null)
  const listRequest = useRef<AbortController | null>(null)
  const plansRequest = useRef<AbortController | null>(null)

  const load = useCallback(async (applied: Filters, after: string | null = null) => {
    listRequest.current?.abort()
    const controller = new AbortController()
    listRequest.current = controller
    setBusy(true)
    setError('')
    try {
      const result = await api<Page>(platformPath + '/agency-search', {
        token, method: 'POST', body: { ...applied, after }, signal: controller.signal,
      })
      if (!result.summary || !Array.isArray(result.rows) || (result.next_cursor !== null && typeof result.next_cursor !== 'string')) {
        throw new Error('We couldn’t load the agency list.')
      }
      if (!controller.signal.aborted) setPage(previous => ({
        ...result, rows: after ? [...(previous?.rows || []), ...result.rows] : result.rows,
      }))
    } catch (failure) {
      if (!controller.signal.aborted) setError(platformMessage(failure))
    } finally { if (!controller.signal.aborted) setBusy(false) }
  }, [token])

  const loadPlans = useCallback(async () => {
    plansRequest.current?.abort()
    const controller = new AbortController()
    plansRequest.current = controller
    setPlansBusy(true)
    try {
      const result = await api<{ plans: Plan[] }>(platformPath + '/plans', { token, signal: controller.signal })
      if (!Array.isArray(result.plans)) throw new Error('We couldn’t load the plan catalog.')
      if (!controller.signal.aborted) setPlans(result.plans)
    } finally { if (!controller.signal.aborted) setPlansBusy(false) }
  }, [token])

  useEffect(() => { void load(filters); return () => listRequest.current?.abort() }, [filters, load])
  useEffect(() => {
    void loadPlans().catch(() => undefined)
    return () => plansRequest.current?.abort()
  }, [loadPlans])

  function apply(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const form = new FormData(event.currentTarget)
    setPage(null)
    setNotice('')
    setFilters({ query: String(form.get('query') || '').trim() || null, review_status: (form.get('review') || null) as Review | null })
  }
  function saved(message: string) {
    setModal(null)
    setNotice(message)
    void load(filters)
  }
  const summary = page?.summary
  const metrics = summary ? [
    { label: 'Registered agencies', value: summary.agencies, icon: Building2 },
    { label: 'Pending review', value: summary.pending, icon: ClipboardCheck },
    { label: 'Active access', value: summary.active, icon: ShieldCheck },
    { label: 'Blocked access', value: summary.blocked, icon: ShieldOff },
  ] : []
  const current = views.find(item => item.id === view)!
  const descriptions: Record<PlatformView, string> = {
    overview: 'Manage agency access, applications, and platform subscriptions.',
    agencies: 'Find registered agencies and manage their account access.',
    applications: 'Review agency applications and make an approval decision.',
    subscriptions: 'Manage plans, agency access periods, and recorded payments.',
  }
  const registerTitle = view === 'applications' ? 'Application queue' : view === 'subscriptions' ? 'Agency subscriptions' : 'Registered agencies'

  return <div className={`shell platform-workspace ${mobile ? 'mobile-open' : ''}`}>
    <a href="#platform-main" className="skip-link">Skip to content</a>
    <aside id="platform-nav" className="sidebar">
      <Link className="brand" to="/platform"><img src="/static/assets/original-truck-mark.png" alt="" />
        <span>Dispatchly<small>Platform Administration</small></span></Link>
      <nav aria-label="Platform navigation"><section><h2>Platform</h2>
        {views.slice(0, 3).map(({ id, label, icon: Icon }) => <Link key={id}
          className={view === id ? 'active' : undefined} aria-current={view === id ? 'page' : undefined}
          to={id === 'overview' ? '/platform' : '/platform?view=' + id} onClick={() => setMobile(false)}><Icon size={17} aria-hidden="true" />{label}</Link>)}
      </section><section><h2>Finance</h2>
        <Link className={view === 'subscriptions' ? 'active' : undefined} aria-current={view === 'subscriptions' ? 'page' : undefined}
          to="/platform?view=subscriptions" onClick={() => setMobile(false)}><CreditCard size={17} aria-hidden="true" />Subscriptions</Link>
      </section></nav>
      <SidebarAccount />
    </aside>
    <div className="workspace">
      <header className="topbar">
        <button className="button icon mobile-toggle" type="button" aria-label="Platform menu" aria-controls="platform-nav"
          aria-expanded={mobile} onClick={() => setMobile(!mobile)}><Menu size={20} aria-hidden="true" /></button>
        <div className="breadcrumbs"><span>Platform</span><ChevronRight size={14} aria-hidden="true" /><span className="crumb">{current.label}</span></div>
        <div className="toolbar">{workspaceUnavailable
          ? <button className="button" type="button" aria-expanded={showWorkspaceAccess}
            aria-controls="workspace-access-message" onClick={() => setShowWorkspaceAccess(current => !current)}>Agency workspace</button>
          : <Link className="button" to="/dashboard">Agency workspace</Link>}</div>
      </header>
      <main id="platform-main" className="content">
        {workspaceUnavailable && <p className="feedback" id="workspace-access-message" hidden={!showWorkspaceAccess}>
          {workspaceUnavailable}
        </p>}
        <PageHeader title={view === 'overview' ? 'Platform Administration' : current.label} description={descriptions[view]}
          actions={(view === 'overview' || view === 'subscriptions') && <button type="button" className="button primary" onClick={() => {
          setModal({ kind: 'plans' })
          if (!plansBusy) void loadPlans().catch(() => undefined)
        }}>Subscription plans</button>} />
      {view === 'overview' && (metrics.length ? <section className="platform-metrics metric-grid" aria-label="Platform overview">
        {metrics.map(item => <article className="card" key={item.label}><Metric {...item} /></article>)}
      </section> : busy && <div className="skeleton-stack platform-metrics" role="status" aria-label="Loading platform overview"><span /></div>)}
      {summary && (view === 'overview' || view === 'subscriptions') && <section className="card platform-financial" aria-labelledby="platform-financial-title">
        <div><h2 id="platform-financial-title">Subscription finances</h2><p className="muted">Platform subscription activity</p></div>
        <Metric label="Recorded payments this month (UTC)" value={usd(summary.recorded_receipts_month_cents)} icon={Receipt} />
        <Metric label="Estimated monthly recurring revenue" value={usd(summary.estimated_mrr_cents)} icon={Wallet} />
      </section>}
      <section className="card platform-register" aria-labelledby="platform-register-heading" aria-busy={busy}>
        <header className="platform-panel-heading">
          <h2 id="platform-register-heading">{registerTitle}</h2>
          <button className="button" disabled={busy} onClick={() => void load(filters)}>Refresh</button>
        </header>
        <form className="platform-search" onSubmit={apply}>
          <label>Search agencies<input name="query" type="search" maxLength={254} placeholder="Agency name or owner email" /></label>
          <label>Review status<select name="review" defaultValue={filters.review_status || ''}><option value="">All statuses</option>
            <option value="pending">Pending</option><option value="approved">Approved</option><option value="rejected">Rejected</option>
          </select></label>
          <button className="button" disabled={busy}>Apply filters</button>
        </form>
        {error && <p className="feedback error" role="alert">{error}</p>}
        {notice && <SuccessToast onDismiss={() => setNotice('')}>{notice}</SuccessToast>}
        {busy && <p className="muted" role="status">Loading agencies…</p>}
        {page?.rows.length ? <div className="table-wrap" tabIndex={0} role="region" aria-label={registerTitle + ' table'}><table>
          <thead><tr><th scope="col">Agency</th><th scope="col">Review</th><th scope="col">Access</th><th scope="col">Subscription</th><th scope="col">Members</th><th scope="col">Actions</th></tr></thead>
          <tbody>{page.rows.map(agency => <tr key={agency.id}>
            <th scope="row">{agency.name}<small className="muted">{agency.owner_emails.join(', ')}</small>
              <small className="muted">Registered {formatDate(agency.created_at)}</small></th>
            <td><StatusBadge status={agency.review_status}>{statusLabel(agency.review_status)}</StatusBadge></td>
            <td><StatusBadge status={agency.review_status !== 'approved' ? agency.review_status : agency.status === 'suspended'
              ? 'suspended' : agency.entitled ? 'active' : 'blocked'}>{accessLabel(agency)}</StatusBadge></td>
            <td><StatusBadge status={subscriptionState(agency)}>
              {subscriptionState(agency) === 'expired' ? 'Expired' : statusLabel(agency.subscription_status)}</StatusBadge>
              <small>{agency.plan_name ?? 'No plan'}</small>
              <small className="muted">{usd(agency.monthly_cents)}/mo{agency.access_until ? ` · Ends ${formatDate(agency.access_until)}` : ''}</small>
            </td>
            <td>{agency.member_count}</td>
            <td><div className="platform-actions">
              <button className="button" onClick={() => setModal({ kind: 'manage', agency })}>{agency.review_status === 'pending' ? 'Review application' : 'Manage'}</button>
              <button className="button" onClick={() => setModal({ kind: 'history', agency })}>Activity</button>
              <button className="button" onClick={() => setModal({ kind: 'receipt', agency })}>Record payment</button>
            </div></td>
          </tr>)}</tbody>
        </table></div> : !busy && !error && <EmptyState>No agencies match these filters.</EmptyState>}
        {page?.next_cursor && <button className="button" disabled={busy} onClick={() => void load(filters, page.next_cursor)}>Load more agencies</button>}
      </section>
      </main>
    </div>
    {modal?.kind === 'manage' && <ManageDialog agency={modal.agency} plans={plans} token={token} onClose={() => setModal(null)} onSaved={() => saved('Agency updated.')} />}
    {modal?.kind === 'history' && <HistoryDialog agency={modal.agency} token={token} onClose={() => setModal(null)} />}
    {modal?.kind === 'receipt' && <ReceiptDialog agency={modal.agency} token={token} onClose={() => setModal(null)} onSaved={saved} />}
    {modal?.kind === 'plans' && <PlanDialog plans={plans} loading={plansBusy} token={token} reload={loadPlans} onClose={() => setModal(null)} />}
  </div>
}

export default function Platform() {
  const { session } = useAuth()
  const [params] = useSearchParams()
  if (!session?.platform) return null
  const view = views.find(item => item.id === params.get('view'))?.id ?? 'overview'
  const workspaceUnavailable = session.agencies.length ? undefined : session.memberships.length
    ? 'This account has no active agency workspace. Check the agency approval, subscription and membership status.'
    : 'This account has no agency membership. Sign in with an agency account or ask the agency owner for an invitation.'
  return <PlatformWorkspace key={session.userId + view} token={session.token} workspaceUnavailable={workspaceUnavailable}
    view={view} />
}
