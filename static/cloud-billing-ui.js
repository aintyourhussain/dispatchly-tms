/* Weekly invoice composer. TMS validates pricing and eligibility before saving. */
(function (root, factory) {
  'use strict';
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.DispatchlyBilling = api;
})(typeof window !== 'undefined' ? window : globalThis, function () {
  'use strict';
  const finance = new Set(['owner', 'manager', 'accountant']);
  const reasons = {
    period_overlaps_existing_invoice: 'An active invoice already overlaps this period.',
    load_already_invoiced: 'An eligible load is already on an active invoice.',
    no_eligible_loads: 'No delivered loads with a verified POD were found for this week.',
    requires_delivered_verified_attested_pod: 'The load must be delivered and its proof of delivery verified.'
  };
  const money = new Intl.NumberFormat('en-US', {style: 'currency', currency: 'USD'});
  const calendar = new Intl.DateTimeFormat('en-US', {dateStyle: 'medium', timeZone: 'UTC'});
  function usd(cents) {
    return Number.isSafeInteger(cents) && cents >= 0 ? money.format(cents / 100) : '\u2014';
  }
  function weekEnd(value) {
    if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value) || value.startsWith('0000')) return '';
    const d = new Date(value + 'T00:00:00Z');
    if (!Number.isFinite(d.getTime()) || d.toISOString().slice(0, 10) !== value) return '';
    d.setUTCDate(d.getUTCDate() + 6);
    const end = d.toISOString();
    return /^\d{4}-/.test(end) ? end.slice(0, 10) : '';
  }
  function markup() {
    return `<section id="cloud-billing-composer" class="cloud-billing-ui" aria-label="Weekly billing">
      <div class="cloud-billing-head"><div><h2>Weekly billing</h2><p>Choose a carrier and week to review eligible loads and dispatch fees before creating a draft.</p></div></div>
      <form id="cloud-billing-form" class="cloud-billing-form">
        <label>Carrier<select id="cloud-billing-carrier" required><option value="">Select carrier</option></select></label>
        <label>Period start<input id="cloud-billing-start" type="date" required></label>
        <label>Period end<input id="cloud-billing-end" type="date" readonly></label>
        <div class="cloud-billing-actions">
          <button id="cloud-billing-refresh-btn" type="button" hidden>Refresh invoices</button>
          <button id="cloud-billing-preview-btn" type="submit">Preview Billing</button>
          <button id="cloud-billing-create-btn" type="button" disabled>Create Draft Invoice</button>
        </div>
      </form>
      <p id="cloud-billing-message" class="cloud-billing-message" role="status" aria-live="polite"></p>
      <div id="cloud-billing-preview" class="cloud-billing-preview"></div>
    </section>`;
  }
  function mount(el, options) {
    if (!el || !finance.has(options.role)) return null;
    const doc = el.ownerDocument;
    const get = id => el.querySelector('#cloud-billing-' + id);
    const form = get('form'), carrier = get('carrier'), start = get('start'), end = get('end');
    const previewBtn = get('preview-btn'), createBtn = get('create-btn'), refreshBtn = get('refresh-btn');
    const message = get('message'), output = get('preview');
    let preview = null, busy = false, needsRefresh = false, version = 0;
    const allowedIds = new Set();
    function live() { return el.isConnected && options.isCurrent(); }
    function node(tag, text, cls) {
      const n = doc.createElement(tag);
      if (cls) n.className = cls;
      if (text !== undefined) n.textContent = String(text);
      return n;
    }
    for (const item of options.carriers || []) {
      if (!item || typeof item.id !== 'string' || !item.id || allowedIds.has(item.id)) continue;
      allowedIds.add(item.id);
      const option = node('option', item.name || 'Carrier name unavailable');
      option.value = item.id;
      carrier.appendChild(option);
    }
    function selection() {
      const periodEnd = weekEnd(start.value);
      if (!allowedIds.has(carrier.value) || !periodEnd) return null;
      return {carrier_id: carrier.value, period_start: start.value, period_end: periodEnd};
    }
    function matches(data, selected) {
      return data && selected && data.agency_id === options.agencyId &&
        data.carrier_id === selected.carrier_id && data.period_start === selected.period_start &&
        data.period_end === selected.period_end;
    }
    function say(text, kind = '') { message.textContent = text; message.dataset.kind = kind; }
    function buttons() {
      const ready = selection();
      carrier.disabled = busy; start.disabled = busy;
      previewBtn.disabled = busy || needsRefresh || !ready;
      createBtn.disabled = busy || needsRefresh || !matches(preview, ready) || preview.can_create !== true;
      refreshBtn.hidden = !needsRefresh; refreshBtn.disabled = busy;
    }
    function clearPreview() {
      preview = null;
      output.replaceChildren(node('p', allowedIds.size
        ? 'Select a carrier and start date to see the week’s billing.'
        : 'Add a carrier before starting weekly billing.', 'cloud-billing-placeholder'));
    }
    function invalidate() {
      version++;
      end.value = weekEnd(start.value);
      clearPreview();
      if (!needsRefresh) say('');
      buttons();
    }
    function reason(code) { return Object.prototype.hasOwnProperty.call(reasons, code) ? reasons[code] : 'This item is not eligible for billing.'; }
    function errorMessage(status) {
      if (status === 403) return 'You don’t have permission to perform this action.';
      if (status === 404) return 'This carrier is no longer available.';
      if (status === 409) return 'The billing details have changed.';
      if (status === 400 || status === 422) return 'Review the carrier and billing dates.';
      return 'We couldn’t preview billing right now. Please try again.';
    }
    function render(data) {
      output.replaceChildren();
      const summary = node('div', undefined, 'cloud-billing-summary');
      const metrics = [
        ['Carrier freight revenue', usd(data.total_gross_cents)],
        [data.fee_type === 'flat' ? 'Weekly flat fee' : 'Dispatch fee rate', data.fee_type === 'flat' ? usd(data.weekly_fee_cents) : `${data.fee_bps / 100}%`],
        ['Draft invoice total', usd(data.fee_cents)]
      ];
      for (const [label, value] of metrics) {
        const box = node('div'); box.append(node('small', label), node('strong', value)); summary.appendChild(box);
      }
      output.appendChild(summary);
      output.appendChild(node('h3', `Invoice lines (${data.lines.length})`));
      if (data.lines.length) {
        const wrap = node('div', undefined, 'cloud-billing-table-wrap');
        const table = node('table', undefined, 'cloud-billing-table');
        const head = node('thead'), hr = node('tr'), body = node('tbody');
        for (const title of ['Load or service', 'Delivery date', 'Route', 'Freight revenue', 'Dispatch fee']) {
          const column = node('th', title);
          column.scope = 'col';
          hr.appendChild(column);
        }
        head.appendChild(hr); table.append(head, body);
        for (const line of data.lines) {
          const tr = node('tr');
          const delivery = new Date(String(line.delivery_date || ''));
          const cells = [line.load_number || line.description || 'Weekly dispatch service', Number.isFinite(delivery.valueOf()) ? calendar.format(delivery) : '\u2014',
            [line.origin, line.destination].filter(Boolean).join(' \u2192 ') || '\u2014', usd(line.gross_cents), usd(line.fee_cents)];
          for (const cell of cells) tr.appendChild(node('td', cell));
          body.appendChild(tr);
        }
        wrap.appendChild(table); output.appendChild(wrap);
      }
      for (const [label, rows] of [['Excluded loads', data.excluded_loads], ['Blocked loads', data.blocked_loads]]) {
        if (!rows.length) continue;
        const block = node('div', undefined, 'cloud-billing-exclusions'), ul = node('ul');
        block.appendChild(node('h3', label));
        for (const row of rows) ul.appendChild(node('li', `${row.load_number || 'Load'} — ${reason(row.reason)}`));
        block.appendChild(ul); output.appendChild(block);
      }
      const decision = node('p', data.can_create ? 'This week is ready for a draft invoice.' : reason(data.block_reason), 'cloud-billing-decision');
      decision.dataset.ready = String(data.can_create); output.appendChild(decision);
    }
    async function request(path, method, payload) {
      if (!live()) throw new Error('Workspace changed');
      const token = options.getToken();
      if (!token) { const e = new Error('Session expired'); e.status = 401; throw e; }
      const headers = {Authorization: `Bearer ${token}`, 'X-Agency-ID': options.agencyId, Accept: 'application/json'};
      const init = {method, headers, cache: 'no-store', redirect: 'error'};
      if (payload) { headers['Content-Type'] = 'application/json'; init.body = JSON.stringify(payload); }
      const res = await (options.fetch || globalThis.fetch)(path, init);
      let data;
      try { data = await res.json(); } catch (_) { data = null; }
      if (!res.ok) {
        const e = new Error(errorMessage(res.status));
        e.status = res.status; throw e;
      }
      if (!data || typeof data !== 'object' || Array.isArray(data)) throw new Error('We couldn’t load your billing information. Please try again.');
      return data;
    }
    function signOut(error) {
      if (error.status === 401 && live()) { options.onUnauthorized(); return true; }
      return false;
    }
    async function runPreview(event) {
      event.preventDefault();
      const selected = selection();
      if (!live() || busy || needsRefresh || !selected) return;
      const ticket = ++version;
      clearPreview(); busy = true; say('Calculating the billing preview…'); buttons();
      try {
        const data = await request('/api/cloud/billing/preview?' + new URLSearchParams(selected), 'GET');
        if (!live() || ticket !== version) return;
        if (!matches(data, selected) || data.preview_only !== true || typeof data.can_create !== 'boolean' ||
          !['flat', 'percentage'].includes(data.fee_type) || !Array.isArray(data.lines) ||
          !Array.isArray(data.excluded_loads) || !Array.isArray(data.blocked_loads) ||
          !Number.isSafeInteger(data.fee_cents) || data.fee_cents < 0) throw new Error('Invalid billing preview');
        render(data); preview = data;
        say(data.can_create ? 'Review the charges before creating a draft.' : 'Review the billing requirements below.', data.can_create ? 'success' : 'warning');
      } catch (error) {
        if (!live() || ticket !== version || signOut(error)) return;
        clearPreview(); say(errorMessage(error.status), 'error');
      } finally { if (live()) { busy = false; buttons(); } }
    }
    async function create() {
      const selected = selection();
      if (!live() || busy || needsRefresh || !matches(preview, selected) || preview.can_create !== true) return;
      const ticket = ++version;
      clearPreview(); busy = true; say('Creating a draft invoice…'); buttons();
      let record;
      try {
        record = await request('/api/cloud/invoices', 'POST', selected);
        if (!live() || ticket !== version) return;
        if (!matches(record, selected) || record.status !== 'draft' || typeof record.id !== 'string' || !record.id ||
          !Number.isSafeInteger(record.fee_cents) || record.fee_cents < 0) throw new Error('Unconfirmed invoice response');
        needsRefresh = true;
        try {
          await options.refreshInvoices();
          if (!live()) return;
          needsRefresh = false;
          say(`Draft created for ${usd(record.fee_cents)}.`, 'success');
        } catch (error) {
          if (!live() || signOut(error)) return;
          say('Draft created, but the invoice list is out of date. Refresh invoices before continuing.', 'warning');
        }
      } catch (error) {
        if (!live() || ticket !== version || signOut(error)) return;
        if ([400, 403, 404, 409, 422].includes(error.status)) {
          say(`${errorMessage(error.status)} Run a new preview before creating a draft.`, 'error');
        } else {
          needsRefresh = true;
          say('We couldn’t confirm that the draft was saved. Refresh invoices and run a new preview before trying again.', 'warning');
        }
      } finally { if (live()) { busy = false; buttons(); } }
    }
    async function refresh() {
      if (!live() || busy || !needsRefresh) return;
      busy = true; buttons(); say('Refreshing invoices…');
      try {
        await options.refreshInvoices();
        if (!live()) return;
        needsRefresh = false; clearPreview(); say('Invoice list refreshed. Run a new preview before creating another draft.', 'success');
      } catch (error) {
        if (!live() || signOut(error)) return;
        say('Could not refresh invoices. Try refreshing the list again.', 'error');
      } finally { if (live()) { busy = false; buttons(); } }
    }
    carrier.addEventListener('change', invalidate);
    start.addEventListener('input', invalidate);
    start.addEventListener('change', invalidate);
    form.addEventListener('submit', runPreview);
    createBtn.addEventListener('click', create);
    refreshBtn.addEventListener('click', refresh);
    invalidate();
    return {invalidate};
  }
  return {markup, mount, weekEnd};
});
