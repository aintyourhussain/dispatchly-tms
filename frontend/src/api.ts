export type Role = 'owner' | 'manager' | 'dispatcher' | 'accountant' | 'viewer'
export type Agency = { id: string; name: string; role: Role }
export type Membership = {
  id?: string; agency_id?: string; name?: string; role?: Role
  accessible?: boolean; membership_status?: string; agency_status?: string
  review_status?: string; subscription_status?: string; plan_name?: string | null; access_until?: string | null
}
export type Session = {
  token: string; userId: string; email: string; agencies: Agency[]; platform: boolean; memberships: Membership[]
  fullName?: string; avatarUrl?: string
}
export type Scope = { token: string; agency: string; role: Role; userId: string }

export class ApiError extends Error {
  constructor(public status: number, public detail: unknown, message?: string) {
    super(message || errorMessage(status, detail))
    this.name = 'ApiError'
  }
}

function errorMessage(status: number, detail: unknown) {
  if (status === 503 && detail && typeof detail === 'object' &&
      'code' in detail && detail.code === 'carrier_app_access_setup_incomplete') {
    return 'Mobile App Access setup is incomplete. Contact your administrator.'
  }
  const messages: Record<number, string> = {
    401: 'Your session has expired. Sign in again.',
    403: 'You don’t have permission to perform this action.',
    404: 'This item is no longer available.',
    409: 'This change conflicts with current records. Refresh before trying again.',
    413: 'This file is too large.',
    415: 'Choose a supported file type.',
    422: 'Check the information you entered and try again.',
    429: 'Please wait before trying again.',
  }
  if ([400, 404, 409, 413, 415, 422].includes(status) && typeof detail === 'string' && detail.length < 240 &&
      !/\b(?:api|database|jwt|uuid|rpc|rls|postgres|supabase|schema|migration)\b|https?:|[0-9a-f]{8}-[0-9a-f]{4}-/i.test(detail)) return detail
  return messages[status] || 'We couldn’t complete your request. Please try again.'
}

type Options = {
  token?: string; agency?: string; signal?: AbortSignal; method?: string; body?: unknown
  headers?: HeadersInit; responseType?: 'blob'; notifyExpired?: boolean
}

const expiryListeners = new Set<(token: string) => void>()
export function onSessionExpired(listener: (token: string) => void) {
  expiryListeners.add(listener)
  return () => { expiryListeners.delete(listener) }
}

export async function api<T>(path: string, options: Options = {}): Promise<T> {
  if (!path.startsWith('/api/')) throw new Error('Use the appropriate service for this request.')
  const headers = new Headers(options.headers)
  if (options.token) headers.set('Authorization', `Bearer ${options.token}`)
  if (options.agency) headers.set('X-Agency-Id', options.agency)
  let body: BodyInit | undefined
  if (options.body !== undefined) {
    if (typeof options.body === 'string' || options.body instanceof Blob ||
        options.body instanceof FormData || options.body instanceof URLSearchParams ||
        options.body instanceof ArrayBuffer || ArrayBuffer.isView(options.body) ||
        options.body instanceof ReadableStream) body = options.body as BodyInit
    else {
      headers.set('Content-Type', 'application/json')
      body = JSON.stringify(options.body)
    }
  }
  let response: Response
  try {
    response = await fetch(path, { method: options.method || 'GET', headers, body, signal: options.signal, cache: 'no-store', redirect: 'error' })
  } catch (error) {
    if (options.signal?.aborted) throw error
    throw new ApiError(0, null, 'We couldn’t connect. Check your connection and try again.')
  }
  if (!response.ok) {
    const data = await response.json().catch(() => null)
    if (response.status === 401 && options.token && options.notifyExpired !== false) {
      // Keep token comparison within the session provider, outside DOM events.
      for (const listener of expiryListeners) listener(options.token)
    }
    throw new ApiError(response.status, data?.detail)
  }
  if (options.responseType === 'blob') return await response.blob() as T
  if (response.status === 204) return undefined as T
  return response.json() as Promise<T>
}

export const formatDate = (value: string | null | undefined) => {
  const date = new Date(value ?? '')
  return Number.isFinite(date.valueOf()) ? new Intl.DateTimeFormat('en-US', { dateStyle: 'medium', timeZone: 'UTC' }).format(date) : '—'
}

export function usd(cents: string | number | bigint | null | undefined) {
  if (cents == null || (typeof cents === 'number' && !Number.isSafeInteger(cents))) return '—'
  try {
    const value = BigInt(cents)
    const magnitude = value < 0n ? -value : value
    return `${value < 0n ? '-' : ''}$${(magnitude / 100n).toLocaleString('en-US')}.${String(magnitude % 100n).padStart(2, '0')}`
  } catch { return '—' }
}
