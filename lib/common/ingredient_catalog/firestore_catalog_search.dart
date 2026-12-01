import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'catalog_search_index.dart';
import 'ingredient_catalog_exception.dart';

/// Checks the active release at most once a minute and loads its immutable
/// index once. Concurrent requests share the same refresh.
class FirestoreCatalogSearch {
  FirestoreCatalogSearch(this.firestore);

  final FirebaseFirestore firestore;
  static const _server = GetOptions(source: Source.server);
  final _freshness = Stopwatch()..start();
  CatalogSearchIndex? _cached;
  Future<CatalogSearchIndex>? _loading;

  Future<CatalogIndexRecord> search(
    String query,
    String languageCode,
    int limit,
    String? cursor,
  ) async {
    final index = await _getIndex();
    return index.search(
      query: query,
      languageCode: languageCode,
      limit: limit,
      cursor: cursor,
    );
  }

  Future<CatalogSearchIndex> _getIndex() async {
    final cached = _cached;
    if (cached != null && _freshness.elapsed < const Duration(minutes: 1)) {
      return cached;
    }
    return _loading ??= _load().whenComplete(() => _loading = null);
  }

  Future<CatalogSearchIndex> _load() async {
    try {
      final pointer = firestore.doc('common/ingredient_search');
      final active = (await pointer.get(_server)).data()?['activeRelease'];
      if (active is! String || !RegExp(r'^[a-z0-9-]{8,80}$').hasMatch(active)) {
        throw const FormatException('No active search release');
      }
      final cached = _cached;
      if (cached != null && cached.releaseId == active) {
        _freshness.reset();
        return cached;
      }
      final release = pointer.collection('releases').doc(active);
      final outcomes = await (
        release.get(_server),
        release
            .collection('chunks')
            .orderBy('position')
            .limit(100)
            .get(_server),
      ).wait;
      final manifest = outcomes.$1.data();
      if (manifest == null) {
        throw const FormatException('Missing search release');
      }
      final index = CatalogSearchIndex.verify(
        releaseId: active,
        manifest: manifest,
        chunks: outcomes.$2.docs.map((doc) => doc.data()).toList(),
      );
      _cached = index;
      _freshness.reset();
      return index;
    } on ParallelWaitError catch (error) {
      final errors = error.errors as (AsyncError?, AsyncError?);
      throw _failure(errors.$1?.error ?? errors.$2?.error);
    } catch (error) {
      throw _failure(error);
    }
  }

  static IngredientCatalogException _failure(Object? error) =>
      IngredientCatalogException(
        error is FirebaseException &&
                const [
                  'permission-denied',
                  'unauthenticated',
                ].contains(error.code)
            ? IngredientCatalogFailure.unauthorized
            : IngredientCatalogFailure.unavailable,
      );
}
