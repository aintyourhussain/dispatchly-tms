import { useEffect, useId, useState } from 'react'
import { api, ApiError } from './api'
import { amountPattern, carrierName, decimalCents, Dialog, Form, useMutation } from './ops-core'
import type { Broker, Carrier, Load, RequestData } from './ops-core'

const fileTypes = ['application/pdf', 'image/jpeg', 'image/png']
export const maxDocumentBytes = 6 * 1024 * 1024
type Draft = {
  carrier_id: string; broker_id: string; load_number: string; origin: string; destination: string
  pickup_date: string; delivery_date: string; gross_usd: string
}
type RateFields = Record<string, string | null | undefined>
type Extraction = { fields: RateFields; warnings: string[]; additional_stops?: RateFields[]; review_required: boolean }
type NewBroker = { name: string; mc: string; email: string; phone: string }
const emptyDraft: Draft = { carrier_id:'',broker_id:'',load_number:'',origin:'',destination:'',pickup_date:'',delivery_date:'',gross_usd:'' }
const trimText = (entry?: string | null) => String(entry || '').toLowerCase().replace(/[^a-z0-9]/g, '')
const digits = (entry?: string | null) => String(entry || '').replace(/\D/g, '')
function brokerMatches(brokers: Broker[], fields: RateFields) {
  const mc = digits(fields.broker_mc)
  const name = trimText(fields.broker_legal_name || fields.broker_name)
  const authority = mc ? brokers.filter(row => digits(row.mc) === mc) : []
  if (authority.length) return authority
  if (!name) return []
  return brokers.filter(row => trimText(row.name) === name && (!mc || !digits(row.mc)))
}
function carrierMatch(carriers: Carrier[], fields: RateFields) {
  const mc = digits(fields.carrier_mc)
  const name = trimText(fields.carrier_name)
  const authority = mc ? carriers.filter(row => digits(row.carrier?.mc) === mc) : []
  if (authority.length === 1) return authority[0].carrier_id
  const pool = authority.length > 1 ? authority : carriers
  const names = name ? pool.filter(row => trimText(row.carrier?.legal_name) === name) : []
  return names.length === 1 ? names[0].carrier_id : ''
}

function City({ label, value, onChange }: { label: string; value: string; onChange: (value: string) => void }) {
  const list = useId()
  const [options, setOptions] = useState<string[]>([])
  useEffect(() => {
    const request = new AbortController()
    if (value.trim().length<2) return
    const timer = window.setTimeout(() => {
      api<{results:{label:string}[]}>('/api/cities?q=' + encodeURIComponent(value.trim().slice(0,80)), {signal:request.signal})
        .then(result => {
          if (!request.signal.aborted) setOptions(Array.isArray(result.results) ? result.results.map(row => row.label) : [])
        }).catch(() => { if (!request.signal.aborted) setOptions([]) })
    }, 210)
    return () => { window.clearTimeout(timer); request.abort() }
  }, [value])
  return <label>{label}<input list={list} value={value} onChange={e => { setOptions([]);onChange(e.target.value) }}
    minLength={2} maxLength={200} required autoComplete="off" />
    <datalist id={list}>{options.map(label => <option key={label} value={label} />)}</datalist></label>
}

export function LoadEditor({ mode, load, carriers, brokers, request, close, changed }: {
  mode:'manual'|'import'|'edit'; load?:Load; carriers:Carrier[]; brokers:Broker[]; request:RequestData;
  close:()=>void; changed:(text:string)=>void
}) {
  const [draft, setDraft] = useState<Draft>(load ? {...emptyDraft, carrier_id:load.carrier_id,broker_id:load.broker_id,
    load_number:load.load_number,origin:load.origin,destination:load.destination,pickup_date:load.pickup_date,
    delivery_date:load.delivery_date,gross_usd:(load.gross_cents/100).toFixed(2)} : emptyDraft)
  const [file, setFile] = useState<File>()
  const [preview, setPreview] = useState('')
  const [consent, setConsent] = useState(false)
  const [reviewed, setReviewed] = useState(false)
  const [details, setDetails] = useState<Extraction>()
  const [brokerConflict, setBrokerConflict] = useState(false)
  const [newBroker, setNewBroker] = useState<NewBroker>()
  const [warnings, setWarnings] = useState<string[]>([])
  const save = useMutation()
  const extract = useMutation()
  const activeCarriers = carriers.filter(c => c.status === 'active')
  const extracted = Boolean(details)
  const multipleStops = Boolean(details?.additional_stops?.length)
  const update = (key:keyof Draft, value:string) => {
    setDraft(current => ({...current,[key]:value}))
    if(extracted) setReviewed(false)
  }
  useEffect(() => {
    if (!file || !fileTypes.includes(file.type) || file.size>maxDocumentBytes) return
    const url = URL.createObjectURL(file)
    setPreview(url)
    return () => URL.revokeObjectURL(url)
  }, [file])
  function importFields() {
    if (!file || !consent) return
    void extract.run(async signal => {
      if (!fileTypes.includes(file.type) || !file.size || file.size>maxDocumentBytes) throw new Error('Select a PDF, JPEG, or PNG of up to 6 MB.')
      let result: Extraction
      try {
        result = await request('/rate-confirmation/extract', {method:'POST',body:file,signal,headers:{
          'Content-Type':file.type,'X-AI-Consent':'yes',
        }})
      } catch (error) {
        if (error instanceof ApiError && error.status===502) {
          throw new Error('The AI response could not be verified. Try a clearer or shorter document, or enter the load manually.')
        }
        if (error instanceof ApiError && error.status===503) {
          const code = error.detail && typeof error.detail === 'object' && 'code' in error.detail ? error.detail.code : null
          throw new Error(code === 'ai_groq_setup_incomplete' ? 'Groq is not configured. Ask your administrator or enter the load manually.'
            : code === 'ai_openai_setup_incomplete' || code === 'ai_provider_setup_incomplete' ? 'AI extraction is not configured. Ask your administrator or enter the load manually.'
            : code === 'ai_credentials_rejected' ? 'The AI provider rejected the server credentials. Ask your administrator or enter the load manually.'
              : 'AI-assisted import is unavailable. You can enter the load details manually.')
        }
        throw error
      }
      if (signal.aborted) return
      if (!result.fields || result.review_required!==true) throw new Error('Review could not be completed. Enter the load details manually.')
      const fields = result.fields
      const carrier_id = carrierMatch(activeCarriers, fields)
      const matches = brokerMatches(brokers, fields)
      const broker_id = matches.length === 1 ? matches[0].id : ''
      const newDraft = {carrier_id,broker_id,load_number:fields.load_number||'',origin:fields.origin||'',destination:fields.destination||'',
        pickup_date:fields.pickup_date||'',delivery_date:fields.delivery_date||'',gross_usd:fields.gross_usd||''}
      setDraft(newDraft)
      setWarnings([...(Array.isArray(result.warnings) ? result.warnings : []),
        ...(!carrier_id ? ['Choose a carrier from your directory.'] : []),
        ...(matches.length > 1 ? ['Multiple records match this broker. Resolve the duplicate agency records before importing.'] : [])])
      setDetails(result)
      setBrokerConflict(matches.length > 1)
      setNewBroker(matches.length === 0 ? {name:fields.broker_legal_name || fields.broker_name || '',
        mc:fields.broker_mc || '',email:fields.broker_email || '',phone:fields.broker_phone || ''} : undefined)
      setReviewed(false)
    })
  }
  function submit() {
    if ((mode === 'import' && (!file || !reviewed || !extracted || brokerConflict)) || multipleStops) return
    void save.run(async signal => {
      if (draft.delivery_date<draft.pickup_date) throw new Error('Delivery cannot be before pickup.')
      const {gross_usd,...fields} = draft
      const body = {...fields, load_number:fields.load_number.trim(), origin:fields.origin.trim(), destination:fields.destination.trim(),
        gross_cents:decimalCents(gross_usd)}
      if (mode === 'import' && file) {
        const form = new FormData()
        form.set('draft', JSON.stringify({...body, broker_id:newBroker ? null : body.broker_id, new_broker:newBroker, reviewed:true}))
        form.set('document', file)
        try {
          await request('/loads/import-with-document', {method:'POST',body:form,signal})
        } catch (error) {
          if (error instanceof ApiError && error.status === 503 && error.detail && typeof error.detail === 'object' &&
              'code' in error.detail && error.detail.code === 'rate_confirmation_storage_setup_incomplete') {
            throw new Error('Rate confirmation storage needs a database setup update. Contact your administrator.')
          }
          throw error
        }
      } else {
        await request('/loads' + (load ? '/' + load.id : ''), {method:load?'PATCH':'POST',body,signal})
      }
    }, () => changed(load?'Load updated.':'Load created.'))
  }
  const label = mode==='edit'?'Edit load':mode==='import'?'Import rate confirmation with AI':'Create load manually'
  const busy = save.busy || extract.busy
  const selectedBroker = brokers.find(row => row.id === draft.broker_id)
  const reportedBroker = details?.fields.broker_legal_name || details?.fields.broker_name
  return <Dialog title={label} onClose={close} busy={busy}>
    {mode==='import' && <section className="card ops-panel">
      <h3>1. Upload and analyze</h3><p>Import shipment details from a PDF or image. Review every field before you save.</p>
      <div className="fields">
        <label>Rate confirmation<input type="file" accept=".pdf,.jpg,.jpeg,.png" disabled={busy}
          onChange={e => {
            setPreview('');setFile(e.target.files?.[0]);setConsent(false);setReviewed(false)
            setDetails(undefined);setNewBroker(undefined);setBrokerConflict(false);setWarnings([]);setDraft(emptyDraft)
          }} /></label>
        {preview && (file?.type.startsWith('image/') ? <img src={preview} alt="Rate confirmation preview" style={{maxWidth:'100%',maxHeight:220}} />
          : <a href={preview} target="_blank" rel="noreferrer">Preview selected document</a>)}
      </div>
      <label className="ops-check"><input type="checkbox" checked={consent} disabled={busy} onChange={e=>setConsent(e.target.checked)} />
        I authorize sending this document to the AI extraction service.</label>
      <button type="button" className="button" onClick={importFields} disabled={busy || !consent || !file}>
        {extract.busy?'Extracting details…':'Extract details'}</button>
      {extract.error && <p role="alert" className="error">{extract.error}</p>}
      {warnings.length>0 && <ul className="muted">{warnings.map((warning,i) => <li key={i}>{warning}</li>)}</ul>}
    </section>}
    {details && <section className="card ops-panel">
      <h3>2. Review the extracted information</h3>
      <p className="muted">The editable fields below are saved to the load. Other extracted fields are shown for review.</p>
      <details><summary>Document information</summary><dl className="record-facts fields">
        {Object.entries(details.fields).filter(([, value]) => value != null).map(([field, value]) =>
          <div key={field}><dt>{field.replaceAll('_',' ')}</dt><dd>{value}</dd></div>)}
      </dl></details>
      {details.additional_stops?.map((stop, i) => <p key={i}><strong>Additional stop {i + 1}</strong> {Object.values(stop).filter(Boolean).join(' · ')}</p>)}
    </section>}
    <Form onSubmit={submit} busy={busy} error={save.error} blocked={(mode === 'import' && (!extracted || !reviewed || brokerConflict)) || multipleStops} label={load?'Save changes':'Create load'}>
      <fieldset className="form-section"><legend>Shipment and parties</legend><div className="fields">
      <label>Load number<input value={draft.load_number} required maxLength={60} onChange={e=>update('load_number',e.target.value)} /></label>
      <label>Carrier<select value={draft.carrier_id} onChange={e=>update('carrier_id',e.target.value)} required>
        <option value="">Choose carrier</option>{activeCarriers.map(c=><option key={c.carrier_id} value={c.carrier_id}>{carrierName(c)}</option>)}</select></label>
      {mode !== 'import' && <label>Broker<select value={draft.broker_id} onChange={e=>update('broker_id',e.target.value)} required>
        <option value="">Choose broker</option>{brokers.map(b=><option key={b.id} value={b.id}>{b.name}</option>)}</select></label>}
      <label>Gross freight (USD)<input value={draft.gross_usd} onChange={e=>update('gross_usd',e.target.value)}
        required inputMode="decimal" pattern={amountPattern} /></label>
      </div></fieldset>
      {details && <fieldset className="form-section">
        <legend>3. Confirm the agency broker</legend>
        {reportedBroker && <p>Document broker <strong>{reportedBroker}</strong></p>}
        {selectedBroker && !newBroker && <p>Agency broker <strong>{selectedBroker.name}</strong> · MC {selectedBroker.mc || '—'} · {selectedBroker.email || '—'} · {selectedBroker.phone || '—'}</p>}
        {newBroker && <>
          <p className="feedback">This broker will be added to your agency directory when you save the load and confirmation.</p>
          <div className="fields">{Object.entries(newBroker).map(([field, value]) => <label key={field}>
            {{name:'Broker name',mc:'Broker MC',email:'Broker email',phone:'Broker phone'}[field]}
            <input required={field === 'name'} type={field === 'email' ? 'email' : 'text'} value={value}
              maxLength={{name:160,mc:25,email:254,phone:40}[field]}
              onChange={event => {setNewBroker({...newBroker,[field]:event.target.value});setReviewed(false)}} />
          </label>)}</div>
        </>}
      </fieldset>}
      <fieldset className="form-section"><legend>Pickup and delivery</legend><div className="fields">
      <City label="Pickup location" value={draft.origin} onChange={text=>update('origin',text)} />
      <City label="Delivery location" value={draft.destination} onChange={text=>update('destination',text)} />
      <label>Pickup date<input type="date" value={draft.pickup_date} required onChange={e=>update('pickup_date',e.target.value)} /></label>
      <label>Delivery date<input type="date" value={draft.delivery_date} min={draft.pickup_date} required onChange={e=>update('delivery_date',e.target.value)} /></label>
      </div></fieldset>
      {extracted && <label className="ops-check"><input type="checkbox" checked={reviewed} onChange={e=>setReviewed(e.target.checked)} />
        I reviewed the imported details against the original document.</label>}
    </Form>
  </Dialog>
}
