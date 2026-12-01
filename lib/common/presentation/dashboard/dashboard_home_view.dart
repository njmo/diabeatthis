import 'package:flutter/material.dart';

import 'dashboard_spacing.dart';

class DashboardHomeView extends StatelessWidget {
  const DashboardHomeView({super.key, required this.children, this.onRefresh});

  final List<Widget> children;
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    final scroll = ListView(
      padding: DashboardSpacing.homeScroll(context),
      physics: onRefresh == null ? null : const AlwaysScrollableScrollPhysics(),
      children: children,
    );
    return onRefresh == null
        ? scroll
        : RefreshIndicator(onRefresh: onRefresh!, child: scroll);
  }
}
