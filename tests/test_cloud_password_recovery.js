/* Drive the real sign-in script with a minimal DOM and a mocked Auth service. */
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../static/cloud-auth.js'), 'utf8');
const resetInputs = ['reset-email', 'reset-code', 'reset-password', 'reset-password-confirm'];

async function start(enabled) {
  const elements = new Map();
  const element = id => {
    if (!elements.has(id)) elements.set(id, {
      hidden: id === 'password-reset',
      value: '',
      dataset: {},
      classList: { toggle() {} },
      focus() {},
      reportValidity() { return true; },
      addEventListener(name, listener) { this[name] = listener; },
      reset() { resetInputs.forEach(input => { element(input).value = ''; }); },
    });
    return elements.get(id);
  };
  const requests = [];
  const results = [[200, {password_recovery: enabled, url: 'https://auth.example.test', publishable_key: 'mock-key'}]];
  vm.runInNewContext(source, {
    document: {getElementById: element},
    location: {hash: ''},
    fetch(url, request) {
      requests.push([url, request]);
      assert.ok(results.length, 'Unexpected request ' + url);
      const [status, body] = results.shift();
      return Promise.resolve({ok: status < 400, status, json: async () => body});
    },
  });
  await new Promise(setImmediate);
  element('email').value = 'owner@example.test';
  element('open-password-reset').onclick();
  return {element, requests, results};
}

(async () => {
  const disabled = await start(false);
  assert.equal(disabled.element('password-reset').hidden, true);
  assert.equal(disabled.element('open-password-reset').hidden, true);

  const {element, requests, results} = await start(true);
  assert.equal(element('reset-email').value, 'owner@example.test');
  results.push([400, {error_code: 'user_not_found'}]);
  await element('reset-send').onclick();
  assert.deepEqual(JSON.parse(requests.at(-1)[1].body), {email: 'owner@example.test'});
  assert.match(element('message').textContent, /check your inbox/);
  await element('reset-send').onclick();
  assert.equal(requests.length, 2);

  const submit = () => element('password-reset-form').submit({preventDefault() {}});
  element('reset-code').value = '000007';
  element('reset-password').value = 'candidate-password';
  element('reset-password-confirm').value = 'incorrect-confirmation';
  await submit();
  assert.equal(requests.length, 2);
  assert.match(element('message').textContent, /same new password/);

  element('reset-password-confirm').value = 'candidate-password';
  results.push([403, {error_code: 'otp_expired'}]);
  await submit();
  assert.match(element('message').textContent, /invalid or expired/);
  assert.equal(requests.length, 3);

  results.push([200, {access_token: 'mock-recovery-session'}], [422, {error_code: 'weak_password'}]);
  await submit();
  assert.deepEqual(JSON.parse(requests.at(-2)[1].body), {
    email: 'owner@example.test', token: '000007', type: 'recovery',
  });
  assert.match(element('message').textContent, /stronger password/);
  assert.equal(element('reset-code').value, '');
  assert.equal(element('reset-email').disabled, true);

  element('reset-password').value = element('reset-password-confirm').value = 'stronger-candidate-password';
  results.push([200, {}], [204, {}]);
  await submit();
  const update = requests.at(-2)[1];
  assert.equal(update.method, 'PUT');
  assert.equal(update.headers.Authorization, 'Bearer mock-recovery-session');
  assert.deepEqual(JSON.parse(update.body), {password: 'stronger-candidate-password'});
  assert.match(requests.at(-1)[0], /logout\?scope=local$/);
  assert.deepEqual(requests.slice(1).map(([url]) => new URL(url).pathname),
    ['/auth/v1/recover', '/auth/v1/verify', '/auth/v1/verify', '/auth/v1/user', '/auth/v1/user', '/auth/v1/logout']);
  assert.equal(element('password-reset').hidden, true);
  assert.equal(element('sign-in').hidden, false);
  assert.ok(resetInputs.every(input => element(input).value === ''));
  console.log('PASS cloud password recovery, OTP failure, password retry, and temporary session sign-out');
})().catch(error => { console.error(error); process.exitCode = 1; });
