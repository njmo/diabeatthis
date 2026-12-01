import '../../application/controllers/family_chat_session.dart';
import '../models/family_chat_message_view_model.dart';
import '../use_cases/build_family_chat_messages_use_case.dart';

class FamilyChatConversationController {
  const FamilyChatConversationController({
    this.buildMessages = const BuildFamilyChatMessagesUseCase(),
  });

  final BuildFamilyChatMessagesUseCase buildMessages;

  List<FamilyChatMessageViewModel> messages(
    FamilyChatSession session, {
    required String target,
    required String childUid,
    required bool group,
  }) => buildMessages(
    session.messages(target),
    uid: session.uid,
    config: session.config ?? {},
    name: session.name,
    childUid: childUid,
    group: group,
  );
}
