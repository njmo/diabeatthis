// Separate local demonstration entrypoint. Builds with the isolated Firebase
// flavor and does not initialize an account, read health data or send messages.
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/core/notifications/domain/events/family_chat_notification.dart';
import 'package:diabeatthis/core/notifications/mappers/android_notification_details_mapper.dart';
import 'package:flutter/material.dart';
import 'package:diabeatthis/common/handoff/handoff_instruction.dart';
import 'package:diabeatthis/common/handoff/handoff_step.dart';
import 'package:diabeatthis/common/platform/external_app_instruction_pip.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final plugin = FlutterLocalNotificationsPlugin();
  await plugin.initialize(
    settings: const InitializationSettings(
      android: AndroidInitializationSettings('ic_diabeatthis_notification'),
    ),
  );
  Future<void> preview(String language) async {
    final pl = language == 'pl';
    LanguageStrings.setSelectedLocale(Locale(language));
    final android = plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    await android?.requestNotificationsPermission();
    await plugin.cancelAll();
    final event = FamilyChatNotificationEvent(
      id: 42,
      tag: 'landing-demo',
      title: pl ? 'Opiekun' : 'Caregiver',
      body: pl
          ? 'Masz przy sobie drugie śniadanie?'
          : 'Do you have your lunchbox?',
      payload: const <String, Object?>{},
      replyChoices: pl
          ? ['Mam', 'Nie mam', 'Sprawdzę']
          : ['Yes', 'No', 'I’ll check'],
      message: (
        recipientId: 'child',
        recipientName: pl ? 'Dziecko' : 'Child',
        senderId: 'parent',
        senderName: pl ? 'Opiekun' : 'Caregiver',
        conversationTitle: pl ? 'Opiekun' : 'Caregiver',
        groupConversation: false,
        sentAt: DateTime.now(),
      ),
    );
    await plugin.show(
      id: event.id,
      title: event.title,
      body: event.body,
      notificationDetails: NotificationDetails(
        android: event.toAndroidNotificationDetails(),
      ),
    );
  }

  // Exercise the actual native PiP renderer with a harmless settings screen
  // as the target. Never open AAPS or a real treatment screen.
  Future<void> previewPip(String language, {bool matched = false}) async {
    final pl = language == 'pl';
    const pip = ExternalAppInstructionPip();
    const sessionId = 'landing-preview-only';
    final opened = await pip.openInstruction(
      packageName: 'com.android.settings',
      instruction: HandoffInstruction(
        title: pl ? 'Obiad' : 'Lunch',
        closeLabel: pl ? 'Zamknij' : 'Close',
        steps: const [
          HandoffStep(label: 'Carbs', value: '36 g', actionId: 'preview-carbs'),
          HandoffStep(
            label: 'E-carbs',
            value: '18 g',
            actionId: 'preview-ecarbs',
          ),
        ],
      ),
      sessionId: sessionId,
    );
    if (opened && matched) {
      await pip.updateRows(sessionId, const [true, false]);
    }
  }

  runApp(
    MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('DiaBeatThis — local preview')),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FilledButton(
                onPressed: () => preview('pl'),
                child: const Text('Pokaż powiadomienie PL'),
              ),
              FilledButton(
                onPressed: () => preview('en'),
                child: const Text('Show notification EN'),
              ),
              ...[
                FilledButton(
                  onPressed: () => previewPip('pl'),
                  child: const Text('PiP PL'),
                ),
                FilledButton(
                  onPressed: () => previewPip('en'),
                  child: const Text('PiP EN'),
                ),
                FilledButton(
                  onPressed: () => previewPip('pl', matched: true),
                  child: const Text('PiP PL ✓'),
                ),
                FilledButton(
                  onPressed: () => previewPip('en', matched: true),
                  child: const Text('PiP EN ✓'),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
