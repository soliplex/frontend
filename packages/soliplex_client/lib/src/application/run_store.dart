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

  /// See [ThreadHistory.documentFilter].
  final String? documentFilter;

  /// See [ThreadHistory.databaseSources].
  final List<String>? databaseSources;

  /// What is wrong with the stored document and database selection.
  final Set<ThreadStateWarning> scopeWarnings;

  /// The usage of the newest run that measured the context.
  final RunUsage? latestUsage;

  /// See [ThreadHistory.unusedInitialRunId].
  final String? unusedInitialRunId;
}

/// A thread's runs, oldest first, and the history they come to.
class RunStore {
  /// Holds [records], thread [threadId]'s runs in creation order.
  RunStore(
    this.threadId, {
    required ThreadListing listing,
    required List<RunRecord> records,
  })  : _listing = listing,
        records = _trimmed(records);

  /// The thread whose runs these are.
  final String threadId;

  /// The runs, oldest first. Only the newest that was sent something keeps
  /// its whole input.
  final List<RunRecord> records;

  final ThreadListing _listing;

  /// What the thread shows, and what its next send carries. [observer] is
  /// told each run that was read, as it is folded.
  ThreadHistory history({required RunFoldObserver? observer}) => _Walk(
        threadId,
        records,
        _listing,
        observer == null
            ? null
            : GuardedRunFoldObserver(
                observer,
                threadId: threadId,
                logger: _logger,
              ),
      ).history();
}

/// Index of the newest of [records] that was sent something, or -1. Its input
/// is the conversation as the model last had it.
int _tipIndexOf(List<RunRecord> records) =>
    records.lastIndexWhere((run) => run.wasSent);

/// [records] with each run older than the tip trimmed.
List<RunRecord> _trimmed(List<RunRecord> records) {
  final tip = _tipIndexOf(records);
  return List.unmodifiable([
    for (final (index, run) in records.indexed)
      if (index < tip) run.toTrimmed() else run,
  ]);
}

/// Folds a thread's runs in order, once.
///
/// Each run starts from the state it was sent, on the messages shown before
/// it. An older run whose output is missing from the tip's input is outside
/// the conversation: its reply is not shown, because the model does not have
/// it.
class _Walk {
  _Walk(this._threadId, this._records, this._listing, this._told)
      : _tipIndex = _tipIndexOf(_records),
        _shown = Conversation.empty(threadId: _threadId);

  final String _threadId;
  final List<RunRecord> _records;
  final ThreadListing _listing;
  final GuardedRunFoldObserver? _told;

  final int _tipIndex;
  late final RunRecord? _tip = _tipIndex < 0 ? null : _records[_tipIndex];
  late final Set<String> _idsInTip = _idsIn(_tip?.input ?? const []);

  /// Questions of runs that were not read. A later input repeats them, and
  /// they are left out with their run: [ThreadHistory.runs] does not name it,
  /// so a reader keeps its own copy of the question.
  late final Set<String> _unreadQuestions = {
    for (final run in _records)
      if (!run.wasRead)
        if (_lastUserMessage(run.input) case final raw?)
          _userMessageId(raw, run.runId),
  };

  /// What the thread shows so far.
  Conversation _shown;

  /// Ids of the user messages in [_shown].
  final Set<String> _shownQuestions = {};

  /// What the next send carries.
  Transcript _transcript = const Transcript();
  Map<String, dynamic> _state = const {};
  bool _stateIncomplete = false;

  late final Set<ThreadStateWarning> _warnings = {..._listing.scopeWarnings};

  /// Whether each run ended with an incomplete state, which the state sent to
  /// a run it is the parent of then is too.
  final Map<String, bool> _endedIncomplete = {};

  /// How many messages the measured run counted, once it is reached.
  int? _covered;

  /// The last run in the conversation, and whether it waits on a client tool.
  /// Null after a run that could not be read.
  ({RunFold fold, bool waitsOnClientTool})? _previous;

  /// How the run folded last ended, untold until the next run starts: only
  /// then is it known whether it waited on a client tool.
  RunEnding? _untoldEnding;

  ThreadHistory history() {
    for (final (index, run) in _records.indexed) {
      if (!run.finished) continue;
      if (run.fetchError == null) {
        _fold(run, inConversation: _isInConversation(index));
      } else {
        _showUnread(run);
      }
    }
    if (_untoldEnding case final ending?) _told?.runEnded(ending);

    final runInProgress = _runInProgress();
    if (_tip case final tip? when !tip.finished) {
      // A followed run's question is added by whoever follows it.
      final question =
          runInProgress == null ? null : _lastUserMessage(tip.input);
      _sendAsGiven(
        tip,
        question == null
            ? tip.input
            : tip.input.takeWhile((raw) => !identical(raw, question)),
      );
    }

    return ThreadHistory(
      messages: _shown.messages,
      aguiState: _state,
      aguiStateIncomplete: _stateIncomplete,
      messageStates: _shown.messageStates,
      runs: [
        for (final run in _records)
          if (run.wasRead) RunEventBundle(runId: run.runId),
      ],
      runOutcomes: _shown.runOutcomes,
      documentFilter: _listing.documentFilter,
      databaseSources: _listing.databaseSources,
      storedStateWarnings: _warnings,
      transcript: _transcript,
      latestMeasurement: _measurement(),
      runInProgress: runInProgress,
      unusedInitialRunId: _listing.unusedInitialRunId,
      records: _records,
    );
  }

  MeasuredRun? _measurement() {
    final usage = _listing.latestUsage;
    if (usage == null) return null;
    final covered = _covered;
    if (covered == null) {
      _logger.warning(
        'Measured run was not replayed; its count is taken to cover the '
        'whole transcript',
        attributes: {'threadId': _threadId, 'runId': usage.runId},
      );
    }
    return MeasuredRun(
      usage: usage,
      coveredMessages: covered ?? _transcript.messages.length,
    );
  }

  /// The newest run while it is still going, unless the thread already shows
  /// its question: it then resumes that question's turn after a client tool,
  /// or asks it a second time, and following it does neither.
  RunInProgress? _runInProgress() {
    final run = _records.lastOrNull;
    if (run == null || run.finished) return null;
    final question = _openingQuestion(run);
    if (question == null) return null;
    if (_shownQuestions.contains(question.id)) {
      _logger.info(
        'replay: the run in progress repeats a message the thread already '
        'holds; it is not followed.',
        attributes: {'threadId': _threadId, 'runId': run.runId},
      );
      return null;
    }
    return RunInProgress(runId: run.runId, userMessage: question);
  }

  /// Whether the model has what the run at [index] said. One that streamed no
  /// message or call has nothing the tip could be missing.
  bool _isInConversation(int index) {
    if (index >= _tipIndex) return true;
    final output = _outputIds(_records[index].events);
    return output.isEmpty || output.any(_idsInTip.contains);
  }

  /// The next send carries [messages], from [run]'s input, and the state it
  /// was sent.
  void _sendAsGiven(RunRecord run, Iterable<Object?> messages) {
    _transcript = Transcript.sent(_messagesToSend(messages, run), run.runId);
    _state = run.state;
    _stateIncomplete = _wasSentIncompleteState(run);
  }

  bool _wasSentIncompleteState(RunRecord run) =>
      _endedIncomplete[run.parentRunId] ?? false;

  /// Shows a tile in place of [run], which could not be read.
  void _showUnread(RunRecord run) {
    _logger.error(
      'replay: run ${run.runId} in thread $_threadId could not be fetched.',
      error: run.fetchError,
      stackTrace: run.fetchStackTrace,
    );
    _previous = null;
    _shown = _shown.withAppendedMessage(
      DroppedEventMessage.create(
        id: 'dropped-${run.runId}-fetch',
        source: DropSource.decode,
        reason: run.fetchError.toString(),
        runId: run.runId,
        createdAt: run.created,
      ),
    );
    if (identical(run, _tip)) _sendAsGiven(run, run.input);
    if (run.runId == _listing.latestUsage?.runId) {
      _covered = run.inputLength;
      // The count includes what the run replied, which the transcript does
      // not have.
      _logger.warning(
        'Measured run was replayed without its events; its count covers '
        'messages the transcript does not carry',
        attributes: {'threadId': _threadId, 'runId': run.runId},
      );
    }
  }

  void _fold(RunRecord run, {required bool inConversation}) {
    final waited = _runResumedBy(run);
    final question = _openingQuestion(run);
    _showQuestions(run, question);

    final given = _messagesToSend(run.input, run);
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
    if (!inConversation) {
      opened = opened.copyWith(messages: const [], activities: const []);
    }

    var fold = RunFold.start(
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
    for (final event in run.events) {
      final applied = fold.apply(event);
      fold = applied.fold;
      _told?.eventFolded(fold, processed: applied.processed);
    }

    final status = fold.conversation.status;
    _untoldEnding = _storedEnding(status);
    // The backend finished the run, so a run without a terminal event was cut
    // off. Live records a stream that ends this way as a failure too.
    final cutOff = status is Running;
    if (cutOff) {
      fold = fold.failed(
        fold.cutOffDetail,
        terminalEvent: 'storedRunEndedWithoutTerminal',
      );
    }
    // Against the state this run ended with: a later run clears the searches
    // the turn's figures are read from.
    fold = fold.resolveTurn();
    final ended = fold.conversation;

    _endedIncomplete[run.runId] = ended.aguiStateIncomplete;
    if (run.runId == _listing.latestUsage?.runId) {
      final streamed =
          ended.transcript.messages.length - opened.transcript.messages.length;
      _covered = run.inputLength + streamed;
    }
    if (identical(run, _tip)) {
      final kept = cutOff ? opened : ended;
      _transcript = kept.transcript;
      _state = kept.aguiState;
      _stateIncomplete = kept.aguiStateIncomplete;
    }
    _warnOnState(run, ended.aguiState);

    if (!inConversation) {
      _showLeftOut(run, ended.runOutcomes[run.runId]);
      return;
    }
    _shown = ended;
    // The fold dates the question from `RUN_STARTED`; a run stored without
    // one leaves it to the run's own time.
    if ((question?.id, run.created) case (final id?, final created?)) {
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

  /// Records a tile for [run], whose reply the model does not have. [own] is
  /// how it ended. That stands when it failed or streamed no reply. Otherwise
  /// the tile says stopped, as a run whose reply was given up is.
  void _showLeftOut(RunRecord run, NoResponseTile? own) {
    final standsAlone = own != null &&
        (own.reason == TerminalReason.failed || !_streamedText(run.events));
    _shown = _shown.withRunOutcome(
      standsAlone
          ? own
          : NoResponseTile.cancelled(
              runId: run.runId,
              thinkingText: '',
              createdAt: own?.createdAt ?? run.created,
            ),
    );
  }

  /// The fold of the run whose client-tool wait [run] answers, or null when
  /// [run] starts a turn of its own.
  RunFold? _runResumedBy(RunRecord run) {
    if (!_answersTools(run.input)) return null;
    final previous = _previous;
    if (previous != null &&
        previous.waitsOnClientTool &&
        previous.fold.runId == run.parentRunId) {
      return previous.fold;
    }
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
    for (final raw in run.input) {
      if (raw is! Map<String, dynamic> || !isUserMessage(raw)) continue;
      final id = _userMessageId(raw, run.runId);
      if (id != opening.id && _unreadQuestions.contains(id)) continue;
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
    final id = raw['id'];
    if (id is! String || id.isEmpty) {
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

  /// [input], messages of [run]'s input, as the next send carries them.
  List<Message> _messagesToSend(Iterable<Object?> input, RunRecord run) => [
        for (final raw in input)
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
/// with an `error` is a call that failed.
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
String _userMessageId(Map<String, dynamic> raw, String runId) {
  final id = raw['id'];
  return id is String && id.isNotEmpty ? id : 'user-$runId';
}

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

/// Ids of the messages and calls [events] opened.
Set<String> _outputIds(List<DecodeOutcome> events) => {
      for (final outcome in events)
        if (outcome is DecodedEvent)
          if (outcome.event
              case TextMessageStartEvent(messageId: final id) ||
                  ToolCallStartEvent(toolCallId: final id))
            id,
    };

bool _streamedText(List<DecodeOutcome> events) => events.any(
      (outcome) =>
          outcome is DecodedEvent && outcome.event is TextMessageStartEvent,
    );
