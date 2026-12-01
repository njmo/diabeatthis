import 'package:diabeatthis/common/family_sync/remote_database_provider.dart';
import 'package:diabeatthis/core/drift/database_impl.dart';
import 'package:diabeatthis/core/drift/providers/database_provider.dart';
import 'package:diabeatthis/features/low_treatment/data/providers/quick_low_treatment_item_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'disabled family sharing never opens Firestore for quick items',
    () async {
      final db = DatabaseImpl(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          remoteDatabaseProvider.overrideWith(
            (_, _) => throw StateError('Unexpected secondary database access'),
          ),
        ],
      );
      addTearDown(container.dispose);
      final subscription = container.listen(
        quickLowTreatmentItemsProvider,
        (_, _) {},
      );
      addTearDown(subscription.close);
      expect(
        await container.read(quickLowTreatmentItemsProvider.future),
        isEmpty,
      );
    },
  );
}
