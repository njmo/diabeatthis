import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freezed_annotation/freezed_annotation.dart'
    show DeepCollectionEquality;

import '../../core/data_sources/firestore/firestore_published_ingredients.dart';
import 'create_caregiver_ingredient_use_case.dart';
import 'remote_database_provider.dart';

final familyPublishedIngredientCatalogProvider = FutureProvider.autoDispose
    .family<List<Map<String, dynamic>>, CaregiverIngredientScope>((
      ref,
      scope,
    ) async {
      final config = ref.watch(remoteDatabaseConfigProvider);
      final remote = ref.watch(remoteDatabaseProvider(config));
      if (remote == null) {
        throw StateError('Published ingredient catalog unavailable');
      }
      bool isCurrent() => ref.mounted && remote.currentUid() == scope.uid;
      final subscriptions = <StreamSubscription<Object?>>[];
      Timer? invalidation;
      ref.onDispose(() {
        invalidation?.cancel();
        for (final subscription in subscriptions) {
          unawaited(subscription.cancel());
        }
      });

      void invalidate() {
        if (!ref.mounted) return;
        invalidation ??= Timer(const Duration(milliseconds: 80), () {
          if (ref.mounted) ref.invalidateSelf();
        });
      }

      bool server(SnapshotMetadata metadata) =>
          !metadata.isFromCache && !metadata.hasPendingWrites;
      Map<String, Map<String, dynamic>> documents(
        QuerySnapshot<Map<String, dynamic>> snapshot,
      ) => {for (final doc in snapshot.docs) doc.id: doc.data()};

      return FirestorePublishedIngredients(
        remote.firestore,
        child: scope.child,
        memberUid: scope.uid,
        source: scope.source,
        isCurrent: isCurrent,
      ).readCatalog(
        observeGrant: (grant, revision) {
          subscriptions.add(
            grant
                .snapshots(includeMetadataChanges: true)
                .listen(
                  (snapshot) {
                    if (server(snapshot.metadata) &&
                        FirestorePublishedIngredients.activeRevision(
                              snapshot.data(),
                            ) !=
                            revision) {
                      invalidate();
                    }
                  },
                  onError: (Object error) {
                    if (error is FirebaseException &&
                        error.code == 'permission-denied') {
                      invalidate();
                    }
                  },
                ),
          );
        },
        observePage: (page, original) {
          final previous = documents(original);
          subscriptions.add(
            page
                .snapshots(includeMetadataChanges: true)
                .listen(
                  (snapshot) {
                    if (server(snapshot.metadata) &&
                        !const DeepCollectionEquality().equals(
                          previous,
                          documents(snapshot),
                        )) {
                      invalidate();
                    }
                  },
                  onError: (Object error) {
                    if (error is FirebaseException &&
                        error.code == 'permission-denied') {
                      invalidate();
                    }
                  },
                ),
          );
        },
      );
    });
