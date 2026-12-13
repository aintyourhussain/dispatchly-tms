import {useEffect, useRef, useState, type ReactNode} from 'react'
import {api} from './api'
import {EmptyState, Modal} from './ArcticUI'
import './finance.css'

export type FinanceScope = {token: string; agency: string; role: string; userId: string}
export type Carrier = {carrier_id: string; status: string; carrier?: {legal_name?: string}}

export function carrierName(name: string | undefined) {
  return name && !/^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(name) ? name : 'Carrier name unavailable'
}

export function messageOf(error: unknown) {
  return error instanceof Error ? error.message : 'We couldn’t complete the request. Please try again.'
}

export function useFinanceResource<T>(path: string, scope: FinanceScope, revision = 0) {
  const {token, agency} = scope
  const key = JSON.stringify([scope.userId, scope.role, agency, path, revision])
  const [result, setResult] = useState<{key: string; data?: T; error?: string}>()
  useEffect(() => {
    const controller = new AbortController()
    void api<T>(path, {token, agency, signal: controller.signal}).then(
      data => { if (!controller.signal.aborted) setResult({key, data}) },
      error => { if (!controller.signal.aborted) setResult({key, error: messageOf(error)}) },
    )
    return () => controller.abort()
  }, [path, token, agency, key])
  return result?.key === key ? result : {key}
}

export function useFinanceLifetime() {
  const ref = useRef<AbortController | null>(null)
  useEffect(() => {
    const controller = new AbortController()
    ref.current = controller
    return () => controller.abort()
  }, [])
  return ref
}

export function FinanceStatus({error, waiting = 'Loading…'}: {error?: string; waiting?: string}) {
  return error ? <p className="feedback error" role="alert">{error}</p> : <p className="feedback muted" role="status">{waiting}</p>
}

export function FinanceDialog(props: Parameters<typeof Modal>[0]) {
  return <Modal {...props} className="finance-dialog" />
}

export function FinanceTable({columns, rows, empty}: {
  columns: string[]; rows: {id: string; cells: ReactNode[]}[]; empty: string
}) {
  return <div className="table-wrap" tabIndex={0} role="region" aria-label="Financial records table"><table className="finance-table">
    <thead><tr>{columns.map(column => <th key={column} scope="col">{column}</th>)}</tr></thead>
    <tbody>{rows.length ? rows.map(row => <tr key={row.id}>{row.cells.map((cell, index) =>
      <td key={columns[index]}>{cell}</td>,
    )}</tr>) : <tr><td colSpan={columns.length}><EmptyState>{empty}</EmptyState></td></tr>}</tbody>
  </table></div>
}

export function saveDownload(blob: Blob, name: string) {
  const url = URL.createObjectURL(blob)
  const link = document.createElement('a')
  link.href = url
  link.download = name
  document.body.append(link)
  link.click()
  link.remove()
  window.setTimeout(() => URL.revokeObjectURL(url), 10000)
}
