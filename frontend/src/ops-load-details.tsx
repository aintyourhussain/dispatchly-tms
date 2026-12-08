import { useCallback, useEffect, useState } from 'react'
import { ApiError } from './api'
import { EmptyState, StatusBadge } from './ArcticUI'
import { dateLabel, Dialog, dispatcher, display, editor, Form, Select, useMutation, useRecords, value } from './ops-core'
import type { Fleet, Load, LoadStatus, RequestData, Scope } from './ops-core'
import { maxDocumentBytes } from './ops-load-editor'

export function allowedTargets(status: LoadStatus, role: string): LoadStatus[] {
  if (!dispatcher(role)) return []
  const normal: Record<LoadStatus, LoadStatus[]> = {
    booked:['dispatched'], dispatched:['picked_up'], picked_up:['in_transit','delivered'],
    in_transit:['delivered'], delivered:[], cancelled:[],
  }
  return [...normal[status], ...(editor(role) && ['booked','dispatched'].includes(status) ? ['cancelled' as const] : [])]
}

export function Assignment({ load, trucks, drivers, request, close, changed }: {
  load:Load; trucks:Fleet[]; drivers:Fleet[]; request:RequestData; close:()=>void; changed:(text:string)=>void
}) {
  const mutation=useMutation()
  const matching = (item:Fleet) => item.carrier_id===load.carrier_id && item.status==='active'
  const truckOptions = trucks.filter(matching).map(item => [item.id,[item.unit_number,item.equipment].filter(Boolean).join(' · ')] as [string,string])
  const driverOptions = drivers.filter(matching).map(item => [item.id,item.name || 'Driver'] as [string,string])
  const blocked = !truckOptions.length || !driverOptions.length
  return <Dialog title="Assign truck and driver" onClose={close} busy={mutation.busy}>
    <p className="muted">{load.load_number} · Choose active equipment and a driver from this load’s carrier.</p>
    {blocked && <p role="status">Register an active truck and driver for this carrier before assigning the load.</p>}
    <Form busy={mutation.busy} error={mutation.error} blocked={blocked} label="Save assignment" onSubmit={fields => {
      void mutation.run(signal => request('/loads/'+load.id+'/assignment', {
        method:'PUT',body:{truck_id:value(fields,'truck_id'),driver_id:value(fields,'driver_id')},signal,
      }), () => changed('Load assignment saved.'))
    }}>
      <Select name="truck_id" label="Truck" initial={load.truck_id} options={truckOptions} />
      <Select name="driver_id" label="Driver" initial={load.driver_id} options={driverOptions} />
    </Form>
  </Dialog>
}

export function StatusChange({ load, next, request, close, changed }: {
  load:Load; next:LoadStatus; request:RequestData; close:()=>void; changed:(text:string)=>void
}) {
  const mutation = useMutation()
  const cancelled = next==='cancelled'
  const missingAssignment = next==='dispatched' && (!load.truck_id || !load.driver_id)
  return <Dialog title={cancelled?'Cancel load':'Update load status'} onClose={close} busy={mutation.busy}>
    <p>{load.load_number} · <strong>{display(load.status)} → {display(next)}</strong></p>
    {missingAssignment && <p role="status">Assign an active truck and driver before dispatching.</p>}
    <Form busy={mutation.busy} error={mutation.error} blocked={missingAssignment} label={cancelled?'Confirm cancellation':'Confirm status change'}
      onSubmit={fields => void mutation.run(async signal => {
        const reason = value(fields,'reason')
        if (cancelled && reason.length<5) throw new Error('Enter a cancellation reason with at least five characters.')
        await request('/loads/'+load.id+'/status',{
          method:'PUT',body:{expected_status:load.status,next_status:next,reason:reason || null},signal,
        })
      }, () => changed(cancelled?'Load canceled.':'Load status updated.'))}>
      <label>{cancelled?'Reason for cancellation':'Status note (optional)'}<textarea name="reason" required={cancelled} minLength={cancelled?5:0} maxLength={500} /></label>
    </Form>
  </Dialog>
}

type Activity = {
  id: string; event_type: string; created_at: string; note: string | null
  previous_status: string | null; new_status: string | null
}

function Timeline({ records }: { records: Activity[] }) {
  return records.length ? <ul className="ops-list activity-list">{records.map(activity => <li key={activity.id}>
    <div><strong>{activity.new_status ? [activity.previous_status,activity.new_status].filter(Boolean).map(s => display(s!)).join(' → ')
      : display(activity.event_type)}</strong>{activity.note && <p>{activity.note}</p>}</div>
    <small>{dateLabel(activity.created_at)}</small>
  </li>)}</ul> : <EmptyState>No activity has been recorded for this load.</EmptyState>
}

export function History({ load, request, close }: { load:Load; request:RequestData; close:()=>void }) {
  const path = '/loads/'+load.id+'/events'
  const read = useRecords(useCallback(signal => request<Activity[]>(path,{signal}),[path,request]))
  return <Dialog title={'Activity · '+load.load_number} onClose={close}>
    {read.loading && <p role="status">Loading activity…</p>}
    {read.error && <p role="alert" className="error">{read.error} <button className="button" onClick={read.reload}>Try again</button></p>}
    {read.data && <Timeline records={read.data} />}
  </Dialog>
}

type PodDocument = { id:string; filename:string; mime_type:string; pod_state:string; uploaded_at:string; verified_at:string|null; rejection_reason:string|null }
const fileFormats: Record<string,string> = {pdf:'application/pdf',jpg:'image/jpeg',jpeg:'image/jpeg',png:'image/png'}
function podFormat(file: File) {
  if (!file.size || file.size>maxDocumentBytes) throw new Error('Choose a file of up to 6 MB.')
  const extension=file.name.split('.').at(-1)?.toLowerCase() || ''
  const type=fileFormats[extension]
  if (!type || (file.type && type!==file.type)) throw new Error('Choose a PDF, JPEG, or PNG.')
  if (!/^[A-Za-z0-9][A-Za-z0-9._() -]{0,179}$/.test(file.name)) throw new Error('Use a filename up to 180 characters with only letters, numbers, spaces, dots, underscores, parentheses, or hyphens.')
  return type
}

export function PodPanel({ load, scope, request, close, refreshLoads }: {
  load:Load; scope:Scope; request:RequestData; close:()=>void; refreshLoads:()=>void
}) {
  const path = '/loads/'+load.id+'/pod'
  const read = useRecords(useCallback(async signal => {
    const [docs, events] = await Promise.all([
      request<PodDocument[]>(path,{signal}), request<Activity[]>('/loads/'+load.id+'/events',{signal}),
    ])
    return {docs, events:events.filter(event => ['pod_uploaded','pod_verified','pod_rejected'].includes(event.event_type))}
  },[path,load.id,request]))
  const mutation = useMutation()
  const [file, setFile] = useState<File>()
  const [inputVersion, setInputVersion] = useState(0)
  const [retry, setRetry] = useState<{id:string;file:File}>()
  const [review, setReview] = useState<{item:PodDocument;decision:'verify'|'reject'}>()
  const [notice, setNotice] = useState('')
  const [preview, setPreview] = useState<{url:string;mime:string;title:string}>()
  useEffect(() => { if(preview) return () => URL.revokeObjectURL(preview.url) }, [preview])
  const documents = read.data?.docs || []
  const canUpload = dispatcher(scope.role) && load.status==='delivered' && !!read.data && !read.loading &&
    !documents.some(doc => ['uploaded','verified'].includes(doc.pod_state)) && !retry
  function refresh() { read.reload(); refreshLoads() }
  function upload(original:File, id?:string) {
    void mutation.run(async signal => {
      const mime=podFormat(original)
      await request(id?path+'/'+id+'/recover':path,{ method:'POST',body:original,signal,
        headers:{'Content-Type':mime,'X-Filename':original.name},
      })
    }, () => {
      setFile(undefined);setInputVersion(previous=>previous+1);setRetry(undefined);setNotice('Proof of delivery uploaded.');refresh()
    }, error => {
      if (error instanceof ApiError && error.detail && typeof error.detail==='object' &&
        'document_id' in error.detail && typeof error.detail.document_id==='string' &&
        /^[0-9a-f-]{36}$/i.test(error.detail.document_id)) {
        setRetry({id:error.detail.document_id,file:original})
      }
    })
  }
  function submitReview(fields:FormData) {
    if (!review) return
    const {item,decision} = review
    void mutation.run(async signal => {
      const reason=value(fields,'reason')
      if (decision==='reject' && reason.length<5) throw new Error('Enter a review reason with at least five characters.')
      await request(path+'/'+item.id+'/'+decision,{method:'POST',signal,...(decision==='reject'?{body:{reason}}:{})})
    }, () => {
      setNotice(decision==='verify'?'Proof of delivery verified.':'Document rejected. A replacement can be uploaded.')
      setReview(undefined)
      refresh()
    })
  }
  function openFile(item:PodDocument, download:boolean) {
    void mutation.run(async signal => {
      const blob=await request<Blob>(path+'/'+item.id+'/download',{signal,responseType:'blob'})
      if (signal.aborted) return
      const url=URL.createObjectURL(blob)
      if (!download) { setPreview({url,mime:item.mime_type,title:item.filename});return }
      const link=document.createElement('a')
      link.href=url;link.download=item.filename;link.click()
      window.setTimeout(() => URL.revokeObjectURL(url), 10_000)
    })
  }
  return <Dialog title={'Proof of delivery · '+load.load_number} onClose={close} busy={mutation.busy}>
    <div className="fields record-facts"><p><strong>Load status</strong><br /><StatusBadge status={load.status}>{display(load.status)}</StatusBadge></p>
      <p><strong>Route</strong><br />{load.origin} → {load.destination}</p>
      <p><strong>Delivery</strong><br />{dateLabel(load.delivery_date)}</p></div>
    {notice && <p className="feedback success" role="status">{notice}</p>}
    {read.error && <p role="alert" className="error">{read.error} <button className="button" onClick={read.reload}>Try again</button></p>}
    {read.loading && <p role="status">Loading documents…</p>}
    {!review && mutation.error && <p className="error" role="alert">{mutation.error}</p>}
    {retry && <section className="card ops-panel"><h3>Resume interrupted upload</h3>
      <p>The original document is ready to retry. Resume it before starting another upload.</p>
      <button type="button" className="button primary" disabled={mutation.busy} onClick={() => upload(retry.file,retry.id)}>Resume upload</button>
    </section>}
    {canUpload && <form className="ops-filters" onSubmit={event => { event.preventDefault();if(file) upload(file) }}>
      <label>Upload proof of delivery<input key={inputVersion} type="file" accept=".pdf,.jpg,.jpeg,.png" disabled={mutation.busy} onChange={event => setFile(event.target.files?.[0])} required /></label>
      <button className="button primary" type="submit" disabled={!file||mutation.busy}>Upload document</button>
    </form>}
    {read.data && <><h3>Documents</h3>{documents.length ? <ul className="ops-list">{documents.map(item => <li key={item.id}>
      <span><strong>{item.filename}</strong><br /><StatusBadge status={item.pod_state === 'uploaded' ? 'in_review' : item.pod_state}>{display(item.pod_state)}</StatusBadge>
        <small> {dateLabel(item.uploaded_at)}</small>
        {item.rejection_reason && <p>Rejection reason: {item.rejection_reason}</p>}</span>
      <div className="ops-actions">
        <button type="button" className="button" disabled={mutation.busy} onClick={() => openFile(item,false)}>Preview</button>
        <button type="button" className="button" disabled={mutation.busy} onClick={() => openFile(item,true)}>Download</button>
        {editor(scope.role) && load.status==='delivered' && item.pod_state==='uploaded' && <>
          <button type="button" className="button" disabled={mutation.busy} onClick={() => setReview({item,decision:'verify'})}>Verify</button>
          <button type="button" className="button danger" disabled={mutation.busy} onClick={() => setReview({item,decision:'reject'})}>Reject</button>
        </>}
      </div>
    </li>)}</ul> : <EmptyState>No finalized documents are available.</EmptyState>}</>}
    {review && <section className="card ops-panel" key={review.item.id + review.decision}>
      <div className="ops-toolbar"><h3>{review.decision==='verify'?'Verify document':'Reject document'}</h3>
        <button type="button" className="button" disabled={mutation.busy} onClick={() => setReview(undefined)}>Cancel review</button></div>
      <p>{review.item.filename}</p>
      <Form onSubmit={submitReview} busy={mutation.busy} error={mutation.error}
        label={review.decision==='verify'?'Confirm verification':'Confirm rejection'}>
        {review.decision==='reject' && <label>Rejection reason<textarea name="reason" minLength={5} maxLength={500} required /></label>}
      </Form>
    </section>}
    {preview && <section className="card ops-panel">
      <div className="ops-toolbar"><h3>Preview · {preview.title}</h3><button type="button" className="button" onClick={() => setPreview(undefined)}>Close preview</button></div>
      {preview.mime.startsWith('image/') ? <img src={preview.url} alt="Proof of delivery preview" style={{maxWidth:'100%'}} />
        : <iframe src={preview.url} sandbox="" title="Proof of delivery preview" style={{width:'100%',height:320,border:0}} />}
    </section>}
    {read.data && <><h3>POD activity</h3><Timeline records={read.data.events} /></>}
  </Dialog>
}
