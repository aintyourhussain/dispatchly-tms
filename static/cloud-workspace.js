

/* Dispatchly TMS agency workspace */

(() => {

  'use strict';



  const $ = id => document.getElementById(id);



  const esc = value =>

    String(value ?? '—').replace(

      /[&<>"']/g,

      c => ({

        '&': '&amp;', '<': '&lt;', '>': '&gt;',

        '"': '&quot;', "'": '&#39;'

      }[c])

    );



  function usd(cents) {
    if (typeof cents !== 'bigint' && !Number.isSafeInteger(cents)) return '—';
    const amount = BigInt(cents);
    const magnitude = amount < 0n ? -amount : amount;
    return `${amount < 0n ? '-' : ''}$${(magnitude/100n).toLocaleString('en-US')}.${String(magnitude%100n).padStart(2,'0')}`;
  }

  const statusLabels = {booked:'Booked',dispatched:'Dispatched',picked_up:'Picked Up',in_transit:'In Transit',
    delivered:'Delivered',cancelled:'Canceled',active:'Active',inactive:'Inactive',draft:'Draft',issued:'Issued',paid:'Paid',void:'Void'};
  const pretty = value => esc(statusLabels[value] || '—');
  const statusBadge = (value, label = statusLabels[value]) =>
    `<span class="workspace-status" data-status="${esc(statusLabels[value] ? value : '')}">${esc(label || '—')}</span>`;
  const invoiceLabel = row => row.status==='issued' && Number.isSafeInteger(row.recorded_payment_cents)
    && row.recorded_payment_cents>0 && row.recorded_payment_cents<row.fee_cents ? 'Partially Paid' : (statusLabels[row.status] || '—');
  const dateFormatter = new Intl.DateTimeFormat('en-US',{month:'short',day:'numeric',year:'numeric',timeZone:'UTC'});
  const date = value => {
    if (!value) return '—';
    const parsed = new Date(String(value).slice(0,10)+'T00:00:00Z');
    return Number.isNaN(parsed.getTime()) ? '—' : dateFormatter.format(parsed);
  };

  const icons = {

    overview: '<rect x="3" y="3" width="7" height="7" rx="1"/><rect x="14" y="3" width="7" height="7" rx="1"/><rect x="3" y="14" width="7" height="7" rx="1"/><rect x="14" y="14" width="7" height="7" rx="1"/>',
    loads: '<rect x="4" y="4" width="16" height="16" rx="2"/><path d="M4 9h16M8 13h3M8 17h7"/>',
    carriers: '<path d="M3 21V5l9-3 9 3v16M3 10h18M7 14h2m6 0h2m-10 4h2m6 0h2"/>',
    brokers: '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M7 9h6m-6 4h10M7 17h7"/>',
    billing: '<rect x="3" y="5" width="18" height="15" rx="2"/><path d="M3 9h18M7 15h5M16 15h2"/>',
    trucks: '<path d="M3 7h11v10H3zM14 11h4l3 3v3h-7zM6 17a2 2 0 1 0 4 0M16 17a2 2 0 1 0 4 0"/>',
    settings: '<circle cx="12" cy="12" r="3"/><path d="M12 2v4m0 12v4M2 12h4m12 0h4M5 5l3 3m8 8 3 3M19 5l-3 3m-8 8-3 3"/>',
    reports: '<path d="M4 20V10m5 10V4m5 16v-8m5 8V7"/>',
    pod: '<path d="M6 3h9l4 4v14H6zM9 13l2 2 4-4"/>',
    help: '<circle cx="12" cy="12" r="9"/><path d="M10 9a2 2 0 1 1 3 2c-1 .5-1 1-1 2m0 4h.01"/>',
    team: '<circle cx="9" cy="8" r="3"/><path d="M3 20v-2a6 6 0 0 1 12 0v2m1-14a3 3 0 1 1 0 6m1 2a5 5 0 0 1 4 5v1"/>',
    drivers: '<circle cx="12" cy="8" r="4"/><path d="M4 21v-2a8 8 0 0 1 16 0v2"/>',

  };



  const icon = name =>

    `<svg width="20" height="20" viewBox="0 0 24 24"

      fill="none" stroke="currentColor" stroke-width="1.7"

      stroke-linecap="round" stroke-linejoin="round"

      aria-hidden="true">${icons[name]}</svg>`;



  const groups = [
    ['Overview', [['overview', 'Dashboard']]],
    ['Operations', [['loads', 'Loads'], ['carriers', 'Carriers'], ['brokers', 'Brokers'], ['trucks', 'Fleet'], ['drivers', 'Drivers'], ['pod', 'POD Management']]],
    ['Finance', [['billing', 'Billing & Invoices'], ['reports', 'Reports & Analytics']]],
    ['Administration', [['team', 'Team Management'], ['settings', 'Settings']]],
    ['Support', [['help', 'Help & Support']]],
  ];
  const pages = groups.flatMap(([, links]) => links);
  const searchable = {loads:'loads',carriers:'carriers',brokers:'brokers',trucks:'trucks',drivers:'drivers',billing:'invoices',pod:'deliveries'};

  const finance = new Set([

    'owner', 'manager', 'accountant'

  ]);

  const carrierEditors = new Set(['owner', 'manager']);

  let carrierSaving = false;
 
  const brokerEditors = new Set(['owner', 'manager']);
  let brokerSaving = false;
  const loadEditors = new Set(['owner', 'manager']);
  let loadSaving = false;
  const fleetEditors = new Set(['owner', 'manager']);
  let fleetSaving = false;
  let assignmentSaving = false;
// E4 — POD Management
const podReaders = new Set([
  'owner', 'manager', 'dispatcher', 'accountant'
]);

const podUploaders = new Set([
  'owner', 'manager', 'dispatcher'
]);

const podReviewers = new Set([
  'owner', 'manager'
]);

const POD_MAX_BYTES = 6 * 1024 * 1024;

let podContext = null;
let podReviewContext = null;
let podBusy = false;
let podPreviewUrl = null;
  // Task 6C.3E-D4 — Workflow UI permissions
const workflowEditors = new Set([
  'owner', 'manager', 'dispatcher'
]);

const workflowCancelEditors = new Set([
  'owner', 'manager'
]);

const workflowReaders = new Set([
  'owner', 'manager', 'dispatcher', 'accountant'
]);

let workflowSaving = false;
let workflowOperation = null;
let workflowHistoryRequest = null;
  const operations = new Set([

    'owner', 'manager', 'dispatcher', 'accountant'

  ]);



  let state = null;

  let revision = 0;



  function allowed(page) {
    if (!state) return false;
    if (page === 'overview' || page === 'help') return true;
    if (page === 'settings') return !!state.role;
    if (page === 'team') return state.role === 'owner';
    if (page === 'billing' || page === 'reports') return finance.has(state.role);
    return operations.has(state.role);
  }

  function setMenu(open) {
    $('cloud-shell').classList.toggle('mobile-nav-open', open);
    $('cloud-menu-toggle').setAttribute('aria-expanded', String(open));
  }

  function navigation() {
    $('cloud-nav').innerHTML = groups.map(([group, links]) => {
      const visible = links.filter(([page]) => allowed(page));
      if (!visible.length) return '';
      return `<section class="workspace-nav-group" aria-label="${esc(group)}"><h2>${esc(group)}</h2>
        ${visible.map(([page, name]) => `<button type="button" class="nav-btn ${state.page === page ? 'active' : ''}"
           data-cloud-page="${page}" ${state.page === page ? 'aria-current="page"' : ''}>
           ${icon(page)}<span>${esc(name)}</span></button>`).join('')}</section>`;
    }).join('');
    $('cloud-breadcrumb').textContent = pages.find(([page]) => page === state.page)?.[1] || 'Dashboard';
    document.title = $('cloud-breadcrumb').textContent + ' | Dispatchly TMS';
    const scope = searchable[state.page];
    $('cloud-search-box').hidden = !scope;
    if (scope) {
      $('cloud-search').placeholder = `Search ${scope}`;
      $('cloud-search').setAttribute('aria-label', `Search ${scope} on this page`);
    }
  }

  function title(section, heading, subtitle = '') {
    return `<div class="page-header"><div><h1>${esc(heading)}</h1>
      ${subtitle ? `<p>${esc(subtitle)}</p>` : ''}</div></div>`;
  }

  function table(columns, rows, emptyMessage = 'No matching items found.') {

    return `

      <div class="card">

        <div class="table-wrap">

          <table class="data-table">

            <thead>

              <tr>

                ${columns.map(c => `<th scope="col">${esc(c)}</th>`).join('')}

              </tr>

            </thead>

            <tbody>

              ${rows.length

                ? rows.join('')

                : `<tr><td colspan="${columns.length}">

                    <div class="record-empty">

                      ${esc(emptyMessage)}

                    </div>

                   </td></tr>`

              }

            </tbody>

          </table>

        </div>

      </div>

    `;

  }



  function filtered(rows, fields) {

    const query = state.search.trim().toLowerCase();

    if (!query) return rows;



    return rows.filter(row =>

      fields.some(field =>

        String(row[field] ?? '')

          .toLowerCase().includes(query)

      )

    );

  }



  function carrierNames() {

    const names = new Map();



    for (const row of state.records.carriers || []) {

      if (row?.carrier_id) {

        names.set(

          row.carrier_id,

          row.carrier?.legal_name || 'Carrier unavailable'

        );

      }

    }



    return names;

  }



  function metric(label, value, note = '') {
    return `<article class="card stat-card"><div class="stat-label">${esc(label)}</div>
      <strong class="stat-value">${esc(value)}</strong>${note ? `<small>${esc(note)}</small>` : ''}</article>`;
  }

  const activeLoad = load => ['booked', 'dispatched', 'picked_up', 'in_transit'].includes(load.status);
  const deliveredLoad = load => load.status === 'delivered';
  const sumCents = (rows, get) => rows.reduce((total, row) => {
    const amount = get(row);
    return Number.isSafeInteger(amount) ? total + BigInt(amount) : total;
  }, 0n);

  function invoiceMetrics(invoices) {
    const issued = invoices.filter(invoice => ['issued','paid'].includes(invoice.status));
    const known = issued.filter(invoice => Number.isSafeInteger(invoice.recorded_payment_cents)
      && Number.isSafeInteger(invoice.fee_cents));
    return {
      earnings:sumCents(issued, invoice => invoice.fee_cents),
      received:sumCents(known, invoice => invoice.recorded_payment_cents),
      outstanding:sumCents(known.filter(invoice => invoice.status === 'issued'), invoice => invoice.fee_cents-invoice.recorded_payment_cents),
      unknown:issued.length-known.length,
    };
  }

  function overview() {
    const {loads=[],carriers=[],trucks=[],drivers=[],invoices=[]} = state.records;
    const agency = state.agencies.find(item => item.id === state.agencyId);
    const delivered = loads.filter(deliveredLoad);
    const active = loads.filter(activeLoad);
    const pending = delivered.filter(load => load.pod_status !== 'verified');
    const countActive = items => items.filter(item => item.status === 'active').length;
    const canSeeFinance = finance.has(state.role);
    const balances = invoiceMetrics(invoices);
    const today = new Date();
    const day = [today.getFullYear(), String(today.getMonth()+1).padStart(2,'0'), String(today.getDate()).padStart(2,'0')].join('-');
    const schedule = (field, records) => records.filter(load => load[field] && load[field] >= day)
      .sort((a,b) => a[field].localeCompare(b[field])).slice(0,4);
    const stops = (label, field, records) => `<section class="card overview-schedule"><h3>${label}</h3>
      ${records.length ? `<ul>${records.map(load => `<li><div><strong>${esc(load.load_number)}</strong>
      <small>${esc(field === 'pickup_date' ? load.origin : load.destination)}</small></div>
      <time datetime="${esc(load[field])}">${date(load[field])}</time></li>`).join('')}</ul>`
      : '<p>No upcoming stops in this view.</p>'}</section>`;
    const rows = loads.slice(0,6).map(load => `<tr><td><strong>${esc(load.load_number)}</strong></td>
      <td>${esc(load.origin)} → ${esc(load.destination)}</td><td>${date(load.pickup_date)}</td>
      <td>${usd(load.gross_cents)}</td><td>${statusBadge(load.status)}</td></tr>`);
    return title('', 'Dashboard', agency?.name || 'Agency workspace') + `
      <section class="overview-section" aria-label="Operations summary">
        <div class="cloud-section-head"><h2>Operations</h2>
        <button class="btn primary" type="button" data-cloud-page="loads">View Loads</button></div>
        <div class="stat-grid overview-metrics">
          ${metric('Active carriers', countActive(carriers))}
          ${metric('Active trucks', countActive(trucks))}
          ${metric('Active drivers', countActive(drivers))}
          ${metric('Active loads', active.length)}
          ${metric('Delivered loads', delivered.length)}
          ${metric('Pending PODs', pending.length)}
        </div></section>
      ${canSeeFinance ? `<section class="overview-section" aria-label="Financial summary">
        <div class="cloud-section-head"><h2>Financial overview</h2>
        <button class="btn small" type="button" data-cloud-page="reports">View Reports</button></div>
        <div class="stat-grid overview-finance">
        ${metric('Carrier gross freight revenue', usd(sumCents(delivered, load => load.gross_cents)), 'Delivered loads')}
        ${metric('Agency dispatch earnings', usd(balances.earnings), 'Issued and paid invoices')}
        ${metric('Outstanding invoice balance', usd(balances.outstanding), balances.unknown ? 'Excludes unknown balances' : '')}
        ${metric('Recorded payments', usd(balances.received))}
        </div></section>` : ''}
      <p class="cloud-footnote overview-scope">Overview uses recent loads and invoices and the carrier and fleet listings available here.${canSeeFinance ? ' Use Reports &amp; Analytics for full-period totals.' : ''}</p>
      <div class="overview-stops">
        ${stops('Upcoming pickups','pickup_date',schedule('pickup_date',active.filter(load => ['booked','dispatched'].includes(load.status))))}
        ${stops('Upcoming deliveries','delivery_date',schedule('delivery_date',active))}
      </div>
      <div class="cloud-section-head"><h2>Recent loads</h2></div>
      <section class="overview-recent" aria-label="Recent loads">
        ${table(['Load #','Route','Pickup','Gross freight','Status'], rows, 'Your recent loads will appear here.')}
      </section>`;
  }

// E4 — POD actions in the existing Workflow column

function podActions(loadRecord) {
  if (!podReaders.has(state.role)) return '';

  const status = String(
    loadRecord.pod_status || 'pending'
  );

  const statusClass = [
    'pending',
    'uploaded',
    'verified'
  ].includes(status)
    ? `cloud-pod-status-${status}`
    : '';

  return `
    <div class="cloud-pod-inline">
      <span class="cloud-pod-status ${statusClass}">
        ${esc(({pending:'Awaiting POD',uploaded:'Awaiting review',verified:'Verified'})[status] || 'POD unavailable')}
      </span>

      <button type="button"
              class="btn small"
              data-cloud-pod-open="${esc(loadRecord.id)}">
        View POD
      </button>
    </div>
  `;
}

function loadsPage() {
  const truckNames = new Map(
  (state.records.trucks || []).map(
    truck => [truck.id, truck.unit_number]
  )
);

const driverNames = new Map(
  (state.records.drivers || []).map(
    driver => [driver.id, driver.name]
  )
);
  const canManage = loadEditors.has(state.role);

  const carriers = carrierNames();

  const brokers = new Map(
    (state.records.brokers || [])
      .map(broker => [broker.id, broker.name])
  );

  const rows = filtered(
    state.records.loads || [],
    ['load_number', 'origin', 'destination', 'status']
  ).filter(load => !state.loadFilter || load.status===state.loadFilter).map(load => {
    const isBooked =
      String(load.status || '').toLowerCase() === 'booked';

    const canEdit = canManage && isBooked && load.id;

    const action = canEdit
  ? `
    <div class="cloud-resource-actions">
      <button type="button"
              class="btn small"
              data-cloud-load-edit="${esc(load.id)}">
        Edit Load
      </button>

      <button type="button"
              class="btn small"
              data-cloud-assignment-open="${esc(load.id)}">
        ${load.truck_id && load.driver_id
          ? 'Change Assignment'
          : 'Assign Truck & Driver'}
      </button>
    </div>
  `
  : '—';

    return `
      <tr>
        <td>
          <strong>${esc(load.load_number)}</strong>
        </td>
        <td>
          ${esc(
            carriers.get(load.carrier_id) ||
            load.carrier_id
          )}
        </td>
        <td>
          ${esc(
            brokers.get(load.broker_id) ||
            load.broker_id
          )}
        </td>
        <td>
          ${esc(load.origin)} →
          ${esc(load.destination)}
        </td>
        <td>
          ${date(load.pickup_date)} /
          ${date(load.delivery_date)}
        </td>
        <td>${usd(load.gross_cents)}</td>
        <td>${statusBadge(load.status)}</td>
        <td>${action}</td>
        <td>
  ${loadWorkflowActions(load)}
  ${podActions(load)}
</td>
        <td>
        ${esc(
          truckNames.get(load.truck_id) ||
          (load.truck_id ? 'Assigned truck' : 'Unassigned')
  )}
  /
        ${esc(
          driverNames.get(load.driver_id) ||
          (load.driver_id ? 'Assigned driver' : 'Unassigned')
  )}
</td>
      </tr>
    `;
  });

  const activeCarriers = (state.records.carriers || [])
    .filter(row =>
      row.carrier_id &&
      String(row.status || '').toLowerCase() === 'active'
    );

  const hasBrokers = (state.records.brokers || [])
    .some(row => row.id);

  const canCreate = activeCarriers.length > 0 && hasBrokers;

  const creation = canManage
    ? `
      <div class="cloud-load-toolbar">
        <button type="button"
                data-cloud-load-add
                ${canCreate ? '' : 'disabled'}
                title="${canCreate
                  ? 'Create a new load'
                  : 'An active carrier and broker are required'}">
          Create Load Manually
        </button>
        <button type="button" data-cloud-rate-import ${canCreate ? '' : 'disabled'}>Import Rate Confirmation with AI</button>
      </div>
      ${canCreate ? '' : `
        <div class="notice">
          Add an active carrier and a broker before
          creating your first load.
        </div>
      `}
    `
    : '';
  const filter = `<label class="workspace-select-filter">Load status
    <select id="workspace-load-filter">
      <option value="">All statuses</option>
      ${['booked','dispatched','picked_up','in_transit','delivered','cancelled'].map(value =>
        `<option value="${value}" ${state.loadFilter===value?'selected':''}>${statusLabels[value]}</option>`).join('')}
    </select>
  </label>`;

return title(
  'DISPATCH / LOAD REGISTER',
  'Loads',
  'Create and manage loads for the selected agency.',
  canManage
    ? 'LOAD MANAGEMENT'
    : 'READ ONLY'
) +
  `<div class="workspace-list-tools">${filter}${creation}</div>` +
  table(
    [
      'Load #',
      'Carrier',
      'Broker',
      'Route',
      'Pickup / Delivery',
      'Gross',
      'Status',
      'Action',
      'Workflow', 'Truck / Driver',
    ],
    rows
  );
}

// =============================================
// TASK 6C.3E-D4 — LOAD WORKFLOW ACTIONS
// =============================================

function workflowReadable(status) {
  return String(status ?? '')
    .replaceAll('_', ' ')
    .replace(/\b\w/g, letter => letter.toUpperCase());
}

function workflowAllowedTargets(status, role) {
  if (!workflowEditors.has(role)) return [];

  const normal = {
    booked: ['dispatched'],
    dispatched: ['picked_up'],
    picked_up: ['in_transit', 'delivered'],
    in_transit: ['delivered'],
    delivered: [],
    cancelled: []
  };

  const options = [...(normal[status] || [])];

  if (
    workflowCancelEditors.has(role) &&
    ['booked', 'dispatched'].includes(status)
  ) {
    options.push('cancelled');
  }

  return options;
}

function workflowButtonLabel(status) {
  const labels = {
    dispatched: 'Mark Dispatched',
    picked_up: 'Mark Picked Up',
    in_transit: 'Mark In Transit',
    delivered: 'Mark Delivered',
    cancelled: 'Cancel Load'
  };

  return labels[status] || workflowReadable(status);
}

function loadWorkflowActions(load) {
  if (!workflowReaders.has(state.role)) {
    return '—';
  }

  const buttons = workflowAllowedTargets(
    load.status,
    state.role
  ).map(nextStatus => `
    <button
      type="button"
      class="btn small"
      data-cloud-status-open="${esc(load.id)}"
      data-cloud-status-next="${esc(nextStatus)}">
      ${esc(workflowButtonLabel(nextStatus))}
    </button>
  `).join('');

  return `
    <div class="cloud-workflow-actions">
      ${buttons}

      <button
        type="button"
        class="btn small"
        data-cloud-history-open="${esc(load.id)}">
        View History
      </button>
    </div>
  `;
}


function carriersPage() {

  const canManage = carrierEditors.has(state.role);

  const query = state.search.trim().toLowerCase();



  const rows = (state.records.carriers || [])

    .filter(row =>

      !query ||

      [

        row.carrier?.legal_name,

        row.carrier?.usdot,

        row.carrier?.mc,

        row.status,

        row.fee_type

      ].some(value =>

        String(value ?? '')

          .toLowerCase().includes(query)

      )

    )

    .map(row => {

      let pricing = 'Not configured';



      if (

        row.fee_type === 'percentage' &&

        Number.isFinite(Number(row.fee_bps))

      ) {

        pricing =

          (Number(row.fee_bps) / 100).toFixed(2) + '%';

      }



      if (

        row.fee_type === 'flat' &&

        Number.isFinite(Number(row.weekly_fee_cents))

      ) {

        pricing =

          usd(row.weekly_fee_cents) + ' / week';

      }




const carrierId = row.carrier_id || row.carrier?.id;

const editButton = !canManage
  ? '—'
  : !carrierId
    ? '<span>Actions unavailable</span>'
    : `<button type="button"
         class="btn small"
         data-cloud-carrier-edit="${esc(carrierId)}">
         Edit Pricing
       </button>
       <button type="button" class="btn small"
         data-cloud-carrier-app-access="${esc(carrierId)}">Mobile App Access</button>
       <button type="button" class="btn small cloud-carrier-delete"
         data-cloud-carrier-delete="${esc(carrierId)}">Delete</button>`;




      return `

        <tr>

          <td>

            <strong>

              ${esc(row.carrier?.legal_name || 'Unnamed carrier')}

            </strong>

          </td>

          <td>${esc(row.carrier?.usdot)}</td>

          <td>${esc(row.carrier?.mc)}</td>

          <td>${esc(pricing)}</td>

          <td>${statusBadge(row.status)}</td>

          <td>${editButton}</td>

        </tr>

      `;

    });



  const toolbar = canManage

    ? `

      <div class="cloud-carrier-toolbar">

        <button type="button"

                class="btn cloud-carrier-primary"

                data-cloud-carrier-add>

          Add Carrier

        </button>

      </div>

    `

    : '';



  return title(

    'CARRIER MANAGEMENT',

    'Carriers',

    'Authorized carrier relationships and dispatch pricing.'

  ) +

  toolbar +

  table(

    [

      'Carrier',

      'USDOT',

      'MC',

      'Dispatch fee',

      'Status',

      'Action'

    ],

    rows

  );

}





  
function brokersPage() {
  const canManage = brokerEditors.has(state.role);

  const rows = filtered(
    state.records.brokers || [],
    ['name', 'mc', 'email', 'phone']
  ).map(broker => {
    const brokerId = broker.id;

    const action = !canManage
      ? '—'
      : !brokerId
        ? 'Missing broker ID'
        : `
          <button type="button"
                  class="btn small"
                  data-cloud-broker-edit="${esc(brokerId)}">
            Edit Broker
          </button>
        `;

    return `
      <tr>
        <td><strong>${esc(broker.name)}</strong></td>
        <td>${esc(broker.mc)}</td>
        <td>${esc(broker.email)}</td>
        <td>${esc(broker.phone)}</td>
        <td>${action}</td>
      </tr>
    `;
  });

  const toolbar = canManage
    ? `
      <div class="cloud-broker-toolbar">
        <button type="button"
                class="btn cloud-broker-primary"
                data-cloud-broker-add>
          Add Broker
        </button>
      </div>
    `
    : '';

  return title(
    'BROKER MANAGEMENT',
    'Brokers',
    'Manage broker contacts for the selected agency.'
  ) +
  toolbar +
  table(
    ['Broker', 'MC', 'Email', 'Phone', 'Action'],
    rows
  );
}


function billingInvoiceTable() {
  const carriers = carrierNames();
  const invoices = state.records.invoices || [];
  const balances = invoiceMetrics(invoices);
  const summary = `<div class="stat-grid overview-finance billing-metrics">
    ${metric('Draft dispatch fees', usd(sumCents(invoices.filter(i=>i.status==='draft'), i=>i.fee_cents)))}
    ${metric('Recorded payments', usd(balances.received))}
    ${metric('Outstanding balance', usd(balances.outstanding))}
  </div><p class="cloud-billing-footnote">Most recent 100 invoices.${balances.unknown ? ' Some historical balances are unavailable.' : ''}</p>`;
  const query = state.search.trim().toLowerCase();
  const rows = invoices.filter(invoice => [invoice.invoice_number, carriers.get(invoice.carrier_id),
    invoiceLabel(invoice)].some(value => String(value || '').toLowerCase().includes(query))).map(invoice => {
    const id = esc(invoice.id);
    const tracked = Number.isSafeInteger(invoice.recorded_payment_cents);
    const knownFee = Number.isSafeInteger(invoice.fee_cents) && invoice.fee_cents >= 0;
    const payable = invoice.status==='issued' && tracked && knownFee && invoice.recorded_payment_cents<invoice.fee_cents;
    const canVoid = ['owner','manager'].includes(state.role) && (invoice.status==='draft' || (invoice.status==='issued' && tracked && invoice.recorded_payment_cents===0));
    const canPdf = invoice.status==='draft' || !!invoice.invoice_number;
    const balance = invoice.status==='void' ? usd(0) : (['issued','paid'].includes(invoice.status) && tracked && knownFee ? usd(invoice.fee_cents-invoice.recorded_payment_cents) : '—');
    const action = (name,label) => `<button type="button" class="btn small ${name==='void'?'workspace-danger':''}" data-invoice-action="${name}" data-invoice-id="${id}">${label}</button>`;
    return `<tr><td><strong>${esc(invoice.invoice_number || (invoice.status==='draft'?'Draft invoice':'Unnumbered invoice'))}</strong></td>
      <td>${esc(carriers.get(invoice.carrier_id) || 'Carrier unavailable')}</td>
      <td>${date(invoice.period_start)} – ${date(invoice.period_end)}</td>
      <td>${usd(invoice.total_gross_cents)}</td><td>${usd(invoice.fee_cents)}</td>
      <td>${tracked?usd(invoice.recorded_payment_cents):'—'}</td><td>${balance}</td>
      <td>${statusBadge(invoice.status, invoiceLabel(invoice))}</td>
      <td><div class="cloud-invoice-actions">${canPdf?action('pdf',invoice.status==='draft'?'Preview PDF':'Download PDF'):''}${invoice.status==='draft'?action('issue','Issue Invoice'):''}${payable?action('payment','Record Payment'):''}${action('history','History')}${canVoid?action('void','Void'):''}</div></td></tr>`;
  });
  return `<div class="cloud-section-head"><h2>Invoices</h2></div>` + summary +
    table(['Invoice','Carrier','Billing period','Gross freight','Dispatch fee','Recorded','Balance','Status','Actions'], rows, 'No invoices found.');
}

function billingPage() {
  const composer = (
    finance.has(state.role)
    && window.DispatchlyBilling
  )
    ? window.DispatchlyBilling.markup()
    : '<p>Weekly billing is temporarily unavailable.</p>';

  return title(
    'FINANCE / WEEKLY BILLING',
    'Billing & Invoices',
    'Preview charges, issue invoices and record payments.',
    'BILLING'
  )
  + composer
  + '<div id="cloud-billing-invoice-list">'
  + billingInvoiceTable()
  + '</div>';
}



// Task 6C.3E-C3 — Fleet directory pages

function fleetPage(kind) {
  const isTruck = kind === 'trucks';
  const canManage = fleetEditors.has(state.role);
  const carrierMap = carrierNames();

  const rows = filtered(
    state.records[kind] || [],
    isTruck
      ? ['unit_number', 'equipment', 'status']
      : ['name', 'phone', 'status']
  ).map(item => {
    const name = isTruck
      ? item.unit_number
      : item.name;

    const detail = isTruck
      ? item.equipment
      : item.phone;

    const edit = canManage
      ? `
        <button type="button"
                class="btn small"
                data-cloud-fleet-edit="${esc(item.id)}"
                data-cloud-fleet-kind="${kind}">
          Edit
        </button>
      `
      : '—';

    return `
      <tr>
        <td><strong>${esc(name)}</strong></td>
        <td>${esc(
          carrierMap.get(item.carrier_id) ||
          'Carrier unavailable'
        )}</td>
        <td>${esc(detail)}</td>
        <td>${statusBadge(item.status)}</td>
        <td>${edit}</td>
      </tr>
    `;
  });

  const hasCarrier = (state.records.carriers || [])
    .some(row =>
      row.carrier_id &&
      row.status === 'active'
    );

  const toolbar = canManage
    ? `
      <div class="cloud-fleet-toolbar">
        <button type="button"
                data-cloud-fleet-add="${kind}"
                ${hasCarrier ? '' : 'disabled'}>
          Add ${isTruck ? 'Truck' : 'Driver'}
        </button>
      </div>
      ${hasCarrier ? '' : `
        <div class="notice">
          Register an active carrier first.
        </div>
      `}
    `
    : '';

  return title(
    'FLEET MANAGEMENT',
    isTruck ? 'Fleet Management' : 'Drivers',
    'Manage the equipment and drivers assigned to your carriers.'
  ) +
  toolbar +
  table(
    [
      isTruck ? 'Unit Number' : 'Driver Name',
      'Carrier',
      isTruck ? 'Equipment' : 'Phone',
      'Status',
      'Action'
    ],
    rows
  );
}

function trucksPage() {
  return fleetPage('trucks');
}

function driversPage() {
  return fleetPage('drivers');
}


  function podPage() {
    const names = carrierNames();
    const counts = {pending:0, uploaded:0, verified:0};
    const deliveries = (state.records.loads || []).filter(deliveredLoad);
    for (const item of deliveries) {
      const status = item.pod_status || 'pending';
      if (status in counts) counts[status]++;
    }
    const stages = [['all','All deliveries',deliveries.length], ['pending','Awaiting POD',counts.pending],
      ['uploaded','Awaiting review',counts.uploaded], ['verified','Verified',counts.verified]];
    const rows = filtered(deliveries.map(load => ({...load, carrier_name:names.get(load.carrier_id)})),
      ['load_number','carrier_name','origin','destination'])
      .filter(load => state.podFilter==='all' || (load.pod_status || 'pending')===state.podFilter).map(load => `<tr>
      <td><strong>${esc(load.load_number)}</strong></td><td>${esc(load.carrier_name || 'Carrier unavailable')}</td>
      <td>${esc(load.destination)}</td><td>${date(load.delivery_date)}</td><td>${podActions(load)}</td></tr>`);
    return title('', 'POD Management', 'Track proof of delivery for completed loads.') +
      `<div class="workspace-filters" role="group" aria-label="Filter deliveries">${stages.map(([status,label,count]) =>
        `<button type="button" class="btn small" aria-pressed="${state.podFilter===status}" data-pod-filter="${status}">${label} <span>${count}</span></button>`).join('')}</div>` +
      table(['Load #','Carrier','Destination','Delivery','Proof of delivery'], rows, 'No deliveries match this view.');
  }

  function helpPage() {
    const items = [
      ['loads','Manage loads','Create or update loads and review dispatch progress.'],
      ['pod','Proof of delivery','Find delivered loads and check which documents still need review.'],
      ['billing','Billing & Invoices','Preview weekly dispatch fees and manage invoice payments.'],
      ['team','Team Management','Invite team members and manage agency permissions.'],
      ['settings','Account settings','View your account and agency details.'],
    ];
    return title('', 'Help & Support', 'Find the right place to get things done.') + `
      <div class="workspace-help">${items.filter(([page]) => allowed(page)).map(([page,label,description]) =>
        `<section class="card card-pad"><h2>${esc(label)}</h2><p>${esc(description)}</p>
          <button type="button" class="btn small" data-cloud-page="${page}">Open ${esc(label)}</button></section>`).join('')}
      <section class="card card-pad"><h2>Need access?</h2><p>Contact your agency owner if you need a different role or access to another carrier.</p></section></div>`;
  }

$('cloud-menu-toggle').addEventListener('click', () => {
  setMenu($('cloud-menu-toggle').getAttribute('aria-expanded')!=='true');
});
document.addEventListener('keydown', event => {
  const accountMenu=$('cloud-account-menu');
  if (event.key==='Escape' && accountMenu.open) {
    accountMenu.open=false;
    accountMenu.querySelector('summary').focus();
  }
  if (event.key==='Escape' && $('cloud-menu-toggle').getAttribute('aria-expanded')==='true') {
    setMenu(false);
    $('cloud-menu-toggle').focus();
  }
});
document.addEventListener('click', event => {
  const accountMenu=$('cloud-account-menu');
  if (accountMenu.open && !accountMenu.contains(event.target)) accountMenu.open=false;
});
$('cloud-page-root').addEventListener('click', event => {
  const button=event.target.closest('[data-pod-filter]');
  if (!button || state?.page!=='pod') return;
  const value=button.dataset.podFilter;
  state.podFilter=value;
  draw();
  $('cloud-page-root').querySelector('[data-pod-filter][aria-pressed="true"]')?.focus();
});
$('cloud-page-root').addEventListener('change', event => {
  if (state?.page!=='loads' || event.target.id!=='workspace-load-filter') return;
  state.loadFilter = event.target.value;
  draw();
  $('workspace-load-filter')?.focus();
});

  function draw() {
    if (!state) return;
    navigation();
    const root = $('cloud-page-root');
    if (['settings','team','reports'].includes(state.page)) {
      const {page, agencyId:agency, role, accountEmail, memberships} = state;
      const captured = state, rev = revision;
      const agencyItem = state.agencies.find(item => item.id===agency);
      root.innerHTML = title('', pages.find(([key])=>key===page)[1]) + '<div id="final-page-content"></div>';
      const content = $('final-page-content');
      const ctx = {
        page, agency, role, name:agencyItem?.name || 'Agency', email:accountEmail,
        subscription:memberships.find(item => (item.agency_id || item.id)===agency),
        carriers:state.records.carriers || [],
        current:()=>state===captured && state.agencyId===agency && state.role===role && state.page===page && revision===rev && content.isConnected,
        token:()=>captured.getToken(),
        unauthorized:()=>captured.onSignOut(),
        onJoin:captured.onJoin,
        onRename:name=>{
          if(!ctx.current() || !agencyItem)return;
          agencyItem.name=name;
          const option=Array.from($('cloud-agencies').options).find(item=>item.value===agency);
          if(option) option.textContent=name;
        },
      };
      if (!window.DispatchlyFinal) {content.textContent='This page is temporarily unavailable.';return;}
      if (page==='reports') window.DispatchlyFinal.mountReports(content,ctx);
      else window.DispatchlyFinal.mountSettings(content,ctx);
      return;
    }
    if (state.page==='overview' && !operations.has(state.role)) {
      root.innerHTML = title('', 'Dashboard', state.agencies.find(item=>item.id===state.agencyId)?.name || '') +
        '<div class="card card-pad"><h2>Welcome to your workspace</h2><p>View your account details in Settings. Contact your agency owner if you need access to loads, carriers or billing.</p><button type="button" data-cloud-page="settings" class="btn primary">Go to Settings</button></div>';
      return;
    }
    const views = {overview, loads:loadsPage, carriers:carriersPage, brokers:brokersPage, billing:billingPage,
      trucks:trucksPage, drivers:driversPage, pod:podPage, help:helpPage};
    root.innerHTML = views[state.page]();

// B4 — Mount authorized cloud billing composer.
if (
  state.page === 'billing'
  && finance.has(state.role)
  && window.DispatchlyBilling
) {
  const billingRoot = document.getElementById(
    'cloud-billing-composer'
  );

  if (billingRoot) {
    const billingState = state;
    const billingAgency = state.agencyId;
    const billingRole = state.role;
    const billingRevision = revision;
    const names = carrierNames();

    const isCurrent = () => (
      state === billingState
      && state.agencyId === billingAgency
      && state.role === billingRole
      && state.page === 'billing'
      && revision === billingRevision
      && billingRoot.isConnected
    );
    // B56/B6: delegated, agency-bound invoice actions.
    const invoiceListRoot = document.getElementById('cloud-billing-invoice-list');
    const invoiceActions = window.DispatchlyInvoiceActions;
    const refreshInvoiceList = async () => {
      if (!isCurrent()) return;
      const invoices = await apiGet('/api/cloud/invoices');
      if (!isCurrent()) return;
      if (!Array.isArray(invoices)) throw new Error('We couldn’t load your invoices. Please try again.');
      state.records.invoices = invoices;
      invoiceListRoot.innerHTML = billingInvoiceTable();
    };
    invoiceActions?.mount(invoiceListRoot, {
      isCurrent, agencyId: billingAgency,
      getToken: () => isCurrent() ? billingState.getToken() : null,
      onUnauthorized: () => { if (isCurrent()) billingState.onSignOut(); },
      refresh: refreshInvoiceList,
      getInvoice: id => (state.records.invoices || []).find(i => i.id === id)
    });

    window.DispatchlyBilling.mount(
      billingRoot,
      {
        agencyId: billingAgency,

        role: billingRole,

        carriers: (
  state.records.carriers || []
)
.filter(carrier =>
  typeof carrier.carrier_id === 'string'
  && carrier.carrier_id.trim() !== ''
)
.map(carrier => ({
  id: carrier.carrier_id,

  name: carrier.carrier?.legal_name
    || names.get(carrier.carrier_id)
    || 'Carrier unavailable'
})),

        getToken: () => (
          isCurrent()
            ? billingState.getToken()
            : null
        ),

        isCurrent,

        onUnauthorized: () => {
          if (isCurrent()) {
            billingState.onSignOut();
          }
        },

        refreshInvoices: async () => {
          if (!isCurrent()) {
            throw new Error(
              'Switch back to this agency and try again.'
            );
          }

          const invoices = await apiGet(
            '/api/cloud/invoices'
          );

          if (!isCurrent()) return;

          if (!Array.isArray(invoices)) {
            throw new Error(
              'We couldn’t load your invoices. Please try again.'
            );
          }

          state.records.invoices = invoices;

          const invoiceList =
            document.getElementById(
              'cloud-billing-invoice-list'
            );

          if (invoiceList) {
            invoiceList.innerHTML =
              billingInvoiceTable();
          }
        }
      }
    );
  }
}

  }



  // Keep actionable business validation while filtering technical provider details.
  function requestMessage(status, detail, fallback) {
    if (status===401) return 'Your session has expired. Please sign in again.';
    if (status===403) return 'You don’t have permission to perform this action.';
    if (status===429) return 'Please wait a moment and try again.';
    if (status===503 && detail?.code==='carrier_app_access_setup_incomplete') return 'Mobile App Access setup is incomplete. Contact your administrator.';
    if (status>=500 && !fallback) return 'The service is temporarily unavailable. Please try again.';
    if (typeof detail==='string' && detail.length<=280 && !/\b(?:api|database|jwt|uuid|rpc|rls|sql|supabase|fastapi|sqlite|migration|schema|provider|development)\b|\b[0-9a-f]{8}-[0-9a-f]{4}-|https?:\/\//i.test(detail) &&
      (status<500 || /try again|same file|refresh/i.test(detail))) return detail;
    if (fallback) return fallback;
    if (status===404) return 'This item is no longer available. Refresh and try again.';
    if (status===422) return 'Check the information you entered and try again.';
    return 'We couldn’t complete your request. Please try again.';
  }

  async function apiGet(path) {

    const accessToken = state?.getToken?.();



    if (!accessToken) {

      const error = new Error(

        'Your session has ended. Please sign in again.'

      );

      error.status = 401;

      throw error;

    }



    const response = await fetch(path, {

      cache: 'no-store',

      headers: {

        Authorization: `Bearer ${accessToken}`,

        'X-Agency-ID': state.agencyId

      }

    });



    const result = await response.json()

      .catch(() => ({}));



    if (!response.ok) {

      const error = new Error(

        requestMessage(response.status, result.detail)

      );

      error.status = response.status;

      throw error;

    }



    return result;

  }



  // ==============================================

// TASK 6C.3C — CARRIER FORMS AND AUTHORIZED WRITES

// ==============================================



function carrierMoneyToHundredths(value, label) {

  const raw = String(value).trim();



  // Avoid floating-point rounding when converting

  // dollars to cents or percentage to basis points.

  if (!/^\d+(?:\.\d{1,2})?$/.test(raw)) {

    throw new Error(

      `${label} must have at most two decimal places.`

    );

  }



  const [whole, fraction = ''] = raw.split('.');



  const amount =

    Number(whole) * 100 +

    Number(fraction.padEnd(2, '0'));



  if (!Number.isSafeInteger(amount)) {

    throw new Error(`Invalid ${label.toLowerCase()}.`);

  }
  return amount;
}

function updateCarrierFeeFields() {

  const isFlat =
  $('cloud-carrier-fee-type').value === 'flat';
  $('cloud-carrier-percentage-group').hidden = isFlat;
  $('cloud-carrier-flat-group').hidden = !isFlat;
  $('cloud-carrier-percentage').required = !isFlat;
  $('cloud-carrier-flat').required = isFlat;
}

function hideCarrierDialog() {
  const dialog = $('cloud-carrier-dialog');
  if (dialog?.open) {
    dialog.close();
  }

  if (state) {
    state.carrierForm = null;
  }
}

function showCarrierDialog(mode, carrierId = null) {
  if (
    !state ||
    !carrierEditors.has(state.role) ||
    carrierSaving
  ) {
    return;
  }
  const editing = mode === 'edit';

const row = editing
  ? (state.records.carriers || []).find(item =>
      String(item.carrier_id || item.carrier?.id || '')
        .toLowerCase() ===
      String(carrierId || '').toLowerCase()
    )
  : null;

if (editing && !row) {
  throw new Error(
    'The carrier is no longer in this view. ' +
    'Click Refresh and try again.'
  );
}



  const dialog = $('cloud-carrier-dialog');

  const form = $('cloud-carrier-form');



  if (!dialog || !form) {

    throw new Error('Carrier form is missing');

  }



  form.reset();



  const identity = $('cloud-carrier-identity');



  identity.hidden = editing;

  identity.disabled = editing;



  $('cloud-carrier-title').textContent =

    editing ? 'Edit Dispatch Pricing' : 'Add Carrier';



  $('cloud-carrier-context').textContent = editing

    ? (

        `Carrier: ${row.carrier?.legal_name || carrierId}. ` +

        'Only this agency\'s pricing can be changed.'

      )

    : 'Register a new carrier for the selected agency.';



  $('cloud-carrier-save').textContent = editing

    ? 'Update Pricing'

    : 'Save Carrier';



  $('cloud-carrier-name').value =

    editing ? (row.carrier?.legal_name || '') : '';



  $('cloud-carrier-usdot').value =

    editing ? (row.carrier?.usdot || '') : '';



  $('cloud-carrier-mc').value =

    editing ? (row.carrier?.mc || '') : '';



  $('cloud-carrier-fee-type').value =

    editing && row.fee_type === 'flat'

      ? 'flat'

      : 'percentage';



  const bps = Number(row?.fee_bps);

  const cents = Number(row?.weekly_fee_cents);



  $('cloud-carrier-percentage').value =

    editing && Number.isFinite(bps) && bps > 0

      ? (bps / 100).toFixed(2)

      : '6.00';



  $('cloud-carrier-flat').value =

    editing && Number.isFinite(cents) && cents > 0

      ? (cents / 100).toFixed(2)

      : '300.00';



  $('cloud-carrier-error').textContent = '';

  $('cloud-carrier-error').hidden = true;



  updateCarrierFeeFields();



  state.carrierForm = {

    mode,

    carrierId,

    agencyId: state.agencyId

  };



  if (!dialog.open) {
  dialog.showModal();
}

}
function carrierFormPayload(mode) {

  const feeType = $('cloud-carrier-fee-type').value;



  let feeBps = 0;

  let weeklyFeeCents = 0;



  if (feeType === 'percentage') {

    feeBps = carrierMoneyToHundredths(

      $('cloud-carrier-percentage').value,

      'Dispatch percentage'

    );



    if (feeBps < 1 || feeBps > 2500) {

      throw new Error(

        'Percentage must be between 0.01% and 25%.'

      );

    }

  } else if (feeType === 'flat') {

    weeklyFeeCents = carrierMoneyToHundredths(

      $('cloud-carrier-flat').value,

      'Weekly fee'

    );



    if (

      weeklyFeeCents < 1 ||

      weeklyFeeCents > 10_000_000

    ) {

      throw new Error(

        'Weekly fee must be between $0.01 and $100,000.'

      );

    }

  } else {

    throw new Error('Choose a valid pricing method.');

  }



  const payload = {

    fee_type: feeType,

    fee_bps: feeBps,

    weekly_fee_cents: weeklyFeeCents

  };



  if (mode === 'create') {

    const legalName =

      $('cloud-carrier-name').value.trim();



    if (legalName.length < 2 || legalName.length > 160) {

      throw new Error('Enter a valid legal company name.');

    }



    payload.legal_name = legalName;

    payload.usdot =

      $('cloud-carrier-usdot').value.trim() || null;

    payload.mc =

      $('cloud-carrier-mc').value.trim() || null;

  }



  return payload;

}



async function carrierApiWrite(path, method, payload) {

  const accessToken = state?.getToken?.();



  if (!accessToken) {

    const error = new Error(

      'Your session expired. Please sign in again.'

    );

    error.status = 401;

    throw error;

  }



  let response;



  try {

    response = await fetch(path, {

      method,

      cache: 'no-store',

      headers: {

        'Authorization': `Bearer ${accessToken}`,

        'X-Agency-ID': state.agencyId,

        'Content-Type': 'application/json'

      },

      body: method === 'DELETE' ? undefined : JSON.stringify(payload)

    });

  } catch (_error) {

    // Never retry a create operation automatically.

    throw new Error(

      'Connection interrupted. The save may have ' +

      'completed. Refresh the carrier list before retrying.'

    );

  }



  const result = await response.json()

    .catch(() => ({}));



  if (!response.ok) {

    const error = new Error(

      requestMessage(response.status, result.detail)

    );



    error.status = response.status;

    throw error;

  }



  return result;

}



const carrierAccess = window.DispatchlyCarrierAccess.mount({
  dialog: $('cloud-carrier-access-dialog'),
  read: apiGet,
  write: carrierApiWrite,
  confirm: text => window.confirm(text),
});

async function saveCarrierForm(event) {

  event.preventDefault();



  if (

    carrierSaving ||

    !state ||

    !carrierEditors.has(state.role) ||

    !state.carrierForm

  ) {

    return;

  }



  const operation = { ...state.carrierForm };

  const originalState = state;



  const errorElement = $('cloud-carrier-error');

  const saveButton = $('cloud-carrier-save');

  const cancelButton = $('cloud-carrier-dismiss');

  const closeButton = $('cloud-carrier-cancel');



  carrierSaving = true;

  saveButton.disabled = true;

  cancelButton.disabled = true;

  closeButton.disabled = true;

  saveButton.textContent = 'Saving…';



  errorElement.hidden = true;

  errorElement.textContent = '';



  try {

    const payload = carrierFormPayload(operation.mode);



    const path = operation.mode === 'create'

      ? '/api/cloud/carriers'

      : (

          '/api/cloud/carriers/' +

          encodeURIComponent(operation.carrierId) +

          '/terms'

        );



    const method =

      operation.mode === 'create' ? 'POST' : 'PATCH';



    const result = await carrierApiWrite(

      path,

      method,

      payload

    );



    // A different agency or session must never receive

    // an old form's success result.

    if (

      state !== originalState ||

      !state ||

      state.agencyId !== operation.agencyId

    ) {

      return;

    }



    if (!result.id) {

      throw new Error(

        'The server returned an incomplete save response.'

      );

    }



    hideCarrierDialog();



    state.page = 'carriers';

    state.search = '';

    $('cloud-search').value = '';



    // Reload the actual saved records from Supabase.

    await load();



  } catch (error) {

    if (state !== originalState || !state) {

      return;

    }



    if (error.status === 401) {

      state.onSignOut();

      return;

    }



    errorElement.textContent =

      error.message || 'Unable to save carrier';



    errorElement.hidden = false;



  } finally {

    carrierSaving = false;

    saveButton.disabled = false;

    cancelButton.disabled = false;

    closeButton.disabled = false;



    saveButton.textContent =

      operation.mode === 'create'

        ? 'Save Carrier'

        : 'Update Pricing';

  }

}

// ==============================================
// TASK 6C.3D — BROKER FORMS AND SECURE API CALLS
// ==============================================

function closeBrokerDialog() {
  const dialog = $('cloud-broker-dialog');
  if (dialog?.open) dialog.close();
  if (state) state.brokerForm = null;
}

function openBrokerDialog(mode, brokerId = null) {
  if (!state || !brokerEditors.has(state.role) || brokerSaving) {
    return;
  }

  const editing = mode === 'edit';
  const broker = editing
    ? (state.records.brokers || []).find(
        item => String(item.id) === String(brokerId)
      )
    : null;

  if (editing && !broker) {
    throw new Error(
      'Broker not found. Refresh the Brokers page.'
    );
  }

  const dialog = $('cloud-broker-dialog');
  const form = $('cloud-broker-form');

  if (!dialog || !form) {
    throw new Error('Broker form elements are missing.');
  }

  form.reset();

  $('cloud-broker-title').textContent =
    editing ? 'Edit Broker' : 'Add Broker';

  $('cloud-broker-context').textContent = editing
    ? 'Update broker contact details for this agency.'
    : 'Register a broker for your selected agency.';

  $('cloud-broker-save').textContent =
    editing ? 'Update Broker' : 'Save Broker';

  $('cloud-broker-name').value = broker?.name || '';
  $('cloud-broker-mc').value = broker?.mc || '';
  $('cloud-broker-email').value = broker?.email || '';
  $('cloud-broker-phone').value = broker?.phone || '';

  $('cloud-broker-error').hidden = true;
  $('cloud-broker-error').textContent = '';

  state.brokerForm = {
    mode,
    brokerId,
    agencyId: state.agencyId
  };

  if (!dialog.open) dialog.showModal();
}

function brokerPayload() {
  const name = $('cloud-broker-name').value.trim();
  const mc = $('cloud-broker-mc').value.trim() || null;
  const email = $('cloud-broker-email').value.trim() || null;
  const phone = $('cloud-broker-phone').value.trim() || null;

  if (name.length < 2 || name.length > 160) {
    throw new Error(
      'Broker name must contain 2–160 characters.'
    );
  }

  if (mc && mc.length > 25) {
    throw new Error('MC number is too long.');
  }

  if (
    email &&
    (
      email.length > 254 ||
      !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)
    )
  ) {
    throw new Error('Enter a valid email address.');
  }

  if (phone && phone.length > 40) {
    throw new Error('Phone number is too long.');
  }

  return { name, mc, email, phone };
}

async function brokerApiWrite(method, path, agencyId, payload) {
  const accessToken = state?.getToken?.();

  if (!accessToken) {
    const error = new Error(
      'Session expired. Sign in again.'
    );
    error.status = 401;
    throw error;
  }

  let response;

  try {
    response = await fetch(path, {
      method,
      cache: 'no-store',
      headers: {
        Authorization: `Bearer ${accessToken}`,
        'X-Agency-ID': agencyId,
        'Content-Type': 'application/json'
      },
      body: JSON.stringify(payload)
    });
  } catch (_) {
    throw new Error(
      'Connection interrupted. The broker may have been saved. ' +
      'Refresh the list before retrying.'
    );
  }

  const body = await response.json().catch(() => ({}));

  if (!response.ok) {
    const error = new Error(
      requestMessage(response.status, body.detail)
    );
    error.status = response.status;
    throw error;
  }

  return body;
}

async function saveBrokerForm(event) {
  event.preventDefault();

  if (
    brokerSaving ||
    !state ||
    !brokerEditors.has(state.role) ||
    !state.brokerForm
  ) {
    return;
  }

  const originalState = state;
  const operation = { ...state.brokerForm };

  const save = $('cloud-broker-save');
  const cancel = $('cloud-broker-cancel');
  const close = $('cloud-broker-close');
  const errorBox = $('cloud-broker-error');

  brokerSaving = true;
  save.disabled = cancel.disabled = close.disabled = true;
  save.textContent = 'Saving…';

  errorBox.hidden = true;
  errorBox.textContent = '';

  try {
    const payload = brokerPayload();
    const editing = operation.mode === 'edit';

    const path = editing
      ? `/api/cloud/brokers/${encodeURIComponent(operation.brokerId)}`
      : '/api/cloud/brokers';

    const result = await brokerApiWrite(
      editing ? 'PATCH' : 'POST',
      path,
      operation.agencyId,
      payload
    );

    // Never display an old agency's response
    // in another agency's workspace.
    if (
      state !== originalState ||
      state?.agencyId !== operation.agencyId
    ) {
      return;
    }

    if (!result || !result.id) {
      throw new Error(
        'Save response incomplete. Refresh before retrying.'
      );
    }

    closeBrokerDialog();

    state.page = 'brokers';
    state.search = '';
    $('cloud-search').value = '';

    // Reload the actual PostgreSQL records.
    await load();

  } catch (error) {
    if (state !== originalState) return;

    if (error.status === 401) {
      state.onSignOut();
      return;
    }

    errorBox.textContent =
      error.message || 'Unable to save broker.';
    errorBox.hidden = false;

  } finally {
    brokerSaving = false;

    save.disabled = cancel.disabled = close.disabled = false;

    save.textContent =
      operation.mode === 'edit'
        ? 'Update Broker'
        : 'Save Broker';
  }
}

// ==============================================
// TASK 6C.3E-B — CLOUD LOAD MANAGEMENT
// ==============================================

let ratePreviewUrl = null;
function clearRatePreview() {
  if (ratePreviewUrl) URL.revokeObjectURL(ratePreviewUrl);
  ratePreviewUrl = null;
  const preview = $('final-rate-preview');
  preview.replaceChildren();
  preview.hidden = true;
}

function closeLoadDialog() {
  const dialog = $('cloud-load-dialog');

  clearRatePreview();
  if (dialog?.open) dialog.close();

  if (state) state.loadForm = null;
}

function appendLoadOption(select, value, label) {
  const option = document.createElement('option');
  option.value = String(value);
  option.textContent = label;
  select.appendChild(option);
}

function openLoadDialog(mode, loadId = null) {
  if (!state || !loadEditors.has(state.role) || loadSaving) {
    return;
  }

  const editing = mode === 'edit';

  const record = editing
    ? (state.records.loads || []).find(
        item => String(item.id) === String(loadId)
      )
    : null;

  if (editing && !record) {
    throw new Error(
      'Load not found. Refresh the Loads page.'
    );
  }

  if (
    editing &&
    String(record.status || '').toLowerCase() !== 'booked'
  ) {
    throw new Error('Only booked loads can be edited.');
  }

  const dialog = $('cloud-load-dialog');
  const form = $('cloud-load-form');

  if (!dialog || !form) {
    throw new Error('We couldn’t open the load form. Refresh and try again.');
  }

  form.reset();
  clearRatePreview();
  $('final-rate-panel').hidden = true;
  $('final-rate-message').textContent = '';
  $('final-rate-extract').disabled = false;
  $('final-rate-file').value = '';
  $('final-rate-file').disabled = false;
  $('final-rate-consent').checked = false;
  $('final-rate-review').hidden = true;
  $('final-rate-reviewed').checked = false;

  const carrierSelect = $('cloud-load-carrier');
  const brokerSelect = $('cloud-load-broker');

  carrierSelect.replaceChildren();
  brokerSelect.replaceChildren();

  appendLoadOption(carrierSelect, '', 'Select carrier');
  appendLoadOption(brokerSelect, '', 'Select broker');

  const activeCarriers = (state.records.carriers || [])
    .filter(row =>
      row.carrier_id &&
      String(row.status || '').toLowerCase() === 'active'
    );

  for (const row of activeCarriers) {
    appendLoadOption(
      carrierSelect,
      row.carrier_id,
      row.carrier?.legal_name || 'Carrier unavailable'
    );
  }

  for (const broker of state.records.brokers || []) {
    if (!broker.id) continue;

    appendLoadOption(
      brokerSelect,
      broker.id,
      broker.name || 'Broker unavailable'
    );
  }

  if (
    carrierSelect.options.length < 2 ||
    brokerSelect.options.length < 2
  ) {
    throw new Error(
      'An active carrier and broker are required.'
    );
  }

  $('cloud-load-title').textContent =
    editing ? 'Edit Load' : 'Add Load';

  $('cloud-load-context').textContent = editing
    ? 'Update this booked load.'
    : 'Create a booked load for the selected agency.';

  $('cloud-load-save').disabled = false;
  $('cloud-load-save').textContent =
    editing ? 'Update Load' : 'Save Load';

  $('cloud-load-number').value =
    record?.load_number || '';

  carrierSelect.value = record?.carrier_id || '';
  brokerSelect.value = record?.broker_id || '';

  $('cloud-load-origin').value =
    record?.origin || '';

  $('cloud-load-destination').value =
    record?.destination || '';

  $('cloud-load-pickup').value =
    record?.pickup_date
      ? String(record.pickup_date).slice(0, 10)
      : '';

  $('cloud-load-delivery').value =
    record?.delivery_date
      ? String(record.delivery_date).slice(0, 10)
      : '';

  const cents = Number(record?.gross_cents);

  $('cloud-load-gross').value =
    editing && Number.isSafeInteger(cents) && cents >= 0
      ? (cents / 100).toFixed(2)
      : '';

  $('cloud-load-error').hidden = true;
  $('cloud-load-error').textContent = '';

  state.loadForm = {
    mode,
    loadId,
    agencyId: state.agencyId
  };

  if (!dialog.open) dialog.showModal();
}

// Converts USD to cents without floating-point rounding.
// Example: "2500.25" -> 250025.
function loadUsdToCents(value) {
  const raw = String(value ?? '').trim();

  const match = raw.match(
    /^(0|[1-9]\d*)(?:\.(\d{1,2}))?$/
  );

  if (!match) {
    throw new Error(
      'Enter a valid USD rate, for example 2500.00.'
    );
  }

  const dollars = BigInt(match[1]);
  const cents = BigInt(
    (match[2] || '').padEnd(2, '0') || '00'
  );

  const amount = dollars * 100n + cents;

  if (amount > BigInt(Number.MAX_SAFE_INTEGER)) {
    throw new Error('Gross amount is too large.');
  }

  return Number(amount);
}

function loadFormPayload() {
  const loadNumber =
    $('cloud-load-number').value.trim();

  const origin =
    $('cloud-load-origin').value.trim();

  const destination =
    $('cloud-load-destination').value.trim();

  const carrierId =
    $('cloud-load-carrier').value;

  const brokerId =
    $('cloud-load-broker').value;

  const pickupDate =
    $('cloud-load-pickup').value;

  const deliveryDate =
    $('cloud-load-delivery').value;

  if (
    !loadNumber ||
    loadNumber.length > 60 ||
    !carrierId ||
    !brokerId
  ) {
    throw new Error(
      'Enter a load number, carrier, and broker.'
    );
  }

  if (
    origin.length < 2 ||
    origin.length > 200 ||
    destination.length < 2 ||
    destination.length > 200
  ) {
    throw new Error(
      'Enter valid origin and destination locations.'
    );
  }

  if (!pickupDate || !deliveryDate) {
    throw new Error('Select both pickup and delivery dates.');
  }

  if (deliveryDate < pickupDate) {
    throw new Error(
      'Delivery cannot occur before pickup.'
    );
  }

  return {
    carrier_id: carrierId,
    broker_id: brokerId,
    load_number: loadNumber,
    origin,
    destination,
    pickup_date: pickupDate,
    delivery_date: deliveryDate,
    gross_cents: loadUsdToCents(
      $('cloud-load-gross').value
    )
  };
}

async function loadApiWrite(
  method,
  path,
  agencyId,
  payload
) {
  const token = state?.getToken?.();

  if (!token) {
    const error = new Error(
      'Your session expired. Sign in again.'
    );

    error.status = 401;
    throw error;
  }

  let response;

  try {
    response = await fetch(path, {
      method,
      cache: 'no-store',
      headers: {
        'Authorization': `Bearer ${token}`,
        'X-Agency-ID': agencyId,
        'Content-Type': 'application/json'
      },
      body: JSON.stringify(payload)
    });
  } catch (_) {
    throw new Error(
      'Connection interrupted. The load may have been ' +
      'saved. Refresh the list before retrying.'
    );
  }

  const body = await response.json().catch(() => ({}));

  if (!response.ok) {
    const error = new Error(
      requestMessage(response.status, body.detail)
    );

    error.status = response.status;
    throw error;
  }

  return body;
}

async function saveLoadForm(event) {
  if (state?.loadForm?.aiReview && !$('final-rate-reviewed').checked) { event.preventDefault(); $('final-rate-message').textContent = 'Review all extracted details and confirm before saving.'; return; }
  event.preventDefault();

  if (
    loadSaving ||
    !state ||
    !loadEditors.has(state.role) ||
    !state.loadForm
  ) {
    return;
  }

  const originalState = state;
  const operation = { ...state.loadForm };

  const save = $('cloud-load-save');
  const cancel = $('cloud-load-cancel');
  const closeButton = $('cloud-load-close');
  const errorBox = $('cloud-load-error');

  loadSaving = true;

  save.disabled = true;
  cancel.disabled = true;
  closeButton.disabled = true;
  save.textContent = 'Saving…';

  errorBox.hidden = true;
  errorBox.textContent = '';

  try {
    const payload = loadFormPayload();
    const editing = operation.mode === 'edit';

    const path = editing
      ? `/api/cloud/loads/${encodeURIComponent(
          operation.loadId
        )}`
      : '/api/cloud/loads';

    const result = await loadApiWrite(
      editing ? 'PATCH' : 'POST',
      path,
      operation.agencyId,
      payload
    );

    if (
      state !== originalState ||
      state.agencyId !== operation.agencyId
    ) {
      return;
    }

    if (!result || !result.id) {
      throw new Error(
        'Save response incomplete. Refresh before retrying.'
      );
    }

    closeLoadDialog();

    state.page = 'loads';
    state.search = '';
    $('cloud-search').value = '';

    await load();

  } catch (error) {
    if (state !== originalState) return;

    if (error.status === 401) {
      state.onSignOut();
      return;
    }

    errorBox.textContent =
      error.message || 'Unable to save load.';

    errorBox.hidden = false;

  } finally {
    loadSaving = false;

    save.disabled = false;
    cancel.disabled = false;
    closeButton.disabled = false;

    save.textContent = operation.mode === 'edit'
      ? 'Update Load'
      : 'Save Load';
  }
}

// ==============================================
// TASK 6C.3E-C3 — FLEET FORM LOGIC
// ==============================================

function closeFleetDialog() {
  const dialog = $('cloud-fleet-dialog');
  if (dialog?.open) dialog.close();
  if (state) state.fleetForm = null;
}

function addFleetOption(select, id, label) {
  const option = document.createElement('option');
  option.value = String(id);
  option.textContent = label;
  select.appendChild(option);
}

function openFleetDialog(kind, mode, resourceId = null) {
  if (
    !state ||
    !fleetEditors.has(state.role) ||
    fleetSaving
  ) return;

  if (!['trucks', 'drivers'].includes(kind)) {
    throw new Error('Invalid fleet resource.');
  }

  const editing = mode === 'edit';
  const resource = editing
    ? (state.records[kind] || []).find(
        row => String(row.id) === String(resourceId)
      )
    : null;

  if (editing && !resource) {
    throw new Error('Resource not found. Refresh the page.');
  }

  const isTruck = kind === 'trucks';
  const singular = isTruck ? 'Truck' : 'Driver';

  const dialog = $('cloud-fleet-dialog');
  const form = $('cloud-fleet-form');
  form.reset();

  $('cloud-fleet-truck-fields').hidden = !isTruck;
  $('cloud-fleet-driver-fields').hidden = isTruck;
  $('cloud-fleet-status-group').hidden = !editing;

  $('cloud-fleet-unit').required = isTruck;
  $('cloud-fleet-equipment').required = isTruck;
  $('cloud-fleet-name').required = !isTruck;

  $('cloud-fleet-title').textContent =
    editing ? `Edit ${singular}` : `Add ${singular}`;

  $('cloud-fleet-context').textContent =
    editing
      ? 'Update this resource without changing its carrier.'
      : 'Register a resource for the selected agency.';

  $('cloud-fleet-save').textContent =
    editing ? `Update ${singular}` : `Save ${singular}`;

  const carrierSelect = $('cloud-fleet-carrier');
  carrierSelect.replaceChildren();

  addFleetOption(carrierSelect, '', 'Select carrier');

  for (const row of state.records.carriers || []) {
    if (!row.carrier_id) continue;
    if (
      row.status !== 'active' &&
      row.carrier_id !== resource?.carrier_id
    ) continue;

    addFleetOption(
      carrierSelect,
      row.carrier_id,
      row.carrier?.legal_name || 'Carrier unavailable'
    );
  }

  if (
    editing &&
    resource.carrier_id &&
    !Array.from(carrierSelect.options).some(
      option => option.value === resource.carrier_id
    )
  ) {
    addFleetOption(
      carrierSelect,
      resource.carrier_id,
      resource.carrier_id
    );
  }

  carrierSelect.disabled = editing;
  carrierSelect.required = !editing;
  carrierSelect.value = resource?.carrier_id || '';

  $('cloud-fleet-unit').value =
    resource?.unit_number || '';
  $('cloud-fleet-equipment').value =
    resource?.equipment || '';
  $('cloud-fleet-name').value =
    resource?.name || '';
  $('cloud-fleet-phone').value =
    resource?.phone || '';
  $('cloud-fleet-status').value =
    resource?.status === 'inactive'
      ? 'inactive'
      : 'active';

  $('cloud-fleet-error').hidden = true;
  $('cloud-fleet-error').textContent = '';

  state.fleetForm = {
    kind,
    mode,
    resourceId,
    agencyId: state.agencyId
  };

  if (!dialog.open) dialog.showModal();
}

function fleetFormPayload(operation) {
  const isTruck = operation.kind === 'trucks';

  const body = isTruck
    ? {
        unit_number: $('cloud-fleet-unit').value.trim(),
        equipment: $('cloud-fleet-equipment').value.trim()
      }
    : {
        name: $('cloud-fleet-name').value.trim(),
        phone: $('cloud-fleet-phone').value.trim() || null
      };

  if (operation.mode === 'create') {
    const carrierId = $('cloud-fleet-carrier').value;

    if (!carrierId) {
      throw new Error('Select a carrier.');
    }

    body.carrier_id = carrierId;
  } else {
    body.status = $('cloud-fleet-status').value;
  }

  return body;
}

async function saveFleetForm(event) {
  event.preventDefault();

  if (
    !state ||
    !state.fleetForm ||
    !fleetEditors.has(state.role) ||
    fleetSaving
  ) return;

  const originalState = state;
  const operation = { ...state.fleetForm };

  const save = $('cloud-fleet-save');
  const cancel = $('cloud-fleet-cancel');
  const close = $('cloud-fleet-close');
  const errorBox = $('cloud-fleet-error');

  fleetSaving = true;
  save.disabled = cancel.disabled = close.disabled = true;
  save.textContent = 'Saving…';
  errorBox.hidden = true;

  try {
    const payload = fleetFormPayload(operation);
    const editing = operation.mode === 'edit';

    const path = editing
      ? `/api/cloud/${operation.kind}/${
          encodeURIComponent(operation.resourceId)
        }`
      : `/api/cloud/${operation.kind}`;

    // Reuse our existing authenticated Load UI helper.
    const result = await loadApiWrite(
      editing ? 'PATCH' : 'POST',
      path,
      operation.agencyId,
      payload
    );

    if (
      state !== originalState ||
      state.agencyId !== operation.agencyId
    ) return;

    if (!result?.id) {
      throw new Error('Incomplete save response.');
    }

    closeFleetDialog();

    state.page = operation.kind;
    state.search = '';
    $('cloud-search').value = '';

    await load();

  } catch (error) {
    if (state !== originalState) return;

    if (error.status === 401) {
      state.onSignOut();
      return;
    }

    errorBox.textContent =
      error.message || 'Unable to save resource.';
    errorBox.hidden = false;

  } finally {
    fleetSaving = false;
    save.disabled = cancel.disabled = close.disabled = false;

    save.textContent =
      operation.mode === 'edit'
        ? 'Update Resource'
        : 'Save Resource';
  }
}


// ==============================================
// TASK 6C.3E-C3 — LOAD RESOURCE ASSIGNMENT UI
// ==============================================

function closeAssignmentDialog() {
  const dialog = $('cloud-assignment-dialog');
  if (dialog?.open) dialog.close();
  if (state) state.assignmentForm = null;
}

function openAssignmentDialog(loadId) {
  if (
    !state ||
    !fleetEditors.has(state.role) ||
    assignmentSaving
  ) return;

  const record = (state.records.loads || [])
    .find(item => String(item.id) === String(loadId));

  if (!record) {
    throw new Error('Load not found. Refresh the page.');
  }

  if (record.status !== 'booked') {
    throw new Error('Only booked loads can be assigned.');
  }

  const trucks = (state.records.trucks || [])
    .filter(row =>
      row.carrier_id === record.carrier_id &&
      row.status === 'active'
    );

  const drivers = (state.records.drivers || [])
    .filter(row =>
      row.carrier_id === record.carrier_id &&
      row.status === 'active'
    );

  if (!trucks.length || !drivers.length) {
    throw new Error(
      'Register an active truck and driver ' +
      'for this carrier before assigning the load.'
    );
  }

  const truckSelect = $('cloud-assignment-truck');
  const driverSelect = $('cloud-assignment-driver');

  truckSelect.replaceChildren();
  driverSelect.replaceChildren();

  addFleetOption(truckSelect, '', 'Select truck');
  addFleetOption(driverSelect, '', 'Select driver');

  trucks.forEach(row => addFleetOption(
    truckSelect,
    row.id,
    `${row.unit_number} — ${row.equipment}`
  ));

  drivers.forEach(row => addFleetOption(
    driverSelect,
    row.id,
    row.name
  ));

  truckSelect.value = record.truck_id || '';
  driverSelect.value = record.driver_id || '';

  $('cloud-assignment-context').textContent =
    `Load ${record.load_number}. Select resources ` +
    'belonging to this load carrier.';

  $('cloud-assignment-error').hidden = true;
  $('cloud-assignment-error').textContent = '';

  state.assignmentForm = {
    loadId,
    agencyId: state.agencyId
  };

  const dialog = $('cloud-assignment-dialog');
  if (!dialog.open) dialog.showModal();
}

async function saveAssignmentForm(event) {
  event.preventDefault();

  if (
    !state ||
    !state.assignmentForm ||
    !fleetEditors.has(state.role) ||
    assignmentSaving
  ) return;

  const originalState = state;
  const operation = { ...state.assignmentForm };

  const save = $('cloud-assignment-save');
  const cancel = $('cloud-assignment-cancel');
  const close = $('cloud-assignment-close');
  const errorBox = $('cloud-assignment-error');

  assignmentSaving = true;
  save.disabled = cancel.disabled = close.disabled = true;
  save.textContent = 'Assigning…';
  errorBox.hidden = true;

  try {
    const truckId = $('cloud-assignment-truck').value;
    const driverId = $('cloud-assignment-driver').value;

    if (!truckId || !driverId) {
      throw new Error('Select both a truck and driver.');
    }

    const result = await loadApiWrite(
      'PUT',
      `/api/cloud/loads/${
        encodeURIComponent(operation.loadId)
      }/assignment`,
      operation.agencyId,
      {
        truck_id: truckId,
        driver_id: driverId
      }
    );

    if (
      state !== originalState ||
      state.agencyId !== operation.agencyId
    ) return;

    if (!result?.id) {
      throw new Error('Incomplete assignment response.');
    }

    closeAssignmentDialog();

    state.page = 'loads';
    state.search = '';
    $('cloud-search').value = '';

    await load();

  } catch (error) {
    if (state !== originalState) return;

    if (error.status === 401) {
      state.onSignOut();
      return;
    }

    errorBox.textContent =
      error.message || 'Unable to assign resources.';
    errorBox.hidden = false;

  } finally {
    assignmentSaving = false;
    save.disabled = cancel.disabled = close.disabled = false;
    save.textContent = 'Save Assignment';
  }
}

// =============================================
// D4 — STATUS CONFIRMATION & AUDIT HISTORY
// =============================================

function closeWorkflowStatusDialog() {
  const dialog = $('cloud-status-dialog');

  if (dialog?.open) dialog.close();

  workflowOperation = null;
}

function closeWorkflowHistoryDialog() {
  const dialog = $('cloud-history-dialog');

  if (dialog?.open) dialog.close();

  workflowHistoryRequest = null;
}

function closeWorkflowDialogs() {
  closeWorkflowStatusDialog();
  closeWorkflowHistoryDialog();
}

function findWorkflowLoad(loadId) {
  return (state?.records?.loads || []).find(
    row => String(row.id) === String(loadId)
  );
}

function openWorkflowStatusDialog(loadId, nextStatus) {
  if (!state || workflowSaving) return;

  const loadRecord = findWorkflowLoad(loadId);

  if (!loadRecord) {
    throw new Error(
      'Load not found. Refresh the Loads page.'
    );
  }

  const allowed = workflowAllowedTargets(
    loadRecord.status,
    state.role
  );

  if (!allowed.includes(nextStatus)) {
    throw new Error(
      'This status action is not permitted.'
    );
  }

  const form = $('cloud-status-form');
  const dialog = $('cloud-status-dialog');

  form.reset();

  $('cloud-status-load').textContent =
    `Load #${loadRecord.load_number}`;

  $('cloud-status-from').textContent =
    workflowReadable(loadRecord.status);

  $('cloud-status-to').textContent =
    workflowReadable(nextStatus);

  const isCancellation = nextStatus === 'cancelled';

  const description = isCancellation
    ? 'Cancellation is recorded permanently in the ' +
      'load history. Please provide a clear reason.'
    : nextStatus === 'dispatched'
      ? 'The load must have an active assigned truck ' +
        'and driver before dispatch.'
      : nextStatus === 'delivered'
        ? 'Confirm that delivery has occurred. ' +
          'This will not automatically verify POD ' +
          'or generate an invoice.'
        : 'Confirm this transportation status update.';

  $('cloud-status-description').textContent =
    description;

  const reason = $('cloud-status-reason');

  reason.required = isCancellation;
  reason.minLength = isCancellation ? 5 : 0;

  $('cloud-status-reason-hint').textContent =
    isCancellation
      ? 'Required: at least 5 characters.'
      : 'Optional: up to 500 characters.';

  reason.placeholder = isCancellation
    ? 'Explain why this load was cancelled'
    : 'Optional operational note';

  $('cloud-status-title').textContent =
    workflowButtonLabel(nextStatus);

  $('cloud-status-save').textContent =
    isCancellation
      ? 'Confirm Cancellation'
      : 'Confirm Status Change';

  $('cloud-status-error').hidden = true;
  $('cloud-status-error').textContent = '';

  workflowOperation = {
    session: state,
    agencyId: state.agencyId,
    loadId: String(loadRecord.id),
    expectedStatus: loadRecord.status,
    nextStatus
  };

  if (!dialog.open) dialog.showModal();
}

async function saveWorkflowStatus(event) {
  event.preventDefault();

  if (
    !state ||
    !workflowOperation ||
    workflowSaving
  ) return;

  const operation = { ...workflowOperation };

  if (
    state !== operation.session ||
    state.agencyId !== operation.agencyId
  ) return;

  const saveButton = $('cloud-status-save');
  const cancelButton = $('cloud-status-cancel');
  const closeButton = $('cloud-status-close');
  const errorBox = $('cloud-status-error');

  const reason =
    $('cloud-status-reason').value.trim() || null;

  workflowSaving = true;

  saveButton.disabled = true;
  cancelButton.disabled = true;
  closeButton.disabled = true;
  saveButton.textContent = 'Saving…';

  errorBox.hidden = true;

  try {
    const latestLoad = findWorkflowLoad(
      operation.loadId
    );

    if (
      !latestLoad ||
      latestLoad.status !== operation.expectedStatus
    ) {
      throw new Error(
        'Your load information is outdated. Refresh first.'
      );
    }

    if (
      operation.nextStatus === 'cancelled' &&
      (!reason || reason.length < 5)
    ) {
      throw new Error(
        'Cancellation requires a reason of at least ' +
        '5 characters.'
      );
    }

    const result = await loadApiWrite(
      'PUT',
      `/api/cloud/loads/${
        encodeURIComponent(operation.loadId)
      }/status`,
      operation.agencyId,
      {
        expected_status: operation.expectedStatus,
        next_status: operation.nextStatus,
        reason
      }
    );

    // Never show another agency's response.
    if (
      state !== operation.session ||
      state.agencyId !== operation.agencyId
    ) return;

    if (
      String(result?.id) !== operation.loadId ||
      result?.status !== operation.nextStatus
    ) {
      throw new Error(
        'We couldn’t confirm the update. Refresh the load to ' +
        'verify its current status.'
      );
    }

    closeWorkflowStatusDialog();

    state.page = 'loads';

    // Re-fetch from PostgreSQL rather than
    // changing the displayed status optimistically.
    await load();

  } catch (error) {
    if (state !== operation.session) return;

    if (error.status === 401) {
      state.onSignOut?.();
      return;
    }

    if ($('cloud-status-dialog').open) {
      errorBox.textContent =
        error.message || 'Unable to update load status';

      errorBox.hidden = false;
    } else {

    }

  } finally {
    workflowSaving = false;

    saveButton.disabled = false;
    cancelButton.disabled = false;
    closeButton.disabled = false;

    saveButton.textContent =
      operation.nextStatus === 'cancelled'
        ? 'Confirm Cancellation'
        : 'Confirm Status Change';
  }
}

// =============================================
// D4 — READ-ONLY STATUS HISTORY
// =============================================

async function openWorkflowHistory(loadId) {
  if (!state || !workflowReaders.has(state.role)) {
    return;
  }

  const loadRecord = findWorkflowLoad(loadId);

  if (!loadRecord) {
    throw new Error('Load not found. Refresh first.');
  }

  closeWorkflowHistoryDialog();

  const context = {
    session: state,
    agencyId: state.agencyId,
    loadId: String(loadId)
  };

  workflowHistoryRequest = context;

  $('cloud-history-title').textContent =
    'Load Status History';

  $('cloud-history-context').textContent =
    `Load #${loadRecord.load_number}`;

  $('cloud-history-content').textContent =
    'Loading status history…';

  const dialog = $('cloud-history-dialog');

  dialog.showModal();

  try {
    // Existing apiGet sends the JWT and X-Agency-ID.
    const rows = await apiGet(
      `/api/cloud/loads/${
        encodeURIComponent(loadId)
      }/events`
    );

    if (
      workflowHistoryRequest !== context ||
      state !== context.session ||
      state.agencyId !== context.agencyId
    ) return;

    if (!Array.isArray(rows)) {
      throw new Error('We couldn’t load this history. Please try again.');
    }

    const transitions = rows.filter(row =>
      row.event_type === 'status_changed'
    );

    const content = $('cloud-history-content');

    if (!transitions.length) {
      content.textContent =
        'No status changes recorded for this load yet.';
      return;
    }

    content.innerHTML = transitions.map(row => {
      const timestamp = new Date(row.created_at);

      const when = Number.isNaN(timestamp.getTime())
        ? String(row.created_at || 'Unknown time')
        : timestamp.toLocaleString();

      return `
        <article class="cloud-history-entry">
          <strong>
            ${esc(workflowReadable(row.previous_status))}
            →
            ${esc(workflowReadable(row.new_status))}
          </strong>

          <p>${esc(when)}</p>

          ${row.note ? `
            <p><strong>Note:</strong>
              ${esc(row.note)}
            </p>
          ` : ''}
        </article>
      `;
    }).join('');

  } catch (error) {
    if (
      workflowHistoryRequest !== context ||
      state !== context.session
    ) return;

    if (error.status === 401) {
      state.onSignOut?.();
      return;
    }

    $('cloud-history-content').textContent =
      error.message || 'Unable to load history';
  }
}

// ===========================================
// E4 — Authenticated POD API helper
// ===========================================

function podIsCurrent(context) {
  return Boolean(
    context &&
    podContext === context &&
    state === context.session &&
    state?.agencyId === context.agencyId
  );
}

function podDisplayError(error, targetId = 'cloud-pod-error') {
  const box = $(targetId);
  if (!box) return;

  box.textContent =
    error?.message || String(error || 'POD request failed');

  box.hidden = false;
}

function podClearError(targetId = 'cloud-pod-error') {
  const box = $(targetId);
  if (!box) return;
  box.textContent = '';
  box.hidden = true;
}

function podEndpoint(loadId) {
  return `/api/cloud/loads/${
    encodeURIComponent(loadId)
  }/pod`;
}

async function podRequest(
  context,
  path,
  {
    method = 'GET',
    body = undefined,
    contentType = null,
    filename = null,
    download = false
  } = {}
) {
  const token = context?.session?.getToken?.();

  if (!token) {
    const error = new Error(
      'Session expired. Please sign in again.'
    );
    error.status = 401;
    throw error;
  }

  const headers = {
    Authorization: `Bearer ${token}`,
    'X-Agency-ID': context.agencyId
  };

  if (contentType) {
    headers['Content-Type'] = contentType;
  }

  if (filename) {
    headers['X-Filename'] = filename;
  }

  const response = await fetch(path, {
    method,
    headers,
    body,
    cache: 'no-store',
    credentials: 'same-origin'
  });

  if (!response.ok) {
    const result = await response.json()
      .catch(() => ({}));

    const detail = result?.detail;

    const message =
      requestMessage(response.status, typeof detail === 'string' ? detail : detail?.message, 'We couldn’t complete the POD request. Refresh and try again.')

    const error = new Error(message);
    error.status = response.status;
    throw error;
  }

  if (download) {
    return response.blob();
  }

  return response.json();
}

function podHandleError(error, context) {
  if (!podIsCurrent(context)) return;

  if (error?.status === 401) {
    context.session.onSignOut?.();
    return;
  }

  podDisplayError(error);
}

// ===========================================
// E4 — File validation before upload
// ===========================================

function podValidateFile(file) {
  if (!file) {
    throw new Error('Select a POD document.');
  }

  if (file.size < 1 || file.size > POD_MAX_BYTES) {
    throw new Error(
      'POD must be between 1 byte and 6 MiB.'
    );
  }

  if (
    file.name.length > 180 ||
    !/^[A-Za-z0-9][A-Za-z0-9._() -]{0,179}$/.test(file.name)
  ) {
    throw new Error(
      'Filename must use simple ASCII characters.'
    );
  }

  const extension =
    file.name.split('.').pop().toLowerCase();

  const mimeByExtension = {
    pdf: 'application/pdf',
    jpg: 'image/jpeg',
    jpeg: 'image/jpeg',
    png: 'image/png'
  };

  const mime = mimeByExtension[extension];

  if (!mime) {
    throw new Error(
      'Only PDF, JPG, JPEG and PNG are supported.'
    );
  }

  if (file.type && file.type !== mime) {
    throw new Error(
      'File extension and detected type do not match.'
    );
  }

  return mime;
}

// ===========================================
// E4 — POD dialog and document rendering
// ===========================================

function podClosePreview() {
  $('cloud-pod-preview').replaceChildren();
  $('cloud-pod-preview-section').hidden = true;

  if (podPreviewUrl) {
    URL.revokeObjectURL(podPreviewUrl);
    podPreviewUrl = null;
  }
}

function podCloseReview() {
  const dialog = $('cloud-pod-review-dialog');

  if (dialog?.open) dialog.close();

  podReviewContext = null;
}

function closePodDialogs() {
  podCloseReview();
  podClosePreview();

  const dialog = $('cloud-pod-dialog');

  if (dialog?.open) dialog.close();

  podContext = null;
}

function podFormatDate(value) {
  if (!value) return 'Not recorded';

  const parsed = new Date(value);

  return Number.isNaN(parsed.getTime())
    ? String(value)
    : parsed.toLocaleString();
}

function podRenderDocuments(context) {
  const records = context.documents || [];
  const loadRecord = findWorkflowLoad(context.loadId);

  const loadStatus =
    loadRecord?.status || context.loadStatus;

  const podStatus =
    loadRecord?.pod_status || context.podStatus;

  $('cloud-pod-load-status').textContent =
    workflowReadable(loadStatus);

  $('cloud-pod-current-status').textContent =
    workflowReadable(podStatus);

  const activeDocument = records.some(doc =>
    ['uploaded', 'verified'].includes(doc.pod_state)
  );

  const canUpload = (
    podUploaders.has(state.role) &&
    loadStatus === 'delivered' &&
    podStatus === 'pending' &&
    !activeDocument
  );

  $('cloud-pod-upload-form').hidden = !canUpload;

  if (!records.length) {
    $('cloud-pod-documents').textContent =
      'No finalized POD documents found.';
    return;
  }

  $('cloud-pod-documents').innerHTML =
    records.map(doc => {
      const canReview = (
        podReviewers.has(state.role) &&
        doc.pod_state === 'uploaded' &&
        loadStatus === 'delivered' &&
        podStatus === 'uploaded'
      );

      return `
        <article class="cloud-pod-document">
          <strong>${esc(doc.filename)}</strong>

          <p>
            Status:
            <span class="cloud-pod-status
              cloud-pod-status-${esc(doc.pod_state)}">
              ${esc(workflowReadable(doc.pod_state))}
            </span>
          </p>

          <p>
            Uploaded: ${esc(podFormatDate(doc.uploaded_at))}
          </p>

          ${doc.reviewed_at ? `
            <p>
              Reviewed:
              ${esc(podFormatDate(doc.reviewed_at))}
            </p>
          ` : ''}

          ${doc.rejection_reason ? `
            <p>
              Rejection reason:
              ${esc(doc.rejection_reason)}
            </p>
          ` : ''}

          <div class="cloud-pod-document-actions">
            <button type="button"
                    class="cloud-pod-secondary"
                    data-cloud-pod-preview="${esc(doc.id)}">
              Preview
            </button>

            <button type="button"
                    class="cloud-pod-secondary"
                    data-cloud-pod-download="${esc(doc.id)}">
              Download
            </button>

            ${canReview ? `
              <button type="button"
                      class="cloud-pod-primary"
                      data-cloud-pod-verify="${esc(doc.id)}">
                Verify POD
              </button>

              <button type="button"
                      class="cloud-pod-secondary"
                      data-cloud-pod-reject="${esc(doc.id)}">
                Reject POD
              </button>
            ` : ''}
          </div>
        </article>
      `;
    }).join('');
}

function podRenderHistory(events) {
  const podEvents = events.filter(event =>
    ['pod_uploaded','pod_verified','pod_rejected'].includes(event.event_type)
  );

  const container = $('cloud-pod-audit');

  if (!podEvents.length) {
    container.textContent =
      'No POD activity yet.';
    return;
  }

  const eventNames = {
    pod_upload_reserved: 'Upload Reserved',
    pod_uploaded: 'POD Uploaded',
    pod_verified: 'POD Verified',
    pod_rejected: 'POD Rejected'
  };

  container.innerHTML = podEvents.map(event => `
    <article class="cloud-pod-audit-entry">
      <strong>
        ${esc(
          eventNames[event.event_type] ||
          workflowReadable(event.event_type)
        )}
      </strong>

      <p>${esc(podFormatDate(event.created_at))}</p>

      ${event.note ? `
        <p>Note: ${esc(event.note)}</p>
      ` : ''}
    </article>
  `).join('');
}

async function podRefresh(context) {
  if (!podIsCurrent(context)) return;

  const endpoint = podEndpoint(context.loadId);

  $('cloud-pod-documents').textContent =
    'Loading documents...';

  $('cloud-pod-audit').textContent =
    'Loading recent audit history...';

  const documents = await podRequest(
    context, endpoint
  );

  if (!podIsCurrent(context)) return;

  if (!Array.isArray(documents)) {
    throw new Error('We couldn’t load the documents. Please try again.');
  }

  context.documents = documents;

  podRenderDocuments(context);

  // Audit history comes from the existing D2
  // load events endpoint (last 100 events).
  try {
    const events = await podRequest(
      context,
      `/api/cloud/loads/${
        encodeURIComponent(context.loadId)
      }/events`
    );

    if (!podIsCurrent(context)) return;

    if (!Array.isArray(events)) {
      throw new Error('We couldn’t load POD activity. Please try again.');
    }

    podRenderHistory(events);

  } catch (error) {
    if (!podIsCurrent(context)) return;

    $('cloud-pod-audit').textContent =
      'Audit history unavailable: ' +
      (error.message || 'Request failed');
  }
}

async function openPodDialog(loadId) {
  if (!state || podBusy) return;

  if (!podReaders.has(state.role)) {
    throw new Error('POD access denied.');
  }

  const record = findWorkflowLoad(loadId);

  if (!record) {
    throw new Error(
      'Load not found. Refresh the Loads page.'
    );
  }

  closePodDialogs();

  const context = {
    session: state,
    agencyId: state.agencyId,
    loadId: String(record.id),
    loadStatus: record.status,
    podStatus: record.pod_status,
    documents: []
  };

  podContext = context;

  $('cloud-pod-context').textContent =
    `Load #${record.load_number}`;

  $('cloud-pod-file').value = '';

  podClearError();
  podClosePreview();

  $('cloud-pod-upload-form').hidden = true;

  const dialog = $('cloud-pod-dialog');

  dialog.showModal();

  try {
    await podRefresh(context);
  } catch (error) {
    podHandleError(error, context);
    if (podIsCurrent(context)) {
      $('cloud-pod-documents').textContent =
        'Unable to load POD documents.';
    }
  }
}

// ===========================================
// E4 — Secure POD file upload
// ===========================================

async function savePodUpload(event) {
  event.preventDefault();

  const context = podContext;

  if (!podIsCurrent(context) || podBusy) return;

  podClearError();

  const file = $('cloud-pod-file').files[0];

  let mime;

  try {
    mime = podValidateFile(file);
  } catch (error) {
    podDisplayError(error);
    return;
  }

  const button = $('cloud-pod-upload-save');

  podBusy = true;
  button.disabled = true;
  button.textContent = 'Uploading...';

  try {
    const result = await podRequest(
      context,
      podEndpoint(context.loadId),
      {
        method: 'POST',
        body: file,
        contentType: mime,
        filename: file.name
      }
    );

    if (!podIsCurrent(context)) return;

    if (
      !result?.id ||
      result.pod_status !== 'uploaded'
    ) {
      throw new Error(
        'We couldn’t confirm the upload. Refresh before trying again.'
      );
    }

    $('cloud-pod-file').value = '';

    // Refresh from PostgreSQL — no optimistic
    // local mutation of load.pod_status.
    await load();

    if (podIsCurrent(context)) {
      await podRefresh(context);
    }

  } catch (error) {
    podHandleError(error, context);
  } finally {
    podBusy = false;
    button.disabled = false;
    button.textContent = 'Upload POD';
  }
}

// ===========================================
// E4 — Private preview and download
// ===========================================

async function podGetDocumentBlob(context, documentId) {
  const documentRecord = context.documents.find(
    doc => String(doc.id) === String(documentId)
  );

  if (!documentRecord) {
    throw new Error('POD document not found.');
  }

  const blob = await podRequest(
    context,
    `${podEndpoint(context.loadId)}/${
      encodeURIComponent(documentId)
    }/download`,
    { download: true }
  );

  return { blob, documentRecord };
}

async function podPreviewDocument(documentId) {
  const context = podContext;

  if (!podIsCurrent(context) || podBusy) return;

  podClearError();

  try {
    const { blob, documentRecord } =
      await podGetDocumentBlob(context, documentId);

    if (!podIsCurrent(context)) return;

    podClosePreview();

    const url = URL.createObjectURL(blob);
    podPreviewUrl = url;

    let element;

    if (
      ['image/jpeg', 'image/png'].includes(
        documentRecord.mime_type
      )
    ) {
      element = document.createElement('img');
      element.alt = 'Proof of Delivery preview';
    } else {
      element = document.createElement('iframe');
      element.title = 'Proof of Delivery PDF preview';
      element.setAttribute('sandbox', '');
    }

    element.src = url;

    $('cloud-pod-preview').appendChild(element);
    $('cloud-pod-preview-section').hidden = false;

  } catch (error) {
    podHandleError(error, context);
  }
}

async function podDownloadDocument(documentId) {
  const context = podContext;

  if (!podIsCurrent(context) || podBusy) return;

  podClearError();

  try {
    const { blob, documentRecord } =
      await podGetDocumentBlob(context, documentId);

    if (!podIsCurrent(context)) return;

    const url = URL.createObjectURL(blob);
    const anchor = document.createElement('a');

    anchor.href = url;
    anchor.download = documentRecord.filename || 'pod';
    anchor.style.display = 'none';

    document.body.appendChild(anchor);
    anchor.click();
    anchor.remove();

    setTimeout(() => {
      URL.revokeObjectURL(url);
    }, 10000);

  } catch (error) {
    podHandleError(error, context);
  }
}

// ===========================================
// E4 — Verification and rejection
// ===========================================

function openPodReview(documentId, decision) {
  const context = podContext;

  if (!podIsCurrent(context) || podBusy) return;

  if (!podReviewers.has(state.role)) {
    throw new Error('POD review permission denied.');
  }

  const documentRecord = context.documents.find(
    doc => String(doc.id) === String(documentId)
  );

  const loadRecord = findWorkflowLoad(context.loadId);

  if (
    !documentRecord ||
    documentRecord.pod_state !== 'uploaded' ||
    loadRecord?.status !== 'delivered' ||
    loadRecord?.pod_status !== 'uploaded'
  ) {
    throw new Error(
      'This POD is not awaiting review. Refresh first.'
    );
  }

  if (!['verify', 'reject'].includes(decision)) {
    throw new Error('Invalid POD review action.');
  }

  podReviewContext = {
    context,
    documentId: String(documentId),
    decision
  };

  const rejecting = decision === 'reject';

  $('cloud-pod-review-form').reset();

  $('cloud-pod-review-title').textContent =
    rejecting ? 'Reject POD' : 'Verify POD';

  $('cloud-pod-review-description').textContent =
    rejecting
      ? `Reject ${documentRecord.filename}? ` +
        'A reason is required. The load will return ' +
        'to POD Pending.'
      : `Verify ${documentRecord.filename}? ` +
        'This confirms the POD has been reviewed and ' +
        'allows the load to satisfy the POD billing requirement.';

  $('cloud-pod-rejection-group').hidden = !rejecting;

  $('cloud-pod-rejection-reason').required = rejecting;

  $('cloud-pod-review-save').textContent =
    rejecting ? 'Confirm Rejection' : 'Verify POD';

  podClearError('cloud-pod-review-error');

  $('cloud-pod-review-dialog').showModal();
}

async function savePodReview(event) {
  event.preventDefault();

  const review = podReviewContext;
  const context = review?.context;

  if (!podIsCurrent(context) || podBusy) return;

  podClearError('cloud-pod-review-error');

  const rejecting = review.decision === 'reject';

  const reason =
    $('cloud-pod-rejection-reason').value.trim();

  if (rejecting && (reason.length < 5 || reason.length > 500)) {
    podDisplayError(
      new Error('Rejection reason must be 5–500 characters.'),
      'cloud-pod-review-error'
    );
    return;
  }

  const button = $('cloud-pod-review-save');

  podBusy = true;
  button.disabled = true;
  $('cloud-pod-review-cancel').disabled = true;
  button.textContent = 'Saving...';

  try {
    const path =
      `${podEndpoint(context.loadId)}/${
        encodeURIComponent(review.documentId)
      }/${review.decision}`;

    const result = await podRequest(
      context,
      path,
      rejecting
        ? {
            method: 'POST',
            contentType: 'application/json',
            body: JSON.stringify({ reason })
          }
        : { method: 'POST' }
    );

    if (!podIsCurrent(context)) return;

    const expectedStatus =
      rejecting ? 'pending' : 'verified';

    if (
      String(result?.id) !== review.documentId ||
      result?.pod_status !== expectedStatus
    ) {
      throw new Error(
        'We couldn’t confirm the review. Refresh before trying again.'
      );
    }

    podCloseReview();

    await load();

    if (podIsCurrent(context)) {
      await podRefresh(context);
    }

  } catch (error) {
    if (!podIsCurrent(context)) return;

    if (error?.status === 401) {
      context.session.onSignOut?.();
      return;
    }

    podDisplayError(
      error,
      'cloud-pod-review-error'
    );
  } finally {
    podBusy = false;
    button.disabled = false;
    $('cloud-pod-review-cancel').disabled = false;
    button.textContent =
      rejecting ? 'Confirm Rejection' : 'Verify POD';
  }
}

async function load() {

    if (!state) return;



    const ticket = ++revision;



    // Clear old data immediately when an agency changes.

    state.ready = false;
    state.records = {};



    const root = $('cloud-page-root');

    root.innerHTML = `

      <div class="record-empty">

        Loading your workspace…

      </div>

    `;







    navigation();



    try {

      const verification = await apiGet(

        '/api/auth/agency-check'

      );



      if (!state || ticket !== revision) return;



      state.role = verification.agency.role;



      if (!allowed(state.page)) {

        state.page = 'overview';

      }



      if (state.role === 'viewer' && state.page === 'overview') {
        state.ready = true;

        draw();

        return;

      }



      const endpoints = {

        overview: [

          'loads', 'carriers', 'trucks', 'drivers',

          ...(finance.has(state.role) ? ['invoices'] : [])

        ],

        loads: ['loads', 'carriers', 'brokers', 'trucks', 'drivers'],

        carriers: ['carriers'],

        brokers: ['brokers'],

        billing: ['invoices', 'carriers'],
        trucks: ['trucks', 'carriers'],
        drivers: ['drivers', 'carriers'],
        settings: [],
        team: ['carriers'],
        pod: ['loads', 'carriers'],
        reports: [], help: [],

      }[state.page];



      const results = await Promise.all(

        endpoints.map(name =>

          apiGet(`/api/cloud/${name}`)

        )

      );



      if (!state || ticket !== revision) return;



      for (let i = 0; i < endpoints.length; i++) {

        if (!Array.isArray(results[i])) {

          throw new Error('We couldn’t load this page. Please try again.');

        }



        state.records[endpoints[i]] = results[i];

      }



      state.ready = true;
      draw();



    } catch (error) {

      if (!state || ticket !== revision) return;



      state.records = {};



      if (error.status === 401) {

        state.onSignOut();

        return;

      }



      root.innerHTML = title(

        '',

        'Unable to load this workspace',

        'Refresh to try again.'

      ) + `

        <div class="notice">

          ${esc(error.message)}

          

        </div>

      `;

    }

  }



  function close() {

  ++revision;



  const carrierDialog = $('cloud-carrier-dialog');



  if (carrierDialog?.open) {

    carrierDialog.close();

  }


carrierAccess.close();
const brokerDialog = $('cloud-broker-dialog');

if (brokerDialog?.open) {
  brokerDialog.close();
}
const loadDialog = $('cloud-load-dialog');

if (loadDialog?.open) {
  loadDialog.close();
}
closeFleetDialog();
closeAssignmentDialog();
closeWorkflowDialogs();
closePodDialogs();
  state = null;



  // Keep the rest of your original close() code.



    $('cloud-page-root').replaceChildren();

    $('cloud-nav').replaceChildren();

    $('cloud-agencies').replaceChildren();



    $('cloud-account-menu').open = false;
  $('cloud-account-email').textContent = '';
  setMenu(false);
  $('cloud-shell').hidden = true;

    $('login-panel').hidden = false;



    document.body.classList.remove('cloud-active');

  }



  async function open({

    getToken,

    agencies,

    agencyId,

    onSignOut, accountEmail = '', memberships = [], onJoin

  }) {

    if (

      typeof getToken !== 'function' ||

      !Array.isArray(agencies) ||

      !agencies.length

    ) {

      throw new Error(

        'We couldn’t open your workspace. Please sign in again.'

      );

    }



    close();



    state = {

      getToken,

      agencies,

      agencyId,

      onSignOut, accountEmail, memberships, onJoin, podFilter:'all',

      role: null,

      page: 'overview',

      search: '',

      records: {}

    };



    const selector = $('cloud-agencies');



    for (const agency of agencies) {

      const option = document.createElement('option');

      option.value = agency.id;

      option.textContent =

        agency.name;



      selector.appendChild(option);

    }



    selector.value = agencyId;



    $('cloud-account-email').textContent = accountEmail;
    $('cloud-account-email').hidden = !accountEmail;
    setMenu(false);

    $('cloud-search').value = '';



    $('login-panel').hidden = true;

    $('cloud-shell').hidden = false;



    document.body.classList.add('cloud-active');



    await load();

  }



  document.addEventListener('click', event => {

    if (!state) return;



    const button = event.target.closest(

      '[data-cloud-page]'

    );



    if (

      button &&

      $('cloud-shell').contains(button)

    ) {

      const page = button.dataset.cloudPage;



      if (

        pages.some(([name]) => name === page) &&

        allowed(page)

      ) {

        if (state.page !== page && carrierAccess.isWriting()) return;
        if (state.page !== page) carrierAccess.close();
        if (state.page !== page && $('cloud-load-dialog')?.open && !loadSaving) closeLoadDialog();
        setMenu(false);
        $('cloud-account-menu').open=false;
        state.page = page;

        state.search = '';



        $('cloud-search').value = '';



        load();

      }

    }

  });



  $('cloud-agencies').addEventListener(

    'change',

    event => {

      if (!state) return;
// E4 — Do not switch agencies during POD writes
if (podBusy) {
  event.target.value = state.agencyId;
  return;
}
if (workflowSaving) {
  event.target.value = state.agencyId;
  return;
}
if (fleetSaving || assignmentSaving) {
  event.target.value = state.agencyId;
  return;
}
if (loadSaving) {
  event.target.value = state.agencyId;
  return;
}
        if (brokerSaving || carrierAccess.isWriting()) {
        event.target.value = state.agencyId;
        return;
        }

          if (carrierSaving) {

      event.target.value = state.agencyId;

      return;

    }



    hideCarrierDialog();
    carrierAccess.close();
    closeBrokerDialog();
    closeLoadDialog();
    closeFleetDialog();
    closeAssignmentDialog();
    closeWorkflowDialogs();
    closePodDialogs();
      const selected = event.target.value;



      if (!state.agencies.some(a => a.id === selected)) {

        return;

      }

      setMenu(false);
    state.podFilter = 'all';
    state.agencyId = selected;
    state.role = null;

      state.page = 'overview';

      state.search = '';



      $('cloud-search').value = '';

      load();

    }

  );



  $('cloud-search').addEventListener('input', event => {

    if (!state) return;



    state.search = event.target.value;



    if (

      searchable[state.page] && state.ready

    ) {

      draw();

    }

  });



  $('cloud-refresh').addEventListener('click', () => {

    if (state) load();

  });



// ==============================================

// TASK 6C.3C — CARRIER UI EVENT HANDLERS

// ==============================================



// Add Carrier and Edit Pricing buttons are generated

// dynamically when the Carriers page renders.


// Safe deletion of unused carriers; never auto-retry a write.
$('cloud-shell').addEventListener('click', async event => {
  const button = event.target.closest('[data-cloud-carrier-delete]');
  if (!button) return;
  event.preventDefault();
  if (!state || state.page !== 'carriers' || !carrierEditors.has(state.role) || carrierSaving || button.disabled) return;
  const id = button.dataset.cloudCarrierDelete;
  const carrier = (state.records.carriers || []).find(row => row.carrier_id === id);
  if (!carrier || !/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(id)) return;
  const name = carrier.carrier?.legal_name || 'this carrier';
  if (!window.confirm(`Delete ${name} from this agency? Only unused carriers can be deleted. This cannot be undone.`)) return;
  const original = state, agency = state.agencyId;
  const current = () => state === original && state?.agencyId === agency && state.page === 'carriers';
  carrierSaving = true;
  button.disabled = true;
  button.textContent = 'Deleting…';
  try {
    const result = await carrierApiWrite('/api/cloud/carriers/' + encodeURIComponent(id), 'DELETE');
    if (!current()) return;
    if (result.id !== id || result.agency_id !== agency) throw new Error('Deletion outcome uncertain. Refresh carrier records before retrying.');
    await load();
  } catch (error) {
    if (!current()) return;
    if (error.status === 401) { original.onSignOut(); return; }
    const root = $('cloud-page-root');
    let notice = document.getElementById('cloud-carrier-action-error');
    if (!notice) {
      notice = document.createElement('div');
      notice.id = 'cloud-carrier-action-error';
      notice.className = 'notice';
      notice.setAttribute('role', 'alert');
      root.prepend(notice);
    }
    notice.textContent = error.message || 'Unable to delete carrier';
  } finally {
    carrierSaving = false;
    if (current() && button.isConnected) { button.disabled = false; button.textContent = 'Delete'; }
  }
});

$('cloud-shell').addEventListener('click', event => {
  const button = event.target.closest('[data-cloud-carrier-app-access]');
  if (!button || !state || state.page !== 'carriers' || !carrierEditors.has(state.role) || carrierSaving) return;
  const id = button.dataset.cloudCarrierAppAccess;
  const carrier = (state.records.carriers || []).find(row => (row.carrier_id || row.carrier?.id) === id);
  if (!carrier) return;
  carrierAccess.open(id, carrier.carrier?.legal_name || 'Selected carrier', state.onSignOut);
});

$('cloud-shell').addEventListener('click', event => {
  const button = event.target.closest(
    '[data-cloud-carrier-add], [data-cloud-carrier-edit]'
  );

  if (!button) return;

  event.preventDefault();

  if (!state || !carrierEditors.has(state.role)) {
    console.warn('Carrier editing is not authorized');
    return;
  }

  if (carrierSaving) {
    console.warn('A carrier save is already in progress');
    return;
  }

  try {
    if (button.hasAttribute('data-cloud-carrier-add')) {
      showCarrierDialog('create');
      return;
    }

    const carrierId =
      button.getAttribute('data-cloud-carrier-edit');

    if (!carrierId) {
      throw new Error('This carrier is no longer available.');
    }

    showCarrierDialog('edit', carrierId);

  } catch (error) {


    const root = $('cloud-page-root');
    let notice = document.getElementById(
      'cloud-carrier-action-error'
    );

    if (!notice) {
      notice = document.createElement('div');
      notice.id = 'cloud-carrier-action-error';
      notice.className = 'notice';
      notice.setAttribute('role', 'alert');
      root.prepend(notice);
    }

    notice.textContent =
      error.message || 'Unable to open carrier form';
  }
});




// Switch between percentage and flat weekly pricing.

$('cloud-carrier-fee-type').addEventListener(

  'change',

  updateCarrierFeeFields

);



// Submit carrier create/update requests.

$('cloud-carrier-form').addEventListener(

  'submit',

  saveCarrierForm

);



// Cancel without saving.

$('cloud-carrier-dismiss').addEventListener(

  'click',

  hideCarrierDialog

);



$('cloud-carrier-cancel').addEventListener(

  'click',

  hideCarrierDialog

);



// Prevent Escape from dismissing an in-progress save.

$('cloud-carrier-dialog').addEventListener(

  'cancel',

  event => {

    if (carrierSaving) {

      event.preventDefault();

    }

  }

);


// Task 6C.3D — Broker button actions.
$('cloud-shell').addEventListener('click', event => {
  const button = event.target.closest(
    '[data-cloud-broker-add], [data-cloud-broker-edit]'
  );

  if (!button) return;

  event.preventDefault();

  if (
    !state ||
    !brokerEditors.has(state.role) ||
    brokerSaving
  ) {
    return;
  }

  try {
    if (button.hasAttribute('data-cloud-broker-add')) {
      openBrokerDialog('create');
      return;
    }

    const brokerId = button.getAttribute(
      'data-cloud-broker-edit'
    );

    if (!brokerId) {
      throw new Error('This broker is no longer available.');
    }

    openBrokerDialog('edit', brokerId);

  } catch (error) {


    let notice = document.getElementById(
      'cloud-broker-action-error'
    );

    if (!notice) {
      notice = document.createElement('div');
      notice.id = 'cloud-broker-action-error';
      notice.className = 'notice';
      notice.setAttribute('role', 'alert');
      $('cloud-page-root').prepend(notice);
    }

    notice.textContent =
      error.message || 'Unable to open broker form.';
  }
});

$('cloud-broker-form').addEventListener(
  'submit',
  saveBrokerForm
);

$('cloud-broker-cancel').addEventListener(
  'click',
  () => {
    if (!brokerSaving) closeBrokerDialog();
  }
);

$('cloud-broker-close').addEventListener(
  'click',
  () => {
    if (!brokerSaving) closeBrokerDialog();
  }
);

$('cloud-broker-dialog').addEventListener(
  'cancel',
  event => {
    if (brokerSaving) event.preventDefault();
  }
);

$('cloud-broker-dialog').addEventListener(
  'close',
  () => {
    if (state) state.brokerForm = null;
  }
);


// ==============================================
// TASK 6C.3E-B — LOAD BUTTON HANDLERS
// ==============================================

$('cloud-shell').addEventListener('click', event => {
  const button = event.target.closest(
    '[data-cloud-load-add], [data-cloud-load-edit]'
  );

  if (!button) return;

  event.preventDefault();

  if (
    !state ||
    !loadEditors.has(state.role) ||
    loadSaving
  ) {
    return;
  }

  try {
    if (button.hasAttribute('data-cloud-load-add')) {
      openLoadDialog('create');
      return;
    }

    const loadId = button.getAttribute(
      'data-cloud-load-edit'
    );

    if (!loadId) {
      throw new Error('This load is no longer available.');
    }

    openLoadDialog('edit', loadId);

  } catch (error) {


    let notice = $('cloud-load-action-error');

    if (!notice) {
      notice = document.createElement('div');
      notice.id = 'cloud-load-action-error';
      notice.className = 'notice';
      notice.setAttribute('role', 'alert');

      $('cloud-page-root').prepend(notice);
    }

    notice.textContent =
      error.message || 'Unable to open load form.';
  }
});

$('cloud-shell').addEventListener('click',event=>{
  if(!event.target.closest('[data-cloud-rate-import]')||!state||state.page!=='loads')return;
  try {
    openLoadDialog('create');
    if(state.loadForm){
      $('final-rate-panel').hidden=false;
      $('cloud-load-title').textContent='Import Rate Confirmation with AI';
      $('final-rate-file').focus();
    }
  } catch(error){workflowActionError(error);}
});
$('final-rate-file').addEventListener('change', event => {
  clearRatePreview();
  const file = event.currentTarget.files[0];
  if (!file || file.size>6*1024*1024 || !['application/pdf','image/png','image/jpeg'].includes(file.type)) return;
  const preview = $('final-rate-preview');
  ratePreviewUrl = URL.createObjectURL(file);
  if (file.type.startsWith('image/')) {
    const thumbnail = document.createElement('img');
    thumbnail.src = ratePreviewUrl;
    thumbnail.alt = 'Selected rate confirmation preview';
    preview.append(thumbnail);
  }
  const link = document.createElement('a');
  link.href = ratePreviewUrl;
  link.target = '_blank';
  link.rel = 'noopener noreferrer';
  link.textContent = 'Open original document';
  preview.append(link);
  preview.hidden = false;
  if (state?.loadForm?.aiReview) $('final-rate-reviewed').checked = false;
});
$('final-rate-extract').addEventListener('click',async()=>{
  if(!state?.loadForm||state.loadForm.mode==='edit'||!loadEditors.has(state.role))return;
  const form=state.loadForm,captured=state,agency=state.agencyId,rev=revision,btn=$('final-rate-extract'),msg=$('final-rate-message'),dialog=$('cloud-load-dialog');
  const current=()=>state===captured&&state.agencyId===agency&&state.loadForm===form&&revision===rev&&dialog.open;
  const file=$('final-rate-file').files[0];
  if(!file||file.size>6*1024*1024||!['application/pdf','image/png','image/jpeg'].includes(file.type)){msg.textContent='Select a PDF, JPEG or PNG of up to 6 MiB.';return;}
  if(!$('final-rate-consent').checked){msg.textContent='Confirm permission to send this document to the external AI service.';return;}
  const token=state.getToken();if(!token){state.onSignOut();return;}
  btn.disabled=true;$('cloud-load-save').disabled=true;$('final-rate-file').disabled=true;msg.textContent='Extracting details…';
  try{
    const res=await fetch('/api/cloud/rate-confirmation/extract',{method:'POST',headers:{Authorization:'Bearer '+token,'X-Agency-ID':agency,'X-AI-Consent':'yes','Content-Type':file.type},body:file,cache:'no-store'});
    const data=await res.json().catch(()=>({}));if(!current())return;
    if(res.status===401){captured.onSignOut();return;}
    if(!res.ok){
      if(res.status===429){
        const detail=data.detail;
        const reason=detail?.code==='ai_provider_rate_limit'?'The AI provider is temporarily limiting extraction.'
          :detail?.code==='ai_upload_rate_limit'?'You’ve reached the rate confirmation upload limit.':'The rate confirmation service is busy.';
        const seconds=detail?.retry_after;
        const unit=seconds<60?'second':'minute';
        const count=seconds<60?seconds:Math.ceil(seconds/60);
        throw Error(reason+(Number.isSafeInteger(seconds)&&seconds>0?' Try again in '+count+' '+unit+(count===1?'':'s')+'.':' Try again shortly.'));
      }
      if(res.status===503)throw Error('AI-assisted import is currently unavailable.');
      throw Error(requestMessage(res.status,data.detail,'We couldn’t extract the details from this file.'));
    }
    if(!data.fields||data.review_required!==true)throw Error('We couldn’t confirm the extracted details.');
    const f=data.fields;
    form.aiReview=true;$('final-rate-review').hidden=false;$('final-rate-reviewed').checked=false;
    for(const [key,id] of Object.entries({load_number:'number',origin:'origin',destination:'destination',pickup_date:'pickup',delivery_date:'delivery',gross_usd:'gross'})) $('cloud-load-'+id).value=f[key]||'';
    const parties=window.DispatchlyFinal.matchParties(f,state.records.carriers||[],state.records.brokers||[]);
    $('cloud-load-carrier').value=parties.carrier;$('cloud-load-broker').value=parties.broker;
    msg.textContent=['Review all fields against the original document.', 'Detected carrier: '+(f.carrier_name||'Not detected')+' · broker: '+(f.broker_name||'Not detected')+'.',...(!parties.carrier||!parties.broker?['Select unmatched companies manually.']:[]),...(Array.isArray(data.warnings)?data.warnings:[])].join(' ');
  }catch(e){if(current())msg.textContent=(e instanceof TypeError ? 'We couldn’t connect to the import service.' : e.message)+' You can still enter the details manually.';}
  finally{if(current()){btn.disabled=false;$('cloud-load-save').disabled=false;$('final-rate-file').disabled=false;}}
});

$('cloud-load-form').addEventListener(
  'submit',
  saveLoadForm
);

$('cloud-load-cancel').addEventListener(
  'click',
  () => {
    if (!loadSaving) closeLoadDialog();
  }
);

$('cloud-load-close').addEventListener(
  'click',
  () => {
    if (!loadSaving) closeLoadDialog();
  }
);

$('cloud-load-dialog').addEventListener(
  'cancel',
  event => {
    if (loadSaving) event.preventDefault();
  }
);

$('cloud-load-dialog').addEventListener(
  'close',
  () => {
    if (state) state.loadForm = null;
  }
);

// Task 6C.3E-C3 — Fleet and assignment actions

$('cloud-shell').addEventListener('click', event => {
  const button = event.target.closest(
    '[data-cloud-fleet-add], ' +
    '[data-cloud-fleet-edit], ' +
    '[data-cloud-assignment-open]'
  );

  if (!button || !state) return;

  event.preventDefault();

  try {
    if (button.hasAttribute('data-cloud-fleet-add')) {
      openFleetDialog(
        button.dataset.cloudFleetAdd,
        'create'
      );
      return;
    }

    if (button.hasAttribute('data-cloud-fleet-edit')) {
      openFleetDialog(
        button.dataset.cloudFleetKind,
        'edit',
        button.dataset.cloudFleetEdit
      );
      return;
    }

    if (button.hasAttribute('data-cloud-assignment-open')) {
      openAssignmentDialog(
        button.dataset.cloudAssignmentOpen
      );
    }
  } catch (error) {


    let notice = $('cloud-fleet-action-error');

    if (!notice) {
      notice = document.createElement('div');
      notice.id = 'cloud-fleet-action-error';
      notice.className = 'notice';
      notice.setAttribute('role', 'alert');
      $('cloud-page-root').prepend(notice);
    }

    notice.textContent = error.message || 'The requested action is unavailable.';
  }
});

$('cloud-fleet-form').addEventListener(
  'submit',
  saveFleetForm
);

$('cloud-assignment-form').addEventListener(
  'submit',
  saveAssignmentForm
);

$('cloud-fleet-cancel').addEventListener(
  'click',
  () => {
    if (!fleetSaving) closeFleetDialog();
  }
);

$('cloud-fleet-close').addEventListener(
  'click',
  () => {
    if (!fleetSaving) closeFleetDialog();
  }
);

$('cloud-assignment-cancel').addEventListener(
  'click',
  () => {
    if (!assignmentSaving) closeAssignmentDialog();
  }
);

$('cloud-assignment-close').addEventListener(
  'click',
  () => {
    if (!assignmentSaving) closeAssignmentDialog();
  }
);

$('cloud-fleet-dialog').addEventListener(
  'cancel',
  event => {
    if (fleetSaving) event.preventDefault();
  }
);

$('cloud-assignment-dialog').addEventListener(
  'cancel',
  event => {
    if (assignmentSaving) event.preventDefault();
  }
);

// =============================================
// TASK 6C.3E-D4 — WORKFLOW EVENT HANDLERS
// =============================================

function workflowActionError(error) {
  const root = $('cloud-page-root');
  if (!root) return;

  let notice = $('cloud-workflow-action-error');

  if (!notice) {
    notice = document.createElement('p');
    notice.id = 'cloud-workflow-action-error';
    notice.className = 'cloud-flow-error';
    notice.setAttribute('role', 'alert');
    root.prepend(notice);
  }

  notice.textContent =
    error.message || 'Unable to open load action';
}

// Delegated handler: Load rows are dynamically redrawn.
$('cloud-shell').addEventListener('click', event => {
  const target = event.target;

  if (!target?.closest || !state) return;

  const statusButton = target.closest(
    '[data-cloud-status-open]'
  );

  if (statusButton) {
    event.preventDefault();

    try {
      openWorkflowStatusDialog(
        statusButton.dataset.cloudStatusOpen,
        statusButton.dataset.cloudStatusNext
      );
    } catch (error) {
      workflowActionError(error);
    }

    return;
  }

  const historyButton = target.closest(
    '[data-cloud-history-open]'
  );

  if (historyButton) {
    event.preventDefault();

    openWorkflowHistory(
      historyButton.dataset.cloudHistoryOpen
    ).catch(workflowActionError);
  }
});

// Submit status changes.
$('cloud-status-form').addEventListener(
  'submit',
  saveWorkflowStatus
);

// Close confirmation.
$('cloud-status-cancel').addEventListener(
  'click',
  () => {
    if (!workflowSaving) {
      closeWorkflowStatusDialog();
    }
  }
);

$('cloud-status-close').addEventListener(
  'click',
  () => {
    if (!workflowSaving) {
      closeWorkflowStatusDialog();
    }
  }
);

// Prevent Escape from interrupting an active save.
$('cloud-status-dialog').addEventListener(
  'cancel',
  event => {
    if (workflowSaving) {
      event.preventDefault();
    } else {
      workflowOperation = null;
    }
  }
);

// Close history.
$('cloud-history-close').addEventListener(
  'click',
  closeWorkflowHistoryDialog
);

$('cloud-history-done').addEventListener(
  'click',
  closeWorkflowHistoryDialog
);

$('cloud-history-dialog').addEventListener(
  'cancel',
  () => {
    workflowHistoryRequest = null;
  }
);

  $('cloud-signout').addEventListener('click', () => {

    if (state) state.onSignOut();

  });



  $('cloud-home').addEventListener('click', () => {

    if (!state) return;

    state.page = 'overview';

    load();
  });

  window.DispatchlyCloud = Object.freeze({
    open,
    close

  });

// ===========================================
// TASK 6C.3E-E4 — POD EVENT HANDLERS
// ===========================================

// Dynamically rendered View POD buttons
$('cloud-shell').addEventListener('click', event => {
  const button = event.target.closest?.(
    '[data-cloud-pod-open]'
  );

  if (!button || !state) return;

  event.preventDefault();

  openPodDialog(
    button.getAttribute('data-cloud-pod-open')
  ).catch(error => {
    workflowActionError(error);
  });
});

// Upload the selected document
$('cloud-pod-upload-form').addEventListener(
  'submit',
  savePodUpload
);

// Private document actions
$('cloud-pod-dialog').addEventListener(
  'click',
  event => {
    const button = event.target.closest?.(
      '[data-cloud-pod-preview], ' +
      '[data-cloud-pod-download], ' +
      '[data-cloud-pod-verify], ' +
      '[data-cloud-pod-reject]'
    );

    if (!button || !podContext || podBusy) return;

    event.preventDefault();

    try {
      if (button.hasAttribute(
        'data-cloud-pod-preview'
      )) {
        podPreviewDocument(
          button.getAttribute('data-cloud-pod-preview')
        );
        return;
      }

      if (button.hasAttribute(
        'data-cloud-pod-download'
      )) {
        podDownloadDocument(
          button.getAttribute('data-cloud-pod-download')
        );
        return;
      }

      if (button.hasAttribute(
        'data-cloud-pod-verify'
      )) {
        openPodReview(
          button.getAttribute('data-cloud-pod-verify'),
          'verify'
        );
        return;
      }

      if (button.hasAttribute(
        'data-cloud-pod-reject'
      )) {
        openPodReview(
          button.getAttribute('data-cloud-pod-reject'),
          'reject'
        );
      }

    } catch (error) {
      podDisplayError(error);
    }
  }
);

// Review confirmation
$('cloud-pod-review-form').addEventListener(
  'submit',
  savePodReview
);

// Closing POD Management
function requestPodClose() {
  if (podBusy) {
    podDisplayError(
      new Error(
        'A POD operation is in progress. ' +
        'Do not interrupt the upload or review.'
      )
    );
    return;
  }

  closePodDialogs();
}

$('cloud-pod-close').addEventListener(
  'click',
  requestPodClose
);

$('cloud-pod-done').addEventListener(
  'click',
  requestPodClose
);

$('cloud-pod-preview-close').addEventListener(
  'click',
  podClosePreview
);

// Closing review confirmation
$('cloud-pod-review-cancel').addEventListener(
  'click',
  () => {
    if (!podBusy) podCloseReview();
  }
);

// Prevent Escape while a write is in progress
$('cloud-pod-dialog').addEventListener(
  'cancel',
  event => {
    if (podBusy) {
      event.preventDefault();
    } else {
      closePodDialogs();
    }
  }
);

$('cloud-pod-review-dialog').addEventListener(
  'cancel',
  event => {
    if (podBusy) {
      event.preventDefault();
    } else {
      podReviewContext = null;
    }
  }
);

})();
