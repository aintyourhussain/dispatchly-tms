import { Component, lazy, Suspense, useEffect, useState, type ReactNode } from 'react'
import { Link, NavLink, Navigate, Route, Routes, useLocation, useNavigate } from 'react-router-dom'
import { Bell, Building2, ChartNoAxesCombined, ChevronDown, CircleHelp, ClipboardList, FileCheck2, LayoutDashboard,
  Columns3, MapPin, Menu, PanelLeftClose, PanelLeftOpen, Search, Settings, ShieldCheck, Truck, UserRound, Users, Receipt, BriefcaseBusiness } from 'lucide-react'
import { api, ApiError, type Agency, type Role, type Scope, type Session } from './api'
import { AuthScreen, useAuth } from './Auth'
import { BrandMark, PageHeader } from './ArcticUI'
import { SidebarAccount } from './SidebarAccount'

const Dashboard = lazy(() => import('./Dashboard'))
const Operations = lazy(() => import('./Operations'))
const Directory = lazy(() => import('./ops-directories').then(module => ({ default: module.Directory })))
const Platform = lazy(() => import('./Platform'))
const Tracking = lazy(() => import('./Tracking'))
const Finance = lazy(() => import('./Finance'))

export const operationsRoles: readonly Role[] = ['owner', 'manager', 'dispatcher', 'accountant']
export const financeRoles: readonly Role[] = ['owner', 'manager', 'accountant']
const groups = [
  { name: 'Workspace', items: [{ path: 'dashboard', name: 'Command center', Icon: LayoutDashboard }] },
  { name: 'Operations', roles: operationsRoles, items: [
    { path: 'dispatch', name: 'Dispatch board', Icon: Columns3 },
    { path: 'loads', name: 'Shipments', Icon: ClipboardList }, { path: 'carriers', name: 'Fleet & carriers', Icon: Building2 },
    { path: 'tracking', name: 'Live map', Icon: MapPin }, { path: 'pod', name: 'Documents', Icon: FileCheck2 },
  ] },
  { name: 'Finance', roles: financeRoles, items: [
    { path: 'billing', name: 'Settlements', Icon: Receipt }, { path: 'reports', name: 'Reports', Icon: ChartNoAxesCombined },
  ] },
  { name: 'Administration', items: [{ path: 'settings', name: 'Settings', Icon: Settings }] },
  { name: 'Directories', roles: operationsRoles, items: [
    { path: 'brokers', name: 'Brokers', Icon: BriefcaseBusiness }, { path: 'trucks', name: 'Fleet Management', Icon: Truck },
    { path: 'drivers', name: 'Drivers', Icon: UserRound },
  ] },
  { name: 'Account', items: [{ path: 'team', name: 'Team Management', Icon: Users, teamAdmin: true },
    { path: 'help', name: 'Help & Support', Icon: CircleHelp }] },
]

export class PageBoundary extends Component<{ children: ReactNode }, { failed: boolean }> {
  state = { failed: false }
  static getDerivedStateFromError() { return { failed: true } }
  render() {
    return this.state.failed ? <section className="card" role="alert"><h2>This page couldn’t be displayed</h2>
      <button className="button" onClick={() => this.setState({ failed: false })}>Try again</button></section> : this.props.children
  }
}

export function Skeleton() {
  return <div className="skeleton-stack" role="status" aria-label="Loading workspace"><span /><span /><span /></div>
}

function Help({ role }: { role: Role }) {
  return <div className="stack">
    <section className="card"><h2>Workspace access</h2><p>Contact your agency owner for permissions or carrier assignments.</p>
      <Link to="/settings">Open account settings</Link></section>
    {operationsRoles.includes(role) && <section className="card"><h2>Proof of delivery</h2>
      <p>Find delivered loads that need a document or review.</p><Link to="/pod">Open POD Management</Link></section>}
    {financeRoles.includes(role) && <section className="card"><h2>Weekly billing</h2>
      <p>Preview eligible loads before creating an invoice for your carrier.</p><Link to="/billing">Open Billing &amp; Invoices</Link></section>}
  </div>
}

function Workspace({ session }: { session: Session }) {
  const { refresh } = useAuth()
  const location = useLocation()
  const navigate = useNavigate()
  const [selected, select] = useState('')
  const [collapsed, setCollapsed] = useState(false)
  const [mobile, setMobile] = useState(false)
  const [search, setSearch] = useState('')
  const [revision, retry] = useState(0)
  const agency = session.agencies.find(item => item.id === selected) || session.agencies[0]
  const agencyId = agency?.id
  const key = JSON.stringify([agencyId, agency?.role, session.token, revision])
  const [access, setAccess] = useState<{ key: string; agency?: Agency; error?: string }>()
  const verified = access?.key === key ? access : !selected && revision === 0 ? { agency, error: undefined } : undefined

  useEffect(() => {
    if (!agencyId) return
    const controller = new AbortController()
    let checking = false
    const check = () => {
      if (checking) return
      checking = true
      api<{ agency: Agency }>('/api/auth/agency-check', {
        token: session.token, agency: agencyId, signal: controller.signal, timeoutMs: 15_000,
      })
        .then(result => {
          if (result.agency?.id !== agencyId || !['owner','manager','dispatcher','accountant','viewer'].includes(result.agency.role)) {
            throw new Error('Your selected agency could not be confirmed.')
          }
          if (!controller.signal.aborted) setAccess(previous =>
            previous?.key === key && previous.agency?.role === result.agency.role &&
            previous.agency.name === result.agency.name ? previous : { key, agency: result.agency })
        })
        .catch((error: Error) => {
          if (controller.signal.aborted) return
          setAccess({ key, error: error instanceof ApiError && error.status === 403
            ? 'Workspace access is unavailable. Check your agency approval and subscription status.' : error.message })
          if (error instanceof ApiError && error.status === 403) void refresh().catch(() => undefined)
        })
        .finally(() => { checking = false })
    }
    if (selected || revision) check()
    const interval = window.setInterval(check, 45_000)
    window.addEventListener('focus', check)
    return () => { controller.abort(); window.clearInterval(interval); window.removeEventListener('focus', check) }
  }, [agencyId, key, refresh, revision, selected, session.token])

  const role = verified?.agency?.role
  const visible = groups.filter(group => !group.roles || (role && group.roles.includes(role))).map(group => ({
    ...group, items: group.items.filter(item => !('teamAdmin' in item) || role === 'owner' || role === 'manager'),
  }))
  const page = location.pathname.split('/').filter(Boolean)[0] || 'dashboard'
  const selectedPage = visible.flatMap(group => group.items).find(item => item.path === page)
  useEffect(() => { document.title = `${selectedPage?.name || 'Workspace'} | Dispatchly TMS` }, [selectedPage?.name])
  const scope: Scope | undefined = agency && role ? { token: session.token, agency: agency.id, userId: session.userId, role } : undefined
  const hasOwnHeading = ['dashboard','dispatch','tracking','loads','carriers','brokers','trucks','drivers','pod'].includes(page)
  const canOperate = role && operationsRoles.includes(role)

  if (!agency) return <Navigate to={session.platform ? '/platform' : '/'} replace />
  const agencyOptions = session.agencies.map(item => <option key={item.id} value={item.id}>{item.name}</option>)
  function switchAgency(id: string) {
    select(id)
    setMobile(false)
    navigate('/dashboard')
  }
  return <div className={`shell ${collapsed ? 'collapsed' : ''} ${mobile ? 'mobile-open' : ''}`}>
    <a href="#main" className="skip-link">Skip to content</a>
    <aside id="workspace-nav" className="sidebar">
      <div className="sidebar-brand"><Link to="/dashboard" className="brand" onClick={() => setMobile(false)}>
        <BrandMark /><span className="brand-name">dispatchly</span>
      </Link>
      <button className="button icon sidebar-toggle" aria-label={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
        onClick={() => setCollapsed(!collapsed)}>{collapsed ? <PanelLeftOpen size={17} /> : <PanelLeftClose size={17} />}</button></div>
      <nav aria-label="Workspace"><h2>Operations</h2>{visible.map(group => <section key={group.name}>
        {group.items.map(({ path, name, Icon }) => <NavLink key={path} to={`/${path}`} aria-label={name} title={name} onClick={() => setMobile(false)}>
          <Icon size={17} aria-hidden="true" /><span>{name}</span>
        </NavLink>)}</section>)}</nav>
      <SidebarAccount />
    </aside>
    <div className="workspace">
      <header className="topbar">
        <button className="button icon mobile-toggle" aria-controls="workspace-nav" aria-expanded={mobile}
          aria-label="Workspace menu" onClick={() => setMobile(!mobile)}><Menu size={20} /></button>
        {canOperate && <form className="workspace-search" role="search" onSubmit={event => {
          event.preventDefault()
          const query = search.trim()
          if (query) { navigate('/loads?' + new URLSearchParams({search: query})); setSearch(''); setMobile(false) }
        }}>
          <label className="sr-only" htmlFor="workspace-search">Search shipments</label>
          <Search size={15} aria-hidden="true" />
          <input id="workspace-search" type="search" placeholder="Search shipments" maxLength={120} value={search}
            onChange={event => setSearch(event.target.value)} />
        </form>}
        <div className="toolbar">
          {canOperate && <Link to="/pod?status=needs_attention" className="button icon" aria-label="Document alerts" title="Document alerts"><Bell size={16} /></Link>}
          <select className="top-agency-select" aria-label="Select agency" value={agency.id}
            onChange={event => switchAgency(event.target.value)}>{agencyOptions}</select>
          <details className="account"><summary className="button" aria-label="My Account"><UserRound size={16} /><span>My Account</span><ChevronDown size={14} /></summary>
            <div className="account-menu card"><small>{session.email}</small>
              <Link to="/settings" onClick={event => { event.currentTarget.closest('details')!.open = false }}>Settings</Link>
              {session.platform && <Link to="/platform"><ShieldCheck size={15} />Platform Administration</Link>}
            </div></details>
        </div>
      </header>
      <main id="main" className="content">
        {(!hasOwnHeading || !scope) && <PageHeader title={selectedPage?.name || 'Workspace'} description={agency.name} />}
        {!verified ? <Skeleton /> : !scope ? <section role="alert" className="card error"><p>{verified.error || 'Agency access unavailable.'}</p>
          <button className="button" onClick={() => retry(revision + 1)}>Check access again</button></section>
          : !selectedPage ? <Navigate to="/dashboard" replace />
          : <PageBoundary key={`${agencyId}:${scope.role}:${page}`}><Suspense fallback={<Skeleton />}>
            {page === 'dashboard' ? <Dashboard scope={scope} agencyName={agency.name} />
              : page === 'tracking' ? <Tracking scope={scope} />
              : page === 'help' ? <Help role={scope.role} />
              : ['billing','reports','settings','team'].includes(page) ? <Finance page={page as 'billing'|'reports'|'settings'|'team'} scope={scope} session={session} refresh={refresh} />
              : page === 'carriers' || page === 'brokers' || page === 'trucks' || page === 'drivers'
                ? <Directory key={location.search} page={page} scope={scope} />
                : <Operations page={page as 'dispatch'|'loads'|'pod'} scope={scope} />}
          </Suspense></PageBoundary>}
      </main>
    </div>
  </div>
}

export function App() {
  const { session, loading } = useAuth()
  if (loading) return <main className="content"><Skeleton /></main>
  if (!session || (!session.agencies.length && !session.platform)) return <AuthScreen />
  const home = session.platform ? '/platform' : '/dashboard'
  return <Routes>
    <Route path="/" element={<Navigate to={home} replace />} />
    <Route path="/platform" element={session.platform ? <PageBoundary key={session.userId}><Suspense fallback={<Skeleton />}><Platform /></Suspense></PageBoundary> : <Navigate to="/dashboard" replace />} />
    <Route path="/*" element={session.agencies.length ? <Workspace key={session.userId} session={session} /> : <Navigate to="/platform" replace />} />
  </Routes>
}
