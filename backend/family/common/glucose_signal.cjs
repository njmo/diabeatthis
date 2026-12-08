'use strict';
const {hash} = require('./security.cjs');
const {admission, fenceRetention} = require('./apple_widget_registration.cjs');
const {familyMembershipPath} = require('./family_membership_path.cjs');
const validId = value => typeof value === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(value);
const ttlMs = 4 * 60 * 1000;
const appleFallbackIntervalMs = 20 * 60_000;

// A best-effort invalidation, not a medical alert. No health state in Firebase or push.
function createGlucoseSignalDispatcher({store, messaging, widgetSender, widgetEnvironment, widgetAccountAllowed, appleFallbackEnabled = () => false, now = Date.now, markerName = "glucoseDispatch"}) {
  if (markerName !== "glucoseDispatch" && markerName !== "glucoseAppleDispatch") throw new Error("Invalid dispatch marker");
  if (widgetSender && (!(widgetEnvironment === 'sandbox' || widgetEnvironment === 'production') ||
      typeof widgetAccountAllowed !== 'function')) throw new Error('Missing WidgetKit admission configuration');
  return async function dispatch(familyId, signalAt) {
    if (!validId(familyId) || !Number.isSafeInteger(signalAt) ||
        signalAt > now() + 30000 || now() - signalAt >= ttlMs) return;
    const targets = await store.runTransaction(async tx => {
      const current = (await tx.get(store.doc(`families/${familyId}/glucoseSignal/current`))).data();
      if (current?.at?.toMillis?.() !== signalAt && current?.at !== signalAt) return null;
      const consent = (await tx.get(store.doc(`families/${familyId}/glucoseConsent/current`))).data();
      const enabledAt = consent?.updatedAt?.toMillis?.() ?? consent?.updatedAt;
      if (consent?.enabled !== true || !Number.isSafeInteger(enabledAt) ||
          enabledAt > signalAt) return null;
      const marker = store.doc(`families/${familyId}/${markerName}/current`);
      const previous = (await tx.get(marker)).data();
      if ((previous?.at ?? 0) >= signalAt) return null;
      const family = (await tx.get(store.doc(`families/${familyId}`))).data();
      if (!validId(family?.childUid) || !Array.isArray(family.managerUids) ||
          !Array.isArray(family.memberUids) || family.memberUids.length > 6) return null;
      const child = (await tx.get(store.doc(familyMembershipPath(family.childUid)))).data();
      const childMember = (await tx.get(store.doc(`families/${familyId}/members/${family.childUid}`))).data();
      if (child?.familyId !== familyId || child.role !== 'child' ||
          childMember?.role !== 'child' || !family.memberUids.includes(family.childUid) ||
          consent.epoch !== hash(JSON.stringify([childMember.invitationId ?? '', childMember.joinedAt ?? 0]))) return null;
      const recipients = new Set();
      const appleFallback = new Set();
      const appleTokens = new Set();
      const lastAppleFallback = previous?.appleFallbackAt ?? 0;
      const canSendAppleFallback = appleFallbackEnabled() === true && Number.isSafeInteger(lastAppleFallback) &&
        (lastAppleFallback === 0 || now() - lastAppleFallback >= appleFallbackIntervalMs);
      const widgets = [];
      for (const uid of family.managerUids) {
        if (!validId(uid) || !family.memberUids.includes(uid) || uid === family.childUid) continue;
        const account = (await tx.get(store.doc(familyMembershipPath(uid)))).data();
        const member = (await tx.get(store.doc(`families/${familyId}/members/${uid}`))).data();
        if (account?.familyId !== familyId || account.role !== 'managingCaregiver' ||
            member?.role !== 'managingCaregiver') continue;
        const epoch = hash(JSON.stringify([member.invitationId ?? '', member.joinedAt ?? 0]));
        if (messaging) {
          const slots = await tx.get(store.collection(`familyPushDevices/${uid}/slots`));
          for (const slot of slots.docs) {
            const device = slot.data();
            if (device.familyId === familyId && device.epoch === epoch &&
                device.glucosePush === true && typeof device.token === 'string') {
              if (device.glucoseAppleFallbackUntil != null) {
                appleTokens.add(device.token);
                // An expired or malformed iOS slot never falls back to
                // the Android delivery cadence.
                if (canSendAppleFallback && Number.isSafeInteger(device.glucoseAppleFallbackUntil) &&
                    device.glucoseAppleFallbackUntil > now() &&
                    device.glucoseAppleFallbackUntil <= now() + 8 * 60 * 60_000 + 30_000) appleFallback.add(device.token);
              } else recipients.add(device.token);
            }
          }
        }
        if (widgetSender && Number.isSafeInteger(consent.revision) && consent.revision > 0) {
          const registered = await tx.get(store.collection(`appleGlucoseWidgets/${uid}/slots`).where('expiresAt', '>', now()).limit(8));
          for (const slot of registered.docs) {
            const widget = slot.data();
            if (widget.familyId === familyId && widget.epoch === epoch &&
                widget.childEpoch === consent.epoch && widget.consentRevision === consent.revision &&
                widget.environment === widgetEnvironment &&
                Number.isSafeInteger(widget.authTime) && Number.isSafeInteger(widget.issuedAt) && Number.isSafeInteger(widget.expiresAt) && widget.expiresAt > now() &&
                (widget.kind === 'iphone' || widget.kind === 'watch') &&
                typeof widget.token === 'string' && /^(?:[a-f0-9]{2}){16,128}$/.test(widget.token) &&
                typeof widget.digest === 'string' && /^[a-f0-9]{64}$/.test(widget.digest) &&
                Number.isSafeInteger(widget.counter) && widget.counter > 0) {
              widgets.push({...widget, ref: slot.ref, uid});
            }
          }
        }
      }
      // At-most-once invalidation: a failed send may be skipped, but the next
      // reading will supersede it. Never replay a stale measurement signal.
      tx.set(marker, {at: signalAt, ...(appleFallback.size ? {appleFallbackAt:now()} :
        lastAppleFallback > 0 ? {appleFallbackAt:lastAppleFallback} : {})});
      // Do not send two platform variants to the same token.
      for (const token of appleTokens) recipients.delete(token);
      return {tokens: [...recipients], appleFallback: [...appleFallback], widgets};
    });
    if (!targets) return;
    const ttl = Math.min(ttlMs, signalAt + ttlMs - now());
    if (ttl <= 0) return;
    const deliveries = [];
    if (targets.tokens.length) deliveries.push(Promise.resolve().then(() => messaging.sendEachForMulticast({
      tokens: targets.tokens,
      data: {type: 'glucose_available'},
      android: {priority: 'normal', ttl, collapseKey: 'glucose_available'},
    })));
    if (targets.appleFallback.length) deliveries.push(Promise.resolve().then(() => messaging.sendEachForMulticast({
      tokens: targets.appleFallback,
      data: {type: 'glucose_available'},
      apns: {headers: {'apns-push-type':'background','apns-priority':'5',
        'apns-collapse-id':'glucose_available','apns-expiration':String(Math.floor((now()+ttl)/1000))},
        payload:{aps:{contentAvailable:true}}},
    })));
    if (widgetSender) {
      // Deduplicate a device token for its fixed topic. Only registrations
      // independently admitted above can be invalidated by an APNs response.
      const grouped = new Map();
      for (const widget of targets.widgets) {
        const key = `${widget.kind}:${widget.token}`;
        const group = grouped.get(key) ?? [];
        group.push(widget);
        grouped.set(key, group);
      }
      for (const group of grouped.values()) deliveries.push((async () => {
        const stillAllowed = [];
        for (const widget of group) {
          let accountAllowed = false;
          try { accountAllowed = await widgetAccountAllowed(widget.uid, widget.authTime) === true; } catch (_) {}
          if (!accountAllowed) continue;
          const allowed = await store.runTransaction(async tx => {
            const current = (await tx.get(widget.ref)).data();
            if (current?.digest !== widget.digest || current.counter !== widget.counter ||
                current.token !== widget.token || current.expiresAt <= now()) return false;
            const binding = await admission(tx, store, widget.uid);
            return binding != null && Object.keys(binding).every(key => binding[key] === current[key]);
          });
          if (allowed) stillAllowed.push(widget);
        }
        if (!stillAllowed.length || now() - signalAt >= ttlMs) return;
        const {kind, token} = stillAllowed[0];
        const result = await widgetSender({kind, token, signalAt});
        if (result.status !== 'unregistered') return;
        for (const widget of stillAllowed) await store.runTransaction(async tx => {
          const current = (await tx.get(widget.ref)).data();
          // A late 410 must not remove a newly rotated registration.
          if (current?.token !== widget.token || current.digest !== widget.digest ||
              current.counter !== widget.counter) return;
          tx.delete(store.doc(`appleGlucoseWidgetGrants/${widget.digest}`));
          const revokedAt = now();
          tx.set(widget.ref, {counter: widget.counter, revokedAt, purgeAt: revokedAt + fenceRetention, purgeAfter:new Date(revokedAt + fenceRetention)});
        });
      })());
    }
    // A failing Apple transport does not suppress Android, and vice versa.
    const results = await Promise.allSettled(deliveries);
    if (results.some(result => result.status === 'rejected')) throw new Error('Glucose signal delivery failed');
  };
}
module.exports = {createGlucoseSignalDispatcher};
