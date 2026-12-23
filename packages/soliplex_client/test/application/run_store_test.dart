import 'package:soliplex_client/soliplex_client.dart';
import 'package:soliplex_client/src/application/run_store.dart'
    show ThreadListing;
import 'package:soliplex_logging/soliplex_logging.dart';
import 'package:test/test.dart';

const _threadId = 'thread-1';

Message _question(String id) => UserMessage(id: id, content: 'Ask $id');

/// What run [runId] streams: a reply under the id `a-<runId>`.
List<BaseEvent> _reply(String runId, {bool ends = true}) => [
      RunStartedEvent(threadId: _threadId, runId: runId),
      TextMessageStartEvent(messageId: 'a-$runId'),
      TextMessageContentEvent(messageId: 'a-$runId', delta: 'Reply'),
      TextMessageEndEvent(messageId: 'a-$runId'),
      if (ends) RunFinishedEvent(threadId: _threadId, runId: runId),
    ];

/// What run [runId] streams when it ends by calling a client tool.
List<BaseEvent> _call(String runId) => [
      RunStartedEvent(threadId: _threadId, runId: runId),
      ToolCallStartEvent(toolCallId: 'c-$runId', toolCallName: 'weather'),
      ToolCallEndEvent(toolCallId: 'c-$runId'),
      RunFinishedEvent(threadId: _threadId, runId: runId),
    ];

/// Run [runId] as the backend lists it, asked `u-<runId>`.
RunRecord _stored(
  String runId, {
  bool finished = true,
  SoliplexException? fetchError,
}) =>
    RunRecord(
      runId: runId,
      parentRunId: null,
      input: [_question('u-$runId').toJson()],
      state: const {},
      events: [
        if (finished && fetchError == null)
          for (final event in _reply(runId)) DecodedEvent(event, const {}),
      ],
      created: DateTime.utc(2026),
      finished: finished,
      fetchError: fetchError,
    );

RunStore _read(List<RunRecord> records) =>
    RunStore(_threadId, records: records);

void _open(RunStore store, String runId, List<BaseEvent> events) {
  store.open(
    runId: runId,
    parentRunId: null,
    messages: [_question('u-$runId')],
    state: const {},
  );
  for (final event in events) {
    store.add(runId, DecodedEvent(event, const {}));
  }
}

List<String?> _sent(ThreadHistory history) =>
    [for (final message in history.transcript.messages) message.id];

List<String> _shown(ThreadHistory history) =>
    [for (final message in history.messages) message.id];

void main() {
  late RunStore store;

  setUp(() => store = RunStore(_threadId));

  group('RunStore.merge', () {
    final read = _stored('run-1');
    final unread = _stored(
      'run-1',
      fetchError: const NetworkException(message: 'connection reset'),
    );
    final unfinished = _stored('run-1', finished: false);
    final stopped = StoppedLocally(DateTime.utc(2026));

    /// Whether the record held as [localStatus], after [events], outlasts
    /// [other].
    bool keeps(
      LocalRunStatus? localStatus,
      List<BaseEvent> events,
      RunRecord other,
    ) {
      _open(store, 'run-1', events);
      store
        ..setLocalStatus('run-1', localStatus)
        ..merge(_read([other]));
      return !identical(store.records.single, other);
    }

    final partial = _reply('run-1', ends: false);
    final whole = _reply('run-1');
    final cases = <(String, LocalRunStatus?, List<BaseEvent>, RunRecord, bool)>[
      (
        'streaming, over the full run',
        const StreamingLocally(),
        partial,
        read,
        true
      ),
      (
        'waiting, over the full run',
        const WaitingOnClientTool(),
        whole,
        read,
        true
      ),
      ('stopped, over the full run', stopped, partial, read, true),
      (
        'cut off, not over the full run',
        const CutOffLocally('x'),
        partial,
        read,
        false
      ),
      (
        'cut off, over an unread run',
        const CutOffLocally('x'),
        partial,
        unread,
        true
      ),
      ('ended, over the same run read', null, whole, read, true),
      ('ended, over an unread run', null, whole, unread, true),
      ('ended, over an unfinished run', null, whole, unfinished, true),
    ];
    for (final (name, localStatus, events, other, kept) in cases) {
      test('${kept ? 'keeps' : 'replaces'} a run $name', () {
        expect(keeps(localStatus, events, other), kept);
      });
    }

    test('keeps a held run that the listing does not have yet', () {
      _open(store, 'run-2', _reply('run-2'));

      store.merge(_read([_stored('run-1')]));

      expect([for (final run in store.records) run.runId], ['run-1', 'run-2']);
    });
  });

  test('a stopped run shows what it streamed and sends none of it', () {
    _open(store, 'run-1', _reply('run-1', ends: false));

    store.setLocalStatus('run-1', StoppedLocally(DateTime.utc(2026)));

    expect(_shown(store.history), ['u-run-1', 'a-run-1']);
    expect(_sent(store.history), ['u-run-1']);
    expect(
      store.history.runOutcomes['run-1']!.reason,
      TerminalReason.cancelled,
    );
  });

  test('a run stopped here keeps what it showed when a load brings a later run',
      () {
    _open(store, 'run-1', _reply('run-1', ends: false));
    store
      ..setLocalStatus('run-1', StoppedLocally(DateTime.utc(2026)))
      ..merge(_read([_stored('run-1'), _stored('run-2')]));

    expect(
      store.history.runOutcomes['run-1']!.reason,
      TerminalReason.cancelled,
    );
    expect(
      _shown(store.history),
      ['u-run-1', 'a-run-1', 'u-run-2', 'a-run-2'],
    );
  });

  test('a run that streamed here reads as the same run stored', () {
    _open(store, 'run-1', _reply('run-1'));
    store.setLocalStatus('run-1', null);

    final stored = RunStore(_threadId, records: [_stored('run-1')]).history;

    expect(_shown(store.history), _shown(stored));
    expect(_sent(store.history), _sent(stored));
    expect(store.history.runOutcomes.keys, stored.runOutcomes.keys);
  });

  test('the run that resumes a turn ends the wait of the one before', () {
    _open(store, 'run-1', _call('run-1'));
    store
      ..setLocalStatus('run-1', const WaitingOnClientTool())
      ..open(
        runId: 'run-2',
        parentRunId: 'run-1',
        messages: [
          ...store.history.transcript.messages,
          ToolMessage(id: 'r', toolCallId: 'c-run-1', content: 'sunny'),
        ],
        state: const {},
      );

    expect(store.records.first.localStatus, isNull);
  });

  group('RunStore.read tells its observer', () {
    List<RunEnding> endingsOf(LocalRunStatus status, List<BaseEvent> events) {
      final told = _RunsTold();
      _open(store, 'run-1', events);
      store
        ..setLocalStatus('run-1', status)
        ..read(observer: told);
      return told.endings;
    }

    final stopped = StoppedLocally(DateTime.utc(2026));

    test('a run stopped here was cancelled', () {
      expect(
        endingsOf(stopped, _reply('run-1', ends: false)),
        [RunEnding.cancelled],
      );
    });

    test('a run stopped at its client tool was cancelled', () {
      expect(endingsOf(stopped, _call('run-1')), [RunEnding.cancelled]);
    });

    test('a run cut off at its client tool failed', () {
      expect(
        endingsOf(const CutOffLocally('x'), _call('run-1')),
        [RunEnding.failed],
      );
    });

    test('a run waiting on its client tool has not ended its turn', () {
      expect(
        endingsOf(const WaitingOnClientTool(), _call('run-1')),
        [RunEnding.waitingOnClientTool],
      );
    });

    test('a run streaming here has not ended', () {
      expect(
        endingsOf(const StreamingLocally(), _reply('run-1', ends: false)),
        isEmpty,
      );
    });
  });

  test("an unfinished run shows its question, dated by the run's start", () {
    final store =
        RunStore(_threadId, records: [_stored('run-1', finished: false)]);

    expect(store.history.runInProgressId, 'run-1');
    final question = store.history.messages.single;
    expect(question.id, 'u-run-1');
    expect(question.createdAt, DateTime.utc(2026));
  });

  test('a run stopped here is not in progress, whatever the backend says', () {
    _open(store, 'run-1', _reply('run-1', ends: false));
    store
      ..setLocalStatus('run-1', StoppedLocally(DateTime.utc(2026)))
      ..merge(_read([_stored('run-1', finished: false)]));

    expect(store.history.runInProgressId, isNull);
  });

  group('a newest run that could not be fetched', () {
    const lost = NetworkException(message: 'Connection failed');

    test('is lacking, until a reload reads it', () {
      store
          .merge(_read([_stored('run-1'), _stored('run-2', fetchError: lost)]));
      expect(store.history.lacksLatestRun, isTrue);

      store.merge(_read([_stored('run-1'), _stored('run-2')]));
      expect(store.history.lacksLatestRun, isFalse);
    });

    test('is not lacking when it is gone, since a reload cannot read it', () {
      store.merge(
        _read([
          _stored(
            'run-1',
            fetchError: const NotFoundException(message: 'Run not found'),
          ),
        ]),
      );

      expect(store.history.lacksLatestRun, isFalse);
    });

    test('is not lacking when it streamed here', () {
      _open(store, 'run-1', _reply('run-1'));
      store.merge(_read([_stored('run-1', fetchError: lost)]));

      expect(store.history.lacksLatestRun, isFalse);
    });

    test('is not lacking once a newer run was sent the conversation', () {
      store.merge(
        _read([
          _stored('run-1', fetchError: lost),
          _stored('run-2', finished: false),
        ]),
      );

      expect(store.history.lacksLatestRun, isFalse);
    });
  });

  group('RunStore.follow', () {
    /// A turn of three runs, the last still going, after a turn of its own.
    RunStore chained() {
      RunRecord run(
        String runId, {
        required String? parentRunId,
        required List<Message> input,
        required List<BaseEvent> events,
      }) =>
          RunRecord(
            runId: runId,
            parentRunId: parentRunId,
            input: [for (final message in input) message.toJson()],
            state: const {},
            events: [
              for (final event in events) DecodedEvent(event, const {}),
            ],
            created: DateTime.utc(2026),
            finished: events.isNotEmpty,
          );
      final asked = [
        _question('u-1'),
        const AssistantMessage(id: 'a-run-1', content: 'Reply'),
        _question('u-2'),
      ];
      List<Message> answered(String runId) => [
            AssistantMessage(
              id: 'p-$runId',
              toolCalls: [
                ToolCall(
                  id: 'c-$runId',
                  function:
                      const FunctionCall(name: 'weather', arguments: '{}'),
                ),
              ],
            ),
            ToolMessage(id: 'r-$runId', toolCallId: 'c-$runId', content: 'ok'),
          ];
      return RunStore(
        _threadId,
        records: [
          run(
            'run-1',
            parentRunId: null,
            input: [asked.first],
            events: _reply('run-1'),
          ),
          run(
            'run-2',
            parentRunId: 'run-1',
            input: asked,
            events: _call('run-2'),
          ),
          run(
            'run-3',
            parentRunId: 'run-2',
            input: [...asked, ...answered('run-2')],
            events: _call('run-3'),
          ),
          run(
            'run-4',
            parentRunId: 'run-3',
            input: [...asked, ...answered('run-2'), ...answered('run-3')],
            events: const [],
          ),
        ],
      );
    }

    test('tells of the turn it resumes, from its first run', () {
      final told = _RunsTold();

      final resumes = chained().follow('run-4', observer: told);

      expect(resumes, isTrue);
      expect(told.runIds, ['run-2', 'run-3']);
      expect(
        told.endings,
        [RunEnding.waitingOnClientTool, RunEnding.waitingOnClientTool],
      );
    });

    test('tells of nothing for a run that starts its own turn', () {
      final told = _RunsTold();
      final store = RunStore(
        _threadId,
        records: [_stored('run-1'), _stored('run-2', finished: false)],
      );

      expect(store.follow('run-2', observer: told), isFalse);
      expect(told.runIds, isEmpty);
      expect(told.endings, isEmpty);
    });
  });

  group('RunStore.release', () {
    test('leaves a run that was streaming for a reload to read', () {
      _open(store, 'run-1', _reply('run-1', ends: false));

      store
        ..release('run-1')
        ..merge(_read([_stored('run-1')]));

      expect(_sent(store.history), ['u-run-1', 'a-run-1']);
    });

    test('keeps what a run that ended streamed', () {
      _open(store, 'run-1', _call('run-1'));

      store
        ..setLocalStatus('run-1', const WaitingOnClientTool())
        ..release('run-1');

      expect(store.records.single.events, hasLength(4));
      expect(store.records.single.localStatus, isNull);
    });
  });

  test("a load that lists only the unused run keeps the thread's first state",
      () {
    store
      ..merge(
        RunStore.holding(
          _threadId,
          ThreadHistory(messages: const [], aguiState: const {'k': 'v'}),
        ),
      )
      ..merge(
        _read([
          RunRecord(
            runId: 'run-1',
            parentRunId: null,
            input: const [],
            state: const {},
            events: const [],
            created: DateTime.utc(2026),
            finished: false,
          ),
        ]),
      );

    expect(store.conversation.aguiState, {'k': 'v'});
  });

  group('a loaded run', () {
    late MemorySink sink;

    setUp(() {
      sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
    });

    /// How often the event no decoder accepts was folded.
    int timesFolded() => sink.records
        .where((record) => record.message.startsWith('Dropped event'))
        .length;

    final dropped = decodeMapSafely({'type': 'TEXT_MESSAGE_CONTENT'});

    /// The thread as one load reads it: a new record each time, which shares
    /// the downloaded events.
    final events = [
      DecodedEvent(
        RunStartedEvent(threadId: _threadId, runId: 'run-1'),
        const {},
      ),
      dropped,
      const DecodedEvent(
        RunFinishedEvent(threadId: _threadId, runId: 'run-1'),
        {},
      ),
    ];
    RunStore load({
      RunUsage? latestUsage,
      Set<ThreadStateWarning> scopeWarnings = const {},
    }) =>
        RunStore(
          _threadId,
          listing: ThreadListing(
            documentFilter: null,
            databaseSources: null,
            scopeWarnings: scopeWarnings,
            latestUsage: latestUsage,
            unusedInitialRunId: null,
          ),
          records: [
            RunRecord(
              runId: 'run-1',
              parentRunId: null,
              input: [_question('u-run-1').toJson()],
              state: const {},
              events: events,
              created: DateTime.utc(2026),
              finished: true,
            ),
          ],
        );

    test('is folded once, by the read after the merge', () {
      store
        ..merge(load())
        ..read(observer: null);

      expect(_shown(store.history), contains('u-run-1'));
      expect(store.conversation.messages, isNotEmpty);
      _open(store, 'run-2', _reply('run-2'));
      expect(timesFolded(), 1);
    });

    test('is not folded again by a merge that changes no run', () {
      store
        ..merge(load())
        ..read(observer: null)
        ..merge(load());

      expect(store.conversation.messages, isNotEmpty);
      expect(timesFolded(), 1);
    });

    test('a load leaves the fold of a run streaming here as it is', () {
      store.merge(load());
      _open(store, 'run-2', _reply('run-2', ends: false));
      store.add('run-2', dropped);
      final streaming = store.foldOf('run-2');

      store
        ..merge(load())
        ..read(observer: null);

      expect(store.foldOf('run-2'), same(streaming));
    });

    test('the observer of a load is not told of runs streamed here', () {
      final told = _RunsTold();
      store
        ..merge(load())
        ..read(observer: told);

      _open(store, 'run-2', _reply('run-2'));

      expect(told.runIds, ['run-1']);
    });

    test('is measured by the listing of the newest load', () {
      store.merge(load());
      expect(store.history.latestMeasurement, isNull);
      const usage = RunUsage(
        runId: 'run-1',
        finalInputTokens: 1,
        finalOutputTokens: 1,
      );

      store.merge(load(latestUsage: usage));

      expect(store.history.latestMeasurement?.usage, usage);
      expect(store.history.latestMeasurement?.coveredMessages, 1);
    });

    test('a send ends the warning about the stored search scope', () {
      store.merge(load(scopeWarnings: {ThreadStateWarning.scopeUnreadable}));
      expect(
        store.history.storedStateWarnings,
        {ThreadStateWarning.scopeUnreadable},
      );

      _open(store, 'run-2', _reply('run-2'));

      expect(store.history.storedStateWarnings, isEmpty);
    });
  });
}

/// The runs a fold observer is told of, and how each ended.
class _RunsTold implements RunFoldObserver {
  final runIds = <String>[];
  final endings = <RunEnding>[];

  @override
  void runStarted(RunFold fold, {required bool continuesTurn}) =>
      runIds.add(fold.runId);

  @override
  void eventFolded(RunFold fold, {required BaseEvent? processed}) {}

  @override
  void runEnded(RunEnding ending) => endings.add(ending);
}
