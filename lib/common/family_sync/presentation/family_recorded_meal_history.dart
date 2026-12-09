import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/model/bolus_wizard.dart';
import '../../../core/data_sources/nightscout/providers/nightscout_repository_provider.dart';
import '../../l10n/language.dart';
import '../../meal/stored_meal_decision.dart';

/// Passive display of child's saved facts; never feeds the meal workflow or
/// invokes a write. External history is read only on the user's request.
class FamilyRecordedMealHistory extends ConsumerWidget {
  const FamilyRecordedMealHistory({
    super.key,
    required this.mealId,
    required this.rows,
  });
  final int mealId;
  final List<Map<String, dynamic>> rows;

  List<Map> get links => rows
      .where(
        (row) =>
            row['kind'] == 'mealWizardLinks' &&
            row['deleted'] != true &&
            row['payload'] is Map &&
            (row['payload'] as Map)['meal_id'] == mealId,
      )
      .map((row) => row['payload'] as Map)
      .toList();

  Map? get decision => rows
      .where(
        (row) =>
            row['kind'] == 'mealAdvisorResults' &&
            row['deleted'] != true &&
            row['payload'] is Map &&
            (row['payload'] as Map)['meal_id'] == mealId,
      )
      .map((row) => row['payload'] as Map)
      .firstOrNull;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final result = decision?['result'];
    final history = links;
    final meal = rows
        .where(
          (row) =>
              row['kind'] == 'meals' &&
              row['deleted'] != true &&
              row['payload'] is Map &&
              (row['payload'] as Map)['id'] == mealId,
        )
        .firstOrNull;
    final mealCreatedAt = (meal?['payload'] as Map?)?['created_at'];
    if (history.isEmpty && result is! String) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: ExpansionTile(
        title: Text(context.lang.familyHistoryLinks),
        subtitle: Text(
          result is String
              ? context.lang.familyHistoryDecisions
              : '${history.length}',
        ),
        children: [
          if (result is String)
            ListTile(
              title: Text(context.lang.familyHistoryDecisions),
              subtitle: Text(storedMealDecisionLabel(result)),
            ),
          for (final link in history)
            _LinkTile(
              key: ValueKey((
                link['id'],
                link['remote_source'],
                link['remote_wizard_id'],
              )),
              link: link,
              mealCreatedAt: mealCreatedAt is int ? mealCreatedAt : null,
            ),
        ],
      ),
    );
  }
}

class _LinkTile extends ConsumerStatefulWidget {
  const _LinkTile({super.key, required this.link, required this.mealCreatedAt});
  final Map link;
  final int? mealCreatedAt;
  @override
  ConsumerState<_LinkTile> createState() => _LinkTileState();
}

class _LinkTileState extends ConsumerState<_LinkTile> {
  bool loading = false;
  bool checked = false;
  DateTime? matchedAt;
  int requestRevision = 0;

  Future<void> check() async {
    final link = widget.link;
    final created = link['created_at'];
    if (loading || created is! int) return;
    final revision = ++requestRevision;
    setState(() {
      loading = true;
      checked = false;
      matchedAt = null;
    });
    try {
      final repository = await ref.read(nightscoutRepositoryProvider.future);
      DateTime day(int ms) {
        final date = DateTime.fromMillisecondsSinceEpoch(ms);
        return DateTime(date.year, date.month, date.day);
      }

      final dates = <DateTime>{
        if (widget.mealCreatedAt != null) day(widget.mealCreatedAt!),
        day(created),
      };
      bool matches(BolusWizard record) =>
          record.nightscoutObjectId == link['remote_wizard_id'] &&
          record.remoteSource == link['remote_source'];
      BolusWizard? matched;
      for (final date in dates) {
        final records = await repository.fetchBolusWizardsOnDay(date);
        matched = records.where(matches).firstOrNull;
        if (matched != null) break;
      }
      if (mounted &&
          revision == requestRevision &&
          identical(
            ref.read(nightscoutRepositoryProvider).asData?.value,
            repository,
          )) {
        setState(() => matchedAt = matched?.createdAt);
      }
    } catch (_) {
      if (mounted && revision == requestRevision)
        setState(() => matchedAt = null);
    } finally {
      if (mounted && revision == requestRevision)
        setState(() {
          loading = false;
          checked = true;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(nightscoutRepositoryProvider, (previous, next) {
      if (previous?.asData?.value == null && !checked) return;
      if (identical(previous?.asData?.value, next.asData?.value)) return;
      requestRevision++;
      if (mounted)
        setState(() {
          matchedAt = null;
          checked = false;
          loading = false;
        });
    });
    final dismissed = widget.link['dismissed'] == 1;
    final title = dismissed
        ? context.lang.familyHistoryDismissed
        : context.lang.familyHistoryLinked;
    return ListTile(
      title: Text(title),
      subtitle: checked
          ? Text(
              matchedAt != null
                  ? '${context.lang.familyHistoryRecordFound} · ${MaterialLocalizations.of(context).formatMediumDate(matchedAt!)}'
                  : context.lang.familyHistoryDetailsUnavailable,
            )
          : null,
      trailing: dismissed
          ? null
          : IconButton(
              tooltip: context.lang.familyHistoryLookup,
              onPressed: loading ? null : check,
              icon: loading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.search),
            ),
    );
  }
}
