'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {generateKeyPairSync, verify} = require('node:crypto');
const {widgetPushRequest, createWidgetBearer, createWidgetPushSender} = require('../common/apple_widget_push.cjs');
const token = 'ab'.repeat(32), at = 1_800_000_000_000;

test('fixed topics, neutral payload, bounded expiry and environment', () => {
  const base = {token, signalAt: at, now: at + 30_000, environment: 'sandbox'};
  const phone = widgetPushRequest({...base, kind: 'iphone'});
  assert.equal(phone.origin, 'https://api.sandbox.push.apple.com');
  assert.equal(phone.headers['apns-topic'], 'pl.diabeatthis.app.push-type.widgets');
  assert.equal(phone.headers['apns-push-type'], 'widgets');
  assert.equal(phone.headers['apns-priority'], '5');
  assert.equal(phone.headers['apns-expiration'], String((at + 240_000) / 1000));
  assert.deepEqual(JSON.parse(phone.body), {aps: {'content-changed': true}});
  const watch = widgetPushRequest({...base, kind: 'watch', environment: 'production'});
  assert.equal(watch.origin, 'https://api.push.apple.com');
  assert.equal(watch.headers['apns-topic'], 'pl.diabeatthis.app.watchkitapp.push-type.widgets');
  for (const patch of [{kind: 'activity'}, {kind: '__proto__'}, {environment: 'toString'}, {token: '../x'}, {token: 'a'.repeat(33)}, {now: at + 240_000}, {signalAt: at + 60_001}]) {
    assert.equal(widgetPushRequest({kind: 'iphone', ...base, ...patch}), null);
  }
});

test('provider JWT signature verifies and token is cached then rotated', () => {
  const {privateKey, publicKey} = generateKeyPairSync('ec', {namedCurve: 'prime256v1'});
  let now = at;
  const bearer = createWidgetBearer({team: 'TEAM000001', key: 'KEY0000001', privateKey: privateKey.export({format:'pem',type:'pkcs8'}), now: () => now});
  const first = bearer(), [head, payload, signature] = first.split('.');
  assert.equal(JSON.parse(Buffer.from(head, 'base64url')).alg, 'ES256');
  assert.deepEqual(JSON.parse(Buffer.from(payload, 'base64url')), {iss: 'TEAM000001', iat: at / 1000});
  assert.equal(verify('sha256', Buffer.from(`${head}.${payload}`), {key: publicKey, dsaEncoding:'ieee-p1363'}, Buffer.from(signature,'base64url')), true);
  now += 30 * 60_000; assert.equal(bearer(), first);
  now += 15 * 60_000; assert.notEqual(bearer(), first);
});

test('injected transport receives neutral request only; errors are sanitized', async () => {
  const requests = [];
  let response = {status: 200};
  const send = createWidgetPushSender({environment: 'sandbox', bearer: () => 'synthetic', now: () => at,
    transport: async request => { requests.push(request); if (response instanceof Error) throw response; return response; }});
  assert.deepEqual(await send({kind:'iphone', token, signalAt:at, glucose:142, topic:'untrusted'}), {status:'accepted'});
  assert.deepEqual(JSON.parse(requests[0].body), {aps: {'content-changed': true}});
  assert.equal(requests[0].headers.authorization, 'bearer synthetic');
  response = {status: 410, reason:'Unregistered'};
  assert.deepEqual(await send({kind:'iphone', token, signalAt:at}), {status:'unregistered'});
  response = new Error('sensitive transport detail');
  assert.deepEqual(await send({kind:'iphone', token, signalAt:at}), {status:'failed'});
  assert.deepEqual(await send({kind:'iphone', token, signalAt:at - 240_000}), {status:'skipped'});
  assert.equal(requests.length, 3);
});
