import '../data/family_chat_database.dart';
import '../data/family_chat_notification_platform.dart';

Future<void> disableFamilyChatRollout(
  FamilyChatDatabase db, {
  bool Function()? keepTrying,
}) async {
  final notices = await db.deactivateChat();
  await FamilyChatNotificationPlatform.cancel(
    db,
    notices,
    keepTrying: keepTrying,
  );
}
