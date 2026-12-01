import 'package:flutter/material.dart';

import '../../../common/l10n/language.dart';
import '../../family_chat/domain/family_treatment_carbs.dart';
import '../../family_chat/presentation/family_treatment_text.dart';
import '../../family_chat/presentation/models/family_chat_message_view_model.dart';
import '../../low_treatment/presentation/widgets/quick_low_treatment_selection.dart';
import '../../low_treatment/presentation/widgets/quick_low_treatment_tile.dart';
import 'family_request_form.dart';

/// A read-only product snapshot. Quantity is chosen by the caregiver.
class FamilyChatFoodChoice {
  const FamilyChatFoodChoice({
    required this.name,
    required this.unit,
    required this.carbsPerUnit,
    this.initialAmount,
    this.gramsPerUnit,
    this.iconAssetPath,
    this.quickShortcut = false,
    this.ingredientMirrorId,
  });
  final String name;
  final String unit;
  final double carbsPerUnit;
  final double? initialAmount;
  final double? gramsPerUnit;
  final String? iconAssetPath;
  final bool quickShortcut;
  final String? ingredientMirrorId;
}

Future<FamilyChatLowTreatmentViewModel?> showTreatmentRequestForm(
  BuildContext context, {
  required List<FamilyChatFoodChoice> foods,
  Future<List<FamilyChatFoodChoice>?> Function()? onEdit,
  Future<FamilyChatFoodChoice?> Function(BuildContext)? pickIngredient,
}) => showFamilyRequestForm(
  context,
  builder: (_) => _LowTreatmentRequestEditor(
    foods: foods,
    onEdit: onEdit,
    pickIngredient: pickIngredient,
  ),
);

class _LowTreatmentRequestEditor extends StatefulWidget {
  const _LowTreatmentRequestEditor({
    required this.foods,
    this.pickIngredient,
    this.onEdit,
  });
  final List<FamilyChatFoodChoice> foods;
  final Future<FamilyChatFoodChoice?> Function(BuildContext)? pickIngredient;
  final Future<List<FamilyChatFoodChoice>?> Function()? onEdit;
  @override
  State<_LowTreatmentRequestEditor> createState() =>
      _LowTreatmentRequestEditorState();
}

class _LowTreatmentRequestEditorState
    extends State<_LowTreatmentRequestEditor> {
  final _form = GlobalKey<FormState>();
  final _product = TextEditingController();
  final _quantity = TextEditingController(text: '1');
  final _pieceWeight = TextEditingController();
  final _carbs = TextEditingController();
  FamilyChatFoodChoice? _selected;
  bool _picking = false;
  late List<FamilyChatFoodChoice> _foods;

  @override
  void initState() {
    super.initState();
    _foods = widget.foods;
    final first = _foods
        .where((food) => food.quickShortcut && food.carbsPerUnit > 0)
        .firstOrNull;
    if (first != null) _applyFood(first);
  }

  bool get _needsPieceWeight => _selected?.unit == 'g';

  double? get _gramsPerPiece => _needsPieceWeight
      ? double.tryParse(_pieceWeight.text.trim().replaceAll(',', '.'))
      : _selected?.gramsPerUnit;

  double? get _carbsPerPiece {
    final selected = _selected;
    if (selected == null) return null;
    final weight = _gramsPerPiece;
    return _needsPieceWeight
        ? weight == null || !weight.isFinite || weight <= 0
              ? null
              : weight * selected.carbsPerUnit
        : selected.carbsPerUnit;
  }

  void _select(FamilyChatFoodChoice food) {
    if (!food.carbsPerUnit.isFinite || food.carbsPerUnit <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.lang.familyChatFoodCarbsMissing)),
      );
      return;
    }
    setState(() => _applyFood(food));
  }

  void _applyFood(FamilyChatFoodChoice food) {
    _selected = food;
    _product.text = food.name;
    _quantity.text = _needsPieceWeight
        ? '1'
        : food.initialAmount?.toString() ?? '';
    _pieceWeight.text = _needsPieceWeight
        ? food.gramsPerUnit?.toString() ?? ''
        : '';
    _recalculate();
  }

  void _clearFood() => setState(() {
    _selected = null;
    _product.clear();
    _quantity.text = '1';
    _pieceWeight.clear();
    _carbs.clear();
  });

  void _recalculate() {
    if (_selected == null) return;
    final quantity = double.tryParse(
      _quantity.text.trim().replaceAll(',', '.'),
    );
    if (quantity == null || !quantity.isFinite || quantity <= 0) {
      _carbs.clear();
      return;
    }
    final perPiece = _carbsPerPiece;
    final exact = perPiece == null ? null : quantity * perPiece;
    if (exact == null || !exact.isFinite || exact <= 0 || exact > 10000) {
      _carbs.clear();
      return;
    }
    final nutrition = familyTreatmentNutritionCarbs(exact);
    final displayed = nutrition
        .toStringAsFixed(6)
        .replaceFirst(RegExp(r'0{1,4}$'), '');
    _carbs.text = displayed.replaceAll('.', ',');
  }

  Future<void> _pick() async {
    setState(() => _picking = true);
    try {
      final food = await widget.pickIngredient!(context);
      if (mounted && food != null) _select(food);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.lang.familyChatPickIngredientFailed)),
        );
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  double? get _grams =>
      double.tryParse(_carbs.text.trim().replaceAll(',', '.'));

  @override
  void dispose() {
    _product.dispose();
    _quantity.dispose();
    _pieceWeight.dispose();
    _carbs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      16,
      0,
      16,
      MediaQuery.viewInsetsOf(context).bottom + 16,
    ),
    child: SafeArea(
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FamilyRequestFormHeader(
                title: context.lang.familyChatLowTreatmentTitle,
                icon: Icons.cookie_outlined,
                subtitle: context.lang.familyChatLowTreatmentEditorSubtitle,
              ),
              if (_foods.isNotEmpty || widget.pickIngredient != null) ...[
                const SizedBox(height: 10),
                QuickLowTreatmentSelection(
                  enabled: !_picking,
                  actionLabel: _picking
                      ? context.lang.familyChatOpeningPicker
                      : context.lang.familyChatPickIngredientFromList,
                  actionIcon: Icons.search,
                  onAction: widget.pickIngredient == null ? null : _pick,
                  onEdit: widget.onEdit == null
                      ? null
                      : () async {
                          final foods = await widget.onEdit!();
                          if (mounted && foods != null) {
                            setState(() => _foods = foods);
                          }
                        },
                  choices: [
                    for (final food in _foods)
                      QuickLowTreatmentTile(
                        name: food.name,
                        iconAssetPath: food.iconAssetPath,
                        selected: identical(food, _selected),
                        onTap: _picking ? null : () => _select(food),
                      ),
                  ],
                  selected: _selected?.quickShortcut != true
                      ? null
                      : QuickLowTreatmentAmount(
                          name: _selected!.name,
                          iconAssetPath: _selected!.iconAssetPath,
                          unit: familyTreatmentUnitLabel(
                            _selected!.unit,
                            context.lang,
                          ),
                          quantity: double.parse(_quantity.text),
                          onClear: _clearFood,
                          onChanged: (value) => setState(() {
                            _quantity.text = value.toString();
                            _recalculate();
                          }),
                        ),
                ),
              ],
              const SizedBox(height: 10),
              if (_selected?.quickShortcut != true)
                TextFormField(
                  controller: _product,
                  readOnly: _selected != null,
                  maxLength: 60,
                  decoration: InputDecoration(
                    labelText: context.lang.familyChatProductLabel,
                    hintText: context.lang.familyChatProductHint,
                    counterText: '',
                    suffixIcon: _selected == null
                        ? null
                        : IconButton(
                            tooltip: context
                                .lang
                                .familyChatTypeProductManuallyTooltip,
                            icon: const Icon(Icons.close),
                            onPressed: _clearFood,
                          ),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? context.lang.familyChatProductRequired
                      : null,
                ),
              const SizedBox(height: 12),
              if (_needsPieceWeight) ...[
                TextFormField(
                  controller: _pieceWeight,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: context.lang.familyChatPieceWeightGrams,
                  ),
                  onChanged: (_) => setState(_recalculate),
                  validator: (_) {
                    final weight = _gramsPerPiece;
                    final quantity = double.tryParse(
                      _quantity.text.replaceAll(',', '.'),
                    );
                    final total = weight == null || quantity == null
                        ? null
                        : weight * quantity;
                    return weight == null ||
                            !weight.isFinite ||
                            weight <= 0 ||
                            (total != null && (total < .001 || total > 10000))
                        ? context.lang.familyChatPositiveNumberRequired
                        : null;
                  },
                ),
                const SizedBox(height: 12),
              ],
              Row(
                children: [
                  if (_selected?.quickShortcut != true)
                    Expanded(
                      child: TextFormField(
                        controller: _quantity,
                        onChanged: (_) => setState(_recalculate),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration(
                          labelText: _selected == null
                              ? context.lang.familyChatPortionCountLabel
                              : context.lang.familyChatQuantityWithUnitLabel(
                                  familyTreatmentUnitLabel(
                                    _needsPieceWeight
                                        ? 'piece'
                                        : _selected!.unit,
                                    context.lang,
                                  ),
                                ),
                        ),
                        validator: (value) {
                          final count = double.tryParse(
                            (value?.trim() ?? '').replaceAll(',', '.'),
                          );
                          return count == null || !count.isFinite || count <= 0
                              ? context.lang.familyChatPositiveNumberRequired
                              : null;
                        },
                      ),
                    ),
                  if (_selected?.quickShortcut != true)
                    const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _carbs,
                      readOnly: _selected != null,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: context.lang.familyChatCarbsLabel,
                        suffixText: 'g',
                      ),
                      validator: (_) {
                        final value = _grams;
                        if (value == null || !value.isFinite || value < .5) {
                          return context.lang.familyChatCarbsMinimumValidation;
                        }
                        if (value > 10000) {
                          return context.lang.familyChatCarbsLimitExceeded;
                        }
                        if (_selected == null &&
                            value != familyTreatmentNutritionCarbs(value)) {
                          return context.lang.familyChatCarbsMaxDecimals;
                        }
                        return null;
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_grams != null &&
                  _grams!.isFinite &&
                  _grams! >= .5 &&
                  _grams! <= 10000)
                Text(
                  context.lang.familyChatTreatmentRecordedNote(
                    familyTreatmentRecordedCarbs(_grams!),
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              Text(
                context.lang.familyChatTreatmentValid30Minutes,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                icon: const Icon(Icons.send_outlined),
                label: Text(context.lang.familyChatSendTreatmentRequest),
                onPressed: () {
                  if (!_form.currentState!.validate()) return;
                  Navigator.pop(
                    context,
                    FamilyChatLowTreatmentViewModel(
                      _product.text.trim(),
                      double.parse(_quantity.text.trim().replaceAll(',', '.')),
                      familyTreatmentNutritionCarbs(_grams!),
                      unit: _needsPieceWeight
                          ? 'piece'
                          : _selected?.unit ?? 'portion',
                      gramsPerUnit: _gramsPerPiece,
                      sourceCarbsPerUnit: _carbsPerPiece,
                      ingredientMirrorId: _selected?.ingredientMirrorId,
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
