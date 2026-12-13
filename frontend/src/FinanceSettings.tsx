import {useState, type FormEvent} from 'react'
import {Link} from 'react-router-dom'
import { StatusBadge } from './ArcticUI'
import {api, ApiError, formatDate as dateLabel, type Session} from './api'
import {carrierName, FinanceDialog, FinanceStatus, FinanceTable, messageOf, useFinanceLifetime,
  useFinanceResource, type Carrier, type FinanceScope} from './FinanceUI'

const roles = [
  ['owner', 'Owner', 'Manage agency settings, team, dispatch operations and billing.'],
  ['manager', 'Manager', 'Manage dispatch operations, review proof of delivery and handle invoices.'],
  ['dispatcher', 'Dispatcher', 'Work with assigned carrier loads and submit proof of delivery.'],
  ['accountant', 'Accountant', 'Review operations, issue invoices, record payments and run reports.'],
  ['viewer', 'Viewer', 'Review active membership and account information.'],
] as const
const assignableRoles = roles.filter(([role]) => role !== 'owner')
const roleName = (role: string) => roles.find(([value]) => value === role)?.[1] || 'Team member'
const accessName = (status: string) => status === 'active' ? 'Active' : 'Inactive'
const actions: Record<string, string> = {
  agency_application_submitted: 'Agency application submitted', agency_created: 'Agency created',
  agency_renamed: 'Agency name updated', invite_created: 'Invitation created', invite_accepted: 'Invitation accepted',
  invite_revoked: 'Invitation revoked', member_updated: 'Member access updated', dispatcher_assignment: 'Carrier assignments updated',
}
type Member = {user_id: string; name?: string; email: string; role: string; status: string; carrier_ids: string[]; created_at?: string}
type Invite = {id: string; email: string; role: string; expires_at: string}
type TeamData = {
  members: Member[]
  invites: Invite[]
  events: {actor_id: string; action: string; created_at: string}[]
}
type Pending = {kind: 'invite' | 'employee'} | {kind: 'member' | 'assignment'; member: Member} | {kind: 'revoke'; invite: Invite}
const teamPath = '/api/cloud/settings/employees'
const invitesPath = '/api/cloud/settings/invites'

function RoleGuide() {
  return <section className="card finance-stack"><h2>Roles &amp; permissions</h2>
    <dl className="finance-role-list">{roles.map(([role, title, detail]) => <div key={role}><dt>{title}</dt><dd>{detail}</dd></div>)}</dl>
  </section>
}

function TeamDialog({context, scope, carriers, onClose, onSaved}: {
  context: Pending; scope: FinanceScope; carriers: Carrier[]; onClose: () => void; onSaved: (message: string) => void
}) {
  const lifetime = useFinanceLifetime()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string>()
  const [inviteCode, setInviteCode] = useState<string>()
  const [copied, setCopied] = useState(false)
  const [employeeRole, setEmployeeRole] = useState('dispatcher')
  const kind = context.kind
  const title = {invite: 'Invite a team member', employee:'Create employee account', member: 'Edit team access', assignment: 'Manage carrier assignment', revoke: 'Revoke invitation'}[kind]

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (busy) return
    const form = new FormData(event.currentTarget)
    const field = (name: string) => String(form.get(name) ?? '').trim()
    const options = {token: scope.token, agency: scope.agency, signal: lifetime.current?.signal}
    setBusy(true)
    setError(undefined)
    try {
      if (context.kind === 'invite' || context.kind === 'employee') {
        const employee = context.kind === 'employee'
        const result = await api<{code: string}>(employee ? teamPath : invitesPath, {...options, method: 'POST',
          body: {email: field('email'), role: field('role'), ...(employee ? {
            name: field('name'), carrier_ids: form.getAll('carriers').map(String),
          } : {})}})
        if (!options.signal?.aborted) {
          if (!/^[\da-f]{64}$/i.test(result.code)) throw new Error('We couldn’t show the invitation code. Review pending invitations.')
          setInviteCode(result.code)
          onSaved(employee ? 'Employee setup requested.' : 'Invitation created.')
        }
      } else if (context.kind === 'member') {
        await api('/api/cloud/settings/members/' + encodeURIComponent(context.member.user_id), {...options, method: 'PATCH',
          body: {role: field('role'), status: field('status')}})
        if (!options.signal?.aborted) onSaved('Team access updated.')
      } else if (context.kind === 'assignment') {
        await api('/api/cloud/settings/members/' + encodeURIComponent(context.member.user_id) + '/carrier',
          {...options, method: 'PUT', body: {carrier_id: field('carrier_id'), assigned: field('change') === 'grant'}})
        if (!options.signal?.aborted) onSaved('Carrier assignments updated.')
      } else if (context.kind === 'revoke') {
        await api(invitesPath + '/' + encodeURIComponent(context.invite.id) + '/revoke', {...options, method: 'POST'})
        if (!options.signal?.aborted) onSaved('Invitation revoked.')
      }
    } catch (error) {
      if (!options.signal?.aborted) {
        const detail = error instanceof ApiError ? error.detail : null
        setError(detail && typeof detail === 'object' && 'code' in detail && detail.code === 'employee_setup_incomplete'
          ? 'Employee setup needs a server and database configuration update.' : messageOf(error))
      }
    } finally {
      if (!options.signal?.aborted) setBusy(false)
    }
  }

  const roleOptions = assignableRoles.filter(([role]) => scope.role === 'owner' || role !== 'manager')
    .map(([role, label]) => <option value={role} key={role}>{label}</option>)
  return <FinanceDialog title={title} busy={busy} onClose={onClose}>
    {inviteCode ? <div className="finance-stack"><p>{kind === 'employee'
      ? 'Ask the employee to check for an account setup email. If they already have a Dispatchly account or the email does not arrive, share this agency invitation code privately.'
      : 'Share this code privately with the invited team member. It expires after seven days.'}</p>
      <label className="finance-code-label">Invitation code<input readOnly value={inviteCode} onFocus={event => event.target.select()}/></label>
      {navigator.clipboard && <div><button className="button" type="button" onClick={() => {
        void navigator.clipboard.writeText(inviteCode).then(() => setCopied(true), () => setCopied(false))
      }}>{copied ? 'Copied' : 'Copy invitation code'}</button></div>}</div>
      : <form className="finance-stack" onSubmit={submit}>
        {context.kind === 'invite' && <div className="fields finance-fields">
          <label>Email<input type="email" name="email" required maxLength={254} disabled={busy}/></label>
          <label>Role<select name="role" defaultValue="dispatcher" disabled={busy}>{roleOptions}</select></label>
        </div>}
        {context.kind === 'employee' && <>
          <p>Dispatchly requests a secure Supabase setup email. Agency access begins after the employee accepts.</p>
          <div className="fields finance-fields">
            <label>Full name<input name="name" required minLength={2} maxLength={120} disabled={busy}/></label>
            <label>Email<input type="email" name="email" required maxLength={254} disabled={busy}/></label>
            <label>Role<select name="role" value={employeeRole} disabled={busy} onChange={event => setEmployeeRole(event.target.value)}>{roleOptions}</select></label>
          </div>
          {employeeRole === 'dispatcher' && <fieldset><legend>Carrier assignments</legend>
            {carriers.filter(carrier => carrier.status === 'active').map(carrier => <label className="ops-check" key={carrier.carrier_id}>
              <input type="checkbox" name="carriers" value={carrier.carrier_id} disabled={busy} />{carrierName(carrier.carrier?.legal_name)}
            </label>)}
          </fieldset>}
        </>}
        {context.kind === 'member' && <><p>{context.member.email || 'Team member'}</p><div className="fields finance-fields">
          <label>Role<select name="role" defaultValue={context.member.role} disabled={busy}>{roleOptions}</select></label>
          <label>Status<select name="status" defaultValue={context.member.status} disabled={busy}>
            <option value="active">Active</option><option value="inactive">Inactive</option>
          </select></label>
        </div></>}
        {context.kind === 'assignment' && <><p>{context.member.email || 'Team member'}</p>
          <div className="fields finance-fields"><label>Carrier<select name="carrier_id" required disabled={busy}>
            <option value="">Choose a carrier</option>{carriers.filter(carrier =>
              carrier.status === 'active' || context.member.carrier_ids.includes(carrier.carrier_id),
            ).map(carrier => <option value={carrier.carrier_id} key={carrier.carrier_id}>
              {carrierName(carrier.carrier?.legal_name)}{context.member.carrier_ids.includes(carrier.carrier_id) ? ' (assigned)' : ''}
            </option>)}
          </select></label>
          <label>Action<select name="change" disabled={busy}>
            <option value="grant">Grant access</option><option value="remove">Remove access</option>
          </select></label></div>
        </>}
        {context.kind === 'revoke' && <p>Revoke the invitation for {context.invite.email}? The invitation code will stop working.</p>}
        {error && <FinanceStatus error={error}/>}
        <div><button className={context.kind === 'revoke' ? 'button danger' : 'button primary'} disabled={busy}>
          {busy ? 'Saving…' : {invite: 'Create invitation', employee:'Request account setup', member: 'Save access', assignment: 'Update assignment', revoke: 'Revoke invitation'}[kind]}
        </button></div>
      </form>}
  </FinanceDialog>
}

export function FinanceTeam({scope}: {scope: FinanceScope}) {
  const [revision, setRevision] = useState(0)
  const [pending, setPending] = useState<Pending>()
  const [notice, setNotice] = useState('')
  const team = useFinanceResource<TeamData>(teamPath, scope, revision)
  const carriers = useFinanceResource<Carrier[]>('/api/cloud/carriers', scope)
  const names = new Map(carriers.data?.map(carrier => [carrier.carrier_id, carrierName(carrier.carrier?.legal_name)]))
  const actorNames = new Map(team.data?.members.map(member => [member.user_id, member.email]))
  return <div className="finance-stack">
    <section className="card finance-stack">
      <div className="finance-heading"><div><h2>Team members</h2><p className="muted">Manage agency roles and carrier assignments.</p></div>
        <div className="actions">{scope.role === 'owner' && <button className="button" type="button" onClick={() => setPending({kind: 'invite'})}>Invite team member</button>}
          <button className="button primary" type="button" onClick={() => setPending({kind: 'employee'})}>+ Add Employee</button></div></div>
      {notice && <p role="status">{notice}</p>}
      {carriers.error && <FinanceStatus error={carriers.error}/>}
      {team.data ? <FinanceTable columns={['Team member', 'Role', 'Status', 'Carrier assignments', 'Joined', 'Actions']}
        rows={team.data.members.map(member => ({id: member.user_id, cells: [
          <>{member.name || member.email || 'Team member'}{member.name && <><br /><small>{member.email}</small></>}</>, roleName(member.role), accessName(member.status),
          member.role === 'dispatcher' ? member.carrier_ids.map(id => names.get(id) || 'Carrier unavailable').join(', ') || 'None' : '—',
          dateLabel(member.created_at),
          member.role === 'owner' ? <span className="muted">Protected owner</span> : scope.role === 'owner' ? <div className="finance-actions">
            <button className="button" type="button" onClick={() => setPending({kind: 'member', member})}>Edit access</button>
            {member.role === 'dispatcher' && member.status === 'active' && <button className="button" type="button"
              disabled={!carriers.data?.length} onClick={() => setPending({kind: 'assignment', member})}>Manage assignments</button>}
          </div> : '—',
        ]}))} empty="No team members found."/> : <FinanceStatus error={team.error} waiting="Loading team members…"/>}
    </section>
    {team.data && <>
      <section className="card finance-stack"><h2>Pending invitations</h2>
        <FinanceTable columns={['Email', 'Role', 'Expires', 'Action']} rows={team.data.invites.map(invite =>
          ({id: invite.id, cells: [invite.email, roleName(invite.role), dateLabel(invite.expires_at),
            scope.role === 'owner' ? <button className="button danger" type="button" onClick={() => setPending({kind: 'revoke', invite})}>Revoke</button> : '—']}),
        )} empty="No pending invitations."/></section>
      <section className="card finance-stack"><h2>Recent access changes</h2>
        <FinanceTable columns={['Activity', 'Team member', 'Date']} rows={team.data.events.map((event, index) =>
          ({id: String(index), cells: [actions[event.action] || 'Agency access changed', actorNames.get(event.actor_id) || '—', dateLabel(event.created_at)]}),
        )} empty="No access changes yet."/></section>
    </>}
    <RoleGuide/>
    {pending && <TeamDialog context={pending} scope={scope} carriers={carriers.data || []} onClose={() => setPending(undefined)}
      onSaved={message => {
        if (pending.kind !== 'invite' && pending.kind !== 'employee') setPending(undefined)
        setNotice(message)
        setRevision(value => value + 1)
      }}/>}
  </div>
}

export function FinanceSettings({scope, session, refresh}: {
  scope: FinanceScope; session: Session; refresh: () => Promise<void>
}) {
  const lifetime = useFinanceLifetime()
  const agency = session.agencies.find(row => row.id === scope.agency)
  const membership = session.memberships.find(row => (row.id ?? row.agency_id) === scope.agency)
  const [busy, setBusy] = useState(false)
  const [notice, setNotice] = useState<{error?: boolean; text: string}>()
  const [name, setName] = useState(agency?.name || '')
  const statusNames: Record<string, string> = {legacy: 'Active', active: 'Active', trial: 'Trial', cancelled: 'Canceled', none: 'Unavailable'}

  async function save(event: FormEvent<HTMLFormElement>, action: 'agency' | 'join') {
    event.preventDefault()
    if (busy) return
    const fields = new FormData(event.currentTarget)
    const signal = lifetime.current?.signal
    const options = {token: scope.token, agency: scope.agency, signal}
    setNotice(undefined)
    setBusy(true)
    try {
      if (action === 'agency') {
        const clean = name.trim()
        if (clean.length < 2) throw new Error('Enter an agency name of at least two characters.')
        const result = await api<{name: string}>('/api/cloud/settings/agency', {...options, method: 'PATCH', body: {name: clean}})
        if (!signal?.aborted) setName(result.name || clean)
      } else {
        const code = String(fields.get('code') || '').trim().toLowerCase()
        if (!/^[0-9a-f]{64}$/.test(code)) throw new Error('Check the invitation code shared by the agency owner.')
        await api('/api/cloud/onboarding/accept', {...options, method: 'POST', body: {code}})
      }
      if (signal?.aborted) return
      try {
        await refresh()
        if (!signal?.aborted) setNotice({text: action === 'agency' ? 'Agency name saved.' : 'Agency joined. Select it from the workspace switcher.'})
      } catch {
        if (!signal?.aborted) setNotice({error: true, text: 'The change was saved. Refresh your workspace to see it.'})
      }
    } catch (error) {
      if (!signal?.aborted) setNotice({error: true, text: messageOf(error)})
    } finally {
      if (!signal?.aborted) setBusy(false)
    }
  }

  return <div className="finance-stack">
    {notice && <p role={notice.error ? 'alert' : 'status'} className={notice.error ? 'error' : undefined}>{notice.text}</p>}
    <div className="finance-settings">
      <section className="card finance-stack"><h2>Company profile</h2>{scope.role === 'owner'
        ? <form className="fields finance-fields" onSubmit={event => void save(event, 'agency')}>
          <label>Agency name<input required minLength={2} maxLength={120} value={name} disabled={busy}
            onChange={event => setName(event.target.value)}/></label>
          <button type="submit" className="button primary" disabled={busy}>Save name</button>
        </form> : <p>{agency?.name || 'Agency'}</p>}</section>
      <section className="card finance-stack"><h2>My account</h2>
        <dl className="finance-role-list"><div><dt>Email</dt><dd>{session.email || '—'}</dd></div>
          <div><dt>Agency role</dt><dd>{roleName(scope.role)}</dd></div></dl>
      </section>
      <section className="card finance-stack"><h2>Workspace access</h2>
        <p className="muted">Supabase verifies email and manages sign-in and recovery.</p>
        {['owner','manager'].includes(scope.role) && <div className="actions">
          <Link className="button" to="/team">Manage team</Link><Link className="button" to="/carriers">Manage carrier access</Link>
        </div>}
      </section>
      {membership?.subscription_status && <section className="card finance-stack"><h2>Subscription &amp; billing</h2>
        <dl className="finance-role-list"><div><dt>Plan</dt><dd>{membership.plan_name || 'Current plan'}</dd></div>
          <div><dt>Status</dt><dd><StatusBadge status={membership.subscription_status}>{statusNames[membership.subscription_status] || 'Unavailable'}</StatusBadge></dd></div>
          {membership.access_until && <div><dt>Access through</dt><dd>{dateLabel(membership.access_until)}</dd></div>}
        </dl></section>}
      <section className="card finance-stack"><h2>Join another agency</h2><p className="muted">Use the one-time invitation shared by an agency owner.</p>
        <form className="fields finance-fields" onSubmit={event => void save(event, 'join')}>
          <label>Invitation code<input name="code" required maxLength={64} autoComplete="off" spellCheck={false} disabled={busy}/></label>
          <button className="button" type="submit" disabled={busy}>Join agency</button>
        </form></section>
    </div>
    <RoleGuide/>
  </div>
}
