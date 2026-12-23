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
    final neverSent = RunRecord(
      runId: 'run-1',
      parentRunId: null,
      input: const [],
      state: const {},
      events: const [],
      created: DateTime.utc(2026),
      finished: false,
    );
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
      ('stopped, not over the full run', stopped, partial, read, false),
      ('stopped, over an unfinished run', stopped, partial, unfinished, true),
      ('stopped, over an unread run', stopped, partial, unread, true),
      (
        'stopped at its client tool, over the same run read',
        stopped,
        whole,
        read,
        true
      ),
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
      (
        'cut off, not over an unfinished run',
        const CutOffLocally('x'),
        partial,
        unfinished,
        false
      ),
      (
        'cut off, over a run never sent',
        const CutOffLocally('x'),
        partial,
        neverSent,
        true
      ),
      (
        'cut off at its client tool, over an unfinished run',
        const CutOffLocally('x'),
        whole,
        unfinished,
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

  test('a load reads a run stopped here whole, noted when a later run lacks it',
      () {
    _open(store, 'run-1', _reply('run-1', ends: false));
    store
      ..setLocalStatus('run-1', StoppedLocally(DateTime.utc(2026)))
      ..merge(_read([_stored('run-1')]));

    expect(
      store.history.runOutcomes['run-1']!.reason,
      TerminalReason.finished,
    );
    expect(_sent(store.history), ['u-run-1', 'a-run-1']);

    store.merge(_read([_stored('run-1'), _stored('run-2')]));

    expect(
      store.history.runOutcomes['run-1']!.reason,
      TerminalReason.leftOut,
    );
    expect(
      _shown(store.history),
      ['u-run-1', 'a-run-1', 'u-run-2', 'a-run-2'],
    );
    expect(_sent(store.history), ['u-run-2', 'a-run-2']);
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

  group('an older run whose reply the newest run was not sent', () {
    const surfaceType = 'a2ui-surface';
    const surface = ActivitySnapshotEvent(
      messageId: 's',
      activityType: surfaceType,
      content: {'v': 1},
    );

    /// Run [runId], finished, sent [input] and the state `{'sent to': runId}`.
    RunRecord run(
      String runId, {
      required List<BaseEvent> events,
      List<Message>? input,
      String? parentRunId,
    }) =>
        RunRecord(
          runId: runId,
          parentRunId: parentRunId,
          input: [
            for (final message in input ?? [_question('u-$runId')])
              message.toJson(),
          ],
          state: {'sent to': runId},
          events: [for (final event in events) DecodedEvent(event, const {})],
          created: DateTime.utc(2026),
          finished: true,
        );

    /// [events] of run [runId] between its start and its end.
    List<BaseEvent> whole(String runId, List<BaseEvent> events) => [
          RunStartedEvent(threadId: _threadId, runId: runId),
          ...events,
          RunFinishedEvent(threadId: _threadId, runId: runId),
        ];

    TerminalReason? reasonOf(RunStore store, String runId) =>
        store.history.runOutcomes[runId]?.reason;

    test('shows the reply and the note, and sends neither it nor its state',
        () {
      final store = _read([
        run(
          'run-1',
          events: [
            ..._reply('run-1', ends: false),
            const StateSnapshotEvent(snapshot: {'left by': 'run-1'}),
            const RunFinishedEvent(threadId: _threadId, runId: 'run-1'),
          ],
        ),
        run('run-2', events: _reply('run-2')),
      ]);

      expect(
        _shown(store.history),
        ['u-run-1', 'a-run-1', 'u-run-2', 'a-run-2'],
      );
      expect(reasonOf(store, 'run-1'), TerminalReason.leftOut);
      expect(_sent(store.history), ['u-run-2', 'a-run-2']);
      expect(store.history.aguiState, {'sent to': 'run-2'});
    });

    test('is left out though an earlier run reused its call id', () {
      List<BaseEvent> callsThenSays(String runId) => [
            const ToolCallStartEvent(toolCallId: 'call_0', toolCallName: 't'),
            const ToolCallEndEvent(toolCallId: 'call_0'),
            TextMessageStartEvent(messageId: 'a-$runId'),
            TextMessageContentEvent(messageId: 'a-$runId', delta: 'Hi'),
            TextMessageEndEvent(messageId: 'a-$runId'),
          ];
      final store = _read([
        run('run-1', events: whole('run-1', callsThenSays('run-1'))),
        run('run-2', events: whole('run-2', callsThenSays('run-2'))),
        run(
          'run-3',
          input: [
            _question('u-run-1'),
            const AssistantMessage(
              id: 'a-run-1',
              content: 'Hi',
              toolCalls: [
                ToolCall(
                  id: 'call_0',
                  function: FunctionCall(name: 't', arguments: '{}'),
                ),
              ],
            ),
            _question('u-run-2'),
            _question('u-run-3'),
          ],
          events: _reply('run-3'),
        ),
      ]);

      expect(reasonOf(store, 'run-1'), TerminalReason.finished);
      expect(reasonOf(store, 'run-2'), TerminalReason.leftOut);
    });

    test('is measured only as far as the messages it was sent', () {
      final store = RunStore(
        _threadId,
        listing: const ThreadListing(
          documentFilter: null,
          databaseSources: null,
          scopeWarnings: {},
          latestUsage: RunUsage(
            runId: 'run-1',
            finalInputTokens: 1,
            finalOutputTokens: 1,
          ),
          unusedInitialRunId: null,
        ),
        records: [
          run('run-1', events: _reply('run-1')),
          run(
            'run-2',
            input: [_question('u-run-1'), _question('u-run-2')],
            events: _reply('run-2'),
          ),
        ],
      );

      expect(store.history.latestMeasurement?.coveredMessages, 1);
    });

    test('the newest run never gets the note', () {
      final store = _read([
        run('run-1', events: _reply('run-1')),
        run('run-2', events: _reply('run-2')),
      ]);

      expect(reasonOf(store, 'run-2'), TerminalReason.finished);
    });

    test('a reply that is only a surface gets the note', () {
      final store = _read([
        run(
          'run-1',
          events: whole('run-1', const [
            ToolCallStartEvent(toolCallId: 'c', toolCallName: 'show'),
            surface,
          ]),
        ),
        run('run-2', events: _reply('run-2')),
      ]);

      expect(reasonOf(store, 'run-1'), TerminalReason.leftOut);
    });

    test('a run that failed keeps its reply and its own tile', () {
      final store = _read([
        run(
          'run-1',
          events: [
            ..._reply('run-1', ends: false),
            const RunErrorEvent(message: 'boom'),
          ],
        ),
        run('run-2', events: _reply('run-2')),
      ]);

      expect(_shown(store.history), contains('a-run-1'));
      expect(reasonOf(store, 'run-1'), TerminalReason.failed);
      expect(store.history.runOutcomes['run-1']!.errorDetail, 'boom');
    });

    test('a run that said nothing keeps its own tile', () {
      final store = _read([
        run('run-1', events: _call('run-1')),
        run('run-2', events: _reply('run-2')),
      ]);

      expect(reasonOf(store, 'run-1'), TerminalReason.finished);
    });

    test('a run cut off here says failed until a load reads it whole', () {
      _open(store, 'run-1', _reply('run-1', ends: false));
      store.setLocalStatus('run-1', const CutOffLocally('connection reset'));
      _open(store, 'run-2', _reply('run-2'));
      store.setLocalStatus('run-2', null);
      expect(reasonOf(store, 'run-1'), TerminalReason.failed);

      store.merge(_read([_stored('run-1'), _stored('run-2')]));
      expect(reasonOf(store, 'run-1'), TerminalReason.leftOut);
    });

    test('a turn that waited on a client tool shows as one, with one note', () {
      final asked = _question('u-run-1');
      final store = _read([
        run(
          'run-1',
          events: whole('run-1', [
            surface,
            const TextMessageStartEvent(messageId: 'a-run-1'),
            const TextMessageContentEvent(
              messageId: 'a-run-1',
              delta: 'Let me look',
            ),
            const TextMessageEndEvent(messageId: 'a-run-1'),
            const ToolCallStartEvent(
              toolCallId: 'c-run-1',
              toolCallName: 'weather',
              parentMessageId: 'a-run-1',
            ),
            const ToolCallEndEvent(toolCallId: 'c-run-1'),
          ]),
        ),
        run(
          'run-2',
          parentRunId: 'run-1',
          input: [
            asked,
            ToolMessage(id: 'r', toolCallId: 'c-run-1', content: 'sunny'),
          ],
          events: _reply('run-2'),
        ),
        run('run-3', events: _reply('run-3')),
      ]);
      final activities = _ActivitiesTold();
      store.read(observer: activities);

      final executed =
          store.history.messages.whereType<ToolCallMessage>().single;
      expect(executed.toolCalls.single.result, 'sunny');
      expect(reasonOf(store, 'run-1'), isNull);
      expect(reasonOf(store, 'run-2'), TerminalReason.leftOut);
      expect(activities.atStart['run-2'], ['s']);
      expect(activities.atStart['run-3'], isEmpty);
    });

    group('passes its surfaces on to no later run', () {
      List<String> inheritedBy(RunStore store, String runId) {
        final told = _ActivitiesTold();
        store.read(observer: told);
        return told.atStart[runId]!;
      }

      test('when the backend finished it', () {
        final store = _read([
          run(
            'run-1',
            events: whole('run-1', [
              surface,
              const TextMessageStartEvent(messageId: 'a-run-1'),
              const TextMessageEndEvent(messageId: 'a-run-1'),
            ]),
          ),
          run('run-2', events: _reply('run-2')),
        ]);

        expect(inheritedBy(store, 'run-2'), isEmpty);
      });

      for (final (name, status) in [
        ('stopped', StoppedLocally(DateTime.utc(2026))),
        ('cut off', const CutOffLocally('connection reset')),
      ]) {
        for (final (what, partial) in [
          ('only a surface', const <BaseEvent>[]),
          (
            'a surface and part of its reply',
            const [
              TextMessageStartEvent(messageId: 'a-run-1'),
              TextMessageContentEvent(messageId: 'a-run-1', delta: 'Man'),
            ],
          ),
        ]) {
          test('when it was $name here with $what', () {
            _open(store, 'run-1', [
              RunStartedEvent(threadId: _threadId, runId: 'run-1'),
              surface,
              ...partial,
            ]);
            store.setLocalStatus('run-1', status);
            _open(store, 'run-2', _reply('run-2', ends: false));

            expect(store.foldOf('run-2').conversation.activities, isEmpty);
            expect(inheritedBy(store, 'run-2'), isEmpty);
          });
        }
      }

      test('unless the newest run was sent its reply', () {
        final store = _read([
          run(
            'run-1',
            events: whole('run-1', [
              surface,
              const TextMessageStartEvent(messageId: 'a-run-1'),
              const TextMessageEndEvent(messageId: 'a-run-1'),
            ]),
          ),
          run(
            'run-2',
            input: [
              _question('u-run-1'),
              const AssistantMessage(id: 'a-run-1', content: ''),
              _question('u-run-2'),
            ],
            events: _reply('run-2'),
          ),
        ]);

        expect(inheritedBy(store, 'run-2'), ['s']);
      });
    });
  });

  test('a run read before it was sent anything takes what a reload reads', () {
    store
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
      )
      ..merge(_read([_stored('run-1', finished: false)]));

    expect(_shown(store.history), ['u-run-1']);
    expect(_sent(store.history), ['u-run-1']);
    expect(store.history.runInProgressId, 'run-1');
  });

  test('a run streaming here keeps what it was sent when a newer run loads',
      () {
    final earlier = _stored('run-1');
    store
      ..merge(_read([earlier]))
      ..open(
        runId: 'run-2',
        parentRunId: 'run-1',
        messages: [
          _question('u-run-1'),
          const AssistantMessage(id: 'a-run-1', content: 'Reply'),
          _question('u-run-2'),
        ],
        state: const {},
      )
      ..merge(
        _read([
          earlier,
          _stored('run-2', finished: false),
          _stored('run-3'),
        ]),
      );

    expect(
      [
        for (final m in store.foldOf('run-2').conversation.transcript.messages)
          m.id,
      ],
      ['u-run-1', 'a-run-1', 'u-run-2'],
    );
  });

  group('a newest run that could not be fetched', () {
    const lost = NetworkException(message: 'Connection failed');

    test('shows why the last load could not fetch it', () {
      store
        ..merge(_read([_stored('run-1', fetchError: lost)]))
        ..merge(
          _read([
            _stored(
              'run-1',
              fetchError: const NotFoundException(message: 'Run not found'),
            ),
          ]),
        );

      final tile =
          store.history.messages.whereType<DroppedEventMessage>().single;
      expect(tile.reason, contains('Run not found'));
    });

    test('is lacking, until a reload reads it', () {
      store
          .merge(_read([_stored('run-1'), _stored('run-2', fetchError: lost)]));
      expect(store.lacksLatestRun, isTrue);

      store.merge(_read([_stored('run-1'), _stored('run-2')]));
      expect(store.lacksLatestRun, isFalse);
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

      expect(store.lacksLatestRun, isFalse);
    });

    for (final (name, ended) in <(String, LocalRunStatus)>[
      ('stopped', StoppedLocally(DateTime.utc(2026))),
      ('cut off', const CutOffLocally('connection reset')),
    ]) {
      test('is lacking when it was $name here, until a reload reads it', () {
        _open(store, 'run-1', _reply('run-1', ends: false));
        store
          ..setLocalStatus('run-1', ended)
          ..merge(_read([_stored('run-1', fetchError: lost)]));
        expect(store.lacksLatestRun, isTrue);
        expect(_shown(store.history), ['u-run-1', 'a-run-1']);

        store.merge(_read([_stored('run-1')]));
        expect(store.lacksLatestRun, isFalse);
      });
    }

    test('is not lacking when it streamed here', () {
      _open(store, 'run-1', _reply('run-1'));
      store.merge(_read([_stored('run-1', fetchError: lost)]));

      expect(store.lacksLatestRun, isFalse);
    });

    test('is not lacking once a newer run was sent the conversation', () {
      store.merge(
        _read([
          _stored('run-1', fetchError: lost),
          _stored('run-2', finished: false),
        ]),
      );

      expect(store.lacksLatestRun, isFalse);
    });
  });

  group('a newest run cut off here by a lost connection', () {
    setUp(() {
      _open(store, 'run-1', _reply('run-1', ends: false));
      store.setLocalStatus(
        'run-1',
        const CutOffLocally('connection reset', connectionLost: true),
      );
    });

    test('is lacking, and shows what streamed here', () {
      expect(store.lacksLatestRun, isTrue);
      expect(_shown(store.history), ['u-run-1', 'a-run-1']);
    });

    test('is lacking no more once a reload reads it', () {
      store.merge(_read([_stored('run-1')]));

      expect(store.lacksLatestRun, isFalse);
      expect(_sent(store.history), ['u-run-1', 'a-run-1']);
    });

    test('is one to follow when a reload finds it still going', () {
      store.merge(_read([_stored('run-1', finished: false)]));

      expect(store.history.runInProgressId, 'run-1');
    });

    test('is still lacking, and shown, when a reload cannot fetch it', () {
      store.merge(
        _read([
          _stored(
            'run-1',
            fetchError: const NetworkException(message: 'Connection failed'),
          ),
        ]),
      );

      expect(store.lacksLatestRun, isTrue);
      expect(_shown(store.history), ['u-run-1', 'a-run-1']);
    });

    for (final (name, read) in [
      (
        'its question never reached the backend',
        RunRecord(
          runId: 'run-1',
          parentRunId: null,
          input: const [],
          state: const {},
          events: const [],
          created: DateTime.utc(2026),
          finished: false,
        ),
      ),
      (
        'the backend lost it',
        _stored(
          'run-1',
          fetchError: const NotFoundException(message: 'Run not found'),
        ),
      ),
    ]) {
      test('is left as it is when $name', () {
        store.merge(_read([read]));

        expect(store.lacksLatestRun, isFalse);
        expect(store.history.runInProgressId, isNull);
        expect(_shown(store.history), ['u-run-1', 'a-run-1']);
      });
    }
  });

  test('a newest run cut off for another reason is not lacking', () {
    _open(store, 'run-1', _reply('run-1', ends: false));
    store.setLocalStatus('run-1', const CutOffLocally('ended early'));

    expect(store.lacksLatestRun, isFalse);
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

  group('following a run that a load has since read', () {
    late RunStore store;

    setUp(() {
      store = _read([_stored('run-1')])..follow('run-1', observer: null);
    });

    final endings = <(String, void Function(RunStore))>[
      ('left to the backend', (store) => store.release('run-1')),
      (
        'stopped',
        (store) => store.setLocalStatus(
              'run-1',
              StoppedLocally(DateTime.utc(2026)),
            ),
      ),
      (
        'cut off by a lost connection',
        (store) => store.setLocalStatus(
              'run-1',
              const CutOffLocally('connection reset', connectionLost: true),
            ),
      ),
    ];
    for (final (name, end) in endings) {
      test('lets the next load read it again once $name', () {
        end(store);

        store.merge(_read([_stored('run-1')]));

        expect(_sent(store.history), ['u-run-1', 'a-run-1']);
        expect(store.lacksLatestRun, isFalse);
      });
    }
  });

  test('following a run that a load could not fetch shows what it streams', () {
    store = _read([
      _stored(
        'run-1',
        fetchError: const NetworkException(message: 'Connection failed'),
      ),
    ])
      ..follow('run-1', observer: null);
    for (final event in _reply('run-1')) {
      store.add('run-1', DecodedEvent(event, const {}));
    }
    store.setLocalStatus('run-1', null);

    expect(_shown(store.read(observer: null)), ['u-run-1', 'a-run-1']);
  });

  test('a run streaming here cannot be followed a second time', () {
    _open(store, 'run-1', _reply('run-1', ends: false));

    expect(() => store.follow('run-1', observer: null), throwsStateError);
    expect(_shown(store.history), ['u-run-1', 'a-run-1']);
  });

  test('a run that is the newest again is sent on with its whole input', () {
    final second = RunRecord(
      runId: 'run-2',
      parentRunId: 'run-1',
      input: [
        _question('u-run-1').toJson(),
        const AssistantMessage(id: 'a-run-1', content: 'Reply').toJson(),
        _question('u-run-2').toJson(),
      ],
      state: const {},
      events: [
        for (final event in _reply('run-2')) DecodedEvent(event, const {}),
      ],
      created: DateTime.utc(2026),
      finished: true,
    );
    final neverSent = RunRecord(
      runId: 'run-3',
      parentRunId: 'run-2',
      input: const [],
      state: const {},
      events: const [],
      created: DateTime.utc(2026),
      finished: false,
    );
    store = _read([_stored('run-1'), second]);
    _open(store, 'run-3', const []);

    store
      ..release('run-3')
      ..merge(_read([_stored('run-1'), second, neverSent]));

    expect(
      _sent(store.history),
      ['u-run-1', 'a-run-1', 'u-run-2', 'a-run-2'],
    );
    expect(
      store.history.runOutcomes['run-1']!.reason,
      TerminalReason.finished,
    );
  });

  test('a run that names no parent was sent the state the run before it left',
      () {
    final incomplete = RunRecord(
      runId: 'run-1',
      parentRunId: null,
      input: [_question('u-run-1').toJson()],
      state: const {
        'items': ['x'],
      },
      events: [
        for (final event in <BaseEvent>[
          RunStartedEvent(threadId: _threadId, runId: 'run-1'),
          const StateDeltaEvent(
            delta: [
              {'op': 'replace', 'path': '/items/5', 'value': 'y'},
            ],
          ),
          const RunFinishedEvent(threadId: _threadId, runId: 'run-1'),
        ])
          DecodedEvent(event, const {}),
      ],
      created: DateTime.utc(2026),
      finished: true,
    );
    expect(_read([incomplete]).history.aguiStateIncomplete, isTrue);

    expect(
      _read([incomplete, _stored('run-2')]).history.aguiStateIncomplete,
      isTrue,
    );
  });

  test(
      'a question stored without an id shows once, though later runs repeat it',
      () {
    final asked = {'role': 'user', 'content': 'First'};
    final first = RunRecord(
      runId: 'run-1',
      parentRunId: null,
      input: [asked],
      state: const {},
      events: [
        for (final event in _reply('run-1')) DecodedEvent(event, const {}),
      ],
      created: DateTime.utc(2026),
      finished: true,
    );
    final second = RunRecord(
      runId: 'run-2',
      parentRunId: 'run-1',
      input: [
        asked,
        const AssistantMessage(id: 'a-run-1', content: 'Reply').toJson(),
        _question('u-run-2').toJson(),
      ],
      state: const {},
      events: [
        for (final event in _reply('run-2')) DecodedEvent(event, const {}),
      ],
      created: DateTime.utc(2026),
      finished: true,
    );

    expect(
      _shown(_read([first, second]).history),
      ['user-run-1', 'a-run-1', 'u-run-2', 'a-run-2'],
    );
  });

  group('RunStore.sinceParent', () {
    AssistantMessage reply(String runId) =>
        AssistantMessage(id: 'a-$runId', content: 'Reply');

    RunRecord run(
      String runId,
      List<Message> input, {
      List<BaseEvent>? events,
      bool finished = true,
      SoliplexException? fetchError,
    }) =>
        RunRecord(
          runId: runId,
          parentRunId: null,
          input: [for (final message in input) message.toJson()],
          state: const {},
          events: [
            if (finished && fetchError == null)
              for (final event in events ?? _reply(runId))
                DecodedEvent(event, const {}),
          ],
          created: DateTime.utc(2026),
          finished: finished,
          fetchError: fetchError,
        );

    List<BaseEvent> failed(String runId) => [
          RunStartedEvent(threadId: _threadId, runId: runId),
          const RunErrorEvent(message: 'model failed'),
        ];

    /// The parent the next send names, and the ids of the messages it adds.
    (String?, List<String?>) next(RunStore store) {
      final (:parentRunId, :messages) = store.sinceParent(
        [...store.conversation.transcript.messages, _question('new')],
      );
      return (parentRunId, [for (final message in messages) message.id]);
    }

    final first = run('run-1', [_question('u-1')]);
    final afterFirst = [_question('u-1'), reply('run-1'), _question('u-2')];

    test('names no parent and gives every message before any run', () {
      final (parent, added) = next(RunStore(_threadId));

      expect(parent, isNull);
      expect(added, ['new']);
    });

    test('names the newest run once it ended', () {
      final (parent, added) = next(_read([first, run('run-2', afterFirst)]));

      expect(parent, 'run-2');
      expect(added, ['new']);
    });

    for (final (name, newest) in [
      ('is unfinished', run('run-2', afterFirst, finished: false)),
      (
        'could not be read',
        run(
          'run-2',
          afterFirst,
          fetchError: const NotFoundException(message: 'gone'),
        ),
      ),
      (
        'was stored without a terminal event',
        run('run-2', afterFirst, events: _reply('run-2', ends: false)),
      ),
    ]) {
      test('adds the question of a newest run that $name', () {
        final (parent, added) = next(_read([first, newest]));

        expect(parent, 'run-1');
        expect(added, ['u-2', 'new']);
      });
    }

    test('names no run whose reply the newest run was not sent', () {
      final (parent, added) = next(
        _read([
          first,
          run('run-2', afterFirst),
          run(
            'run-3',
            [_question('u-1'), reply('run-1'), _question('u-3')],
            finished: false,
          ),
        ]),
      );

      expect(parent, 'run-1');
      expect(added, ['u-3', 'new']);
    });

    test('names no failed run whose question the newest run was not sent', () {
      final (parent, added) = next(
        _read([
          first,
          run('run-2', afterFirst, events: failed('run-2')),
          run(
            'run-3',
            [_question('u-1'), reply('run-1'), _question('u-3')],
            finished: false,
          ),
        ]),
      );

      expect(parent, 'run-1');
      expect(added, ['u-3', 'new']);
    });

    test('names a failed run whose question the newest run was sent', () {
      final (parent, added) = next(
        _read([
          run('run-1', [_question('u-1')], events: failed('run-1')),
          run(
            'run-2',
            [_question('u-1'), _question('u-2')],
            finished: false,
          ),
        ]),
      );

      expect(parent, 'run-1');
      expect(added, ['u-2', 'new']);
    });

    test('names the run that waits on a client tool when a newer run loads',
        () {
      _open(store, 'run-1', _call('run-1'));
      store.setLocalStatus('run-1', const WaitingOnClientTool());
      final waiting = store.foldOf('run-1').conversation.transcript.messages;
      store.merge(
        _read([
          run('run-1', [_question('u-run-1')], finished: false),
          run('run-2', [_question('u-2')]),
        ]),
      );

      final (:parentRunId, :messages) = store.sinceParent([
        ...waiting,
        ToolMessage(id: 'r', toolCallId: 'c-run-1', content: 'Sunny'),
      ]);

      expect(parentRunId, 'run-1');
      expect([for (final message in messages) message.id], ['r']);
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
/// The surfaces each run started with.
class _ActivitiesTold implements RunFoldObserver {
  final atStart = <String, List<String>>{};

  @override
  void runStarted(RunFold fold, {required bool continuesTurn}) =>
      atStart[fold.runId] = [
        for (final activity in fold.conversation.activities) activity.messageId,
      ];

  @override
  void eventFolded(RunFold fold, {required BaseEvent? processed}) {}

  @override
  void runEnded(RunEnding ending) {}
}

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
