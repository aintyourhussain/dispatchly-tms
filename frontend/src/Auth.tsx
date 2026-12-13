import {
  createContext, useCallback, useContext, useEffect, useRef, useState,
  type FormEvent, type ReactNode,
} from 'react'
import { api, ApiError, onSessionExpired, type Agency, type Membership, type Session } from './api'
import { ArrowRight, ClipboardList, FileCheck2, Receipt, ShieldCheck } from 'lucide-react'
import { StatusBadge } from './ArcticUI'
import './auth-platform.css'

type PublicConfig = { url: string; publishable_key: string; password_recovery: boolean }
type Identity = { id: string; email?: string; user_metadata?: Record<string, unknown> }
type TokenResponse = { access_token: string; refresh_token?: string; expires_in?: number; user?: Identity }
type Access = { platform_admin: boolean; memberships: Membership[] }
type Credentials = { token: string; refreshToken?: string; expiresAt: number; identity?: Identity }
type AuthState = {
  session: Session | null
  config: PublicConfig | null
  loading: boolean
  configError: string
  feedback: string
  companyName: string
  signIn: (email: string, password: string) => Promise<void>
  signOut: (options?: { confirmRemote: boolean }) => Promise<void>
  refresh: () => Promise<void>
}

const AuthContext = createContext<AuthState | null>(null)
const interrupted = 'We couldn’t open your workspace. Please try again.'
const authUnavailable = 'Sign-in is temporarily unavailable. Please try again later.'
const expired = 'Your session has expired. Please sign in again.'
const workspaceSetupIncomplete = 'Workspace setup incomplete. Contact the platform administrator.'

function workspaceError(error: unknown): string {
  if (error instanceof ApiError) {
    if (error.status === 401) return expired
    if (error.status === 403) return 'We couldn’t verify your workspace access. Confirm your email or contact your administrator.'
    if (error.status === 503 && error.detail === workspaceSetupIncomplete) return workspaceSetupIncomplete
    if (error.status === 503) return 'Workspace access is temporarily unavailable. Please try again shortly.'
    if (error.status === 0) return error.message
  }
  return interrupted
}

class ProviderError extends Error {
  constructor(public status: number, public code?: string) {
    super('Account request could not be completed.')
  }
}

async function accountRequest<T>(
  config: PublicConfig, path: string, body?: object, options: { method?: string; token?: string } = {},
): Promise<T> {
  const response = await fetch(`${config.url}/auth/v1/${path}`, {
    method: options.method ?? 'POST',
    headers: {
      apikey: config.publishable_key,
      'Content-Type': 'application/json',
      ...(options.token ? { Authorization: `Bearer ${options.token}` } : {}),
    },
    ...(body ? { body: JSON.stringify(body) } : {}),
    cache: 'no-store',
    redirect: 'error',
    signal: AbortSignal.timeout(20_000),
  })
  const value = await response.json().catch(() => null)
  if (!response.ok) throw new ProviderError(response.status, value?.error_code ?? value?.code)
  return value as T
}

function publicConfig(value: PublicConfig): PublicConfig {
  // FastAPI validates the public key. Also restrict the browser's credential destination.
  const url = new URL(value.url)
  if (url.protocol !== 'https:' || url.username || url.password || url.search || url.hash ||
      url.pathname !== '/' || !value.publishable_key) throw new Error(authUnavailable)
  return { ...value, url: url.origin }
}

function parseCredentials(value: TokenResponse): Credentials {
  if (typeof value?.access_token !== 'string' || !value.access_token) throw new Error(interrupted)
  const seconds = Number.isFinite(value.expires_in) && Number(value.expires_in) > 0
    ? Number(value.expires_in) : 3600
  return {
    token: value.access_token, refreshToken: value.refresh_token, identity: value.user,
    expiresAt: Date.now() + seconds * 1000,
  }
}

function accountProfile(identity: Identity | undefined) {
  const metadata = identity?.user_metadata
  const name = [metadata?.full_name, metadata?.name].find(value => typeof value === 'string' && value.trim())
  const fullName = typeof name === 'string' ? name.trim() : undefined
  for (const value of [metadata?.avatar_url, metadata?.picture]) {
    if (typeof value !== 'string') continue
    try {
      const url = new URL(value)
      if (url.protocol === 'https:' && !url.username && !url.password) {
        return { fullName, avatarUrl: url.href }
      }
    } catch {
      // Use initials when there is no usable profile image.
    }
  }
  return { fullName }
}

async function getSession(credentials: Credentials): Promise<Session> {
  const { token, identity } = credentials
  // This must succeed before checking agency memberships. Missing platform setup fails closed.
  const context = await api<Access>('/api/cloud/platform/context', { token })
  if (typeof context?.platform_admin !== 'boolean' || !Array.isArray(context.memberships)) {
    throw new Error(interrupted)
  }
  const profile = await api<{ user_id: string; email: string; agencies: Agency[] }>('/api/auth/me', { token })
    .catch(error => {
      if (error instanceof ApiError && error.status === 403) return null
      throw error
    })
  if (profile && (!Array.isArray(profile.agencies) || !profile.user_id ||
    (identity?.id && identity.id !== profile.user_id))) throw new Error(interrupted)
  const userId = profile?.user_id || identity?.id
  if (!userId) throw new Error(interrupted)
  const permitted = new Set(context.memberships.filter(member => member.accessible === true).map(member => member.id))
  return {
    token, userId, email: profile?.email || identity?.email || '',
    ...accountProfile(identity),
    platform: context.platform_admin, memberships: context.memberships,
    agencies: (profile?.agencies || []).filter(agency => permitted.has(agency.id)),
  }
}

export function AuthProvider({ children }: { children: ReactNode }) {
  const [config, setConfig] = useState<PublicConfig | null>(null)
  const [configError, setConfigError] = useState('')
  const [feedback, setFeedback] = useState('')
  const [loading, setLoading] = useState(true)
  const [session, setSession] = useState<Session | null>(null)
  const [companyName, setCompanyName] = useState('')
  const credentials = useRef<Credentials | null>(null)
  const epoch = useRef(0)
  const readSequence = useRef(0)

  useEffect(() => {
    const controller = new AbortController()
    api<PublicConfig>('/api/auth/config', { signal: controller.signal })
      .then(publicConfig)
      .then(value => { if (!controller.signal.aborted) setConfig(value) })
      .catch(() => { if (!controller.signal.aborted) setConfigError(authUnavailable) })
      .finally(() => { if (!controller.signal.aborted) setLoading(false) })
    return () => controller.abort()
  }, [])

  useEffect(() => {
    if (!/(?:^#|&)(?:access_token|refresh_token|error)=/.test(window.location.hash)) return
    window.history.replaceState(window.history.state, '', window.location.pathname + window.location.search)
    setFeedback('If your email confirmation succeeded, sign in to continue.')
  }, [])

  const clear = useCallback((message = '') => {
    epoch.current++
    const token = credentials.current?.token
    credentials.current = null
    setSession(null)
    setCompanyName('')
    setFeedback(message)
    return token
  }, [])

  useEffect(() => onSessionExpired(expiredToken => {
    if (credentials.current && expiredToken === credentials.current.token) clear(expired)
  }), [clear])

  const signOut = useCallback(async (options?: { confirmRemote: boolean }) => {
    if (options?.confirmRemote && config && credentials.current) {
      const generation = epoch.current
      const token = credentials.current.token
      try {
        await accountRequest(config, 'logout?scope=local', undefined, { token })
      } catch (error) {
        if (!(error instanceof ProviderError && error.status === 401)) throw error
      }
      if (epoch.current === generation) clear('You’ve been signed out.')
      return
    }
    const token = clear('You’ve been signed out.')
    if (config && token) {
      await accountRequest(config, 'logout?scope=local', undefined, { token }).catch(() => undefined)
    }
  }, [clear, config])

  const refresh = useCallback(async () => {
    const current = credentials.current
    if (!current) return
    const request = ++readSequence.current
    const generation = epoch.current
    try {
      const next = await getSession(current)
      if (epoch.current === generation && credentials.current === current && readSequence.current === request) {
        setSession(next)
      }
    } catch (error) {
      if (epoch.current === generation && credentials.current === current && readSequence.current === request) {
        clear(workspaceError(error))
      }
      throw error
    }
  }, [clear])

  const signIn = useCallback(async (email: string, password: string) => {
    if (!config) throw new Error(authUnavailable)
    const generation = ++epoch.current
    setFeedback('')
    const next = parseCredentials(await accountRequest<TokenResponse>(
      config, 'token?grant_type=password', { email, password },
    ))
    try {
      const checked = await getSession(next)
      if (epoch.current !== generation) return
      credentials.current = next
      const company = next.identity?.user_metadata?.company_name
      setCompanyName(typeof company === 'string' ? company.trim().slice(0, 120) : '')
      setSession(checked)
    } catch (error) {
      // A valid provider session must never bypass the application's access checks.
      void accountRequest(config, 'logout?scope=local', undefined, { token: next.token }).catch(() => undefined)
      throw error
    }
  }, [config])

  useEffect(() => {
    const current = credentials.current
    if (!config || !current || session?.token !== current.token) return
    const generation = epoch.current
    const remaining = current.expiresAt - Date.now()
    const margin = current.refreshToken ? Math.min(60_000, Math.max(0, remaining / 5)) : 0
    const delay = Math.max(1000, remaining - margin)
    const timer = window.setTimeout(async () => {
      if (generation !== epoch.current || credentials.current !== current) return
      if (!current.refreshToken) { clear(expired); return }
      try {
        const updated = parseCredentials(await accountRequest<TokenResponse>(
          config, 'token?grant_type=refresh_token', { refresh_token: current.refreshToken },
        ))
        if (generation !== epoch.current || credentials.current !== current) return
        if (updated.identity && current.identity && updated.identity.id !== current.identity.id) {
          clear(expired)
          return
        }
        updated.identity ??= current.identity
        if (updated.identity && !updated.identity.user_metadata && current.identity?.user_metadata) {
          updated.identity = { ...updated.identity, user_metadata: current.identity.user_metadata }
        }
        credentials.current = updated
        await refresh()
      } catch {
        if (generation === epoch.current) clear(expired)
      }
    }, delay)
    return () => window.clearTimeout(timer)
  }, [clear, config, refresh, session?.token])

  return <AuthContext.Provider value={{ session, config, configError, feedback, loading, companyName, signIn, signOut, refresh }}>
    {children}
  </AuthContext.Provider>
}

export function useAuth() {
  const auth = useContext(AuthContext)
  if (!auth) throw new Error('AuthProvider is required')
  return auth
}

function accessMessage(member: Membership) {
  if (member.membership_status !== 'active') return 'Membership inactive'
  if (member.review_status === 'pending') return 'Pending approval'
  if (member.review_status === 'rejected') return 'Application rejected. Contact platform support for help.'
  if (member.agency_status === 'suspended') return 'Agency suspended. Contact platform support for help.'
  return member.accessible ? 'Access active' : 'Subscription inactive or expired. Contact platform support for help.'
}

function AuthLayout({ children }: { children: ReactNode }) {
  return <div className="auth-layout">
    <aside className="auth-story">
      <div className="auth-brand"><img src="/static/assets/original-truck-mark.png" alt="" width="44" height="44" />Dispatchly TMS</div>
      <div className="auth-intro"><h1>Every load. One workspace.</h1>
        <p>Manage shipments, delivery documents, and dispatch billing for your agency.</p>
        <div className="auth-workflow" aria-label="Dispatchly workflow">
          <span><ClipboardList size={17} aria-hidden="true" />Dispatch</span><ArrowRight size={15} aria-hidden="true" />
          <span><FileCheck2 size={17} aria-hidden="true" />Proof of delivery</span><ArrowRight size={15} aria-hidden="true" />
          <span><Receipt size={17} aria-hidden="true" />Billing</span>
        </div>
      </div>
      <p className="auth-security"><ShieldCheck size={17} aria-hidden="true" />Agency access is verified at sign-in</p>
    </aside>
    <main className="auth-content"><div className="card auth-card">{children}</div></main>
  </div>
}

function Onboarding() {
  const { session, companyName, signOut, refresh } = useAuth()
  const [name, setName] = useState(companyName)
  const [code, setCode] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const pending = session?.memberships.some(member =>
    member.review_status === 'pending' && member.membership_status === 'active',
  )

  useEffect(() => {
    if (!pending || busy) return
    const timer = window.setInterval(() => {
      if (!document.hidden) void refresh().catch(() => undefined)
    }, 30_000)
    return () => window.clearInterval(timer)
  }, [busy, pending, refresh])

  async function submit(event: FormEvent, action: 'agency' | 'accept') {
    event.preventDefault()
    if (busy || !session) return
    setBusy(true)
    setError('')
    try {
      await api('/api/cloud/onboarding/' + action, {
        token: session.token, method: 'POST',
        body: action === 'agency' ? { name: name.trim() } : { code: code.trim() },
      })
      setCode('')
      await refresh()
    } catch (failure) {
      if (failure instanceof ApiError && failure.status === 401) { await signOut(); return }
      setError(action === 'accept'
        ? 'This invitation couldn’t be used. Check the code or request a new invitation.'
        : 'We couldn’t submit your application. Check your details and try again.')
    } finally { setBusy(false) }
  }
  if (!session) return null
  return <AuthLayout>
    <h2>{session.memberships.length ? 'Workspace access' : 'Set up your workspace'}</h2>
    {session.memberships.length > 0 ? <>
      <p className="muted">Check your agency status below.</p>
      <ul className="access-memberships">{session.memberships.map(member => <li key={member.id}>
        <strong>{member.name}</strong>
        <p><StatusBadge status={member.accessible ? 'active' : member.review_status === 'pending' ? 'pending' : 'blocked'}>
          {accessMessage(member)}
        </StatusBadge></p>
        {member.access_until && <small>Access ends {new Date(member.access_until).toLocaleDateString()}</small>}
      </li>)}</ul>
      <button className="button" disabled={busy} onClick={() => {
        setBusy(true)
        setError('')
        void refresh().catch(() => setError(interrupted)).finally(() => setBusy(false))
      }}>Check access</button>
    </> : <form className="fields" onSubmit={event => void submit(event, 'agency')}>
      <h3>Apply for a workspace</h3>
      <label>Agency name<input autoComplete="organization" required minLength={2} maxLength={120}
        value={name} onChange={event => setName(event.target.value)} /></label>
      <button className="button primary" disabled={busy}>Submit application</button>
    </form>}
    <form className="fields" onSubmit={event => void submit(event, 'accept')}>
      <h3>Join an existing agency</h3>
      <label>Invitation code<input required pattern="[0-9a-f]{64}" maxLength={64} autoComplete="off" spellCheck={false}
        value={code} onChange={event => setCode(event.target.value.trim().toLowerCase())} /></label>
      <button className="button" disabled={busy}>Join agency</button>
    </form>
    {error && <p className="error" role="alert">{error}</p>}
    <button className="button" type="button" onClick={() => void signOut()}>Sign out</button>
  </AuthLayout>
}

type AuthView = 'signin' | 'signup' | 'recovery' | 'employee'
const isRateLimit = (error: unknown) => error instanceof ProviderError && (
  error.status === 429 || ['over_email_send_rate_limit', 'over_request_rate_limit'].includes(error.code || '')
)

export function AuthScreen() {
  const { session, config, configError, feedback, loading, signIn } = useAuth()
  const [setupLink] = useState(() => {
    const value = new URLSearchParams(window.location.hash.slice(1)).get('employee_setup')
    return value && /^[A-Za-z0-9_-]{24,150}$/.test(value) ? value : null
  })
  const [view, setView] = useState<AuthView>(setupLink ? 'employee' : 'signin')
  const [email, setEmail] = useState('')
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  const [recoveryVerified, setRecoveryVerified] = useState(false)
  const emailField = useRef<HTMLInputElement>(null)
  const recoveryToken = useRef<string | null>(null)
  const employeeInviteCode = useRef<string | null>(null)
  const emailCooldown = useRef(0)
  const recoveryCooldown = useRef(0)

  const endRecovery = useCallback(() => {
    const token = recoveryToken.current
    recoveryToken.current = null
    if (token && config) void accountRequest(config, 'logout?scope=local', undefined, { token }).catch(() => undefined)
  }, [config])
  useEffect(() => endRecovery, [endRecovery])
  useEffect(() => {
    if (new URLSearchParams(window.location.hash.slice(1)).has('employee_setup')) {
      window.history.replaceState(window.history.state, '', window.location.pathname + window.location.search)
    }
  }, [])

  if (session) return <Onboarding />
  const recovery = view === 'recovery'
  const employee = view === 'employee'
  const signup = view === 'signup'

  function move(next: AuthView) {
    if (busy) return
    if (view === 'recovery' || view === 'employee') { endRecovery(); setRecoveryVerified(false); employeeInviteCode.current = null }
    setError('')
    setMessage('')
    setView(next)
  }

  async function sendEmail() {
    if (busy || !config || recoveryVerified || !emailField.current?.reportValidity()) return
    const cooldown = recovery ? recoveryCooldown : emailCooldown
    if (Date.now() < cooldown.current) { setError('Please wait before requesting another email.'); return }
    setBusy(true)
    setError('')
    setMessage('')
    const destination = email.trim()
    const sent = recovery
      ? 'If an account can receive a reset code, check your inbox for the email.'
      : 'If this account is awaiting verification, check your inbox for the confirmation email.'
    try {
      await accountRequest(config, recovery ? 'recover' : 'resend',
        recovery ? { email: destination } : { email: destination, type: 'signup' })
      cooldown.current = Date.now() + 60_000
      setMessage(sent)
    } catch (failure) {
      if (isRateLimit(failure)) {
        cooldown.current = Date.now() + 60_000
        setError('Please wait before requesting another email. You can still use one you already received.')
      } else if (failure instanceof ProviderError && ['user_not_found', 'email_address_not_authorized'].includes(failure.code || '')) {
        cooldown.current = Date.now() + 60_000
        setMessage(sent)
      } else setError('We couldn’t send an email right now. Please try again shortly.')
    } finally { setBusy(false) }
  }

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (busy || !config) return
    const form = event.currentTarget
    const values = new FormData(form)
    const password = String(values.get('password') ?? '')
    const destination = email.trim()
    setBusy(true)
    setError('')
    setMessage('')
    try {
      if (recovery || employee) {
        if (password !== values.get('confirm')) { setError('Enter the same new password in both fields.'); return }
        if (!recoveryToken.current) {
          const verified = await accountRequest<TokenResponse>(config, 'verify', employee ? {
            token_hash: setupLink, type: 'invite',
          } : {
            email: destination, token: String(values.get('code') ?? ''), type: 'recovery',
          })
          if (typeof verified?.access_token !== 'string' || !verified.access_token) throw new Error(interrupted)
          recoveryToken.current = verified.access_token
          if (employee) {
            const code = verified.user?.user_metadata?.dispatchly_employee_code
            employeeInviteCode.current = typeof code === 'string' && /^[0-9a-f]{64}$/.test(code) ? code : null
            if (verified.user?.email) setEmail(verified.user.email)
          }
          setRecoveryVerified(true)
        }
        await accountRequest(config, 'user', { password }, { method: 'PUT', token: recoveryToken.current })
        let activated = false
        if (employee && employeeInviteCode.current) {
          activated = await api('/api/cloud/onboarding/accept', {
            method:'POST', token:recoveryToken.current, body:{code:employeeInviteCode.current},
          }).then(() => true, () => false)
        }
        endRecovery()
        employeeInviteCode.current = null
        setRecoveryVerified(false)
        setView('signin')
        setMessage(employee ? activated ? 'Agency access activated. Sign in with your new password.'
          : 'Password set. Sign in and enter the agency invitation code from your administrator.'
          : 'Password updated. Sign in with your new password.')
      } else if (signup) {
        if (Date.now() < emailCooldown.current) { setError('Please wait before requesting another email.'); return }
        const full_name = String(values.get('name') ?? '').trim()
        const company_name = String(values.get('company') ?? '').trim()
        const job_title = String(values.get('title') ?? '').trim()
        if (full_name.length < 2 || company_name.length < 2) { setError('Enter your full name and company name.'); return }
        await accountRequest(config, 'signup', { email: destination, password, data: { full_name, company_name, job_title } })
        emailCooldown.current = Date.now() + 60_000
        setView('signin')
        setMessage('Check your email to verify your account, then sign in.')
      } else await signIn(destination, password)
    } catch (failure) {
      if (isRateLimit(failure)) {
        if (signup) emailCooldown.current = Date.now() + 60_000
        setError('Too many requests. Please wait before trying again.')
      } else if (employee) {
        setError(recoveryToken.current
          ? 'Could not finish setting the password. Check the password requirements and try again.'
          : 'This account setup link is unavailable. Ask your agency administrator for help.')
      } else if (recovery) {
        if (recoveryToken.current && failure instanceof ProviderError && [401, 403].includes(failure.status)) {
          endRecovery()
          setRecoveryVerified(false)
          setError('The reset session expired. Request a new code.')
        } else if (failure instanceof ProviderError && ['weak_password', 'same_password'].includes(failure.code || '')) {
          setError('Choose a stronger password that differs from your previous password.')
        } else if (recoveryToken.current) {
          setError('We couldn’t confirm the password change. Try signing in with the new password or retry here.')
        } else setError('The reset code couldn’t be verified. Use the latest code or request a new one.')
      } else if (failure instanceof ProviderError && failure.code === 'email_not_confirmed') {
        setError('Verify your email before signing in.')
      } else if (failure instanceof ProviderError && [400, 401, 422].includes(failure.status)) {
        setError(signup ? 'Check the email address and choose a strong password.' : 'Check your email and password and try again.')
      } else setError(workspaceError(failure))
    } finally {
      setBusy(false)
      const passwordField = form.elements.namedItem('password')
      if (passwordField instanceof HTMLInputElement) passwordField.value = ''
      const confirmField = form.elements.namedItem('confirm')
      if (confirmField instanceof HTMLInputElement) confirmField.value = ''
    }
  }

  return <AuthLayout>
    {!recovery && !employee && <div role="group" aria-label="Account access" className="auth-tabs">
      <button className="button" aria-pressed={!signup} disabled={busy} onClick={() => move('signin')}>Sign in</button>
      <button className="button" aria-pressed={signup} disabled={busy} onClick={() => move('signup')}>Sign up</button>
    </div>}
    <h2>{employee ? 'Set up your employee account' : recovery ? 'Reset your password' : signup ? 'Create your account' : 'Sign in to Dispatchly'}</h2>
    {employee && <p className="muted">Choose a password to accept your agency invitation.</p>}
    {recovery && <p className="muted">Request a reset code, then enter it with your new password.</p>}
    {(error || configError) ? <p className="feedback error" role="alert">{error || configError}</p> :
      (message || feedback) && <p className="feedback" role="status">{message || feedback}</p>}
    <form className="fields" onSubmit={event => void submit(event)} key={view}>
      {!employee && <label>Email address<input type="email" autoComplete="username" required maxLength={254} ref={emailField}
        disabled={busy || recoveryVerified} value={email} onChange={event => setEmail(event.target.value)} /></label>}
      {recovery && <>
        <button className="button" type="button" onClick={() => void sendEmail()} disabled={loading || busy || !config || recoveryVerified}>Email reset code</button>
        {!recoveryVerified && <label>Reset code<input name="code" inputMode="numeric" required pattern="[0-9]{6,10}"
          maxLength={10} autoComplete="one-time-code" disabled={busy} /></label>}
      </>}
      <label>{recovery || employee ? 'New password' : 'Password'}<input name="password" type="password" required minLength={signup || recovery || employee ? 8 : undefined}
        maxLength={128} autoComplete={signup || recovery || employee ? 'new-password' : 'current-password'} disabled={busy} /></label>
      {(recovery || employee) && <label>Confirm new password<input name="confirm" type="password" autoComplete="new-password" maxLength={128} disabled={busy} required /></label>}
      {signup && <>
        <label>Full name<input name="name" autoComplete="name" minLength={2} maxLength={100} required disabled={busy} /></label>
        <label>Company name<input name="company" autoComplete="organization" minLength={2} maxLength={120} required disabled={busy} /></label>
        <label>Job title (optional)<input name="title" autoComplete="organization-title" maxLength={80} disabled={busy} /></label>
      </>}
      <button className="button primary" disabled={busy || loading || !config}>
        {busy ? 'Please wait…' : employee ? 'Set password and activate' : recovery ? 'Update password' : signup ? 'Create account' : 'Sign in'}
      </button>
    </form>
    <div className="auth-links">
      {recovery || employee ? <button className="button" type="button" disabled={busy} onClick={() => move('signin')}>Back to sign in</button> : <>
        {!signup && config?.password_recovery &&
          <button className="button" type="button" disabled={busy} onClick={() => move('recovery')}>Forgot password?</button>}
        {!signup && <button className="button" type="button" disabled={busy || loading || !config}
          onClick={() => void sendEmail()}>Resend verification email</button>}
      </>}
    </div>
  </AuthLayout>
}
