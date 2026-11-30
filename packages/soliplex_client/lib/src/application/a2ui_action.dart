import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:soliplex_client/src/domain/chat_message.dart';

/// The start of the `name` of a user message that carries an A2UI action.
///
/// A client recognises an action message by it, and may show it as something
/// other than a bubble of the user's own text.
const String a2uiActionNamePrefix = 'a2ui_action_context_';

/// How an action message's text starts, before the action as JSON. The agent
/// is told to read it from this marker.
const String a2uiActionTextPrefix = 'A2UI user action:\n';

/// The user message that tells the agent about [userAction], for the run
/// [runId] that carries it.
///
/// A run carries an action as `forwardedProps.a2uiAction.userAction`, and the
/// backend's `apply_user_action` appends this same message to the run's input
/// unless the input already holds one with the same id or name. Both are
/// derived from [runId] exactly as that function derives them, so a client
/// that sends this message itself is not given a second one, and the message
/// it shows and resends is the one the backend stored. The text may differ
/// from the backend's in how it escapes characters outside ASCII; nothing
/// compares it.
TextMessage a2uiActionMessage({
  required String runId,
  required Map<String, dynamic> userAction,
}) {
  final digest = sha256.convert(utf8.encode(runId)).bytes;
  final hex = digest.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  final name = base64Url.encode(digest).replaceAll('=', '');
  return TextMessage.create(
    id: 'a2ui-action-user-$hex',
    user: ChatUser.user,
    text: '$a2uiActionTextPrefix${jsonEncode(userAction)}',
    runId: runId,
    name: '$a2uiActionNamePrefix$name',
  );
}

/// Whether [message] is a user message that carries an A2UI action.
bool isA2uiActionMessage(ChatMessage message) =>
    message is TextMessage &&
    message.user == ChatUser.user &&
    (message.name?.startsWith(a2uiActionNamePrefix) ?? false);

/// The action an action message carries, or null when [message] is not one or
/// its text does not hold an action as a JSON object.
Map<String, dynamic>? a2uiUserActionOf(ChatMessage message) {
  if (!isA2uiActionMessage(message)) return null;
  final text = (message as TextMessage).text;
  if (!text.startsWith(a2uiActionTextPrefix)) return null;
  try {
    final decoded = jsonDecode(text.substring(a2uiActionTextPrefix.length));
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}
