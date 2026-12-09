import 'package:flutter/material.dart';

import '../../../common/l10n/language.dart';
import '../../family_chat/application/use_cases/confirm_family_treatment.dart';
import '../../family_chat/domain/family_treatment_carbs.dart';
import '../../family_chat/presentation/family_treatment_text.dart';
import '../../family_chat/presentation/models/family_chat_message_view_model.dart';
import 'family_request_form.dart';

final _openTreatmentSheets = <(String, String)>{};

Future<double?> showTreatmentAcceptanceSheet(
  BuildContext context, {
  required FamilyChatLowTreatmentViewModel request,
  Future<void> Function(double quantity)? confirm,
  Future<void> Function()? feelFine,
  bool Function()? isCurrent,
  String? unavailable,
  double? initialQuantity,
  bool quantityEditable = true,
  (String, String)? presentationKey,
}) async {
  if (presentationKey != null && !_openTreatmentSheets.add(presentationKey)) {
    return null;
  }
  try {
    return await showFamilyRequestForm<double>(
      context,
      requireExplicitClose: confirm != null,
      builder: (_) => _ConsumedQuantityEditor(
        request: request,
        confirm: confirm,
        feelFine: feelFine,
        isCurrent: isCurrent,
        unavailable: unavailable,
        initialQuantity: initialQuantity,
        quantityEditable: quantityEditable,
      ),
    );
  } finally {
    if (presentationKey != null) _openTreatmentSheets.remove(presentationKey);
  }
}

class _ConsumedQuantityEditor extends StatefulWidget {
  const _ConsumedQuantityEditor({
    required this.request,
    this.confirm,
    this.feelFine,
    this.isCurrent,
    this.unavailable,
    this.initialQuantity,
    required this.quantityEditable,
  });
  final FamilyChatLowTreatmentViewModel request;
  final Future<void> Function(double quantity)? confirm;
  final Future<void> Function()? feelFine;
  final bool Function()? isCurrent;
  final String? unavailable;
  final double? initialQuantity;
  final bool quantityEditable;
  @override
  State<_ConsumedQuantityEditor> createState() =>
      _ConsumedQuantityEditorState();
}

class _ConsumedQuantityEditorState extends State<_ConsumedQuantityEditor> {
  final _form = GlobalKey<FormState>();
  bool _saving = false;
  String? _error;

  Future<void> _reportFeelingFine() async {
    if (_saving || widget.isCurrent?.call() == false) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.feelFine!();
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = context.lang.familyChatEnqueueFailed;
      });
    }
  }

  Future<void> _submit() async {
    if (_saving || !_form.currentState!.validate()) return;
    final confirm = widget.confirm;
    final amount = _quantity!;
    if (confirm == null) {
      Navigator.pop(context, amount);
      return;
    }
    if (widget.isCurrent?.call() == false) {
      setState(() => _error = context.lang.familyChatTreatmentUnavailable);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await confirm(amount);
      if (mounted) Navigator.pop(context, amount);
    } on PatientTreatmentAuthorizationUnavailable {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = context.lang.familyChatTreatmentPatientSourceUnbound;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = context.lang.familyChatTreatmentSaveFailed;
        });
      }
    }
  }

  late final _amount = TextEditingController(
    text: (widget.initialQuantity ?? widget.request.quantity).toString(),
  );
  double? get _quantity =>
      double.tryParse(_amount.text.trim().replaceAll(',', '.'));
  double? get _nutrition {
    final quantity = _quantity;
    final source = widget.request;
    if (quantity == null ||
        !quantity.isFinite ||
        quantity <= 0 ||
        quantity > 10000) {
      return null;
    }
    final mass = source.gramsPerUnit == null
        ? null
        : quantity * source.gramsPerUnit!;
    if (mass != null && (!mass.isFinite || mass < .001 || mass > 10000)) {
      return null;
    }
    final raw =
        quantity *
        (source.sourceCarbsPerUnit ?? source.carbs / source.quantity);
    if (!raw.isFinite || raw <= 0 || raw > 10000) return null;
    final nutrition = familyTreatmentNutritionCarbs(raw);
    return nutrition >= .5 && nutrition <= 10000 ? nutrition : null;
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final nutrition = _nutrition;
    return PopScope(
      canPop: !_saving,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          MediaQuery.viewInsetsOf(context).bottom + 16,
        ),
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FamilyRequestFormHeader(
                  title: context.lang.familyChatConsumedQuantityTitle,
                  icon: Icons.cookie_outlined,
                  subtitle: widget.request.textFor(context.lang),
                  canClose: !_saving,
                ),
                if (widget.unavailable case final unavailable?)
                  Text(unavailable)
                else ...[
                  TextFormField(
                    key: const ValueKey('consumed-quantity'),
                    controller: _amount,
                    enabled: !_saving && widget.quantityEditable,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: context.lang.familyChatActuallyConsumedLabel(
                        familyTreatmentUnitLabel(
                          widget.request.unit,
                          context.lang,
                        ),
                      ),
                    ),
                    onChanged: (_) => setState(() {}),
                    validator: (_) => _nutrition == null
                        ? context.lang.familyChatInvalidConsumedQuantity
                        : null,
                  ),
                  const SizedBox(height: 10),
                  if (nutrition != null)
                    Text(
                      context.lang.familyChatConsumedNutritionSummary(
                        nutrition.toString().replaceAll('.', ','),
                        familyTreatmentRecordedCarbs(nutrition),
                      ),
                    ),
                  const SizedBox(height: 10),
                  Text(context.lang.familyChatConfirmAfterEatingNote),
                  const SizedBox(height: 12),
                  if (_error case final error?) Text(error),
                  FilledButton(
                    onPressed: _saving ? null : _submit,
                    child: Text(
                      _saving
                          ? context.lang.familyChatSavingTreatment
                          : context.lang.familyChatAteSaveThisAmount,
                    ),
                  ),
                  if (widget.feelFine != null)
                    TextButton(
                      onPressed: _saving ? null : _reportFeelingFine,
                      child: Text(
                        context.lang.familyChatTreatmentAnswerFeelsWell,
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
