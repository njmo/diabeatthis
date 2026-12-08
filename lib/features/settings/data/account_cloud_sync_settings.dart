import '../../../core/data_sources/config/data_source_config.dart';

/// Portable setup preferences only. Credentials and write permissions are
/// deliberately absent. Apply the result as a wizard draft, not live settings.
class AccountCloudSyncSettings {
  const AccountCloudSyncSettings({
    required this.nightscoutUrl,
    required this.config,
  });

  final String? nightscoutUrl;
  final DataSourceConfig config;

  static final _origin = RegExp(r'^https://[A-Za-z0-9.-]+(?::[0-9]{1,5})?/?$');

  /// Never publish a URL containing user info, query, fragment or a path that
  /// might embed credentials. Nonstandard URLs remain local.
  static String? portableUrl(String? raw) {
    final value = raw?.trim();
    if (value == null || value.length > 512 || !_origin.hasMatch(value))
      return null;
    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty || uri.port > 65535 || uri.port == 0)
      return null;
    return value.endsWith('/') ? value.substring(0, value.length - 1) : value;
  }

  factory AccountCloudSyncSettings.fromFirestore(Map<String, dynamic> data) {
    const keys = {
      'schemaVersion',
      'nightscoutUrl',
      'bgSource',
      'treatmentsSource',
      'pumpStatusSource',
      'historySource',
      'mirrorToLocal',
    };
    T parse<T>(Iterable<T> values, String Function(T) encode, String key) =>
        values.firstWhere(
          (value) => encode(value) == data[key],
          orElse: () =>
              throw const FormatException('Invalid source preference'),
        );
    final url = data['nightscoutUrl'];
    if (data.length != keys.length ||
        !data.keys.every(keys.contains) ||
        data['schemaVersion'] != 1 ||
        data['schemaVersion'] is! int ||
        (url != null && (url is! String || portableUrl(url) != url)) ||
        data['mirrorToLocal'] is! bool) {
      throw const FormatException('Invalid synchronization settings');
    }
    return AccountCloudSyncSettings(
      nightscoutUrl: url as String?,
      config: DataSourceConfig(
        bgSource: parse(BgSource.values, (v) => v.storageValue, 'bgSource'),
        treatmentsSource: parse(
          TreatmentsSource.values,
          (v) => v.storageValue,
          'treatmentsSource',
        ),
        pumpStatusSource: parse(
          PumpStatusSource.values,
          (v) => v.storageValue,
          'pumpStatusSource',
        ),
        historySource: parse(
          HistorySource.values,
          (v) => v.storageValue,
          'historySource',
        ),
        mirrorToLocal: data['mirrorToLocal'] as bool,
      ),
    );
  }

  Map<String, dynamic> toFirestore() => {
    'schemaVersion': 1,
    'nightscoutUrl': portableUrl(nightscoutUrl),
    'bgSource': config.bgSource.storageValue,
    'treatmentsSource': config.treatmentsSource.storageValue,
    'pumpStatusSource': config.pumpStatusSource.storageValue,
    'historySource': config.historySource.storageValue,
    'mirrorToLocal': config.mirrorToLocal,
  };
}
