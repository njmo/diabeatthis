import 'package:shared_preferences/shared_preferences.dart';

class FamilyPushTokenRetirement {
  static const _key = 'family_push_token_retirement_pending';
  static Future<void> _tail = Future.value();

  static Future<void> request(Future<void> Function() deleteToken) =>
      _enqueue(() async {
        await SharedPreferencesAsync().setBool(_key, true);
        await _retire(deleteToken);
      });

  static Future<void> retry(Future<void> Function() deleteToken) =>
      _enqueue(() => _retire(deleteToken));

  static Future<void> _enqueue(Future<void> Function() action) {
    final attempt = _tail.then((_) => action());
    _tail = attempt.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return attempt;
  }

  static Future<void> _retire(Future<void> Function() deleteToken) async {
    final storage = SharedPreferencesAsync();
    if (await storage.getBool(_key) != true) return;
    await deleteToken();
    await storage.remove(_key);
  }
}
