import 'package:shared_preferences/shared_preferences.dart';

/// Kinds of confirmations kept in the consent history.
const consentEventKinds = ['family', 'backup', 'ai', 'icons', 'medicalNotice'];

enum ConsentAction { granted, withdrawn }

/// One confirmation or withdrawal: never changed once written, so the full
/// history can be shown on request (GDPR art. 7(1)).
class ConsentEvent {
  const ConsentEvent({
    required this.kind,
    required this.action,
    required this.version,
    required this.at,
    this.revision = 0,
  });

  final String kind;
  final ConsentAction action;
  final int version;
  final DateTime at;
  final int revision;

  /// Same on every device, so a retried upload names the same document.
  String get id {
    final legacyId = '$kind-${action.name}-${at.millisecondsSinceEpoch}';
    return revision == 0 ? legacyId : '$legacyId-$revision';
  }

  String encode() {
    final legacy = '$kind|${action.name}|$version|${at.millisecondsSinceEpoch}';
    return revision == 0 ? legacy : '$legacy|$revision';
  }

  /// New decisions advance the revision of the latest decision seen on this
  /// device. When devices decide independently at the same revision, a
  /// withdrawal takes precedence. Timestamps order legacy events.
  int compareTo(ConsentEvent other) {
    final byRevision = revision.compareTo(other.revision);
    if (byRevision != 0) return byRevision;
    if (revision > 0 && action != other.action) {
      return action == ConsentAction.withdrawn ? 1 : -1;
    }
    final byTime = at.compareTo(other.at);
    if (byTime != 0) return byTime;
    return action.index.compareTo(other.action.index);
  }

  static ConsentEvent? decode(String value) {
    final parts = value.split('|');
    if ((parts.length != 4 && parts.length != 5) ||
        !consentEventKinds.contains(parts[0])) {
      return null;
    }
    final action = ConsentAction.values.asNameMap()[parts[1]];
    final version = int.tryParse(parts[2]);
    final millis = int.tryParse(parts[3]);
    final revision = parts.length == 4 ? 0 : int.tryParse(parts[4]);
    if (action == null ||
        version == null ||
        millis == null ||
        revision == null ||
        revision < 0) {
      return null;
    }
    return ConsentEvent(
      kind: parts[0],
      action: action,
      version: version,
      at: DateTime.fromMillisecondsSinceEpoch(millis),
      revision: revision,
    );
  }
}

/// The confirmation history of each account on this phone.
class ConsentEventLog {
  ConsentEventLog([Future<SharedPreferences> Function()? preferences])
    : _preferences = preferences ?? SharedPreferences.getInstance;

  static final instance = ConsentEventLog();

  final Future<SharedPreferences> Function() _preferences;

  static String _key(String subject) => 'consent_events_$subject';

  Future<List<ConsentEvent>> read(String subject, {bool fresh = false}) async {
    final prefs = await _preferences();
    if (fresh) await prefs.reload();
    final events = [
      for (final value in prefs.getStringList(_key(subject)) ?? const [])
        ?ConsentEvent.decode(value),
    ]..sort((a, b) => a.at.compareTo(b.at));
    return events;
  }

  Future<void> add(String subject, ConsentEvent event) =>
      merge(subject, [event]);

  /// Adds the events not yet known; returns those that were new.
  Future<List<ConsentEvent>> merge(
    String subject,
    Iterable<ConsentEvent> events,
  ) async {
    final prefs = await _preferences();
    final stored = prefs.getStringList(_key(subject)) ?? const <String>[];
    final known = {for (final value in stored) ConsentEvent.decode(value)?.id};
    final added = [
      for (final event in events)
        if (known.add(event.id)) event,
    ];
    if (added.isEmpty) return added;
    final saved = await prefs.setStringList(_key(subject), [
      ...stored,
      for (final event in added) event.encode(),
    ]);
    if (!saved) throw StateError('Consent history could not be saved');
    return added;
  }
}

/// The newest event of [kind], or null.
ConsentEvent? latestConsentEvent(List<ConsentEvent> events, String kind) {
  ConsentEvent? latest;
  for (final event in events) {
    if (event.kind != kind) continue;
    if (latest == null || event.compareTo(latest) > 0) {
      latest = event;
    }
  }
  return latest;
}
