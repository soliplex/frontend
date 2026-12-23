// AG-UI names its wire parts TextPart and ImagePart, as the domain does.
import 'package:ag_ui/ag_ui.dart' hide ImagePart, TextPart;
import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:soliplex_client/src/api/agui_message_mapper.dart';
import 'package:soliplex_client/src/application/citation_extractor.dart';
import 'package:soliplex_client/src/application/decode_outcome.dart';
import 'package:soliplex_client/src/application/run_fold.dart';
import 'package:soliplex_client/src/application/run_fold_observer.dart';
import 'package:soliplex_client/src/application/run_record.dart';
import 'package:soliplex_client/src/application/thread_state_warnings.dart';
import 'package:soliplex_client/src/domain/chat_message.dart';
import 'package:soliplex_client/src/domain/conversation.dart';
import 'package:soliplex_client/src/domain/run_usage.dart';
import 'package:soliplex_client/src/domain/thread_history.dart';
import 'package:soliplex_client/src/domain/thread_state_warning.dart';
import 'package:soliplex_client/src/domain/transcript.dart';
import 'package:soliplex_client/src/errors/exceptions.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

final Logger _logger = LogManager.instance.getLogger('soliplex_client.replay');

/// What a thread's listing says of it besides its runs.
@immutable
class ThreadListing {
  /// Creates the facts read from one listing.
  const ThreadListing({
    required this.documentFilter,
    required this.databaseSources,
    required this.scopeWarnings,
    required this.latestUsage,
    required this.unusedInitialRunId,
  });

  /// Creates the facts of a thread that no listing was read for.
  const ThreadListing.none()
      : documentFilter = null,
        databaseSources = null,
        scopeWarnings = const {},
        latestUsage = null,
        unusedInitialRunId = null;

  /// See [ThreadHistory.documentFilter].
  final String? documentFilter;

  /// See [ThreadHistory.databaseSources].
  final List<String>? databaseSources;

  /// What is wrong with the stored document and database selection.
  final Set<ThreadStateWarning> scopeWarnings;

  /// The usage of the newest run that measured the context.
  final RunUsage? latestUsage;

  /// The thread's initial run while nothing has been sent on it: the
  /// thread's only run, never sent input and never finished. Null
  /// otherwise. As the backend reported it when the listing was read; the
  /// run may have been started since.
  final String? unusedInitialRunId;

  /// These facts once a send has cleared what was wrong with the selection.
  ThreadListing withScopeCleared() => ThreadListing(
        documentFilter: documentFilter,
        databaseSources: databaseSources,
        scopeWarnings: const {},
        latestUsage: latestUsage,
        unusedInitialRunId: unusedInitialRunId,
      );
}

/// A thread's runs, oldest first, and the history they come to: what the
/// thread shows, and what its next send extends.
///
/// A run's events are added as they arrive, so a run streaming here and one
/// read from the backend are records of the same kind.
class RunStore {
  /// Holds thread [threadId]'s runs, starting with [records], in creation
  /// order.
  RunStore(
    this.threadId, {
    ThreadListing listing = const ThreadListing.none(),
    List<RunRecord> records = const [],
  })  : _listing = listing,
        _lostRunId = _lostRunIn(records),
        _records = _trimmed(records);

  /// Holds [before], what thread [threadId] holds before its first run, such as
  /// the state it was created with.
  RunStore.holding(this.threadId, ThreadHistory before)
      : _listing = const ThreadListing.none(),
        _records = const [],
        _base = before;

  /// The thread whose runs these are.
  final String threadId;

  /// The runs, oldest first. Only the newest that was sent something, and one
  /// live here, keep their whole input. One that was live keeps it until the
  /// next [merge], [open] or [follow].
  List<RunRecord> get records => _records;
  List<RunRecord> _records;

  ThreadListing _listing;

  /// The newest run, when a lost connection hid its events from the load.
  String? _lostRunId;

  /// See [ThreadListing.unusedInitialRunId].
  String? get unusedInitialRunId => _listing.unusedInitialRunId;

  /// What the thread holds before its first run.
  /// Null until something is held.
  ThreadHistory? _base;

  ThreadHistory get _before => _base ?? ThreadHistory(messages: const []);

  /// The run opened last, while nothing but it has changed since.
  _LiveRun? _live;

  /// The walk past every record, until a record changes.
  _Walk? _walked;

  /// What the thread shows, and what its next send extends.
  ThreadHistory get history =>
      _records.isEmpty ? _before : _historyOf(_walkAll(), loading: false);

  /// The [history], folded anew with [observer] told each run that was read.
  /// A gap in the measured run is logged here, once per load.
  ThreadHistory read({required RunFoldObserver? observer}) {
    if (_records.isEmpty) return _before;
    final walk = _Walk(
      threadId,
      _before,
      _leftOutOf(_records),
      told: observer == null
          ? null
          : GuardedRunFoldObserver(
              observer,
              threadId: threadId,
              logger: _logger,
            ),
    );
    for (final run in _records) {
      walk.take(run);
    }
    walk.tellLastEnding();
    _walked = _Walk.from(walk, told: null);
    return _historyOf(walk, loading: true);
  }

  /// [history] as a conversation.
  Conversation get conversation => _walkAll().conversation;

  /// The run a send of [messages] names as its parent, and the messages after
  /// that run's last: what the backend, which holds the rest, is missing.
  ///
  /// The parent is the newest run in the conversation whose terminal event
  /// arrived. How much of any other run the backend holds is unknown here.
  /// Null, with all of [messages], when they extend no such run.
  ({String? parentRunId, List<Message> messages}) sinceParent(
    List<Message> messages,
  ) {
    for (final (:runId, :lastMessageId) in _walkAll()._ended.reversed) {
      final last =
          messages.lastIndexWhere((message) => message.id == lastMessageId);
      if (last >= 0) {
        return (parentRunId: runId, messages: messages.sublist(last + 1));
      }
    }
    return (parentRunId: null, messages: messages);
  }

  /// Whether the thread has a run that a send can name as its parent.
  bool get hasParent => _walkAll()._ended.isNotEmpty;

  /// Takes [read], the thread's runs as a load read them, one run at a time, as
  /// [_merged] picks between two records of a run. A held run that [read] does
  /// not list stays.
  ///
  /// A merge that changes no record keeps what was folded of them, a live
  /// stream included.
  void merge(RunStore read) {
    if (_records.isEmpty && read._base != null) {
      _base = read._base;
      _dropWalks();
    }
    if (read._records.isEmpty) return;
    _listing = read._listing;
    _lostRunId = read._lostRunId;
    final held = {for (final run in _records) run.runId: run};
    final listed = {for (final run in read._records) run.runId};
    final merged = _trimmed(
      _withTipWhole(
        [
          for (final run in read._records)
            if (held[run.runId] case final mine?) _merged(mine, run) else run,
          for (final run in _records)
            if (!listed.contains(run.runId)) run,
        ],
        read._records,
      ),
    );
    if (_areSame(merged, _records)) return;
    _dropWalks();
    _records = merged;
  }

  /// Adds run [runId], whose stream opens here. The model was given
  /// [messages] and [state].
  void open({
    required String runId,
    required String? parentRunId,
    required List<Message> messages,
    required Map<String, dynamic> state,
  }) {
    _listing = _listing.withScopeCleared();
    _open(
      RunRecord(
        runId: runId,
        parentRunId: parentRunId,
        input: [for (final message in messages) message.toJson()],
        state: state,
        events: const [],
        created: null,
        finished: false,
      ),
    );
  }

  /// Opens run [runId], which the backend is going on with, to add its events
  /// from the first. When it resumes a turn, [observer] is told the turn's
  /// runs before it. Answers whether it does.
  ///
  /// Throws [StateError] when the run is live here already: opening it again
  /// would drop what the first stream added.
  bool follow(String runId, {required RunFoldObserver? observer}) {
    final index = _indexOf(runId);
    if (_records[index].isLiveHere) {
      throw StateError('Run $runId of thread $threadId is already open here');
    }
    final resumes = _tellTurnBefore(index, observer);
    _open(_records[index]);
    return resumes;
  }

  bool _tellTurnBefore(int index, RunFoldObserver? observer) {
    final leftOut = _leftOutOf(_records);
    var start = index;
    while (_answersTools(_records[start].input) &&
        _walkTo(start, leftOut).resumes(_records[start])) {
      start = _indexOf(_records[start].parentRunId!);
    }
    if (start == index) return false;
    if (observer != null) {
      final walk = _Walk.from(_walkTo(start, leftOut), told: observer);
      _records.getRange(start, index).forEach(walk.take);
      observer.runEnded(RunEnding.waitingOnClientTool);
    }
    return true;
  }

  void _open(RunRecord run) {
    final held = _records.indexWhere((other) => other.runId == run.runId);
    final index = held < 0 ? _records.length : held;
    final opened = run.toOpened();
    final next = _trimmed([
      for (final other in _records.take(index))
        // The run that resumes a turn ends the wait of the one before it.
        if (other.runId == run.parentRunId &&
            other.localStatus is WaitingOnClientTool)
          other.withLocalStatus(null)
        else
          other,
      opened,
      ..._records.skip(index + 1),
    ]);
    final leftOut = _leftOutOf(next);
    final walked = held < 0 ? _walkAll() : null;
    final before = walked != null &&
            const SetEquality<String>().equals(walked._leftOut, leftOut)
        ? walked
        : null;
    _records = next;
    _dropWalks();
    _live = (before ?? _walkTo(index, leftOut)).begin(opened);
  }

  /// Adds [outcome] to run [runId], which streams here. Answers with the event
  /// when it reached the conversation, as [RunFold.apply] does.
  BaseEvent? add(String runId, DecodeOutcome outcome) {
    final live = _liveRun(runId);
    _records[_indexOf(runId)].events.add(outcome);
    _walked = null;
    return live.apply(outcome);
  }

  /// The fold of run [runId], the one live here.
  RunFold foldOf(String runId) => _liveRun(runId).fold;

  /// Records what this app did with run [runId], or that its events say all
  /// there is.
  void setLocalStatus(String runId, LocalRunStatus? localStatus) =>
      _replace(_records[_indexOf(runId)].withLocalStatus(localStatus));

  /// Leaves run [runId] to the backend. Unless it had ended, what streamed
  /// here is dropped, and a reload or a follow reads it from its first event.
  void release(String runId) {
    _replace(_records[_indexOf(runId)].toReleased());
    _live = null;
  }

  void _replace(RunRecord run) {
    _records = List.unmodifiable([
      for (final other in _records)
        if (other.runId == run.runId) run else other,
    ]);
    if (_live?.runId != run.runId) _live = null;
    _walked = null;
  }

  int _indexOf(String runId) {
    final index = _records.indexWhere((run) => run.runId == runId);
    if (index < 0) throw StateError('Thread $threadId has no run $runId');
    return index;
  }

  void _dropWalks() {
    _live = null;
    _walked = null;
  }

  /// A walk past the first [count] records.
  _Walk _walkTo(int count, Set<String> leftOut) {
    final walk = _Walk(threadId, _before, leftOut, told: null);
    for (final run in _records.take(count)) {
      walk.take(run);
    }
    return walk;
  }

  _Walk _walkAll() {
    if (_walked case final walked?) return walked;
    final live = _live;
    if (live != null && live.runId == _records.last.runId) {
      return _walked = _Walk.from(live.walk, told: null)
        ..end(_records.last, live);
    }
    return _walked = _walkTo(_records.length, _leftOutOf(_records));
  }

  /// What [walk], past every record, comes to. When [loading], a gap in the
  /// measured run is logged.
  ThreadHistory _historyOf(_Walk walk, {required bool loading}) {
    final conversation = walk.conversation;
    return ThreadHistory(
      messages: conversation.messages,
      aguiState: conversation.aguiState,
      aguiStateIncomplete: conversation.aguiStateIncomplete,
      messageStates: conversation.messageStates,
      runOutcomes: conversation.runOutcomes,
      documentFilter: _listing.documentFilter,
      databaseSources: _listing.databaseSources,
      storedStateWarnings: {..._listing.scopeWarnings, ...walk._warnings},
      transcript: conversation.transcript,
      latestMeasurement: _measurement(walk, loading: loading),
      runInProgressId: _runInProgressId,
    );
  }

  MeasuredRun? _measurement(_Walk walk, {required bool loading}) {
    final usage = _listing.latestUsage;
    if (usage == null) return null;
    final covered = walk._covered[usage.runId];
    if (loading) {
      final measured =
          _records.firstWhereOrNull((run) => run.runId == usage.runId);
      if (covered == null) {
        _logger.warning(
          'Measured run was not replayed; its count is taken to cover the '
          'whole transcript',
          attributes: {'threadId': threadId, 'runId': usage.runId},
        );
      } else if (measured?.fetchError != null) {
        // The count includes what the run replied, which the transcript does
        // not have.
        _logger.warning(
          'Measured run was replayed without its events; its count covers '
          'messages the transcript does not carry',
          attributes: {'threadId': threadId, 'runId': usage.runId},
        );
      }
    }
    return MeasuredRun(
      usage: usage,
      coveredMessages: covered ?? walk._transcript.messages.length,
    );
  }

  /// The newest run while it is still going and nothing here streams it.
  String? get _runInProgressId => switch (_records.lastOrNull) {
        final run? when run.wasSent && !run.finished && !run.wasRead =>
          run.runId,
        _ => null,
      };

  /// Whether a lost connection hid the end of the run the next send builds on.
  /// A send would then leave its reply out of the conversation for good. Load
  /// the thread again before sending.
  bool get lacksLatestRun {
    final tip = _tipIndexOf(_records);
    if (tip < 0 || _records[tip].hasTerminal) return false;
    return _records[tip].runId == _lostRunId ||
        _isCutOffByConnection(_records[tip]);
  }

  _LiveRun _liveRun(String runId) {
    if (_live case final live? when live.runId == runId) return live;
    final index = _indexOf(runId);
    final live = _walkTo(index, _leftOutOf(_records)).begin(_records[index]);
    _records[index].events.forEach(live.apply);
    return _live = live;
  }
}

/// Whether [a] and [b] hold the same record objects in the same order.
bool _areSame(List<RunRecord> a, List<RunRecord> b) =>
    a.length == b.length && a.indexed.every((e) => identical(e.$2, b[e.$1]));

/// Index of the newest of [records] that was sent something, or -1. Its input
/// is the conversation as the model last had it.
int _tipIndexOf(List<RunRecord> records) =>
    records.lastIndexWhere((run) => run.wasSent);

/// The newest of [records] that was sent something, when a lost connection hid
/// its events. A run that is gone stays gone on a retry, so it does not count.
String? _lostRunIn(List<RunRecord> records) {
  final tip = _tipIndexOf(records);
  if (tip < 0 || records[tip].fetchError is! NetworkException) return null;
  return records[tip].runId;
}

bool _isCutOffByConnection(RunRecord run) => switch (run.localStatus) {
      CutOffLocally(:final connectionLost) => connectionLost,
      _ => false,
    };

/// Which of [held] and [read], two records of one run, says more: the higher
/// [RunRecord.rank]. On a tie [held], or [read] when [held] has no events to
/// keep and so says only what an older listing said.
///
/// Of a run whose stream broke here, the backend's record is taken while the
/// run goes on there, to be followed. When a lost connection broke it and the
/// backend has no more of the run to give, what streamed here is all there is.
RunRecord _merged(RunRecord held, RunRecord read) {
  if (held.localStatus case CutOffLocally(:final detail, :final connectionLost)
      when !held.hasTerminal && read.rank < held.rank) {
    if (read.wasSent && !read.finished) return read;
    if (connectionLost && read.fetchError is! NetworkException) {
      return held.withLocalStatus(CutOffLocally(detail));
    }
  }
  return held.rank > read.rank || held.rank == read.rank && held.wasRead
      ? held
      : read;
}

/// [records] with the input of its tip as [read] has it, when what was held of
/// that run is trimmed: a newer run that the backend never got gives the tip
/// back to it.
List<RunRecord> _withTipWhole(List<RunRecord> records, List<RunRecord> read) {
  final tip = _tipIndexOf(records);
  if (tip < 0) return records;
  final held = records[tip];
  final whole = read.firstWhereOrNull(
    (run) => run.runId == held.runId && run.input.length > held.input.length,
  );
  if (whole != null) records[tip] = held.withInput(whole.input);
  return records;
}

/// [records] with each run older than the tip trimmed, except one still live
/// here: a run that resumes it is sent its whole input.
List<RunRecord> _trimmed(List<RunRecord> records) {
  final tip = _tipIndexOf(records);
  return List.unmodifiable([
    for (final (index, run) in records.indexed)
      if (index < tip && !run.isLiveHere) run.toTrimmed() else run,
  ]);
}

/// A run being folded here, on [walk], which stands just before its events.
class _LiveRun {
  _LiveRun(this.walk, this.fold, {required this.questionId})
      : opened = fold.conversation;

  final _Walk walk;

  /// The thread as the run was sent it.
  final Conversation opened;

  /// The id of the message that started the run.
  final String? questionId;

  RunFold fold;

  String get runId => fold.runId;

  BaseEvent? apply(DecodeOutcome outcome) {
    final applied = fold.apply(outcome);
    fold = applied.fold;
    return applied.processed;
  }
}

/// The runs of [records] outside the conversation: those older than the tip
/// whose output it was not sent.
Set<String> _leftOutOf(List<RunRecord> records) {
  final tip = _tipIndexOf(records);
  if (tip < 0) return const {};
  final given = _idsIn(records[tip].input);
  return {
    for (final run in records.take(tip))
      if (_isLeftOut(run, given)) run.runId,
  };
}

/// Whether the output of [run] is missing from a conversation holding the
/// ids [given]. Output with no id to look for is taken to be there, unless
/// the run was stopped or cut off here, because such output is never sent.
bool _isLeftOut(RunRecord run, Set<String> given) {
  final output = _outputIds(run.events);
  return switch (run.localStatus) {
    StreamingLocally() || WaitingOnClientTool() => false,
    StoppedLocally() || CutOffLocally() when output.isEmpty => !run.hasTerminal,
    StoppedLocally() ||
    CutOffLocally() ||
    null =>
      output.isNotEmpty && !output.any(given.contains),
  };
}

/// Folds a thread's runs in order, once.
///
/// Each run starts from the state it was sent, on the messages shown before
/// it. An older run whose output is missing from the tip's input is outside
/// the conversation: it is shown with a note, and no later run starts from the
/// surfaces it left.
class _Walk {
  _Walk(
    this._threadId,
    this._base,
    this._leftOut, {
    required RunFoldObserver? told,
  })  : _told = told,
        _shown = Conversation(
          threadId: _threadId,
          messages: _base.messages,
          messageStates: _base.messageStates,
          runOutcomes: _base.runOutcomes,
        ),
        _shownQuestions = {
          for (final message in _base.messages)
            if (message.user == ChatUser.user) message.id,
        },
        _transcript = _base.transcript,
        _state = _base.aguiState,
        _stateIncomplete = _base.aguiStateIncomplete,
        _warnings = {..._base.storedStateWarnings};

  /// A walk that goes on from where [other] stands without moving it, and tells
  /// [told] of the runs it takes, and of none before them.
  _Walk.from(_Walk other, {required RunFoldObserver? told})
      : _threadId = other._threadId,
        _base = other._base,
        _leftOut = other._leftOut,
        _told = told,
        _shown = other._shown,
        _shownQuestions = {...other._shownQuestions},
        _transcript = other._transcript,
        _state = other._state,
        _stateIncomplete = other._stateIncomplete,
        _anySent = other._anySent,
        _warnings = {...other._warnings},
        _incomplete = {...other._incomplete},
        _covered = {...other._covered},
        _ended = [...other._ended],
        _previous = other._previous;

  final String _threadId;
  final ThreadHistory _base;
  final RunFoldObserver? _told;

  /// Runs outside the conversation.
  final Set<String> _leftOut;

  /// What the thread shows so far.
  Conversation _shown;

  /// Ids of the user messages in [_shown].
  final Set<String> _shownQuestions;

  /// What the next send carries.
  Transcript _transcript;
  Map<String, dynamic> _state;
  bool _stateIncomplete;

  /// Whether a run so far was sent something.
  bool _anySent = false;

  final Set<ThreadStateWarning> _warnings;

  /// Whether the state each run left to send is incomplete, which the state
  /// sent to a run it is the parent of then is too. A run whose parent is not
  /// here was sent the state of the run before it.
  Map<String, bool> _incomplete = {};

  /// How many messages of the transcript each run's usage counts. What a run
  /// streamed counts only when the transcript holds it.
  Map<String, int> _covered = {};

  /// The runs in the conversation whose terminal event arrived, oldest first,
  /// each with the id of the last message it left there.
  List<({String runId, String lastMessageId})> _ended = [];

  /// The last run folded, and whether it waits on a client tool.
  /// Null after a run that could not be read.
  ({RunFold fold, bool waitsOnClientTool})? _previous;

  /// How the run folded last ended, untold until the next run starts: only
  /// then is it known whether it waited on a client tool.
  RunEnding? _untoldEnding;

  /// The thread so far as a conversation.
  Conversation get conversation => _shown.copyWith(
        transcript: _transcript,
        aguiState: _state,
        aguiStateIncomplete: _stateIncomplete,
      );

  /// Tells the observer how the last run folded ended.
  void tellLastEnding() {
    if (_untoldEnding case final ending?) _told?.runEnded(ending);
  }

  /// Folds [run] whole, or shows that it could not be read. An unfinished run
  /// that is not open here shows only what it was asked. What it was sent is
  /// still what the model has.
  void take(RunRecord run) {
    if (run.fetchError != null) {
      _showUnread(run);
    } else if (run.wasRead) {
      final live = begin(run);
      for (final outcome in run.events) {
        final processed = live.apply(outcome);
        _told?.eventFolded(live.fold, processed: processed);
      }
      end(run, live);
    } else if (run.wasSent) {
      _showAsked(run);
      _sendAsGiven(run);
    }
  }

  /// Shows what [run], whose events are not held, was asked.
  void _showAsked(RunRecord run) {
    final question = _openingQuestion(run);
    _showQuestions(run, question);
    if ((question?.id, run.created) case (final id?, final created?)) {
      _shown = _shown.withMessageTime(id, created);
    }
  }

  /// The next send carries what [run] was sent and nothing it streamed.
  void _sendAsGiven(RunRecord run) => _sendNext(
        run,
        transcript: Transcript.sent(_messagesToSend(run), run.runId),
        state: run.state,
        incomplete: _wasSentIncompleteState(run),
      );

  /// The next send after [run] carries [transcript] and [state]. A run that
  /// was sent nothing, such as a refused one, changes neither.
  void _sendNext(
    RunRecord run, {
    required Transcript transcript,
    required Map<String, dynamic> state,
    required bool incomplete,
  }) {
    _incomplete[run.runId] = incomplete;
    if (_anySent && !run.wasSent) return;
    _anySent = _anySent || run.wasSent;
    _transcript = transcript;
    _state = state;
    _stateIncomplete = incomplete;
  }

  bool _wasSentIncompleteState(RunRecord run) =>
      _incomplete[run.parentRunId] ?? _stateIncomplete;

  /// Shows what [run], which could not be read, was asked, and a tile in place
  /// of its reply.
  void _showUnread(RunRecord run) {
    _previous = null;
    _showAsked(run);
    _shown = _shown.withAppendedMessage(
      DroppedEventMessage.create(
        id: 'dropped-${run.runId}-fetch',
        source: DropSource.decode,
        reason: run.fetchError.toString(),
        runId: run.runId,
        createdAt: run.created,
      ),
    );
    if (run.wasSent) _sendAsGiven(run);
    _covered[run.runId] = run.inputLength;
  }

  /// Shows what [run] was asked, and starts its fold. [end] takes the fold
  /// back once its events are applied.
  _LiveRun begin(RunRecord run) {
    final waited = _runResumedBy(run);
    final question = _openingQuestion(run);
    _showQuestions(run, question);

    final given = _messagesToSend(run);
    var opened = _shown.copyWith(
      toolCalls: const [],
      aguiState: run.state,
      aguiStateIncomplete: _wasSentIncompleteState(run),
      transcript: Transcript.sent(given, run.runId),
    );
    if (waited != null) {
      opened = _resumed(opened, waited, _toolResults(given));
      _shown = _shown.copyWith(
        messages: opened.messages,
        runOutcomes: opened.runOutcomes,
      );
    }
    final fold = RunFold.start(
      opened,
      runId: run.runId,
      userMessageId: question?.id,
      turnCitations: waited?.turnCitations ?? const TurnCitations.empty(),
      runCreated: run.created,
    );
    if (_untoldEnding case final ending?) {
      _told?.runEnded(waited == null ? ending : RunEnding.waitingOnClientTool);
    }
    _told?.runStarted(fold, continuesTurn: waited != null);
    return _LiveRun(this, fold, questionId: question?.id);
  }

  /// Takes back [live], the fold of [run]'s events that [begin] started, and
  /// records how the run ended.
  void end(RunRecord run, _LiveRun live) {
    final opened = live.opened;
    final localStatus = run.localStatus;
    final status = live.fold.conversation.status;
    final hasTerminal = status is! Running;
    _untoldEnding = switch (localStatus) {
      StoppedLocally() => RunEnding.cancelled,
      CutOffLocally() => RunEnding.failed,
      WaitingOnClientTool() => RunEnding.waitingOnClientTool,
      StreamingLocally() => null,
      null => _storedEnding(status),
    };

    var fold = live.fold;
    // A turn's sources resolve against the state its run ended with: a later
    // run clears the searches the turn's figures are read from.
    if (hasTerminal) {
      fold = fold.resolveTurn();
      // It ended by waiting on a client tool, and whatever ended the wait is
      // how the run ended.
      if (localStatus != null) {
        fold = fold.pausedForClientTools();
      }
    }
    fold = switch (localStatus) {
      StoppedLocally(:final at) =>
        fold.cancelled(at: at, terminalEvent: 'stopped'),
      CutOffLocally(:final detail) =>
        fold.failed(detail, terminalEvent: 'cutOff'),
      // The backend finished the run, so a run without a terminal event was
      // cut off.
      null when !hasTerminal => fold.failed(
          fold.cutOffDetail,
          terminalEvent: 'storedRunEndedWithoutTerminal',
        ),
      StreamingLocally() || WaitingOnClientTool() || null => fold,
    };
    if (!hasTerminal && localStatus is! StreamingLocally) {
      fold = fold.resolveTurn();
    }
    final ended = fold.conversation;

    // The backend sends the state that accounts for what a run streamed just
    // before its terminal event. One that receives a run's results without
    // that state, as haiku.rag does its evidence, can refuse the history.
    final kept =
        hasTerminal || localStatus is StreamingLocally ? ended : opened;
    _sendNext(
      run,
      transcript: kept.transcript,
      state: kept.aguiState,
      incomplete: kept.aguiStateIncomplete,
    );
    final leftOut = _leftOut.contains(run.runId);
    if (kept.transcript.messages.lastOrNull?.id case final id?
        when hasTerminal && !leftOut) {
      _ended.add((runId: run.runId, lastMessageId: id));
    }
    _covered[run.runId] = run.inputLength +
        (leftOut
            ? 0
            : kept.transcript.messages.length -
                opened.transcript.messages.length);
    _warnOnState(run, ended.aguiState);

    _shown = leftOut
        ? _markedLeftOut(run, ended).copyWith(activities: _shown.activities)
        : ended;
    // The fold dates the question from `RUN_STARTED`; a run stored without
    // one leaves it to the run's own time.
    if ((live.questionId, run.created) case (final id?, final created?)
        when localStatus is! StreamingLocally) {
      _shown = _shown.withMessageTime(id, created);
    }
    _previous = (
      fold: fold,
      waitsOnClientTool: status is Completed &&
          ended.toolCalls
              .skip(opened.toolCalls.length)
              .any((call) => call.status == ToolCallStatus.pending),
    );
  }

  /// [ended], where [run] left the thread, with the note that the model does
  /// not have its reply. A run that failed, was stopped, or said nothing keeps
  /// its own outcome, and one that a client tool's result resumes has none.
  Conversation _markedLeftOut(RunRecord run, Conversation ended) {
    final own = ended.runOutcomes[run.runId];
    if (own == null ||
        own.reason != TerminalReason.finished ||
        !_answered(run)) {
      return ended;
    }
    return ended.withRunOutcome(
      NoResponseTile.leftOut(
        runId: run.runId,
        thinkingText: own.thinkingText,
        createdAt: own.createdAt,
      ),
    );
  }

  /// Whether [run] answers the client-tool wait of the last run taken.
  bool resumes(RunRecord run) =>
      _answersTools(run.input) &&
      (_previous?.waitsOnClientTool ?? false) &&
      _previous?.fold.runId == run.parentRunId;

  /// The fold of the run whose client-tool wait [run] answers, or null when
  /// [run] starts a turn of its own.
  RunFold? _runResumedBy(RunRecord run) {
    if (!_answersTools(run.input)) return null;
    final previous = _previous;
    if (resumes(run)) return previous!.fold;
    _logger.warning(
      'replay: run ${run.runId} in thread $_threadId does not continue its '
      'parent; it starts a turn of its own.',
      attributes: {
        'threadId': _threadId,
        'runId': run.runId,
        'parentRunId': run.parentRunId,
        'previousRunId': previous?.fold.runId,
      },
    );
    return null;
  }

  /// Shows the user messages [run] was sent that the thread does not show
  /// yet. The last of them is [opening], the one that started the run.
  void _showQuestions(RunRecord run, TextMessage? opening) {
    if (opening == null) return;
    // A run that answers client tools repeats its turn's question. Any other
    // run asks a new one, because every send mints its message's id.
    if (_shownQuestions.contains(opening.id) && !_answersTools(run.input)) {
      _logger.error(
        'replay: run ${run.runId} in thread $_threadId repeats message '
        '${opening.id} without answering a tool; it is shown once.',
        attributes: {
          'threadId': _threadId,
          'runId': run.runId,
          'messageId': opening.id,
        },
      );
    }
    final last = _lastUserMessage(run.input);
    for (final raw in run.input) {
      if (raw is! Map<String, dynamic> || !isUserMessage(raw)) continue;
      // A message without an id is known by the run that asked it, which
      // shows it.
      if (_storedId(raw) == null && !identical(raw, last)) continue;
      final id = _userMessageId(raw, run.runId);
      if (!_shownQuestions.add(id)) continue;
      _shown = _shown.withAppendedMessage(
        id == opening.id ? opening : _userMessage(raw, run.runId),
      );
    }
  }

  /// The user message that started [run]: the last of its input. Null, and
  /// logged, when an input has none.
  TextMessage? _openingQuestion(RunRecord run) {
    final raw = _lastUserMessage(run.input);
    if (raw == null) {
      if (run.input.isNotEmpty) {
        _logger.warning(
          'replay: run ${run.runId} in thread $_threadId carries '
          '${run.inputLength} input message(s) but none from the user; '
          'the turn has no citations or message state.',
        );
      }
      return null;
    }
    if (_storedId(raw) == null) {
      _logger.warning(
        'replay: the user message initiating run ${run.runId} in thread '
        '$_threadId has no usable id; keying it to the run instead.',
      );
    }
    return _userMessage(raw, run.runId);
  }

  /// [raw], a stored user message, as the thread shows it. Undated: the fold
  /// dates it from the run's start.
  TextMessage _userMessage(Map<String, dynamic> raw, String runId) {
    final id = _userMessageId(raw, runId);
    final content = readUserMessageContent(
      raw['content'],
      logContext: 'message $id in run $runId of thread $_threadId',
    );
    final rawName = raw['name'];
    final name = rawName is String && rawName.isNotEmpty ? rawName : null;
    final parts = content.parts;
    if (parts != null) {
      if (parts.plainText.isNotEmpty || parts.hasAttachment) {
        return TextMessage.fromParts(
          id: id,
          parts: parts,
          runId: runId,
          name: name,
        );
      }
      _logger.error(
        'replay: the ordered content of message $id in run $runId of thread '
        '$_threadId carries neither an attachment nor any text; rendering it '
        'as an empty message.',
      );
    }
    return TextMessage.create(
      id: id,
      user: ChatUser.user,
      text: content.text,
      runId: runId,
      name: name,
    );
  }

  /// [run]'s input as the next send carries it.
  List<Message> _messagesToSend(RunRecord run) => [
        for (final raw in run.input)
          if (_messageToSend(raw, run) case final message?) message,
      ];

  Message? _messageToSend(Object? raw, RunRecord run) {
    if (raw is! Map<String, dynamic>) {
      _logger.warning(
        'replay: an item in the input of run ${run.runId} in thread '
        '$_threadId is not an object; it is not sent again.',
      );
      return null;
    }
    try {
      return Message.fromJson(raw);
    } on Object catch (error) {
      if (isUserMessage(raw)) {
        return userMessageToSend(_userMessage(raw, run.runId));
      }
      final role = raw['role'];
      _logger.warning(
        'replay: a message in the input of run ${run.runId} in thread '
        '$_threadId could not be read as '
        '${role is String ? 'a $role message' : 'a message'}; it is not sent '
        'again.',
        attributes: {
          'threadId': _threadId,
          'runId': run.runId,
          'failure': describeFailure(error),
        },
      );
      return null;
    }
  }

  /// Adds what [state], the state [run] ended with, warns of. Fail-soft: a
  /// warning must not cost the thread its history.
  void _warnOnState(RunRecord run, Map<String, dynamic> state) {
    try {
      _warnings.addAll(citationStateWarnings(state));
    } on Object catch (error, stackTrace) {
      _logger.error(
        'replay: thread state warnings failed for run ${run.runId} in thread '
        '$_threadId',
        stackTrace: stackTrace,
        attributes: {'failure': describeFailure(error)},
      );
    }
  }
}

/// How a run whose stored events left it in [status] ended, unless the run
/// after it continues its turn.
RunEnding _storedEnding(ConversationStatus status) => switch (status) {
      Completed() => RunEnding.completed,
      Cancelled() => RunEnding.cancelled,
      // Its events ran out before a terminal one: cut off.
      Failed() || Running() || Idle() => RunEnding.failed,
    };

/// [conversation] resumed from [waited], the fold of the run that waited on
/// client tools, by the run whose input supplied [results], as live resumes
/// it.
///
/// The waiting run's outcome is taken back, because it was waiting rather
/// than over. The tools it waited on are shown with their results. A result
/// with an `error` is a call that failed. The turn keeps its surfaces.
Conversation _resumed(
  Conversation conversation,
  RunFold waited,
  List<ToolMessage> results,
) {
  final calls = waited.conversation.toolCalls;
  final executed = <String, ToolCallInfo>{};
  for (final result in results) {
    final call = calls.lastWhereOrNull(
      (call) =>
          call.id == result.toolCallId && call.status == ToolCallStatus.pending,
    );
    if (call == null) continue;
    executed[call.id] = call.copyWith(
      status: result.error == null
          ? ToolCallStatus.completed
          : ToolCallStatus.failed,
      result: result.content,
    );
  }
  final resumed = conversation.withoutRunOutcome(waited.runId).copyWith(
    toolCalls: [for (final call in calls) executed[call.id] ?? call],
    activities: waited.conversation.activities,
  );
  if (executed.isEmpty) return resumed;
  return resumed.withAppendedMessage(
    ToolCallMessage.fromExecuted(
      runId: waited.runId,
      toolCalls: executed.values.toList(),
      createdAt: waited.undatedRowTime,
    ),
  );
}

Map<String, dynamic>? _lastUserMessage(List<Object?> input) =>
    input.lastWhereOrNull(isUserMessage) as Map<String, dynamic>?;

/// The id of [raw], a user message in run [runId]'s input. A missing or blank
/// one falls back to the run's id, which no two runs share.
String _userMessageId(Map<String, dynamic> raw, String runId) =>
    _storedId(raw) ?? 'user-$runId';

/// The id [raw] was stored with, or null when it is missing or blank.
String? _storedId(Map<String, dynamic> raw) => switch (raw['id']) {
      final String id when id.isNotEmpty => id,
      _ => null,
    };

/// Whether [input] ends with a tool message, as the input of a run that
/// answers client tools does.
bool _answersTools(List<Object?> input) => isToolMessage(input.lastOrNull);

/// The tool messages that end [given], in order. For a client tool each is the
/// only record of its result.
///
/// Only the tail is read: every input repeats the thread's earlier results,
/// and a server that numbers its calls per response reuses ids, so an earlier
/// result would answer a later call that reuses its id.
List<ToolMessage> _toolResults(List<Message> given) => given.reversed
    .takeWhile((message) => message is ToolMessage)
    .cast<ToolMessage>()
    .toList()
    .reversed
    .toList();

/// Ids of the messages in [input] and of the calls they carry.
Set<String> _idsIn(List<Object?> input) => {
      for (final raw in input)
        if (raw is Map<String, dynamic>) ...[
          if (raw['id'] case final String id) id,
          if (raw['toolCalls'] ?? raw['tool_calls'] case final List<Object?> c)
            for (final call in c)
              if (call case {'id': final String id}) id,
        ],
    };

/// Ids of the messages [events] opened, or of the calls when they opened no
/// message. A server that numbers its calls per response reuses call ids, so a
/// call says which run it is of only when nothing else does.
Set<String> _outputIds(List<DecodeOutcome> events) {
  final decoded = [
    for (final outcome in events)
      if (outcome is DecodedEvent) outcome.event,
  ];
  final messages = {
    for (final event in decoded)
      if (event is TextMessageStartEvent) event.messageId,
  };
  if (messages.isNotEmpty) return messages;
  return {
    for (final event in decoded)
      if (event is ToolCallStartEvent) event.toolCallId,
  };
}

/// The `activityType` of an activity that carries a surface.
const _surfaceActivityType = 'a2ui-surface';

/// Whether [run] streamed an answer: text or a surface.
bool _answered(RunRecord run) => run.events.any(
      (outcome) =>
          outcome is DecodedEvent &&
          switch (outcome.event) {
            TextMessageContentEvent(:final delta) => delta.trim().isNotEmpty,
            ActivitySnapshotEvent(:final activityType) =>
              activityType == _surfaceActivityType,
            _ => false,
          },
    );
