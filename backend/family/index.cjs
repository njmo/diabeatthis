'use strict';
const {initializeApp} = require('firebase-admin/app');
const {getFirestore} = require('firebase-admin/firestore');
const {getAuth} = require('firebase-admin/auth');
const {getMessaging} = require('firebase-admin/messaging');
const {onDocumentCreated, onDocumentUpdated} = require('firebase-functions/v2/firestore');
const {cleanupRetiredMirror} = require('./common/retired_mirror_cleanup.cjs');
const {createFamilyNotificationDispatcher, notificationEventExpired, retainFailedNotificationEvent} = require('./common/family_notification_events.cjs');
const {createDecisionNotifications} = require('./common/decision_notifications.cjs');
const {defineSecret} = require('firebase-functions/params');
const pairingHmacKey = defineSecret('PAIRING_HMAC_KEY');
const {onCall, HttpsError} = require('firebase-functions/v2/https');
const {requireGoogle, profile, FamilyError} = require('./common/security.cjs');
const {createFamilyService} = require('./common/family_service.cjs');
const {createChatNotificationContext} = require('./common/chat_notification_context.cjs');
const {createChatNotifications} = require('./common/chat_notifications.cjs');
initializeApp();
const auth = getAuth();
const notifications = createDecisionNotifications({store: getFirestore(), messaging: getMessaging()});
const chat = createChatNotificationContext({store: getFirestore()});
const chatNotifications = createChatNotifications({store: getFirestore(), chat, messaging: getMessaging()});
const familyMembership = createFamilyService({store: getFirestore(), auth});
for (const [name, operation] of Object.entries({
  createFamilyInviteV2: 'createInvite', requestFamilyJoinV2: 'requestJoin', decideFamilyJoinV2: 'decide',
  disconnectFamilyMemberV2: 'disconnect',
})) {
  exports[name] = onCall({secrets: [pairingHmacKey], region: 'europe-west1', enforceAppCheck: true, maxInstances: 4, concurrency: 20, timeoutSeconds: 20,
  }, async request => {
    try {
      const uid = requireGoogle(request);
      // Check revocation and disabled accounts, not only the callable's cached token validation.
      const bearer = request.rawRequest.headers.authorization;
      if (typeof bearer !== 'string' || !bearer.startsWith('Bearer ')) throw new FamilyError('unauthenticated');
      const verified = await auth.verifyIdToken(bearer.slice(7), true);
      if (verified.uid !== uid) throw new FamilyError('unauthenticated');
      profile(await auth.getUser(uid));
      return await familyMembership[operation](uid, request.data);
    } catch (error) {
      if (error instanceof FamilyError) throw new HttpsError(error.code, error.message, error.details);
      // Never return tokens, profiles, credentials or backend exception details.
      throw new HttpsError('unavailable', 'Family service is temporarily unavailable');
    }
  });
}
const dispatchFamilyNotification = createFamilyNotificationDispatcher({
  store: getFirestore(), chatNotifications, decisionNotifications: notifications,
  messaging: getMessaging(),
});
exports.dispatchFamilyNotification = onDocumentCreated({
  document: 'familyNotificationEvents/{eventId}', region: 'europe-west1', retry: true,
}, async event => {
  if (notificationEventExpired(event.data)) {
    await retainFailedNotificationEvent(event.data);
    return;
  }
  try {
    await dispatchFamilyNotification(event.params.eventId, event.data?.data());
  } catch (error) {
    await retainFailedNotificationEvent(event.data);
    throw error;
  }
});

// Unlike active mirror operations, cleanup must enumerate retired payloads
// without granting that visibility to a phone. Retry safely after interruption.
exports.cleanupRetiredFamilyMirror = onDocumentUpdated({
  document: 'families/{familyId}/mirror/source', region: 'europe-west1',
  retry: true, maxInstances: 2, concurrency: 1, timeoutSeconds: 540,
}, async event => {
  await cleanupRetiredMirror({store: getFirestore(), familyId: event.params.familyId,
    before: event.data?.before.data(), after: event.data?.after.data()});
});
