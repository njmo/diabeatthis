import 'package:diabeatthis/common/family_sync/typed_caregiver_operation_receiver.dart';
import 'package:diabeatthis/core/drift/family_sync/typed_family_mirror_store.dart';

final class TestCaregiverBindFailure implements Exception {}

final class TestCaregiverOperationInbox implements CaregiverDomainOperationInbox {
  final _operations = <String, CaregiverDomainOperation>{};
  final unauthorized = <String>{};
  final authorized = <String>[];
  final bound = <String, int>{};
  final rejected = <String>{};
  bool failBind = false;

  void add(CaregiverDomainOperation operation) =>
      _operations[operation.operationId] = operation;

  @override
  Stream<CaregiverDomainOperation> pending(TypedFamilyMirrorScope scope) =>
      Stream.fromIterable([
        for (final operation in _operations.values)
          if (!bound.containsKey(operation.operationId) &&
              !rejected.contains(operation.operationId))
            operation,
      ]);

  @override
  Future<CaregiverDomainOperation?> authorize(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
  ) async {
    final operationId = operation.operationId;
    authorized.add(operationId);
    return unauthorized.contains(operationId) ? null : _operations[operationId];
  }

  @override
  Future<void> reject(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
  ) async {
    rejected.add(operation.operationId);
  }

  @override
  Future<void> bind(
    TypedFamilyMirrorScope scope,
    CaregiverDomainOperation operation,
    int id,
  ) async {
    if (failBind) throw TestCaregiverBindFailure();
    bound[operation.operationId] = id;
  }
}
