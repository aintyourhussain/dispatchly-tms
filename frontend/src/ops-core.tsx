import { useCallback, useEffect, useRef, useState } from 'react'
import type { FormEvent, ReactNode } from 'react'
import { api } from './api'
import { EmptyState, Modal } from './ArcticUI'
import './ops.css'

export const maxDocumentBytes = 6 * 1024 * 1024

export type Scope = { token: string; agency: string; role: string; userId: string }
export type Carrier = {
  carrier_id: string; status: string; fee_type: 'percentage' | 'flat'; fee_bps: number; weekly_fee_cents: number
  carrier: { legal_name: string; usdot: string | null; mc: string | null } | null
}
export type Broker = { id: string; name: string; mc: string | null; email: string | null; phone: string | null }
export type Fleet = { id: string; carrier_id: string; unit_number?: string; equipment?: string; name?: string; phone?: string | null; status: string }
export type LoadStatus = 'booked' | 'dispatched' | 'picked_up' | 'in_transit' | 'delivered' | 'cancelled'
export type LoadStop = {
  id: string; sequence_no: number; stop_type: 'pickup' | 'delivery'; facility: string | null
  location: string; address: string | null; scheduled_date: string | null; scheduled_time: string | null
  instructions: string | null; status: string; pod_status: string
}
export type Load = {
  id: string; carrier_id: string; broker_id: string; truck_id: string | null; driver_id: string | null;
  load_number: string; origin: string; destination: string; pickup_date: string; delivery_date: string;
  gross_cents: number; status: LoadStatus; pod_status: string; stops?: LoadStop[]
  multi_stop_available?: boolean
}
export type OpsRequest = Parameters<typeof api>[1]
export type RequestData = <T>(path: string, options?: OpsRequest) => Promise<T>
export const editor = (role: string) => ['owner', 'manager'].includes(role)
export const dispatcher = (role: string) => editor(role) || role === 'dispatcher'
export const money = (cents: number) => Number.isSafeInteger(cents)
  ? new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format(cents / 100) : 'Unavailable'
export function decimalCents(input: string) {
  const match = /^(\d+)(?:\.(\d{1,2}))?$/.exec(input.trim())
  if (!match) throw new Error('Enter a valid amount with up to two decimal places.')
  const cents = Number(match[1]) * 100 + Number((match[2] || '').padEnd(2, '0'))
  if (!Number.isSafeInteger(cents)) throw new Error('This amount is too large.')
  return cents
}
export const display = (value: string) => ({ cancelled: 'Canceled', pending: 'Awaiting POD', uploaded: 'Awaiting review' })[value]
  || value.replaceAll('_', ' ').replace(/\b\w/g, value => value.toUpperCase())
export const dateLabel = (value: string) => {
  const parsed = new Date(value.length === 10 ? value + 'T00:00:00Z' : value)
  return Number.isNaN(parsed.getTime()) ? 'Unavailable' : new Intl.DateTimeFormat('en-US', {
    month: 'short', day: 'numeric', year: 'numeric', ...(value.length === 10 ? { timeZone: 'UTC' } : {}),
  }).format(parsed)
}
export const carrierName = (carrier?: Carrier) => carrier?.carrier?.legal_name || 'Carrier unavailable'
export const message = (failure: unknown) => failure instanceof Error ? failure.message : 'We couldn’t complete your request. Try again.'

export function useOpsRequest(scope: Scope): RequestData {
  const { token, agency } = scope
  return useCallback(<T,>(path: string, options?: OpsRequest) =>
    api<T>('/api/cloud' + path, { ...options, token, agency }), [token, agency])
}

export function useRecords<T>(read: (signal: AbortSignal) => Promise<T>) {
  const [data, set] = useState<T>()
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(true)
  const [revision, next] = useState(0)
  const reload = useCallback(() => next(n => n + 1), [])
  useEffect(() => {
    const active = new AbortController()
    setLoading(true)
    setError('')
    read(active.signal).then(data => {
      if (!active.signal.aborted) set(data)
    }).catch(error => {
      if (!active.signal.aborted) {
        set(undefined)
        setError(message(error))
      }
    }).finally(() => {
      if (!active.signal.aborted) setLoading(false)
    })
    return () => active.abort()
  }, [read, revision])
  return { data, error, loading, reload }
}

export function useMutation() {
  const active = useRef<AbortController | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  useEffect(() => () => active.current?.abort(), [])

  async function run(action: (signal: AbortSignal) => Promise<unknown>, complete?: () => void, failed?: (error: unknown) => void) {
    if (active.current) return
    const request = new AbortController()
    active.current = request
    setBusy(true)
    setError('')
    try {
      await action(request.signal)
      if (!request.signal.aborted) complete?.()
    } catch (error) {
      if (!request.signal.aborted) {
        setError(message(error))
        failed?.(error)
      }
    } finally {
      active.current = null
      if (!request.signal.aborted) setBusy(false)
    }
  }
  return { busy, error, run }
}

export function Dialog(props: Parameters<typeof Modal>[0]) {
  return <Modal {...props} className={['operations-dialog', props.className].filter(Boolean).join(' ')} />
}

export function Form({ children, onSubmit, busy, error, label = 'Save changes', blocked = false }: {
  children: ReactNode; onSubmit: (fields: FormData) => void; busy: boolean; error: string; label?: string; blocked?: boolean
}) {
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!busy && !blocked) onSubmit(new FormData(event.currentTarget))
  }
  return <form onSubmit={submit}>
    <fieldset disabled={busy} className="plain-fieldset"><div className="fields">{children}</div></fieldset>
    {error && <p role="alert" className="feedback error">{error}</p>}
    <button className="button primary" type="submit" disabled={busy || blocked}>{busy ? 'Saving…' : label}</button>
  </form>
}

export const value = (fields: FormData, key: string) => String(fields.get(key) ?? '').trim()
export function Input({ name, label, initial, required = false, type = 'text', max, min, pattern }: {
  name: string; label: string; initial?: string | number | null; required?: boolean; type?: string; max?: number; min?: number; pattern?: string
}) {
  return <label>{label}<input name={name} type={type} defaultValue={initial ?? ''} required={required}
    maxLength={max} minLength={min} pattern={pattern} inputMode={pattern ? 'decimal' : undefined} /></label>
}
export const amountPattern = '[0-9]+([.][0-9]{1,2})?'
export function Select({ name, label, initial, options }: {
  name: string; label: string; initial?: string | null; options: [string, string][]
}) {
  return <label>{label}<select name={name} defaultValue={initial ?? ''} required>
    <option value="">Select {label.toLowerCase()}</option>
    {options.map(([id, label]) => <option key={id} value={id}>{label}</option>)}
  </select></label>
}

type Column<T> = { label: string; render: (row: T) => ReactNode; sort?: (row: T) => string | number }
export function Table<T>({ rows, rowId, columns, empty, title }: {
  rows: T[]; rowId: (row: T) => string; columns: Column<T>[]; empty: string; title?: string
}) {
  const [page, setPage] = useState(0)
  const [sort, setSort] = useState<{ index: number; desc: boolean }>()
  const selected = sort ? columns[sort.index]?.sort : undefined
  const ordered = selected ? [...rows].sort((a,b) => {
    const first = selected(a), second = selected(b)
    const comparison = typeof first === 'number' && typeof second === 'number' ? first - second : String(first).localeCompare(String(second), undefined, { numeric: true })
    return sort?.desc ? -comparison : comparison
  }) : rows
  const maxPage = Math.max(0, Math.ceil(rows.length / 15) - 1)
  const currentPage = Math.min(page, maxPage)
  return <div className="card data-register">{title && <h2>{title}</h2>}<div className="table-wrap" tabIndex={0} role="region" aria-label={title || 'Records table'}><table>
    <thead><tr>{columns.map((c,i) => <th key={c.label} scope="col" aria-sort={i === sort?.index ?
      (sort.desc ? 'descending' : 'ascending') : undefined}>{c.sort ? <button type="button" className="ops-sort" onClick={() => {
        setSort({ index: i, desc: sort?.index === i && !sort.desc }); setPage(0)
      }}>{c.label} <span aria-hidden="true">{i === sort?.index ? sort.desc ? '↓' : '↑' : '↕'}</span></button> : c.label}</th>)}</tr></thead>
    <tbody>{ordered.length ? ordered.slice(currentPage * 15, currentPage * 15 + 15).map(row => <tr key={rowId(row)}>
      {columns.map(c => <td key={c.label}>{c.render(row)}</td>)}
    </tr>) : <tr><td colSpan={columns.length}><EmptyState>{empty}</EmptyState></td></tr>}</tbody>
  </table></div>{maxPage > 0 && <div className="ops-toolbar ops-pagination">
    <button type="button" className="button" disabled={currentPage === 0} onClick={() => setPage(currentPage - 1)}>Previous</button>
    <span>Page {currentPage + 1} of {maxPage + 1}</span>
    <button type="button" className="button" disabled={currentPage === maxPage} onClick={() => setPage(currentPage + 1)}>Next</button>
  </div>}</div>
}
