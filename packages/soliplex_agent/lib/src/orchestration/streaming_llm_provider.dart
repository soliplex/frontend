import 'dart:async';

import 'package:soliplex_agent/src/models/thread_key.dart';
import 'package:soliplex_agent/src/orchestration/agent_llm_provider.dart';
import 'package:soliplex_client/soliplex_client.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

final Logger _logger =
    LogManager.instance.getLogger('soliplex_agent.streaming_llm_provider');

/// Callback type for streaming LLM chat with tool support.
///
/// Wraps `OpenResponsesLlmProvider.chatStream`. The app layer
/// passes this in; `soliplex_agent` never imports `open_responses`.
typedef StreamingChatFn = Stream<LlmEvent> Function({
  required List<LlmChatMessage> messages,
  List<LlmToolDef>? tools,
  String? systemPrompt,
  int? maxTokens,
  Future<void>? abortTrigger,
});

/// [AgentLlmProvider] backed by a streaming LLM callback with native
/// tool calling support.
///
/// Maps [LlmEvent] to AG-UI [BaseEvent] in real-time. Use for providers
/// that support streaming and native tool calling (via open_responses);
/// non-streaming providers go through `ChatFnLlmProvider` instead.
class StreamingLlmProvider implements AgentLlmProvider {
  /// Creates a [StreamingLlmProvider].
  StreamingLlmProvider({required StreamingChatFn chatFn, this.systemPrompt})
      : _chatFn = chatFn;

  final StreamingChatFn _chatFn;

  /// Optional base system prompt.
  final String? systemPrompt;

  @override
  bool get storesRuns => false;

  @override
  Future<LlmRunHandle> startRun({
    required ThreadKey key,
    required SimpleRunAgentInput input,
    String? existingRunId,
    String? parentRunId,
    CancelToken? cancelToken,
    void Function(ReconnectStatus)? onReconnectStatus,
  }) async {
    final runId =
        existingRunId ?? 'local-${DateTime.now().microsecondsSinceEpoch}';
    final events = _run(key, input, runId, cancelToken);
    return LlmRunHandle(runId: runId, events: events);
  }

  /// Runs in-process, so there is no stored run to follow.
  @override
  LlmRunHandle followRun({
    required ThreadKey key,
    required String runId,
    CancelToken? cancelToken,
    void Function(ReconnectStatus)? onReconnectStatus,
  }) =>
      throw UnsupportedError('An in-process provider has no runs to follow');

  Stream<DecodeOutcome> _run(
    ThreadKey key,
    SimpleRunAgentInput input,
    String runId,
    CancelToken? cancelToken,
  ) async* {
    yield synthesizedDecoded(
      RunStartedEvent(threadId: key.threadId, runId: runId),
    );

    if (cancelToken?.isCancelled ?? false) return;

    // Map CancelToken → Future for open_responses abort trigger.
    final abortCompleter = Completer<void>();

    unawaited(
      cancelToken?.whenCancelled.then((_) {
        if (!abortCompleter.isCompleted) abortCompleter.complete();
      }),
    );

    try {
      final messages = _convertMessages(input);
      final tools = _convertTools(input.tools);

      String? currentMsgId;

      await for (final event in _chatFn(
        messages: messages,
        tools: tools,
        systemPrompt: systemPrompt,
        abortTrigger: abortCompleter.future,
      )) {
        if (cancelToken?.isCancelled ?? false) return;

        switch (event) {
          case LlmTextDelta(:final text):
            if (currentMsgId == null) {
              final msgId = 'msg-${DateTime.now().microsecondsSinceEpoch}';
              currentMsgId = msgId;
              yield synthesizedDecoded(TextMessageStartEvent(messageId: msgId));
            }
            yield synthesizedDecoded(
              TextMessageContentEvent(messageId: currentMsgId, delta: text),
            );

          case LlmTextDone():
            if (currentMsgId case final msgId?) {
              yield synthesizedDecoded(TextMessageEndEvent(messageId: msgId));
              currentMsgId = null;
            }

          case LlmToolCallStart(:final callId, :final name):
            // Close any open text message first.
            if (currentMsgId case final msgId?) {
              yield synthesizedDecoded(TextMessageEndEvent(messageId: msgId));
              currentMsgId = null;
            }
            yield synthesizedDecoded(
              ToolCallStartEvent(toolCallId: callId, toolCallName: name),
            );

          case LlmToolCallArgsDelta(:final callId, :final delta):
            yield synthesizedDecoded(
              ToolCallArgsEvent(toolCallId: callId, delta: delta),
            );

          case LlmToolCallDone(:final callId):
            yield synthesizedDecoded(ToolCallEndEvent(toolCallId: callId));

          case LlmDone():
            if (currentMsgId case final msgId?) {
              yield synthesizedDecoded(TextMessageEndEvent(messageId: msgId));
            }
            yield synthesizedDecoded(
              RunFinishedEvent(threadId: key.threadId, runId: runId),
            );
            return;

          case LlmError(:final message):
            yield synthesizedDecoded(RunErrorEvent(message: message));
            return;
        }
      }

      // Stream ended without explicit done — synthesize finish.
      if (currentMsgId case final msgId?) {
        yield synthesizedDecoded(TextMessageEndEvent(messageId: msgId));
      }
      yield synthesizedDecoded(
        RunFinishedEvent(threadId: key.threadId, runId: runId),
      );
    } on CancelledException {
      // Surface cancels as a stream error so the orchestrator routes
      // them to `CancelledState` via `_onStreamError`. Yielding a
      // `RunErrorEvent` would land in `FailedState(serverError)` with
      // the runtime-type stringified into the user-facing message.
      rethrow;
    } on Object catch (e, st) {
      _logger.error(
        'StreamingLlmProvider run failed',
        error: e,
        stackTrace: st,
      );
      final msg = e is SoliplexException ? e.message : e.toString();
      yield synthesizedDecoded(RunErrorEvent(message: msg));
    }
  }

  List<LlmChatMessage> _convertMessages(SimpleRunAgentInput input) {
    final result = <LlmChatMessage>[];
    final messages = input.messages;
    if (messages == null) return result;
    for (final msg in messages) {
      switch (msg) {
        case final UserMessage m:
          result.add(LlmUserMessage(m.content));
        case final AssistantMessage m:
          final tcs = m.toolCalls
              ?.map(
                (tc) => LlmToolCall(
                  id: tc.id,
                  name: tc.function.name,
                  arguments: tc.function.arguments,
                ),
              )
              .toList();
          result.add(LlmAssistantMessage(content: m.content, toolCalls: tcs));
        case final ToolMessage m:
          result.add(
            LlmToolResultMessage(callId: m.toolCallId, output: m.content),
          );
        case final SystemMessage m:
          result.add(LlmSystemMessage(m.content));
        // Listed explicitly so a new upstream `Message` subtype is a compile
        // error rather than a silent omission from the transcript.
        case DeveloperMessage() || ActivityMessage() || ReasoningMessage():
          _logger.warning(
            '${msg.runtimeType} not projected into the LLM transcript; '
            'dropped (messageId: ${msg.id})',
            attributes: {
              'messageType': msg.runtimeType.toString(),
              'messageId': msg.id,
            },
          );
      }
    }
    return result;
  }

  List<LlmToolDef>? _convertTools(List<Tool>? tools) {
    if (tools == null || tools.isEmpty) return null;
    return tools
        .map(
          (t) => LlmToolDef(
            name: t.name,
            description: t.description,
            parameters: t.parameters as Map<String, dynamic>?,
          ),
        )
        .toList();
  }
}
