import { useEffect, useRef, useState, type FormEvent } from 'react'
import { ApiError, usd } from './api'
import { useMutation, value, type Load, type RequestData } from './ops-core'
import './truck-routing.css'

type Point = { lat: number; lng: number }
type Match = { label: string; point: Point; entrance_provided: boolean }
type Route = {
  distance_m: number; duration_s: number; traffic_delay_s: number; arrival: string | null
  polylines: string[]; toll_segments: number | null; traffic_incidents: string[]; notices: string[]
}
type Plan = { provider: string; loaded: Route[]; deadhead: Route[] | null; tollsRequested: boolean }
const mileage = (meters: number) => (meters / 1609.344).toLocaleString('en-US', { maximumFractionDigits: 1 })
const goods = [
  ['explosive', 'Explosive'], ['gas', 'Gas'], ['flammable', 'Flammable'],
  ['combustible', 'Combustible'], ['organic', 'Organic'], ['poison', 'Poison'],
  ['radioactive', 'Radioactive'], ['corrosive', 'Corrosive'],
  ['poisonousInhalation', 'Poisonous by inhalation'], ['harmfulToWater', 'Harmful to water'], ['other', 'Other regulated material'],
]

function navigationError(error: unknown) {
  if (error instanceof ApiError && error.detail && typeof error.detail === 'object') {
    if ('message' in error.detail && typeof error.detail.message === 'string') {
      const notices = 'notices' in error.detail && Array.isArray(error.detail.notices) ? error.detail.notices.join(', ') : ''
      return [error.detail.message, notices].filter(Boolean).join(' ')
    }
    if (Array.isArray(error.detail)) return 'Check the confirmed stops, vehicle dimensions, weights and axle counts.'
  }
  return error instanceof Error ? error.message : 'Truck route planning is unavailable.'
}

function StopFields({ name, label, address, lookup, pending }: {
  name: string; label: string; address?: string
  lookup: (query: string, setResults: (results: Match[]) => void) => void; pending: boolean
}) {
  const [query, setQuery] = useState(address || '')
  const [matches, setMatches] = useState<Match[]>()
  const [lat, setLat] = useState('')
  const [lng, setLng] = useState('')
  return <fieldset className="truck-stop">
    <legend>{label}</legend>
    <div className="actions">
      <label>Street address<input value={query} maxLength={250} onChange={event => {
        setQuery(event.target.value); setMatches(undefined); setLat(''); setLng('')
      }} /></label>
      <button className="button" type="button" disabled={pending || query.trim().length < 5} onClick={() => {
        setMatches(undefined)
        lookup(query.trim(), setMatches)
      }}>Find address</button>
    </div>
    {matches && (matches.length ? <label>Address matches<select defaultValue="" onChange={event => {
      const match = event.target.value === '' ? undefined : matches[Number(event.target.value)]
      setLat(match ? String(match.point.lat) : ''); setLng(match ? String(match.point.lng) : '')
    }}>
      <option value="">Select a match</option>
      {matches.map((match, index) => <option value={index} key={index}>
        {match.label}{match.entrance_provided ? '' : ' (address point)'}
      </option>)}
    </select></label> : <p role="status">No precise address match. Enter a verified entrance or refine the street address.</p>)}
    <div className="fields">
      <label>Latitude<input name={name + 'Lat'} type="number" step="any" min={-90} max={90} value={lat}
        onChange={event => setLat(event.target.value)} required /></label>
      <label>Longitude<input name={name + 'Lng'} type="number" step="any" min={-180} max={180} value={lng}
        onChange={event => setLng(event.target.value)} required /></label>
    </div>
  </fieldset>
}

const profileFields = [
  ['height_in', 'Height (in)', 1, 600], ['length_in', 'Combined length (in)', 1, 2400],
  ['width_in', 'Width (in)', 1, 600], ['actual_weight_lb', 'Actual total weight including cargo and trailers (lb)', 1, 1000000],
  ['rated_combination_weight_lb', 'Rated gross weight for the full vehicle or combination (lb)', 1, 1000000],
  ['axle_count', 'Total axles', 2, 30], ['trailer_count', 'Trailers', 0, 4], ['trailer_axle_count', 'Trailer axles', 0, 28],
] as const
const groupFields = [['single_lb', 'Single axle'], ['tandem_lb', 'Tandem group'], ['triple_lb', 'Triple group']] as const

function TruckFields({ name, title }: { name: string; title: string }) {
  const [groups, setGroups] = useState(false)
  const [confirmed, setConfirmed] = useState(false)
  return <fieldset className="truck-stop" onChange={event => {
    if (event.target instanceof HTMLInputElement && event.target.name === name + 'confirmed') return
    setConfirmed(false)
  }}><legend>{title}</legend>
    <div className="fields">
      <label>Equipment type<input name={name + 'equipment_type'} required maxLength={60} placeholder="e.g. Dry van" /></label>
      <label>Power unit<select name={name + 'tractor'} required defaultValue="">
        <option value="">Choose vehicle</option><option value="true">Tractor</option><option value="false">Other truck</option>
      </select></label>
      {profileFields.map(([key, label, min, max]) => <label key={key}>{label}
        <input name={name + key} required type="number" min={min} max={max} step={key.includes('count') ? 1 : 'any'} />
      </label>)}
      <label>Axle weight details<select value={groups ? 'groups' : 'heaviest'} onChange={event => setGroups(event.target.value === 'groups')}>
        <option value="heaviest">Heaviest axle</option><option value="groups">Applicable axle groups</option>
      </select></label>
      {groups ? groupFields.map(([key, label]) => <label key={key}>{label} maximum total weight (lb)
        <input name={name + key} type="number" min={1} step="any" />
      </label>) : <label>Heaviest axle (lb)<input name={name + 'heaviest_axle_lb'} type="number" min={1} step="any" required /></label>}
      <label>Hazardous materials<select name={name + 'hazmat'} multiple size={4}>
        {goods.map(([key, label]) => <option value={key} key={key}>{label}</option>)}
      </select><small>Select every applicable category. Leave empty for non-hazardous cargo.</small></label>
      <label>Tunnel restriction category<select name={name + 'tunnel_category'} required defaultValue="">
        <option value="">Choose category</option><option value="notApplicable">No applicable category</option>
        {['B', 'C', 'D', 'E'].map(category => <option value={category} key={category}>{category}</option>)}
      </select></label>
    </div>
    <label className="truck-check"><input name={name + 'confirmed'} type="checkbox" required checked={confirmed}
      onChange={event => setConfirmed(event.target.checked)} />
      I confirmed the actual vehicle dimensions, trailer setup, axle weights and cargo classification for this leg.</label>
  </fieldset>
}

function truck(fields: FormData, name: string) {
  const groupValues = Object.fromEntries(groupFields.flatMap(([key]) =>
    value(fields, name + key) ? [[key, value(fields, name + key)]] : []))
  const heaviest = value(fields, name + 'heaviest_axle_lb')
  return {
    ...Object.fromEntries(profileFields.map(([key]) => [key, key.includes('count') ? Number(value(fields, name + key)) : value(fields, name + key)])),
    equipment_type: value(fields, name + 'equipment_type'), tractor: fields.get(name + 'tractor') === 'true',
    ...(heaviest ? { heaviest_axle_lb: heaviest } : { axle_groups: groupValues }),
    hazmat: fields.getAll(name + 'hazmat'), tunnel_category: value(fields, name + 'tunnel_category'),
    confirmed: fields.has(name + 'confirmed'),
  }
}

// HERE Flexible Polyline v1, two-dimensional geometry requested by the routing service.
const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_'
function decode(shape: string): Point[] {
  let index = 0
  function unsigned() {
    let result = 0
    for (let multiplier = 1; index < shape.length && multiplier <= 2 ** 40; multiplier *= 32) {
      const digit = alphabet.indexOf(shape[index++])
      if (digit < 0) break
      result += (digit % 32) * multiplier
      if (digit < 32) return result
    }
    throw new Error('Invalid route geometry')
  }
  const version = unsigned()
  const header = unsigned()
  if (version !== 1 || header > 15) throw new Error('Unexpected route geometry')
  const scale = 10 ** header
  const delta = () => { const code = unsigned(); return code % 2 ? -(code + 1) / 2 : code / 2 }
  const points: Point[] = []
  let lat = 0, lng = 0
  while (index < shape.length) {
    lat += delta()
    lng += delta()
    if (Math.abs(lat / scale) > 90 || Math.abs(lng / scale) > 180) throw new Error('Invalid route coordinate')
    points.push({ lat: lat / scale, lng: lng / scale })
  }
  if (points.length < 2) throw new Error('Missing route geometry')
  return points
}

function RouteDrawing({ polylines }: { polylines: string[] }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [unavailable, setUnavailable] = useState(false)
  useEffect(() => {
    const view = canvas.current
    const ctx = view?.getContext('2d')
    if (!view || !ctx) return
    let shapes: Point[][]
    try { shapes = polylines.map(decode) } catch { setUnavailable(true); return }
    const points = shapes.flat()
    const origin = points[0]
    if (!origin) { setUnavailable(true); return }
    const longitude = (point: Point) => ((point.lng - origin.lng + 540) % 360 - 180) * Math.cos(origin.lat * Math.PI / 180)
    let west = Infinity, east = -Infinity, south = Infinity, north = -Infinity
    for (const point of points) {
      const lng = longitude(point)
      west = Math.min(west, lng); east = Math.max(east, lng)
      south = Math.min(south, point.lat); north = Math.max(north, point.lat)
    }
    const scale = Math.min(552 / Math.max(0.00001, east - west), 192 / Math.max(0.00001, north - south))
    const x = (point: Point) => 300 + (longitude(point) - (west + east) / 2) * scale
    const y = (point: Point) => 120 + ((north + south) / 2 - point.lat) * scale
    ctx.clearRect(0, 0, 600, 240)
    ctx.strokeStyle = '#2684ee'; ctx.lineWidth = 4; ctx.lineJoin = 'round'; ctx.lineCap = 'round'
    for (const shape of shapes) {
      ctx.beginPath()
      ctx.moveTo(x(shape[0]), y(shape[0]))
      for (const point of shape.slice(1)) ctx.lineTo(x(point), y(point))
      ctx.stroke()
    }
    for (const [point, color] of [[origin, '#2684ee'], [points[points.length - 1], '#23aa85']] as const) {
      ctx.fillStyle = color; ctx.beginPath(); ctx.arc(x(point), y(point), 6, 0, 2 * Math.PI); ctx.fill()
    }
  }, [polylines])
  return unavailable ? <p role="status">Route geometry unavailable.</p> :
    <canvas ref={canvas} width={600} height={240} className="truck-route-drawing" role="img"
      aria-label="Truck route geometry. Blue marks the start and green marks the destination." />
}

function Results({ plan, gross }: { plan: Plan; gross: number }) {
  const [selected, setSelected] = useState(0)
  const route = plan.loaded[selected]
  const deadhead = plan.deadhead?.[0]
  return <section className="card truck-results" aria-label="Truck route estimate">
    {plan.loaded.length > 1 && <label>Truck route<select value={selected} onChange={event => setSelected(Number(event.target.value))}>
      {plan.loaded.map((entry, index) => <option value={index} key={index}>Route {index + 1} · {mileage(entry.distance_m)} mi</option>)}
    </select></label>}
    <h4>Estimated loaded route</h4>
    <RouteDrawing key={selected} polylines={route.polylines} />
    <p className="muted">Route geometry by {plan.provider} · Blue start · Green destination</p>
    <dl className="fields">
      <div><dt>Loaded distance</dt><dd>{mileage(route.distance_m)} mi</dd></div>
      <div><dt>Travel time</dt><dd>{Math.ceil(route.duration_s / 60)} min</dd></div>
      <div><dt>Traffic delay</dt><dd>{Math.ceil(route.traffic_delay_s / 60)} min</dd></div>
      {route.arrival && <div><dt>Estimated arrival (local at delivery)</dt><dd><time dateTime={route.arrival}>{route.arrival.replace('T', ' ')}</time></dd></div>}
      {plan.tollsRequested && <div><dt>Toll data</dt><dd>{route.toll_segments === null ? 'Unavailable' :
        route.toll_segments ? 'Tolls reported' : 'No tolls reported'}</dd></div>}
      {Number.isSafeInteger(gross) && <div><dt>Gross per estimated loaded mile</dt><dd>{usd(Math.round(gross * 1609.344 / route.distance_m))}</dd></div>}
      {deadhead && <div><dt>Deadhead estimate</dt><dd>{mileage(deadhead.distance_m)} mi · {Math.ceil(deadhead.duration_s / 60)} min</dd></div>}
    </dl>
    {deadhead && <RouteDrawing polylines={deadhead.polylines} />}
    {(route.traffic_incidents.length > 0 || route.notices.length > 0) && <p role="status">
      Loaded route notices · {[...route.traffic_incidents, ...route.notices].join(', ')}
    </p>}
    {deadhead && (deadhead.traffic_incidents.length > 0 || deadhead.notices.length > 0) && <p role="status">
      Deadhead notices · {[...deadhead.traffic_incidents, ...deadhead.notices].join(', ')}
    </p>}
    <p className="muted">Estimates are for planning. Follow posted signs and commercial restrictions. The loaded estimate assumes departure now and excludes deadhead and dwell time.</p>
  </section>
}

export default function TruckRoutePlanner({ load, truckNumber, request }: { load: Load; truckNumber?: string; request: RequestData }) {
  const run = useMutation()
  const [error, setError] = useState('')
  const [result, setResult] = useState<Plan>()
  const routeStops = load.stops || []
  const routeIntermediate = routeStops.slice(1,-1)
  const [via, setVia] = useState(() => Math.min(5, routeIntermediate.length))
  const [deadhead, setDeadhead] = useState(false)
  const [stopsConfirmed, confirmStops] = useState(false)
  const routePath = '/loads/' + load.id + '/navigation/'
  const lookup = (query: string, setMatches: (matches: Match[]) => void) => {
    setError('')
    confirmStops(false)
    void run.run(async signal => {
      const payload = await request<{ matches: Match[] }>(routePath + 'geocode', { method: 'POST', body: { query }, signal })
      if (!signal.aborted) setMatches(payload.matches)
    }, undefined, failure => setError(navigationError(failure)))
  }
  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (run.busy) return
    const fields = new FormData(event.currentTarget)
    const point = (name: string) => ({ lat: Number(value(fields, name + 'Lat')), lng: Number(value(fields, name + 'Lng')) })
    setError('')
    setResult(undefined)
    void run.run(async signal => {
      const payload = await request<Omit<Plan, 'tollsRequested'>>(routePath + 'plan', { method: 'POST', signal, body: {
        pickup: point('pickup'), delivery: point('delivery'),
        via: Array.from({ length: via }, (_, index) => point('via' + index)),
        loaded_truck: truck(fields, 'loaded'), stops_confirmed: fields.has('stopsConfirmed'),
        include_tolls: fields.has('includeTolls'),
        ...(deadhead ? { deadhead_origin: point('deadhead'), deadhead_truck: truck(fields, 'empty') } : {}),
      } })
      if (!signal.aborted) setResult({ ...payload, tollsRequested: fields.has('includeTolls') })
    }, undefined, failure => setError(navigationError(failure)))
  }
  return <div className="truck-planner">
    <h3>Truck route planning</h3>
    <p className="muted">{truckNumber ? 'Assigned truck · ' + truckNumber : 'No truck assigned'} · Verify the actual rig and confirm truck entrances while parked.</p>
    {routeIntermediate.length>5 && <p className="feedback" role="status">The planner supports five intermediate stops. Only the first five saved route stops are prefilled.</p>}
    <form onSubmit={submit} onChange={() => { setResult(undefined); setError('') }}>
      <fieldset disabled={run.busy} className="plain-fieldset" onChange={event => {
        if (event.target instanceof HTMLInputElement && event.target.name === 'stopsConfirmed') return
        confirmStops(false)
      }}>
        <StopFields name="pickup" label="Pickup" address={load.origin} lookup={lookup} pending={run.busy} />
        {Array.from({ length: via }, (_, index) => <StopFields key={index} name={'via' + index} label={'Stop ' + (index + 1)}
          address={routeIntermediate[index]?.address || routeIntermediate[index]?.location} lookup={lookup} pending={run.busy} />)}
        <StopFields name="delivery" label="Delivery" address={load.destination} lookup={lookup} pending={run.busy} />
        <div className="actions">
          {via < 5 && <button className="button" type="button" onClick={() => { setVia(via + 1); setResult(undefined); confirmStops(false) }}>Add stop</button>}
          {via > 0 && <button className="button" type="button" onClick={() => { setVia(via - 1); setResult(undefined); confirmStops(false) }}>Remove last stop</button>}
        </div>
        <label className="truck-check"><input type="checkbox" checked={deadhead} onChange={event => setDeadhead(event.target.checked)} />Include deadhead</label>
        {deadhead && <StopFields name="deadhead" label="Verified deadhead start" lookup={lookup} pending={run.busy} />}
        <label className="truck-check"><input name="stopsConfirmed" type="checkbox" required checked={stopsConfirmed}
          onChange={event => confirmStops(event.target.checked)} />
          I verified each routing point is an appropriate truck entrance or verified starting point.</label>
      </fieldset>
      <fieldset disabled={run.busy} className="plain-fieldset">
        <TruckFields name="loaded" title="Loaded truck configuration" />
        {deadhead && <TruckFields name="empty" title="Deadhead truck configuration" />}
        <label className="truck-check"><input name="includeTolls" type="checkbox" />Include toll information</label>
      </fieldset>
      {error && <p className="feedback error" role="alert">{error}</p>}
      {run.busy && <p role="status">Contacting routing service…</p>}
      <button type="submit" className="button primary" disabled={run.busy}>Calculate truck routes</button>
    </form>
    {result && <Results plan={result} gross={load.gross_cents} />}
  </div>
}
