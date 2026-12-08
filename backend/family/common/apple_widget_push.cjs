'use strict';
const {createPrivateKey, sign} = require('node:crypto');

const TTL_MS = 4 * 60_000;
const TOPICS = Object.freeze({iphone: 'pl.diabeatthis.app.push-type.widgets', watch: 'pl.diabeatthis.app.watchkitapp.push-type.widgets'});
const HOSTS = Object.freeze({sandbox: 'https://api.sandbox.push.apple.com', production: 'https://api.push.apple.com'});
const keyId = value => typeof value === 'string' && /^[A-Z0-9]{10}$/.test(value);
const deviceToken = value => typeof value === 'string' && /^(?:[0-9a-fA-F]{2}){16,128}$/.test(value);
const own = (object, key) => typeof key === 'string' && Object.hasOwn(object, key);

// Pure transport contract: the only possible payload is a neutral WidgetKit
// invalidation. Neither a measurement nor a health identifier may be passed.
function widgetPushRequest({kind, environment, token, signalAt, now}) {
  if (!own(TOPICS, kind) || !own(HOSTS, environment) || !deviceToken(token) ||
      !Number.isSafeInteger(signalAt) || !Number.isSafeInteger(now) || signalAt <= 0 ||
      signalAt > now + 30_000 || now - signalAt >= TTL_MS) return null;
  const expires = Math.floor(Math.min(signalAt + TTL_MS, now + TTL_MS) / 1000);
  if (expires <= Math.floor(now / 1000)) return null;
  return {
    origin: HOSTS[environment], path: `/3/device/${token.toLowerCase()}`,
    headers: {
      'apns-topic': TOPICS[kind], 'apns-push-type': 'widgets',
      'apns-priority': '5', 'apns-expiration': String(expires),
      'apns-collapse-id': 'glucose_available', 'content-type': 'application/json',
    },
    body: JSON.stringify({aps: {'content-changed': true}}),
  };
}

// Apple ES256 provider token, reused for 45 minutes. No secret is logged.
function createWidgetBearer({team, key, privateKey, now = Date.now}) {
  if (!keyId(team) || !keyId(key)) throw new Error('Invalid APNs configuration');
  let signingKey;
  try {
    signingKey = createPrivateKey(privateKey);
    if (signingKey.asymmetricKeyType !== 'ec' || signingKey.asymmetricKeyDetails?.namedCurve !== 'prime256v1') throw new Error();
  } catch (_) { throw new Error('Invalid APNs signing key'); }
  let cached, issued;
  return () => {
    const seconds = Math.floor(now() / 1000);
    if (!Number.isSafeInteger(seconds) || seconds <= 0) throw new Error('Invalid APNs clock');
    if (cached && seconds >= issued && seconds - issued < 45 * 60) return cached;
    const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
    const unsigned = `${encode({alg: 'ES256', kid: key})}.${encode({iss: team, iat: seconds})}`;
    const signature = sign('sha256', Buffer.from(unsigned), {key: signingKey, dsaEncoding: 'ieee-p1363'});
    cached = `${unsigned}.${signature.toString('base64url')}`;
    issued = seconds;
    return cached;
  };
}

// Deliberately injected transport. No network requests occur by importing the
// module, and no Firebase function is wired to production until admission,
// registration and environment provisioning have been verified.
function createWidgetPushSender({transport, bearer, environment, now = Date.now}) {
  if (!own(HOSTS, environment) || typeof transport !== 'function' || typeof bearer !== 'function') throw new Error('Invalid APNs configuration');
  return async ({kind, token, signalAt}) => {
    const request = widgetPushRequest({kind, token, signalAt, now: now(), environment});
    if (!request) return {status: 'skipped'};
    try {
      const response = await transport({...request, headers: {...request.headers, authorization: `bearer ${bearer()}`}});
      if (response?.status === 200) return {status: 'accepted'};
      // Caller must compare the registered token/revision before removing it.
      if (response?.status === 410 && response?.reason === 'Unregistered') return {status: 'unregistered'};
      return {status: 'failed'};
    } catch (_) { return {status: 'failed'}; }
  };
}

module.exports = {widgetPushRequest, createWidgetBearer, createWidgetPushSender};
