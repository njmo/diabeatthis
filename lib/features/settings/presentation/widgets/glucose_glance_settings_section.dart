import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../common/l10n/language.dart';
import '../../../caregiver/glance/glucose_apple_widget_registration.dart';
import '../../../caregiver/glance/glucose_activity_signal_lease.dart';
import '../../../caregiver/glance/glucose_glance_platform.dart';
import '../../../caregiver/glance/glucose_glance_runtime.dart';
import '../../../caregiver/glance/glucose_glance_scope.dart';
import '../../../caregiver/glance/glucose_glance_settings.dart';
import '../../../caregiver/glance/glucose_signal_publisher.dart';
import 'settings_section_card.dart';

class GlucoseGlanceSettingsSection extends StatefulWidget {
  const GlucoseGlanceSettingsSection({super.key, required this.caregiver});
  final bool caregiver;

  @override
  State<GlucoseGlanceSettingsSection> createState() =>
      _GlucoseGlanceSettingsSectionState();
}

class _GlucoseGlanceSettingsSectionState
    extends State<GlucoseGlanceSettingsSection> {
  bool? enabled;
  bool appleAvailable = false;
  bool appleActivityAvailable = false;
  bool appleActivityActive = false;
  bool appleBackgroundSupported = false;
  bool appleBackgroundEnabled = false;
  bool appleBackgroundRegistered = false;
  bool appleWatchBackgroundEnabled = false;
  bool busy = false;
  bool failed = false;
  bool revokePending = false;
  bool localEnableNeeded = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final apple =
        defaultTargetPlatform == TargetPlatform.iOS &&
        await const GlucoseGlancePlatform().available();
    final activityAvailable =
        apple && await const GlucoseGlancePlatform().liveActivityAvailable();
    final activityActive =
        apple && await const GlucoseGlancePlatform().liveActivityActive();
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final supportsBackground = apple && await appleWidgetBackgroundSupported();
    final scope = prefs.getString(glucoseGlanceScopeKey);
    final backgroundEnabled =
        supportsBackground &&
        scope != null &&
        prefs.getString(appleWidgetIntentKey) == scope;
    final expiry = backgroundEnabled
        ? await const GlucoseGlancePlatform().widgetCredentialExpiry(scope!)
        : null;
    final uid = Firebase.apps.isEmpty
        ? null
        : FirebaseAuth.instance.currentUser?.uid;
    bool? state;
    var pending = false;
    var needsLocalOptIn = false;
    if (uid != null) {
      pending =
          prefs.getBool(
            widget.caregiver
                ? 'glucose-glance-revoke-pending-$uid'
                : 'glucose-share-revoke-pending-$uid',
          ) ==
          true;
      if (widget.caregiver) {
        state = prefs.getString(glucoseGlanceScopeKey) != null;
      } else {
        try {
          final firestore = FirebaseFirestore.instance;
          final member = await readGlanceMembership(
            firestore,
            uid,
          ).timeout(const Duration(seconds: 8));
          if (member?.role == 'child') {
            final consent =
                (await firestore
                        .doc(
                          'families/${member!.familyId}/glucoseConsent/current',
                        )
                        .get(const GetOptions(source: Source.server))
                        .timeout(const Duration(seconds: 8)))
                    .data();
            state =
                !pending &&
                consent?['enabled'] == true &&
                consent?['epoch'] == member.epoch;
            needsLocalOptIn =
                state == true &&
                prefs.get(glucoseSignalConsentKey(uid)) != member.epoch;
          }
        } catch (_) {
          // Do not claim that an offline local preference represents server consent.
          state = pending ? false : null;
        }
      }
    }
    if (!mounted) return;
    setState(() {
      appleAvailable = apple;
      appleActivityAvailable = activityAvailable;
      appleActivityActive = activityActive;
      appleBackgroundSupported = supportsBackground;
      appleBackgroundEnabled = backgroundEnabled;
      appleWatchBackgroundEnabled =
          supportsBackground &&
          scope != null &&
          prefs.getString(appleWatchIntentKey) == scope &&
          prefs.getString(appleWatchFenceKey) == null;
      appleBackgroundRegistered =
          expiry != null && expiry > DateTime.now().millisecondsSinceEpoch;
      revokePending = pending;
      localEnableNeeded = needsLocalOptIn;
      enabled = state;
    });
  }

  Future<void> change(bool value) async {
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      if (widget.caregiver) {
        await setGlucoseGlanceEnabled(value);
      } else {
        await setGlucoseSignalSharing(value);
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      await load();
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> toggleActivity() async {
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      if (appleActivityActive) {
        await stopAppleGlucoseLiveActivity();
      } else {
        await startAppleGlucoseLiveActivity();
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      await load();
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> toggleBackground(bool value) async {
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      await setAppleWidgetBackground(value);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      await load();
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> toggleWatchBackground(bool value) async {
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      await setAppleWatchBackground(value);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      await load();
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            !(defaultTargetPlatform == TargetPlatform.iOS && appleAvailable))) {
      return const SizedBox.shrink();
    }
    final strings = context.lang;
    return SettingsSectionCard(
      icon: Icons.monitor_heart_outlined,
      title: strings.glucoseGlanceTitle,
      children: [
        SwitchListTile(
          value: enabled ?? false,
          onChanged: busy || enabled == null ? null : change,
          title: Text(
            widget.caregiver
                ? strings.glucoseGlanceCaregiver
                : strings.glucoseGlanceChild,
          ),
          subtitle: Text(
            widget.caregiver
                ? (appleAvailable
                      ? strings.glucoseGlanceAppleLocalDescription
                      : strings.glucoseGlanceCaregiverDescription)
                : strings.glucoseGlanceChildDescription,
          ),
        ),
        if (widget.caregiver && appleBackgroundSupported)
          SwitchListTile(
            value: appleBackgroundEnabled,
            onChanged: busy || (enabled != true && !appleBackgroundEnabled)
                ? null
                : toggleBackground,
            title: Text(strings.glucoseGlanceAppleBackgroundTitle),
            subtitle: Text(
              appleBackgroundEnabled && !appleBackgroundRegistered
                  ? strings.glucoseGlanceAppleBackgroundPending
                  : strings.glucoseGlanceAppleBackgroundDescription,
            ),
          ),
        if (widget.caregiver && appleBackgroundSupported)
          SwitchListTile(
            value: appleWatchBackgroundEnabled,
            onChanged: busy || (enabled != true && !appleWatchBackgroundEnabled)
                ? null
                : toggleWatchBackground,
            title: Text(strings.glucoseGlanceAppleWatchBackgroundTitle),
            subtitle: Text(
              strings.glucoseGlanceAppleWatchBackgroundDescription,
            ),
          ),
        if (widget.caregiver && (appleActivityAvailable || appleActivityActive))
          TextButton(
            onPressed: busy || (enabled != true && !appleActivityActive)
                ? null
                : toggleActivity,
            child: Text(
              appleActivityActive
                  ? strings.glucoseGlanceStopLiveActivity
                  : strings.glucoseGlanceStartLiveActivity,
            ),
          ),
        if (widget.caregiver &&
            appleActivityAvailable &&
            appleLiveActivitySignalClientEnabled)
          Text(
            strings.glucoseGlanceAppleActivitySignalDescription,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        if (localEnableNeeded && !widget.caregiver)
          TextButton(
            onPressed: busy ? null : () => change(true),
            child: Text(strings.glucoseGlanceEnableOnThisDevice),
          ),
        if (revokePending) Text(strings.glucoseGlanceRevokePending),
        if (failed) Text(strings.glucoseGlanceSettingsFailed),
      ],
    );
  }
}
