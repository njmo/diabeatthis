import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/features/family_chat/application/controllers/family_chat_session.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/presentation/family_chat_conversation.dart';
import 'package:diabeatthis/features/family_request/data/family_request_database_provider.dart';
import 'package:diabeatthis/features/family_request/domain/family_request.dart';
import 'package:diabeatthis/features/family_request/domain/family_request_database.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/firestore_family_chat_test_adapter.dart';
import 'support/family_chat_test_api.dart';

/// Expected on-screen text per locale. Values are written out literally so
/// the test fails when a widget falls back to hardcoded text or the wrong
/// locale, instead of mirroring translation getters.
class _Expect {
  const _Expect({
    required this.title,
    required this.familySubtitle,
    required this.options,
    required this.quickQuestion,
    required this.quickReply,
    required this.sendTreatment,
    required this.caregiverHint,
    required this.childHint,
    required this.sendOk,
    required this.sendMessage,
    required this.breakfastQuestion,
    required this.breakfastLabel,
    required this.breakfastAnswers,
    required this.treatmentTitle,
    required this.product,
    required this.carbs,
    required this.productRequired,
    required this.sendRequest,
    required this.quantityPieces,
    required this.openTreatmentRequest,
  });

  final String title;
  final String familySubtitle;
  final String options;
  final String quickQuestion;
  final String quickReply;
  final String sendTreatment;
  final String caregiverHint;
  final String childHint;
  final String sendOk;
  final String sendMessage;
  final String breakfastQuestion;
  final String breakfastLabel;
  final List<String> breakfastAnswers;
  final String treatmentTitle;
  final String product;
  final String carbs;
  final String productRequired;
  final String sendRequest;
  final String quantityPieces;
  final String openTreatmentRequest;
}

class _LocalizationRequests extends Fake implements FamilyRequestDatabase {
  _LocalizationRequests(this.requests);

  final Map<FamilyRequestAddress, FamilyRequest> requests;

  @override
  Stream<FamilyRequest?> watch(FamilyRequestAddress address) =>
      Stream.value(requests[address]);
}

final _stores = Expando<FamilyChatTestFirestoreStore>(
  'localization chat store',
);

Map _treatmentRequestDetails(FamilyChatTestApi api) {
  final documents = _stores[api]!.documents.entries.where(
    (entry) => entry.key.startsWith('families/${api.familyId}/requests/'),
  );
  return documents.single.value['details'] as Map;
}

const _expectations = {
  'en': _Expect(
    title: 'Chat',
    familySubtitle: 'Family',
    options: 'Conversation options',
    quickQuestion: 'Quick question',
    quickReply: 'Quick reply',
    sendTreatment: 'Send low treatment',
    caregiverHint: 'Message…',
    childHint: 'Type a message…',
    sendOk: 'Send OK',
    sendMessage: 'Send message',
    breakfastQuestion: 'Do you have your snack with you?',
    breakfastLabel: 'Breakfast',
    breakfastAnswers: ['I have it', "Don't have it", "I'll check"],
    treatmentTitle: 'Low treatment',
    product: 'Product',
    carbs: 'Carbohydrates',
    productRequired: 'Enter a product',
    sendRequest: 'Send request',
    quantityPieces: 'Quantity (pcs)',
    openTreatmentRequest: 'Open request',
  ),
  'pl': _Expect(
    title: 'Rozmowy',
    familySubtitle: 'Rodzina',
    options: 'Opcje rozmowy',
    quickQuestion: 'Szybkie pytanie',
    quickReply: 'Szybka odpowiedź',
    sendTreatment: 'Wyślij dosłodzenie',
    caregiverHint: 'Wiadomość…',
    childHint: 'Napisz wiadomość…',
    sendOk: 'Wyślij OK',
    sendMessage: 'Wyślij wiadomość',
    breakfastQuestion: 'Masz przy sobie drugie śniadanie?',
    breakfastLabel: 'Śniadanie',
    breakfastAnswers: ['Mam', 'Nie mam', 'Sprawdzę'],
    treatmentTitle: 'Dosłodzenie',
    product: 'Produkt',
    carbs: 'Węglowodany',
    productRequired: 'Podaj produkt',
    sendRequest: 'Wyślij prośbę',
    quantityPieces: 'Ilość (szt.)',
    openTreatmentRequest: 'Przejdź do prośby',
  ),
};

Future<FamilyChatSession> _session(
  FamilyChatTestApi api, {
  void Function(FamilyChatTestApi)? seed,
}) async {
  final db = FamilyChatDatabase(NativeDatabase.memory());
  seed?.call(api);
  final reads = FamilyChatTestFirestoreReads(
    api,
    FamilyChatTestFirestoreStore(),
  );
  _stores[api] = reads.store;
  reads.attach();
  final session = FamilyChatSession(
    uid: api.uid,
    db: db,
    isCurrentAccount: () => true,
    chatReader: reads,
  );
  addTearDown(() async {
    session.dispose();
    await db.close();
  });
  await session.start();
  expect(
    session.serverVerified,
    isTrue,
    reason: 'SDK chat reader did not verify',
  );
  return session;
}

Widget _app(
  String locale,
  FamilyChatSession session, {
  required bool caregiver,
  String? initialTarget,
  Future<List<FamilyChatFoodChoice>> Function()? loadFoods,
  FamilyRequestDatabase? requestDatabase,
}) => ProviderScope(
  overrides: [familyRequestDatabaseProvider.overrideWithValue(requestDatabase)],
  child: MaterialApp(
    locale: Locale(locale),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: ListenableBuilder(
      listenable: session,
      builder: (_, _) => FamilyChatConversation(
        isCaregiver: caregiver,
        session: session,
        initialTarget: initialTarget,
        loadFoods: loadFoods,
      ),
    ),
  ),
);

Finder _field(String label) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == label,
);

void main() {
  testWidgets('child shortcut uses the same half-portion stepper in chat', (
    tester,
  ) async {
    final api = FamilyChatTestApi('parent', caregiver: true);
    final session = await _session(api);
    final text = _expectations['pl']!;
    await tester.pumpWidget(
      _app(
        'pl',
        session,
        caregiver: true,
        loadFoods: () async => const [
          FamilyChatFoodChoice(
            name: 'Sok',
            unit: 'piece',
            gramsPerUnit: 100,
            carbsPerUnit: 10,
            initialAmount: 1,
            quickShortcut: true,
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(text.sendTreatment));
    await tester.pumpAndSettle();
    expect(find.text('Sok'), findsNWidgets(2));
    await tester.tap(find.byTooltip('Zmniejsz ilość'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, text.sendRequest));
    await tester.pumpAndSettle();
    final treatment = _treatmentRequestDetails(api);
    expect(treatment['quantity'], .5);
    expect(treatment['foodName'], 'Sok');
  });

  testWidgets(
    'the dashboard sends a weighed request without navigating to chat',
    (tester) async {
      final api = FamilyChatTestApi('parent', caregiver: true);
      final session = await _session(api);
      final text = _expectations['pl']!;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pl'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showFamilyLowTreatmentComposer(
                  context,
                  session: session,
                  target: session.targets.first,
                  foods: const [
                    FamilyChatFoodChoice(
                      name: 'Borówki',
                      unit: 'g',
                      carbsPerUnit: .15,
                    ),
                  ],
                ),
                child: const Text('Dashboard'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip(text.sendTreatment), findsNothing);
      await tester.tap(find.text('Dashboard'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Borówki'));
      await tester.pumpAndSettle();
      await tester.enterText(_field('Masa jednej sztuki (g)'), '2');
      await tester.enterText(_field(text.quantityPieces), '5');
      final send = find.widgetWithText(FilledButton, text.sendRequest);
      await tester.ensureVisible(send);
      await tester.tap(send);
      await tester.pumpAndSettle();
      final treatment = _treatmentRequestDetails(api);
      expect(treatment['unit'], 'piece');
      expect(treatment['quantity'], 5);
      expect(treatment['gramsPerUnit'], 2);
      expect(treatment['carbsPerUnit'], .3);
      expect(find.text('Dashboard'), findsOneWidget);
      expect(find.byType(FamilyChatConversation), findsNothing);
    },
  );

  for (final MapEntry(key: locale, value: text) in _expectations.entries) {
    final other = _expectations.entries
        .firstWhere((entry) => entry.key != locale)
        .value;

    testWidgets('$locale: caregiver heading, composer and actions', (
      tester,
    ) async {
      final session = await _session(
        FamilyChatTestApi('parent', caregiver: true),
      );
      await tester.pumpWidget(_app(locale, session, caregiver: true));
      await tester.pumpAndSettle();

      expect(find.text(text.title), findsWidgets);
      expect(find.text(text.familySubtitle), findsWidgets);
      expect(find.byTooltip(text.options), findsOneWidget);
      expect(find.byTooltip(other.options), findsNothing);
      expect(find.byTooltip(text.quickQuestion), findsOneWidget);
      expect(find.byTooltip(text.sendTreatment), findsOneWidget);
      final composer = tester.widget<TextField>(find.byType(TextField));
      expect(composer.decoration?.hintText, text.caregiverHint);

      expect(find.byTooltip(text.sendOk), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'abc');
      await tester.pump();
      expect(find.byTooltip(text.sendMessage), findsOneWidget);
      expect(find.byTooltip(text.sendOk), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$locale: default wheel shows short label and sends question', (
      tester,
    ) async {
      final api = FamilyChatTestApi('parent', caregiver: true);
      final session = await _session(api);
      await tester.pumpWidget(_app(locale, session, caregiver: true));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip(text.quickQuestion));
      await tester.pumpAndSettle();
      // The wheel shows short labels only; the full question is sent on tap.
      expect(find.text(text.breakfastLabel), findsOneWidget);
      expect(find.text(other.breakfastLabel), findsNothing);
      await tester.tap(find.text(text.breakfastLabel));
      await tester.pumpAndSettle();

      final sent = api.messages.last;
      expect(sent['kind'], 'question');
      expect(sent['text'], text.breakfastQuestion);
      expect(sent['answers'], text.breakfastAnswers);
      expect(find.text(text.breakfastQuestion), findsOneWidget);
      expect(find.text(other.breakfastQuestion), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$locale: child composer and quick reply action', (
      tester,
    ) async {
      final session = await _session(FamilyChatTestApi('child'));
      await tester.pumpWidget(_app(locale, session, caregiver: false));
      await tester.pumpAndSettle();

      expect(find.text(text.title), findsWidgets);
      expect(find.byTooltip(text.quickReply), findsOneWidget);
      expect(find.byTooltip(text.sendTreatment), findsNothing);
      final composer = tester.widget<TextField>(find.byType(TextField));
      expect(composer.decoration?.hintText, text.childHint);
    });

    testWidgets('$locale: low-treatment request form labels and validation', (
      tester,
    ) async {
      final api = FamilyChatTestApi('parent', caregiver: true);
      final session = await _session(api);
      await tester.pumpWidget(
        _app(
          locale,
          session,
          caregiver: true,
          loadFoods: () async => const [
            FamilyChatFoodChoice(
              name: 'Juice',
              unit: 'szt.',
              carbsPerUnit: 3,
              initialAmount: 1,
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip(text.sendTreatment));
      await tester.pumpAndSettle();
      expect(find.text(text.treatmentTitle), findsWidgets);
      expect(_field(text.product), findsOneWidget);
      expect(_field(text.carbs), findsOneWidget);
      expect(_field(other.product), findsNothing);

      // Empty product must be rejected with a localized message and nothing
      // may be sent.
      final send = find.widgetWithText(FilledButton, text.sendRequest);
      await tester.ensureVisible(send);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(find.text(text.productRequired), findsOneWidget);
      expect(find.text(other.productRequired), findsNothing);
      expect(api.messages, isEmpty);

      // A food choice that still carries a legacy Polish unit is shown in
      // the active locale.
      await tester.tap(find.text('Juice'));
      await tester.pumpAndSettle();
      expect(_field(text.quantityPieces), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$locale: family request card shows localized status', (
      tester,
    ) async {
      final time = DateTime.now().millisecondsSinceEpoch;
      final address = (familyId: 'f', requestId: 'request');
      final requestDatabase = _LocalizationRequests({
        address: FamilyRequest(
          address: address,
          sender: (uid: 'mom', epoch: 'p'),
          recipient: (uid: 'child', epoch: 'e'),
          createdAt: DateTime.fromMillisecondsSinceEpoch(time),
          expiresAt: DateTime.fromMillisecondsSinceEpoch(time + 1800000),
          status: FamilyRequestStatus.pending,
          details: const TreatmentRequestDetails(
            foodName: 'Candy',
            quantity: 2,
            unit: 'piece',
            carbohydrates: 6.5,
            gramsPerUnit: 5,
            carbsPerUnit: 3.25,
          ),
        ),
      });
      final session = await _session(
        FamilyChatTestApi('child'),
        seed: (api) => api.messages.add({
          'id': 'request',
          'senderUid': 'mom',
          'conversationId': 'direct',
          'text': '',
          'kind': 'familyRequest',
          'requestId': 'request',
          'answers': [],
          'sequence': 1,
          'sentAt': time,
          'expiresAt': time + 86400000,
          'receipts': {
            'child': {'deliveredAt': null, 'readAt': null},
          },
        }),
      );
      await tester.pumpWidget(
        _app(
          locale,
          session,
          caregiver: false,
          initialTarget: 'mom',
          requestDatabase: requestDatabase,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(text.treatmentTitle), findsOneWidget);
      expect(find.text('Candy'), findsOneWidget);
      expect(find.text(text.openTreatmentRequest), findsOneWidget);
      expect(find.text(other.openTreatmentRequest), findsNothing);
      expect(session.messages('mom').single['kind'], 'familyRequest');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('user-authored question answers are not translated', (
    tester,
  ) async {
    final time = DateTime.now().millisecondsSinceEpoch;
    final session = await _session(
      FamilyChatTestApi('child'),
      seed: (api) => api.messages.add({
        'id': 'question',
        'senderUid': 'mom',
        'conversationId': 'direct',
        'text': 'Zjadłeś obiad?',
        'kind': 'question',
        'answers': ['Zjadłem', 'Nie mam'],
        'sequence': 1,
        'sentAt': time,
        'expiresAt': time + 86400000,
        'receipts': {
          'child': {'deliveredAt': null, 'readAt': null},
        },
      }),
    );
    expect(session.messages('mom'), hasLength(1));
    await tester.pumpWidget(
      _app('en', session, caregiver: false, initialTarget: 'mom'),
    );
    await tester.pumpAndSettle();

    expect(find.text('Zjadłeś obiad?'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Zjadłem'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Nie mam'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'I ate it'), findsNothing);
  });
}
