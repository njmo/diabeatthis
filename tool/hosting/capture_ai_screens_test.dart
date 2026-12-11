// Capture the original analysis sheets with offline, fictional result records.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:diabeatthis/common/analysis/analysis_section.dart';
import 'package:diabeatthis/common/analysis/dml_time_blocks.dart';
import 'package:diabeatthis/common/analysis/dml_timestamp.dart';
import 'package:diabeatthis/common/l10n/language.dart';
import 'package:diabeatthis/common/presentation/details/meal_preview_controller.dart';
import 'package:diabeatthis/common/theme/application_theme_data.dart';
import 'package:diabeatthis/common/widgets/application_backdrop.dart';
import 'package:diabeatthis/core/domain/model/glucose.dart';
import 'package:diabeatthis/features/day_analysis/data/providers/accepted_day_ai_provider.dart';
import 'package:diabeatthis/features/day_analysis/data/providers/day_summary_provider.dart';
import 'package:diabeatthis/features/day_analysis/domain/models/accepted_day_analysis.dart';
import 'package:diabeatthis/features/day_analysis/domain/models/accepted_day_summary.dart';
import 'package:diabeatthis/features/day_analysis/domain/models/day_analysis_draft.dart';
import 'package:diabeatthis/features/day_analysis/domain/models/day_analysis_result.dart';
import 'package:diabeatthis/features/day_analysis/domain/models/day_dml_document.dart';
import 'package:diabeatthis/features/day_analysis/domain/models/day_summary_snapshot.dart';
import 'package:diabeatthis/features/day_analysis/presentation/widgets/day_ai_button.dart';
import 'package:diabeatthis/features/day_analysis/presentation/widgets/day_summary_facts.dart';
import 'package:diabeatthis/features/meal_analysis/data/prompts/meal_ai_prompt.dart';
import 'package:diabeatthis/features/meal_analysis/data/providers/meal_ai_provider.dart';
import 'package:diabeatthis/features/meal_analysis/domain/models/meal_ai_draft.dart';
import 'package:diabeatthis/features/meal_analysis/domain/models/meal_ai_result.dart';
import 'package:diabeatthis/features/meal_analysis/domain/models/meal_dml_document.dart';
import 'package:diabeatthis/features/meal_analysis/presentation/controllers/meal_ai_input_controller.dart';
import 'package:diabeatthis/features/meal_analysis/presentation/widgets/meal_ai_button.dart';
import 'package:diabeatthis/features/meals/data/models/meal_analysis_data.dart';
import 'package:diabeatthis/features/meals/data/models/meal_details_data.dart';
import 'package:diabeatthis/features/meals/presentation/models/meal_page_state.dart';
import 'package:diabeatthis/features/meals/presentation/screens/meal_page_body.dart';
import 'package:diabeatthis/features/meals/presentation/widgets/meal_details/meal_charts_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'capture_feature_screens_test.dart' show loadFonts;
import 'capture_portion_screens_test.dart' show sharedPortion;

class PreviewMealAiInput extends MealAiInputController {
  PreviewMealAiInput(this.document) : super(document.mealId);
  final MealDmlDocument document;

  @override
  Future<MealDmlDocument> build() async => document;
}

String previewResponse(
  String language,
  List<String> sections,
  Map<String, String> summaries, {
  Map<String, AnalysisFinding> findings = const {},
}) => jsonEncode({
  'schema_version': 1,
  'language': language,
  'sections': {
    for (final section in sections)
      section: AnalysisSection(
        status: AnalysisStatus.ok,
        summary: summaries[section] ?? '',
        findings: [if (findings[section] case final finding?) finding],
        missingData: const [],
      ).toJson(),
  },
});

List<Glucose> previewGlucose(DateTime at, List<(int, int)> points) {
  Glucose reading(int minute, int value) => Glucose(
    externalId: 'landing-glucose-$minute',
    source: GlucoseSource.cloud,
    date: at.add(Duration(minutes: minute)),
    sgv: value,
    direction: 'Flat',
  );
  final readings = <Glucose>[];
  for (var segment = 1; segment < points.length; segment++) {
    final (start, from) = points[segment - 1];
    final (end, to) = points[segment];
    for (var minute = start; minute < end; minute += 5) {
      final value = from + (to - from) * (minute - start) / (end - start);
      readings.add(reading(minute, value.round()));
    }
  }
  readings.add(reading(points.last.$1, points.last.$2));
  return readings;
}

MealDmlDocument previewMealEvidence(
  DateTime mealAt,
  String mealName,
  List<Glucose> currentReadings,
) {
  final previousAt = mealAt.subtract(const Duration(days: 3));
  final sections = <String, Map<String, Object?>>{};
  void addMeal(
    String id,
    DateTime at,
    int carbs,
    List<Glucose> readings, {
    required bool estimated,
  }) {
    sections[id] = {
      'name': mealName,
      'recorded_timing': {'eating_started_at': dmlTimestamp(at)},
      'net_carbs_g': carbs,
      'macro_source': 'consumed_snapshot',
    };
    sections['${id}_record_evidence'] = {
      'nutrition_confidence': {'carbs_quantity': estimated ? .25 : 1},
    };
    sections['${id}_cgm'] = {
      'columns': ['time', 'mg_dl'],
      'blocks': dmlTimeBlocks([
        for (final reading in readings)
          (at: reading.date, values: [reading.sgv]),
      ]),
    };
  }

  addMeal('meal', mealAt, 30, currentReadings, estimated: true);
  addMeal(
    'similar_1',
    previousAt,
    40,
    previewGlucose(previousAt, [(-20, 117), (0, 118), (60, 154), (120, 124)]),
    estimated: false,
  );
  sections['similar_1_match'] = {
    'same_ingredients': true,
    'starting_glucose_delta_reference_minus_current_mg_dl': -6,
    'starting_trend_matches': false,
  };
  return MealDmlDocument(
    mealId: 1,
    text: [
      'DML/1',
      for (final entry in sections.entries)
        '${entry.key} ${jsonEncode(entry.value)}',
    ].join('\n'),
    evidenceIds: sections.keys.toSet(),
  );
}

void main() {
  const enabled = bool.fromEnvironment('LANDING_CAPTURE');
  for (final language in ['pl', 'en']) {
    testWidgets('capture AI meal and day analyses $language', (tester) async {
      String translate(String pl, String en) => language == 'pl' ? pl : en;
      final locale = Locale(language);
      final strings = lookupAppLocalizations(locale);
      LanguageStrings.setSelectedLocale(locale);
      addTearDown(() => LanguageStrings.setSelectedLocale(null));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 822);
      addTearDown(tester.view.reset);
      await loadFonts(tester);

      final date = DateTime(2026, 10, 14);
      final plannedAt = date.add(const Duration(hours: 10, minutes: 30));
      final reviewedAt = DateTime(2026, 10, 15, 8, 15);
      final mealName = translate('Kanapki do szkoły', 'School lunchbox');
      final sharedMeal = sharedPortion(
        plannedAt,
        mealName,
        translate('Kanapka', 'Sandwich'),
      );
      final readings = previewGlucose(plannedAt, [
        (-20, 101),
        (0, 124),
        (65, 186),
        (120, 141),
      ]);
      final meal = MealPageState(
        details: sharedMeal.details.copyWith(
          statusHistory: [
            MealStatusHistoryEntryData(
              id: 1,
              mealId: 1,
              status: 'eating',
              createdAt: plannedAt,
            ),
            MealStatusHistoryEntryData(
              id: 2,
              mealId: 1,
              status: 'eaten',
              createdAt: plannedAt.add(const Duration(minutes: 15)),
            ),
          ],
        ),
        analysis: MealAnalysisData(
          chartStart: readings.first.date,
          chartEnd: readings.last.date,
          expectedChartEnd: readings.last.date,
          eventStart: readings.first.date,
          eventEnd: readings.last.date,
          mealTime: plannedAt,
          glucoseReadings: readings,
          treatments: const [],
          temporaryTargets: const [],
          deviceStatuses: const [],
          linkedActivities: const [],
          linkedMeals: const [],
          timelineEvents: const [],
        ),
      );
      final mealDocument = previewMealEvidence(plannedAt, mealName, readings);
      final comparisonFinding = translate(
        'Inny punkt wyjścia',
        'A different starting point',
      );
      final mealText = previewResponse(
        language,
        MealAiResult.sectionNames,
        {
          'overview': translate(
            'Po tych samych kanapkach glikemia wzrosła bardziej niż trzy dni wcześniej, mimo mniejszej zapisanej porcji. Tym razem rosła już przed pierwszym kęsem.',
            'Glucose rose more after the same sandwiches than three days earlier, even with a smaller recorded portion. This time it was already rising before the first bite.',
          ),
          'before': translate(
            'W ciągu 20 minut przed jedzeniem glikemia wzrosła ze 101 do 124 mg/dl. Przy poprzednim posiłku była w tym czasie niemal płaska, około 118 mg/dl.',
            'In the 20 minutes before eating, glucose rose from 101 to 124 mg/dL. Before the earlier meal it was nearly flat, around 118 mg/dL.',
          ),
          'response': translate(
            'Najwyższy odczyt to 186 mg/dl po 65 minutach, czyli 62 mg/dl powyżej poziomu z początku posiłku. Przy poprzednich kanapkach wzrost wyniósł 36 mg/dl.',
            'Glucose peaked at 186 mg/dL after 65 minutes, 62 mg/dL above the reading at the first bite. With the earlier sandwiches it rose 36 mg/dL.',
          ),
          'comparison': translate(
            'Składniki były takie same. Dziś zapisano około 30 g węglowodanów, a poprzednio 40 g.',
            'The ingredients matched. Today’s record shows an estimated 30 g of carbs, compared with 40 g last time.',
          ),
        },
        findings: {
          'comparison': (
            title: comparisonFinding,
            text: translate(
              'Tym razem glikemia rosła już przed posiłkiem, a porcję oszacowano po czasie. Przyczyna różnicy pozostaje niepewna.',
              'Glucose was already rising before this meal, and the portion was estimated afterward. The cause of the difference remains uncertain.',
            ),
            kind: AnalysisFindingKind.observation,
            confidence: AnalysisFindingConfidence.medium,
            evidenceRefs: ['meal_record_evidence', 'meal_cgm', 'similar_1_cgm'],
          ),
        },
      );
      final mealDraft = MealAiDraft(
        document: mealDocument,
        result: MealAiResult.parse(
          mealText,
          language: language,
          evidenceIds: mealDocument.evidenceIds,
          evidenceText: mealDocument.text,
        ),
        rawResponse: mealText,
        prompt: buildMealAiPrompt(mealDocument, language),
        modelId: 'offline-preview',
        generatedAt: reviewedAt,
        promptVersion: 1,
      );
      final dayText = previewResponse(language, DayAnalysisResult.sectionNames, {
        'overview': translate(
          'Zapisano cztery posiłki i 45 minut aktywności. Porcję drugiego śniadania oszacowano po czasie.',
          'Four meals and 45 minutes of activity were recorded. The lunchbox portion was estimated afterward.',
        ),
        'glucose': translate(
          'W zapisanych pomiarach 78% czasu było w zakresie. Najwyższy odczyt pojawił się po obiedzie.',
          'Glucose was in range for 78% of the recorded time. The highest reading followed lunch.',
        ),
        'meals': translate(
          'Przy drugim śniadaniu zapisano mniejszą porcję z niską pewnością.',
          'A smaller lunchbox portion was logged as a low-confidence estimate.',
        ),
        'activity': translate(
          'Po południu zapisano 45 minut WF-u.',
          'A 45-minute PE class was recorded in the afternoon.',
        ),
      });
      final dayDocument = DayDmlDocument(
        text: 'day=2026-10-14; meals=4; activityMinutes=45; timeInRange=78%',
        evidenceIds: const {},
      );
      final dayDraft = DayAnalysisDraft(
        document: dayDocument,
        prompt: dayDocument.text,
        result: DayAnalysisResult.parse(
          dayText,
          language: language,
          evidenceIds: const {},
        ),
        modelId: 'offline-preview',
        rawResponse: dayText,
        generatedAt: reviewedAt,
        promptVersion: 1,
      );
      final snapshot = DaySummarySnapshot(
        dayKey: daySummaryKey(date),
        asOf: reviewedAt,
        builtAt: reviewedAt,
        utcOffsetMinutes: 0,
        metrics: const {
          DaySummaryMetric.mealCount: 4,
          DaySummaryMetric.activityMinutes: 45,
          DaySummaryMetric.glucoseInRangePercent: 78,
        },
        limitations: const [],
        review: const [],
      );

      Future<void> capture(
        String name,
        String tooltip,
        Widget home, {
        bool mealComparison = false,
      }) async {
        final frame = GlobalKey();
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              acceptedMealAiProvider(1).overrideWith(
                (_) async =>
                    AcceptedMealAi(draft: mealDraft, acceptedAt: reviewedAt),
              ),
              mealAiInputProvider(
                1,
              ).overrideWith(() => PreviewMealAiInput(mealDocument)),
              acceptedDaySummaryProvider(date).overrideWith(
                (_) async => AcceptedDaySummary(
                  acceptedAt: reviewedAt,
                  snapshot: snapshot,
                ),
              ),
              acceptedDayAiProvider(date).overrideWith(
                (_) async => AcceptedDayAnalysis(
                  analysis: dayDraft,
                  acceptedAt: reviewedAt,
                ),
              ),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: applicationThemeData(
                textTheme: ThemeData(
                  fontFamily: 'Roboto',
                ).textTheme.apply(fontFamily: 'Roboto'),
              ),
              builder: (_, child) => RepaintBoundary(
                key: frame,
                child: ApplicationBackdrop(child: child!),
              ),
              home: home,
            ),
          ),
        );
        Future<void> save(String file) async {
          expect(tester.takeException(), isNull);
          await tester.runAsync(() async {
            final image =
                await (frame.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary)
                    .toImage(pixelRatio: 2);
            final png = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            await File(
              'hosting/public/screens/$language/$file.png',
            ).writeAsBytes(png.buffer.asUint8List());
            image.dispose();
          });
        }

        await tester.pumpAndSettle();
        if (mealComparison) {
          expect(find.textContaining('186'), findsWidgets);
          final chart = find.byType(MealChartsSection);
          await tester.ensureVisible(chart);
          await tester.pumpAndSettle();
          await save('meal-ai-glucose');
        }
        await tester.tap(find.byTooltip(tooltip));
        await tester.pumpAndSettle();
        expect(find.text(strings.dayAiSaved), findsOneWidget);
        expect(find.text(strings.dayAiOverview), findsOneWidget);
        if (mealComparison) {
          final finding = find.text(comparisonFinding);
          await tester.ensureVisible(finding);
          await tester.pumpAndSettle();
          expect(finding.hitTestable(), findsOneWidget);
        }
        await save(name);
      }

      await capture(
        'meal-ai-comparison',
        strings.mealAiTitle,
        Scaffold(
          appBar: AppBar(
            title: Text(strings.mealReviewPageTitle),
            actions: [MealAiButton(mealId: 1, name: mealName)],
          ),
          body: MealPageBody.controlled(
            controller: MealPreviewController(meal, showAnalysis: true),
          ),
        ),
        mealComparison: true,
      );
      await capture(
        'day-ai',
        strings.dayAiTitle,
        Scaffold(
          appBar: AppBar(
            title: Text(strings.dayAcceptedTitle),
            actions: [DayAiButton(date: date)],
          ),
          body: SingleChildScrollView(
            child: DaySummaryFacts(snapshot: snapshot),
          ),
        ),
      );
    }, skip: !enabled);
  }
}
