import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/google_authentication_providers.dart';
import '../l10n/language.dart';
import '../widgets/application_backdrop.dart';
import 'data_consent.dart';

/// Raise when the notice text changes in substance, so everyone accepts again.
const currentMedicalDisclaimerVersion = 1;

String _versionKey(String subject) => 'medical_disclaimer_${subject}_version';
String _timeKey(String subject) => 'medical_disclaimer_${subject}_accepted_at';
const _localClaimKey = 'medical_disclaimer_local_claimed_by';

/// Each person confirms the notice: acceptance is kept per account ("local"
/// before sign-in). The first account to sign in on this phone takes over
/// the acceptance given before sign-in; any other account confirms again.
final medicalDisclaimerAcceptedProvider = FutureProvider<bool>((ref) async {
  final uid = ref.watch(googleAccountProvider).asData?.value?.uid;
  final subject = uid ?? localConsentSubject;
  final prefs = await SharedPreferences.getInstance();
  bool accepted(String who) =>
      (prefs.getInt(_versionKey(who)) ?? 0) >= currentMedicalDisclaimerVersion;
  if (accepted(subject)) return true;
  if (uid != null &&
      accepted(localConsentSubject) &&
      (prefs.getString(_localClaimKey) ?? uid) == uid) {
    await prefs.setInt(
      _versionKey(uid),
      prefs.getInt(_versionKey(localConsentSubject))!,
    );
    await prefs.setInt(
      _timeKey(uid),
      prefs.getInt(_timeKey(localConsentSubject)) ??
          clock.now().millisecondsSinceEpoch,
    );
    await prefs.setString(_localClaimKey, uid);
    consentRecordChanges.add(null);
    return true;
  }
  return false;
});

Future<void> acceptMedicalDisclaimer(String subject) async {
  final prefs = await SharedPreferences.getInstance();
  if (!await prefs.setInt(
        _timeKey(subject),
        clock.now().millisecondsSinceEpoch,
      ) ||
      !await prefs.setInt(
        _versionKey(subject),
        currentMedicalDisclaimerVersion,
      )) {
    throw StateError('Notice acceptance could not be saved');
  }
  if (subject != localConsentSubject) {
    await prefs.setString(_localClaimKey, subject);
  }
  consentRecordChanges.add(null);
}

/// When [subject] accepted the notice, for the account record.
Future<ConsentHistory?> medicalNoticeHistory(String subject) async {
  final prefs = await SharedPreferences.getInstance();
  final version = prefs.getInt(_versionKey(subject));
  final time = prefs.getInt(_timeKey(subject));
  if (version == null || time == null) return null;
  return ConsentHistory(
    version: version,
    grantedAt: DateTime.fromMillisecondsSinceEpoch(time),
  );
}

/// Covers the app until the user accepts that it is not a medical device.
/// The app stays mounted underneath, so startup work is not delayed.
class MedicalDisclaimerGate extends ConsumerWidget {
  const MedicalDisclaimerGate({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accepted = ref.watch(medicalDisclaimerAcceptedProvider);
    if (accepted.asData?.value != false) return child;
    return Stack(
      children: [
        ExcludeSemantics(child: child),
        Positioned.fill(
          // Screens are transparent in the app theme: paint an opaque backdrop.
          child: ApplicationBackdrop(
            child: MedicalDisclaimerScreen(
              onAccepted: () async {
                await acceptMedicalDisclaimer(
                  ref.read(googleAccountProvider).asData?.value?.uid ??
                      localConsentSubject,
                );
                ref.invalidate(medicalDisclaimerAcceptedProvider);
              },
            ),
          ),
        ),
      ],
    );
  }
}

class MedicalDisclaimerScreen extends StatefulWidget {
  const MedicalDisclaimerScreen({super.key, required this.onAccepted});
  final Future<void> Function() onAccepted;

  @override
  State<MedicalDisclaimerScreen> createState() =>
      _MedicalDisclaimerScreenState();
}

class _MedicalDisclaimerScreenState extends State<MedicalDisclaimerScreen> {
  bool checked = false;
  bool saving = false;

  @override
  Widget build(BuildContext context) {
    final lang = context.lang;
    final theme = Theme.of(context);
    Widget point(IconData icon, String lead, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  lead,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(text, style: theme.textTheme.bodyMedium),
              ],
            ),
          ),
        ],
      ),
    );
    return Scaffold(
      key: const ValueKey('medical-disclaimer'),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(
                    Icons.medical_information_outlined,
                    size: 40,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    lang.medicalDisclaimerTitle,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 20),
                  point(
                    Icons.event_note_outlined,
                    lang.medicalDisclaimerPurposeLead,
                    lang.medicalDisclaimerPurposeBody,
                  ),
                  point(
                    Icons.lightbulb_outline,
                    lang.medicalDisclaimerAdviceLead,
                    lang.medicalDisclaimerAdviceBody,
                  ),
                  point(
                    Icons.fact_check_outlined,
                    lang.medicalDisclaimerDataLead,
                    lang.medicalDisclaimerDataBody,
                  ),
                  point(
                    Icons.local_hospital_outlined,
                    lang.medicalDisclaimerEmergencyLead,
                    lang.medicalDisclaimerEmergencyBody,
                  ),
                  const SizedBox(height: 4),
                  CheckboxListTile(
                    key: const ValueKey('medical-disclaimer-checkbox'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: checked,
                    onChanged: saving
                        ? null
                        : (value) => setState(() => checked = value ?? false),
                    title: Text(
                      lang.medicalDisclaimerCheckbox,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const ValueKey('medical-disclaimer-accept'),
                    onPressed: checked && !saving
                        ? () async {
                            setState(() => saving = true);
                            try {
                              await widget.onAccepted();
                            } finally {
                              if (mounted) setState(() => saving = false);
                            }
                          }
                        : null,
                    child: Text(lang.medicalDisclaimerAccept),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
