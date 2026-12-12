'use strict';
const {hash} = require('./security.cjs');

function chatMemberProfile(member, enabled = true) {
  return {
    displayName: member.displayName ?? '',
    photoUrl: member.photoUrl ?? null,
    role: member.role,
    epoch: hash(JSON.stringify([member.invitationId ?? '', member.joinedAt ?? 0])),
    enabled,
  };
}
function stageRetiredCaregiverChat(store, tx, familyId, uid, epoch) {
  const family = `families/${familyId}`;
  tx.delete(store.doc(`${family}/chatProfiles/${uid}`));
  if (!epoch) return;
  const owner = hash(`${uid}:${epoch}`);
  tx.set(store.doc(`${family}/privateChatCleanup/${owner}`), {
    caregiverUid: uid,
    epoch,
    conversationId: uid,
  });
  tx.delete(store.doc(`${family}/chatShortcutOrders/${owner}`));
  tx.delete(store.doc(`${family}/chatShortcuts/${owner}`));
  tx.delete(store.doc(`${family}/chatInboxes/${owner}`));
}

module.exports = {chatMemberProfile, stageRetiredCaregiverChat};
