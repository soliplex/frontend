import 'package:ag_ui/ag_ui.dart';
import 'package:meta/meta.dart';
import 'package:soliplex_client/src/application/decode_outcome.dart';
import 'package:soliplex_client/src/errors/exceptions.dart';

/// What this app did with a run, where the run's events do not say.
@immutable
sealed class LocalRunStatus {
  const LocalRunStatus();
}

/// The run's stream is open here.
final class StreamingLocally extends LocalRunStatus {
  /// Creates the mark of an open stream.
  const StreamingLocally();
}

/// The run finished by calling a client tool, which has yet to answer here.
final class WaitingOnClientTool extends LocalRunStatus {
  /// Creates the mark of a run that waits on a client tool.
  const WaitingOnClientTool();
}

/// The user stopped the run here.
final class StoppedLocally extends LocalRunStatus {
  /// Creates the mark of a run stopped at [at].
  const StoppedLocally(this.at);

  /// When it was stopped, by this device's clock.
  final DateTime at;
}

/// The run's stream broke here, or its wait on a client tool failed.
final class CutOffLocally extends LocalRunStatus {
  /// Creates the mark of a run that failed with [detail].
  const CutOffLocally(this.detail, {this.connectionLost = false});

  /// Why, as its tile says it.
  final String detail;

  /// Whether a lost connection broke the stream, so the backend may hold more
  /// of the run than arrived.
  final bool connectionLost;
}

/// One run of a thread: what it was sent and what it streamed.
@immutable
class RunRecord {
  /// Creates the record of run [runId], sent [input].
  factory RunRecord({
    required String runId,
    required String? parentRunId,
    required List<Object?> input,
    required Map<String, dynamic> state,
    required List<DecodeOutcome> events,
    required DateTime? created,
    required bool finished,
    LocalRunStatus? localStatus,
    SoliplexException? fetchError,
    StackTrace? fetchStackTrace,
  }) =>
      RunRecord._(
        runId: runId,
        parentRunId: parentRunId,
        input: input,
        inputLength: input.length,
        state: state,
        events: events,
        created: created,
        finished: finished,
        localStatus: localStatus,
        fetchError: fetchError,
        fetchStackTrace: fetchStackTrace,
      );

  const RunRecord._({
    required this.runId,
    required this.parentRunId,
    required this.input,
    required this.inputLength,
    required this.state,
    required this.events,
    required this.created,
    required this.finished,
    required this.localStatus,
    required this.fetchError,
    required this.fetchStackTrace,
  });

  /// The run's id, or its key in the listing when the entry has no usable id.
  final String runId;

  /// The run it was created with as its parent, if any.
  final String? parentRunId;

  /// The messages the model was given, as stored JSON. After [toTrimmed],
  /// only its user messages and the tool results that end it.
  final List<Object?> input;

  /// How many messages the model was given, trimmed or not.
  final int inputLength;

  /// The AG-UI state it was sent.
  final Map<String, dynamic> state;

  /// What it streamed, which grows while it is [StreamingLocally]. Empty when
  /// the run is unfinished on the backend and not open here, or was not read.
  final List<DecodeOutcome> events;

  /// When the backend created it, or null when it does not say.
  final DateTime? created;

  /// Whether the backend had finished it when a load read it.
  final bool finished;

  /// What this app did with it, or null when its events say all there is.
  final LocalRunStatus? localStatus;

  /// What kept a finished run from being read, or null when it was read.
  final SoliplexException? fetchError;

  /// Where [fetchError] was thrown, or null when it was not thrown.
  final StackTrace? fetchStackTrace;

  /// Whether the run was sent something. One that was not is a run nobody has
  /// written in, or one the backend refused.
  bool get wasSent => input.isNotEmpty || events.isNotEmpty;

  /// Whether the run's terminal event arrived.
  bool get hasTerminal => events.reversed.any(
        (outcome) =>
            outcome is DecodedEvent &&
            (outcome.event is RunFinishedEvent ||
                outcome.event is RunErrorEvent),
      );

  /// Whether there is something to fold: the backend's whole stream, or what
  /// streamed here.
  bool get wasRead =>
      fetchError == null && (finished || localStatus != null || hasTerminal);

  /// Whether its stream is open here, or it waits on a client tool here.
  bool get isLiveHere => switch (localStatus) {
        StreamingLocally() || WaitingOnClientTool() => true,
        StoppedLocally() || CutOffLocally() || null => false,
      };

  /// How much this record is worth against another of the same run. A run in
  /// progress here counts most. The backend goes on with a run stopped or cut
  /// off here, so its finished copy says more than what streamed here.
  int get rank => switch (localStatus) {
        StreamingLocally() || WaitingOnClientTool() => 4,
        _ when hasTerminal || finished && fetchError == null => 3,
        StoppedLocally() || CutOffLocally() => 2,
        null => finished ? 1 : 0,
      };

  /// This run with its stream open here, from its first event. What a load read
  /// of it is dropped, so a stream that ends early leaves it to be read again.
  RunRecord toOpened() => RunRecord._(
        runId: runId,
        parentRunId: parentRunId,
        input: input,
        inputLength: inputLength,
        state: state,
        events: List.empty(growable: true),
        created: created,
        finished: false,
        localStatus: const StreamingLocally(),
        fetchError: null,
        fetchStackTrace: null,
      );

  /// This run with [localStatus] as what this app did with it.
  RunRecord withLocalStatus(LocalRunStatus? localStatus) =>
      _copyWith(localStatus: localStatus);

  /// This run left to the backend, which goes on with it: unless it had ended,
  /// what streamed here is dropped.
  RunRecord toReleased() =>
      _copyWith(localStatus: null, events: hasTerminal ? null : const []);

  /// This run without what its input repeats of the runs before it. Every
  /// input repeats the whole thread, so keeping them all grows with the
  /// square of its length.
  RunRecord toTrimmed() {
    final own = _ownMessages(input).toList();
    if (own.length == input.length) return this;
    return _copyWith(localStatus: localStatus, input: List.unmodifiable(own));
  }

  /// This run with [input], its whole input.
  RunRecord withInput(List<Object?> input) =>
      _copyWith(localStatus: localStatus, input: input);

  RunRecord _copyWith({
    required LocalRunStatus? localStatus,
    List<Object?>? input,
    List<DecodeOutcome>? events,
  }) =>
      RunRecord._(
        runId: runId,
        parentRunId: parentRunId,
        input: input ?? this.input,
        inputLength: inputLength,
        state: state,
        events: events ?? this.events,
        created: created,
        finished: finished,
        localStatus: localStatus,
        fetchError: fetchError,
        fetchStackTrace: fetchStackTrace,
      );
}

/// Whether [raw], a message of a stored input, is a user message. One without
/// a readable role is taken for one.
bool isUserMessage(Object? raw) =>
    raw is Map<String, dynamic> &&
    switch (raw['role']) {
      final String role => role == 'user',
      _ => true,
    };

/// Whether [raw], a message of a stored input, is a tool message.
bool isToolMessage(Object? raw) =>
    raw is Map<String, dynamic> && raw['role'] == 'tool';

Iterable<Object?> _ownMessages(List<Object?> input) {
  final tail = input.reversed.takeWhile(isToolMessage).length;
  final head = input.length - tail;
  return input.take(head).where(isUserMessage).followedBy(input.skip(head));
}
