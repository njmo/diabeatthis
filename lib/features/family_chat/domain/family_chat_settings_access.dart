abstract interface class FamilyChatSettingsAccess {
  Future<Map<String, dynamic>> fetchSettings(String uid);

  Future<void> setAccountEnabled({
    required String uid,
    required bool enabled,
    required int expectedRevision,
    required Future<bool> Function() allowRequest,
  });

  Future<void> setFamilyRetention({
    required String uid,
    required String familyId,
    required String retention,
    required int expectedRevision,
    required bool initializeOnly,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  });
}
