import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../app/router/app_router.dart' as routes;
import '../../../../common/presentation/collections/controllers/activities_controller.dart';
import '../../../../common/presentation/collections/views/activities_view.dart';
import '../../data/providers/activity_provider.dart' show activityListPageSize;

class ActivityList extends HookConsumerWidget {
  const ActivityList({super.key, this.catalog, this.header = const []});

  final ActivitiesController? catalog;
  final List<Widget> header;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final limit = useState(activityListPageSize);
    final local = catalog == null
        ? ref.watch(activityCatalogProvider(limit.value))
        : null;
    return SafeArea(
      bottom: false,
      top: false,
      child: ActivitiesView(
        header: header,
        controller:
            catalog ??
            ActivitiesController(
              state: local!.state,
              open: (item) => context.router.push(
                routes.ActivityRoute(activityId: item.id),
              ),
              onLoadMore: () {
                if (local.state.hasMore) limit.value += activityListPageSize;
              },
              onRetry: local.retry,
            ),
      ),
    );
  }
}
