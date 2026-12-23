import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import 'package:soliplex_client/src/domain/activity_record.dart';
import 'package:soliplex_client/src/domain/chat_message.dart';
import 'package:soliplex_client/src/domain/message_state.dart';
import 'package:soliplex_client/src/domain/transcript.dart';

/// Status of a conversation.
///
/// Use pattern matching for exhaustive handling:
/// ```dart
/// switch (status) {
///   case Idle():
///     // No active run
///   case Running(:final runId):
///     // Run is active
///   case Completed():
///     // Run finished successfully
///   case Failed(:final error):
///     // Run failed
///   case Cancelled(:final reason):
///     // Run was cancelled
/// }
/// ```
@immutable
sealed class ConversationStatus {
  const ConversationStatus();
}

/// No run is currently active.
@immutable
class Idle extends ConversationStatus {
  /// Creates an idle status.
  const Idle();

  @override
  bool operator ==(Object other) => identical(this, other) || other is Idle;

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() => 'Idle()';
}

/// A run is currently executing.
@immutable
class Running extends ConversationStatus {
  /// Creates a running status with the given [runId].
  const Running({required this.runId});

  /// The ID of the current run.
  final String runId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is Running && runId == other.runId;

  @override
  int get hashCode => Object.hash(runtimeType, runId);

  @override
  String toString() => 'Running(runId: $runId)';
}

/// The run completed successfully.
@immutable
class Completed extends ConversationStatus {
  /// Creates a completed status.
  const Completed();

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is Completed;

  @override
  int get hashCode => runtimeType.hashCode;

  @override
  String toString() => 'Completed()';
}

/// The run failed with an error.
@immutable
class Failed extends ConversationStatus {
  /// Creates a failed status with the given [error] message.
  const Failed({required this.error});

  /// The error message.
  final String error;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is Failed && error == other.error;

  @override
  int get hashCode => Object.hash(runtimeType, error);

  @override
  String toString() => 'Failed(error: $error)';
}

/// The run was cancelled.
@immutable
class Cancelled extends ConversationStatus {
  /// Creates a cancelled status with the given [reason].
  const Cancelled({required this.reason});

  /// The reason for cancellation.
  final String reason;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is Cancelled && reason == other.reason;

  @override
  int get hashCode => Object.hash(runtimeType, reason);

  @override
  String toString() => 'Cancelled(reason: $reason)';
}

/// Aggregate root for the live state of a conversation within a thread.
///
/// A Conversation is 1:1 with a Thread and contains:
/// - Messages displayed to the user
/// - The tool calls of the runs it processed and their execution status (not
///   displayed)
/// - The thread's AG-UI history
/// - Run status
///
/// Streaming state is managed separately in the application layer.
/// All mutation methods return a new instance (immutable).
@immutable
class Conversation {
  /// Creates a conversation with the given properties.
  const Conversation({
    required this.threadId,
    this.messages = const [],
    this.toolCalls = const [],
    this.status = const Idle(),
    this.aguiState = const {},
    this.aguiStateIncomplete = false,
    this.messageStates = const {},
    this.activities = const [],
    this.runOutcomes = const {},
    this.transcript = const Transcript(),
  });

  /// Creates an empty conversation for the given thread.
  factory Conversation.empty({required String threadId}) {
    return Conversation(threadId: threadId);
  }

  /// The ID of the thread this conversation belongs to.
  final String threadId;

  /// Messages displayed to the user.
  final List<ChatMessage> messages;

  /// The tool calls of the runs this conversation processed — on a live send,
  /// that send's — and their execution status: which client tools are
  /// pending, and what they returned. Not displayed; the AG-UI history is
  /// [transcript].
  final List<ToolCallInfo> toolCalls;

  /// Current status of the conversation.
  final ConversationStatus status;

  /// AG-UI state from STATE_SNAPSHOT and STATE_DELTA events.
  ///
  /// Contains application-specific state like citation history from RAG
  /// queries.
  final Map<String, dynamic> aguiState;

  /// Whether [aguiState] may be missing changes a `STATE_DELTA` carried: one
  /// could not be fully applied, and no `STATE_SNAPSHOT` has replaced the
  /// state since.
  final bool aguiStateIncomplete;

  /// Per-message state keyed by user message ID.
  ///
  /// Each entry contains source references (citations) associated with the
  /// assistant's response to that user message. Populated at run completion
  /// by correlating AG-UI state changes.
  final Map<String, MessageState> messageStates;

  /// Persisted activity snapshots from `ActivitySnapshotEvent`, keyed by
  /// `messageId`. One record per unique `messageId`; `replace:true` updates
  /// in place, `replace:false` is ignored if a record already exists.
  final List<ActivityRecord> activities;

  /// How each run that reached a terminal ended, keyed by run id, for runs
  /// that may have nothing else to show for themselves.
  ///
  /// A candidate, not a decision: it is parked whenever a run ends, and
  /// whoever renders the thread decides whether the run needs it. That keeps
  /// the choice where the whole picture is — a run that answered has a reply to
  /// stand for it and needs no tile, and that is not knowable at the moment the
  /// run ends.
  ///
  /// Frontend-only. [NoResponseTile] never crosses the wire, so parking the
  /// built tile preserves its reasoning, its error detail and its time without
  /// a second model.
  ///
  /// Insertion-ordered, and read that way: the order runs were recorded is the
  /// order they ended, which is what places a run that committed no message.
  /// One entry per terminal run in the thread. Only [withoutRunOutcome]
  /// removes one, for a run that yielded to a client tool rather than ending.
  final Map<String, NoResponseTile> runOutcomes;

  /// The thread's AG-UI history, which the next run extends.
  final Transcript transcript;

  /// Whether a run is currently active.
  bool get isRunning => status is Running;

  /// Returns a new conversation with [message] appended to what it shows;
  /// [transcript] is unchanged.
  Conversation withAppendedMessage(ChatMessage message) {
    return copyWith(messages: [...messages, message]);
  }

  /// Returns a new conversation with the tool call added.
  Conversation withToolCall(ToolCallInfo toolCall) {
    return copyWith(toolCalls: [...toolCalls, toolCall]);
  }

  /// Returns a new conversation with the given status.
  Conversation withStatus(ConversationStatus newStatus) {
    return copyWith(status: newStatus);
  }

  /// Returns a copy recording how [outcome]'s run ended, keyed by that run.
  Conversation withRunOutcome(NoResponseTile outcome) =>
      copyWith(runOutcomes: {...runOutcomes, outcome.runId: outcome});

  /// Returns a copy with [runId]'s outcome withdrawn, for a run that turned out
  /// not to have ended after all — a `RUN_FINISHED` that yields to a client
  /// tool reaches the parking site before the lifecycle has decided it is a
  /// yield rather than a terminal.
  ///
  /// A no-op when [runId] parked nothing.
  Conversation withoutRunOutcome(String runId) {
    if (!runOutcomes.containsKey(runId)) return this;
    return copyWith(runOutcomes: {...runOutcomes}..remove(runId));
  }

  /// Returns a new conversation with the given message state added.
  Conversation withMessageState(String userMessageId, MessageState state) {
    return copyWith(messageStates: {...messageStates, userMessageId: state});
  }

  /// Returns a copy with [messageId]'s `createdAt` set to [createdAt] when that
  /// message is present and has no time yet. Stamps the optimistic user echo
  /// with the run's server start time once it is known; a no-op if the message
  /// already carries a time or is absent.
  Conversation withMessageTime(String messageId, DateTime createdAt) {
    return copyWith(
      messages: [
        for (final message in messages)
          if (message is TextMessage &&
              message.id == messageId &&
              message.createdAt == null)
            message.copyWith(createdAt: createdAt)
          else
            message,
      ],
    );
  }

  /// Returns a copy with [messageId] stamped with [runId] when that message is
  /// present and names no run yet.
  ///
  /// The optimistic user echo is minted before the run it opens exists, so it
  /// starts with neither a time nor a run. Both become known at the same
  /// moment, and both are what a reload resolves that message to — stamping
  /// only one of them is what makes the same thread lay out differently before
  /// and after a refresh.
  Conversation withMessageRun(String messageId, String runId) {
    return copyWith(
      messages: [
        for (final message in messages)
          if (message is TextMessage &&
              message.id == messageId &&
              message.runId == null)
            message.copyWith(runId: runId)
          else
            message,
      ],
    );
  }

  /// Creates a copy with the given fields replaced.
  Conversation copyWith({
    String? threadId,
    List<ChatMessage>? messages,
    List<ToolCallInfo>? toolCalls,
    ConversationStatus? status,
    Map<String, dynamic>? aguiState,
    bool? aguiStateIncomplete,
    Map<String, MessageState>? messageStates,
    List<ActivityRecord>? activities,
    Map<String, NoResponseTile>? runOutcomes,
    Transcript? transcript,
  }) {
    return Conversation(
      threadId: threadId ?? this.threadId,
      messages: messages ?? this.messages,
      toolCalls: toolCalls ?? this.toolCalls,
      status: status ?? this.status,
      aguiState: aguiState ?? this.aguiState,
      aguiStateIncomplete: aguiStateIncomplete ?? this.aguiStateIncomplete,
      messageStates: messageStates ?? this.messageStates,
      activities: activities ?? this.activities,
      runOutcomes: runOutcomes ?? this.runOutcomes,
      transcript: transcript ?? this.transcript,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! Conversation) return false;
    const listEquals = ListEquality<ChatMessage>();
    const toolCallListEquals = ListEquality<ToolCallInfo>();
    const mapEquals = DeepCollectionEquality();
    const messageStateMapEquals = MapEquality<String, MessageState>();
    const activityListEquals = ListEquality<ActivityRecord>();
    const runOutcomeMapEquals = MapEquality<String, NoResponseTile>();
    return threadId == other.threadId &&
        listEquals.equals(messages, other.messages) &&
        toolCallListEquals.equals(toolCalls, other.toolCalls) &&
        status == other.status &&
        mapEquals.equals(aguiState, other.aguiState) &&
        aguiStateIncomplete == other.aguiStateIncomplete &&
        messageStateMapEquals.equals(messageStates, other.messageStates) &&
        activityListEquals.equals(activities, other.activities) &&
        runOutcomeMapEquals.equals(runOutcomes, other.runOutcomes) &&
        // By identity, as AG-UI messages have no value equality: transcripts
        // built apart compare unequal even when alike, which costs at most a
        // redundant update, never a missed one.
        transcript == other.transcript;
  }

  @override
  int get hashCode => Object.hash(
        threadId,
        const ListEquality<ChatMessage>().hash(messages),
        const ListEquality<ToolCallInfo>().hash(toolCalls),
        status,
        const DeepCollectionEquality().hash(aguiState),
        aguiStateIncomplete,
        const MapEquality<String, MessageState>().hash(messageStates),
        const ListEquality<ActivityRecord>().hash(activities),
        const MapEquality<String, NoResponseTile>().hash(runOutcomes),
        transcript,
      );

  @override
  String toString() => 'Conversation(threadId: $threadId, '
      'messages: ${messages.length}, '
      'toolCalls: ${toolCalls.length}, '
      'status: $status)';
}
