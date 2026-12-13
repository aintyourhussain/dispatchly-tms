import { useCallback, useState } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { Plus } from 'lucide-react'
import { Metric, PageHeader, StatusBadge, SuccessToast } from './ArcticUI'
import { amountPattern, carrierName, dateLabel, decimalCents, Dialog, display, editor, Form, Input, money, Select, Table, useMutation, useOpsRequest, useRecords, value } from './ops-core'
import type { Broker, Carrier, Fleet, RequestData, Scope } from './ops-core'

export type DirectoryPage = 'carriers' | 'brokers' | 'trucks' | 'drivers'
type Item = Carrier | Broker | Fleet
const names = { carriers: 'Fleet & carriers', brokers: 'Brokers', trucks: 'Fleet Management', drivers: 'Drivers' }
const singular = { carriers: 'carrier', brokers: 'broker', trucks: 'truck', drivers: 'driver' }
type Active = { kind: 'edit' | 'add'; item?: Item } | { kind: 'delete' | 'access' | 'details'; item: Carrier }

function CarrierFields({ carrier }: { carrier?: Carrier }) {
  const [type, setType] = useState(carrier?.fee_type ?? 'percentage')
  return <>
    {!carrier && <>
      <Input name="legal_name" label="Carrier legal name" required min={2} max={160} />
      <Input name="usdot" label="USDOT number" max={25} />
      <Input name="mc" label="MC number" max={25} />
    </>}
    <label>Pricing method<select name="fee_type" value={type} onChange={e => setType(e.target.value as Carrier['fee_type'])}>
      <option value="percentage">Percentage of gross freight</option><option value="flat">Flat weekly fee</option>
    </select></label>
    {type === 'percentage'
      ? <Input key="percentage" name="charge" label="Dispatch fee (%)" initial={carrier?.fee_type === type ? carrier.fee_bps / 100 : 6}
        required pattern={amountPattern} max={7} />
      : <Input key="flat" name="charge" label="Weekly fee (USD)" initial={carrier?.fee_type === type ? carrier.weekly_fee_cents / 100 : ''}
        required pattern={amountPattern} max={10} />}
  </>
}

function DirectoryForm({ page, item, carriers, request, close, changed }: {
  page: DirectoryPage; item?: Item; carriers: Carrier[]; request: RequestData; close: () => void; changed: (msg: string) => void
}) {
  const mutation = useMutation()
  const initial = item as (Broker & Fleet) | undefined
  const id = item && ('carrier_id' in item && page === 'carriers' ? item.carrier_id : 'id' in item ? item.id : '')
  const activeCarriers = carriers.filter(c => c.status === 'active').map(c => [c.carrier_id, carrierName(c)] as [string,string])
  const fleet = page === 'trucks' || page === 'drivers'
  const title = item ? page === 'carriers' ? 'Edit carrier pricing' : 'Edit ' + singular[page] : 'Add ' + singular[page]
  function save(form: FormData) {
    void mutation.run(async signal => {
      const optional = (name: string) => value(form, name) || null
      let body: Record<string, string | number | null>
      if (page === 'carriers') {
        const fee_type = value(form, 'fee_type')
        const charge = decimalCents(value(form, 'charge'))
        if (charge <= 0 || charge > (fee_type === 'percentage' ? 2500 : 10_000_000)) {
          throw new Error(fee_type === 'percentage' ? 'Enter a percentage from 0.01% to 25%.' : 'Enter a weekly fee from $0.01 to $100,000.')
        }
        body = { fee_type, fee_bps: fee_type === 'percentage' ? charge : 0, weekly_fee_cents: fee_type === 'flat' ? charge : 0 }
        if (!item) body = { ...body, legal_name: value(form, 'legal_name'), mc: optional('mc'), usdot: optional('usdot') }
      } else if (page === 'brokers') {
        body = { name: value(form, 'name'), mc: optional('mc'), email: optional('email'), phone: optional('phone') }
      } else {
        body = page === 'trucks' ? { unit_number: value(form, 'unit_number'), equipment: value(form, 'equipment') }
          : { name: value(form, 'name'), phone: optional('phone') }
        if (item) body.status = value(form, 'status')
        else body.carrier_id = value(form, 'carrier_id')
      }
      await request('/' + page + (id ? '/' + id : '') + (id && page === 'carriers' ? '/terms' : ''), {
        method: item ? 'PATCH' : 'POST', body, signal,
      })
    }, () => changed(item ? 'Changes saved.' : 'New ' + singular[page] + ' added.'))
  }
  return <Dialog title={title} onClose={close} busy={mutation.busy}>
    <Form onSubmit={save} busy={mutation.busy} error={mutation.error} label={item ? 'Save changes' : 'Add ' + singular[page]}>
      {page === 'carriers' && <CarrierFields carrier={item as Carrier | undefined} />}
      {page === 'brokers' && <>
        <Input name="name" label="Broker name" initial={initial?.name} min={2} max={160} required />
        <Input name="mc" label="MC number" initial={initial?.mc} max={25} />
        <Input name="email" label="Email" type="email" initial={initial?.email} max={254} />
        <Input name="phone" label="Phone" type="tel" initial={initial?.phone} max={40} />
      </>}
      {fleet && <>
        {!item && <Select name="carrier_id" label="Carrier" options={activeCarriers} />}
        {page === 'trucks' ? <>
          <Input name="unit_number" label="Unit number" initial={initial?.unit_number} required max={40} />
          <Input name="equipment" label="Equipment type" initial={initial?.equipment} required min={2} max={100} />
        </> : <>
          <Input name="name" label="Driver name" initial={initial?.name} required min={2} max={160} />
          <Input name="phone" label="Phone" type="tel" initial={initial?.phone} max={40} />
        </>}
        {item && <Select name="status" label="Status" initial={initial?.status} options={['active','inactive'].map(s => [s, display(s)])} />}
      </>}
    </Form>
  </Dialog>
}

type Access = {
  accounts: { user_id: string; email: string; status: string; granted_at: string; revoked_at: string | null }[]
  history: { action: string; email: string; at: string }[]
}

function MobileAccess({ carrier, request, close }: { carrier: Carrier; request: RequestData; close: () => void }) {
  const path = '/carriers/' + carrier.carrier_id + '/app-access'
  const read = useRecords(useCallback(signal => request<Access>(path, { signal }), [path, request]))
  const action = useMutation()
  const [notice, setNotice] = useState('')
  return <Dialog title="Mobile App Access" onClose={close} busy={action.busy}>
    <p className="muted">Manage which people can view {carrierName(carrier)}’s loads and invoices in Dispatchly Carrier.</p>
    {read.loading && <p role="status">Loading mobile access…</p>}
    {read.error && <p role="alert">{read.error} <button className="button" onClick={read.reload}>Try again</button></p>}
    {notice && <p role="status">{notice}</p>}
    <Form onSubmit={fields => {
      const email = value(fields,'email')
      if (window.confirm('Grant mobile access to ' + email + '?')) {
        void action.run(signal => request(path, { method:'POST', body:{ email }, signal }), () => {
          setNotice('Mobile access granted.'); read.reload()
        })
      }
    }} label="Grant access" busy={action.busy} error={action.error} blocked={!read.data || read.loading}>
      <Input name="email" label="Verified carrier email" type="email" required max={254} />
    </Form>
    <h3>Linked accounts</h3>
    {read.data?.accounts.length ? <ul className="ops-list">{read.data.accounts.map(account => <li key={account.user_id}>
      <span><strong>{account.email}</strong><br/><small>{display(account.status)} · {dateLabel(account.revoked_at || account.granted_at)}</small></span>
      {account.status !== 'revoked' && <button type="button" className="button danger" disabled={action.busy || read.loading}
        aria-label={'Revoke access for ' + account.email} onClick={() => {
          if (window.confirm('Revoke mobile access for ' + account.email + '?')) {
            void action.run(signal => request(path + '/' + account.user_id, { method:'DELETE', signal }), () => {
              setNotice('Mobile access revoked.'); read.reload()
            })
          }
        }}>Revoke access</button>}
    </li>)}</ul> : <p className="muted">No linked accounts.</p>}
    <h3>Access history</h3>
    {read.data?.history.length ? <ul className="ops-list">{read.data.history.map((event,i) =>
      <li key={event.at + '-' + i}>{event.action === 'granted' ? 'Access granted' : 'Access revoked'} · {event.email} · {dateLabel(event.at)}</li>
    )}</ul> : <p className="muted">No access changes yet.</p>}
  </Dialog>
}

function DeleteCarrier({ carrier, request, close, changed }: { carrier: Carrier; request: RequestData; close: () => void; changed: (msg: string) => void }) {
  const action = useMutation()
  return <Dialog title="Delete carrier?" onClose={close} busy={action.busy}>
    <p>Remove <strong>{carrierName(carrier)}</strong> from this agency? Carriers with linked records cannot be deleted.</p>
    {action.error && <p role="alert" className="error">{action.error}</p>}
    <button type="button" className="button danger" disabled={action.busy} onClick={() => {
      void action.run(signal => request('/carriers/' + carrier.carrier_id, { method:'DELETE', signal }), () => changed('Carrier deleted.'))
    }}>{action.busy ? 'Deleting…' : 'Delete carrier'}</button>
  </Dialog>
}

export function Directory({ page, scope }: { page: DirectoryPage; scope: Scope }) {
  const [params] = useSearchParams()
  const request = useOpsRequest(scope)
  const records = useRecords(useCallback(async signal => {
    const [rows, carriers] = await Promise.all([
      request<Item[]>('/' + page, { signal }),
      page === 'trucks' || page === 'drivers' ? request<Carrier[]>('/carriers', { signal }) : Promise.resolve([]),
    ])
    return { rows, carriers }
  }, [page, request]))
  const fleetTotals = useRecords(useCallback(signal => page === 'carriers'
    ? request<{active_trucks: number; active_carriers: number}>('/dashboard', {signal}) : Promise.resolve(undefined), [page, request]))
  const [search, setSearch] = useState(params.get('search') || '')
  const [filter, setFilter] = useState('')
  const [carrierFilter, setCarrierFilter] = useState(params.get('carrier') || '')
  const [active, setActive] = useState<Active | null>(null)
  const [notice, setNotice] = useState('')
  const canEdit = editor(scope.role)
  const carriers = records.data?.carriers || []
  const blocked = (page === 'trucks' || page === 'drivers') && !carriers.some(c => c.status === 'active')
  const carrier = (id: string) => carrierName(carriers.find(c => c.carrier_id === id))
  function changed(msg: string) { setNotice(msg); setActive(null); records.reload() }
  const rows = (records.data?.rows || []).filter(row => {
    if (filter && (!('status' in row) || row.status !== filter)) return false
    if (carrierFilter && (!('carrier_id' in row) || row.carrier_id !== carrierFilter)) return false
    const values = 'fee_type' in row ? [row.carrier?.legal_name, row.carrier?.usdot, row.carrier?.mc]
      : 'status' in row ? [row.unit_number, row.name, row.phone, row.equipment, carrier(row.carrier_id)]
      : [row.name, row.mc, row.email, row.phone]
    return values.some(val => val?.toLowerCase().includes(search.trim().toLowerCase()))
  })
  const edit = (item: Item) => <button type="button" className="button" onClick={() => setActive({kind:'edit', item})}>{page === 'carriers' ? 'Edit pricing' : 'Edit'}</button>
  return <>
    <PageHeader title={names[page]} description={{
      carriers:'Manage your carrier relationships, pricing, and mobile access.', brokers:'Keep broker contact and authority details up to date.',
      trucks:'Register equipment and manage truck availability.', drivers:'Manage driver information and availability.',
    }[page]} actions={<>
      {page === 'carriers' && <><Link className="button" to="/trucks">Trucks</Link><Link className="button" to="/drivers">Drivers</Link></>}
      {canEdit && <button type="button" className="button primary" onClick={() => setActive({kind:'add'})}
        disabled={!records.data || blocked}><Plus size={16} aria-hidden="true" />Add {singular[page]}</button>}
    </>} />
    {notice && <SuccessToast onDismiss={() => setNotice('')}>{notice}</SuccessToast>}
    {records.loading && !records.data && <div className="skeleton-stack" role="status" aria-label={'Loading ' + names[page].toLowerCase()}><span /><span /></div>}
    {records.error && <p role="alert" className="feedback error">{records.error} <button className="button" onClick={records.reload}>Try again</button></p>}
    {records.data && <>
      {page === 'carriers' && <div className="metric-grid directory-metrics">
        <div className="card"><Metric label="Active carriers" value={fleetTotals.data?.active_carriers ?? '—'} /></div>
        <Link className="card metric" to="/trucks"><Metric label="Active trucks" value={fleetTotals.data?.active_trucks ?? '—'} /></Link>
        <div className="card"><Metric label="Insurance documents due" value="—" detail="Expiration tracking unavailable" /></div>
        <div className="card"><Metric label="Equipment utilization" value="—" detail="Equipment activity unavailable" /></div>
      </div>}
      {fleetTotals.error && <p className="feedback" role="status">Fleet totals unavailable. <button className="button" onClick={fleetTotals.reload}>Retry totals</button></p>}
      {blocked && canEdit && <p className="muted">Add an active carrier before registering a {singular[page]}.</p>}
      <div className="ops-filters"><label className="ops-search">Search {names[page].toLowerCase()}<input type="search" value={search} onChange={e => setSearch(e.target.value)} /></label>
        {page !== 'brokers' && <label>Status<select value={filter} onChange={e => setFilter(e.target.value)}>
          <option value="">All statuses</option><option value="active">Active</option><option value="inactive">Inactive</option>
        </select></label>}
        {(page === 'trucks' || page === 'drivers') && <label>Carrier<select value={carrierFilter} onChange={e => setCarrierFilter(e.target.value)}>
          <option value="">All carriers</option>{carriers.map(item => <option key={item.carrier_id} value={item.carrier_id}>{carrierName(item)}</option>)}
        </select></label>}
      </div>
      <p className="ops-result-count" role="status">{rows.length} of {records.data.rows.length} records in the current list</p>
      {page === 'carriers' ? <Table title="Carrier directory" key={JSON.stringify([search, filter])} rows={rows as Carrier[]} rowId={c => c.carrier_id} empty="No carriers found." columns={[
        {label:'Carrier',render:c => <button type="button" className="ops-link" onClick={() => setActive({kind:'details',item:c})}>{carrierName(c)}</button>,sort:carrierName}, {label:'USDOT',render:c => c.carrier?.usdot || '—'},
        {label:'MC',render:c => c.carrier?.mc || '—'},
        {label:'Pricing',render:c => c.fee_type === 'percentage' ? c.fee_bps / 100 + '%' : money(c.weekly_fee_cents) + ' / week'},
        {label:'Status',render:c => <StatusBadge status={c.status}>{display(c.status)}</StatusBadge>},
        ...(canEdit ? [{label:'Actions',render:(c:Carrier) => <div className="ops-actions">{edit(c)}
          <button type="button" className="button" onClick={() => setActive({kind:'access',item:c})}>Mobile App Access</button>
          <button type="button" className="button danger" onClick={() => setActive({kind:'delete',item:c})}>Delete</button></div>}] : []),
      ]} /> : page === 'brokers' ? <Table key={search} rows={rows as Broker[]} rowId={row => row.id} empty="No brokers found." columns={[
        {label:'Broker',render:b => b.name,sort:b => b.name}, {label:'MC',render:b => b.mc || '—'},
        {label:'Email',render:b => b.email || '—'}, {label:'Phone',render:b => b.phone || '—'},
        ...(canEdit ? [{label:'Actions',render:edit}] : []),
      ]} /> : <Table key={JSON.stringify([search,filter,carrierFilter])} rows={rows as Fleet[]} rowId={row => row.id} empty={page === 'drivers' ? 'No drivers found.' : 'No trucks found.'} columns={[
        {label:page === 'trucks' ? 'Unit number' : 'Driver',render:f => f.unit_number || f.name,sort:f => f.unit_number || f.name || ''},
        {label:'Carrier',render:f => carrier(f.carrier_id)}, {label:page === 'trucks' ? 'Equipment' : 'Phone',render:f => f.equipment || f.phone || '—'},
        {label:'Status',render:f => <StatusBadge status={f.status}>{display(f.status)}</StatusBadge>}, ...(canEdit ? [{label:'Actions',render:edit}] : []),
      ]} />}
    </>}
    {active?.kind === 'details' && <Dialog className="detail-drawer" title={carrierName(active.item)} onClose={() => setActive(null)}>
      <h3>Carrier overview</h3>
      <div className="fields record-facts"><p><strong>Authority</strong><br />MC {active.item.carrier?.mc || '—'}<br />USDOT {active.item.carrier?.usdot || '—'}</p>
        <p><strong>Dispatch fee</strong><br />{active.item.fee_type === 'percentage' ? active.item.fee_bps / 100 + '%' : money(active.item.weekly_fee_cents) + ' / week'}</p>
        <p><strong>Status</strong><br /><StatusBadge status={active.item.status}>{display(active.item.status)}</StatusBadge></p></div>
      <div className="ops-actions">
        <Link className="button" to={'/loads?carrier=' + encodeURIComponent(active.item.carrier_id)}>Loads</Link>
        <Link className="button" to={'/trucks?carrier=' + encodeURIComponent(active.item.carrier_id)}>Fleet</Link>
        <Link className="button" to={'/drivers?carrier=' + encodeURIComponent(active.item.carrier_id)}>Drivers</Link>
        {['owner','manager','accountant'].includes(scope.role) && <Link className="button" to={'/billing?carrier=' + encodeURIComponent(active.item.carrier_id)}>Billing</Link>}
        {canEdit && <button type="button" className="button" onClick={() => setActive({kind:'access',item:active.item})}>Mobile App Access</button>}
      </div>
    </Dialog>}
    {active && active.kind !== 'details' && canEdit && (active.kind === 'access' ? <MobileAccess carrier={active.item} request={request} close={() => setActive(null)} />
      : active.kind === 'delete' ? <DeleteCarrier carrier={active.item} request={request} close={() => setActive(null)} changed={changed} />
      : <DirectoryForm page={page} item={active.item} carriers={carriers} request={request} close={() => setActive(null)} changed={changed} />)}
  </>
}
