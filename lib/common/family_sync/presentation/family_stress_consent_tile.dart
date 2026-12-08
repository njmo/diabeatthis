import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/language.dart';
import '../family_stress_consent.dart';

class FamilyStressConsentTile extends ConsumerStatefulWidget {
  const FamilyStressConsentTile({super.key, required this.uid});
  final String uid;

  @override
  ConsumerState<FamilyStressConsentTile> createState() =>
      _FamilyStressConsentTileState();
}

class _FamilyStressConsentTileState
    extends ConsumerState<FamilyStressConsentTile> {
  ({String familyId, String sourceId, String ownerUid, bool enabled})? state;
  bool busy = true;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(load);
  }

  Future<void> load() async {
    if (!mounted) return;
    setState(() {
      busy = true;
      failed = false;
      state = null;
    });
    try {
      final service = ref.read(familyStressConsentProvider);
      final value = await service?.read(widget.uid);
      if (!mounted) return;
      setState(() => state = value?.ownerUid == widget.uid ? value : null);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> change(bool enabled) async {
    final current = state;
    if (busy || current == null) return;
    setState(() => busy = true);
    try {
      final service = ref.read(familyStressConsentProvider);
      if (service == null) throw StateError('Family unavailable');
      await service.write(
        widget.uid,
        familyId: current.familyId,
        sourceId: current.sourceId,
        enabled: enabled,
      );
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.lang.familySyncFailed)));
    } finally {
      if (mounted) await load();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (failed || (!busy && state == null))
      return ListTile(
        title: Text(context.lang.familyStressShareTitle),
        subtitle: Text(context.lang.familySyncFailed),
        trailing: IconButton(onPressed: load, icon: const Icon(Icons.refresh)),
      );
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(context.lang.familyStressShareTitle),
      subtitle: Text(context.lang.familyStressShareDescription),
      value: state?.enabled ?? false,
      onChanged: busy || state == null ? null : change,
    );
  }
}
