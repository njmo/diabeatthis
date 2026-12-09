import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'family_membership_path.dart';
import '../../../common/family_sync/family_mirror_integration.dart';
import '../../../common/family_sync/typed_family_mirror_publisher.dart';
import '../../../common/ingredient_catalog/ingredient_search_prefixes.dart';
import '../../drift/family_sync/typed_family_mirror_store.dart';
import 'family_meal_history_sort_key.dart';
import 'firestore_family_entry_paths.dart';

/// Writes confirmed typed records under the family's publication grant.
class FirestoreTypedFamilyMirrorTransport {
  FirestoreTypedFamilyMirrorTransport(
    this.firestore, {
    required this.currentUid,
    required this.publisherEpoch,
  }) {
    if (!_hexId.hasMatch(publisherEpoch)) {
      throw ArgumentError.value(publisherEpoch, 'publisherEpoch');
    }
  }

  final FirebaseFirestore firestore;
  final String? Function() currentUid;
  final String publisherEpoch;
  static final _hexId = RegExp(r'^[a-f0-9]{32}$');
  static final _entityId = RegExp(r'^[1-9][0-9]*(?:_[1-9][0-9]*)?$');
  static final _mealStatus = RegExp(r'^[a-z-]{1,32}$');
  static const _maxSafeInteger = 9007199254740991;

  /// Completes after the server commits the replacement or physical deletion.
  /// The Firestore SDK does not enqueue these online-only transactions offline.
  Future<void> publish(
    TypedFamilyMirrorScope scope,
    TypedFamilyMirrorChange change, {
    Future<bool> Function()? permitted,
  }) => _publishGroup(scope, [change], permitted: permitted);

  Future<void> publishBatch(
    TypedFamilyMirrorScope scope,
    List<TypedFamilyMirrorChange> changes, {
    required Future<bool> Function() permitted,
  }) {
    if (changes.isEmpty ||
        changes.length > TypedFamilyMirrorPublisher.batchSize ||
        changes.any((change) => change.deleted)) {
      throw ArgumentError('Only bounded upsert batches are supported');
    }
    return _publishGroup(scope, changes, permitted: permitted);
  }

  Future<void> _publishGroup(
    TypedFamilyMirrorScope scope,
    List<TypedFamilyMirrorChange> changes, {
    Future<bool> Function()? permitted,
  }) async {
    final List<Map<String, Object?>> records;
    try {
      records = [for (final change in changes) _encode(scope, change)];
    } on ArgumentError catch (_, stack) {
      Error.throwWithStackTrace(const TypedMirrorRecordRejected(), stack);
    } on FormatException catch (_, stack) {
      Error.throwWithStackTrace(const TypedMirrorRecordRejected(), stack);
    }
    Future<void> checkLocalScope() async {
      if ((permitted != null && !await permitted()) ||
          currentUid() != scope.ownerUid) {
        throw StateError(
          'Typed mirror publisher no longer has its local scope',
        );
      }
    }

    await checkLocalScope();
    final assignment = scope.executorAssignment;
    try {
      await firestore.runTransaction<void>((transaction) async {
        final account = await transaction.get(
          firestore.doc(familyMembershipPath(scope.ownerUid)),
        );
        final familyId = account.data()?['familyId'];
        if (familyId is! String || familyId.isEmpty || familyId.contains('/')) {
          throw StateError('Family membership is unavailable');
        }
        if (familyId != scope.familyId) {
          throw StateError('Family publication destination changed');
        }
        final control = familyPublicationGrant(
          firestore,
          familyId,
          scope.sourceId,
        );
        final grant = (await transaction.get(control)).data();
        DocumentReference<Map<String, dynamic>> destination(
          TypedFamilyMirrorChange change,
        ) => familyEntries(
          firestore,
          familyId,
          change.kind,
        ).doc(change.mirrorId ?? change.id);
        if (scope.deviceLease != null && grant?['deviceLease'] == null) {
          throw StateError('Device lease adoption is not confirmed');
        }
        if (grant?['deviceLease'] is String &&
            grant?['deviceLease'] != scope.deviceLease) {
          throw const TypedMirrorSourceSupersededException();
        }
        if (grant?['enabled'] != true ||
            grant?['phase'] == 'transferring' ||
            grant?['consentRevision'] != scope.consentRevision ||
            grant?['publisherEpoch'] != publisherEpoch) {
          throw StateError('Typed mirror publisher grant changed');
        }
        final activeAssignment = grant?['executorAssignment'] ?? 0;
        if (activeAssignment is! int || activeAssignment > (assignment ?? 0)) {
          throw StateError('Typed mirror executor changed');
        }
        // Check a pre-cutover tombstone in the transaction so a concurrent
        // create cannot turn an already-absent document into a missed delete.
        // Reset generations deliberately leave retired documents inaccessible
        // to client reads. The scoped delete proof authorizes the atomic
        // deletion without first reading a retired payload.
        final resetGeneration = grant?['previousSourceId'] is String;
        final first = changes.first;
        if (first.deleted &&
            !resetGeneration &&
            !(await transaction.get(destination(first))).exists) {
          await checkLocalScope();
          return;
        }
        await checkLocalScope();
        if (assignment != null && assignment > activeAssignment) {
          transaction.update(control, {
            'executorAssignment': assignment,
            if (grant?['deviceLease'] is String)
              'leaseCounter': (grant!['leaseCounter'] as int) + 1,
          });
        }
        final includeLease =
            grant?['deviceLease'] != null && scope.deviceLease != null;
        if (first.deleted) {
          final target = destination(first);
          final proof = firestore.doc(
            'families/$familyId/typedMirrorDeleteProofs/${scope.sourceId}',
          );
          transaction.set(proof, {
            'recordId': target.id,
            'kind': first.kind,
            'consentRevision': scope.consentRevision,
            'publisherEpoch': publisherEpoch,
            if (assignment != null) 'executorAssignment': assignment,
            if (includeLease) 'deviceLease': scope.deviceLease,
            'committedAt': FieldValue.serverTimestamp(),
          });
          transaction.delete(target);
        } else {
          for (var i = 0; i < changes.length; i++) {
            transaction.set(destination(changes[i]), {
              ...records[i],
              if (assignment != null) 'executorAssignment': assignment,
              if (includeLease) 'deviceLease': scope.deviceLease,
            });
          }
        }
      });
    } on FirebaseException catch (error, stack) {
      if (error.code != 'invalid-argument') rethrow;
      Error.throwWithStackTrace(const TypedMirrorRecordRejected(), stack);
    }
  }

  Map<String, Object?> _encode(
    TypedFamilyMirrorScope scope,
    TypedFamilyMirrorChange change,
  ) {
    final integration = familyMirrorIntegrations.firstWhere(
      (entry) => entry.kind == change.kind,
      orElse: () => throw ArgumentError.value(change.kind, 'kind'),
    );
    if (!_hexId.hasMatch(scope.sourceId) ||
        scope.ownerUid.isEmpty ||
        scope.ownerUid.contains('/') ||
        scope.consentRevision < 1 ||
        scope.consentRevision > _maxSafeInteger ||
        change.id.length > 42 ||
        !_entityId.hasMatch(change.id) ||
        change.id.split('_').length != integration.keys.length) {
      throw ArgumentError('Invalid typed mirror scope or entity key');
    }
    final payload = change.payload;
    if (payload != null) _validatePayload(integration, change.id, payload);
    return {
      'kind': change.kind,
      'id': change.id,
      'sourceId': scope.sourceId,
      'consentRevision': scope.consentRevision,
      'publisherEpoch': publisherEpoch,
      'deleted': change.deleted,
      if (payload != null && mirrorKindUsesChangeToken(change.kind))
        'changeToken': change.token,
      if (change.kind == 'meals' && payload != null)
        'sortKey': familyMealHistorySortKey(change.id, payload),
      if (change.kind == 'ingredients' && payload != null)
        'ingredientSearchPrefixes': ingredientSearchPrefixes(payload),
      'payload': payload == null ? null : Map<String, Object?>.of(payload),
    };
  }

  void _validatePayload(
    FamilyMirrorIntegration integration,
    String id,
    Map<String, dynamic> payload,
  ) {
    final meal = integration.kind == 'meals';
    final columns = {
      ...integration.columns.where(
        (column) =>
            !meal || column != 'planned_day' || payload.containsKey(column),
      ),
      if (meal && payload.containsKey('add_on_progress')) 'add_on_progress',
      if (meal && payload.containsKey('treatment_surplus')) 'treatment_surplus',
    };
    if (payload.length != columns.length ||
        !columns.containsAll(payload.keys) ||
        integration.keys.any((key) => payload[key] is! int) ||
        integration.keys.map((key) => payload[key]).join('_') != id ||
        payload.values.any((value) => !_validScalar(value)) ||
        utf8.encode(jsonEncode(payload)).length > 65536) {
      throw ArgumentError('Invalid typed mirror payload');
    }
    if (meal &&
        payload.containsKey('treatment_surplus') &&
        payload['treatment_surplus'] != 1) {
      throw ArgumentError('Invalid treatment surplus flag');
    }
    if (meal && payload.containsKey('add_on_progress')) {
      _validateAddOnProgress(payload['status'], payload['add_on_progress']);
    }
  }

  bool _validScalar(Object? value) =>
      value == null ||
      (value is String && value.length <= 32000) ||
      (value is num &&
          value.isFinite &&
          value >= -_maxSafeInteger &&
          value <= _maxSafeInteger);

  void _validateAddOnProgress(Object? status, Object? value) {
    if (value is! String ||
        value.length > 256 ||
        !['eating-extra', 'waiting-for-bolus'].contains(status)) {
      throw ArgumentError('Invalid add-on progress');
    }
    final fields = jsonDecode(value);
    if (fields is! Map ||
        fields.length != 4 ||
        fields['originalStatus'] is! String ||
        !_mealStatus.hasMatch(fields['originalStatus'] as String) ||
        ![0, 1].contains(fields['awaitingBolus']) ||
        ![0, 1].contains(fields['bolusBeforeExtra']) ||
        !fields.containsKey('additionalServing') ||
        ![null, 0, 1].contains(fields['additionalServing'])) {
      throw ArgumentError('Invalid add-on progress');
    }
  }
}

class TypedMirrorSourceSupersededException implements Exception {
  const TypedMirrorSourceSupersededException();
}
