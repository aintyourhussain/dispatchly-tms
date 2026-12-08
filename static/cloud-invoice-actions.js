/* Invoice register actions. All financial amounts and transitions are validated by TMS. */
(function (global) {
  'use strict';
  const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  const methods = [
    ['ach', 'ACH transfer'], ['wire', 'Wire transfer'], ['check', 'Check'],
    ['cash', 'Cash'], ['card', 'Card'], ['other', 'Other']
  ];
  const money = new Intl.NumberFormat('en-US', {style: 'currency', currency: 'USD'});
  const calendar = new Intl.DateTimeFormat('en-US', {dateStyle: 'medium', timeZone: 'UTC'});
  const usd = cents => Number.isSafeInteger(cents) ? money.format(cents / 100) : 'Unknown';
  const esc = value => String(value ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const uncertainInvoices = new Set();

  function dateLabel(value) {
    const date = new Date(String(value ?? ''));
    return Number.isFinite(date.valueOf()) ? calendar.format(date) : 'Date unavailable';
  }

  function statusLabel(invoice) {
    if (invoice?.status === 'issued' && Number.isSafeInteger(invoice.recorded_payment_cents)
        && Number.isSafeInteger(invoice.fee_cents) && invoice.recorded_payment_cents > 0
        && invoice.recorded_payment_cents < invoice.fee_cents) return 'Partially Paid';
    return {draft: 'Draft', issued: 'Issued', paid: 'Paid', void: 'Void'}[invoice?.status] || 'Unknown';
  }

  function parseCents(input) {
    const match = /^(\d{1,12})(?:\.(\d{1,2}))?$/.exec(String(input).trim());
    if (!match) throw new Error('Enter a positive amount in USD with up to two decimal places.');
    const cents = Number(match[1]) * 100 + Number((match[2] || '').padEnd(2, '0'));
    if (!Number.isSafeInteger(cents) || cents <= 0) throw new Error('Enter a payment amount greater than zero.');
    return cents;
  }

  function historyMarkup(data) {
    const payments = data.payments || [];
    const issued = data.issuance_event;
    const voided = data.void_event;
    return `
      <p class="final-pill">${statusLabel(data)}</p>
      <dl class="invoice-history-totals">
        <div><dt>Recorded payments</dt><dd>${usd(data.recorded_payment_cents)}</dd></div>
        <div><dt>Outstanding balance</dt><dd>${usd(data.outstanding_cents)}</dd></div>
      </dl>
      ${issued ? `<p><strong>${esc(issued.invoice_number)}</strong> issued ${dateLabel(issued.issued_date)}.</p>` : ''}
      ${voided ? `<p><strong>Reason for voiding</strong><br>${esc(voided.reason)}</p>` : ''}
      <h3>Payment activity</h3>
      ${payments.length ? `<div class="table-wrap"><table class="data-table"><thead><tr>
        <th scope="col">Received</th><th scope="col">Method</th><th scope="col">Amount</th>
      </tr></thead><tbody>${payments.map(payment => `<tr>
        <td>${dateLabel(payment.received_date)}</td>
        <td>${esc(methods.find(([key]) => key === payment.method)?.[1] || 'Other')}
          ${payment.reference ? `<small class="invoice-payment-reference">${esc(payment.reference)}</small>` : ''}
        </td><td>${usd(payment.amount_cents)}</td>
      </tr>`).join('')}</tbody></table></div>` : '<p>No payments have been recorded for this invoice.</p>'}`;
  }

  function operationError(status) {
    if (status === 403) return 'You don’t have permission to make this change.';
    if (status === 404) return 'This invoice is no longer available. Refresh the invoice list.';
    if (status === 409) return 'The invoice has changed. Review its history and refresh before trying again.';
    if (status === 422) return 'Review the invoice and the details you entered, then try again.';
    return 'We couldn’t complete your request. Please try again.';
  }

  function mount(root, ctx) {
    if (!root) return;
    const doc = root.ownerDocument;
    const panel = doc.createElement('div');
    panel.innerHTML = `
      <p class="invoice-notice final-message" role="status" aria-live="polite"></p>
      <dialog class="invoice-dialog" aria-labelledby="invoice-action-title">
        <h2 id="invoice-action-title"></h2>
        <form>
          <div class="invoice-dialog-content"></div>
          <p class="final-message invoice-dialog-message" role="status" aria-live="polite"></p>
          <div class="invoice-dialog-actions">
            <button class="btn" type="button" data-invoice-cancel>Cancel</button>
            <button class="btn primary" type="submit">Continue</button>
          </div>
        </form>
      </dialog>`;
    root.insertAdjacentElement('afterend', panel);
    const dialog = panel.querySelector('dialog');
    const heading = panel.querySelector('h2');
    const form = panel.querySelector('form');
    const content = panel.querySelector('.invoice-dialog-content');
    const message = panel.querySelector('.invoice-dialog-message');
    const notice = panel.querySelector('.invoice-notice');
    const cancel = panel.querySelector('[data-invoice-cancel]');
    const submit = panel.querySelector('[type="submit"]');
    let active = null, busy = false;

    const say = (element, text, error = false) => {
      element.textContent = text;
      element.dataset.error = String(error);
    };
    function show(action, title, markup, confirmLabel = '') {
      heading.textContent = title;
      content.innerHTML = markup;
      say(message, '');
      cancel.textContent = confirmLabel ? 'Cancel' : 'Close';
      submit.hidden = !confirmLabel;
      submit.textContent = confirmLabel;
      submit.classList.toggle('invoice-danger', action === 'void');
      dialog.showModal();
    }
    function ask(action, id, button, invoice) {
      const name = esc(invoice.invoice_number || 'Draft invoice');
      active = {action, id, button, invoice};
      if (action === 'issue') {
        show(action, 'Issue invoice', `<p>Issue this invoice for <strong>${usd(invoice.fee_cents)}</strong>?</p>
          <p>Issuing assigns an official invoice number and locks the charges.</p>`, 'Issue invoice');
      } else if (action === 'void') {
        show(action, 'Void invoice', `<p><strong>${name}</strong></p>
          <p>The invoice and any official number stay in your history. Eligible loads can be billed again.</p>
          <label>Reason for voiding <textarea name="reason" required minlength="5" maxlength="500" rows="3"></textarea></label>`, 'Void invoice');
      } else if (action === 'payment') {
        const due = invoice.fee_cents - invoice.recorded_payment_cents;
        const today = new Date().toISOString().slice(0, 10);
        show(action, 'Record payment', `<p><strong>${name}</strong> · ${usd(due)} outstanding</p>
          <div class="invoice-dialog-grid">
            <label>Amount received (USD)<input name="amount" required inputmode="decimal" value="${(due / 100).toFixed(2)}"></label>
            <label>Payment method<select name="method">${methods.map(([value, label]) => `<option value="${value}">${label}</option>`).join('')}</select></label>
            <label>Date received<input name="received_date" type="date" required max="${today}" value="${today}"></label>
            <label>Payment reference (optional)<input name="reference" maxlength="200"></label>
          </div><p class="final-note">Record funds already received. Leave card and bank account numbers out of the reference.</p>`, 'Record payment');
      }
    }
    function formData(invoice, action) {
      if (action === 'issue') return undefined;
      if (action === 'void') {
        const reason = form.elements.reason.value.trim();
        if (reason.length < 5 || reason.length > 500) throw new Error('Enter a reason between 5 and 500 characters.');
        return {reason};
      }
      const amount_cents = parseCents(form.elements.amount.value);
      if (amount_cents > invoice.fee_cents - invoice.recorded_payment_cents) {
        throw new Error('The amount is greater than the outstanding balance.');
      }
      const method = form.elements.method.value;
      const reference = form.elements.reference.value.trim();
      const received_date = form.elements.received_date.value;
      if (!methods.some(([key]) => key === method) || reference.length > 200
          || !/^\d{4}-\d{2}-\d{2}$/.test(received_date) || received_date > new Date().toISOString().slice(0, 10)) {
        throw new Error('Review the method, reference and payment date.');
      }
      return {request_id: global.crypto.randomUUID(), amount_cents, method, reference, received_date};
    }
    function setBusy(value, button) {
      busy = value;
      [...form.elements].forEach(element => { element.disabled = value; });
      if (button.isConnected) button.disabled = value;
    }
    async function perform({action, id, button, invoice}, body) {
      if (!ctx.isCurrent() || busy) return;
      const token = ctx.getToken();
      if (!token) { ctx.onUnauthorized(); return; }
      const write = ['issue', 'payment', 'void'].includes(action);
      const scope = ctx.agencyId + ':' + id;
      const base = '/api/cloud/invoices/' + encodeURIComponent(id);
      const suffix = {pdf: '/pdf', issue: '/issue', payment: '/payments', history: '/payments', void: '/void'}[action];
      const status = dialog.open ? message : notice;
      let submitted = write;
      setBusy(true, button);
      say(status, action === 'pdf' ? 'Preparing the PDF…' : action === 'history' ? 'Loading invoice history…' : 'Saving…');
      try {
        const headers = {Authorization: 'Bearer ' + token, 'X-Agency-ID': ctx.agencyId};
        if (body) headers['Content-Type'] = 'application/json';
        const response = await global.fetch(base + suffix, {
          method: write ? 'POST' : 'GET', headers, cache: 'no-store', ...(body ? {body: JSON.stringify(body)} : {})
        });
        if (!ctx.isCurrent()) return;
        if (response.status === 401) { ctx.onUnauthorized(); return; }
        if (!response.ok) {
          if (response.status < 500) submitted = false;
          throw new Error(operationError(response.status));
        }
        if (action === 'pdf') {
          if (!(response.headers.get('content-type') || '').startsWith('application/pdf')) throw new Error('The invoice PDF is unavailable.');
          const blob = await response.blob();
          if (!ctx.isCurrent()) return;
          const url = global.URL.createObjectURL(blob);
          const link = doc.createElement('a');
          link.href = url;
          const filename = invoice.invoice_number?.replace(/[^A-Za-z0-9_-]/g, '');
          link.download = filename ? `${filename}.pdf` : 'draft-invoice.pdf';
          doc.body.appendChild(link);
          link.click();
          link.remove();
          global.setTimeout(() => global.URL.revokeObjectURL(url), 10000);
          say(status, 'Invoice PDF downloaded.');
          return;
        }
        const data = await response.json();
        if (!ctx.isCurrent()) return;
        if (data.id !== id || data.agency_id !== ctx.agencyId) throw new Error('We couldn’t confirm the invoice details.');
        if (action === 'history') {
          content.innerHTML = historyMarkup(data);
          say(status, '');
          if (uncertainInvoices.has(scope)) {
            await ctx.refresh();
            if (ctx.isCurrent()) uncertainInvoices.delete(scope);
          }
          return;
        }
        submitted = false;
        try { await ctx.refresh(); }
        catch (_) {
          if (ctx.isCurrent()) {
            uncertainInvoices.add(scope);
            dialog.close();
            say(notice, 'Your change was saved. Open invoice history to refresh the list before making another change.', true);
          }
          return;
        }
        if (!ctx.isCurrent()) return;
        dialog.close();
        say(notice, action === 'issue' ? `Invoice ${data.invoice_number} issued.`
          : action === 'payment' ? `Payment recorded. Outstanding balance ${usd(data.outstanding_cents)}.` : 'Invoice voided.');
      } catch (error) {
        if (!ctx.isCurrent()) return;
        if (submitted) {
          uncertainInvoices.add(scope);
          dialog.close();
          say(notice, 'We couldn’t confirm the result. Open invoice history before trying again.', true);
        } else {
          say(status, error instanceof TypeError ? operationError() : error.message || operationError(), true);
        }
      } finally {
        if (ctx.isCurrent()) setBusy(false, button);
      }
    }
    root.addEventListener('click', event => {
      const button = event.target.closest('[data-invoice-action]');
      if (!button || !root.contains(button) || !ctx.isCurrent() || busy || button.disabled) return;
      const {invoiceId: id, invoiceAction: action} = button.dataset;
      if (!uuid.test(id) || !['pdf', 'issue', 'payment', 'history', 'void'].includes(action)) return;
      const invoice = ctx.getInvoice(id);
      if (!invoice) return;
      if (action === 'pdf') return perform({id, action, button, invoice});
      if (action === 'history') {
        show(action, 'Invoice history', '');
        return perform({id, action, button, invoice});
      }
      if (uncertainInvoices.has(ctx.agencyId + ':' + id)) {
        say(notice, 'Open invoice history to confirm the previous change before trying again.', true);
        return;
      }
      if (action === 'issue' && invoice.status !== 'draft') return;
      if (action === 'payment' && (invoice.status !== 'issued' || !Number.isSafeInteger(invoice.recorded_payment_cents)
          || !Number.isSafeInteger(invoice.fee_cents) || invoice.recorded_payment_cents >= invoice.fee_cents)) return;
      ask(action, id, button, invoice);
    });
    form.addEventListener('submit', event => {
      event.preventDefault();
      if (!active || busy) return;
      try { return perform(active, formData(active.invoice, active.action)); }
      catch (error) { say(message, error.message, true); }
    });
    cancel.addEventListener('click', () => { if (!busy) dialog.close(); });
    dialog.addEventListener('cancel', event => { if (busy) event.preventDefault(); });
    dialog.addEventListener('close', () => { active = null; content.replaceChildren(); });
  }

  const api = {mount, parseCents, statusLabel};
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else global.DispatchlyInvoiceActions = api;
})(typeof window !== 'undefined' ? window : globalThis);
