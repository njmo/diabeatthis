import 'package:flutter/material.dart';

import '../../application/use_cases/resolve_family_chat_replies.dart';
import '../../domain/family_treatment_authorization.dart';
import '../models/family_chat_message_view_model.dart';
import '../models/family_chat_treatment_answers.dart';

class BuildFamilyChatMessagesUseCase {
  const BuildFamilyChatMessagesUseCase();

  List<FamilyChatMessageViewModel> call(
    List<Map<String, dynamic>> rows, {
    required String uid,
    required Map<String, dynamic> config,
    required String Function(String) name,
    required String childUid,
    required bool group,
  }) {
    const resolve = ResolveFamilyChatReplies();
    final replies = resolve(rows);
    final questionStates = resolve.questionStates(rows, childUid: childUid);
    final rowsById = {
      for (final row in rows)
        if (row['id'] is String) row['id'] as String: row,
    };
    final messages = rows
        .where(
          (row) =>
              row['kind'] != 'lowTreatment' &&
              rowsById[row['replyTo']]?['kind'] != 'lowTreatment',
        )
        .map((row) {
          final receipts = row['receipts'] as Map? ?? {};
          FamilyChatDeliveryState state(Map receipt) =>
              receipt['readAt'] != null
              ? FamilyChatDeliveryState.read
              : receipt['deliveredAt'] != null
              ? FamilyChatDeliveryState.delivered
              : FamilyChatDeliveryState.sent;
          final values = receipts.values.map((v) => state(v as Map)).toList();
          final delivery = row['delivery'] == 'pending'
              ? FamilyChatDeliveryState.pending
              : row['delivery'] == 'failed'
              ? FamilyChatDeliveryState.failed
              : values.isNotEmpty &&
                    values.every((v) => v == FamilyChatDeliveryState.read)
              ? FamilyChatDeliveryState.read
              : values.isNotEmpty &&
                    values.every(
                      (v) =>
                          v == FamilyChatDeliveryState.delivered ||
                          v == FamilyChatDeliveryState.read,
                    )
              ? FamilyChatDeliveryState.delivered
              : FamilyChatDeliveryState.sent;
          final familyId = config['familyId'];
          final requestId = row['requestId'];
          final request =
              row['kind'] == 'familyRequest' &&
                  familyId is String &&
                  requestId is String
              ? (familyId: familyId, requestId: requestId)
              : null;
          final message = FamilyChatMessageViewModel(
            row['text'] as String? ?? '',
            familyRequest: request,
            id: row['id'] as String,
            authorization: familyTreatmentAuthorizationFromConfig(config),
            mine: row['senderUid'] == uid,
            sender:
                (row['names'] as Map?)?[row['senderUid']] as String? ??
                name(row['senderUid'] as String),
            answers: row['kind'] == 'lowTreatment'
                ? const [
                    familyChatTreatmentAteAnswer,
                    familyChatTreatmentNoneAnswer,
                    familyChatTreatmentFeelsWellAnswer,
                  ]
                : (row['answers'] as List? ?? []).cast<String>(),
            isQuestion: row['kind'] == 'question',
            lowTreatment:
                row['kind'] == 'lowTreatment' && row['treatment'] is Map
                ? FamilyChatLowTreatmentViewModel.fromSnapshot(
                    row['treatment'] as Map,
                  )
                : null,
            treatmentComplete: row['treatmentResult'] != null,
            treatmentSnapshot:
                row['kind'] == 'lowTreatment' && row['treatment'] is Map
                ? row['treatment'] as Map
                : null,
            createdAt: DateTime.fromMillisecondsSinceEpoch(
              row['sentAt'] as int,
            ),
            delivery: delivery,
            sendOutcomeUnknown: row['sendOutcomeUnknown'] == true,
            redactedOutcome: row['redactedOutcome'] == true,
            wasRead:
                row['_localRead'] == true ||
                (row['receipts'] as Map?)?[uid]?['readAt'] != null,
          );
          if (message.mine &&
              group &&
              delivery != FamilyChatDeliveryState.pending &&
              delivery != FamilyChatDeliveryState.failed) {
            message.groupReceipts = receipts.entries.map((entry) {
              final value = entry.value as Map;
              return FamilyChatReceiptViewModel(
                (row['names'] as Map?)?[entry.key] as String? ??
                    name(entry.key as String),
                state(value),
                isChild: (row['roles'] as Map?)?[entry.key] == 'child',
                readAt: value['readAt'] == null
                    ? null
                    : DateTime.fromMillisecondsSinceEpoch(
                        value['readAt'] as int,
                      ),
              );
            }).toList();
          }
          if (row['kind'] == 'question') {
            // Shared policy: only the child's confirmed, pending or ambiguous
            // answer closes the question; a definitively failed one reopens it.
            final state = questionStates[row['id']];
            message.reply = state != null && state.blocksNewAnswer
                ? (rowsById[state.replyId]?['text'] as String? ?? '')
                : null;
          } else {
            // Clinical requests keep their own reply/consumption policy.
            message.reply =
                rows
                        .where(
                          (reply) =>
                              reply['replyTo'] == row['id'] &&
                              reply['redactedOutcome'] != true,
                        )
                        .lastOrNull?['text']
                    as String?;
          }
          final parent = rowsById[row['replyTo']];
          final treatmentAnswer =
              row['kind'] == 'answer' && parent?['kind'] == 'lowTreatment';
          final treatmentResult = row['kind'] == 'treatmentResult';
          if (treatmentResult || treatmentAnswer) {
            message.treatmentReplyIcon = switch (row['text']) {
              familyChatTreatmentNoneAnswer => Icons.cancel_outlined,
              familyChatTreatmentFeelsWellAnswer =>
                Icons.sentiment_satisfied_alt,
              _ => Icons.check_circle_rounded,
            };
          }
          message.selectedReply = treatmentAnswer || treatmentResult
              ? false
              : replies[message.id]?.selected;
          if (message.selectedReply != null &&
              parent != null &&
              parent['redactedOutcome'] != true &&
              parent['text'] is String &&
              parent['sentAt'] is int) {
            message.replyContext = (
              text: parent['text'] as String,
              treatment: parent['treatment'],
              sentAt: DateTime.fromMillisecondsSinceEpoch(
                parent['sentAt'] as int,
              ),
            );
          }
          return message;
        })
        .toList();
    return messages;
  }
}
