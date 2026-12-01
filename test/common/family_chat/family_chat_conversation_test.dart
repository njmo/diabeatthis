import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/features/family_chat/application/controllers/family_chat_session.dart';
import 'package:diabeatthis/features/family_chat/application/family_chat_settings_runtime.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/data/firestore_family_chat_reads.dart';
import 'package:diabeatthis/features/family_chat/presentation/family_chat_conversation.dart';
import 'package:diabeatthis/features/family_request/data/family_request_database_provider.dart';
import 'package:diabeatthis/features/family_request/data/firestore_family_request_database.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/localized_material_app.dart';
import 'support/family_chat_test_api.dart';

void main() {
  for (final caregiver in [true, false]) {
    testWidgets(
      'empty chat shows initial history loading (caregiver=$caregiver)',
      (tester) async {
        late Completer<void> release;
        late _ConversationFixture fixture;
        late Future<void> started;
        try {
          await tester.runAsync(() async {
            final entered = Completer<void>();
            release = Completer<void>();
            fixture = await _ConversationFixture.create(
              caregiver: caregiver,
              start: false,
            );
            fixture.reads!.pageEntered = entered;
            fixture.reads!.pageRelease = release;
            started = fixture.session.start();
            await entered.future.timeout(const Duration(seconds: 5));
          });
          await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
          expect(find.text('Ładowanie wiadomości…'), findsOneWidget);
        } finally {
          release.complete();
          await tester.runAsync(() => started);
        }
        await tester.pumpAndSettle();
        expect(find.text('Ładowanie wiadomości…'), findsNothing);
      },
    );
  }

  testWidgets('question replies quote the exact request they answer', (
    tester,
  ) async {
    final now = DateTime.now();
    final sent = now.subtract(const Duration(minutes: 10));
    String time(DateTime value) =>
        '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
    final fixture = await _ConversationFixture.create(
      caregiver: true,
      seed: (api) {
        for (var i = 0; i < 2; i++) {
          api.messages.add({
            'id': 'request-$i',
            'kind': 'question',
            'senderUid': 'parent',
            'conversationId': 'direct',
            'sequence': i + 1,
            'text': 'Masz jogurt?',
            'answers': [i == 0 ? 'Nie mam' : 'Czuję się dobrze'],
            'sentAt': sent.add(Duration(minutes: i)).millisecondsSinceEpoch,
            'expiresAt': now
                .add(const Duration(days: 1))
                .millisecondsSinceEpoch,
            'receipts': {'mom': <String, dynamic>{}},
          });
        }
        for (var i = 0; i < 2; i++) {
          api.messages.add({
            'id': 'answer-$i',
            'kind': 'answer',
            'senderUid': 'mom',
            'conversationId': 'direct',
            'sequence': i + 3,
            'text': i == 0 ? 'Nie mam' : 'Czuję się dobrze',
            'replyTo': 'request-$i',
            'answerIndex': 0,
            'sentAt': sent.add(Duration(minutes: i + 2)).millisecondsSinceEpoch,
            'expiresAt': now
                .add(const Duration(days: 1))
                .millisecondsSinceEpoch,
            'receipts': {'parent': <String, dynamic>{}},
          });
        }
      },
    );
    await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
    await fixture.session.synchronize();
    await fixture.session.loadHistory('mom', latest: true);
    await tester.pumpAndSettle();
    for (final (answer, replyAt) in [
      ('Nie mam', sent),
      ('Czuję się dobrze', sent.add(const Duration(minutes: 1))),
    ]) {
      expect(find.text(answer), findsOneWidget);
      expect(
        find.textContaining('${time(replyAt)} · Masz jogurt?'),
        findsOneWidget,
      );
    }
  });

  testWidgets('family and direct circles use their independent server badges', (
    tester,
  ) async {
    final fixture = await _ConversationFixture.create(
      caregiver: false,
      seed: (api) {
        api.unreadByTarget = {'family': true, 'mom': true, 'dad': null};
        api.additionalMembers.add({
          'uid': 'dad',
          'role': 'managingCaregiver',
          'displayName': 'Tata',
        });
      },
    );
    Badge badge(String uid) => tester.widget<Badge>(
      find.descendant(
        of: find.byKey(ValueKey('chat-target-$uid')),
        matching: find.byType(Badge),
      ),
    );
    await tester.pumpWidget(
      localizedMaterialApp(home: fixture.view(initialTarget: 'mom')),
    );
    await tester.pumpAndSettle();
    expect(fixture.session.messages('family'), isEmpty);
    expect(badge('family').isLabelVisible, isTrue);
    expect(badge('mom').isLabelVisible, isTrue);
    expect(badge('dad').isLabelVisible, isFalse);
    expect(fixture.session.hasUnreadIn('dad'), isNull);

    // Another device reads only the direct conversation.
    fixture.api.unreadByTarget!['mom'] = false;
    await fixture.session.synchronize();
    await tester.pumpAndSettle();
    expect(badge('family').isLabelVisible, isTrue);
    expect(badge('mom').isLabelVisible, isFalse);

    await tester.tap(find.byKey(const ValueKey('chat-target-family')));
    await tester.pumpAndSettle();
    fixture.api.unreadByTarget!['mom'] = true;
    await fixture.session.synchronize();
    await tester.pumpAndSettle();
    expect(badge('mom').isLabelVisible, isTrue);
    expect(fixture.api.readIds, isEmpty);
  });

  testWidgets('history clear explains what happens to treatment requests', (
    tester,
  ) async {
    final fixture = await _ConversationFixture.create(caregiver: false);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          familyChatSettingsRuntimeProvider.overrideWith((_) => null),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: fixture.view(),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Conversation options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear my history'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Outstanding low-treatment requests'),
      findsOneWidget,
    );
    expect(
      find.textContaining('A confirmation already in progress'),
      findsOneWidget,
    );
    expect(find.textContaining('Recorded treatments remain'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(fixture.session.historyClearPending, isFalse);
  });

  testWidgets('group read counts are sourced from recipient receipts', (
    tester,
  ) async {
    final fixture = await _ConversationFixture.create(
      caregiver: true,
      seed: (api) {
        final now = DateTime.now().millisecondsSinceEpoch;
        api.messages.add({
          'id': 'group-message',
          'senderUid': 'parent',
          'conversationId': 'family',
          'text': 'Wiadomość do wszystkich',
          'kind': 'text',
          'sequence': 1,
          'sentAt': now,
          'expiresAt': now + 86400000,
          'names': {'parent': 'Nadawca', 'mom': 'Dziecko', 'dad': 'Tata'},
          'roles': {'mom': 'child', 'dad': 'managingCaregiver'},
          'receipts': {
            'mom': {'deliveredAt': now, 'readAt': now},
            'dad': {'deliveredAt': now, 'readAt': null},
          },
        });
      },
    );
    await tester.pumpWidget(
      localizedMaterialApp(home: fixture.view(initialTarget: 'family')),
    );
    await tester.pumpAndSettle();
    final count = find.byKey(const ValueKey('group-read-count'));
    expect(tester.widget<Text>(count).data, '1/2');
    expect(
      tester.widget<Text>(count).style!.color,
      isNot(const Color(0xFF0EA5E9)),
    );
    await tester.tap(find.byTooltip('Odczyty grupy'));
    await tester.pumpAndSettle();
    expect(find.text('Nadawca'), findsNothing);
    expect(find.text('dziecko'), findsOneWidget);
    expect(find.text('Dostarczona'), findsOneWidget);
    expect(find.textContaining('Przeczytana · '), findsOneWidget);

    await tester.tap(find.byTooltip('Zamknij formularz'));
    await tester.pumpAndSettle();
    final message = fixture.api.messages.single;
    final receipts = message['receipts'] as Map;
    (receipts['dad'] as Map)['readAt'] = message['sentAt'];
    await fixture.session.synchronize();
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(count).data, '2/2');
    expect(tester.widget<Text>(count).style!.color, const Color(0xFF0EA5E9));

    await tester.tap(find.text('Dziecko'));
    await tester.pumpAndSettle();
    expect(count, findsNothing);
  });

  testWidgets('canceling a parent question preserves its composer draft', (
    tester,
  ) async {
    final fixture = await _ConversationFixture.create(caregiver: true);
    await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
    await tester.enterText(find.byType(TextField), 'Kiedy masz przerwę?');
    await tester.pump();
    await tester.tap(find.byTooltip('Wyślij pytanie'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Zamknij formularz'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Kiedy masz przerwę?',
    );
    expect(find.byTooltip('Wyślij wiadomość'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'closing the parent screen while a question is open does not use a disposed controller',
    (tester) async {
      final fixture = await _ConversationFixture.create(caregiver: true);
      final chat = MaterialPageRoute<void>(builder: (_) => fixture.view());
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(chat),
                child: const Text('Otwórz'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Otwórz'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Pytanie');
      await tester.pump();
      await tester.tap(find.byTooltip('Wyślij pytanie'));
      await tester.pumpAndSettle();
      tester.state<NavigatorState>(find.byType(Navigator)).removeRoute(chat);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Zamknij formularz'));
      await tester.pumpAndSettle();
      expect(find.text('Otwórz'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  for (final caregiver in [true, false]) {
    testWidgets(
      'composer switches between acknowledgement and sending: $caregiver',
      (tester) async {
        final fixture = await _ConversationFixture.create(caregiver: caregiver);
        await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
        await tester.tap(find.byTooltip('Wyślij OK'));
        await tester.pumpAndSettle();
        expect(find.text('OK'), findsOneWidget);
        expect(find.byType(TextField), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'Test');
        await tester.pumpAndSettle();
        expect(find.byTooltip('Wyślij OK'), findsNothing);
        expect(find.byTooltip('Wyślij wiadomość'), findsOneWidget);
        await tester.enterText(find.byType(TextField), '');
        await tester.pumpAndSettle();
        expect(find.byTooltip('Wyślij OK'), findsOneWidget);
      },
    );
  }
  for (final caregiver in [true, false]) {
    testWidgets('shortcut keeps its selected emoji after editing: $caregiver', (
      tester,
    ) async {
      final fixture = await _ConversationFixture.create(
        caregiver: caregiver,
        sdk: true,
      );
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('pl'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: fixture.view(),
          ),
        ),
      );
      await tester.tap(
        find.byTooltip(caregiver ? 'Szybkie pytanie' : 'Szybka odpowiedź'),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.text(caregiver ? 'Dodaj pytanie' : 'Dodaj odpowiedź'),
      );
      await tester.pumpAndSettle();
      if (caregiver) {
        await tester.enterText(
          find.byWidgetPredicate(
            (w) =>
                w is TextField &&
                w.decoration?.labelText == 'Krótka nazwa na kole',
          ),
          'Mój skrót',
        );
      }
      await tester.enterText(
        find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              w.decoration?.labelText ==
                  (caregiver ? 'Treść pytania' : 'Treść odpowiedzi'),
        ),
        caregiver ? 'Masz wszystko?' : 'Mój skrót',
      );
      await tester.tap(find.text('Wybierz emoji'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('emoji-🎒')));
      await tester.pumpAndSettle();
      final save = find.widgetWithText(
        FilledButton,
        caregiver ? 'Zapisz pytanie' : 'Zapisz odpowiedź',
      );
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('🎒'), findsOneWidget);
      expect(
        (fixture.reads!.shortcutState['items'] as List).singleWhere(
          (item) => item['emoji'] == '🎒',
        )['emoji'],
        '🎒',
      );
      await tester.longPress(find.text('Mój skrót'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edytuj skrót'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('🎒'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
  for (final example in [
    (perUnit: 3.25, mass: 5.0, quantity: 2.0, displayed: '6,50', valid: true),
    (perUnit: .005, mass: 1.0, quantity: 1.0, displayed: '0,005', valid: false),
    (perUnit: 6.49, mass: 10.0, quantity: 1.0, displayed: '6,49', valid: true),
  ]) {
    testWidgets(
      'FamilyRequest freezes nutrition and validates recorded grams: perUnit=${example.perUnit}',
      (tester) async {
        final fixture = await _ConversationFixture.create(caregiver: true);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              familyRequestDatabaseProvider.overrideWithValue(
                FirestoreFamilyRequestDatabase(fixture.reads!.store),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('pl'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: fixture.view(
                loadFoods: () async => [
                  FamilyChatFoodChoice(
                    name: 'Produkt testowy',
                    unit: 'szt.',
                    carbsPerUnit: example.perUnit,
                    initialAmount: 1,
                    gramsPerUnit: example.mass,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.tap(find.byTooltip('Wyślij dosłodzenie'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Produkt testowy'));
        await tester.pumpAndSettle();
        if (example.quantity != 1) {
          await tester.enterText(
            find.byWidgetPredicate(
              (w) =>
                  w is TextField && w.decoration?.labelText == 'Ilość (szt.)',
            ),
            '${example.quantity.toInt()}',
          );
          await tester.pumpAndSettle();
        }
        final carbs = tester.widget<TextField>(
          find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.labelText == 'Węglowodany',
          ),
        );
        expect(carbs.controller!.text, example.displayed);
        expect(carbs.readOnly, isTrue);
        final send = find.widgetWithText(FilledButton, 'Wyślij prośbę');
        await tester.ensureVisible(send);
        await tester.tap(send);
        await tester.pumpAndSettle();
        if (!example.valid) {
          expect(
            find.text('Zapis wymaga co najmniej 0,5 g WW'),
            findsOneWidget,
          );
          expect(
            fixture.reads!.store.documents.values.where(
              (value) => value['type'] == 'treatment',
            ),
            isEmpty,
          );
        } else {
          final request = fixture.reads!.store.documents.values.singleWhere(
            (value) => value['type'] == 'treatment',
          );
          final details = request['details'] as Map;
          expect(details, containsPair('foodName', 'Produkt testowy'));
          expect(details, containsPair('quantity', example.quantity));
          expect(
            details,
            containsPair(
              'carbohydrates',
              closeTo(example.quantity * example.perUnit, .000001),
            ),
          );
          expect(details, containsPair('gramsPerUnit', example.mass));
          expect(details, containsPair('carbsPerUnit', example.perUnit));
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final caregiver in [true, false]) {
    testWidgets(
      'shared wheel swaps shortcuts after holding and dragging: $caregiver',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final fixture = await _ConversationFixture.create(caregiver: caregiver);
        await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
        await tester.tap(
          find.byTooltip(caregiver ? 'Szybkie pytanie' : 'Szybka odpowiedź'),
        );
        await tester.pumpAndSettle();
        final first = find.text(caregiver ? 'Śniadanie' : 'Już patrzę');
        final second = find.text(caregiver ? 'Woda' : 'Odpiszę na przerwie');
        final firstPosition = tester.getCenter(first);
        final secondPosition = tester.getCenter(second);
        final gesture = await tester.startGesture(firstPosition);
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.text('Edytuj skrót'), findsOneWidget);
        await gesture.moveTo(secondPosition);
        await tester.pump(const Duration(milliseconds: 100));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(tester.getCenter(first).dx, closeTo(secondPosition.dx, 1));
        expect(tester.getCenter(second).dx, closeTo(firstPosition.dx, 1));
        expect(find.text('Edytuj skrót'), findsNothing);
        expect(
          find.byType(Dialog),
          findsOneWidget,
          reason: 'Dragging must not send a message',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets('wheel has one central plus, a close icon and shortcut actions', (
    tester,
  ) async {
    final fixture = await _ConversationFixture.create(caregiver: true);
    await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
    await tester.tap(find.byTooltip('Szybkie pytanie'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.add), findsOneWidget);
    expect(find.text('Dodaj pytanie'), findsOneWidget);
    expect(find.text('Moje pytania'), findsNothing);
    expect(find.text('Zamknij'), findsNothing);
    expect(find.byTooltip('Zamknij koło'), findsOneWidget);
    await tester.longPress(find.text('Woda'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Usuń skrót'));
    await tester.pumpAndSettle();
    expect(find.text('Woda'), findsNothing);
    expect(find.byIcon(Icons.add), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'child edits quick replies without sending and then selects one',
    (tester) async {
      final fixture = await _ConversationFixture.create(
        caregiver: false,
        sdk: true,
      );
      await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
      await tester.tap(find.byTooltip('Szybka odpowiedź'));
      await tester.pumpAndSettle();
      expect(find.text('Dodaj odpowiedź'), findsOneWidget);
      await tester.longPress(find.text('Już patrzę'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edytuj skrót'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate(
          (w) =>
              w is TextField && w.decoration?.labelText == 'Treść odpowiedzi',
        ),
        'Sprawdzę za chwilę',
      );
      await tester.tap(find.text('Zapisz odpowiedź'));
      await tester.pumpAndSettle();
      expect(find.text('Sprawdzę za chwilę'), findsOneWidget);
      await tester.tap(find.text('Sprawdzę za chwilę'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Sprawdzę za chwilę'), findsOneWidget);
      // With no unanswered question in this conversation, a saved quick reply
      // is sent as ordinary chat text under the current contract.
      expect(fixture.reads!.store.messages.single['kind'], 'text');
      expect(
        fixture.reads!.store.messages.single['text'],
        'Sprawdzę za chwilę',
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'one-off parent question has no wheel label and creates no template',
    (tester) async {
      final fixture = await _ConversationFixture.create(
        caregiver: true,
        sdk: true,
      );
      await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
      await tester.enterText(find.byType(TextField), 'Masz dziś WF?');
      await tester.pump();
      await tester.tap(find.byTooltip('Wyślij pytanie'));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              w.decoration?.labelText == 'Krótka nazwa na kole',
        ),
        findsNothing,
      );
      await tester.tap(find.text('Wyślij pytanie'));
      await tester.pumpAndSettle();
      expect(fixture.reads!.store.messages.single['kind'], 'question');
      expect(fixture.reads!.store.messages.single['text'], 'Masz dziś WF?');
      expect(fixture.reads!.store.messages.single['answers'], isEmpty);
      await tester.tap(find.byTooltip('Szybkie pytanie'));
      await tester.pumpAndSettle();
      expect(find.text('Moje pytanie'), findsNothing);
      expect(find.text('Śniadanie'), findsOneWidget);
    },
  );
  testWidgets(
    'templates can be renamed, edited and deleted without sending a message',
    (tester) async {
      final fixture = await _ConversationFixture.create(caregiver: true);
      await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
      await tester.tap(find.byTooltip('Szybkie pytanie'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('Śniadanie'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edytuj skrót'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              w.decoration?.labelText == 'Krótka nazwa na kole',
        ),
        'Drugie śniadanie',
      );
      await tester.enterText(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == 'Treść pytania',
        ),
        'Czy masz dziś kanapkę?',
      );
      await tester.ensureVisible(find.byTooltip('Usuń odpowiedź 3'));
      await tester.tap(find.byTooltip('Usuń odpowiedź 3'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Usuń odpowiedź 2'));
      await tester.pumpAndSettle();
      final save = find.widgetWithText(FilledButton, 'Zapisz pytanie');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Drugie śniadanie'), findsOneWidget);
      await tester.tap(find.byTooltip('Zamknij koło'));
      await tester.pumpAndSettle();
      expect(find.text('Czy masz dziś kanapkę?'), findsNothing);
      await tester.tap(find.byTooltip('Szybkie pytanie'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('Drugie śniadanie'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Usuń skrót'));
      await tester.pumpAndSettle();
      expect(find.text('Drugie śniadanie'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  for (final count in [0, 1, 2, 3]) {
    testWidgets('question sends exactly $count nonempty proposed replies', (
      tester,
    ) async {
      final fixture = await _ConversationFixture.create(
        caregiver: true,
        sdk: true,
      );
      await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
      await tester.enterText(
        find.byType(TextField),
        'Pytanie z $count odpowiedziami',
      );
      await tester.pump();
      await tester.tap(find.byTooltip('Wyślij pytanie'));
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              (w.decoration?.labelText?.startsWith('Odpowiedź') ?? false),
        ),
        findsNothing,
      );
      for (var i = 0; i <= count; i++) {
        final add = find.byWidgetPredicate(
          (widget) =>
              widget is IconButton && widget.tooltip == 'Dodaj odpowiedź',
        );
        if (i == 3) {
          expect(tester.widget<IconButton>(add).onPressed, isNull);
          break;
        }
        await tester.tap(add);
        await tester.pumpAndSettle();
        if (i < count) {
          await tester.enterText(
            find.byWidgetPredicate(
              (w) =>
                  w is TextField &&
                  w.decoration?.labelText == 'Odpowiedź ${i + 1}',
            ),
            'Opcja ${i + 1}',
          );
        }
      }
      final send = find.widgetWithText(FilledButton, 'Wyślij pytanie');
      await tester.ensureVisible(send);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(fixture.reads!.store.messages.single['kind'], 'question');
      expect(
        fixture.reads!.store.messages.single['text'],
        'Pytanie z $count odpowiedziami',
      );
      expect(fixture.reads!.store.messages.single['answers'], [
        for (var index = 0; index < count; index++) 'Opcja ${index + 1}',
      ]);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'child can type in one conversation and see it only for that recipient',
    (tester) async {
      final fixture = await _ConversationFixture.create(
        caregiver: false,
        seed: (api) => api.additionalMembers.add({
          'uid': 'dad',
          'role': 'managingCaregiver',
          'displayName': 'Tata',
        }),
      );
      await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
      await tester.enterText(find.byType(TextField), 'Mam kanapkę i jabłko');
      await tester.pump();
      await tester.tap(find.byTooltip('Wyślij wiadomość'));
      await tester.pumpAndSettle();
      expect(find.text('Mam kanapkę i jabłko'), findsOneWidget);
      await tester.tap(find.text('Tata').first);
      await tester.pumpAndSettle();
      await fixture.session.synchronize();
      await tester.pumpAndSettle();
      expect(find.text('Mam kanapkę i jabłko'), findsNothing);
      await tester.tap(find.text('Ola').first);
      await tester.pumpAndSettle();
      await fixture.session.synchronize();
      await tester.pumpAndSettle();
      expect(find.text('Mam kanapkę i jabłko'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('parent picks a wheel question and defines custom replies', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = await _ConversationFixture.create(
      caregiver: true,
      sdk: true,
    );
    await tester.pumpWidget(localizedMaterialApp(home: fixture.view()));
    await tester.tap(find.byTooltip('Szybkie pytanie'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'question wheel');
    await tester.tap(find.text('Woda'));
    await tester.pumpAndSettle();
    expect(find.text('Masz wodę do picia?'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Kiedy masz przerwę?');
    await tester.pump();
    await tester.tap(find.byTooltip('Wyślij pytanie'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'question editor');
    await tester.tap(find.byTooltip('Dodaj odpowiedź'));
    await tester.pumpAndSettle();
    final answer = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.labelText == 'Odpowiedź 1',
    );
    await tester.enterText(answer, 'Za 10 minut');
    await tester.tap(find.widgetWithText(FilledButton, 'Wyślij pytanie'));
    await tester.pumpAndSettle();
    expect(find.text('Kiedy masz przerwę?'), findsOneWidget);
    expect(find.text('Za 10 minut'), findsOneWidget);
    final messages = fixture.reads!.store.messages;
    expect(messages, hasLength(2));
    final selected = messages.singleWhere(
      (message) => message['text'] == 'Masz wodę do picia?',
    );
    expect(selected['kind'], 'question');
    expect(selected['answers'], ['Mam', 'Skończyła się', 'Kupię']);
    final custom = messages.singleWhere(
      (message) => message['text'] == 'Kiedy masz przerwę?',
    );
    expect(custom['kind'], 'question');
    expect(custom['answers'], ['Za 10 minut']);
    expect(tester.takeException(), isNull);
  });
}

class _ConversationFirestore extends Fake implements FirebaseFirestore {
  final documents = <String, Map<String, dynamic>>{};
  final changes = StreamController<void>.broadcast();
  int _autoId = 0;
  int _sequence = 0;
  int batchCount = 0;

  List<Map<String, dynamic>> get messages => [
    for (final entry in documents.entries)
      if (entry.key.contains('/messages/'))
        {...entry.value, 'id': entry.key.split('/').last},
  ];

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _ConversationCollection(this, path);

  @override
  DocumentReference<Map<String, dynamic>> doc(String path) =>
      _ConversationDocument(this, path);

  @override
  WriteBatch batch() {
    batchCount++;
    return _ConversationBatch(this);
  }

  @override
  Future<T> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    final transaction = _ConversationTransaction(this);
    final result = await transactionHandler(transaction);
    transaction.commit();
    return result;
  }

  void commitWrites(
    List<({String path, Map<String, dynamic> data, bool merge})> writes,
  ) {
    final now = DateTime.now();
    for (final write in writes) {
      final values = <String, dynamic>{
        for (final entry in write.data.entries)
          entry.key: entry.value is FieldValue
              ? Timestamp.fromDate(now)
              : entry.value,
      };
      if (write.path.contains('/chat/') && write.path.contains('/messages/')) {
        values['createdAt'] = now.millisecondsSinceEpoch;
        values['sentAt'] = now.millisecondsSinceEpoch;
        values['sequence'] = ++_sequence;
        values['historyGeneration'] = 0;
        values['policyRevision'] = 0;
        values['expiresAt'] = now.millisecondsSinceEpoch + 86400000;
      }
      documents[write.path] = {
        if (write.merge) ...?documents[write.path],
        ...values,
      };
    }
    changes.add(null);
  }
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _ConversationDocument extends Fake
    implements DocumentReference<Map<String, dynamic>> {
  _ConversationDocument(this.store, this.path);
  final _ConversationFirestore store;
  @override
  final String path;
  @override
  String get id => path.split('/').last;
  @override
  FirebaseFirestore get firestore => store;
  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([
    GetOptions? options,
  ]) async => _ConversationSnapshot(store.documents[path]);
  @override
  Stream<DocumentSnapshot<Map<String, dynamic>>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) async* {
    _ConversationSnapshot<Map<String, dynamic>> snapshot() =>
        _ConversationSnapshot(store.documents[path]);
    yield snapshot();
    yield* store.changes.stream.map((_) => snapshot());
  }

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) =>
      _ConversationCollection(store, '${this.path}/$path');
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _ConversationCollection extends Fake
    implements CollectionReference<Map<String, dynamic>> {
  _ConversationCollection(this.store, this.path);
  final _ConversationFirestore store;
  @override
  final String path;
  @override
  String get id => path.split('/').last;
  @override
  DocumentReference<Map<String, dynamic>> doc([String? id]) =>
      _ConversationDocument(store, '$path/${id ?? 'auto${++store._autoId}'}');
}

class _ConversationBatch extends Fake implements WriteBatch {
  _ConversationBatch(this.store);
  final _ConversationFirestore store;
  final writes = <({String path, Map<String, dynamic> data})>[];

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) {
    writes.add((
      path: document.path,
      data: Map<String, dynamic>.from(data as Map),
    ));
  }

  @override
  Future<void> commit() async {
    store.commitWrites([
      for (final write in writes)
        (path: write.path, data: write.data, merge: false),
    ]);
  }
}

class _ConversationTransaction extends Fake implements Transaction {
  _ConversationTransaction(this.store);
  final _ConversationFirestore store;
  final writes = <({String path, Map<String, dynamic> data, bool merge})>[];

  @override
  Future<DocumentSnapshot<T>> get<T extends Object?>(
    DocumentReference<T> document,
  ) async => _ConversationSnapshot<T>(store.documents[document.path] as T?);

  @override
  Transaction set<T>(
    DocumentReference<T> document,
    T data, [
    SetOptions? options,
  ]) {
    writes.add((
      path: document.path,
      data: Map<String, dynamic>.from(data as Map),
      merge: options?.merge ?? false,
    ));
    return this;
  }

  @override
  Transaction update(DocumentReference document, Map<Object, Object?> data) {
    writes.add((
      path: document.path,
      data: data.map((key, value) => MapEntry(key.toString(), value)),
      merge: true,
    ));
    return this;
  }

  void commit() => store.commitWrites(writes);
}

// Test double for an SDK type with no public constructor.
// ignore: subtype_of_sealed_class
class _ConversationSnapshot<T extends Object?> extends Fake
    implements DocumentSnapshot<T> {
  _ConversationSnapshot(this.value);
  final T? value;
  @override
  bool get exists => value != null;
  @override
  SnapshotMetadata get metadata => _ConversationMetadata();
  @override
  T? data() => value;
}

class _ConversationMetadata extends Fake implements SnapshotMetadata {
  @override
  bool get isFromCache => false;
  @override
  bool get hasPendingWrites => false;
}

class _ConversationReads extends Fake implements FirestoreFamilyChatReads {
  _ConversationReads(this.api, this.store);
  final FamilyChatTestApi api;
  final _ConversationFirestore store;
  Map<String, dynamic> shortcutState = {
    'items': null,
    'revision': 0,
    'order': <String>[],
    'orderRevision': 0,
  };
  Completer<void>? pageEntered;
  Completer<void>? pageRelease;

  @override
  FirebaseFirestore get firestore => store;

  @override
  String? Function() get currentUid =>
      () => api.uid;

  @override
  Future<Map<String, dynamic>> fetchConfiguration(String uid) async {
    final childUid = api.caregiver ? 'mom' : uid;
    return {
      'uid': uid,
      'familyId': api.familyId,
      'epoch': api.epoch,
      'serverTime': DateTime.now().millisecondsSinceEpoch,
      'historyGeneration': 0,
      'account': {'enabled': true, 'revision': 0, 'offGeneration': 0},
      'policy': {
        'enabled': true,
        'revision': 0,
        'retention': 'week',
        'offGeneration': 0,
        'shortenings': <Object>[],
      },
      'members': [
        {
          'uid': childUid,
          'role': 'child',
          'displayName': api.caregiver ? 'Dziecko' : 'Dziecko',
          'epoch': api.caregiver ? 'p' : api.epoch,
        },
        {
          'uid': api.caregiver ? uid : 'mom',
          'role': 'managingCaregiver',
          'displayName': api.caregiver ? 'Rodzic' : 'Ola',
          'epoch': api.caregiver ? api.epoch : 'p',
        },
        ...api.additionalMembers.map(
          (member) => {...member, 'epoch': member['epoch'] ?? 'd'},
        ),
      ],
    };
  }

  @override
  Future<Map<String, dynamic>> fetchPage({
    required String uid,
    required Map<String, dynamic> config,
    required Map<String, Object?> request,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  }) async {
    final entered = pageEntered;
    final release = pageRelease;
    if (entered != null && !entered.isCompleted) entered.complete();
    if (release != null) await release.future;
    final target = request['targetUid'] as String;
    final after = request['after'] as int? ?? 0;
    final before = request['before'] as int?;
    final conversation = FirestoreFamilyChatReads.conversations(
      uid,
      config,
    )[target];
    final seeded = api.messages.where((row) {
      final sequence = row['sequence'] as int? ?? 0;
      final inTarget = target == 'family'
          ? row['conversationId'] == 'family'
          : row['conversationId'] != 'family';
      return inTarget &&
          (before == null ? sequence > after : sequence < before);
    });
    final stored = store.messages.where((row) {
      final path = store.documents.keys.firstWhere(
        (key) => key.endsWith('/messages/${row['id']}'),
        orElse: () => '',
      );
      return path.contains('/chat/$conversation/messages/');
    });
    final rows = [...seeded, ...stored].toList()
      ..sort(
        (a, b) =>
            (a['sequence'] as int? ?? 0).compareTo(b['sequence'] as int? ?? 0),
      );
    return {
      'messages': [
        for (final row in rows)
          target == 'family'
              ? row
              : {
                  ...row,
                  'targetUid': row['targetUid'] ?? target,
                  'participants': {
                    uid: config['epoch'],
                    target: (config['members'] as List).cast<Map>().firstWhere(
                      (member) => member['uid'] == target,
                    )['epoch'],
                  },
                },
      ],
      'cursor': request['after'] ?? 0,
      'cursorId': request['afterId'],
      'oldestCursor': 9007199254740991,
      'hasMore': false,
      'serverTime': serverNow,
      'familyId': config['familyId'],
      'epoch': config['epoch'],
      'historyGeneration': config['historyGeneration'],
      'policy': config['policy'],
    };
  }

  @override
  Future<Map<String, dynamic>> fetchConversations({
    required String uid,
    required Map<String, dynamic> config,
    required String after,
    required int serverNow,
    required Future<bool> Function() allowRequest,
  }) async => {
    'conversations': [
      for (final entry in (api.unreadByTarget ?? {}).entries)
        {'targetUid': entry.key, 'hasUnread': entry.value},
    ],
    'cursor': after,
    'hasMore': false,
    'serverTime': serverNow,
    'familyId': config['familyId'],
    'epoch': config['epoch'],
    'historyGeneration': config['historyGeneration'],
  };

  @override
  Future<Map<String, dynamic>> fetchMessageStates({
    required String uid,
    required String familyId,
    required List<String> ids,
    required Map policy,
    required String conversationId,
    Map<String, dynamic>? config,
    required Future<bool> Function() allowRequest,
  }) async => {'messages': <Map<String, dynamic>>[]};

  @override
  Future<Map<String, dynamic>> fetchShortcuts({
    required String uid,
    required String familyId,
    required String epoch,
    required bool canShareQuestions,
    required Future<bool> Function() allowRequest,
  }) async => Map<String, dynamic>.of(shortcutState);

  @override
  Future<Map<String, dynamic>> writeShortcuts({
    required String uid,
    required String familyId,
    required String epoch,
    required bool canShareQuestions,
    required bool orderOnly,
    required int expectedRevision,
    required List values,
    required Future<bool> Function() allowRequest,
  }) async {
    final key = orderOnly ? 'order' : 'items';
    shortcutState = {
      ...shortcutState,
      key: values,
      if (orderOnly) 'orderRevision': expectedRevision + 1,
      if (!orderOnly) 'revision': expectedRevision + 1,
    };
    return {'ok': true};
  }

  @override
  Stream<List<Map<String, dynamic>>> watchDirectMessages({
    required String uid,
    required Map<String, dynamic> config,
    required int serverNow,
  }) => Stream.value([
    for (final row in api.messages)
      if (row['conversationId'] != 'family')
        {
          ...row,
          'targetUid': row['targetUid'] ?? 'mom',
          'participants': {uid: config['epoch'], 'mom': 'p'},
        },
  ]);

  @override
  Stream<String> watchRoster({required String uid, required String familyId}) =>
      Stream.empty();
}

class _ConversationFixture {
  _ConversationFixture(this.session, this.api, this.reads);

  final FamilyChatSession session;
  final FamilyChatTestApi api;
  final _ConversationReads? reads;

  static Future<_ConversationFixture> create({
    required bool caregiver,
    bool start = true,
    bool sdk = true,
    void Function(FamilyChatTestApi)? seed,
  }) async {
    final db = FamilyChatDatabase(NativeDatabase.memory());
    final api = FamilyChatTestApi(
      caregiver ? 'parent' : 'child',
      caregiver: caregiver,
    );
    seed?.call(api);
    final reads = sdk
        ? _ConversationReads(api, _ConversationFirestore())
        : null;
    reads?.store.documents.addAll({
      'families/${api.familyId}': {
        'memberUids': caregiver ? ['parent', 'mom'] : ['child', 'mom'],
      },
      'families/${api.familyId}/members/${caregiver ? 'parent' : 'child'}': {
        'displayName': caregiver ? 'Rodzic' : 'Dziecko',
      },
    });
    final session = FamilyChatSession(
      uid: api.uid,
      db: db,
      isCurrentAccount: () => true,
      chatReader: reads,
    );
    addTearDown(() async {
      session.dispose();
      await reads?.store.changes.close();
      await db.close();
    });
    if (start) await session.start();
    return _ConversationFixture(session, api, reads);
  }

  Widget view({
    String? initialTarget,
    Future<List<FamilyChatFoodChoice>> Function()? loadFoods,
  }) => ListenableBuilder(
    listenable: session,
    builder: (_, _) => FamilyChatConversation(
      isCaregiver: api.caregiver,
      session: session,
      initialTarget: initialTarget,
      loadFoods: loadFoods,
    ),
  );
}
