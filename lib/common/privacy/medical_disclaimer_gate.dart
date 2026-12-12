import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/language.dart';
import '../widgets/application_backdrop.dart';

/// Raise when the notice text changes in substance, so everyone accepts again.
const currentMedicalDisclaimerVersion = 1;
const _versionKey = 'medical_disclaimer_version';
const _timeKey = 'medical_disclaimer_accepted_at';

final medicalDisclaimerAcceptedProvider = FutureProvider<bool>((ref) async {
  final prefs = await SharedPreferences.getInstance();
  return (prefs.getInt(_versionKey) ?? 0) >= currentMedicalDisclaimerVersion;
});

Future<void> acceptMedicalDisclaimer() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setInt(_versionKey, currentMedicalDisclaimerVersion);
  await prefs.setInt(_timeKey, clock.now().millisecondsSinceEpoch);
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
                await acceptMedicalDisclaimer();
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
    Widget point(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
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
                    size: 48,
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
                  point(Icons.block_outlined, lang.medicalDisclaimerNotDevice),
                  point(Icons.vaccines_outlined, lang.medicalDisclaimerNoDoses),
                  point(Icons.fact_check_outlined, lang.medicalDisclaimerCheck),
                  point(
                    Icons.local_hospital_outlined,
                    lang.medicalDisclaimerEmergency,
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
