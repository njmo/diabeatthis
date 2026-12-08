/// Only account preferences safe to transfer between devices belong here.
enum AccountCloudLanguage { system, pl, en }

enum AccountCloudTheme { system, light, dark }

class AccountCloudSettings {
  AccountCloudSettings({
    required this.language,
    required this.theme,
    required this.residenceCountry,
  }) {
    if (!isValidResidenceCountry(residenceCountry)) {
      throw ArgumentError('Invalid account residence country code');
    }
  }

  static const schemaVersion = 1;
  static const _keys = {
    'schemaVersion',
    'language',
    'theme',
    'residenceCountry',
  };

  final AccountCloudLanguage language;
  final AccountCloudTheme theme;
  final String? residenceCountry;

  /// A null explicit override means the device should use its system region.
  /// This validates the ISO alpha-2 *shape*, not membership in the registry.
  /// Never send a free-form country name or the resolved device region.
  static bool isValidResidenceCountry(Object? value) =>
      value == null ||
      (value is String &&
          value.length == 2 &&
          RegExp(r'^[A-Z]{2}$').hasMatch(value));

  factory AccountCloudSettings.fromFirestore(Map<String, dynamic> data) {
    if (data.length != _keys.length ||
        !data.keys.every(_keys.contains) ||
        data['schemaVersion'] is! int ||
        data['schemaVersion'] != schemaVersion ||
        !isValidResidenceCountry(data['residenceCountry'])) {
      throw const FormatException('Invalid account settings schema');
    }
    final language = AccountCloudLanguage.values
        .where((value) => value.name == data['language'])
        .firstOrNull;
    final theme = AccountCloudTheme.values
        .where((value) => value.name == data['theme'])
        .firstOrNull;
    if (language == null || theme == null) {
      throw const FormatException('Invalid account settings preference');
    }
    return AccountCloudSettings(
      language: language,
      theme: theme,
      residenceCountry: data['residenceCountry'] as String?,
    );
  }

  Map<String, dynamic> toFirestore() => {
    'schemaVersion': schemaVersion,
    'language': language.name,
    'theme': theme.name,
    'residenceCountry': residenceCountry,
  };
}
