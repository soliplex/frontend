import 'package:meta/meta.dart';

import 'package:soliplex_client/src/application/run_record.dart';
import 'package:soliplex_client/src/domain/chat_message.dart';
import 'package:soliplex_client/src/domain/message_state.dart';
import 'package:soliplex_client/src/domain/run_usage.dart';
import 'package:soliplex_client/src/domain/thread_state_warning.dart';
import 'package:soliplex_client/src/domain/transcript.dart';

/// Result of loading thread history from the backend.
///
/// Contains both messages and AG-UI state reconstructed from stored events.
@immutable
class ThreadHistory {
  /// Creates a thread history with the given messages and AG-UI state.
  ThreadHistory({
    required List<ChatMessage> messages,
    Map<String, dynamic> aguiState = const {},
    this.aguiStateIncomplete = false,
    Map<String, MessageState> messageStates = const {},
    List<RunEventBundle> runs = const [],
    Map<String, NoResponseTile> runOutcomes = const {},
    this.documentFilter,
    List<String>? databaseSources,
    Set<ThreadStateWarning> storedStateWarnings = const {},
    this.transcript = const Transcript(),
    this.latestMeasurement,
    this.runInProgress,
    this.unusedInitialRunId,
    List<RunRecord> records = const [],
  })  : messages = List.unmodifiable(messages),
        aguiState = Map.unmodifiable(aguiState),
        messageStates = Map.unmodifiable(messageStates),
        runs = List.unmodifiable(runs),
        runOutcomes = Map.unmodifiable(runOutcomes),
        databaseSources =
            databaseSources == null ? null : List.unmodifiable(databaseSources),
        storedStateWarnings = Set.unmodifiable(storedStateWarnings),
        records = List.unmodifiable(records);

  /// The runs this history was built from, oldest first. Empty for a history
  /// that was not read from the backend.
  final List<RunRecord> records;

  /// Messages in the thread, ordered chronologically, for display. A run
  /// sends [transcript], not these.
  final List<ChatMessage> messages;

  /// The AG-UI state the thread's next send carries, such as the citation
  /// history of RAG queries: the state the newest run was sent, with the
  /// changes it streamed when its terminal event arrived.
  final Map<String, dynamic> aguiState;

  /// Whether [aguiState] may be missing changes a `STATE_DELTA` carried: one
  /// could not be fully applied, and no later `STATE_SNAPSHOT` replaced the
  /// state.
  final bool aguiStateIncomplete;

  /// Per-message state keyed by user message ID.
  ///
  /// Each entry contains source references (citations) associated with the
  /// assistant's response to that user message. Populated by correlating
  /// AG-UI state changes at run boundaries.
  final Map<String, MessageState> messageStates;

  /// The runs whose events were read, in chronological run order, and none
  /// for a run that could not be fetched.
  final List<RunEventBundle> runs;

  /// How each run that ended ended, keyed by run id.
  ///
  /// A candidate per run, not a decision: every run that ends records one, and
  /// whoever renders the thread decides whether a run needs a tile of its own,
  /// which a run with a reply to stand for it does not. A run a client tool's
  /// continuation resumed waited rather than ended, and records none.
  ///
  /// Insertion-ordered, and read that way: the order runs were recorded is the
  /// order they ended, which is what places a run that committed no message.
  final Map<String, NoResponseTile> runOutcomes;

  /// The document-filter WHERE clause the client last asserted for this thread,
  /// read from the newest run's `run_input.state.rag.document_filter`. `null`
  /// when no run carries one. The backend keeps no merged filter state, so this
  /// (not any state event) is the only record of the thread's active filter.
  final String? documentFilter;

  /// The RAG database names the client last asserted for this thread: the
  /// `sources` of the newest run whose input state carries one, under `rag`
  /// first, else any other namespace. `null` when no run carries one, or the
  /// newest carrying one asserted every database (the backend's `null`), or
  /// its value is empty or not a list of names. Like [documentFilter], the run
  /// input is the only record of it.
  final List<String>? databaseSources;

  /// What reading this thread's stored runs found it cannot use as stored.
  ///
  /// Citation warnings are collected from every run's state events, not read
  /// off [aguiState]: an answer's sources come from the state its own run
  /// ended with, so a later run replacing that state does not restore them.
  /// The scope warning is judged on the newest run input, which is what the
  /// selection UI hydrates from.
  final Set<ThreadStateWarning> storedStateWarnings;

  /// The AG-UI history the thread's next send carries.
  ///
  /// Read from the backend, it is what the newest run was sent, with what it
  /// streamed when its terminal event arrived. The message that started
  /// [runInProgress] is left out.
  /// Rebuilt from the backend, a stopped run ended with `RUN_FINISHED`,
  /// because the backend finishes it and stores the rest of it; captured from
  /// the session that stopped it, it was cut off.
  final Transcript transcript;

  /// The newest run that measured the context, and how much of
  /// [transcript] its count covers. Null when no run in the thread has
  /// reached the model yet, and when the newest usage record could not be
  /// read.
  ///
  /// Newest by creation, skipping runs that recorded no measurement. What
  /// those runs carried is in [transcript] after the covered messages, and
  /// is the reader's to estimate.
  final MeasuredRun? latestMeasurement;

  /// The thread's newest run when the backend has not finished it yet: a run
  /// still going, which a client can follow to its end. Null when the newest
  /// run has finished; was never sent a message (a thread's initial run before
  /// its first send); has an entry whose id or message cannot be read; or
  /// repeats a message the thread already holds: a run resumed after a
  /// client tool does, which cannot be followed without resuming that turn,
  /// and following any other would show the message twice.
  ///
  /// Not part of [messages], [transcript], [runs] or [runOutcomes]: nothing
  /// of it is replayed, because its stored events are only what it has sent
  /// so far.
  final RunInProgress? runInProgress;

  /// The thread's initial run while nothing has been sent on it: the
  /// thread's only run, never sent input and never finished. Null
  /// otherwise. As the backend reported it when this history was read; the
  /// run may have been started since.
  final String? unusedInitialRunId;
}

/// A run the backend is still going on, with the message that started it.
@immutable
class RunInProgress {
  /// Creates the record of run [runId], started by [userMessage], a user's
  /// message stamped with [runId].
  RunInProgress({required this.runId, required this.userMessage})
      : assert(
          userMessage.user == ChatUser.user,
          'a run is started by a user message',
        ),
        assert(
          userMessage.runId == runId,
          'the message is stamped with the run it started',
        );

  /// The run still going.
  final String runId;

  /// The user message the run was sent, read from its stored input, because
  /// the run's events never carry it.
  final TextMessage userMessage;
}

/// A run whose events the history read.
@immutable
class RunEventBundle {
  /// Records that [runId]'s events were read.
  const RunEventBundle({required this.runId});

  /// The run read.
  final String runId;
}
