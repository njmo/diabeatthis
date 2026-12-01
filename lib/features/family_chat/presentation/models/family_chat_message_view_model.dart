import 'package:flutter/material.dart';

import '../../../../common/l10n/language.dart';
import '../../../family_request/domain/family_request.dart';
import '../../domain/family_treatment_authorization.dart';
import '../../domain/family_treatment_carbs.dart';
import '../family_treatment_text.dart';

enum FamilyChatDeliveryState { pending, sent, delivered, read, failed }

class FamilyChatMessageViewModel {
  FamilyChatMessageViewModel(
    this.text, {
    required this.mine,
    this.sender = '',
    this.answers = const [],
    this.isQuestion = false,
    this.lowTreatment,
    this.delivery = FamilyChatDeliveryState.sent,
    required this.createdAt,
    this.id,
    this.wasRead = false,
    this.treatmentComplete = false,
    this.authorization,
    this.sendOutcomeUnknown = false,
    this.redactedOutcome = false,
    this.treatmentSnapshot,
    this.familyRequest,
  });
  final String? id;
  final FamilyRequestAddress? familyRequest;
  final bool wasRead;
  final bool treatmentComplete;
  final FamilyTreatmentAuthorization? authorization;
  final bool sendOutcomeUnknown;
  final bool redactedOutcome;

  /// Set only for kind `lowTreatment` rows. The body is rendered from this
  /// snapshot in the viewer locale once validated; the stored text (canonical
  /// backend body) is left untouched and remains the fallback.
  final Map? treatmentSnapshot;
  final String text;
  final bool mine;
  final String sender;
  final List<String> answers;
  final bool isQuestion;
  final FamilyChatLowTreatmentViewModel? lowTreatment;
  final DateTime createdAt;
  final FamilyChatDeliveryState delivery;
  List<FamilyChatReceiptViewModel>? groupReceipts;
  String? reply;
  bool? selectedReply;
  IconData? treatmentReplyIcon;
  ({String text, Object? treatment, DateTime sentAt})? replyContext;
}

class FamilyChatReceiptViewModel {
  const FamilyChatReceiptViewModel(
    this.name,
    this.state, {
    required this.isChild,
    this.readAt,
  });
  final String name;
  final bool isChild;
  final FamilyChatDeliveryState state;
  final DateTime? readAt;
}

class FamilyChatLowTreatmentViewModel {
  const FamilyChatLowTreatmentViewModel(
    this.product,
    this.quantity,
    this.carbs, {
    this.unit = 'piece',
    this.gramsPerUnit,
    this.validUntil,
    this.sourceCarbsPerUnit,
    this.ingredientMirrorId,
  });
  final String product;
  final double quantity;
  final double carbs;
  final String unit;
  final double? gramsPerUnit;
  final int? validUntil;
  final double? sourceCarbsPerUnit;
  final String? ingredientMirrorId;
  int get deliveryCarbs =>
      carbs >= .5 ? familyTreatmentRecordedCarbs(carbs) : 0;
  Map<String, Object?> snapshot(int serverNow) {
    final mass = gramsPerUnit;
    final perUnit = sourceCarbsPerUnit ?? carbs / quantity;
    return {
      'foodName': product,
      'quantity': quantity,
      'unit': mass == null
          ? 'portion'
          : ['g', 'ml'].contains(unit)
          ? unit
          : 'piece',
      'gramsPerUnit': mass,
      'carbsPer100g': mass == null ? null : perUnit * 100 / mass,
      'carbsPerUnit': perUnit,
      'validUntil': serverNow + const Duration(minutes: 30).inMilliseconds,
    };
  }

  factory FamilyChatLowTreatmentViewModel.fromSnapshot(Map value) =>
      FamilyChatLowTreatmentViewModel(
        value['foodName'] as String,
        (value['quantity'] as num).toDouble(),
        (value['carbs'] as num?)?.toDouble() ??
            (value['quantity'] as num).toDouble() *
                (value['unit'] == 'portion'
                    ? (value['carbsPerUnit'] as num).toDouble()
                    : (value['gramsPerUnit'] as num).toDouble() *
                          (value['carbsPer100g'] as num).toDouble() /
                          100),
        unit: value['unit'] as String,
        gramsPerUnit: (value['gramsPerUnit'] as num?)?.toDouble(),
        sourceCarbsPerUnit: (value['carbsPerUnit'] as num?)?.toDouble(),
        validUntil: value['validUntil'] as int,
      );
  String textFor(AppLocalizations lang) => familyTreatmentText(
    lang,
    product: product,
    quantity: quantity,
    unit: unit,
    carbs: carbs,
  );
}
