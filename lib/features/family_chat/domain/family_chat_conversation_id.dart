String familyChatConversationId(String uid, String target, String childUid) =>
    target == 'family' || uid == childUid ? target : uid;
