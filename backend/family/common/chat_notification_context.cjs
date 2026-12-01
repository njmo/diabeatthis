'use strict';
const {familyMembershipPath} = require('./family_membership_path.cjs');
const {FamilyError, hash} = require('./security.cjs');
const {messageDeadline} = require('./chat_retention.cjs');
const DAY = 86400000;
const PERIODS = {day: 1, week: 7, month: 30, unlimited: null};
const fail = code => { throw new FamilyError(code); };
const identifier = value => {
  if (typeof value !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(value)) fail('invalid-argument');
  return value;
};
const epoch = member => hash(JSON.stringify([member.invitationId ?? '', member.joinedAt ?? 0]));
const defaultPolicy = () => ({enabled: true, retention: 'week', revision: 0, offGeneration: 0, shortenings: []});

function createChatNotificationContext({store, now = Date.now}) {
  const doc = path => store.doc(path);
  const root = fid => `families/${fid}`;
  const configRef = fid => doc(`${root(fid)}/chatConfig/current`);
  const preferenceRef = uid => doc(`familyChatAccounts/${uid}`);
  const read = async (tx, ref) => (await tx.get(ref)).data();
  async function scope(tx, uid, enabled = true) {
    const account = await read(tx, doc(familyMembershipPath(uid)));
    if (!account?.familyId) fail('permission-denied');
    const fid = identifier(account.familyId);
    const family = await read(tx, doc(root(fid)));
    if (!family || !Array.isArray(family.memberUids) || family.memberUids.length > 6 || !family.memberUids.includes(uid)) fail('permission-denied');
    const members = {}, preferences = {};
    const roster = await Promise.all(family.memberUids.map(async memberUid => {
      identifier(memberUid);
      const [member, binding, preference] = await Promise.all([
        read(tx, doc(`${root(fid)}/members/${memberUid}`)),
        memberUid === uid ? account : read(tx, doc(familyMembershipPath(memberUid))),
        read(tx, preferenceRef(memberUid)),
      ]);
      if (!member || binding?.familyId !== fid || binding.role !== member.role ||
        (member.role === 'child' ? family.childUid !== memberUid : member.role !== 'managingCaregiver' || !family.managerUids?.includes(memberUid))) fail('permission-denied');
      return {memberUid, member, preference};
    }));
    for (const {memberUid, member, preference} of roster) {
      members[memberUid] = {...member, epoch: epoch(member)};
      preferences[memberUid] = {enabled: true, revision: 0, offGeneration: 0, ...preference};
    }
    if (members[uid]?.role !== account.role) fail('permission-denied');
    const savedPolicy = await read(tx, configRef(fid));
    const policy = {...defaultPolicy(), ...savedPolicy};
    if (enabled && (!policy.enabled || !preferences[uid].enabled)) fail('failed-precondition');
    return {fid, family, members, preferences, policy, policyConfigured: savedPolicy != null};
  }
  function expiresAt(message, policy) {
    const directTime = message.createdAt?.toMillis?.();
    if (directTime != null) {
      return messageDeadline(message, policy);
    }
    if (message.sentAt < (policy.retiredBefore ?? 0)) return 0;
    let expires = message.expiresAt;
    const boundary = cycleDeadline(message.sentAt, policy);
    if (boundary != null) expires = expires == null ? boundary : Math.min(expires, boundary);
    for (const change of policy.shortenings ?? []) {
      if (message.policyRevision < change.revision) {
        const shortened = message.sentAt + change.days * DAY;
        expires = expires == null ? shortened : Math.min(expires, shortened);
      }
    }
    return expires;
  }
  function cycleDeadline(sentAt, policy) {
    const anchor = policy.cycleStartedAt?.toMillis?.() ?? policy.cycleStartedAt;
    const days = PERIODS[policy.retention];
    if (!Number.isSafeInteger(anchor) || days == null) return null;
    const width = days * DAY;
    return anchor + (Math.floor(Math.max(0, sentAt - anchor) / width) + 1) * width;
  }
  function newExpiry(time, policy) {
    const days = PERIODS[policy.retention];
    return cycleDeadline(time, policy) ?? (days == null ? null : time + days * DAY);
  }
  function historyGeneration(state, uid) {
    const preference = state.preferences[uid];
    return preference.historyFamilyId === state.fid && preference.historyEpoch === state.members[uid].epoch ? preference.historyGeneration ?? 0 : 0;
  }
  function visible(message, state, uid) {
    const expiry = expiresAt(message, state.policy);
    if (message.createdAt?.toMillis) {
      const preference = state.preferences[uid];
      const clear = preference.historyFamilyId === state.fid &&
        preference.historyEpoch === state.members[uid].epoch
        ? preference.historyClearedAt?.toMillis?.() ?? 0 : 0;
      return message.participants?.[uid] === state.members[uid].epoch &&
        message.createdAt.toMillis() >= clear && (expiry == null || expiry > now());
    }
    return message.participants?.[uid] === state.members[uid].epoch &&
      (message.historyGenerations?.[uid] ?? 0) === historyGeneration(state, uid) && (expiry == null || expiry > now());
  }
  return {scope, expiresAt, visible, historyGeneration, newExpiry};
}

module.exports = {createChatNotificationContext, DAY, PERIODS, identifier};
