const assert = require('node:assert/strict');
const { mount } = require('../static/cloud-carrier-access.js');

class Element {
  constructor(tagName = '') {
    this.tagName = tagName;
    this.children = [];
    this.handlers = {};
    this.attributes = {};
    this.value = this.textContent = '';
  }
  setAttribute(name, value) { this.attributes[name] = value; }
  addEventListener(type, callback) { this.handlers[type] = callback; }
  fire(type) { this.handlers[type]({ preventDefault() {} }); }
  querySelectorAll(tag) { return this.children.flatMap(child => child.tagName === tag ? [child] : child.querySelectorAll(tag)); }
  append(node) { this.children.push(node); }
  replaceChildren(...nodes) { this.children = nodes; }
}

async function main() {
  const dialog = new Element();
  const elements = Object.fromEntries(['form', 'email', 'grant', 'refresh', 'close', 'accounts', 'history', 'notice', 'error', 'company']
    .map(key => [key, new Element()]));
  dialog.ownerDocument = { createElement: tag => new Element(tag) };
  dialog.querySelector = selector => elements[selector.split('"')[1]];
  dialog.showModal = () => { dialog.open = true; };
  dialog.close = () => { dialog.open = false; };
  let valid = true;
  elements.form.reportValidity = () => valid;
  elements.form.reset = () => { elements.email.value = ''; };

  const base = '/api/cloud/carriers/carrier-id/app-access';
  const date = '2026-11-25T00:00:00Z';
  const email = 'dispatch@example.test';
  const htmlText = '<test@example.test>';
  const account = { email, user_id: 'carrier-user', status: 'active', granted_at: date };
  const view = { accounts: [], history: [] };
  let confirmed = true, signOuts = 0, reads = 0, readOverride, writeOverride;
  const writes = [];
  const access = mount({
    dialog,
    confirm: message => { assert.match(message, /Example Freight/); return confirmed; },
    read: async path => {
      reads += 1;
      assert.equal(path, base);
      return readOverride ? readOverride() : view;
    },
    write: async (path, method, payload) => {
      writes.push([path, method, payload]);
      return writeOverride ? writeOverride() : view;
    }
  });
  const flush = () => new Promise(setImmediate);
  const opening = access.open('carrier-id', 'Example Freight', () => { signOuts += 1; });
  assert.equal(elements.grant.disabled, true);
  assert.match(elements.notice.textContent, /Loading/);
  await opening;
  assert.equal(elements.accounts.children[0].textContent, 'No linked accounts.');

  elements.email.value = ` ${email} `;
  valid = false;
  elements.form.fire('submit');
  valid = true;
  confirmed = false;
  elements.form.fire('submit');
  assert.equal(writes.length, 0);

  confirmed = true;
  view.accounts = [account, { ...account, user_id: 'other', email: htmlText, status: 'unavailable' }];
  view.history = [{ action: 'granted', email, at: date, actor_id: 'owner-id' }];
  elements.form.fire('submit');
  assert.equal(access.isWriting(), true);
  assert.equal(elements.close.disabled, true);
  await flush();
  assert.deepEqual(writes[0], [base, 'POST', { email }]);
  assert.equal(elements.email.value, '');
  assert.match(elements.notice.textContent, /granted/);
  assert.match(elements.accounts.children[1].textContent, /Unavailable/);
  assert.ok(elements.accounts.children[1].textContent.includes(htmlText));
  assert.match(elements.history.children[0].textContent, /Access granted.*dispatch@example\.test/);
  assert.doesNotMatch(elements.history.children[0].textContent, /owner-id/);

  view.accounts[1] = { ...view.accounts[1], status: 'revoked', revoked_at: date };
  elements.accounts.children[1].children[0].fire('click');
  await flush();
  assert.deepEqual(writes[1], [base + '/other', 'DELETE', undefined]);
  assert.match(elements.accounts.children[1].textContent, /Revoked/);
  assert.equal(elements.accounts.children[1].children.length, 0);

  writeOverride = () => { throw Error('Refresh before retrying.'); };
  elements.accounts.children[0].children[0].fire('click');
  await flush();
  assert.equal(elements.grant.disabled, true);
  assert.match(elements.error.textContent, /Refresh/);
  elements.refresh.fire('click');
  await flush();
  assert.equal(elements.grant.disabled, false);
  assert.equal(reads, 2);

  let finishRead;
  readOverride = () => new Promise(resolve => { finishRead = resolve; });
  elements.refresh.fire('click');
  access.close();
  finishRead(view);
  await flush();
  assert.equal(dialog.open, false);
  assert.deepEqual(elements.accounts.children, []);
  assert.equal(elements.company.textContent, '');

  readOverride = () => { throw Object.assign(Error('Expired'), { status: 401 }); };
  await access.open('carrier-id', 'Example Freight', () => { signOuts += 1; access.close(); });
  assert.equal(signOuts, 1);
  assert.equal(dialog.open, false);
  console.log('PASS carrier app access dialog: validation, confirmation, get, grant, revoke, retry, stale response, sign-out');
}

main().catch(error => { console.error(error); process.exitCode = 1; });
