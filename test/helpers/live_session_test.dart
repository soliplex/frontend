import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_agent/soliplex_agent.dart';

import 'live_session.dart';

const _question = {'role': 'user', 'id': 'u-1', 'content': 'Weather?'};
const _followUp = {'role': 'user', 'id': 'u-2', 'content': 'And tomorrow?'};

/// The messages in the stored input of each of [served], in order.
List<Object?> _messagesOf(List<StoredRunJson> served) =>
    [for (final run in served) run.runInput['messages']];

void main() {
  setUpAll(registerLiveSessionFallbacks);

  test("a stored run's input starts with the messages of the run before it",
      () async {
    final served = <StoredRunJson>[];
    await storedHistory(onServed: served.add, [
      (
        runId: 'run-1',
        userMessageId: 'u-1',
        prompt: 'Weather?',
        events: [
          RunStartedEvent(threadId: 't', runId: 'run-1'),
          const ToolCallStartEvent(
            toolCallId: 'c-1',
            toolCallName: 'forecast',
            parentMessageId: 'a-1',
          ),
          const ToolCallArgsEvent(toolCallId: 'c-1', delta: '{"city":'),
          const ToolCallArgsEvent(toolCallId: 'c-1', delta: '"Paris"}'),
          const ToolCallEndEvent(toolCallId: 'c-1'),
          ToolCallResultEvent(
            messageId: 'tr-1',
            toolCallId: 'c-1',
            content: 'sun',
          ),
          const TextMessageStartEvent(messageId: 'a-2'),
          const TextMessageContentEvent(messageId: 'a-2', delta: 'It is '),
          const TextMessageContentEvent(messageId: 'a-2', delta: 'sunny.'),
          const TextMessageEndEvent(messageId: 'a-2'),
          const RunFinishedEvent(threadId: 't', runId: 'run-1'),
        ],
      ),
      (
        runId: 'run-2',
        userMessageId: 'u-2',
        prompt: 'And tomorrow?',
        events: [
          RunStartedEvent(threadId: 't', runId: 'run-2'),
          const RunFinishedEvent(threadId: 't', runId: 'run-2'),
        ],
      ),
    ]);

    expect(_messagesOf(served), [
      [_question],
      [
        _question,
        {
          'role': 'assistant',
          'id': 'a-1',
          'toolCalls': [
            {
              'id': 'c-1',
              'type': 'function',
              'function': {'name': 'forecast', 'arguments': '{"city":"Paris"}'},
            },
          ],
        },
        {
          'role': 'tool',
          'id': 'tr-1',
          'toolCallId': 'c-1',
          'content': 'sun',
        },
        {'role': 'assistant', 'id': 'a-2', 'content': 'It is sunny.'},
        _followUp,
      ],
    ]);
  });

  test("a run sent one of its parent's messages is stored as it was sent",
      () async {
    const result = {
      'role': 'tool',
      'id': 'tool_result_c-1',
      'toolCallId': 'c-1',
      'content': 'sun',
    };
    final served = <StoredRunJson>[];
    await storedHistoryFromJson(onServed: served.add, [
      (
        runId: 'run-waits',
        parentRunId: null,
        runInput: {
          'messages': [_question],
        },
        events: [
          RunStartedEvent(threadId: 't', runId: 'run-waits').toJson(),
          const RunFinishedEvent(threadId: 't', runId: 'run-waits').toJson(),
        ],
      ),
      (
        runId: 'run-continues',
        parentRunId: 'run-waits',
        runInput: {
          'messages': [_question, result],
        },
        events: [
          RunStartedEvent(threadId: 't', runId: 'run-continues').toJson(),
          const RunFinishedEvent(threadId: 't', runId: 'run-continues')
              .toJson(),
        ],
      ),
    ]);

    expect(_messagesOf(served), [
      [_question],
      [_question, result],
    ]);
  });
}
