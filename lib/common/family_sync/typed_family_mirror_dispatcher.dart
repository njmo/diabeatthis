import '../../core/drift/family_sync/typed_family_mirror_store.dart';

abstract interface class TypedFamilyMirrorUiPublisher {
  /// Check [permitted] immediately before each remote dispatch.
  Future<void> flush(
    TypedFamilyMirrorScope scope, {
    required Future<bool> Function() permitted,
  });

  void pause();
}
