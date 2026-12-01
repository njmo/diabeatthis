import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

import '../../../common/l10n/language.dart';
import '../../../common/meal_advisor/meal_decision_answer.dart';
import '../../../common/meal_advisor/presentation/meal_decision_options.dart';
import '../domain/family_request.dart';
import '../domain/family_request_database.dart';

/// Response editor for a request addressed to this caregiver.
class MealDecisionRequestResponse extends HookWidget {
  const MealDecisionRequestResponse({
    super.key,
    required this.address,
    required this.database,
  });

  final FamilyRequestAddress address;
  final FamilyRequestDatabase database;

  @override
  Widget build(BuildContext context) {
    final answer = useState(MealDecisionAnswer.insulinAndEat);
    final minutes = useTextEditingController();
    final message = useTextEditingController();
    final form = useMemoized(GlobalKey<FormState>.new);
    final busy = useState(false);
    final failed = useState(false);
    final lang = context.lang;

    Future<void> submit({required bool reject}) async {
      if (busy.value || (!reject && !form.currentState!.validate())) return;
      busy.value = true;
      failed.value = false;
      try {
        if (reject) {
          await database.rejectDecision(address);
        } else {
          await database.answerDecision(
            address,
            MealDecisionRequestResult(
              answer: answer.value,
              message: message.text,
              minutes: int.tryParse(minutes.text),
            ),
          );
        }
      } catch (_) {
        if (context.mounted) failed.value = true;
      } finally {
        if (context.mounted) busy.value = false;
      }
    }

    return Form(
      key: form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 12),
          IgnorePointer(
            ignoring: busy.value,
            child: MealDecisionOptions(
              value: answer.value,
              onChanged: (value) => answer.value = value,
            ),
          ),
          if (answer.value.requiresMinutes)
            TextFormField(
              controller: minutes,
              enabled: !busy.value,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: lang.mealDecisionRemoteMinutes,
              ),
              validator: (value) {
                final number = int.tryParse(value?.trim() ?? '');
                return number != null && number >= 1 && number <= 180
                    ? null
                    : lang.mealDecisionRemoteMinutes;
              },
            ),
          TextFormField(
            controller: message,
            enabled: !busy.value,
            maxLength: 240,
            decoration: InputDecoration(
              labelText: lang.mealDecisionRemoteMessage,
            ),
          ),
          if (failed.value) Text(lang.mealDecisionRemoteFailed),
          FilledButton(
            onPressed: busy.value ? null : () => submit(reject: false),
            child: Text(lang.mealDecisionRemoteSend),
          ),
          TextButton(
            onPressed: busy.value ? null : () => submit(reject: true),
            child: Text(lang.mealDecisionNotificationDecline),
          ),
        ],
      ),
    );
  }
}
