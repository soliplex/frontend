import 'package:soliplex_client/src/api/mappers.dart';
import 'package:soliplex_client/src/application/decode_outcome.dart';
import 'package:soliplex_client/src/application/rag_snapshot.dart'
    show ragSourcesKey, ragStateKey;
import 'package:soliplex_client/src/application/run_fold_observer.dart';
import 'package:soliplex_client/src/application/run_record.dart';
import 'package:soliplex_client/src/application/run_store.dart';
import 'package:soliplex_client/src/domain/rag_document.dart';
import 'package:soliplex_client/src/domain/run_usage.dart';
import 'package:soliplex_client/src/domain/thread_history.dart';
import 'package:soliplex_client/src/domain/thread_state_warning.dart';
import 'package:soliplex_client/src/errors/exceptions.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

final Logger _logger = LogManager.instance.getLogger('soliplex_client.replay');

/// What fetching one run yielded: its events, or none and the error that kept
/// them from being read.
typedef FetchedRun = ({
  List<DecodeOutcome> events,
  SoliplexException? fetchError,
  StackTrace? fetchStackTrace,
});

/// Builds the history of thread [threadId] from its listing, [thread],
/// fetching each finished run's events through [fetchRun]. No unfinished run
/// is fetched; the newest may be reported as [ThreadHistory.runInProgress],
/// read from the listing alone.
///
/// Throws [MalformedResponseException] when the listing's `runs` has an
/// unexpected shape. Whatever [fetchRun] throws fails the whole history; a
/// run becomes a drop tile only when [fetchRun] returns its failure as the
/// [FetchedRun]'s `fetchError`.
Future<ThreadHistory> assembleThreadHistory(
  Map<String, dynamic> thread,
  String threadId,
  Future<FetchedRun> Function(String runId) fetchRun, {
  required RunFoldObserver? observer,
}) async {
  // Envelope-level shape drift (`runs` arrives as a list/scalar instead
  // of a map) is a backend bug — retry can't fix it. Throw so the UI
  // surfaces a non-retryable error rather than rendering an empty
  // thread (which is indistinguishable from a fresh thread). Null /
  // missing stays a legitimate empty thread.
  final rawRuns = thread['runs'];
  if (rawRuns != null && rawRuns is! Map<String, dynamic>) {
    throw MalformedResponseException(
      message: 'Thread history `runs` field has unexpected shape: '
          '${rawRuns.runtimeType}',
    );
  }
  final runs =
      rawRuns is Map<String, dynamic> ? rawRuns : const <String, dynamic>{};
  if (runs.isEmpty) return ThreadHistory(messages: const []);
  final newest = runs.entries.last;
  final listing = ThreadListing(
    documentFilter: _extractLatestDocumentFilter(runs),
    databaseSources: _extractLatestDatabaseSources(runs),
    scopeWarnings: {
      if (_latestScopeUnreadable(runs)) ThreadStateWarning.scopeUnreadable,
    },
    latestUsage: _extractLatestUsage(runs),
    unusedInitialRunId:
        runs.length == 1 ? _unusedRunId(newest, threadId) : null,
  );

  // The listing is in creation order: the backend lists a thread's runs
  // ordered by `created`. Runs are fetched together, and `Future.wait` keeps
  // their order.
  final listed = [
    for (final MapEntry(:key, :value) in runs.entries)
      if (_listedRun(key, value, threadId, isNewest: key == newest.key)
          case final run?)
        run,
  ];
  final records = await Future.wait([
    for (final run in listed)
      if (run.wasRead) _read(run, fetchRun) else Future.value(run),
  ]);
  return RunStore(threadId, listing: listing, records: records)
      .history(observer: observer);
}

/// [listed] with the events [fetchRun] reads for it, or the failure that kept
/// them from being read.
Future<RunRecord> _read(
  RunRecord listed,
  Future<FetchedRun> Function(String runId) fetchRun,
) async {
  final fetched = await fetchRun(listed.runId);
  return RunRecord(
    runId: listed.runId,
    parentRunId: listed.parentRunId,
    input: listed.input,
    state: listed.state,
    events: fetched.events,
    created: listed.created,
    finished: listed.finished,
    fetchError: fetched.fetchError,
    fetchStackTrace: fetched.fetchStackTrace,
  );
}

/// The record of the run listed under [key] as [value], before its events are
/// read. A finished run whose entry is malformed carries the error that says
/// so, so it shows as a tile rather than going missing. Null for an
/// unfinished run with no usable id, which nothing can follow.
RunRecord? _listedRun(
  String key,
  Object? value,
  String threadId, {
  required bool isNewest,
}) {
  final created = _runCreated(value, key, threadId);
  RunRecord malformed(String message) => RunRecord(
        runId: key,
        parentRunId: null,
        input: const [],
        state: const {},
        events: const [],
        created: created,
        finished: true,
        fetchError: MalformedResponseException(message: message),
      );
  if (value is! Map<String, dynamic>) {
    return malformed(
      'Run entry $key has unexpected shape: ${value.runtimeType}',
    );
  }
  final finished = value['finished'] != null;
  if (!finished && !isNewest && value['run_input'] != null) {
    _logger.warning(
      'replay: an unfinished run is older than a later run in the thread; it '
      'is not shown or followed.',
      attributes: {'threadId': threadId, 'runId': key},
    );
  }
  final runId = value['run_id'];
  // Blank is rejected alongside the wrong type: a run id stands in for a
  // missing message id, where two runs sharing one would show one message.
  if (runId is! String || runId.isEmpty) {
    if (finished) {
      final got = runId is String ? 'an empty String' : '${runId.runtimeType}';
      return malformed('Run entry $key missing `run_id` (got $got)');
    }
    if (isNewest && value['run_input'] != null) {
      _logger.warning(
        'replay: the newest run has no usable `run_id`; it is not followed.',
        attributes: {'threadId': threadId, 'runId': key},
      );
    }
    return null;
  }
  final parentRunId = value['parent_run_id'];
  if (parentRunId != null && parentRunId is! String) {
    _logger.warning(
      'replay: run $runId in thread $threadId has `parent_run_id` as '
      '${parentRunId.runtimeType}, not a string; it is read as no parent.',
      attributes: {'threadId': threadId, 'runId': runId},
    );
  }
  return RunRecord(
    runId: runId,
    parentRunId: parentRunId is String ? parentRunId : null,
    input: _inputMessages(value, threadId, runId),
    state: switch (value) {
      {'run_input': {'state': final Map<String, dynamic> state}} => state,
      _ => const {},
    },
    events: const [],
    created: created,
    finished: finished,
  );
}

/// The id of [run] when it is unfinished and was never sent input, so a send
/// can still run on it.
String? _unusedRunId(MapEntry<String, dynamic> run, String threadId) {
  final value = run.value;
  if (value is! Map<String, dynamic> ||
      value['finished'] != null ||
      value['run_input'] != null) {
    return null;
  }
  final runId = value['run_id'];
  if (runId is String && runId.isNotEmpty) return runId;
  _logger.warning(
    "replay: the thread's unused initial run has no usable `run_id`; the "
    'next send creates a run of its own.',
    attributes: {
      'threadId': threadId,
      'runId': run.key,
      'got': runId is String ? 'an empty String' : '${runId.runtimeType}',
    },
  );
  return null;
}

/// The messages run [runId] was sent, from its listing entry [run]. Absent is
/// normal for a run that was sent nothing; any other shape is logged, because
/// this is the only place it is visible.
List<Object?> _inputMessages(
  Map<String, dynamic> run,
  String threadId,
  String runId,
) {
  final runInput = run['run_input'];
  if (runInput is! Map<String, dynamic>) {
    if (runInput != null) {
      _logger.warning(
        'replay: run $runId in thread $threadId has `run_input` as '
        '${runInput.runtimeType}, not an object; its user message and tool '
        'results are lost, and with the message the citations for that turn.',
      );
    }
    return const [];
  }
  final messages = runInput['messages'];
  if (messages is List) return messages;
  if (messages != null) {
    _logger.warning(
      'replay: run $runId in thread $threadId has `run_input.messages` as '
      '${messages.runtimeType}, not a list; its user message and tool '
      'results are lost, and with the message the citations for that turn.',
    );
  }
  return const [];
}

/// The events of [rawRun], the GET of run [runId] in thread [threadId].
///
/// An item that is not an object becomes a [DecodeFailed], so it shows as a
/// drop tile. `events` not being a list at all leaves no item to show one
/// for, so it is logged.
List<DecodeOutcome> runEventsFromJson(
  Map<String, dynamic> rawRun,
  String threadId,
  String runId,
) {
  final rawEvents = rawRun['events'];
  if (rawEvents is! List) {
    // Absent is normal for a run that streamed nothing.
    if (rawEvents != null) {
      _logger.warning(
        'replay: run $runId in thread $threadId has `events` as '
        '${rawEvents.runtimeType}, not a list; the run replays as empty.',
      );
    }
    return const [];
  }
  return List.unmodifiable([
    for (final event in rawEvents)
      if (event is Map<String, dynamic>)
        decodeMapSafely(event)
      else
        DecodeFailed(
          FormatException(
            'Non-object item in AG-UI events: ${event.runtimeType}',
          ),
          event,
          StackTrace.current,
        ),
  ]);
}

/// The `document_filter` from the newest run that carries one in its
/// persisted input state. The backend returns runs in ascending creation
/// order (`Thread.runs` is `order_by="Run.created"`), and that order is
/// preserved through the JSON dict into [runs], so the last entry carrying
/// the key is the newest — no dependence on any per-run `created` value.
/// Each run stores the complete filter it was sent (the client re-asserts it
/// every run; the backend keeps no merged state), so the newest run's value
/// IS the current filter — there is nothing to accumulate. An explicit null
/// on the newest carrying run means "cleared" and wins over older runs.
/// A run whose input or state is not a map is skipped; a newest value that
/// is neither null nor a string reads as null, which
/// [_latestScopeUnreadable] flags.
String? _extractLatestDocumentFilter(Map<String, dynamic> runs) {
  final filter = _latestStateValue(runs, 'document_filter');
  return filter is String ? filter : null;
}

/// The `sources` from the newest run whose input state carries one, or
/// null.
///
/// Each namespace a selection is written to is sent the part of it that
/// namespace lists. A room's skills cover one database set, so each carries
/// the same list and the first found speaks for the run — `rag` first, for a
/// room with several. A room with only the analysis skill has it under
/// `analysis` alone.
///
/// A list with a non-string entry reads as null: the selector cannot have
/// sent it, and "every database" is the reading that loses nothing.
List<String>? _extractLatestDatabaseSources(Map<String, dynamic> runs) {
  final sources = _latestStateValue(runs, ragSourcesKey, anyNamespace: true);
  if (sources is! List || sources.isEmpty) return null;
  final names = <String>[];
  for (final entry in sources) {
    if (entry is! String) return null;
    names.add(entry);
  }
  return names;
}

/// Whether the newest run's saved `document_filter` or `sources` is one the
/// selection UI cannot hydrate, so it starts from no document or every
/// database. A filter is unreadable when it is neither null nor a string,
/// or a non-empty string [parseDocumentFilter] finds no id in; an empty one
/// is no filter to haiku.rag, as it is to the UI. `sources` is unreadable
/// when it is neither null nor a list of names.
bool _latestScopeUnreadable(Map<String, dynamic> runs) {
  final filter = _latestStateValue(runs, 'document_filter');
  final sources = _latestStateValue(runs, ragSourcesKey, anyNamespace: true);
  final filterUnreadable = filter != null &&
      (filter is! String ||
          (filter.isNotEmpty && parseDocumentFilter(filter).isEmpty));
  final sourcesUnreadable =
      sources != null && (sources is! List || sources.any((s) => s is! String));
  return filterUnreadable || sourcesUnreadable;
}

/// The value under [key] in the newest run's `run_input.state.rag` that
/// carries the key at all — a run carrying it as `null` is an answer, not a
/// run to skip past. With [anyNamespace], a run is also read through any
/// other namespace carrying the key when `rag` does not.
Object? _latestStateValue(
  Map<String, dynamic> runs,
  String key, {
  bool anyNamespace = false,
}) {
  for (final entry in runs.entries.toList().reversed) {
    final value = entry.value;
    if (value is! Map<String, dynamic>) continue;
    final runInput = value['run_input'];
    if (runInput is! Map<String, dynamic>) continue;
    final state = runInput['state'];
    if (state is! Map<String, dynamic>) continue;
    final namespaces = [
      state[ragStateKey],
      if (anyNamespace)
        for (final other in state.entries)
          if (other.key != ragStateKey) other.value,
    ];
    for (final namespace in namespaces) {
      if (namespace is! Map<String, dynamic>) continue;
      if (!namespace.containsKey(key)) continue;
      return namespace[key];
    }
  }
  return null;
}

/// The newest run's usage that measured the context, or null.
///
/// Walks runs newest-first and stops at the first with a
/// `final_input_tokens`, so a run the model never answered — which records
/// no usage, or one without a count — is skipped in favour of the one
/// before it.
///
/// Newest is by the order [runs] lists them, which is creation order, as for
/// the document filter. An unfinished run is read: its usage is written
/// once, when the stream completes, so a row that exists is a whole
/// measurement.
///
/// A record that is not an object, whose count is not an integer, or whose
/// run has no `run_id` ends the walk instead of continuing it. The
/// thread's messages must not fail to load over an indicator, but an
/// unreadable record may hold the newest count, and nothing tells it apart
/// from a run that measured nothing. So the walk stops rather than present
/// an older count as the one that stands.
RunUsage? _extractLatestUsage(Map<String, dynamic> runs) {
  for (final entry in runs.entries.toList().reversed) {
    final value = entry.value;
    if (value is! Map<String, dynamic>) continue;
    final usage = value['usage'];
    // A run the model never answered recorded no usage, or one without a
    // count; the run before it still stands.
    if (usage == null ||
        (usage is Map<String, dynamic> &&
            usage['final_input_tokens'] == null)) {
      continue;
    }
    final runId = value['run_id'];
    if (usage is Map<String, dynamic> &&
        usage['final_input_tokens'] is int &&
        runId is String &&
        runId.isNotEmpty) {
      return runUsageFromJson(runId, usage);
    }
    // The thread reports no measurement from here, which on its own
    // reads as a thread nobody has counted. This says the record was
    // there and could not be read, and names which one.
    _logger.warning(
      'Usage record could not be read; the thread reports none',
      attributes: {'runId': entry.key},
    );
    return null;
  }
  return null;
}

/// Resolves a run map's `created` to a UTC [DateTime] via [parseTimestamp]
/// (which reads a naive ISO-8601 string as UTC), or null when the field is
/// absent. A present-but-wrong-shaped or malformed value logs a warning and
/// resolves to null, leaving the run's replayed messages without a displayed
/// timestamp rather than substituting a client `now()`.
DateTime? _runCreated(dynamic runData, String runId, String threadId) {
  if (runData is! Map<String, dynamic>) return null;
  final created = runData['created'];
  if (created == null) return null;
  if (created is! String) {
    _logger.warning(
      'replay: run $runId in thread $threadId has a non-string `created` '
      '(${created.runtimeType}); resolving to no timestamp.',
    );
    return null;
  }
  try {
    return parseTimestamp(created);
  } on FormatException catch (error, stackTrace) {
    // Expected shape drift: a malformed `created` string. Routine — warn
    // and resolve to no timestamp. The error carries only the `created`
    // string, with a `Z` appended when it names no zone. The backend stamps
    // it, it is no secret, and it is what makes the record actionable.
    _logger.warning(
      'replay: run $runId in thread $threadId has a malformed `created` '
      'timestamp; resolving to no timestamp.',
      error: error,
      stackTrace: stackTrace,
    );
    return null;
  } on Object catch (error, stackTrace) {
    // parseTimestamp is documented to throw only FormatException; anything
    // else is an unexpected contract break worth a louder signal. Still
    // resolve to null so one run never aborts the whole history replay.
    _logger.error(
      'replay: run $runId in thread $threadId threw unexpectedly parsing '
      '`created`; resolving to no timestamp.',
      error: error,
      stackTrace: stackTrace,
    );
    return null;
  }
}
