import 'package:flutter/material.dart';

import '../../../features/day_analysis/presentation/widgets/day_date_selector.dart';
import '../../l10n/language.dart';

class DashboardDayView extends StatelessWidget {
  const DashboardDayView({
    super.key,
    required this.date,
    required this.today,
    required this.onSelected,
    required this.child,
    this.onRefresh,
    this.actions = const [],
  });

  final DateTime date;
  final DateTime today;
  final ValueChanged<DateTime?> onSelected;
  final Future<void> Function()? onRefresh;
  final List<Widget> actions;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: DayDateSelector(
          date: date,
          today: today,
          onSelected: onSelected,
          actions: [
            ...actions,
            IconButton(
              tooltip: context.lang.dayRefresh,
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh, size: 20),
            ),
          ],
        ),
      ),
      Expanded(child: child),
    ],
  );
}

class DashboardDayList extends StatelessWidget {
  const DashboardDayList({
    super.key,
    required this.onRefresh,
    required this.children,
    required this.bottomPadding,
  });

  final Future<void> Function() onRefresh;
  final List<Widget> children;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) => RefreshIndicator(
    onRefresh: onRefresh,
    child: ListView(
      padding: EdgeInsets.fromLTRB(
        12,
        0,
        12,
        bottomPadding + MediaQuery.paddingOf(context).bottom,
      ),
      physics: const AlwaysScrollableScrollPhysics(),
      children: children,
    ),
  );
}
