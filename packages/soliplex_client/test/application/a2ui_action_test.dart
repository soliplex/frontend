import 'package:soliplex_client/soliplex_client.dart';
import 'package:test/test.dart';

void main() {
  group('a2uiActionMessage', () {
    // Reference values from soliplex_a2ui.apply_user_action, the backend's
    // function: a message with this id or name is not appended a second time.
    test('derives the id and name the backend derives', () {
      final message = a2uiActionMessage(
        runId: 'run-1',
        userAction: const {'name': 'submit_name'},
      );

      expect(
        message.id,
        'a2ui-action-user-'
        '4e65d3fbe8ad6535681b021b30785b12b6c0e3f8878859a4148b3f58b8835db0',
      );
      // Holds '-' and '_', where URL-safe base64 differs from the standard
      // alphabet, and has its padding stripped.
      expect(
        message.name,
        'a2ui_action_context_TmXT--itZTVoGwIbMHhbErbA4_iHiFmkFIs_WLiDXbA',
      );
    });

    test('derives them from a uuid run id too', () {
      final message = a2uiActionMessage(
        runId: 'f3b0c2a4-9d1e-4c55-8b7a-0e6f2d1c9a77',
        userAction: const {'name': 'submit_name'},
      );

      expect(
        message.id,
        'a2ui-action-user-'
        '7189465cde7222a83dc96d9616afc83322347d7676cfdf7ca39aaa6753fad489',
      );
      expect(
        message.name,
        'a2ui_action_context_cYlGXN5yIqg9yW2WFq_IMyI0fXZ2z998o5qqZ1P61Ik',
      );
    });

    test('writes the text the backend writes', () {
      final message = a2uiActionMessage(
        runId: 'run-1',
        userAction: const {
          'name': 'submit_name',
          'context': {'name': 'Ada'},
        },
      );

      expect(
        message.text,
        'A2UI user action:\n{"name":"submit_name","context":{"name":"Ada"}}',
      );
      expect(message.user, ChatUser.user);
      expect(message.runId, 'run-1');
    });
  });

  group('isA2uiActionMessage', () {
    test('recognises an action message', () {
      expect(
        isA2uiActionMessage(
          a2uiActionMessage(runId: 'r', userAction: const {}),
        ),
        isTrue,
      );
    });

    test('rejects a user message with no name or another name', () {
      expect(
        isA2uiActionMessage(
          TextMessage.create(id: 'u', user: ChatUser.user, text: 'hi'),
        ),
        isFalse,
      );
      expect(
        isA2uiActionMessage(
          TextMessage.create(
            id: 'u',
            user: ChatUser.user,
            text: 'hi',
            name: 'someone',
          ),
        ),
        isFalse,
      );
    });

    test('rejects an assistant message under the action name', () {
      expect(
        isA2uiActionMessage(
          TextMessage.create(
            id: 'a',
            user: ChatUser.assistant,
            text: 'hi',
            name: '${a2uiActionNamePrefix}x',
          ),
        ),
        isFalse,
      );
    });
  });

  group('a2uiUserActionOf', () {
    test('reads the action back', () {
      final action = {
        'name': 'submit_name',
        'context': {'name': 'Ada'},
      };

      expect(
        a2uiUserActionOf(a2uiActionMessage(runId: 'r', userAction: action)),
        action,
      );
    });

    test('is null for a message that is not an action', () {
      expect(
        a2uiUserActionOf(
          TextMessage.create(id: 'u', user: ChatUser.user, text: 'hi'),
        ),
        isNull,
      );
    });

    test('is null when the text holds no JSON object', () {
      for (final text in [
        'no prefix',
        '${a2uiActionTextPrefix}not json',
        '$a2uiActionTextPrefix[1, 2]',
      ]) {
        final message = TextMessage.create(
          id: 'u',
          user: ChatUser.user,
          text: text,
          name: '${a2uiActionNamePrefix}x',
        );

        expect(a2uiUserActionOf(message), isNull, reason: text);
      }
    });
  });
}
