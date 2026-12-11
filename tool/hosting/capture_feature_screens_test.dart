// Real presentation widgets with a read-only, completely synthetic fixture.
// No Firebase, Nightscout, camera, medical records or AI provider are contacted.
import 'dart:io';
import 'package:diabeatthis/core/domain/model/portion.dart';
import 'package:diabeatthis/features/ingredients/data/mappers/ingredient_draft_mapper.dart';
import 'package:diabeatthis/features/ingredients/data/providers/ingredient_provider.dart';
import 'package:diabeatthis/features/ingredients/presentation/controllers/ingredient_barcode_lookup_controller.dart';
import 'package:diabeatthis/features/ingredients/presentation/models/ingredient_barcode_scan_outcome.dart';
import 'package:diabeatthis/features/ingredients/presentation/services/ingredient_barcode_scanner.dart';
import 'package:diabeatthis/features/meals/data/providers/meal_draft_provider.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/add_meal_ingredient.dart';
import 'package:diabeatthis/features/portions/data/providers/portion_provider.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import '../../test/features/ingredients/presentation/widgets/ingredient_lookup_flow_test.dart'
    show LookupFlowBarcodeController, LookupFlowBarcodeScanner;
import '../../test/helpers/regression/catalog_interface_overrides.dart';

import 'package:diabeatthis/common/routing/form_bottom_sheet_route.dart';
import 'package:diabeatthis/features/family_request/presentation/treatment_request_form.dart';
import 'package:diabeatthis/features/ingredients/presentation/widgets/create_ingredient_sheet.dart';
import 'dart:ui' as ui;

import 'package:diabeatthis/common/auth/google_account.dart';
import 'package:diabeatthis/common/auth/google_authentication_providers.dart';
import 'package:diabeatthis/common/ingredient_catalog/ingredient_identity.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/nutrition/confidence_level.dart';
import 'package:diabeatthis/common/planning/meal_amount_bindings.dart';
import 'package:diabeatthis/common/theme/application_theme_data.dart';
import 'package:diabeatthis/common/widgets/application_backdrop.dart';
import 'package:diabeatthis/core/domain/model/carbs_label_mode.dart';
import 'package:diabeatthis/features/family_chat/application/controllers/family_chat_session.dart';
import 'package:diabeatthis/features/family_chat/data/family_chat_database.dart';
import 'package:diabeatthis/features/family_chat/presentation/family_chat_conversation.dart';
import 'package:diabeatthis/features/family_request/data/family_request_database_provider.dart';
import 'package:diabeatthis/features/family_request/domain/family_request.dart';
import 'package:diabeatthis/features/family_request/domain/family_request_database.dart';
import 'package:diabeatthis/features/ingredients/data/drafts/ingredient_draft.dart';
import 'package:diabeatthis/features/ingredients/data/drafts/ingredient_portion_draft.dart';
import 'package:diabeatthis/features/meal_photo/domain/models/meal_photo_candidate.dart';
import 'package:diabeatthis/features/meal_photo/domain/models/meal_photo_input.dart';
import 'package:diabeatthis/features/meal_photo/presentation/widgets/meal_photo_capture_step.dart';
import 'package:diabeatthis/features/meal_photo/domain/models/meal_photo_item.dart';
import 'package:diabeatthis/features/meal_photo/domain/models/meal_photo_nutrition.dart';
import 'package:diabeatthis/features/meal_photo/domain/models/meal_photo_proposal.dart';
import 'package:diabeatthis/features/meal_photo/presentation/controllers/meal_photo_controller.dart';
import 'package:diabeatthis/features/meal_photo/presentation/controllers/meal_photo_state.dart';
import 'package:diabeatthis/features/meal_photo/presentation/screens/meal_photo_review_screen.dart';
import 'package:diabeatthis/features/meal_photo/domain/use_cases/propose_meal_from_photo_use_case.dart';
import '../../test/features/meal_photo/meal_photo_controller_test.dart'
    show TestPhotoClient, TestPhotoCandidates, TestPhotoSaver;
import 'package:diabeatthis/features/meals/data/drafts/meal_draft.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/amount_form.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/ingredient_amount_portions.dart';
import 'package:diabeatthis/features/portions/data/drafts/portion_draft.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class PreviewChatSession extends FamilyChatSession {
  PreviewChatSession({
    required super.uid,
    required super.db,
    required bool pl,
    required this.rows,
  }) : super(isCurrentAccount: () => true) {
    scope = 'landing-demo';
    config = {
      'familyId': 'demo',
      'epoch': 'demo',
      'historyGeneration': 0,
      'account': {'enabled': true},
      'policy': {'enabled': true},
      'members': [
        {
          'uid': 'child',
          'role': 'child',
          'displayName': pl ? 'Dziecko' : 'Child',
          'epoch': 'demo',
        },
        {
          'uid': 'parent',
          'role': 'managingCaregiver',
          'displayName': pl ? 'Opiekun' : 'Caregiver',
          'epoch': 'demo',
        },
      ],
    };
  }
  final List<Map<String, dynamic>> rows;
  @override
  bool get serverVerified => true;
  @override
  List<Map<String, dynamic>> messages(String target) => rows;
  @override
  void focusConversation(String target) {}
  @override
  Future<bool> markRead(String target, {Set<String>? ids}) async => true;
  @override
  void stageDraft(String target, String text) {}
  @override
  Future<void> saveDraft(
    String target,
    String text, {
    bool edited = true,
  }) async {}
}

class PreviewFamilyRequests extends Fake implements FamilyRequestDatabase {
  PreviewFamilyRequests(this.requests);
  final Map<String, FamilyRequest> requests;
  @override
  Stream<FamilyRequest?> watch(FamilyRequestAddress address) =>
      Stream.value(requests[address.requestId]);
}

Future<void> loadFonts(WidgetTester tester) => tester.runAsync(() async {
  final fonts =
      '${Platform.environment['FLUTTER_ROOT'] ?? '/home/herdr/flutter'}/bin/cache/artifacts/material_fonts';
  final loader = FontLoader('Roboto');
  for (final weight in ['Regular', 'Medium', 'Bold']) {
    loader.addFont(
      File(
        '$fonts/Roboto-$weight.ttf',
      ).readAsBytes().then(ByteData.sublistView),
    );
  }
  await loader.load();
  final monoFile = File(
    Platform.environment['LANDING_MONO_FONT'] ?? '$fonts/Roboto-Bold.ttf',
  );
  await (FontLoader(
    'monospace',
  )..addFont(monoFile.readAsBytes().then(ByteData.sublistView))).load();
  final emojiFile = File(
    Platform.environment['LANDING_EMOJI_FONT'] ??
        '/tmp/dbt-landing-NotoColorEmoji.ttf',
  );
  if (emojiFile.existsSync()) {
    await (FontLoader(
      'Noto Color Emoji',
    )..addFont(emojiFile.readAsBytes().then(ByteData.sublistView))).load();
  }
  await (FontLoader('MaterialIcons')..addFont(
        File(
          '$fonts/MaterialIcons-Regular.otf',
        ).readAsBytes().then(ByteData.sublistView),
      ))
      .load();
  await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
        rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
      ))
      .load();
});

void main() {
  const enabled = bool.fromEnvironment('LANDING_CAPTURE');
  for (final lang in ['pl', 'en']) {
    testWidgets('capture $lang family and meal features', (tester) async {
      final pl = lang == 'pl';
      String l(String a, String b) => pl ? a : b;
      final strings = lookupAppLocalizations(Locale(lang));
      LanguageStrings.setSelectedLocale(Locale(lang));
      addTearDown(() => LanguageStrings.setSelectedLocale(null));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 822);
      addTearDown(tester.view.reset);
      await loadFonts(tester);
      final db = FamilyChatDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final key = GlobalKey();
      final now = DateTime.now();
      Map<String, dynamic> row(
        int id,
        String sender,
        String text, {
        String kind = 'text',
        List<String>? answers,
        String? requestId,
      }) => {
        'id': 'demo-$id',
        'kind': kind,
        'senderUid': sender,
        'conversationId': 'direct',
        'sequence': id,
        'text': text,
        'sentAt': now
            .subtract(Duration(minutes: 12 - id))
            .millisecondsSinceEpoch,
        'expiresAt': now.add(const Duration(days: 1)).millisecondsSinceEpoch,
        'receipts': <String, dynamic>{},
        if (answers != null) 'answers': answers,
        if (requestId != null) 'requestId': requestId,
      };
      final normalChat = [
        row(
          1,
          'child',
          l('Hej! Mam teraz przerwę.', 'Hi! I have a break now.'),
        ),
        row(2, 'parent', l('Super, jak w szkole?', 'Great, how is school?')),
        row(
          3,
          'child',
          l('Dobrze, później mamy WF.', 'Good, we have PE later.'),
        ),
        row(
          4,
          'parent',
          l('Masz przy sobie drugie śniadanie?', 'Do you have your lunchbox?'),
          kind: 'question',
          answers: [
            l('Mam', 'Yes'),
            l('Nie mam', 'No'),
            l('Sprawdzę', 'I’ll check'),
          ],
        ),
      ];
      final requests = {
        'decision': FamilyRequest(
          address: (familyId: 'demo', requestId: 'decision'),
          sender: (uid: 'child', epoch: 'demo'),
          recipient: (uid: 'parent', epoch: 'demo'),
          createdAt: now.subtract(const Duration(minutes: 4)),
          expiresAt: now.add(const Duration(minutes: 15)),
          status: FamilyRequestStatus.pending,
          details: MealDecisionRequestDetails(
            mealMirrorId: 'demo-meal',
            mealName: l('Kanapki do szkoły', 'School lunchbox'),
            mealId: 11,
            sourceId: 'demo',
          ),
        ),
        'treatment': FamilyRequest(
          address: (familyId: 'demo', requestId: 'treatment'),
          sender: (uid: 'parent', epoch: 'demo'),
          recipient: (uid: 'child', epoch: 'demo'),
          createdAt: now.subtract(const Duration(minutes: 10)),
          expiresAt: now.add(const Duration(minutes: 20)),
          status: FamilyRequestStatus.confirmed,
          result: const TreatmentRequestResult(quantity: 1),
          resolvedAt: now.subtract(const Duration(minutes: 8)),
          details: TreatmentRequestDetails(
            foodName: l('Tabletka glukozy', 'Glucose tab'),
            quantity: 1,
            unit: 'piece',
            carbohydrates: 8,
          ),
        ),
      };
      Future<void> pump(
        Widget home, {
        String account = 'parent',
        Brightness brightness = Brightness.light,
        List<Override> extraOverrides = const [],
      }) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ...extraOverrides,
              googleAccountProvider.overrideWith(
                (_) => Stream.value(
                  GoogleAccount(
                    uid: account,
                    displayName: account == 'child'
                        ? l('Dziecko', 'Child')
                        : l('Opiekun', 'Caregiver'),
                  ),
                ),
              ),
              familyRequestDatabaseProvider.overrideWithValue(
                PreviewFamilyRequests(requests),
              ),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: Locale(lang),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: applicationThemeData(
                brightness: brightness,
                textTheme: ThemeData(
                  brightness: brightness,
                ).textTheme.apply(fontFamily: 'Roboto'),
              ),
              builder: (_, child) => RepaintBoundary(
                key: key,
                child: ApplicationBackdrop(child: child!),
              ),
              home: home,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> capture(String name) async {
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 2);
          final bytes = (await image.toByteData(
            format: ui.ImageByteFormat.png,
          ))!;
          final dir = Directory('hosting/public/screens/$lang')
            ..createSync(recursive: true);
          await File(
            '${dir.path}/$name.png',
          ).writeAsBytes(bytes.buffer.asUint8List());
          image.dispose();
        });
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }

      Future<void> chat(
        String name,
        String uid,
        List<Map<String, dynamic>> messages, {
        bool compose = false,
        bool shortcuts = false,
      }) async {
        final session = PreviewChatSession(
          uid: uid,
          db: db,
          pl: pl,
          rows: messages,
        );
        await pump(
          Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => FamilyChatConversation(
                      isCaregiver: uid == 'parent',
                      showTreatmentAction: false,
                      session: session,
                      initialTarget: uid == 'parent' ? 'child' : 'parent',
                    ),
                  ),
                ),
                child: const Text('Open conversation'),
              ),
            ),
          ),
          account: uid,
        );
        await tester.tap(find.text('Open conversation'));
        await tester.pumpAndSettle();
        if (shortcuts) {
          await tester.tap(
            find.byTooltip(strings.familyChatQuickQuestionTooltip),
          );
          await tester.pumpAndSettle();
        }
        if (compose) {
          await tester.enterText(
            find.byType(TextField).first,
            l(
              'Masz przy sobie drugie śniadanie?',
              'Do you have your lunchbox?',
            ),
          );
          await tester.pump();
          await tester.tap(
            find.byTooltip(strings.familyChatSendQuestionTooltip),
          );
          await tester.pumpAndSettle();
          final options = [
            l('Mam', 'Yes'),
            l('Nie mam', 'No'),
            l('Sprawdzę', 'I’ll check'),
          ];
          for (var i = 0; i < options.length; i++) {
            await tester.tap(
              find.byTooltip(strings.familyChatAddAnswerTooltip),
            );
            await tester.pumpAndSettle();
            await tester.enterText(
              find.byWidgetPredicate(
                (w) =>
                    w is TextField &&
                    w.decoration?.labelText ==
                        strings.familyChatAnswerNumberedLabel(i + 1),
              ),
              options[i],
            );
          }
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
        }
        await capture(name);
        session.dispose();
      }

      await chat('chat-child', 'child', normalChat);
      await chat('chat-shortcuts', 'parent', normalChat, shortcuts: true);
      await chat(
        'chat-compose',
        'parent',
        normalChat.take(3).toList(),
        compose: true,
      );
      await chat('decision', 'parent', [
        row(1, 'child', l('Mam już kanapki!', 'I have my lunchbox!')),
        row(
          2,
          'parent',
          l('Jestem pod telefonem.', 'I’m here if you need me.'),
        ),
        row(3, 'child', '', kind: 'familyRequest', requestId: 'decision'),
      ]);
      await chat('low', 'parent', [
        row(
          1,
          'parent',
          l('Możesz odpisać na przerwie?', 'Can you reply at break?'),
        ),
        row(2, 'parent', '', kind: 'familyRequest', requestId: 'treatment'),
        row(
          3,
          'child',
          l('Odezwę się po lekcji.', 'I’ll message you after class.'),
        ),
      ]);

      // Barcode lookup result: actual amount form and reusable count-based portion.
      final piece = PortionSelection.existing(
        id: 1,
        name: l('Sztuka', 'Piece'),
        unitHint: l('szt.', 'pc'),
      );
      final pack = PortionSelection.existing(
        id: 2,
        name: l('Opakowanie', 'Pack'),
        unitHint: l('opak.', 'pack'),
      );
      final draft = MealIngredientsDraft(
        ingredient: IngredientDraft.existing(
          id: 1,
          name: l('Jogurt naturalny', 'Plain yoghurt'),
          carbsPer100g: 5,
          proteinPer100g: 4,
          fatPer100g: 3,
          fiberPer100g: 0,
          nutritionConfidence: .75,
          isReference: false,
          iconAssetPath: 'assets/icons/food/milk.png',
        ),
        ingredientPortion: IngredientPortionDraft(portion: piece, amount: 150),
        amount: 1,
        quantityConfidence: .95,
        entryType: 'base',
        consumedAmount: null,
        consumedConfidence: null,
      );
      await pump(
        Scaffold(
          appBar: AppBar(
            leading: const BackButton(),
            title: Text(strings.ingredientPortionAndAmountTitle),
          ),
          body: AmountForm(
            bindings: MealAmountBindings(
              draft: draft,
              amount: 1,
              confidence: ConfidenceLevel.high,
              formKey: GlobalKey<FormState>(),
              onAmount: (_) {},
              onConfidence: (_) {},
              portionChoices: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(strings.addIngredientPickPortionTitle),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      IngredientAmountPortionTile(
                        portion: piece,
                        selected: true,
                        onSelected: () {},
                        grams: 150,
                      ),
                      const SizedBox(width: 6),
                      IngredientAmountPortionTile(
                        portion: pack,
                        selected: false,
                        onSelected: () {},
                        grams: 300,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          bottomNavigationBar: Padding(
            padding: const EdgeInsets.all(16),
            child: FilledButton(
              onPressed: () {},
              child: Text(strings.addIngredientNext),
            ),
          ),
        ),
      );
      await capture('portion');

      // Simulated recognition result only; numerical fields describe an invented
      // fixture, not nutrition estimates from the photo supplied for the page.
      MealPhotoItem component(int id, String name) => MealPhotoItem(
        id: '$id',
        name: name,
        searchQuery: name,
        kind: MealPhotoItemKind.matched,
        recognitionConfidence: .8,
        quantityConfidence: .5,
        nutritionConfidence: .75,
        estimatedWeightGrams: 100,
        candidate: MealPhotoCandidate(
          identity: IngredientIdentity(
            source: IngredientSource.local,
            sourceId: '$id',
          ),
          name: name,
          nutritionPer100g: switch (id) {
            1 => const MealPhotoNutrition(
              carbs: 17,
              fiber: 2,
              fat: 0.3,
              protein: 2,
              carbsLabelMode: CarbsLabelMode.eu,
            ),
            2 => const MealPhotoNutrition(
              carbs: 12,
              fiber: 1,
              fat: 13,
              protein: 18,
              carbsLabelMode: CarbsLabelMode.eu,
            ),
            _ => const MealPhotoNutrition(
              carbs: 9,
              fiber: 2,
              fat: 0.5,
              protein: 2,
              carbsLabelMode: CarbsLabelMode.eu,
            ),
          },
          localIngredientId: id,
          nutritionConfidence: .75,
        ),
      );
      final mealName = l(
        'Obiad z kotletem i ziemniakami',
        'Cutlet and potatoes',
      );
      final proposal = MealPhotoProposal(
        name: mealName,
        itemized: [
          component(1, l('Ziemniaki', 'Potatoes')),
          component(2, l('Kotlet panierowany', 'Breaded cutlet')),
          component(3, l('Buraczki', 'Beetroot')),
        ],
        reference: MealPhotoItem(
          id: 'plate',
          name: mealName,
          searchQuery: mealName,
          kind: MealPhotoItemKind.proposedReference,
          recognitionConfidence: .7,
          quantityConfidence: .5,
          nutritionConfidence: .25,
          estimatedWeightGrams: 300,
          referenceScope: MealPhotoReferenceScope.wholeMeal,
          referenceNutrition: const MealPhotoNutrition(
            carbs: 36,
            fiber: 5,
            fat: 12,
            protein: 18,
            carbsLabelMode: CarbsLabelMode.eu,
          ),
        ),
        rawResponse: 'synthetic fixture',
      );
      final photoPath = File(
        'hosting/public/screens/demo-meal-photo.png',
      ).absolute.path;
      expect(File(photoPath).existsSync(), isTrue);
      final controller = MealPhotoController(
        propose: ProposeMealFromPhotoUseCase(
          client: TestPhotoClient(),
          candidates: TestPhotoCandidates(),
        ),
        saver: TestPhotoSaver(),
      );
      addTearDown(controller.dispose);
      MealPhotoInput? injected;
      Widget fullPhotoScreen() => MealPhotoReviewScreen(
        controller: controller,
        capture: MealPhotoCaptureStep(
          capturePhoto: (_, _) async => photoPath,
          onGenerate: (input) => injected = input,
        ),
        pickProduct: (_) async => null,
        onSaved: (_) {},
      );
      // Decode outside the fake-async scheduler so the backdrop is available
      // before presenting the actual modal component.
      final backdrop = (await tester.runAsync(() async {
        final bytes = File(
          'hosting/public/screens/$lang/home.png',
        ).readAsBytesSync();
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        codec.dispose();
        return frame.image;
      }))!;
      addTearDown(backdrop.dispose);
      Future<void> openSheet(void Function(BuildContext) show) async {
        await pump(
          Scaffold(
            body: Builder(
              builder: (context) => Stack(
                fit: StackFit.expand,
                children: [
                  RawImage(image: backdrop, fit: BoxFit.fill),
                  Positioned(
                    bottom: 0,
                    right: 0,
                    child: FilledButton(
                      onPressed: () => show(context),
                      child: const Text('Open preview'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open preview'));
        await tester.pumpAndSettle();
      }

      Future<void> openPhotoSheet() => openSheet(
        (context) => showFormBottomSheet<void>(context, fullPhotoScreen()),
      );
      await openPhotoSheet();
      await tester.tap(find.text(strings.mealPhotoPlate));
      await tester.pumpAndSettle();
      await tester.tap(find.text(strings.mealPhotoGenerate));
      await tester.pumpAndSettle();
      expect(injected?.mealPhotoPath, photoPath);
      await capture('photo-capture');
      controller.emit(
        MealPhotoState(step: MealPhotoStep.mode, proposal: proposal),
      );
      await openPhotoSheet();
      await capture('photo-whole');
      controller.chooseMode(MealPhotoMode.itemized);
      await openPhotoSheet();
      await capture('photo-parts');

      await openSheet(
        (context) => showTreatmentRequestForm(
          context,
          foods: [
            FamilyChatFoodChoice(
              name: l('Tabletka glukozy', 'Glucose tab'),
              unit: 'piece',
              carbsPerUnit: 8,
              iconAssetPath: 'assets/icons/food/candy.png',
              initialAmount: 1,
              quickShortcut: true,
            ),
          ],
        ),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      await capture('low-form');

      await openSheet(
        (context) => showIngredientDraftSheet(
          context,
          initial: IngredientDraft.draft(
            name: l('Kotlet z ziemniakami', 'Cutlet and potatoes'),
            carbsPer100g: 36,
            fatPer100g: 12,
            fiberPer100g: 0,
            proteinPer100g: 18,
            nutritionConfidence: .25,
            isReference: true,
            iconAssetPath: 'assets/icons/food/bento_box.png',
          ),
        ),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      await capture('reference-edit');

      // A saved barcode result for a product and portions already defined
      // by a caregiver; no external lookup or camera is used.
      final rice = IngredientDraft.existing(
        id: 21,
        name: l('Wafle ryżowe', 'Rice cakes'),
        carbsPer100g: 78,
        fatPer100g: 3,
        proteinPer100g: 7,
        fiberPer100g: 2,
        nutritionConfidence: .95,
        isReference: false,
        iconAssetPath: 'assets/icons/food/rice_cracker.png',
      );
      final pieceSelection = PortionSelection.existing(
        id: 1,
        name: l('Sztuka', 'Piece'),
        unitHint: 'g',
      );
      Future<void> openBarcode() async {
        await pump(
          Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Stack(
                fit: StackFit.expand,
                children: [
                  RawImage(image: backdrop, fit: BoxFit.fill),
                  Positioned(
                    bottom: 0,
                    right: 0,
                    child: FilledButton(
                      onPressed: () => showAddMealIngredientSheet(
                        context: context,
                        ref: ref,
                      ),
                      child: const Text('Open ingredients'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          extraOverrides: [
            ...catalogSearchInterfaceOverrides(),
            ingredientBarcodeScannerProvider.overrideWithValue(
              const LookupFlowBarcodeScanner(),
            ),
            ingredientBarcodeLookupControllerProvider.overrideWith(
              () => LookupFlowBarcodeController(
                IngredientBarcodeScanOutcome.existingIngredient(
                  rice.toDomain(),
                ),
              ),
            ),
            ingredientsByQueryProvider(
              '',
            ).overrideWith((_) async => [rice.toDomain()]),
            portionsByIngredientByQueryProvider(21, '').overrideWith(
              (_) async => [
                Portion(id: 1, name: l('Sztuka', 'Piece'), unitHint: 'g'),
              ],
            ),
            gramsPerPortionProvider(
              rice,
              pieceSelection,
            ).overrideWith((_) async => 8),
          ],
        );
        await tester.tap(find.text('Open ingredients'));
        await tester.pumpAndSettle();
      }

      await openBarcode();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await capture('barcode');
      await openBarcode();
      await tester.tap(find.text(strings.ingredientSearchByCode));
      await tester.pumpAndSettle();
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(AmountForm)),
      );
      scope.read(mealIngredientAmountDraftProvider.notifier).setAmount('2');
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      await capture('barcode-portion');
    }, skip: !enabled);
  }
}
