import { useRef, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { LogOut, UserRound } from 'lucide-react'
import { Modal } from './ArcticUI'
import { useAuth } from './Auth'

export function SidebarAccount() {
  const { session, signOut } = useAuth()
  const navigate = useNavigate()
  const [failedAvatar, setFailedAvatar] = useState<string>()
  const [confirming, setConfirming] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const submitting = useRef(false)
  if (!session) return null

  const { fullName, email, avatarUrl } = session
  const parts = fullName?.split(/\s+/) || email.split('@')[0].split(/[^\p{L}\p{N}]+/u).filter(Boolean)
  const initials = [parts[0], parts.length > 1 ? parts[parts.length - 1] : undefined]
    .map(part => part ? Array.from(part)[0].toLocaleUpperCase() : '').join('')

  async function confirmSignOut() {
    if (submitting.current) return
    submitting.current = true
    setBusy(true)
    setError('')
    try {
      await signOut({ confirmRemote: true })
      navigate('/', { replace: true })
    } catch {
      setError('Sign-out could not be confirmed. Check your connection and try again.')
    } finally {
      submitting.current = false
      setBusy(false)
    }
  }

  return <>
    <section className="sidebar-footer" aria-label="Signed-in account">
      <div className="sidebar-account-avatar" aria-hidden="true" title={[fullName, email].filter(Boolean).join('\n')}>
        {avatarUrl && avatarUrl !== failedAvatar
          ? <img src={avatarUrl} alt="" referrerPolicy="no-referrer" onError={() => setFailedAvatar(avatarUrl)} />
          : initials || <UserRound size={16} />}
      </div>
      <div className="sidebar-account-identity">
        <strong title={fullName}>{fullName || 'Account'}</strong>
        {email && <small title={email}>{email}</small>}
      </div>
      <div className="sidebar-account-action">
        <button className="sidebar-signout" type="button" aria-label="Sign out" aria-haspopup="dialog"
          onClick={() => { setError(''); setConfirming(true) }}>
          <LogOut size={17} aria-hidden="true" />
        </button>
        <span className="sidebar-signout-tooltip" aria-hidden="true">Sign out</span>
      </div>
    </section>
    {confirming && <Modal title="Sign out?" busy={busy} onClose={() => setConfirming(false)}>
      <p>Sign out of your Dispatchly account on this device?</p>
      {error && <p className="feedback error" role="alert">{error}</p>}
      <div className="actions sidebar-signout-actions" aria-busy={busy}>
        <button type="button" autoFocus disabled={busy} onClick={() => setConfirming(false)}>Cancel</button>
        <button type="button" className="button danger" disabled={busy} onClick={() => void confirmSignOut()}>
          {busy ? 'Signing out…' : 'Sign out'}
        </button>
      </div>
    </Modal>}
  </>
}
