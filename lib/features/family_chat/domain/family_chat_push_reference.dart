bool isFamilyChatPushReference(
  Map<String, dynamic> data, {
  bool requireMessageId = false,
}) {
  if (data['type'] != 'familyChat') return false;
  final hasMessage = data.containsKey('messageId');
  if ((!hasMessage && requireMessageId) ||
      data.length != 5 + (hasMessage ? 1 : 0)) {
    return false;
  }
  final id = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  return [
    'uid',
    'familyId',
    'epoch',
    if (hasMessage) 'messageId',
    'conversationId',
  ].every((key) => data[key] is String && id.hasMatch(data[key] as String));
}
