import 'package:diabeatthis/common/privacy/data_consent.dart';

/// A consent store where every consent has been given.
class GrantedDataConsentStore extends DataConsentStore {
  @override
  Future<bool> has(DataConsentScope scope) async => true;
}

/// For tests of AI behaviour that is not about consent.
final grantedDataConsentsOverride = dataConsentStoreProvider.overrideWithValue(
  GrantedDataConsentStore(),
);
