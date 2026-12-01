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
module.exports = {chatMemberProfile};
