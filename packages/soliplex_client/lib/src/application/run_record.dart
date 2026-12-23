import 'package:meta/meta.dart';
import 'package:soliplex_client/src/application/decode_outcome.dart';
import 'package:soliplex_client/src/errors/exceptions.dart';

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

  /// What it streamed. Empty when the run is unfinished or was not read.
  final List<DecodeOutcome> events;

  /// When the backend created it, or null when it does not say.
  final DateTime? created;

  /// Whether the backend finished it.
  final bool finished;

  /// What kept a finished run from being read, or null when it was read.
  final SoliplexException? fetchError;

  /// Where [fetchError] was thrown, or null when it was not thrown.
  final StackTrace? fetchStackTrace;

  /// Whether the run was sent something. One that was not is a run nobody has
  /// written in, or one the backend refused.
  bool get wasSent => input.isNotEmpty || events.isNotEmpty;

  /// Whether [events] is what the run streamed from start to end.
  bool get wasRead => finished && fetchError == null;

  /// This run without what its input repeats of the runs before it. Every
  /// input repeats the whole thread, so keeping them all grows with the
  /// square of its length.
  RunRecord toTrimmed() => RunRecord._(
        runId: runId,
        parentRunId: parentRunId,
        input: List.unmodifiable(_ownMessages(input)),
        inputLength: inputLength,
        state: state,
        events: events,
        created: created,
        finished: finished,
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
