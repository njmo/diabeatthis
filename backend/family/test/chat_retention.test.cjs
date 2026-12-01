'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {messageDeadline} = require('../common/chat_retention.cjs');
const {createChatNotificationContext, DAY} = require('../common/chat_notification_context.cjs');

const timestamp = millis => ({toMillis: () => millis});

test('FCM and cleanup agree on the lifetime of SDK chat messages', () => {
  const chat = createChatNotificationContext({});
  const policy = {retention: 'day', cycleStartedAt: timestamp(3 * DAY)};
  const cases = [
    [2 * DAY - 1, 0],
    [2 * DAY, 3 * DAY],
    [3 * DAY + 1, 4 * DAY],
  ];
  for (const [createdAt, deadline] of cases) {
    const message = {createdAt: timestamp(createdAt)};
    assert.equal(messageDeadline(message, policy), deadline);
    assert.equal(chat.expiresAt(message, policy), deadline);
  }
});

test('unlimited retention still respects the retired history boundary', () => {
  const policy = {retention: 'unlimited', retiredBefore: 3 * DAY};
  assert.equal(messageDeadline({createdAt: timestamp(3 * DAY - 1)}, policy), 0);
  assert.equal(messageDeadline({createdAt: timestamp(3 * DAY)}, policy), null);
});
