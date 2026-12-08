import { Component, useEffect, useState, type ReactNode } from 'react'
import { Link, NavLink, Navigate, Route, Routes, useLocation, useNavigate } from 'react-router-dom'
import { Building2, ChartNoAxesCombined, ChevronDown, ChevronRight, CircleHelp, ClipboardList, FileCheck2, LayoutDashboard,
  LogOut, Menu, PanelLeftClose, PanelLeftOpen, Settings, ShieldCheck, Truck, UserRound, Users, Receipt, BriefcaseBusiness } from 'lucide-react'
import { api, type Agency, type Role, type Scope, type Session } from './api'
import { AuthScreen, useAuth } from './Auth'
import Dashboard from './Dashboard'
import Operations from './Operations'
import Finance from './Finance'
import Platform from './Platform'
import { PageHeader } from './ArcticUI'

export const operationsRoles: readonly Role[] = ['owner', 'manager', 'dispatcher', 'accountant']
export const financeRoles: readonly Role[] = ['owner', 'manager', 'accountant']
const groups = [
  { name: 'Workspace', items: [{ path: 'dashboard', name: 'Dashboard', Icon: LayoutDashboard }] },
  { name: 'Operations', roles: operationsRoles, items: [
    { path: 'loads', name: 'Loads', Icon: ClipboardList }, { path: 'carriers', name: 'Carriers', Icon: Building2 },
    { path: 'brokers', name: 'Brokers', Icon: BriefcaseBusiness }, { path: 'trucks', name: 'Fleet Management', Icon: Truck },
    { path: 'drivers', name: 'Drivers', Icon: UserRound }, { path: 'pod', name: 'POD Management', Icon: FileCheck2 },
  ] },
  { name: 'Finance', roles: financeRoles, items: [
    { path: 'billing', name: 'Billing & Invoices', Icon: Receipt }, { path: 'reports', name: 'Reports & Analytics', Icon: ChartNoAxesCombined },
  ] },
  { name: 'Administration', items: [
    { path: 'team', name: 'Team Management', Icon: Users, teamAdmin: true }, { path: 'settings', name: 'Settings', Icon: Settings },
  ] },
  { name: 'Support', items: [{ path: 'help', name: 'Help & Support', Icon: CircleHelp }] },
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
  const { signOut, refresh } = useAuth()
  const location = useLocation()
  const navigate = useNavigate()
  const [selected, select] = useState('')
  const [collapsed, setCollapsed] = useState(false)
  const [mobile, setMobile] = useState(false)
  const [revision, retry] = useState(0)
  const agency = session.agencies.find(item => item.id === selected) || session.agencies[0]
  const key = JSON.stringify([session.userId, agency?.id, session.token, revision])
  const [access, setAccess] = useState<{ key: string; agency?: Agency; error?: string }>()
  const verified = access?.key === key ? access : undefined

  useEffect(() => {
    if (!agency) return
    const controller = new AbortController()
    let latest = 0
    const check = () => {
      const attempt = ++latest
      api<{ agency: Agency }>('/api/auth/agency-check', { token: session.token, agency: agency.id, signal: controller.signal })
        .then(result => {
          if (result.agency.id !== agency.id) throw new Error('Your selected agency could not be confirmed.')
          if (!controller.signal.aborted && attempt === latest) setAccess({ key, agency: result.agency })
        })
        .catch((error: Error) => {
          if (!controller.signal.aborted && attempt === latest) setAccess({ key, error: error.message })
        })
    }
    check()
    const interval = window.setInterval(check, 45_000)
    window.addEventListener('focus', check)
    return () => { controller.abort(); window.clearInterval(interval); window.removeEventListener('focus', check) }
  }, [agency, key, session.token])

  const role = verified?.agency?.role
  const visible = groups.filter(group => !group.roles || (role && group.roles.includes(role))).map(group => ({
    ...group, items: group.items.filter(item => !('teamAdmin' in item) || role === 'owner' || role === 'manager'),
  }))
  const page = location.pathname.split('/').filter(Boolean)[0] || 'dashboard'
  const selectedPage = visible.flatMap(group => group.items).find(item => item.path === page)
  useEffect(() => { document.title = `${selectedPage?.name || 'Workspace'} | Dispatchly TMS` }, [selectedPage?.name])
  const scope: Scope | undefined = agency && role ? { token: session.token, agency: agency.id, userId: session.userId, role } : undefined
  const hasOwnHeading = ['dashboard','loads','carriers','brokers','trucks','drivers','pod'].includes(page)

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
        <img src="/static/assets/original-truck-mark.png" alt="" /><span>Dispatchly TMS</span>
      </Link>
      <button className="button icon sidebar-toggle" aria-label={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
        onClick={() => setCollapsed(!collapsed)}>{collapsed ? <PanelLeftOpen size={17} /> : <PanelLeftClose size={17} />}</button></div>
      <div className="sidebar-context"><small>Agency workspace</small>
        <label className="sr-only" htmlFor="agency-select">Select agency</label>
        <select id="agency-select" value={agency.id} onChange={event => switchAgency(event.target.value)}>{agencyOptions}</select>
      </div>
      <nav aria-label="Workspace">{visible.map(group => <section key={group.name}><h2>{group.name}</h2>
        {group.items.map(({ path, name, Icon }) => <NavLink key={path} to={`/${path}`} aria-label={name} title={name} onClick={() => setMobile(false)}>
          <Icon size={17} aria-hidden="true" /><span>{name}</span>
        </NavLink>)}</section>)}</nav>
      <div className="sidebar-footer"><small>Signed in as</small><small>{session.email}</small></div>
    </aside>
    <div className="workspace">
      <header className="topbar">
        <button className="button icon mobile-toggle" aria-controls="workspace-nav" aria-expanded={mobile}
          aria-label="Workspace menu" onClick={() => setMobile(!mobile)}><Menu size={20} /></button>
        <div className="breadcrumbs" aria-label="Current page"><span>Workspace</span><ChevronRight size={14} aria-hidden="true" />
          <span className="crumb">{selectedPage?.name || 'Overview'}</span></div>
        <div className="toolbar">
          <select className="top-agency-select" aria-label="Switch agency" value={agency.id}
            onChange={event => switchAgency(event.target.value)}>{agencyOptions}</select>
          <details className="account"><summary className="button"><UserRound size={16} /><span>My Account</span><ChevronDown size={14} /></summary>
            <div className="account-menu card"><small>{session.email}</small>
              <Link to="/settings" onClick={event => { event.currentTarget.closest('details')!.open = false }}>Settings</Link>
              {session.platform && <Link to="/platform"><ShieldCheck size={15} />Platform Administration</Link>}
              <button onClick={() => void signOut()} className="button"><LogOut size={15} />Sign out</button>
            </div></details>
        </div>
      </header>
      <main id="main" className="content">
        {(!hasOwnHeading || !scope) && <PageHeader title={selectedPage?.name || 'Workspace'} description={agency.name} />}
        {!verified ? <Skeleton /> : !scope ? <section role="alert" className="card error"><p>{verified.error || 'Agency access unavailable.'}</p>
          <button className="button" onClick={() => retry(revision + 1)}>Check access again</button></section>
          : !selectedPage ? <Navigate to="/dashboard" replace />
          : <PageBoundary key={`${key}:${scope.role}:${page}`}>
            {page === 'dashboard' ? <Dashboard scope={scope} agencyName={agency.name} />
              : page === 'help' ? <Help role={scope.role} />
              : ['billing','reports','settings','team'].includes(page) ? <Finance page={page as 'billing'|'reports'|'settings'|'team'} scope={scope} session={session} refresh={refresh} />
              : <Operations page={page as 'loads'|'carriers'|'brokers'|'trucks'|'drivers'|'pod'} scope={scope} />}
          </PageBoundary>}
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
    <Route path="/platform" element={session.platform ? <PageBoundary key={session.userId}><Platform /></PageBoundary> : <Navigate to="/dashboard" replace />} />
    <Route path="/*" element={session.agencies.length ? <Workspace key={session.userId} session={session} /> : <Navigate to="/platform" replace />} />
  </Routes>
}
