/* Staff workflow for the selected agency's Dispatchly Carrier account links. */
(() => {
  'use strict';

  function mount({ dialog, read, write, confirm }) {
    const element = key => dialog.querySelector(`[data-app-access="${key}"]`);
    const form = element('form'), email = element('email');
    const grant = element('grant'), refresh = element('refresh'), dismiss = element('close');
    const accounts = element('accounts'), history = element('history');
    const notice = element('notice'), error = element('error');
    let context = null;

    function item(text, className) {
      const row = dialog.ownerDocument.createElement('li');
      row.textContent = text;
      if (className) row.className = className;
      return row;
    }

    function when(value) {
      if (!value) return '';
      const date = new Date(value);
      return Number.isFinite(date.getTime()) ? date.toLocaleString() : '';
    }

    function render(view) {
      const accountRows = view.accounts.map(account => {
        const label = account.status === 'active' ? 'Active' :
          account.status === 'revoked' ? 'Revoked' : 'Unavailable';
        const date = when(account.revoked_at || account.granted_at);
        const row = item([account.email, label, date].filter(Boolean).join(' · '), 'carrier-access-account');
        if (account.status === 'active' || account.status === 'unavailable') {
          const button = dialog.ownerDocument.createElement('button');
          button.type = 'button';
          button.className = 'cloud-carrier-secondary';
          button.textContent = 'Revoke';
          button.setAttribute('aria-label', `Revoke access for ${account.email}`);
          button.addEventListener('click', () => {
            if (!context || context.busy || !context.ready) return;
            if (confirm(`Revoke Dispatchly Carrier access for ${account.email} at ${context.name}?`)) {
              run('DELETE', '/' + encodeURIComponent(account.user_id), undefined, 'App access revoked.');
            }
          });
          row.append(button);
        }
        return row;
      });
      const historyRows = view.history.map(event => {
        const action = event.action === 'granted' ? 'Access granted' :
          event.action === 'revoked' ? 'Access revoked' : String(event.action);
        return item([action, event.email, when(event.at)]
          .filter(Boolean).join(' · '));
      });
      accounts.replaceChildren(...(accountRows.length ? accountRows : [item('No linked accounts.')]));
      history.replaceChildren(...(historyRows.length ? historyRows : [item('No access changes recorded.')]));
    }

    function updateControls() {
      email.disabled = grant.disabled = !context?.ready || !!context?.busy;
      refresh.disabled = !!context?.busy;
      dismiss.disabled = !!context?.writing;
      dialog.setAttribute('aria-busy', String(!!context?.busy));
      for (const button of accounts.querySelectorAll('button')) button.disabled = email.disabled;
    }

    async function run(method, suffix = '', payload, success = '') {
      const active = context;
      if (!active || active.busy) return;
      active.busy = true;
      active.writing = method !== 'GET';
      active.ready = false;
      error.textContent = '';
      notice.textContent = active.writing ? 'Saving mobile access…' : 'Loading mobile access…';
      updateControls();
      try {
        const view = active.writing
          ? await write(active.path + suffix, method, payload)
          : await read(active.path);
        // A response may arrive after sign-out, agency switching or closing the dialog.
        if (context !== active) return;
        if (!Array.isArray(view?.accounts) || !Array.isArray(view?.history)) {
          throw new Error('We couldn’t load the updated accounts. Refresh before retrying.');
        }
        render(view);
        active.ready = true;
        if (method === 'POST') form.reset();
        notice.textContent = success;
      } catch (failure) {
        if (context !== active) return;
        if (failure.status === 401) {
          active.onSignOut();
          return;
        }
        notice.textContent = '';
        error.textContent = failure.message || 'We couldn’t load or update mobile access. Please try again.';
      } finally {
        if (context === active) {
          active.busy = active.writing = false;
          updateControls();
        }
      }
    }

    function reset() {
      context = null;
      // Remove account emails immediately when the selected workspace changes.
      element('company').textContent = '';
      accounts.replaceChildren();
      history.replaceChildren();
      error.textContent = notice.textContent = '';
      form.reset();
      updateControls();
    }

    function close() {
      reset();
      if (dialog.open) dialog.close();
    }

    dismiss.addEventListener('click', () => { if (!context?.writing) close(); });
    dialog.addEventListener('cancel', event => {
      event.preventDefault();
      if (!context?.writing) close();
    });
    refresh.addEventListener('click', () => run('GET'));
    form.addEventListener('submit', event => {
      event.preventDefault();
      if (!context?.ready || context.busy) return;
      email.value = email.value.trim();
      if (!form.reportValidity()) return;
      if (confirm(`Grant ${email.value} access to ${context.name} through Dispatchly Carrier?`)) {
        run('POST', '', { email: email.value }, 'App access granted.');
      }
    });

    return {
      open(carrierId, name, onSignOut) {
        if (dialog.open) return;
        reset();
        context = { path: '/api/cloud/carriers/' + encodeURIComponent(carrierId) + '/app-access', name, onSignOut };
        element('company').textContent = name;
        dialog.showModal();
        return run('GET');
      },
      close,
      isWriting: () => !!context?.writing,
    };
  }

  const api = { mount };
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  else window.DispatchlyCarrierAccess = api;
})();
