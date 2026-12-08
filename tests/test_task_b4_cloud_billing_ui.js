/* B4 mocked browser/UI smoke tests. No live Supabase or external dependencies. */
'use strict';
const assert = require('node:assert/strict');
const path = require('node:path');
const billing = require(process.env.B4_UI_MODULE || path.resolve(__dirname, '../static/cloud-billing-ui.js'));

// Minimal DOM fixture for the module's DOM operations; not a real browser.
class Element {
  constructor(doc, tag = 'div') {
    this.ownerDocument = doc; this.tagName = tag; this.children = [];
    this.dataset = {}; this.listeners = {}; this.value = ''; this.textContent = '';
    this.disabled = false; this.hidden = false; this.isConnected = true;
  }
  append(...nodes) { this.children.push(...nodes); }
  appendChild(node) { this.append(node); return node; }
  replaceChildren(...nodes) { this.children = nodes; this.textContent = ''; }
  addEventListener(event, fn) { (this.listeners[event] ||= []).push(fn); }
  async fire(event) { for (const fn of this.listeners[event] || []) await fn({preventDefault() {}}); }
  get text() { return this.textContent + ' ' + this.children.map(n => n.text).join(' '); }
}
const agency = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const other = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const carrierId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const selection = {carrier_id: carrierId, period_start: '2026-11-16', period_end: '2026-11-22'};
function payload(extra = {}) {
  return {agency_id: agency, ...selection, preview_only: true, can_create: true,
    fee_type: 'percentage', fee_bps: 600, weekly_fee_cents: 0, total_gross_cents: 300000,
    fee_cents: 18000, lines: [{load_number: '<img src=x onerror=alert(1)>', gross_cents: 300000, fee_cents: 18000}],
    excluded_loads: [], blocked_loads: [], ...extra};
}
function response(data, status = 200) { return {ok: status >= 200 && status < 300, status, json: async () => data}; }
function fixture(role = 'owner') {
  const doc = {createElement: tag => new Element(doc, tag)};
  const el = new Element(doc);
  const nodes = Object.fromEntries(['form', 'carrier', 'start', 'end', 'preview-btn', 'create-btn', 'refresh-btn', 'message', 'preview'].map(id => [id, new Element(doc)]));
  el.querySelector = selector => nodes[selector.replace('#cloud-billing-', '')];
  const f = {el, nodes, calls: [], live: true, signedOut: 0, refreshed: 0, token: 'qa-jwt', refreshError: null};
  f.reply = async (_, init) => init.method === 'POST' ? response({id: 'draft-id', status: 'draft', agency_id: agency, ...selection, fee_cents: 18000}, 201) : response(payload());
  f.mounted = billing.mount(el, {agencyId: agency, role, carriers: [{id: carrierId, name: '<b>Carrier</b>'}],
    getToken: () => f.token, isCurrent: () => f.live,
    onUnauthorized: () => {f.signedOut++; f.live = false;},
    refreshInvoices: async () => {f.refreshed++; if (f.refreshError) throw f.refreshError;},
    fetch: async (url, init) => {f.calls.push({url, init}); return f.reply(url, init);}});
  f.select = async () => {nodes.carrier.value = carrierId; nodes.start.value = selection.period_start; await nodes.start.fire('input');};
  f.preview = () => nodes.form.fire('submit');
  f.create = () => nodes['create-btn'].fire('click');
  f.refresh = () => nodes['refresh-btn'].fire('click');
  return f;
}
async function main() {
  assert.equal(billing.weekEnd('2026-11-16'), '2026-11-22');
  assert.equal(billing.weekEnd('2026-12-29'), '2027-01-04');
  assert.equal(billing.weekEnd('2028-02-27'), '2028-03-04');
  for (const s of ['', '2026-02-30', '0000-01-01', '9999-12-31']) assert.equal(billing.weekEnd(s), '');
  assert.match(billing.markup(), /cloud-billing-create-btn[^>]*disabled/);
  console.log('PASS: Calendar dates and initial disabled creation');
  assert.equal(fixture('dispatcher').mounted, null);
  assert.ok(fixture('manager').mounted); assert.ok(fixture('accountant').mounted);
  console.log('PASS: Finance-only composer');

  let f = fixture(); await f.select();
  assert.equal(f.nodes.end.value, selection.period_end);
  assert.equal(f.nodes['create-btn'].disabled, true);
  await f.create(); assert.equal(f.calls.length, 0);
  await f.preview();
  assert.equal(f.nodes['create-btn'].disabled, false);
  assert.equal(f.calls[0].url, '/api/cloud/billing/preview?' + new URLSearchParams(selection));
  assert.equal(f.calls[0].init.headers.Authorization, 'Bearer qa-jwt');
  assert.equal(f.calls[0].init.headers['X-Agency-ID'], agency);
  assert.equal(f.calls[0].init.cache, 'no-store');
  assert.match(f.nodes.preview.text, /\$180\.00/);
  assert.match(f.nodes.preview.text, /<img src=x onerror=alert\(1\)>/); // textContent, not HTML insertion
  assert.equal(f.nodes.carrier.children[0].textContent, '<b>Carrier</b>');
  console.log('PASS: Authorized preview and safe text rendering');
  f.nodes.start.value = '2026-11-17'; await f.nodes.start.fire('input');
  assert.equal(f.nodes['create-btn'].disabled, true); await f.create(); assert.equal(f.calls.length, 1);
  console.log('PASS: Changing dates invalidates preview');

  f = fixture(); await f.select();
  f.reply = async () => response(payload({fee_type: 'flat', fee_bps: 0, weekly_fee_cents: 30000, fee_cents: 30000, total_gross_cents: 0, lines: [{description: 'Weekly dispatch service fee', gross_cents: 0, fee_cents: 30000}]}));
  await f.preview(); assert.match(f.nodes.preview.text, /Weekly flat fee/); assert.match(f.nodes.preview.text, /\$300\.00/); assert.equal(f.nodes['create-btn'].disabled, false);
  console.log('PASS: Flat weekly fee without load/POD requirement');
  for (const code of ['period_overlaps_existing_invoice', 'load_already_invoiced', 'no_eligible_loads']) {
    f.reply = async () => response(payload({can_create: false, block_reason: code, excluded_loads: [{load_number:'QA-2', reason:'requires_delivered_verified_attested_pod'}]}));
    await f.preview(); assert.equal(f.nodes['create-btn'].disabled, true); assert.match(f.nodes.preview.text, /Excluded loads/);
    const count = f.calls.length; await f.create(); assert.equal(f.calls.length, count);
  }
  console.log('PASS: Blocked and excluded loads cannot bypass preview decision');
  f.reply = async () => response(payload({agency_id: other})); await f.preview(); assert.equal(f.nodes['create-btn'].disabled, true);
  console.log('PASS: Cross-agency response rejected');

  f = fixture(); await f.select(); let finish;
  f.reply = () => new Promise(resolve => {finish = resolve;});
  const pending = f.preview(); f.live = false; finish(response(payload())); await pending;
  assert.equal(f.nodes['create-btn'].disabled, true); assert.doesNotMatch(f.nodes.preview.text, /\$180\.00/);
  console.log('PASS: Old agency or detached workspace response ignored');

  f = fixture(); await f.select(); await f.preview(); let finishPost;
  f.reply = () => new Promise(resolve => {finishPost = resolve;});
  const first = f.create(); await f.create(); assert.equal(f.calls.length, 2);
  const post = f.calls[1]; assert.equal(post.url, '/api/cloud/invoices'); assert.equal(post.init.method, 'POST');
  assert.deepEqual(JSON.parse(post.init.body), selection);
  finishPost(response({id:'draft-id', status:'draft', agency_id:agency, ...selection, fee_cents:18000},201)); await first;
  assert.equal(f.refreshed, 1); assert.equal(f.nodes['create-btn'].disabled, true); assert.match(f.nodes.message.textContent, /Draft created/);
  console.log('PASS: Single draft submission, no client fee, invoice list refreshed');

  f = fixture(); await f.select(); await f.preview(); f.reply = async () => response({detail:'Overlap'},409);
  await f.create(); assert.equal(f.nodes['create-btn'].disabled,true); assert.match(f.nodes.message.textContent,/new preview/);
  console.log('PASS: Conflict requires fresh preview');
  f = fixture(); await f.select(); await f.preview(); f.reply = async () => {throw new Error('network failure');};
  await f.create(); assert.equal(f.nodes['preview-btn'].disabled,true); assert.equal(f.nodes['refresh-btn'].hidden,false);
  const count = f.calls.length; await f.create(); await f.preview(); assert.equal(f.calls.length,count);
  f.refreshError = new Error('refresh failed'); await f.refresh(); assert.equal(f.nodes['preview-btn'].disabled,true);
  f.refreshError = null; await f.refresh(); assert.equal(f.nodes['preview-btn'].disabled,false); assert.equal(f.nodes['create-btn'].disabled,true);
  console.log('PASS: Uncertain result locks creation until successful list refresh and new preview');
  f = fixture(); await f.select(); await f.preview(); f.refreshError = new Error('list failed'); await f.create();
  assert.equal(f.nodes['refresh-btn'].hidden,false); assert.match(f.nodes.message.textContent,/Draft created, but/);
  console.log('PASS: Successful draft with failed list refresh distinguished from failed creation');
  f = fixture(); await f.select(); f.reply = async () => response({detail:'Session expired'},401); await f.preview(); assert.equal(f.signedOut,1);
  f = fixture(); await f.select(); f.token = ''; await f.preview(); assert.equal(f.calls.length,0); assert.equal(f.signedOut,1);
  console.log('PASS: Expired and missing session handling');
  console.log('ALL B4 CLOUD BILLING UI SMOKE TESTS PASSED');
}
main().catch(error => {console.error(error); process.exitCode = 1;});
