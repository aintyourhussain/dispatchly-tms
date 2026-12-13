import { useEffect, useId, useRef, type ReactNode } from 'react'
import { CheckCircle2, Inbox, X, type LucideIcon } from 'lucide-react'

export function BrandMark() {
  return <span className="brand-mark" aria-hidden="true">D</span>
}

export function PageHeader({ title, description, actions }: {
  title: string; description?: ReactNode; actions?: ReactNode
}) {
  return <header className="page-heading">
    <div><h1>{title}</h1>{description && <p>{description}</p>}</div>
    {actions && <div className="actions">{actions}</div>}
  </header>
}

type Tone = 'neutral' | 'info' | 'success' | 'warning' | 'danger'

const statusTones: Record<string, Tone> = {
  active: 'success', approved: 'success', delivered: 'success', paid: 'success', verified: 'success',
  booked: 'info', dispatched: 'info', picked_up: 'info', in_transit: 'info', uploaded: 'info', issued: 'info',
  trial: 'info', pending: 'warning', partial: 'warning', expired: 'warning', in_review: 'warning',
  cancelled: 'danger', rejected: 'danger', suspended: 'danger', void: 'danger', blocked: 'danger',
}

export function StatusBadge({ status, children }: { status: string; children: ReactNode }) {
  return <span className="status-badge" data-tone={statusTones[status] ?? 'neutral'}>{children}</span>
}

export function Metric({ label, value, icon: Icon, detail }: {
  label: string; value: ReactNode; icon?: LucideIcon; detail?: ReactNode
}) {
  return <div className="metric-body">
    <div className="metric-label"><span>{label}</span>{Icon && <Icon size={17} aria-hidden="true" />}</div>
    <strong>{value}</strong>
    {detail && <small className="metric-detail">{detail}</small>}
  </div>
}

export function EmptyState({ children }: { children: ReactNode }) {
  return <div className="empty-state"><Inbox size={20} aria-hidden="true" /><p>{children}</p></div>
}

export function SuccessToast({ children, onDismiss }: { children: ReactNode; onDismiss: () => void }) {
  return <div className="success-toast"><p role="status"><CheckCircle2 size={18} aria-hidden="true" />{children}</p>
    <button type="button" className="button icon" aria-label="Dismiss message" onClick={onDismiss}><X size={16} aria-hidden="true" /></button></div>
}

export function Modal({ title, children, onClose, busy = false, className = '' }: {
  title: string; children: ReactNode; onClose: () => void; busy?: boolean; className?: string
}) {
  const ref = useRef<HTMLDialogElement>(null)
  const titleId = useId()
  useEffect(() => {
    const dialog = ref.current
    const trigger = document.activeElement
    dialog?.showModal()
    return () => {
      dialog?.close()
      if (trigger instanceof HTMLElement && trigger.isConnected) trigger.focus()
    }
  }, [])
  return <dialog ref={ref} aria-labelledby={titleId} className={className}
    onCancel={event => { event.preventDefault(); if (!busy) onClose() }}>
    <header className="dialog-heading"><h2 id={titleId}>{title}</h2>
      <button className="button icon" type="button" aria-label="Close" onClick={onClose} disabled={busy}>
        <X size={18} aria-hidden="true" />
      </button></header>
    {children}
  </dialog>
}
