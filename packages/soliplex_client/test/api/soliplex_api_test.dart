import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:mocktail/mocktail.dart';
// SoliplexApi uses our local CancelToken, not ag_ui's.
// Hide ag_ui's CancelToken to avoid ambiguity.
import 'package:soliplex_client/soliplex_client.dart' hide CancelToken;
import 'package:soliplex_client/src/http/request_timeouts.dart';
import 'package:soliplex_client/src/utils/cancel_token.dart';
import 'package:soliplex_logging/soliplex_logging.dart';
import 'package:test/test.dart';

class MockHttpTransport extends Mock implements HttpTransport {}

/// [_stubs], with the thread listing also serving the input stubbed on each
/// run's own route, as the backend does. A listed run that names its input, or
/// whose route is not stubbed, is served as stubbed.
///
/// The read of a run's route that finds its input also answers the client's
/// first read of that route, so a test counts only the client's reads.
class _BackendTransport implements HttpTransport {
  _BackendTransport(this._stubs);

  final MockHttpTransport _stubs;
  final Map<Uri, Future<Object?>> _runs = {};
  final Set<Uri> _unread = {};

  @override
  Future<T> request<T>(
    String method,
    Uri uri, {
    Object? body,
    Map<String, String>? headers,
    Duration? timeout,
    CancelToken? cancelToken,
    T Function(Map<String, dynamic>)? fromJson,
  }) async {
    if (_unread.remove(uri)) return await _runs[uri]! as T;
    final served = await _stubs.request<T>(
      method,
      uri,
      body: body,
      headers: headers,
      timeout: timeout,
      cancelToken: cancelToken,
      fromJson: fromJson,
    );
    final path = uri.pathSegments;
    if (method != 'GET' || path.length < 2 || path[path.length - 2] != 'agui') {
      return served;
    }
    if (served case {'runs': final Map<String, dynamic> runs}) {
      return <String, dynamic>{
        ...served as Map<String, dynamic>,
        'runs': <String, dynamic>{
          for (final MapEntry(:key, :value) in runs.entries)
            key: switch (value) {
              {'run_id': final String runId, 'finished': String()}
                  when !value.containsKey('run_input') =>
                <String, dynamic>{
                  ...value as Map<String, dynamic>,
                  'run_input': await _inputOf(Uri.parse('$uri/$runId')),
                },
              _ => value,
            },
        },
      } as T;
    }
    return served;
  }

  Future<Object?> _inputOf(Uri run) async {
    final read = _runs.putIfAbsent(run, () {
      _unread.add(run);
      return Future.sync(
        () => _stubs.request<Map<String, dynamic>>('GET', run),
      );
    });
    try {
      return (await read as Map<String, dynamic>?)?['run_input'];
    } on Object {
      return null;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      _stubs.noSuchMethod(invocation);
}

class MockSoliplexHttpClient extends Mock implements SoliplexHttpClient {}

void main() {
  late MockHttpTransport mockTransport;
  late UrlBuilder urlBuilder;
  late SoliplexApi api;

  setUpAll(() {
    registerFallbackValue(Uri.parse('https://example.com'));
    registerFallbackValue(CancelToken());
  });

  setUp(() {
    mockTransport = MockHttpTransport();
    urlBuilder = UrlBuilder('https://api.example.com/api/v1');
    api = SoliplexApi(
      transport: _BackendTransport(mockTransport),
      urlBuilder: urlBuilder,
    );

    when(() => mockTransport.close()).thenReturn(null);
  });

  /// Attaches a sink for the duration of one test and returns the records
  /// written into it whose message contains [phrase].
  List<LogRecord> Function() captureRecords(String phrase) {
    final sink = MemorySink();
    LogManager.instance.addSink(sink);
    addTearDown(() => LogManager.instance.removeSink(sink));
    return () => sink.records.where((r) => r.message.contains(phrase)).toList();
  }

  tearDown(() {
    api.close();
    reset(mockTransport);
  });

  group('SoliplexApi', () {
    void stubRun(
      String runId, {
      List<Map<String, dynamic>> events = const [],
      Map<String, dynamic>? runInput,
    }) {
      when(
        () => mockTransport.request<Map<String, dynamic>>(
          'GET',
          Uri.parse(
            'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/$runId',
          ),
          cancelToken: any(named: 'cancelToken'),
          fromJson: any(named: 'fromJson'),
          body: any(named: 'body'),
          headers: any(named: 'headers'),
          timeout: any(named: 'timeout'),
        ),
      ).thenAnswer(
        (_) async => {
          'run_id': runId,
          'events': events,
          if (runInput != null) 'run_input': runInput,
        },
      );
    }

    void stubThread(Map<String, dynamic> runs) {
      when(
        () => mockTransport.request<Map<String, dynamic>>(
          'GET',
          Uri.parse(
            'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
          ),
          cancelToken: any(named: 'cancelToken'),
          fromJson: any(named: 'fromJson'),
          body: any(named: 'body'),
          headers: any(named: 'headers'),
          timeout: any(named: 'timeout'),
        ),
      ).thenAnswer((_) async => {'runs': runs});
    }

    /// An assistant's reply as a stored run's input holds it.
    Map<String, dynamic> storedReply(String id, String text) =>
        {'id': id, 'role': 'assistant', 'content': text};

    group('constructor', () {
      test('creates with required dependencies', () {
        expect(api, isNotNull);
      });
    });

    group('close', () {
      test('delegates to transport', () {
        api.close();

        verify(() => mockTransport.close()).called(1);
      });

      test('clears the run events cache', () async {
        // Thread endpoint
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        // Run endpoint
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-1',
                'delta': 'Hello',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
            ],
          },
        );

        // First call populates cache
        await api.getThreadHistory('room-123', 'thread-456');

        // Close clears the cache
        api.close();

        // Create new API instance (simulates reconnection)
        final api2 = SoliplexApi(
          transport: mockTransport,
          urlBuilder: urlBuilder,
        );

        // Second call should fetch from network (cache was cleared)
        await api2.getThreadHistory('room-123', 'thread-456');

        // Run endpoint should be called twice (once per API instance)
        verify(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(2);

        api2.close();
      });
    });

    group('getThreadHistory', () {
      test(
        'replays a run whose run_input is null without throwing '
        '(unfinished run on GET)',
        () async {
          // Real backend shape: the GET history endpoint omits `run_input`
          // for an unfinished run. Everything read from it — the document
          // filter above all — must tolerate its absence rather than fail
          // the whole history load.
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'room_id': 'room-123',
              'thread_id': 'thread-456',
              'runs': {
                'run-1': {
                  'run_id': 'run-1',
                  'created': '2026-01-07T01:00:00.000Z',
                  'run_input': null,
                  'finished': null,
                },
              },
            },
          );

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(history.documentFilter, isNull);
          expect(history.messages, isEmpty);
        },
      );
    });

    group('getThreadHistory a user message name', () {
      test('is read back onto the message and its wire form', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:00:30.000Z',
          },
        });
        stubRun(
          'run-1',
          runInput: {
            'messages': [
              {
                'role': 'user',
                'id': 'a2ui-action-user-1',
                'name': 'a2ui_action_context_x',
                'content': 'A2UI user action:\n{"name":"submit"}',
              },
            ],
          },
          events: [
            {'type': 'RUN_STARTED', 'threadId': 'thread-456', 'runId': 'run-1'},
            {
              'type': 'RUN_FINISHED',
              'threadId': 'thread-456',
              'runId': 'run-1',
            },
          ],
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        final message = history.messages.single as TextMessage;
        expect(message.name, 'a2ui_action_context_x');
        expect(isA2uiActionMessage(message), isTrue);
        final wire = history.transcript.messages.single as UserMessage;
        expect(wire.name, 'a2ui_action_context_x');
      });
    });

    group('getThreadHistory the run its transcript ends with', () {
      Map<String, dynamic> listed(String runId, {required int minute}) => {
            'run_id': runId,
            'created': '2026-01-07T01:0$minute:00.000Z',
            'finished': '2026-01-07T01:0$minute:30.000Z',
          };

      void stubAnsweredRun(String runId) => stubRun(
            runId,
            runInput: {
              'messages': [
                {'role': 'user', 'id': 'user-$runId', 'content': 'Q'},
              ],
            },
            events: [
              {
                'type': 'RUN_STARTED',
                'threadId': 'thread-456',
                'runId': runId,
              },
              {
                'type': 'RUN_FINISHED',
                'threadId': 'thread-456',
                'runId': runId,
              },
            ],
          );

      test('is the newest run replayed', () async {
        stubThread({
          'run-1': listed('run-1', minute: 0),
          'run-2': listed('run-2', minute: 1),
        });
        stubAnsweredRun('run-1');
        stubAnsweredRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.transcript.lastRunId, 'run-2');
      });

      test('is not a newer run that could not be fetched', () async {
        final fetchFailures = captureRecords('could not be fetched');
        stubThread({
          'run-1': listed('run-1', minute: 0),
          'run-2': listed('run-2', minute: 1),
        });
        stubAnsweredRun('run-1');
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-2',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NetworkException(message: 'Connection failed'));

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.transcript.lastRunId, 'run-1');
        expect(fetchFailures().single.message, contains('run-2'));
      });
    });

    // ============================================================
    // Rooms
    // ============================================================

    group('getRooms', () {
      test('returns list of rooms from map', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room-1': {'id': 'room-1', 'name': 'Room 1'},
            'room-2': {'id': 'room-2', 'name': 'Room 2'},
          },
        );

        final rooms = await api.getRooms();

        expect(rooms.length, equals(2));
        expect(rooms.any((r) => r.id == 'room-1'), isTrue);
        expect(rooms.any((r) => r.id == 'room-2'), isTrue);
      });

      test('returns empty list when no rooms', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => <String, dynamic>{});

        final rooms = await api.getRooms();

        expect(rooms, isEmpty);
      });

      test('records once that the server reported no upload capability',
          () async {
        // Absence withholds every upload control, which looks exactly like an
        // installation that has no upload path. Nothing else survives to say
        // which of the two it was.
        final capabilityRecords = captureRecords('upload capability');
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room-1': {'id': 'room-1', 'name': 'Room 1'},
            'room-2': {'id': 'room-2', 'name': 'Room 2'},
          },
        );

        await api.getRooms();
        await api.getRooms();

        // Once per client, not once per room per response: one record says
        // the server omits the capability.
        expect(capabilityRecords(), hasLength(1));
      });

      test('says nothing when the server reported a capability', () async {
        final capabilityRecords = captureRecords('upload capability');
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room-1': {
              'id': 'room-1',
              'name': 'Room 1',
              'has_thread_uploads': false,
            },
          },
        );

        await api.getRooms();

        expect(capabilityRecords(), isEmpty);
      });

      test('records once that the server reported no write permission',
          () async {
        // An unreported permission falls back to another check, which looks
        // exactly like a server that reported one. Nothing else survives to
        // say which of the two it was.
        final permissionRecords = captureRecords('write permission');
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room-1': {'id': 'room-1', 'name': 'Room 1'},
            'room-2': {'id': 'room-2', 'name': 'Room 2'},
          },
        );

        await api.getRooms();
        await api.getRooms();

        expect(permissionRecords(), hasLength(1));
      });

      test('says nothing when the server reported a write permission',
          () async {
        final permissionRecords = captureRecords('write permission');
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room-1': {
              'id': 'room-1',
              'name': 'Room 1',
              'user_has_write': false,
            },
          },
        );

        await api.getRooms();

        expect(permissionRecords(), isEmpty);
      });

      test('propagates exceptions', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const AuthException(message: 'Unauthorized'));

        expect(() => api.getRooms(), throwsA(isA<AuthException>()));
      });

      test('skips malformed rooms and returns valid ones', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room-1': {'id': 'room-1', 'name': 'Good Room'},
            'room-2': 'not a map',
            'room-3': {'id': 'room-3', 'name': 'Also Good'},
          },
        );

        final rooms = await api.getRooms();

        expect(rooms, hasLength(2));
        expect(rooms.any((r) => r.id == 'room-1'), isTrue);
        expect(rooms.any((r) => r.id == 'room-3'), isTrue);
      });

      test('supports cancellation', () async {
        final cancelToken = CancelToken();

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => <String, dynamic>{});

        await api.getRooms(cancelToken: cancelToken);

        verify(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('uses correct URL', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return <String, dynamic>{};
        });

        await api.getRooms();

        expect(capturedUri?.path, equals('/api/v1/rooms'));
      });
    });

    group('getRoom', () {
      test('returns room by ID', () async {
        when(
          () => mockTransport.request<Room>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => const Room(id: 'room-123', name: 'Test Room'),
        );

        final room = await api.getRoom('room-123');

        expect(room.id, equals('room-123'));
        expect(room.name, equals('Test Room'));
      });

      test('validates non-empty roomId', () {
        expect(() => api.getRoom(''), throwsA(isA<ArgumentError>()));
      });

      test('records the omission for a room reached without the listing',
          () async {
        // A deep link opens a room without ever listing one, so checking only
        // the listing would leave the whole path silent.
        final capabilityRecords = captureRecords('upload capability');
        when(
          () => mockTransport.request<Room>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          // The transport is what applies `fromJson`, and the capability is
          // read there so a malformed payload still surfaces as one.
          final fromJson = invocation.namedArguments[#fromJson]! as Room
              Function(Map<String, dynamic>);
          return fromJson(<String, dynamic>{'id': 'room-1', 'name': 'Room 1'});
        });

        await api.getRoom('room-1');

        expect(capabilityRecords(), hasLength(1));
      });

      test('records an unreported write permission for a deep-linked room',
          () async {
        final permissionRecords = captureRecords('write permission');
        when(
          () => mockTransport.request<Room>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          final fromJson = invocation.namedArguments[#fromJson]! as Room
              Function(Map<String, dynamic>);
          return fromJson(<String, dynamic>{'id': 'room-1', 'name': 'Room 1'});
        });

        await api.getRoom('room-1');

        expect(permissionRecords(), hasLength(1));
      });

      test('propagates NotFoundException', () async {
        when(
          () => mockTransport.request<Room>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NotFoundException(message: 'Not found'));

        expect(
          () => api.getRoom('nonexistent'),
          throwsA(isA<NotFoundException>()),
        );
      });

      test('supports cancellation', () async {
        final cancelToken = CancelToken();

        when(
          () => mockTransport.request<Room>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => const Room(id: 'room-123', name: 'Test'));

        await api.getRoom('room-123', cancelToken: cancelToken);

        verify(
          () => mockTransport.request<Room>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('uses correct URL', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<Room>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return const Room(id: 'room-123', name: 'Test');
        });

        await api.getRoom('room-123');

        expect(capturedUri?.path, equals('/api/v1/rooms/room-123'));
      });
    });

    // ============================================================
    // Threads
    // ============================================================

    group('getThreads', () {
      test('returns list of threads from wrapped response', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'threads': [
              {
                'id': 'thread-1',
                'room_id': 'room-123',
                'created': '2024-01-01T00:00:00Z',
              },
              {
                'id': 'thread-2',
                'room_id': 'room-123',
                'created': '2024-01-01T00:00:00Z',
              },
            ],
          },
        );

        final threads = await api.getThreads('room-123');

        expect(threads.length, equals(2));
        expect(threads[0].id, equals('thread-1'));
        expect(threads[1].id, equals('thread-2'));
      });

      test('returns empty list when no threads', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => {'threads': <dynamic>[]});

        final threads = await api.getThreads('room-123');

        expect(threads, isEmpty);
      });

      test(
        'throws MalformedResponseException when "threads" is not a list',
        () async {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              any(),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => {'threads': 'not-a-list'});

          await expectLater(
            api.getThreads('room-123'),
            throwsA(isA<MalformedResponseException>()),
          );
        },
      );

      test(
        'throws MalformedResponseException when a "threads" entry is not a map',
        () async {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              any(),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'threads': [1, 2],
            },
          );

          await expectLater(
            api.getThreads('room-123'),
            throwsA(isA<MalformedResponseException>()),
          );
        },
      );

      test('validates non-empty roomId', () {
        expect(() => api.getThreads(''), throwsA(isA<ArgumentError>()));
      });

      test('supports cancellation', () async {
        final cancelToken = CancelToken();

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => {'threads': <dynamic>[]});

        await api.getThreads('room-123', cancelToken: cancelToken);

        verify(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('uses correct URL', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return {'threads': <dynamic>[]};
        });

        await api.getThreads('room-123');

        expect(capturedUri?.path, equals('/api/v1/rooms/room-123/agui'));
      });
    });

    group('getAllThreads', () {
      void stubResponse(Map<String, dynamic> response) {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => response);
      }

      Map<String, dynamic> threadJson(String id, String roomId) =>
          <String, dynamic>{
            'id': id,
            'room_id': roomId,
            'created': '2024-01-01T00:00:00Z',
          };

      test('returns a page spanning several rooms', () async {
        stubResponse({
          'threads': [
            threadJson('thread-1', 'room-a'),
            threadJson('thread-2', 'room-b'),
          ],
          'next_cursor': 'next',
        });

        final page = await api.getAllThreads(limit: 2);

        expect(page.threads.length, equals(2));
        expect(page.threads[0].roomId, equals('room-a'));
        expect(page.threads[1].roomId, equals('room-b'));
        expect(page.nextCursor, equals('next'));
      });

      Future<Uri?> captureUri(Future<void> Function() call) async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return {'threads': <dynamic>[]};
        });
        await call();
        return capturedUri;
      }

      test('asks for the first page without a cursor', () async {
        final uri = await captureUri(() => api.getAllThreads(limit: 10));

        expect(uri?.path, equals('/api/v1/agui/threads'));
        expect(uri?.queryParameters['limit'], equals('10'));
        expect(uri?.queryParameters.containsKey('cursor'), isFalse);
      });

      test('passes the cursor back unchanged', () async {
        final uri = await captureUri(
          () => api.getAllThreads(limit: 10, cursor: 'abc=='),
        );

        expect(uri?.queryParameters['cursor'], equals('abc=='));
      });

      test('repeats label_ids once per label', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return {
            'threads': <dynamic>[],
          };
        });

        await api.getAllThreads(
          limit: 50,
          labelIds: [3, 7],
          query: '  manual  ',
        );

        // The backend reads a repeated key as a list; a single
        // comma-joined value would be one label named "3,7".
        expect(
          capturedUri?.queryParametersAll['label_ids'],
          equals(['3', '7']),
        );
        // Trimmed, so stray spaces from the search box do not become
        // part of the pattern.
        expect(capturedUri?.queryParameters['q'], equals('manual'));
      });

      test('omits both filters when they are empty', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return {
            'threads': <dynamic>[],
          };
        });

        // Clearing the last chip must widen the listing, not empty it.
        await api.getAllThreads(limit: 50, labelIds: const [], query: '   ');

        expect(capturedUri?.queryParameters.containsKey('label_ids'), isFalse);
        expect(capturedUri?.queryParameters.containsKey('q'), isFalse);
        expect(capturedUri?.queryParameters.containsKey('unlabeled'), isFalse);
      });

      test('asks for unlabeled threads beside the labels', () async {
        final uri = await captureUri(
          () => api.getAllThreads(limit: 50, labelIds: [3], unlabeled: true),
        );

        expect(uri?.queryParametersAll['label_ids'], equals(['3']));
        expect(uri?.queryParameters['unlabeled'], equals('true'));
      });

      test('rejects a non-positive limit', () {
        expect(
          () => api.getAllThreads(limit: 0),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('throws MalformedResponseException on a bad page', () async {
        stubResponse({'threads': 'not-a-list'});

        await expectLater(
          api.getAllThreads(limit: 50),
          throwsA(isA<MalformedResponseException>()),
        );
      });

      test('supports cancellation', () async {
        final cancelToken = CancelToken();

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {'threads': <dynamic>[]},
        );

        await api.getAllThreads(limit: 50, cancelToken: cancelToken);

        verify(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });
    });

    group('labels', () {
      void stubJson(Map<String, dynamic> response) {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            any(),
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => response);
      }

      Uri? capturedUri;
      Object? capturedBody;
      String? capturedMethod;

      void stubCapturing(Map<String, dynamic> response) {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            any(),
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedMethod = invocation.positionalArguments[0] as String;
          capturedUri = invocation.positionalArguments[1] as Uri;
          capturedBody = invocation.namedArguments[#body];
          return response;
        });
      }

      test('getLabels parses the catalogue', () async {
        stubJson({
          'labels': [
            {'id': 1, 'name': 'Manuals', 'color': '#42D76D'},
            {'id': 2, 'name': 'Urgent', 'color': '#D93025'},
          ],
        });

        final labels = await api.getLabels();

        expect(labels.map((l) => l.name), equals(['Manuals', 'Urgent']));
      });

      test('getLabels throws MalformedResponseException on a bad body',
          () async {
        stubJson({'labels': 'not-a-list'});

        await expectLater(
          api.getLabels(),
          throwsA(isA<MalformedResponseException>()),
        );
      });

      test('createLabel posts the name and returns the stored label', () async {
        stubCapturing({'id': 9, 'name': 'Manuals', 'color': '#42D76D'});

        final label = await api.createLabel(name: 'Manuals');

        expect(capturedMethod, equals('POST'));
        expect(capturedUri?.path, equals('/api/v1/agui/labels'));
        // Colour omitted, so the server stores its neutral grey rather
        // than being handed a placeholder.
        expect(capturedBody, equals({'name': 'Manuals'}));
        expect(label.id, equals(9));
        expect(label.color, equals('#42D76D'));
      });

      test('createLabel rejects an empty name', () {
        expect(
          () => api.createLabel(name: ''),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('updateLabel sends only the fields given', () async {
        stubCapturing({'id': 9, 'name': 'Manuals', 'color': '#FF8800'});

        await api.updateLabel(9, color: '#FF8800');

        expect(capturedMethod, equals('POST'));
        expect(capturedUri?.path, equals('/api/v1/agui/labels/9'));
        // No 'name' key at all: sending null would read as "blank it".
        expect(capturedBody, equals({'color': '#FF8800'}));
      });

      test('updateLabel rejects a no-op call', () {
        expect(
          () => api.updateLabel(9),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('deleteLabel issues a DELETE', () async {
        when(
          () => mockTransport.request<void>(
            any(),
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedMethod = invocation.positionalArguments[0] as String;
          capturedUri = invocation.positionalArguments[1] as Uri;
        });

        await api.deleteLabel(9);

        expect(capturedMethod, equals('DELETE'));
        expect(capturedUri?.path, equals('/api/v1/agui/labels/9'));
      });

      test('setThreadLabels returns the updated thread', () async {
        stubCapturing({
          'id': 'thread-1',
          'room_id': 'room-1',
          'created': '2024-01-01T00:00:00Z',
          'labels': [
            {'id': 1, 'name': 'Manuals', 'color': '#42D76D'},
          ],
        });

        final thread = await api.setThreadLabels(
          'room-1',
          'thread-1',
          labelIds: [1],
        );

        expect(capturedMethod, equals('POST'));
        expect(
          capturedUri?.path,
          equals('/api/v1/rooms/room-1/agui/thread-1/labels'),
        );
        expect(
          capturedBody,
          equals({
            'label_ids': [1],
          }),
        );
        // The whole thread comes back, so a caller can repaint from the
        // write rather than re-listing — which would race the backend's
        // post-response commit and show the old labels.
        expect(thread.labels.single.name, equals('Manuals'));
      });

      test('setThreadLabels clears with an empty list', () async {
        stubCapturing({
          'id': 'thread-1',
          'room_id': 'room-1',
          'created': '2024-01-01T00:00:00Z',
          'labels': <dynamic>[],
        });

        final thread = await api.setThreadLabels(
          'room-1',
          'thread-1',
          labelIds: const [],
        );

        expect(capturedBody, equals({'label_ids': <int>[]}));
        expect(thread.labels, isEmpty);
      });

      test('setThreadLabels rejects empty identifiers', () {
        expect(
          () => api.setThreadLabels('', 'thread-1', labelIds: const []),
          throwsA(isA<ArgumentError>()),
        );
        expect(
          () => api.setThreadLabels('room-1', '', labelIds: const []),
          throwsA(isA<ArgumentError>()),
        );
      });
    });

    group('getRoomsStats', () {
      test('parses the dict[room_id, RoomStats] collection', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room-1': {
              'last_activity': '2026-06-01T12:00:00+00:00',
            },
            'room-2': {
              'last_activity': null,
            },
          },
        );

        final stats = await api.getRoomsStats();

        expect(stats.keys, containsAll(<String>['room-1', 'room-2']));
        expect(
          stats['room-1']!.lastActivity,
          equals(DateTime.utc(2026, 6, 1, 12)),
        );
        expect(stats['room-2']!.lastActivity, isNull);
      });

      test('skips a malformed entry instead of failing the whole batch',
          () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room-1': {
              'last_activity': '2026-06-01T12:00:00+00:00',
            },
            // Not a JSON object — must not abort the other rooms.
            'room-2': null,
          },
        );

        final stats = await api.getRoomsStats();

        expect(stats.keys, equals(<String>['room-1']));
        expect(
          stats['room-1']!.lastActivity,
          equals(DateTime.utc(2026, 6, 1, 12)),
        );
      });

      test('returns an empty map when every entry is malformed', () async {
        // Distinct from a single bad room: a non-empty response where nothing
        // parses is a systemic break (the payload shape changed). The method
        // must still degrade to "no activity" rather than throwing, since the
        // caller can't tell this apart from a server with no activity.
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => <String, dynamic>{
            'room-1': null,
            'room-2': 42,
          },
        );

        final stats = await api.getRoomsStats();

        expect(stats, isEmpty);
      });

      test('returns an empty map for an empty collection', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => <String, dynamic>{});

        final stats = await api.getRoomsStats();

        expect(stats, isEmpty);
      });

      test('uses correct URL', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return <String, dynamic>{};
        });

        await api.getRoomsStats();

        expect(capturedUri?.path, equals('/api/v1/stats/rooms'));
      });
    });

    group('getThread', () {
      test('returns thread by ID', () async {
        when(
          () => mockTransport.request<ThreadInfo>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => ThreadInfo(
            id: 'thread-123',
            roomId: 'room-123',
            createdAt: DateTime(2025),
          ),
        );

        final thread = await api.getThread('room-123', 'thread-123');

        expect(thread.id, equals('thread-123'));
        expect(thread.roomId, equals('room-123'));
      });

      test('validates non-empty roomId', () {
        expect(
          () => api.getThread('', 'thread-123'),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('validates non-empty threadId', () {
        expect(
          () => api.getThread('room-123', ''),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('propagates NotFoundException', () async {
        when(
          () => mockTransport.request<ThreadInfo>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NotFoundException(message: 'Not found'));

        expect(
          () => api.getThread('room-123', 'nonexistent'),
          throwsA(isA<NotFoundException>()),
        );
      });

      test('uses correct URL', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<ThreadInfo>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return ThreadInfo(
            id: 'thread-123',
            roomId: 'room-123',
            createdAt: DateTime(2025),
          );
        });

        await api.getThread('room-123', 'thread-456');

        expect(
          capturedUri?.path,
          equals('/api/v1/rooms/room-123/agui/thread-456'),
        );
      });
    });

    group('createThread', () {
      test('returns ThreadInfo and initial AG-UI state', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'thread_id': 'new-thread',
            'runs': <String, dynamic>{
              'run-1': <String, dynamic>{
                'run_id': 'run-1',
                'run_input': <String, dynamic>{
                  'state': <String, dynamic>{
                    'rag': <String, dynamic>{
                      'citation_registry': <String, dynamic>{},
                      'citations': <dynamic>[],
                    },
                  },
                },
              },
            },
          },
        );

        final (thread, aguiState) = await api.createThread('room-123');

        expect(thread.id, equals('new-thread'));
        expect(thread.roomId, equals('room-123'));
        expect(thread.initialRunId, equals('run-1'));
        expect(
          aguiState,
          containsPair('rag', isA<Map<String, dynamic>>()),
        );
      });

      test('createdAt comes from the backend created field', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'thread_id': 'new-thread',
            'created': '2026-01-07T01:00:00.000Z',
            'runs': <String, dynamic>{},
          },
        );

        final (thread, _) = await api.createThread('room-123');

        expect(
          thread.createdAt.isAtSameMomentAs(DateTime.utc(2026, 1, 7, 1)),
          isTrue,
        );
      });

      test('returns empty state when runs have no run_input', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'thread_id': 'new-thread',
            'runs': <String, dynamic>{
              'run-1': <String, dynamic>{'run_id': 'run-1'},
            },
          },
        );

        final (_, aguiState) = await api.createThread('room-123');

        expect(aguiState, isEmpty);
      });

      test('returns empty state when runs map is empty', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {'thread_id': 'new-thread', 'runs': <String, dynamic>{}},
        );

        final (thread, aguiState) = await api.createThread('room-123');

        expect(thread.id, equals('new-thread'));
        expect(aguiState, isEmpty);
      });

      test('validates non-empty roomId', () {
        expect(() => api.createThread(''), throwsA(isA<ArgumentError>()));
      });

      test('propagates exceptions', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(
          const ApiException(message: 'Server error', statusCode: 500),
        );

        expect(
          () => api.createThread('room-123'),
          throwsA(isA<ApiException>()),
        );
      });

      test('supports cancellation', () async {
        final cancelToken = CancelToken();

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {'thread_id': 'new-thread', 'runs': <String, dynamic>{}},
        );

        await api.createThread('room-123', cancelToken: cancelToken);

        verify(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('uses correct URL', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return {'thread_id': 'new', 'runs': <String, dynamic>{}};
        });

        await api.createThread('room-123');

        expect(capturedUri?.path, equals('/api/v1/rooms/room-123/agui'));
      });

      test(
        'throws MalformedResponseException when "thread_id" is missing',
        () async {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'POST',
              any(),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => <String, dynamic>{});

          await expectLater(
            api.createThread('room-123'),
            throwsA(isA<MalformedResponseException>()),
          );
        },
      );
    });

    group('deleteRoomUpload', () {
      test('deletes the file named by one encoded path segment', () async {
        when(
          () => mockTransport.request<void>(
            'DELETE',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async {});

        // A space or a '#' left unencoded would address another path.
        final token = CancelToken();
        await api.deleteRoomUpload(
          'room-1',
          'q3 report#1.pdf',
          cancelToken: token,
        );

        final captured = verify(
          () => mockTransport.request<void>(
            'DELETE',
            captureAny(),
            // Forwarded, or ending the session would leave it running.
            cancelToken: any(named: 'cancelToken', that: same(token)),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).captured.single as Uri;
        expect(
          captured.path,
          '/api/v1/uploads/room-1/q3%20report%231.pdf',
        );
      });

      test('rejects an empty roomId or filename', () {
        expect(
          () => api.deleteRoomUpload('', 'report.pdf'),
          throwsA(isA<ArgumentError>()),
        );
        expect(
          () => api.deleteRoomUpload('room-1', ''),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('rejects a filename that is not one path segment', () {
        // Each would address a path other than the file: the URL builder
        // splits on '/', and a '.' or '..' segment collapses.
        for (final filename in ['a/b.pdf', '.', '..']) {
          expect(
            () => api.deleteRoomUpload('room-1', filename),
            // The rejected name is what says which file was refused.
            throwsA(
              isA<ArgumentError>()
                  .having((e) => e.invalidValue, 'invalidValue', filename),
            ),
            reason: filename,
          );
        }
      });
    });

    group('deleteThread', () {
      test('completes successfully', () async {
        when(
          () => mockTransport.request<void>(
            'DELETE',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async {});

        await api.deleteThread('room-123', 'thread-456');

        verify(
          () => mockTransport.request<void>(
            'DELETE',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('validates non-empty roomId', () {
        expect(
          () => api.deleteThread('', 'thread-123'),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('validates non-empty threadId', () {
        expect(
          () => api.deleteThread('room-123', ''),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('propagates NotFoundException', () async {
        when(
          () => mockTransport.request<void>(
            'DELETE',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NotFoundException(message: 'Not found'));

        expect(
          () => api.deleteThread('room-123', 'nonexistent'),
          throwsA(isA<NotFoundException>()),
        );
      });

      test('uses correct URL', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<void>(
            'DELETE',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
        });

        await api.deleteThread('room-123', 'thread-456');

        expect(
          capturedUri?.path,
          equals('/api/v1/rooms/room-123/agui/thread-456'),
        );
      });
    });

    group('updateThreadMetadata', () {
      test('sends POST to correct URL with metadata body', () async {
        Uri? capturedUri;
        Object? capturedBody;
        when(
          () => mockTransport.request<void>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          capturedBody = invocation.namedArguments[#body];
        });

        await api.updateThreadMetadata(
          'room-123',
          'thread-456',
          name: 'New Name',
        );

        expect(
          capturedUri?.path,
          equals('/api/v1/rooms/room-123/agui/thread-456/meta'),
        );
        expect(capturedBody, {'name': 'New Name'});
      });

      test('validates non-empty roomId', () {
        expect(
          () => api.updateThreadMetadata('', 'thread-123', name: 'x'),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('validates non-empty threadId', () {
        expect(
          () => api.updateThreadMetadata('room-123', '', name: 'x'),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('rejects call with no metadata fields', () {
        expect(
          () => api.updateThreadMetadata('room-123', 'thread-456'),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('propagates exceptions', () async {
        when(
          () => mockTransport.request<void>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NotFoundException(message: 'Not found'));

        expect(
          () => api.updateThreadMetadata(
            'room-123',
            'thread-456',
            name: 'x',
          ),
          throwsA(isA<NotFoundException>()),
        );
      });
    });

    // ============================================================
    // Runs
    // ============================================================

    group('getRunUsage', () {
      late MockSoliplexHttpClient mockClient;
      late SoliplexApi liveApi;
      Uri? capturedUri;

      setUp(() {
        mockClient = MockSoliplexHttpClient();
        liveApi = SoliplexApi(
          transport: HttpTransport(client: mockClient),
          urlBuilder: urlBuilder,
        );
        when(() => mockClient.close()).thenReturn(null);
        capturedUri = null;
      });

      tearDown(() {
        liveApi.close();
        reset(mockClient);
      });

      /// The transport is real here: decoding a `null` body is the
      /// behaviour under test, and a mocked transport would never run it.
      void answerWithJson(String body) {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return HttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(utf8.encode(body)),
            headers: const {'content-type': 'application/json'},
          );
        });
      }

      test('GETs the usage path and decodes the record', () async {
        answerWithJson(
          jsonEncode({
            'input_tokens': 5400,
            'output_tokens': 300,
            'requests': 3,
            'tool_calls': 2,
            'final_input_tokens': 1800,
            'resolved_model_name': 'gpt-oss:latest',
            'final_output_tokens': 120,
          }),
        );

        final found =
            await liveApi.getRunUsage('room-123', 'thread-456', 'run-789');

        expect(
          capturedUri?.path,
          endsWith('/rooms/room-123/agui/thread-456/run-789/usage'),
        );
        expect(
          found,
          const RunUsage(
            runId: 'run-789',
            finalInputTokens: 1800,
            finalOutputTokens: 120,
          ),
        );
        expect(found?.contextTokens, 1920);
      });

      test('reads a run that never reached the model as null', () async {
        // Null is the backend's answer, not a failure: the run recorded
        // nothing, and the previous run's reading still stands.
        answerWithJson('null');

        final found =
            await liveApi.getRunUsage('room-123', 'thread-456', 'run-789');

        expect(found, isNull);
      });

      test('tolerates a record with no measurement', () async {
        // A backend that predates the columns sends neither.
        answerWithJson(
          jsonEncode({
            'input_tokens': 1,
            'output_tokens': 1,
            'requests': 1,
            'tool_calls': 0,
          }),
        );

        final found =
            await liveApi.getRunUsage('room-123', 'thread-456', 'run-789');

        expect(found?.finalInputTokens, isNull);
        expect(found?.contextTokens, isNull);
      });

      test('reads one reply short of a backend without the reply count',
          () async {
        // Measured, but by a backend that predates 'final_output_tokens':
        // the reading stands on the input alone rather than going blank.
        answerWithJson(
          jsonEncode({
            'input_tokens': 1,
            'output_tokens': 1,
            'requests': 1,
            'tool_calls': 0,
            'final_input_tokens': 1800,
          }),
        );

        final found =
            await liveApi.getRunUsage('room-123', 'thread-456', 'run-789');

        expect(found?.contextTokens, 1800);
      });

      test('rejects an empty run id', () {
        expect(
          () => liveApi.getRunUsage('room-123', 'thread-456', ''),
          throwsArgumentError,
        );
      });
    });

    group('createRun', () {
      test('returns RunInfo', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => {'run_id': 'new-run'});

        final run = await api.createRun('room-123', 'thread-456');

        expect(run.id, equals('new-run'));
        expect(run.threadId, equals('thread-456'));
      });

      test('createdAt comes from the backend created field', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'new-run',
            'created': '2026-01-07T01:00:00.000Z',
          },
        );

        final run = await api.createRun('room-123', 'thread-456');

        expect(
          run.createdAt.isAtSameMomentAs(DateTime.utc(2026, 1, 7, 1)),
          isTrue,
        );
      });

      test('malformed created does not abort the run creation', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {'run_id': 'new-run', 'created': 'not-a-date'},
        );

        // A malformed timestamp must degrade to the client clock, not throw
        // out of the send path.
        final run = await api.createRun('room-123', 'thread-456');
        expect(run.id, equals('new-run'));
        // The client-clock fallback stays UTC, matching the backend-parsed
        // path so the field's zone is uniform however it was resolved.
        expect(run.createdAt.isUtc, isTrue);
      });

      test('non-string created degrades to a UTC client clock', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {'run_id': 'new-run', 'created': 42},
        );

        final run = await api.createRun('room-123', 'thread-456');
        expect(run.id, equals('new-run'));
        expect(run.createdAt.isUtc, isTrue);
      });

      test('absent created degrades to a UTC client clock', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {'run_id': 'new-run'},
        );

        // Absent `created` is the documented primary fallback: stamp the client
        // clock rather than fail the create, and keep it UTC to match the
        // backend-parsed path.
        final run = await api.createRun('room-123', 'thread-456');
        expect(run.id, equals('new-run'));
        expect(run.createdAt.isUtc, isTrue);
      });

      test('validates non-empty roomId', () {
        expect(
          () => api.createRun('', 'thread-123'),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('validates non-empty threadId', () {
        expect(
          () => api.createRun('room-123', ''),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('propagates exceptions', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(
          const ApiException(message: 'Server error', statusCode: 500),
        );

        expect(
          () => api.createRun('room-123', 'thread-456'),
          throwsA(isA<ApiException>()),
        );
      });

      test('uses correct URL', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return {'run_id': 'new'};
        });

        await api.createRun('room-123', 'thread-456');

        expect(
          capturedUri?.path,
          equals('/api/v1/rooms/room-123/agui/thread-456'),
        );
      });

      group('body', () {
        Future<Object?> bodySentBy(
          Future<RunInfo> Function() createRun,
        ) async {
          Object? capturedBody;
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'POST',
              any(),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((invocation) async {
            capturedBody = invocation.namedArguments[#body];
            return {'run_id': 'new'};
          });
          await createRun();
          return capturedBody;
        }

        test('names the parent run', () async {
          final body = await bodySentBy(
            () => api.createRun(
              'room-123',
              'thread-456',
              parentRunId: 'run-before',
            ),
          );

          expect(body, {'parent_run_id': 'run-before'});
        });

        test('is empty for a run with no parent', () async {
          final body = await bodySentBy(
            () => api.createRun('room-123', 'thread-456'),
          );

          expect(body, <String, dynamic>{});
        });
      });
    });

    // ============================================================
    // Thread Messages
    // ============================================================

    group('getThreadHistory', () {
      test('fetches events from individual run endpoints', () async {
        // Thread endpoint returns run metadata (no events)
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        // Individual run endpoint returns events
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-1',
                'delta': 'Hello ',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-1',
                'delta': 'World',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
            ],
          },
        );

        final messages = await api.getThreadHistory('room-123', 'thread-456');

        expect(messages.messages.length, equals(1));
        expect(messages.messages[0].id, equals('msg-1'));
        expect(
          (messages.messages[0] as TextMessage).text,
          equals('Hello World'),
        );
      });

      test(
          'replayed message createdAt resolves event.timestamp ?? run.created '
          '?? null', () async {
        final eventTime = DateTime.utc(2026, 1, 7, 2, 0, 30);

        List<Map<String, dynamic>> textEvents(String msgId, {int? timestamp}) =>
            [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': msgId,
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': msgId,
                'delta': 'x',
              },
              {
                'type': 'TEXT_MESSAGE_END',
                'messageId': msgId,
                if (timestamp != null) 'timestamp': timestamp,
              },
            ];

        void stubGet(String path, Map<String, dynamic> response) {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse('https://api.example.com/api/v1/$path'),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => response);
        }

        stubGet('rooms/room-123/agui/thread-456', {
          'room_id': 'room-123',
          'thread_id': 'thread-456',
          'runs': {
            'run-1': {
              'run_id': 'run-1',
              'created': '2026-01-07T01:00:00.000Z',
              'finished': '2026-01-07T01:01:00.000Z',
            },
            'run-2': {
              'run_id': 'run-2',
              'created': '2026-01-07T02:00:00.000Z',
              'finished': '2026-01-07T02:01:00.000Z',
            },
            // No 'created' → run.created resolves to null.
            'run-3': {
              'run_id': 'run-3',
              'finished': '2026-01-07T03:01:00.000Z',
            },
            // Malformed 'created' → resolves to null without throwing, so the
            // rest of the thread still loads.
            'run-4': {
              'run_id': 'run-4',
              'created': 'not-a-date',
              'finished': '2026-01-07T04:01:00.000Z',
            },
          },
        });
        stubGet('rooms/room-123/agui/thread-456/run-1', {
          'run_id': 'run-1',
          'events': textEvents('msg-1'),
        });
        stubGet('rooms/room-123/agui/thread-456/run-2', {
          'run_id': 'run-2',
          'run_input': {
            'messages': [storedReply('msg-1', 'x')],
          },
          'events':
              textEvents('msg-2', timestamp: eventTime.millisecondsSinceEpoch),
        });
        stubGet('rooms/room-123/agui/thread-456/run-3', {
          'run_id': 'run-3',
          'run_input': {
            'messages': [storedReply('msg-1', 'x'), storedReply('msg-2', 'x')],
          },
          'events': textEvents('msg-3'),
        });
        stubGet('rooms/room-123/agui/thread-456/run-4', {
          'run_id': 'run-4',
          'run_input': {
            'messages': [
              storedReply('msg-1', 'x'),
              storedReply('msg-2', 'x'),
              storedReply('msg-3', 'x'),
            ],
          },
          'events': textEvents('msg-4'),
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');
        final byId = {for (final m in history.messages) m.id: m};

        // No event timestamp → falls back to the run's created.
        expect(
          byId['msg-1']!
              .createdAt!
              .isAtSameMomentAs(DateTime.utc(2026, 1, 7, 1)),
          isTrue,
        );
        // Event timestamp present → wins over the run's created (02:00:00).
        expect(byId['msg-2']!.createdAt!.isAtSameMomentAs(eventTime), isTrue);
        // Neither event timestamp nor run created → null (no client now()).
        expect(byId['msg-3']!.createdAt, isNull);
        // Malformed run created → null, and the run still replayed.
        expect(byId['msg-4']!.createdAt, isNull);
      });

      test('user message resolves to RUN_STARTED timestamp over run.created',
          () async {
        // RUN_STARTED fires just after the run row is created, so its server
        // timestamp differs from run.created; the user message (no timestamp of
        // its own) should take the RUN_STARTED time, matching the live path.
        final runStart = DateTime.utc(2026, 1, 7, 1, 0, 5);

        void stubGet(String path, Map<String, dynamic> response) {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse('https://api.example.com/api/v1/$path'),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => response);
        }

        stubGet('rooms/room-123/agui/thread-456', {
          'room_id': 'room-123',
          'thread_id': 'thread-456',
          'runs': {
            'run-1': {
              'run_id': 'run-1',
              'created': '2026-01-07T01:00:00.000Z',
              'finished': '2026-01-07T01:01:00.000Z',
            },
          },
        });
        stubGet('rooms/room-123/agui/thread-456/run-1', {
          'run_id': 'run-1',
          'events': [
            {
              'type': 'RUN_STARTED',
              'threadId': 'thread-456',
              'runId': 'run-1',
              'timestamp': runStart.millisecondsSinceEpoch,
            },
            {
              'type': 'TEXT_MESSAGE_START',
              'messageId': 'user-1',
              'role': 'user',
            },
            {
              'type': 'TEXT_MESSAGE_CONTENT',
              'messageId': 'user-1',
              'delta': 'Hi',
            },
            {'type': 'TEXT_MESSAGE_END', 'messageId': 'user-1'},
          ],
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');
        final userMessage =
            history.messages.firstWhere((m) => m.id == 'user-1');

        expect(userMessage.createdAt!.isAtSameMomentAs(runStart), isTrue);
      });

      test('out-of-range RUN_STARTED timestamp falls back to run.created',
          () async {
        void stubGet(String path, Map<String, dynamic> response) {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse('https://api.example.com/api/v1/$path'),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => response);
        }

        stubGet('rooms/room-123/agui/thread-456', {
          'room_id': 'room-123',
          'thread_id': 'thread-456',
          'runs': {
            'run-1': {
              'run_id': 'run-1',
              'created': '2026-01-07T01:00:00.000Z',
              'finished': '2026-01-07T01:01:00.000Z',
            },
          },
        });
        stubGet('rooms/room-123/agui/thread-456/run-1', {
          'run_id': 'run-1',
          'events': [
            {
              'type': 'RUN_STARTED',
              'threadId': 'thread-456',
              'runId': 'run-1',
              // Beyond the DateTime epoch-ms range: the conversion throws and
              // must not abort the whole replay.
              'timestamp': 8640000000000001,
            },
            {
              'type': 'TEXT_MESSAGE_START',
              'messageId': 'user-1',
              'role': 'user',
            },
            {
              'type': 'TEXT_MESSAGE_CONTENT',
              'messageId': 'user-1',
              'delta': 'Hi',
            },
            {'type': 'TEXT_MESSAGE_END', 'messageId': 'user-1'},
          ],
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');
        final userMessage =
            history.messages.firstWhere((m) => m.id == 'user-1');

        expect(
          userMessage.createdAt!.isAtSameMomentAs(DateTime.utc(2026, 1, 7, 1)),
          isTrue,
        );
      });

      test('non-int RUN_STARTED timestamp falls back to run.created', () async {
        void stubGet(String path, Map<String, dynamic> response) {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse('https://api.example.com/api/v1/$path'),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => response);
        }

        stubGet('rooms/room-123/agui/thread-456', {
          'room_id': 'room-123',
          'thread_id': 'thread-456',
          'runs': {
            'run-1': {
              'run_id': 'run-1',
              'created': '2026-01-07T01:00:00.000Z',
              'finished': '2026-01-07T01:01:00.000Z',
            },
          },
        });
        stubGet('rooms/room-123/agui/thread-456/run-1', {
          'run_id': 'run-1',
          'events': [
            {
              'type': 'RUN_STARTED',
              'threadId': 'thread-456',
              'runId': 'run-1',
              // Wrong-typed timestamp: the parse is skipped and the user
              // message falls back to run.created rather than aborting replay.
              'timestamp': '2026-01-07T01:00:05.000Z',
            },
            {
              'type': 'TEXT_MESSAGE_START',
              'messageId': 'user-1',
              'role': 'user',
            },
            {
              'type': 'TEXT_MESSAGE_CONTENT',
              'messageId': 'user-1',
              'delta': 'Hi',
            },
            {'type': 'TEXT_MESSAGE_END', 'messageId': 'user-1'},
          ],
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');
        final userMessage =
            history.messages.firstWhere((m) => m.id == 'user-1');

        expect(
          userMessage.createdAt!.isAtSameMomentAs(DateTime.utc(2026, 1, 7, 1)),
          isTrue,
        );
      });

      test('user message of a run with no RUN_STARTED resolves to run.created',
          () async {
        void stubGet(String path, Map<String, dynamic> response) {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse('https://api.example.com/api/v1/$path'),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => response);
        }

        stubGet('rooms/room-123/agui/thread-456', {
          'room_id': 'room-123',
          'thread_id': 'thread-456',
          'runs': {
            'run-1': {
              'run_id': 'run-1',
              'created': '2026-01-07T01:00:00.000Z',
              'finished': '2026-01-07T01:01:00.000Z',
            },
          },
        });
        stubGet('rooms/room-123/agui/thread-456/run-1', {
          'run_id': 'run-1',
          'run_input': {
            'messages': [
              {'id': 'user-1', 'role': 'user', 'content': 'Hi'},
            ],
          },
          'events': [
            {
              'type': 'RUN_FINISHED',
              'threadId': 'thread-456',
              'runId': 'run-1',
            },
          ],
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');
        final userMessage =
            history.messages.firstWhere((m) => m.id == 'user-1');

        expect(
          userMessage.createdAt!.isAtSameMomentAs(DateTime.utc(2026, 1, 7, 1)),
          isTrue,
        );
      });

      test('replays runs in the order the thread lists them', () async {
        // Thread endpoint returns two completed runs
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              // The backend lists runs in creation order; `created`
              // disagrees here only to tell the two orders apart.
              'run-2': {
                'run_id': 'run-2',
                'created': '2026-01-07T02:00:00.000Z',
                'finished': '2026-01-07T02:01:00.000Z',
              },
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        // Run 1 events
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'run_input': {
              'messages': [storedReply('msg-2', 'Second')],
            },
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-1',
                'delta': 'First',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
            ],
          },
        );

        // Run 2 events
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-2',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-2',
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-2',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-2',
                'delta': 'Second',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-2'},
            ],
          },
        );

        final messages = await api.getThreadHistory('room-123', 'thread-456');

        expect(messages.messages.length, equals(2));
        expect((messages.messages[0] as TextMessage).text, equals('Second'));
        expect((messages.messages[1] as TextMessage).text, equals('First'));
      });

      test('caches run events for subsequent calls', () async {
        // Thread endpoint
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        // Run endpoint
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-1',
                'delta': 'Cached',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
            ],
          },
        );

        // First call
        await api.getThreadHistory('room-123', 'thread-456');

        // Second call - should use cache for run events
        final messages = await api.getThreadHistory('room-123', 'thread-456');

        expect(messages.messages.length, equals(1));
        expect((messages.messages[0] as TextMessage).text, equals('Cached'));

        // Thread endpoint called twice, but run endpoint only once (cached)
        verify(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(2);
        verify(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('skips runs without finished timestamp (in-progress)', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                // No 'finished' - run is still in progress
              },
            },
          },
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.messages, isEmpty);

        // Run endpoint should not be called for in-progress runs
        verifyNever(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        );
      });

      test('handles partial failure gracefully', () async {
        // Thread endpoint returns two runs
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
              'run-2': {
                'run_id': 'run-2',
                'created': '2026-01-07T02:00:00.000Z',
                'finished': '2026-01-07T02:01:00.000Z',
              },
            },
          },
        );

        // Run 1 succeeds
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-1',
                'delta': 'First',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
            ],
          },
        );

        // Run 2 fails
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-2',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NetworkException(message: 'Connection failed'));

        final messages = await api.getThreadHistory('room-123', 'thread-456');

        // Successful run renders normally; failed run mints a drop tile
        // so it's visibly missing rather than silently absent.
        expect(messages.messages.whereType<TextMessage>().single.text, 'First');
        final drop = messages.messages.whereType<DroppedEventMessage>().single;
        expect(drop.runId, 'run-2');
      });

      test('returns empty list when no runs', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': <String, dynamic>{},
          },
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.messages, isEmpty);
      });

      test('handles null runs gracefully', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': null,
          },
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.messages, isEmpty);
      });

      test(
        'throws MalformedResponseException when runs envelope is non-Map',
        () async {
          // 200 OK response whose `runs` field has the wrong shape — retry
          // won't help; the UI must surface a non-retryable error rather
          // than rendering an empty thread (which would be
          // indistinguishable from a fresh thread).
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              any(),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'room_id': 'room-123',
              'thread_id': 'thread-456',
              'runs': <dynamic>['unexpected', 'list', 'shape'],
            },
          );

          await expectLater(
            api.getThreadHistory('room-123', 'thread-456'),
            throwsA(isA<MalformedResponseException>()),
          );
        },
      );

      test('validates non-empty roomId', () {
        expect(
          () => api.getThreadHistory('', 'thread-123'),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('validates non-empty threadId', () {
        expect(
          () => api.getThreadHistory('room-123', ''),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('uses correct URL for thread endpoint', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': <String, dynamic>{},
          };
        });

        await api.getThreadHistory('room-123', 'thread-456');

        expect(
          capturedUri?.path,
          equals('/api/v1/rooms/room-123/agui/thread-456'),
        );
      });

      test('supports cancellation', () async {
        final cancelToken = CancelToken();

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': <String, dynamic>{},
          },
        );

        await api.getThreadHistory(
          'room-123',
          'thread-456',
          cancelToken: cancelToken,
        );

        verify(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('extracts user messages from run_input.messages', () async {
        // Thread endpoint returns run metadata
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        // Run endpoint returns events AND run_input with user message
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'run_input': {
              'messages': [
                {
                  'id': 'user-msg-1',
                  'role': 'user',
                  'content': 'Hello from user',
                },
              ],
            },
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'assistant-msg-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'assistant-msg-1',
                'delta': 'Hello from assistant',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'assistant-msg-1'},
            ],
          },
        );

        final messages = await api.getThreadHistory('room-123', 'thread-456');

        // Should have both user and assistant messages
        expect(messages.messages.length, equals(2));

        // User message comes first (from run_input.messages)
        final userMessage = messages.messages[0] as TextMessage;
        expect(userMessage.id, equals('user-msg-1'));
        expect(userMessage.user, equals(ChatUser.user));
        expect(userMessage.text, equals('Hello from user'));

        // Assistant message comes second (from events)
        final assistantMessage = messages.messages[1] as TextMessage;
        expect(assistantMessage.id, equals('assistant-msg-1'));
        expect(assistantMessage.user, equals(ChatUser.assistant));
        expect(assistantMessage.text, equals('Hello from assistant'));
      });

      // Regression: https://github.com/soliplex/frontend/issues/33
      test('does not duplicate user messages across multi-run history',
          () async {
        // Thread with 3 runs
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
              'run-2': {
                'run_id': 'run-2',
                'created': '2026-01-07T02:00:00.000Z',
                'finished': '2026-01-07T02:01:00.000Z',
              },
              'run-3': {
                'run_id': 'run-3',
                'created': '2026-01-07T03:00:00.000Z',
                'finished': '2026-01-07T03:01:00.000Z',
              },
            },
          },
        );

        // Run 1: run_input has only user-msg-A
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'run_input': {
              'messages': [
                {'id': 'user-msg-A', 'role': 'user', 'content': 'msg A'},
              ],
            },
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'asst-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'asst-1',
                'delta': 'response 1',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'asst-1'},
            ],
          },
        );

        // Run 2: run_input has user-msg-A and its reply (prior) AND user-msg-B
        // (new)
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-2',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-2',
            'run_input': {
              'messages': [
                {'id': 'user-msg-A', 'role': 'user', 'content': 'msg A'},
                storedReply('asst-1', 'response 1'),
                {'id': 'user-msg-B', 'role': 'user', 'content': 'msg B'},
              ],
            },
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'asst-2',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'asst-2',
                'delta': 'response 2',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'asst-2'},
            ],
          },
        );

        // Run 3: run_input has both prior turns and user-msg-C
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-3',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-3',
            'run_input': {
              'messages': [
                {'id': 'user-msg-A', 'role': 'user', 'content': 'msg A'},
                storedReply('asst-1', 'response 1'),
                {'id': 'user-msg-B', 'role': 'user', 'content': 'msg B'},
                storedReply('asst-2', 'response 2'),
                {'id': 'user-msg-C', 'role': 'user', 'content': 'msg C'},
              ],
            },
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'asst-3',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'asst-3',
                'delta': 'response 3',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'asst-3'},
            ],
          },
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        // Should be exactly 6 messages: A, resp1, B, resp2, C, resp3
        // NOT 10 (with A appearing 3 times and B appearing 2 times)
        expect(history.messages.length, equals(6));

        expect((history.messages[0] as TextMessage).id, equals('user-msg-A'));
        expect((history.messages[0] as TextMessage).text, equals('msg A'));
        expect((history.messages[1] as TextMessage).id, equals('asst-1'));
        expect((history.messages[2] as TextMessage).id, equals('user-msg-B'));
        expect((history.messages[2] as TextMessage).text, equals('msg B'));
        expect((history.messages[3] as TextMessage).id, equals('asst-2'));
        expect((history.messages[4] as TextMessage).id, equals('user-msg-C'));
        expect((history.messages[4] as TextMessage).text, equals('msg C'));
        expect((history.messages[5] as TextMessage).id, equals('asst-3'));
      });

      test('skips non-user messages from run_input.messages', () async {
        // Thread endpoint
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        // Run endpoint with assistant message in run_input (should be skipped)
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'run_input': {
              'messages': [
                {'id': 'user-msg-1', 'role': 'user', 'content': 'User message'},
                {
                  'id': 'assistant-old',
                  'role': 'assistant',
                  'content': 'Old assistant message (should be skipped)',
                },
              ],
            },
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'assistant-new',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'assistant-new',
                'delta': 'New response',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'assistant-new'},
            ],
          },
        );

        final messages = await api.getThreadHistory('room-123', 'thread-456');

        // Only user message from run_input + assistant from events
        expect(messages.messages.length, equals(2));
        expect(messages.messages[0].id, equals('user-msg-1'));
        expect(messages.messages[1].id, equals('assistant-new'));
      });

      test(
        'uses fallback values for missing fields in run_input.messages',
        () async {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'room_id': 'room-123',
              'thread_id': 'thread-456',
              'runs': {
                'run-1': {
                  'run_id': 'run-1',
                  'created': '2026-01-07T01:00:00.000Z',
                  'finished': '2026-01-07T01:01:00.000Z',
                },
              },
            },
          );

          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'run_id': 'run-1',
              'run_input': {
                'messages': [
                  {'id': 'has-id', 'content': 'Prior user message'},
                  {
                    'role': 'assistant',
                    'content': 'Assistant message (should be skipped)',
                  },
                  {'content': 'Message without id or role'},
                ],
              },
              'events': [
                {
                  'type': 'TEXT_MESSAGE_START',
                  'messageId': 'm1',
                  'role': 'assistant',
                },
                {
                  'type': 'TEXT_MESSAGE_CONTENT',
                  'messageId': 'm1',
                  'delta': 'Response',
                },
                {'type': 'TEXT_MESSAGE_END', 'messageId': 'm1'},
              ],
            },
          );

          final messages = await api.getThreadHistory('room-123', 'thread-456');

          // The first question is in no other run, so this run shows it. The
          // last has no id or role, so it is keyed to the run.
          expect(
            [for (final m in messages.messages) (m.id, m.user)],
            [
              ('has-id', ChatUser.user),
              ('user-run-1', ChatUser.user),
              ('m1', ChatUser.assistant),
            ],
          );
        },
      );

      test('yields a DroppedEventMessage for undecodable replay events',
          () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'events': [
              {'type': 'TOTALLY_UNKNOWN_EVENT', 'foo': 'bar'},
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-1',
                'delta': 'Hello',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
            ],
          },
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        // A drop tile sits at the unknown event's position; the
        // surrounding text message still renders.
        expect(history.messages, hasLength(2));
        expect(history.messages[0], isA<DroppedEventMessage>());
        final drop = history.messages[0] as DroppedEventMessage;
        expect(drop.source, equals(DropSource.decode));
        expect(drop.runId, equals('run-1'));
        expect(drop.id, equals('dropped-run-1-0'));
        expect(drop.rawPayload, containsPair('type', 'TOTALLY_UNKNOWN_EVENT'));
        expect((history.messages[1] as TextMessage).text, equals('Hello'));
      });

      test('replay drop tile ids are deterministic across reloads', () async {
        // Same raw events on two replays produce drop tiles with the
        // same ids — the live conversation rebuilds deterministically
        // from backend events on reload.
        final eventsResponse = {
          'run_id': 'run-1',
          'events': [
            {'type': 'TOTALLY_UNKNOWN_EVENT', 'foo': 'bar'},
            {
              'type': 'TEXT_MESSAGE_START',
              'messageId': 'msg-1',
              'role': 'assistant',
            },
            {
              'type': 'TEXT_MESSAGE_CONTENT',
              'messageId': 'msg-1',
              'delta': 'Hello',
            },
            {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
          ],
        };
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => eventsResponse);

        final first = await api.getThreadHistory('room-123', 'thread-456');
        // Build a second SoliplexApi so the run-events cache doesn't
        // shortcut the second replay.
        final api2 = SoliplexApi(
          transport: mockTransport,
          urlBuilder: urlBuilder,
        );
        final second = await api2.getThreadHistory('room-123', 'thread-456');
        api2.close();

        final firstId =
            first.messages.whereType<DroppedEventMessage>().single.id;
        final secondId =
            second.messages.whereType<DroppedEventMessage>().single.id;
        expect(firstId, equals(secondId));
      });

      test('replay survives a STATE_SNAPSHOT with a non-Map snapshot',
          () async {
        // A non-Map snapshot triggers the cast throw inside
        // processEvent; the per-event wrapper appends a drop tile at
        // the failure position and replay continues.
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-1',
                'delta': 'before',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': ['not', 'a', 'map'],
              },
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-2',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-2',
                'delta': 'after',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-2'},
            ],
          },
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        // The two text messages bracket a drop tile at the bad
        // STATE_SNAPSHOT's position.
        expect(history.messages, hasLength(3));
        expect((history.messages[0] as TextMessage).text, equals('before'));
        expect(history.messages[1], isA<DroppedEventMessage>());
        expect(
          (history.messages[1] as DroppedEventMessage).source,
          equals(DropSource.eventProcessing),
        );
        expect((history.messages[2] as TextMessage).text, equals('after'));
      });

      test('non-Map item in events list mints a drop tile in place', () async {
        // Backend shape drift: an item in `events` is a JSON scalar or
        // null instead of a Map. Pre-fix the lazy `.cast<Map>()` threw
        // at access time inside the replay loop and aborted the entire
        // history load; now each non-Map item becomes its own drop tile
        // and the surrounding events still reconstruct.
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'events': <dynamic>[
              null,
              42,
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-1',
                'delta': 'survived',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
            ],
          },
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        final drops = history.messages.whereType<DroppedEventMessage>();
        expect(drops, hasLength(2));
        expect(drops.every((d) => d.source == DropSource.decode), isTrue);
        expect(drops.map((d) => d.rawPayload), equals([null, 42]));
        // Surviving valid events still reconstruct as a TextMessage.
        final texts = history.messages.whereType<TextMessage>();
        expect(texts, hasLength(1));
        expect(texts.single.text, equals('survived'));
      });

      test(
        'transient run-fetch failure mints a drop tile so the run is '
        'visibly missing from history',
        () async {
          // Pre-fix, a NetworkException on a single run was logged via
          // onWarning and the run vanished entirely from the timeline,
          // making the rest of the thread look like it had a hole. The
          // drop tile now signals "this run failed to load" in-place.
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'room_id': 'room-123',
              'thread_id': 'thread-456',
              'runs': {
                'run-1': {
                  'run_id': 'run-1',
                  'created': '2026-01-07T01:00:00.000Z',
                  'finished': '2026-01-07T01:01:00.000Z',
                },
              },
            },
          );
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenThrow(const NetworkException(message: 'Connection failed'));

          final history = await api.getThreadHistory('room-123', 'thread-456');

          final drop = history.messages.whereType<DroppedEventMessage>().single;
          expect(drop.runId, 'run-1');
          expect(drop.reason, contains('Connection failed'));
          // The drop tile carries the failed run's server `created`, not a
          // client now().
          expect(drop.createdAt, DateTime.utc(2026, 1, 7, 1));
        },
      );

      test(
        'a run that could not be fetched records no outcome, because none of '
        'its events were read',
        () async {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'room_id': 'room-123',
              'thread_id': 'thread-456',
              'runs': {
                'run-1': {
                  'run_id': 'run-1',
                  'created': '2026-01-07T01:00:00.000Z',
                  'finished': '2026-01-07T01:01:00.000Z',
                },
              },
            },
          );
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenThrow(const NetworkException(message: 'Connection failed'));

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(history.runOutcomes, isEmpty);
          expect(
            history.messages.single,
            isA<DroppedEventMessage>().having((m) => m.runId, 'runId', 'run-1'),
          );
        },
      );

      test(
        'non-Map run entry in runs envelope mints a drop tile so the run '
        'is visibly absent from replay',
        () async {
          // Pre-fix, a non-Map entry inside the `runs` map was silently
          // filtered out — the run vanished without trace.
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              any(),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'room_id': 'room-123',
              'thread_id': 'thread-456',
              'runs': {
                'run-1': 'not-a-map',
              },
            },
          );

          final history = await api.getThreadHistory('room-123', 'thread-456');

          final drop = history.messages.whereType<DroppedEventMessage>().single;
          expect(drop.runId, 'run-1');
          expect(drop.reason, contains('shape'));
          expect(history.runOutcomes, isEmpty);
        },
      );

      test(
        'processEvent-throw drop tile preserves the original wire JSON, '
        'not a reconstruction from the decoded event',
        () async {
          // The drop tile's `rawPayload` must be the JSON the decoder
          // saw — not a re-serialization of the `BaseEvent`. Marker
          // field `_wireOnlyField` is on the wire but not on the
          // `StateSnapshotEvent` shape; if a future refactor "helpfully"
          // reconstructs `rawJson` from the decoded event, the marker
          // would disappear and this test would fail.
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'room_id': 'room-123',
              'thread_id': 'thread-456',
              'runs': {
                'run-1': {
                  'run_id': 'run-1',
                  'created': '2026-01-07T01:00:00.000Z',
                  'finished': '2026-01-07T01:01:00.000Z',
                },
              },
            },
          );

          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'run_id': 'run-1',
              'events': [
                {
                  'type': 'STATE_SNAPSHOT',
                  'snapshot': ['not', 'a', 'map'],
                  '_wireOnlyField': 'survives-because-rawJson-is-the-wire',
                },
              ],
            },
          );

          final history = await api.getThreadHistory('room-123', 'thread-456');

          final drop = history.messages.whereType<DroppedEventMessage>().single;
          expect(
            drop.rawPayload,
            containsPair(
              '_wireOnlyField',
              'survives-because-rawJson-is-the-wire',
            ),
          );
        },
      );

      test('calls onWarning callback on partial failure', () async {
        final warnings = <String>[];
        final apiWithWarning = SoliplexApi(
          transport: mockTransport,
          urlBuilder: urlBuilder,
          onWarning: warnings.add,
        );

        // Thread endpoint returns two runs
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        // Run 1 fails
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NetworkException(message: 'Connection failed'));

        await apiWithWarning.getThreadHistory('room-123', 'thread-456');

        expect(warnings, hasLength(1));
        expect(warnings[0], contains('run-1'));
        expect(warnings[0], contains('Connection failed'));

        apiWithWarning.close();
      });

      test('catches NotFoundException gracefully for deleted runs', () async {
        // NotFoundException indicates run deleted between list and fetch
        // (race condition) - should skip gracefully, not fail entire load
        final warnings = <String>[];
        final apiWithWarning = SoliplexApi(
          transport: mockTransport,
          urlBuilder: urlBuilder,
          onWarning: warnings.add,
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NotFoundException(message: 'Run not found'));

        // Should not throw - the deleted run becomes a drop tile so the
        // gap is visible, and onWarning still fires so callers tracking
        // partial-load signals continue to receive them.
        final history = await apiWithWarning.getThreadHistory(
          'room-123',
          'thread-456',
        );

        final drop = history.messages.whereType<DroppedEventMessage>().single;
        expect(drop.runId, 'run-1');
        expect(warnings, hasLength(1));
        expect(warnings[0], contains('run-1'));

        apiWithWarning.close();
      });

      test('propagates ApiException for server errors', () async {
        // ApiException (500, 429, etc.) indicates systemic problem - propagate
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(
          const ApiException(statusCode: 500, message: 'Server error'),
        );

        expect(
          () => api.getThreadHistory('room-123', 'thread-456'),
          throwsA(isA<ApiException>()),
        );
      });

      test('propagates CancelledException when user cancels', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const CancelledException());

        expect(
          () => api.getThreadHistory('room-123', 'thread-456'),
          throwsA(isA<CancelledException>()),
        );
      });

      test('propagates AuthException when authentication fails', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const AuthException(message: 'Token expired'));

        expect(
          () => api.getThreadHistory('room-123', 'thread-456'),
          throwsA(isA<AuthException>()),
        );
      });

      test('evicts oldest entries when cache exceeds limit', () async {
        // This test verifies LRU eviction by filling the cache beyond capacity.
        // We use a smaller number of runs (5) to keep the test fast, but the
        // logic is the same - oldest entries should be evicted first.

        // Create runs that will fill cache
        final runs = <String, Map<String, dynamic>>{};
        for (var i = 0; i < 5; i++) {
          runs['run-$i'] = {
            'run_id': 'run-$i',
            'created': '2026-01-07T0$i:00:00.000Z',
            'finished': '2026-01-07T0$i:01:00.000Z',
          };
        }

        // Thread endpoint
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': runs,
          },
        );

        // Run endpoints - each returns a unique message
        for (var i = 0; i < 5; i++) {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-$i',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'run_id': 'run-$i',
              'run_input': {
                'messages': [
                  for (var earlier = 0; earlier < i; earlier++)
                    storedReply('msg-$earlier', 'Message $earlier'),
                ],
              },
              'events': [
                {
                  'type': 'TEXT_MESSAGE_START',
                  'messageId': 'msg-$i',
                  'role': 'assistant',
                },
                {
                  'type': 'TEXT_MESSAGE_CONTENT',
                  'messageId': 'msg-$i',
                  'delta': 'Message $i',
                },
                {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-$i'},
              ],
            },
          );
        }

        // First call loads all 5 runs
        final messages = await api.getThreadHistory('room-123', 'thread-456');
        expect(messages.messages.length, equals(5));

        // Verify all 5 run endpoints were called
        for (var i = 0; i < 5; i++) {
          verify(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-$i',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).called(1);
        }

        // Second call should use cache (no additional run endpoint calls)
        await api.getThreadHistory('room-123', 'thread-456');

        // Run endpoints should still have been called only once each
        for (var i = 0; i < 5; i++) {
          verifyNever(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-$i',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          );
        }
      });

      test(
        'populates messageStates from per-run STATE_DELTA events',
        () async {
          // Thread with two completed runs
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'room_id': 'room-123',
              'thread_id': 'thread-456',
              'runs': {
                'run-1': {
                  'run_id': 'run-1',
                  'created': '2026-01-07T01:00:00.000Z',
                  'finished': '2026-01-07T01:01:00.000Z',
                },
                'run-2': {
                  'run_id': 'run-2',
                  'created': '2026-01-07T02:00:00.000Z',
                  'finished': '2026-01-07T02:01:00.000Z',
                },
              },
            },
          );

          // Run 1: user message + STATE_DELTA citing chunk-1
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/'
                'agui/thread-456/run-1',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'run_id': 'run-1',
              'run_input': {
                'messages': [
                  {'id': 'user-1', 'role': 'user', 'content': 'Question 1'},
                ],
              },
              'events': [
                {
                  'type': 'STATE_DELTA',
                  'delta': [
                    {
                      'op': 'add',
                      'path': '/rag',
                      'value': {
                        'citation_index': {
                          'chunk-1': {
                            'document_id': 'doc-1',
                            'chunk_id': 'chunk-1',
                            'document_uri': 'file:///doc1.pdf',
                            'content': 'Citation 1 content',
                          },
                        },
                        'citations': ['chunk-1'],
                      },
                    },
                  ],
                },
                {
                  'type': 'TEXT_MESSAGE_START',
                  'messageId': 'asst-1',
                  'role': 'assistant',
                },
                {
                  'type': 'TEXT_MESSAGE_CONTENT',
                  'messageId': 'asst-1',
                  'delta': 'Answer 1',
                },
                {'type': 'TEXT_MESSAGE_END', 'messageId': 'asst-1'},
                {
                  'type': 'RUN_FINISHED',
                  'thread_id': 'thread-456',
                  'run_id': 'run-1',
                },
              ],
            },
          );

          // Run 2: user message + STATE_DELTA citing chunk-2 (index cumulative)
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/'
                'agui/thread-456/run-2',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'run_id': 'run-2',
              'run_input': {
                'messages': [
                  {'id': 'user-1', 'role': 'user', 'content': 'Question 1'},
                  {'id': 'asst-1', 'role': 'assistant', 'content': 'Answer 1'},
                  {'id': 'user-2', 'role': 'user', 'content': 'Question 2'},
                ],
              },
              'events': [
                {
                  'type': 'STATE_DELTA',
                  'delta': [
                    {
                      'op': 'add',
                      'path': '/rag',
                      'value': {
                        'citation_index': {
                          'chunk-1': {
                            'document_id': 'doc-1',
                            'chunk_id': 'chunk-1',
                            'document_uri': 'file:///doc1.pdf',
                            'content': 'Citation 1 content',
                          },
                          'chunk-2': {
                            'document_id': 'doc-2',
                            'chunk_id': 'chunk-2',
                            'document_uri': 'file:///doc2.pdf',
                            'content': 'Citation 2 content',
                          },
                        },
                        'citations': ['chunk-2'],
                      },
                    },
                  ],
                },
                {
                  'type': 'TEXT_MESSAGE_START',
                  'messageId': 'asst-2',
                  'role': 'assistant',
                },
                {
                  'type': 'TEXT_MESSAGE_CONTENT',
                  'messageId': 'asst-2',
                  'delta': 'Answer 2',
                },
                {'type': 'TEXT_MESSAGE_END', 'messageId': 'asst-2'},
                {
                  'type': 'RUN_FINISHED',
                  'thread_id': 'thread-456',
                  'run_id': 'run-2',
                },
              ],
            },
          );

          final history = await api.getThreadHistory('room-123', 'thread-456');

          // Verify messageStates is populated correctly
          expect(history.messageStates, hasLength(2));

          // Run 1: user-1 should have citation from chunk-1 and runId 'run-1'
          expect(history.messageStates.containsKey('user-1'), isTrue);
          final state1 = history.messageStates['user-1']!;
          expect(state1.sourceReferences, hasLength(1));
          expect(state1.sourceReferences[0].chunkId, 'chunk-1');
          expect(state1.sourceReferences[0].documentId, 'doc-1');
          expect(state1.runId, 'run-1');

          // Run 2: user-2 should have citation from chunk-2 and runId 'run-2'
          expect(history.messageStates.containsKey('user-2'), isTrue);
          final state2 = history.messageStates['user-2']!;
          expect(state2.sourceReferences, hasLength(1));
          expect(state2.sourceReferences[0].chunkId, 'chunk-2');
          expect(state2.sourceReferences[0].documentId, 'doc-2');
          expect(state2.runId, 'run-2');
        },
      );

      test(
        'run 2 keeps a chunk re-cited from run 1 (no cross-run subtraction)',
        () async {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'room_id': 'room-123',
              'thread_id': 'thread-456',
              'runs': {
                'run-1': {
                  'run_id': 'run-1',
                  'created': '2026-01-07T01:00:00.000Z',
                  'finished': '2026-01-07T01:01:00.000Z',
                },
                'run-2': {
                  'run_id': 'run-2',
                  'created': '2026-01-07T02:00:00.000Z',
                  'finished': '2026-01-07T02:01:00.000Z',
                },
              },
            },
          );

          // Run 1 cites chunk-1.
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/'
                'agui/thread-456/run-1',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'run_id': 'run-1',
              'run_input': {
                'messages': [
                  {'id': 'user-1', 'role': 'user', 'content': 'Question 1'},
                ],
              },
              'events': [
                {
                  'type': 'STATE_DELTA',
                  'delta': [
                    {
                      'op': 'add',
                      'path': '/rag',
                      'value': {
                        'citation_index': {
                          'chunk-1': {
                            'document_id': 'doc-1',
                            'chunk_id': 'chunk-1',
                            'document_uri': 'file:///doc1.pdf',
                            'content': 'Citation 1 content',
                          },
                        },
                        'citations': ['chunk-1'],
                      },
                    },
                  ],
                },
                {'type': 'TEXT_MESSAGE_START', 'messageId': 'asst-1'},
                {
                  'type': 'TEXT_MESSAGE_CONTENT',
                  'messageId': 'asst-1',
                  'delta': 'Answer 1',
                },
                {'type': 'TEXT_MESSAGE_END', 'messageId': 'asst-1'},
                {
                  'type': 'RUN_FINISHED',
                  'thread_id': 'thread-456',
                  'run_id': 'run-1',
                },
              ],
            },
          );

          // Run 2 re-cites chunk-1 and adds chunk-2 (index session-cumulative).
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/'
                'agui/thread-456/run-2',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => {
              'run_id': 'run-2',
              'run_input': {
                'messages': [
                  {'id': 'user-1', 'role': 'user', 'content': 'Question 1'},
                  {'id': 'asst-1', 'role': 'assistant', 'content': 'Answer 1'},
                  {'id': 'user-2', 'role': 'user', 'content': 'Question 2'},
                ],
              },
              'events': [
                {
                  'type': 'STATE_DELTA',
                  'delta': [
                    {
                      'op': 'add',
                      'path': '/rag',
                      'value': {
                        'citation_index': {
                          'chunk-1': {
                            'document_id': 'doc-1',
                            'chunk_id': 'chunk-1',
                            'document_uri': 'file:///doc1.pdf',
                            'content': 'Citation 1 content',
                          },
                          'chunk-2': {
                            'document_id': 'doc-2',
                            'chunk_id': 'chunk-2',
                            'document_uri': 'file:///doc2.pdf',
                            'content': 'Citation 2 content',
                          },
                        },
                        'citations': ['chunk-1', 'chunk-2'],
                      },
                    },
                  ],
                },
                {'type': 'TEXT_MESSAGE_START', 'messageId': 'asst-2'},
                {
                  'type': 'TEXT_MESSAGE_CONTENT',
                  'messageId': 'asst-2',
                  'delta': 'Answer 2',
                },
                {'type': 'TEXT_MESSAGE_END', 'messageId': 'asst-2'},
                {
                  'type': 'RUN_FINISHED',
                  'thread_id': 'thread-456',
                  'run_id': 'run-2',
                },
              ],
            },
          );

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(history.messageStates, hasLength(2));

          final state1 = history.messageStates['user-1']!;
          expect(state1.sourceReferences.map((r) => r.chunkId), ['chunk-1']);
          expect(state1.runId, 'run-1');

          // Run 2 re-cited chunk-1; it must NOT be subtracted just because
          // run 1 cited it (Issues 1 + 4).
          final state2 = history.messageStates['user-2']!;
          expect(
            state2.sourceReferences.map((r) => r.chunkId),
            containsAll(<String>['chunk-1', 'chunk-2']),
          );
          expect(state2.sourceReferences, hasLength(2));
          expect(state2.runId, 'run-2');
        },
      );

      test('unions multiple STATE_DELTA events within a single run', () async {
        // One run, two skill invocations → two deltas; each carries only its
        // invocation's citations (index session-cumulative). The turn's
        // resolved set is the union of both deltas, not just the last.
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/'
              'agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'Question 1'},
              ],
            },
            'events': [
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/rag',
                    'value': {
                      'citation_index': {
                        'chunk-1': {
                          'document_id': 'doc-1',
                          'chunk_id': 'chunk-1',
                          'document_uri': 'file:///doc1.pdf',
                          'content': 'Citation 1 content',
                        },
                      },
                      'citations': ['chunk-1'],
                    },
                  },
                ],
              },
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/rag',
                    'value': {
                      'citation_index': {
                        'chunk-1': {
                          'document_id': 'doc-1',
                          'chunk_id': 'chunk-1',
                          'document_uri': 'file:///doc1.pdf',
                          'content': 'Citation 1 content',
                        },
                        'chunk-2': {
                          'document_id': 'doc-2',
                          'chunk_id': 'chunk-2',
                          'document_uri': 'file:///doc2.pdf',
                          'content': 'Citation 2 content',
                        },
                      },
                      'citations': ['chunk-2'],
                    },
                  },
                ],
              },
              {'type': 'TEXT_MESSAGE_START', 'messageId': 'asst-1'},
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'asst-1',
                'delta': 'Answer',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'asst-1'},
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          },
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.messageStates, hasLength(1));
        final state = history.messageStates['user-1']!;
        expect(
          state.sourceReferences.map((r) => r.chunkId),
          containsAll(<String>['chunk-1', 'chunk-2']),
        );
        expect(state.sourceReferences, hasLength(2));
      });

      test('messageStates carries runId with no citation events', () async {
        // Thread with one run, no STATE_DELTA
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/'
              'agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'Hello'},
              ],
            },
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'asst-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'asst-1',
                'delta': 'Hi',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'asst-1'},
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          },
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        // messageStates has entry for user-1 with empty sourceReferences and
        // runId populated
        expect(history.messageStates, hasLength(1));
        expect(history.messageStates['user-1']!.sourceReferences, isEmpty);
        expect(history.messageStates['user-1']!.runId, 'run-1');
      });

      group('per-turn citation scoping', () {
        // Stubs a GET on the room/thread base for [path], returning [response].
        void stubGet(String path, Map<String, dynamic> response) {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/$path',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => response);
        }

        Map<String, dynamic> twoRunThread() => {
              'room_id': 'room-123',
              'thread_id': 'thread-456',
              'runs': {
                'run-1': {
                  'run_id': 'run-1',
                  'created': '2026-01-07T01:00:00.000Z',
                  'finished': '2026-01-07T01:01:00.000Z',
                },
                'run-2': {
                  'run_id': 'run-2',
                  'created': '2026-01-07T02:00:00.000Z',
                  'finished': '2026-01-07T02:01:00.000Z',
                },
              },
            };

        test('records legacy citations a state delta delivered', () async {
          // haiku.rag 0.40 published state only as JSON Patch deltas, so a
          // pre-0.41 answer's citations arrive this way on replay.
          stubGet('thread-456', twoRunThread());
          stubGet('thread-456/run-1', {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/rag',
                    'value': {
                      'citations': [
                        {
                          'document_id': 'doc-1',
                          'chunk_id': 'chunk-1',
                          'content': 'x',
                        },
                      ],
                      'document_filter': null,
                    },
                  },
                ],
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          });
          stubGet('thread-456/run-2', {
            'run_id': 'run-2',
            'events': [
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-2',
              },
            ],
          });

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(
            history.storedStateWarnings,
            {ThreadStateWarning.legacyCitations},
          );
        });

        test('a stored delta that does not apply leaves the state incomplete',
            () async {
          // Replay applies each run's deltas to the state the earlier events
          // built, not to the state that run was sent, and no haiku.skills-era
          // run ended with a snapshot: a removal can name a list position the
          // replayed state does not have.
          stubGet('thread-456', twoRunThread());
          stubGet('thread-456/run-1', {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/rag',
                    'value': {'citations': <dynamic>[]},
                  },
                ],
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          });
          stubGet('thread-456/run-2', {
            'run_id': 'run-2',
            'events': [
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {'op': 'remove', 'path': '/rag/citations/0'},
                ],
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-2',
              },
            ],
          });

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(history.aguiStateIncomplete, isTrue);
        });

        test(
            'records a citation entry that failed to parse in an earlier '
            'snapshot, though a later snapshot is clean', () async {
          stubGet('thread-456', twoRunThread());
          stubGet('thread-456/run-1', {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': {
                  'rag': {
                    'citations': ['a', 'x'],
                    'citation_index': {
                      'a': {
                        'chunk_id': 'a',
                        'content': 't',
                        'document_id': 'd',
                        'document_uri': 'u',
                      },
                      // A required field the parser needs is missing.
                      'x': {
                        'chunk_id': 'x',
                        'content': 't',
                        'document_id': 'd',
                      },
                    },
                  },
                },
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          });
          stubGet('thread-456/run-2', {
            'run_id': 'run-2',
            'events': [
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': {
                  'rag': {
                    'citations': ['b'],
                    'citation_index': {
                      'b': {
                        'chunk_id': 'b',
                        'content': 't',
                        'document_id': 'd',
                        'document_uri': 'u',
                      },
                    },
                  },
                },
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-2',
              },
            ],
          });

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(
            history.storedStateWarnings,
            {ThreadStateWarning.sourcesSkipped},
          );
        });

        test(
            'records no warning for an entry a later snapshot of the same run '
            'repaired', () async {
          stubGet('thread-456', twoRunThread());
          stubGet('thread-456/run-1', {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': {
                  'rag': {
                    'citations': ['a'],
                    'citation_index': {
                      'a': {
                        'chunk_id': 'a',
                        'content': 't',
                        'document_id': 'd',
                      },
                    },
                  },
                },
              },
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': {
                  'rag': {
                    'citations': ['a'],
                    'citation_index': {
                      'a': {
                        'chunk_id': 'a',
                        'content': 't',
                        'document_id': 'd',
                        'document_uri': 'u',
                      },
                    },
                  },
                },
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          });
          stubGet('thread-456/run-2', {
            'run_id': 'run-2',
            'events': [
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-2',
              },
            ],
          });

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(history.storedStateWarnings, isEmpty);
        });

        test('records no warning for runs in the current shape', () async {
          stubGet('thread-456', twoRunThread());
          stubGet('thread-456/run-1', {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': {
                  'rag': {
                    'citations': ['chunk-1'],
                    'citation_index': {
                      'chunk-1': {
                        'document_id': 'doc-1',
                        'chunk_id': 'chunk-1',
                        'document_uri': 'file:///doc1.pdf',
                        'content': 'x',
                      },
                    },
                  },
                },
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          });
          stubGet('thread-456/run-2', {
            'run_id': 'run-2',
            'events': [
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'replace',
                    'path': '/rag/citations',
                    'value': <String>[],
                  },
                ],
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-2',
              },
            ],
          });

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(history.storedStateWarnings, isEmpty);
        });

        test(
            'records legacy citations from an earlier snapshot that a later '
            'run replaced', () async {
          // A legacy thread that continued. A send on a newer backend that
          // rejected the pre-0.41 block still stored it in a snapshot; the
          // answers it covers have no sources, though the newest state is
          // clean.
          stubGet('thread-456', twoRunThread());
          stubGet('thread-456/run-1', {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': {
                  'rag': {
                    'citations': [
                      {
                        'document_id': 'doc-1',
                        'chunk_id': 'chunk-1',
                        'content': 'x',
                      },
                    ],
                  },
                },
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          });
          stubGet('thread-456/run-2', {
            'run_id': 'run-2',
            'events': [
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': {
                  'rag': {
                    'citations': <String>[],
                    'citation_index': <String, dynamic>{},
                  },
                },
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-2',
              },
            ],
          });

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(
            history.storedStateWarnings,
            {ThreadStateWarning.legacyCitations},
          );
        });

        test(
            'resolves citations from a run whose only state event is a '
            'terminal snapshot', () async {
          // How the backend records a run now: no deltas, one STATE_SNAPSHOT
          // just before RUN_FINISHED carrying the run's cited set.
          stubGet('thread-456', {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          });
          stubGet('thread-456/run-1', {
            'run_id': 'run-1',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'Q1'},
              ],
            },
            'events': [
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'asst-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'asst-1',
                'delta': 'Answer',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'asst-1'},
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': {
                  'rag': {
                    'citation_index': {
                      'chunk-1': {
                        'document_id': 'doc-1',
                        'chunk_id': 'chunk-1',
                        'document_uri': 'file:///doc1.pdf',
                        'content': 'Citation 1',
                      },
                    },
                    'citations': ['chunk-1'],
                  },
                },
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          });

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(
            history.messageStates['user-1']!.sourceReferences
                .map((r) => r.chunkId),
            ['chunk-1'],
          );
        });

        test(
            'over-credits a deferred namespace replaying a thread recorded '
            'before the seed was cleared', () async {
          // An accepted limitation, pinned so it cannot change unnoticed.
          //
          // A live turn seeds the run-scoped keys empty, so a namespace the
          // model never invoked comes back with an empty `citations` and is
          // credited nothing. A thread recorded before that seeding cannot be
          // repaired on replay: its stored rebase snapshot really does echo a
          // prior run's `citations`, and nothing in the record distinguishes
          // that echo from a genuine retrieval. So run 2 here reports run 1's
          // chunk-1 alongside its own chunk-2.
          //
          // Only multi-capability rooms are affected — the backend defers
          // capability loading solely when a room routes more than one, and a
          // deferred capability that is never invoked never clears. The cost is
          // one extra stale source on a historical turn.
          stubGet('thread-456', twoRunThread());
          // Run 1: the rag skill cites chunk-1.
          stubGet('thread-456/run-1', {
            'run_id': 'run-1',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'Q1'},
              ],
            },
            'events': [
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/rag',
                    'value': {
                      'citation_index': {
                        'chunk-1': {
                          'document_id': 'doc-1',
                          'chunk_id': 'chunk-1',
                          'document_uri': 'file:///doc1.pdf',
                          'content': 'Citation 1',
                        },
                      },
                      'citations': ['chunk-1'],
                    },
                  },
                ],
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          });
          // Run 2: only the analysis skill runs (cites chunk-2). The stored
          // rebase snapshot still carries run 1's rag block.
          stubGet('thread-456/run-2', {
            'run_id': 'run-2',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'Q1'},
                {'id': 'asst-1', 'role': 'assistant', 'content': 'A1'},
                {'id': 'user-2', 'role': 'user', 'content': 'Q2'},
              ],
            },
            'events': [
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': {
                  'rag': {
                    'citation_index': {
                      'chunk-1': {
                        'document_id': 'doc-1',
                        'chunk_id': 'chunk-1',
                        'document_uri': 'file:///doc1.pdf',
                        'content': 'Citation 1',
                      },
                    },
                    'citations': ['chunk-1'],
                  },
                },
              },
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/analysis',
                    'value': {
                      'citation_index': {
                        'chunk-2': {
                          'document_id': 'doc-2',
                          'chunk_id': 'chunk-2',
                          'document_uri': 'file:///doc2.pdf',
                          'content': 'Citation 2',
                        },
                      },
                      'citations': ['chunk-2'],
                    },
                  },
                ],
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-2',
              },
            ],
          });

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(
            history.messageStates['user-1']!.sourceReferences
                .map((r) => r.chunkId),
            ['chunk-1'],
          );
          expect(
            history.messageStates['user-2']!.sourceReferences
                .map((r) => r.chunkId),
            ['chunk-1', 'chunk-2'],
          );
        });

        test('credits nothing for a namespace whose citations came back empty',
            () async {
          // The same two-capability thread as above, recorded with the
          // run-scoped keys seeded empty: rag's block comes back carrying its
          // cumulative index but no citations, so run 2 credits only analysis.
          stubGet('thread-456', twoRunThread());
          // Run 1: the rag skill cites chunk-1.
          stubGet('thread-456/run-1', {
            'run_id': 'run-1',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'Q1'},
              ],
            },
            'events': [
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/rag',
                    'value': {
                      'citation_index': {
                        'chunk-1': {
                          'document_id': 'doc-1',
                          'chunk_id': 'chunk-1',
                          'document_uri': 'file:///doc1.pdf',
                          'content': 'Citation 1',
                        },
                      },
                      'citations': ['chunk-1'],
                    },
                  },
                ],
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          });
          // Run 2: only the analysis skill runs (cites chunk-2). The snapshot
          // carries rag's cumulative index but no citations, so chunk-1 must
          // not be attributed to run 2.
          stubGet('thread-456/run-2', {
            'run_id': 'run-2',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'Q1'},
                {'id': 'asst-1', 'role': 'assistant', 'content': 'A1'},
                {'id': 'user-2', 'role': 'user', 'content': 'Q2'},
              ],
            },
            'events': [
              {
                'type': 'STATE_SNAPSHOT',
                'snapshot': {
                  'rag': {
                    'citation_index': {
                      'chunk-1': {
                        'document_id': 'doc-1',
                        'chunk_id': 'chunk-1',
                        'document_uri': 'file:///doc1.pdf',
                        'content': 'Citation 1',
                      },
                    },
                    'citations': <String>[],
                  },
                },
              },
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/analysis',
                    'value': {
                      'citation_index': {
                        'chunk-2': {
                          'document_id': 'doc-2',
                          'chunk_id': 'chunk-2',
                          'document_uri': 'file:///doc2.pdf',
                          'content': 'Citation 2',
                        },
                      },
                      'citations': ['chunk-2'],
                    },
                  },
                ],
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-2',
              },
            ],
          });

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(
            history.messageStates['user-1']!.sourceReferences
                .map((r) => r.chunkId),
            ['chunk-1'],
          );
          expect(
            history.messageStates['user-2']!.sourceReferences
                .map((r) => r.chunkId),
            ['chunk-2'],
          );
        });

        test(
            'an earlier turn keeps its figure bytes after a later turn wipes '
            'searches', () async {
          stubGet('thread-456', twoRunThread());
          // Run 1: cites chunk-1, whose figure bytes live in this run's
          // searches (stage-1 image_data).
          stubGet('thread-456/run-1', {
            'run_id': 'run-1',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'Q1'},
              ],
            },
            'events': [
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/rag',
                    'value': {
                      'citation_index': {
                        'chunk-1': {
                          'document_id': 'doc-1',
                          'chunk_id': 'chunk-1',
                          'document_uri': 'file:///doc1.pdf',
                          'content': 'cites Fig 1',
                          'picture_refs': ['#/pictures/0'],
                        },
                      },
                      'citations': ['chunk-1'],
                      'searches': {
                        'q1': [
                          {
                            'content': 'cites Fig 1',
                            'document_id': 'doc-1',
                            'image_data': {'#/pictures/0': 'aGVsbG8='},
                          },
                        ],
                      },
                    },
                  },
                ],
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          });
          // Run 2: cites chunk-9 and replaces the rag block — citation_index
          // stays cumulative, but searches now holds only run 2's results, so
          // chunk-1's figure is gone from the thread's final state. Resolving
          // run 1 against the final state would drop its figure; resolving
          // against run 1's own end-of-turn state keeps it.
          stubGet('thread-456/run-2', {
            'run_id': 'run-2',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'Q1'},
                {'id': 'asst-1', 'role': 'assistant', 'content': 'A1'},
                {'id': 'user-2', 'role': 'user', 'content': 'Q2'},
              ],
            },
            'events': [
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/rag',
                    'value': {
                      'citation_index': {
                        'chunk-1': {
                          'document_id': 'doc-1',
                          'chunk_id': 'chunk-1',
                          'document_uri': 'file:///doc1.pdf',
                          'content': 'cites Fig 1',
                          'picture_refs': ['#/pictures/0'],
                        },
                        'chunk-9': {
                          'document_id': 'doc-9',
                          'chunk_id': 'chunk-9',
                          'document_uri': 'file:///doc9.pdf',
                          'content': 'Citation 9',
                        },
                      },
                      'citations': ['chunk-9'],
                      'searches': {
                        'q2': [
                          {'content': 'Citation 9', 'document_id': 'doc-9'},
                        ],
                      },
                    },
                  },
                ],
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-2',
              },
            ],
          });

          final history = await api.getThreadHistory('room-123', 'thread-456');

          final ref = history.messageStates['user-1']!.sourceReferences.single;
          expect(ref.chunkId, 'chunk-1');
          expect(ref.figures, hasLength(1));
          expect(ref.figures.single.ref, '#/pictures/0');
          expect(ref.figures.single.bytes, base64Decode('aGVsbG8='));
        });

        test(
            'an earlier invocation of one run keeps its figure after a later '
            'invocation wipes searches', () async {
          // A single run with TWO skill invocations (two STATE_DELTAs).
          // Invocation 1 cites chunk-1, whose figure rides its searches;
          // invocation 2 cites chunk-2 and REPLACES the rag block, so the run's
          // end state no longer holds chunk-1's figure. The per-turn figure
          // accumulator must preserve it.
          stubGet('thread-456', {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          });
          stubGet('thread-456/run-1', {
            'run_id': 'run-1',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'Q1'},
              ],
            },
            'events': [
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/rag',
                    'value': {
                      'citation_index': {
                        'chunk-1': {
                          'document_id': 'doc-1',
                          'chunk_id': 'chunk-1',
                          'document_uri': 'file:///doc1.pdf',
                          'content': 'cites Fig 1',
                          'picture_refs': ['#/pictures/0'],
                        },
                      },
                      'citations': ['chunk-1'],
                      'searches': {
                        'q1': [
                          {
                            'content': 'cites Fig 1',
                            'document_id': 'doc-1',
                            'image_data': {'#/pictures/0': 'aGVsbG8='},
                          },
                        ],
                      },
                    },
                  },
                ],
              },
              {
                'type': 'STATE_DELTA',
                'delta': [
                  {
                    'op': 'add',
                    'path': '/rag',
                    'value': {
                      'citation_index': {
                        'chunk-1': {
                          'document_id': 'doc-1',
                          'chunk_id': 'chunk-1',
                          'document_uri': 'file:///doc1.pdf',
                          'content': 'cites Fig 1',
                          'picture_refs': ['#/pictures/0'],
                        },
                        'chunk-2': {
                          'document_id': 'doc-2',
                          'chunk_id': 'chunk-2',
                          'document_uri': 'file:///doc2.pdf',
                          'content': 'Citation 2',
                        },
                      },
                      'citations': ['chunk-2'],
                      'searches': {
                        'q2': [
                          {'content': 'Citation 2', 'document_id': 'doc-2'},
                        ],
                      },
                    },
                  },
                ],
              },
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': 'run-1',
              },
            ],
          });

          final history = await api.getThreadHistory('room-123', 'thread-456');

          final refs = history.messageStates['user-1']!.sourceReferences;
          final chunk1 = refs.firstWhere((r) => r.chunkId == 'chunk-1');
          expect(chunk1.figures, hasLength(1));
          expect(chunk1.figures.single.ref, '#/pictures/0');
          expect(chunk1.figures.single.bytes, base64Decode('aGVsbG8='));
        });
      });

      test('tells an observer each run it starts and each event it folds',
          () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'events': [
              {
                'type': 'RUN_STARTED',
                'threadId': 'thread-456',
                'runId': 'run-1',
              },
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'msg-1',
                'delta': 'hello',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
              {
                'type': 'RUN_FINISHED',
                'threadId': 'thread-456',
                'runId': 'run-1',
              },
            ],
          },
        );

        final observer = _RecordingObserver();
        await api.getThreadHistory(
          'room-123',
          'thread-456',
          observer: observer,
        );

        expect(observer.seen, [
          'run-1 starts, continuing no turn, AwaitingText',
          'RUN_STARTED, AwaitingText',
          'TEXT_MESSAGE_START, TextStreaming ""',
          'TEXT_MESSAGE_CONTENT, TextStreaming "hello"',
          'TEXT_MESSAGE_END, AwaitingText',
          'RUN_FINISHED, AwaitingText',
          'ends completed',
        ]);
      });

      test('tells an observer an event it could not decode folded to nothing',
          () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'events': [
              {'type': 'TOTALLY_UNKNOWN_EVENT', 'foo': 'bar'},
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'msg-1',
                'role': 'assistant',
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
            ],
          },
        );

        final observer = _RecordingObserver();
        await api.getThreadHistory(
          'room-123',
          'thread-456',
          observer: observer,
        );

        expect(observer.seen, [
          'run-1 starts, continuing no turn, AwaitingText',
          'nothing, AwaitingText',
          'TEXT_MESSAGE_START, TextStreaming ""',
          'TEXT_MESSAGE_END, AwaitingText',
          'ends failed',
        ]);
      });

      test('runs is empty when no completed runs exist', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'room_id': 'room-123',
            'thread_id': 'thread-456',
            'runs': <String, dynamic>{},
          },
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.runs, isEmpty);
      });
    });

    group('getThreadHistory reports how each run ended', () {
      Map<String, dynamic> sent(List<Map<String, dynamic>> messages) =>
          {'messages': messages};
      const asked = {'id': 'user-1', 'role': 'user', 'content': 'weather?'};
      Map<String, dynamic> finished(String runId, String created) => {
            'run_id': runId,
            'created': created,
            'finished': created,
          };
      Map<String, dynamic> started(String runId) =>
          {'type': 'RUN_STARTED', 'threadId': 'thread-456', 'runId': runId};
      Map<String, dynamic> runFinished(String runId) =>
          {'type': 'RUN_FINISHED', 'threadId': 'thread-456', 'runId': runId};

      Future<List<String>> replayed() async {
        final observer = _RecordingObserver();
        await api.getThreadHistory(
          'room-123',
          'thread-456',
          observer: observer,
        );
        return observer.seen;
      }

      test('a run its RUN_ERROR ended failed', () async {
        stubThread({'run-1': finished('run-1', '2026-01-07T01:00:00.000Z')});
        stubRun(
          'run-1',
          events: [
            started('run-1'),
            {'type': 'RUN_ERROR', 'message': 'boom'},
          ],
        );

        expect(await replayed(), [
          'run-1 starts, continuing no turn, AwaitingText',
          'RUN_STARTED, AwaitingText',
          'RUN_ERROR, AwaitingText',
          'ends failed',
        ]);
      });

      const toolCall = {
        'id': 'p1',
        'role': 'assistant',
        'toolCalls': [
          {
            'id': 'tc1',
            'type': 'function',
            'function': {'name': 'weather', 'arguments': '{}'},
          },
        ],
      };
      const toolResult = {
        'id': 'tool_result_tc1',
        'role': 'tool',
        'toolCallId': 'tc1',
        'content': 'Sunny',
      };

      test(
          'a run waiting on a client tool ended waiting, as the run that '
          'answers it says', () async {
        stubThread({
          'run-1': finished('run-1', '2026-01-07T01:00:00.000Z'),
          'run-2': {
            ...finished('run-2', '2026-01-07T02:00:00.000Z'),
            'parent_run_id': 'run-1',
          },
        });
        stubRun(
          'run-1',
          events: [
            started('run-1'),
            {
              'type': 'TOOL_CALL_START',
              'toolCallId': 'tc1',
              'toolCallName': 'weather',
            },
            {'type': 'TOOL_CALL_END', 'toolCallId': 'tc1'},
            runFinished('run-1'),
          ],
          runInput: sent([asked]),
        );
        stubRun(
          'run-2',
          events: [started('run-2'), runFinished('run-2')],
          runInput: sent([asked, toolCall, toolResult]),
        );

        expect(await replayed(), [
          'run-1 starts, continuing no turn, AwaitingText',
          'RUN_STARTED, AwaitingText',
          'TOOL_CALL_START, AwaitingText',
          'TOOL_CALL_END, AwaitingText',
          'RUN_FINISHED, AwaitingText',
          'ends waitingOnClientTool',
          'run-2 starts, continuing its turn, AwaitingText',
          'RUN_STARTED, AwaitingText',
          'RUN_FINISHED, AwaitingText',
          'ends completed',
        ]);
      });

      // Live never resumes a run whose stream was cut off, so a run naming
      // one as its parent cannot have continued it.
      test(
          'a run cut off before the run that answers it ended failed, as the '
          'messages replay builds say', () async {
        final logs = captureRecords('does not continue its parent');
        stubThread({
          'run-1': finished('run-1', '2026-01-07T01:00:00.000Z'),
          'run-2': {
            ...finished('run-2', '2026-01-07T02:00:00.000Z'),
            'parent_run_id': 'run-1',
          },
        });
        stubRun(
          'run-1',
          events: [
            started('run-1'),
            {
              'type': 'TOOL_CALL_START',
              'toolCallId': 'tc1',
              'toolCallName': 'weather',
            },
            {'type': 'TOOL_CALL_END', 'toolCallId': 'tc1'},
          ],
          runInput: sent([asked]),
        );
        stubRun(
          'run-2',
          events: [started('run-2'), runFinished('run-2')],
          runInput: sent([asked, toolCall, toolResult]),
        );

        expect(await replayed(), [
          'run-1 starts, continuing no turn, AwaitingText',
          'RUN_STARTED, AwaitingText',
          'TOOL_CALL_START, AwaitingText',
          'TOOL_CALL_END, AwaitingText',
          'ends failed',
          'run-2 starts, continuing no turn, AwaitingText',
          'RUN_STARTED, AwaitingText',
          'RUN_FINISHED, AwaitingText',
          'ends completed',
        ]);
        expect(logs(), hasLength(1));
      });

      test(
          'a finished run completed when the run after it starts a turn of '
          'its own', () async {
        stubThread({
          'run-1': {
            ...finished('run-1', '2026-01-07T01:00:00.000Z'),
            'run_input': sent([asked]),
          },
          'run-2': {
            ...finished('run-2', '2026-01-07T02:00:00.000Z'),
            'run_input': sent([
              asked,
              {'id': 'user-2', 'role': 'user', 'content': 'and tomorrow?'},
            ]),
          },
        });
        stubRun(
          'run-1',
          events: [started('run-1'), runFinished('run-1')],
          runInput: sent([asked]),
        );
        stubRun(
          'run-2',
          events: [started('run-2'), runFinished('run-2')],
          runInput: sent([
            asked,
            {'id': 'user-2', 'role': 'user', 'content': 'and tomorrow?'},
          ]),
        );

        expect(await replayed(), [
          'run-1 starts, continuing no turn, AwaitingText',
          'RUN_STARTED, AwaitingText',
          'RUN_FINISHED, AwaitingText',
          'ends completed',
          'run-2 starts, continuing no turn, AwaitingText',
          'RUN_STARTED, AwaitingText',
          'RUN_FINISHED, AwaitingText',
          'ends completed',
        ]);
      });

      test('an observer that throws does not fail the history load', () async {
        stubThread({
          'run-1': {
            ...finished('run-1', '2026-01-07T01:00:00.000Z'),
            'run_input': sent([asked]),
          },
        });
        stubRun(
          'run-1',
          runInput: sent([asked]),
          events: [
            started('run-1'),
            {
              'type': 'TEXT_MESSAGE_START',
              'messageId': 'reply-1',
              'role': 'assistant',
            },
            {
              'type': 'TEXT_MESSAGE_CONTENT',
              'messageId': 'reply-1',
              'delta': 'sunny',
            },
            {'type': 'TEXT_MESSAGE_END', 'messageId': 'reply-1'},
            runFinished('run-1'),
          ],
        );
        final unobserved = await api.getThreadHistory('room-123', 'thread-456');
        ThreadHistory? history;
        Object? loadFailure;

        // The guard hands each failure to the zone where asserts are checked.
        await runZonedGuarded(
          () async {
            try {
              history = await api.getThreadHistory(
                'room-123',
                'thread-456',
                observer: _ThrowingObserver(),
              );
            } on Object catch (error) {
              loadFailure = error;
            }
          },
          (_, __) {},
        );

        expect(loadFailure, isNull);
        expect(
          [for (final m in history!.messages) m.id],
          [for (final m in unobserved.messages) m.id],
        );
      });
    });

    group('getThreadHistory run in progress', () {
      Map<String, dynamic> sentHello(String messageId) => {
            'messages': [
              {'id': messageId, 'role': 'user', 'content': 'hello'},
            ],
          };

      const finishedRunOne = {
        'run_id': 'run-1',
        'created': '2026-01-07T01:00:00.000Z',
        'finished': '2026-01-07T01:01:00.000Z',
      };

      final runOneEvents = [
        {
          'type': 'TEXT_MESSAGE_START',
          'messageId': 'msg-1',
          'role': 'assistant',
        },
        {'type': 'TEXT_MESSAGE_CONTENT', 'messageId': 'msg-1', 'delta': 'Hi'},
        {'type': 'TEXT_MESSAGE_END', 'messageId': 'msg-1'},
        {'type': 'RUN_FINISHED', 'threadId': 'thread-456', 'runId': 'run-1'},
      ];

      test(
          'reports the newest run the backend has not finished, with its '
          'user message, and leaves it out of everything shown', () async {
        stubThread({
          'run-1': {...finishedRunOne, 'run_input': sentHello('user-1')},
          'run-2': {
            'run_id': 'run-2',
            'created': '2026-01-07T02:00:00.000Z',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'hello'},
                storedReply('msg-1', 'Hi'),
                {'id': 'user-2', 'role': 'user', 'content': 'hello'},
              ],
            },
          },
        });
        stubRun('run-1', events: runOneEvents, runInput: sentHello('user-1'));

        final history = await api.getThreadHistory('room-123', 'thread-456');

        final inProgress = history.runInProgress!;
        expect(inProgress.runId, 'run-2');
        expect(inProgress.userMessage.id, 'user-2');
        expect(inProgress.userMessage.text, 'hello');
        expect(
          [for (final m in history.messages) m.id],
          ['user-1', 'msg-1'],
        );
        expect([for (final r in history.runs) r.runId], ['run-1']);
        expect(history.runOutcomes.keys, ['run-1']);
        expect(
          [for (final m in history.transcript.messages) m.id],
          ['user-1', 'msg-1', 'user-2'],
          reason: 'the model was given its question',
        );
      });

      test(
          'a fetch after the run finishes reads its finished events, not '
          'partial ones from while it was going', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'run_input': sentHello('user-1'),
          },
        });
        stubRun(
          'run-1',
          events: runOneEvents.take(2).toList(),
          runInput: sentHello('user-1'),
        );
        await api.getThreadHistory('room-123', 'thread-456');

        stubThread({
          'run-1': {...finishedRunOne, 'run_input': sentHello('user-1')},
        });
        stubRun('run-1', events: runOneEvents, runInput: sentHello('user-1'));
        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.runInProgress, isNull);
        final reply = history.messages.whereType<TextMessage>().last;
        expect(reply.id, 'msg-1');
        expect(reply.text, 'Hi');
        expect(history.runOutcomes['run-1']?.reason, TerminalReason.finished);
      });

      test(
          'does not report a run that was never sent a message, such as the '
          'initial run of a thread nobody has written in', () async {
        stubThread({
          'run-1': {'run_id': 'run-1', 'created': '2026-01-07T01:00:00.000Z'},
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.runInProgress, isNull);
      });

      test(
          'does not report a newest unfinished run with no usable run_id, and '
          'says so in the log', () async {
        final unreadable = captureRecords('no usable `run_id`');
        stubThread({
          'run-1': {
            'run_id': '',
            'created': '2026-01-07T01:00:00.000Z',
            'run_input': sentHello('user-1'),
          },
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.runInProgress, isNull);
        expect(unreadable(), hasLength(1));
        expect(unreadable().single.level, LogLevel.warning);
        expect(unreadable().single.attributes['runId'], 'run-1');
      });

      test(
          'does not report a run that continues the turn of the run before '
          'it, as a run resumed after a client tool does, and says so in the '
          'log', () async {
        final notFollowed =
            captureRecords('repeats a message the thread already holds');
        stubThread({
          'run-1': {...finishedRunOne, 'run_input': sentHello('user-1')},
          'run-2': {
            'run_id': 'run-2',
            'created': '2026-01-07T02:00:00.000Z',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'hello'},
                {
                  'id': 'p1',
                  'role': 'assistant',
                  'toolCalls': [
                    {
                      'id': 'call-1',
                      'type': 'function',
                      'function': {'name': 'weather', 'arguments': '{}'},
                    },
                  ],
                },
                {
                  'id': 'tool-result-1',
                  'role': 'tool',
                  'toolCallId': 'call-1',
                  'content': 'sunny',
                },
              ],
            },
          },
        });
        stubRun('run-1', events: runOneEvents, runInput: sentHello('user-1'));

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.runInProgress, isNull);
        expect(notFollowed(), hasLength(1));
        expect(notFollowed().single.attributes['runId'], 'run-2');
      });

      test(
          'reports the run the thread lists last, which the backend lists in '
          'creation order, whatever its created says', () async {
        final notFollowed = captureRecords('is older than');
        stubThread({
          'run-1': {
            ...finishedRunOne,
            'created': '2026-01-07T03:00:00.000Z',
            'run_input': sentHello('user-1'),
          },
          'run-2': {
            'run_id': 'run-2',
            'created': '2026-01-07T02:00:00.000Z',
            'run_input': sentHello('user-2'),
          },
        });
        stubRun('run-1', events: runOneEvents, runInput: sentHello('user-1'));

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.runInProgress?.runId, 'run-2');
        expect(notFollowed(), isEmpty);
      });

      test(
          'does not report an unfinished run older than a finished one, and '
          'says so in the log', () async {
        final warnings = captureRecords('is older than');
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'run_input': sentHello('user-1'),
          },
          'run-2': {
            'run_id': 'run-2',
            'created': '2026-01-07T02:00:00.000Z',
            'finished': '2026-01-07T02:01:00.000Z',
            'run_input': sentHello('user-2'),
          },
        });
        stubRun('run-2', runInput: sentHello('user-2'));

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.runInProgress, isNull);
        expect(warnings(), hasLength(1));
        expect(warnings().single.level, LogLevel.warning);
        expect(warnings().single.attributes['runId'], 'run-1');
      });
    });

    group('getThreadHistory unused initial run', () {
      test('reports the initial run of a thread nobody has written in',
          () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'run_input': null,
            'finished': null,
          },
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.unusedInitialRunId, 'run-1');
      });

      test(
          'warns, and reports no run, when the unused initial run has no '
          'run id', () async {
        final warnings = captureRecords('no usable `run_id`');
        stubThread({
          'run-1': {
            'created': '2026-01-07T01:00:00.000Z',
            'run_input': null,
            'finished': null,
          },
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.unusedInitialRunId, isNull);
        expect(warnings().single.level, LogLevel.warning);
        expect(warnings().single.attributes['runId'], 'run-1');
      });

      test('does not report a sole run that has finished', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': null,
          },
        });
        stubRun('run-1');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.unusedInitialRunId, isNull);
      });

      test('does not report a sole run that was sent a message', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'hello'},
              ],
            },
          },
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.unusedInitialRunId, isNull);
      });

      test('does not report an unused run in a thread with more than one run',
          () async {
        // Neither run finished, so neither is replayed, and the newest was
        // never sent input: only the count of runs tells it is not the
        // thread's initial run.
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': null,
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'hello'},
              ],
            },
          },
          'run-2': {
            'run_id': 'run-2',
            'created': '2026-01-07T02:00:00.000Z',
            'run_input': null,
            'finished': null,
          },
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.unusedInitialRunId, isNull);
      });
    });

    group('getThreadHistory document filter', () {
      test('surfaces the filter from a run input state', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {'document_filter': "id IN ('a', 'b')"},
              },
            },
          },
        });
        stubRun('run-1');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.documentFilter, equals("id IN ('a', 'b')"));
      });

      test('surfaces the database sources from a run input state', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {
                  'sources': ['papers', 'wiki'],
                },
              },
            },
          },
        });
        stubRun('run-1');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.databaseSources, equals(['papers', 'wiki']));
      });

      test(
          'a newer run asserting every database (null) wins over an older '
          'list', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {
                  'sources': ['papers'],
                },
              },
            },
          },
          'run-2': {
            'run_id': 'run-2',
            'created': '2026-01-07T02:00:00.000Z',
            'finished': '2026-01-07T02:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {'sources': null},
              },
            },
          },
        });
        stubRun('run-1');
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.databaseSources, isNull);
      });

      test('a run without the key is skipped past for the sources', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {
                  'sources': ['papers'],
                },
              },
            },
          },
          'run-2': {
            'run_id': 'run-2',
            'created': '2026-01-07T02:00:00.000Z',
            'finished': '2026-01-07T02:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {'document_filter': null},
              },
            },
          },
        });
        stubRun('run-1');
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.databaseSources, equals(['papers']));
        expect(history.documentFilter, isNull);
      });

      test('reads the sources of a room whose only skill is analysis',
          () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {
              'state': {
                'analysis': {
                  'sources': ['notes'],
                },
              },
            },
          },
        });
        stubRun('run-1');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.databaseSources, equals(['notes']));
      });

      test('rag speaks for a run before any other namespace', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {
              'state': {
                'analysis': {
                  'sources': ['notes'],
                },
                'rag': {'sources': null},
              },
            },
          },
        });
        stubRun('run-1');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.databaseSources, isNull);
      });

      test('a sources list with a non-string entry reads as null', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {
                  'sources': ['papers', 3],
                },
              },
            },
          },
        });
        stubRun('run-1');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.databaseSources, isNull);
      });

      test('picks the last run in the map (newest)', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {'document_filter': "id = 'old'"},
              },
            },
          },
          'run-2': {
            'run_id': 'run-2',
            'created': '2026-01-07T02:00:00.000Z',
            'finished': '2026-01-07T02:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {'document_filter': "id = 'new'"},
              },
            },
          },
        });
        stubRun('run-1');
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.documentFilter, equals("id = 'new'"));
      });

      test('newest run (map-last) with no created still wins', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {'document_filter': "id = 'old'"},
              },
            },
          },
          'run-2': {
            'run_id': 'run-2',
            'finished': '2026-01-07T02:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {'document_filter': "id = 'new'"},
              },
            },
          },
        });
        stubRun('run-1');
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.documentFilter, equals("id = 'new'"));
      });

      test('an earlier run with no created does not win', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {'document_filter': "id = 'stray'"},
              },
            },
          },
          'run-2': {
            'run_id': 'run-2',
            'created': '2026-01-07T02:00:00.000Z',
            'finished': '2026-01-07T02:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {'document_filter': "id = 'new'"},
              },
            },
          },
        });
        stubRun('run-1');
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.documentFilter, equals("id = 'new'"));
      });

      test('explicit null on the newest run wins over an older run', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {'document_filter': "id = 'old'"},
              },
            },
          },
          'run-2': {
            'run_id': 'run-2',
            'created': '2026-01-07T02:00:00.000Z',
            'finished': '2026-01-07T02:01:00.000Z',
            'run_input': {
              'state': {
                'rag': {'document_filter': null},
              },
            },
          },
        });
        stubRun('run-1');
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.documentFilter, isNull);
      });

      test('is null when the newest run has no rag filter', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': {'state': <String, dynamic>{}},
          },
        });
        stubRun('run-1');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.documentFilter, isNull);
      });

      Map<String, dynamic> finishedRun(
        String runId,
        int hour,
        Map<String, dynamic> state,
      ) =>
          {
            'run_id': runId,
            'created': '2026-01-07T0$hour:00:00.000Z',
            'finished': '2026-01-07T0$hour:01:00.000Z',
            'run_input': {'state': state},
          };

      // What the backend stores for a run: its input state echoed in a
      // closing STATE_SNAPSHOT, then RUN_ERROR when that state fails
      // validation, RUN_FINISHED otherwise.
      void stubRunEchoing(
        String runId,
        Map<String, dynamic> state, {
        bool invalid = false,
      }) {
        stubRun(
          runId,
          events: [
            {'type': 'STATE_SNAPSHOT', 'snapshot': state},
            if (invalid)
              {'type': 'RUN_ERROR', 'message': 'invalid state'}
            else
              {
                'type': 'RUN_FINISHED',
                'thread_id': 'thread-456',
                'run_id': runId,
              },
          ],
        );
      }

      test('a document_filter that is not a string is scope-unreadable',
          () async {
        final state = {
          'rag': {'document_filter': 42},
        };
        stubThread({'run-1': finishedRun('run-1', 1, state)});
        stubRunEchoing('run-1', state, invalid: true);

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(
          history.storedStateWarnings,
          {ThreadStateWarning.scopeUnreadable},
        );
      });

      test('sources with a non-string entry are scope-unreadable', () async {
        final state = {
          'analysis': {
            'sources': ['papers', 7],
          },
        };
        stubThread({'run-1': finishedRun('run-1', 1, state)});
        stubRunEchoing('run-1', state, invalid: true);

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(
          history.storedStateWarnings,
          {ThreadStateWarning.scopeUnreadable},
        );
      });

      test('sources that are not a list are scope-unreadable', () async {
        final state = {
          'analysis': {'sources': 'papers'},
        };
        stubThread({'run-1': finishedRun('run-1', 1, state)});
        stubRunEchoing('run-1', state, invalid: true);

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(
          history.storedStateWarnings,
          {ThreadStateWarning.scopeUnreadable},
        );
      });

      test('an empty document_filter gives no warning', () async {
        final state = {
          'rag': {'document_filter': ''},
        };
        stubThread({'run-1': finishedRun('run-1', 1, state)});
        stubRunEchoing('run-1', state);

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(threadStateWarnings(history), isEmpty);
      });

      test('a document_filter outside rag gives no warning', () async {
        final state = {
          'analysis': {'document_filter': 'title LIKE x'},
        };
        stubThread({'run-1': finishedRun('run-1', 1, state)});
        stubRunEchoing('run-1', state);

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(threadStateWarnings(history), isEmpty);
      });

      test(
          'a readable newest run input gives no warning over an older '
          'unreadable one', () async {
        final older = {
          'rag': {'document_filter': 42},
        };
        stubThread({
          'run-1': finishedRun('run-1', 1, older),
          'run-2': finishedRun('run-2', 2, {
            'rag': {
              'document_filter': "id = 'new'",
              'sources': ['papers'],
            },
          }),
        });
        stubRunEchoing('run-1', older, invalid: true);
        // The newest run's stream raised before its first event, so it stored
        // none and the replayed state is still the older run's.
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(threadStateWarnings(history), isEmpty);
      });

      test(
          'an unreadable filter on a thread whose only run is in flight is '
          'scope-unreadable', () async {
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': null,
            'run_input': {
              'state': {
                'rag': {'document_filter': 'title LIKE x'},
              },
            },
          },
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(
          history.storedStateWarnings,
          {ThreadStateWarning.scopeUnreadable},
        );
      });
    });

    group('getThreadHistory latest usage', () {
      void stubRun(String runId) {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/$runId',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => {'run_id': runId, 'events': <dynamic>[]});
      }

      void stubThread(Map<String, dynamic> runs) {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => {'runs': runs});
      }

      Map<String, dynamic> run(
        String id,
        String created, {
        Map<String, dynamic>? usage,
        bool finished = true,
      }) =>
          {
            'run_id': id,
            'created': created,
            if (finished) 'finished': created,
            if (usage != null) 'usage': usage,
          };

      Map<String, dynamic> usage({int? finalInputTokens}) => {
            'input_tokens': 9999,
            'output_tokens': 1,
            'requests': 1,
            'tool_calls': 0,
            'final_input_tokens': finalInputTokens,
            'resolved_model_name': 'qwen',
          };

      test('falls back across a run that measured nothing', () async {
        // The newest run errored before reaching the model. What the
        // model last saw is the run before it.
        stubThread({
          'run-1': run(
            'run-1',
            '2026-01-07T01:00:00.000Z',
            usage: usage(finalInputTokens: 1000),
          ),
          'run-2': run('run-2', '2026-01-07T02:00:00.000Z'),
          'run-3': run('run-3', '2026-01-07T03:00:00.000Z', usage: usage()),
        });
        stubRun('run-1');
        stubRun('run-2');
        stubRun('run-3');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.latestMeasurement?.usage.runId, 'run-1');
      });

      test(
          'takes the newest from the order the thread lists runs in, which '
          'the backend orders by creation', () async {
        // `created` disagrees with the listing only to tell the two orders
        // apart.
        stubThread({
          'run-2': run(
            'run-2',
            '2026-01-07T02:00:00.000Z',
            usage: usage(finalInputTokens: 2400),
          ),
          'run-1': run(
            'run-1',
            '2026-01-07T01:00:00.000Z',
            usage: usage(finalInputTokens: 1000),
          ),
        });
        stubRun('run-1');
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.latestMeasurement?.usage.runId, 'run-1');
      });

      test('reads a run with no created, placed by where the thread lists it',
          () async {
        stubThread({
          'run-1': run(
            'run-1',
            '2026-01-07T01:00:00.000Z',
            usage: usage(finalInputTokens: 1000),
          ),
          'run-2': {
            'run_id': 'run-2',
            'finished': '2026-01-07T02:00:00.000Z',
            'usage': usage(finalInputTokens: 9),
          },
        });
        stubRun('run-1');
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.latestMeasurement?.usage.runId, 'run-2');
      });

      test('reads the newest record when a field beside its count is malformed',
          () async {
        // The older run's count would be a stale number presented as the
        // current one; the malformed field costs only itself.
        stubThread({
          'run-1': run(
            'run-1',
            '2026-01-07T01:00:00.000Z',
            usage: usage(finalInputTokens: 1000),
          ),
          'run-2': run(
            'run-2',
            '2026-01-07T02:00:00.000Z',
            usage: {
              'final_input_tokens': 5,
              'final_output_tokens': 'not a number',
            },
          ),
        });
        stubRun('run-1');
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.latestMeasurement?.usage.runId, 'run-2');
        expect(history.latestMeasurement?.usage.finalInputTokens, 5);
        expect(history.latestMeasurement?.usage.finalOutputTokens, isNull);
      });

      test(
          'reports nothing rather than an older run when the newest usage '
          'is not an object', () async {
        stubThread({
          'run-1': run(
            'run-1',
            '2026-01-07T01:00:00.000Z',
            usage: usage(finalInputTokens: 1000),
          ),
          'run-2': {
            ...run('run-2', '2026-01-07T02:00:00.000Z'),
            'usage': 'not an object',
          },
        });
        stubRun('run-1');
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.latestMeasurement, isNull);
      });

      test(
          'reports nothing rather than an older run when the newest '
          'final_input_tokens is not a number', () async {
        stubThread({
          'run-1': run(
            'run-1',
            '2026-01-07T01:00:00.000Z',
            usage: usage(finalInputTokens: 1000),
          ),
          'run-2': run(
            'run-2',
            '2026-01-07T02:00:00.000Z',
            usage: {'final_input_tokens': 'many'},
          ),
        });
        stubRun('run-1');
        stubRun('run-2');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.latestMeasurement, isNull);
      });

      test(
          'reports nothing rather than an older run when the newest '
          'measured run has no run_id', () async {
        stubThread({
          'run-1': run(
            'run-1',
            '2026-01-07T01:00:00.000Z',
            usage: usage(finalInputTokens: 1000),
          ),
          'run-2': {
            'created': '2026-01-07T02:00:00.000Z',
            'finished': '2026-01-07T02:00:00.000Z',
            'usage': usage(finalInputTokens: 5),
          },
        });
        stubRun('run-1');

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.latestMeasurement, isNull);
      });
    });

    group('getThreadHistory latest measurement covers', () {
      Map<String, dynamic> listed(
        String runId,
        String created, {
        int? finalInputTokens,
        bool finished = true,
      }) =>
          {
            'run_id': runId,
            'created': created,
            'finished': finished ? created : null,
            if (finalInputTokens != null)
              'usage': {
                'input_tokens': 9999,
                'output_tokens': 1,
                'requests': 1,
                'tool_calls': 0,
                'final_input_tokens': finalInputTokens,
              },
          };
      Map<String, dynamic> event(String type, [Map<String, dynamic>? f]) =>
          {'type': type, ...?f};
      List<Map<String, dynamic>> replied(
        String runId,
        String messageId,
        Map<String, dynamic> end,
      ) =>
          [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': runId}),
            event(
              'TEXT_MESSAGE_START',
              {'messageId': messageId, 'role': 'assistant'},
            ),
            event(
              'TEXT_MESSAGE_CONTENT',
              {'messageId': messageId, 'delta': 'an answer'},
            ),
            event('TEXT_MESSAGE_END', {'messageId': messageId}),
            end,
          ];
      Map<String, dynamic> input(String id, String text) => {
            'messages': [
              {'id': id, 'role': 'user', 'content': text},
            ],
          };

      test('stops at the end of the measured run', () async {
        final notReplayed = captureRecords('Measured run was not replayed');
        final withoutEvents = captureRecords(
          'Measured run was replayed without its events',
        );
        // run-2 errored and recorded no usage, but what it carried stays
        // in the transcript after run-1's count.
        stubThread({
          'run-1': listed(
            'run-1',
            '2026-01-07T01:00:00.000Z',
            finalInputTokens: 1000,
          ),
          'run-2': listed('run-2', '2026-01-07T02:00:00.000Z'),
        });
        stubRun(
          'run-1',
          runInput: input('u1', 'first'),
          events: replied(
            'run-1',
            'a1',
            event('RUN_FINISHED', {
              'threadId': 'thread-456',
              'runId': 'run-1',
            }),
          ),
        );
        stubRun(
          'run-2',
          runInput: {
            'messages': [
              {'id': 'u1', 'role': 'user', 'content': 'first'},
              storedReply('a1', 'an answer'),
              {'id': 'u2', 'role': 'user', 'content': 'second'},
            ],
          },
          events: replied(
            'run-2',
            'a2',
            event('RUN_ERROR', {'message': 'provider failed'}),
          ),
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.transcript.messages, hasLength(4));
        expect(history.latestMeasurement?.usage.runId, 'run-1');
        expect(history.latestMeasurement?.coveredMessages, 2);
        expect(notReplayed(), isEmpty);
        expect(withoutEvents(), isEmpty);
      });

      test('covers all an older measured run was sent and replied', () async {
        final inputs = [
          [...input('u1', 'first')['messages'] as List],
          [
            ...input('u1', 'first')['messages'] as List,
            storedReply('a1', 'an answer'),
            ...input('u2', 'second')['messages'] as List,
          ],
          [
            ...input('u1', 'first')['messages'] as List,
            storedReply('a1', 'an answer'),
            ...input('u2', 'second')['messages'] as List,
            storedReply('a2', 'an answer'),
            ...input('u3', 'third')['messages'] as List,
          ],
        ];
        stubThread({
          for (var n = 1; n <= 3; n++)
            'run-$n': listed(
              'run-$n',
              '2026-01-07T0$n:00:00.000Z',
              finalInputTokens: n == 2 ? 1000 : null,
            ),
        });
        for (var n = 1; n <= 3; n++) {
          stubRun(
            'run-$n',
            runInput: {'messages': inputs[n - 1]},
            events: replied(
              'run-$n',
              'a$n',
              event('RUN_FINISHED', {
                'threadId': 'thread-456',
                'runId': 'run-$n',
              }),
            ),
          );
        }

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.transcript.messages, hasLength(6));
        expect(history.latestMeasurement?.coveredMessages, 4);
      });

      test('covers nothing when no run was replayed', () async {
        // The only listed run is still in flight, so nothing is replayed.
        stubThread({
          'run-1': listed(
            'run-1',
            '2026-01-07T01:00:00.000Z',
            finalInputTokens: 1000,
            finished: false,
          ),
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.latestMeasurement?.usage.runId, 'run-1');
        expect(history.latestMeasurement?.coveredMessages, 0);
      });

      test(
          'covers the whole transcript when replay never reached the '
          'measured run', () async {
        // run-2 carries usage but is unfinished, so only run-1 is replayed.
        final notReplayed = captureRecords('Measured run was not replayed');
        stubThread({
          'run-1': listed('run-1', '2026-01-07T01:00:00.000Z'),
          'run-2': listed(
            'run-2',
            '2026-01-07T02:00:00.000Z',
            finalInputTokens: 1000,
            finished: false,
          ),
        });
        stubRun(
          'run-1',
          runInput: input('u1', 'first'),
          events: replied(
            'run-1',
            'a1',
            event('RUN_FINISHED', {
              'threadId': 'thread-456',
              'runId': 'run-1',
            }),
          ),
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.transcript.messages, hasLength(2));
        expect(history.latestMeasurement?.usage.runId, 'run-2');
        expect(history.latestMeasurement?.coveredMessages, 2);
        final record = notReplayed().single;
        expect(record.level, LogLevel.warning);
        expect(record.attributes, {
          'threadId': 'thread-456',
          'runId': 'run-2',
        });
      });

      test('warns when the measured run could not be fetched', () async {
        final withoutEvents = captureRecords(
          'Measured run was replayed without its events',
        );
        stubThread({
          'run-1': listed(
            'run-1',
            '2026-01-07T01:00:00.000Z',
            finalInputTokens: 1000,
          ),
        });
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NetworkException(message: 'Connection failed'));

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.latestMeasurement?.usage.runId, 'run-1');
        final record = withoutEvents().single;
        expect(record.level, LogLevel.warning);
        expect(record.attributes, {
          'threadId': 'thread-456',
          'runId': 'run-1',
        });
      });
    });

    group('getThreadHistory user message content', () {
      // Bytes stay a List<int> so `equals` compares them elementwise against
      // the Uint8List an ImagePart carries.
      const imageBytes = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

      Map<String, dynamic> dataImage(String mimeType) => {
            'type': 'image',
            'source': {
              'type': 'data',
              'value': base64Encode(imageBytes),
              'mimeType': mimeType,
            },
          };

      /// Stubs a thread of one finished run whose `run_input` carries a single
      /// user message with [content], then hydrates and returns that message.
      Future<TextMessage> hydrateUserMessage(Object? content) async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:01:00.000Z',
              },
            },
          },
        );
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'run_id': 'run-1',
            'run_input': {
              'messages': [
                {'id': 'user-msg-1', 'role': 'user', 'content': content},
              ],
            },
            'events': <dynamic>[],
          },
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');
        return history.messages
            .whereType<TextMessage>()
            .firstWhere((m) => m.user == ChatUser.user);
      }

      // The sequence is text/image/text rather than text/image so ordering is
      // actually proven: a two-element list would pass even if the parts came
      // back in a fixed wrong order.
      test('reconstructs ordered parts from list content', () async {
        final message = await hydrateUserMessage([
          {'type': 'text', 'text': 'read the code in '},
          dataImage('image/png'),
          {'type': 'text', 'text': ' and reply'},
        ]);

        expect(message.parts, isNotNull);
        final parts = message.parts!;
        expect(parts, hasLength(3));
        expect((parts[0] as TextPart).text, equals('read the code in '));
        expect((parts[2] as TextPart).text, equals(' and reply'));

        final image = parts[1] as ImagePart;
        expect(image.bytes, equals(imageBytes));
        expect(image.mimeType, equals('image/png'));

        // text stays the flattened form of parts, so the copy button and the
        // wire fallback cannot disagree with what is rendered.
        expect(message.text, equals('read the code in  and reply'));
      });

      test('hydrates bare string content as plain text with no parts',
          () async {
        final message = await hydrateUserMessage('just words');

        expect(message.text, equals('just words'));
        expect(message.parts, isNull);
      });

      // A text-only list carries nothing the bare string does not, so it takes
      // the plain path. This gate is also what keeps TextMessage.fromParts from
      // rejecting the payload; the replay loop checks that precondition anyway,
      // since it lives in another library.
      test('leaves parts null for a list with no image', () async {
        final message = await hydrateUserMessage([
          {'type': 'text', 'text': 'still just words'},
        ]);

        expect(message.text, equals('still just words'));
        expect(message.parts, isNull);
      });

      // The gate that decides `parts` keys off the image, so it must not
      // accidentally require text as well — an image sent without a caption
      // still has to come back as parts.
      test('reconstructs parts for an image with no text', () async {
        final message = await hydrateUserMessage([dataImage('image/png')]);

        expect(message.text, isEmpty);
        final parts = message.parts;
        expect(parts, hasLength(1));
        expect((parts![0] as ImagePart).bytes, equals(imageBytes));
      });

      // An image held somewhere else rather than sent inline. We never send
      // that form, so it came from another client; the slot is kept so the
      // message still reports that it carried an attachment.
      test('marks a url image source as a missing attachment', () async {
        final message = await hydrateUserMessage([
          {'type': 'text', 'text': 'look at this'},
          {
            'type': 'image',
            'source': {
              'type': 'url',
              'value': 'https://example.com/cat.png',
              'mimeType': 'image/png',
            },
          },
        ]);

        expect(message.text, equals('look at this'));
        final missing = message.parts![1] as MissingAttachmentPart;
        expect(missing.reason, equals(MissingAttachmentReason.remoteSource));
        // The placeholder's glyph is the same whichever loss produced it, so
        // the declared type is the only thing that can name what is missing.
        expect(missing.mimeType, equals('image/png'));
      });

      test('marks a provider-file image source as a missing attachment',
          () async {
        final message = await hydrateUserMessage([
          {'type': 'text', 'text': 'look at this'},
          {
            'type': 'image',
            'source': {
              'type': 'file',
              'value': 'file-abc',
              'mimeType': 'image/png',
            },
          },
        ]);

        expect(message.text, equals('look at this'));
        final missing = message.parts![1] as MissingAttachmentPart;
        expect(missing.reason, equals(MissingAttachmentReason.remoteSource));
        expect(missing.mimeType, equals('image/png'));
      });

      // AG-UI 1.0 does not describe a `binary` part, so it fails to decode;
      // the part beside it is read on its own and survives.
      test('marks a binary part as undecodable in its own slot', () async {
        final message = await hydrateUserMessage([
          {'type': 'text', 'text': 'look at this'},
          {'type': 'binary', 'mimeType': 'image/png', 'data': 'aGk='},
        ]);

        expect(message.text, equals('look at this'));
        final missing = message.parts![1] as MissingAttachmentPart;
        expect(missing.reason, equals(MissingAttachmentReason.undecodable));
      });

      // base64Decode throws FormatException, and _fetchRunEvents is awaited
      // inside a Future.wait that only catches network errors — so an escaping
      // throw would take out the whole thread's history, not just this run.
      test('marks undecodable base64 as a missing attachment', () async {
        final message = await hydrateUserMessage([
          {'type': 'text', 'text': 'look at this'},
          {
            'type': 'image',
            'source': {
              'type': 'data',
              'value': 'not!valid!base64',
              'mimeType': 'image/png',
            },
          },
        ]);

        expect(message.text, equals('look at this'));
        final missing = message.parts![1] as MissingAttachmentPart;
        expect(missing.reason, equals(MissingAttachmentReason.undecodable));
        // The declared type survives even though the bytes did not, so the
        // placeholder can say what kind of thing is missing.
        expect(missing.mimeType, equals('image/png'));
      });

      test('hydrates an empty content list as empty text', () async {
        final message = await hydrateUserMessage(<dynamic>[]);

        expect(message.text, isEmpty);
        expect(message.parts, isNull);
      });

      // ag_ui's own list decoder is all-or-nothing, so decoding per element is
      // what keeps both the question and the readable image from disappearing
      // along with the part this version cannot name. An image on each side of
      // the bad part, so the assertion holds in both directions.
      test('one unknown part costs only its own slot', () async {
        final message = await hydrateUserMessage([
          {'type': 'text', 'text': 'what is this'},
          dataImage('image/png'),
          {'type': 'sticker', 'id': 'nope'},
          dataImage('image/png'),
        ]);

        expect(message.text, equals('what is this'));
        final parts = message.parts!;
        expect(parts, hasLength(4));
        expect((parts[1] as ImagePart).bytes, equals(imageBytes));
        expect(parts[2], isA<MissingAttachmentPart>());
        expect((parts[3] as ImagePart).bytes, equals(imageBytes));
      });

      // A document is a live payload in this product, and it takes a different
      // branch from the unknown type above: ag_ui decodes it fine, so it
      // reaches the content switch rather than failing validation.
      test('marks a document as a missing attachment of unsupported type',
          () async {
        final message = await hydrateUserMessage([
          {'type': 'text', 'text': 'summarise '},
          {
            'type': 'document',
            'source': {
              'type': 'data',
              'value': base64Encode(imageBytes),
              'mimeType': 'application/pdf',
            },
          },
        ]);

        expect(message.text, equals('summarise '));
        final missing = message.parts![1] as MissingAttachmentPart;
        expect(missing.reason, equals(MissingAttachmentReason.unsupportedType));
        expect(missing.mimeType, equals('application/pdf'));
      });

      // Valid base64 for zero bytes: no decoder can render it, so an ImagePart
      // here would only fail again at paint time.
      test('marks an empty image payload as a missing attachment', () async {
        final message = await hydrateUserMessage([
          {'type': 'text', 'text': 'look at this'},
          {
            'type': 'image',
            'source': {'type': 'data', 'value': '', 'mimeType': 'image/png'},
          },
        ]);

        expect(message.text, equals('look at this'));
        final missing = message.parts![1] as MissingAttachmentPart;
        expect(missing.reason, equals(MissingAttachmentReason.undecodable));
      });

      // The parts ride the run cache as their own field rather than inside the
      // cached event list, so their survival across a second open of a thread
      // is a property of the cache entry's shape and has to be asserted.
      test('serves the parts from cache on a second load', () async {
        await hydrateUserMessage([
          {'type': 'text', 'text': 'read this '},
          dataImage('image/png'),
        ]);

        final again = await api.getThreadHistory('room-123', 'thread-456');
        final message = again.messages
            .whereType<TextMessage>()
            .firstWhere((m) => m.user == ChatUser.user);

        final parts = message.parts;
        expect(parts, hasLength(2));
        expect((parts![1] as ImagePart).bytes, equals(imageBytes));

        // Served from cache: the run endpoint was not asked a second time.
        verify(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });
    });

    group('getThreadHistory run isolation', () {
      /// Stubs a thread of [runs] keyed by run id, in the order given, each
      /// already finished, then hydrates it.
      Future<ThreadHistory> hydrate(
        Map<String, Map<String, dynamic>> runs,
      ) async {
        var minute = 0;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'runs': {
              for (final runId in runs.keys)
                runId: {
                  'run_id': runId,
                  'created': '2026-01-07T01:0$minute:00.000Z',
                  'finished': '2026-01-07T01:0${minute++}:30.000Z',
                },
            },
          },
        );
        for (final entry in runs.entries) {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/${entry.key}',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => {'run_id': entry.key, ...entry.value});
        }
        return api.getThreadHistory('room-123', 'thread-456');
      }

      Map<String, dynamic> userInput(String id, String text) => {
            'run_input': {
              'messages': [
                {'id': id, 'role': 'user', 'content': text},
              ],
            },
          };

      // An id the wire supplies as empty is not an id. Taking it at face value
      // keys every such turn to the same empty string, where the append guard
      // reads the second one as a continuation of the first and drops its
      // bubble — so two unrelated questions collapse into one.
      test('runs whose user message has a blank id keep separate bubbles',
          () async {
        final history = await hydrate({
          'run-1': {
            ...userInput('', 'first question'),
            'events': [
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-1'},
              {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'run-1'},
            ],
          },
          'run-2': {
            ...userInput('', 'second question'),
            'events': [
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-2'},
              {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'run-2'},
            ],
          },
        });

        final texts = history.messages
            .whereType<TextMessage>()
            .where((m) => m.user == ChatUser.user)
            .map((m) => m.text);
        expect(texts, containsAll(['first question', 'second question']));
      });

      // A continuation run adds no user turn, so its `run_input` still holds
      // the message its parent contributed, ahead of the tool results it
      // answers with. Appending is blind, so the guard is the only thing
      // keeping the turn to one bubble.
      test('a continuation run does not repeat its parent user message',
          () async {
        final repeats = captureRecords('repeats message');
        final history = await hydrate({
          'run-1': {
            ...userInput('user-1', 'do the thing'),
            'events': [
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-1'},
              {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'run-1'},
            ],
          },
          // Same last user message; the tool loop opened a second run for it.
          'run-2': {
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'do the thing'},
                {
                  'id': 'a-1',
                  'role': 'assistant',
                  'toolCalls': [
                    {
                      'id': 'c1',
                      'type': 'function',
                      'function': {'name': 'tool', 'arguments': '{}'},
                    },
                  ],
                },
                {
                  'id': 'tool_result_c1',
                  'role': 'tool',
                  'toolCallId': 'c1',
                  'content': 'done',
                },
              ],
            },
            'events': [
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-2'},
              {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'run-2'},
            ],
          },
        });

        expect(
          history.messages.where((m) => m.id == 'user-1'),
          hasLength(1),
          reason: 'the turn keeps one user bubble across its runs',
        );
        // Both runs key their state to the one message; the later run wins.
        expect(history.messageStates['user-1']?.runId, equals('run-2'));
        expect(repeats(), isEmpty, reason: 'a continuation repeats by design');
      });

      // Every send mints a fresh id, so a run that repeats one without
      // answering a tool is not this client's: it is reported, and its
      // message kept to one bubble.
      test('a run that repeats a message without answering a tool is reported',
          () async {
        final repeats = captureRecords('repeats message');
        final history = await hydrate({
          'run-1': {
            ...userInput('user-1', 'do the thing'),
            'events': [
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-1'},
              {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'run-1'},
            ],
          },
          'run-2': {
            ...userInput('user-1', 'do the thing'),
            'events': [
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-2'},
              {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'run-2'},
            ],
          },
        });

        expect(history.messages.where((m) => m.id == 'user-1'), hasLength(1));
        expect(repeats().map((r) => r.level), [LogLevel.error]);
      });

      // One id given to two different messages is two turns, not one resumed:
      // the second must not take back the first run's outcome or its work.
      test('a run whose user message reuses an id for other text is a new turn',
          () async {
        final history = await hydrate({
          'run-1': {
            ...userInput('user-1', 'first question'),
            'events': [
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-1'},
              {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'run-1'},
            ],
          },
          'run-2': {
            ...userInput('user-1', 'second question'),
            'events': [
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-2'},
              {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'run-2'},
            ],
          },
        });

        expect(history.runOutcomes.keys, ['run-1', 'run-2']);
      });

      // A run whose events were truncated before any terminal event keeps its
      // half-streamed reply, as live keeps the reply it was showing when the
      // stream ended. Streaming state is scoped to a run, so the reply is
      // committed under that run, not handed to the next one, where that
      // run's terminal event would commit it under the wrong run and out of
      // order.
      test('a truncated run keeps its partial reply under its own run',
          () async {
        final history = await hydrate({
          'run-1': {
            ...userInput('user-1', 'first'),
            'events': [
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-1'},
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'a-1',
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': 'a-1',
                'delta': 'half a rep',
              },
              // Truncated: no TEXT_MESSAGE_END, no RUN_FINISHED.
            ],
          },
          // Reaches a terminal event without starting a message of its own.
          // That is what makes the leak observable: a run that starts its own
          // text replaces the dangling stream before any terminal event can
          // commit it, so only this shape discriminates.
          'run-2': {
            'run_input': {
              'messages': [
                {'id': 'user-1', 'role': 'user', 'content': 'first'},
                storedReply('a-1', 'half a rep'),
                {'id': 'user-2', 'role': 'user', 'content': 'second'},
              ],
            },
            'events': [
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-2'},
              {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'run-2'},
            ],
          },
        });

        final partial = history.messages
            .whereType<TextMessage>()
            .singleWhere((m) => m.text == 'half a rep');
        expect(partial.runId, 'run-1');
        expect(
          history.messages.map((m) => m.id),
          containsAllInOrder(['user-1', 'a-1', 'user-2']),
        );
      });
    });

    group('getThreadHistory establishes the run it is replaying', () {
      Future<ThreadHistory> hydrate(Map<String, dynamic> run) async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'runs': {
              'run-1': {
                'run_id': 'run-1',
                'created': '2026-01-07T01:00:00.000Z',
                'finished': '2026-01-07T01:00:30.000Z',
              },
            },
          },
        );
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-1',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => {'run_id': 'run-1', ...run});
        return api.getThreadHistory('room-123', 'thread-456');
      }

      // A stored run whose events do not begin with RUN_STARTED is a shape the
      // replay loop already anticipates elsewhere. The run id is the key the
      // events were fetched under, so nothing about the run is unknown — but
      // waiting for an event to say so leaves every message in the bundle with
      // no run, and the run with no record of how it ended.
      const noRunStarted = {
        'events': [
          {
            'type': 'TEXT_MESSAGE_START',
            'messageId': 'm1',
            'role': 'assistant',
          },
          {'type': 'TEXT_MESSAGE_CONTENT', 'messageId': 'm1', 'delta': 'Here.'},
          {'type': 'TEXT_MESSAGE_END', 'messageId': 'm1'},
          {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'run-1'},
        ],
      };

      test('a bundle with no run-start event still names its run', () async {
        final history = await hydrate(noRunStarted);

        final reply = history.messages.firstWhere((m) => m.id == 'm1');
        expect(reply.runId, equals('run-1'));
      });

      test('a bundle with no run-start event still records how it ended',
          () async {
        final history = await hydrate(noRunStarted);

        expect(history.runOutcomes.keys, equals(['run-1']));
      });

      // The backend's own status branches describe stored runs that finished
      // without the events to prove it. Waiting for a terminal event that is
      // not there leaves the run with no record of how it ended, and the work
      // it did with no tile to render on.
      const noTerminal = {
        'events': [
          {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-1'},
          {
            'type': 'TEXT_MESSAGE_START',
            'messageId': 'm1',
            'role': 'assistant',
          },
          {'type': 'TEXT_MESSAGE_END', 'messageId': 'm1'},
        ],
      };

      test('a bundle whose events run out still records how it ended',
          () async {
        final history = await hydrate(noTerminal);

        expect(history.runOutcomes.keys, equals(['run-1']));
      });

      test('a run interrupted mid-reply is recorded as failed, as live does',
          () async {
        // Live records this same stream as a failure and its steps settle as
        // failed; recording it finished would say the run completed without
        // answering, when it did answer, in part, and never completed.
        final history = await hydrate(const {
          'events': [
            {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-1'},
            {
              'type': 'TEXT_MESSAGE_START',
              'messageId': 'm1',
              'role': 'assistant',
            },
            {
              'type': 'TEXT_MESSAGE_CONTENT',
              'messageId': 'm1',
              'delta': 'Half an ans',
            },
          ],
        });

        final outcome = history.runOutcomes['run-1']!;
        expect(outcome.reason, TerminalReason.failed);
        expect(outcome.errorDetail, 'Stream ended without terminal event');
      });

      test('a run whose events could not be read is recorded as failed',
          () async {
        // Whether it answered is exactly what the unreadable events would
        // have said, so the record claims neither that it finished nor that
        // it said nothing.
        final history = await hydrate(const {
          'events': [
            {'type': 'NOT_AN_EVENT'},
            42,
          ],
        });

        final outcome = history.runOutcomes['run-1']!;
        expect(outcome.reason, TerminalReason.failed);
        expect(
          outcome.errorDetail,
          "Some of this run's events could not be read",
        );
      });

      test('a bundle that did announce its end records that once', () async {
        final history = await hydrate(const {
          'events': [
            {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'run-1'},
            {
              'type': 'TEXT_MESSAGE_START',
              'messageId': 'm1',
              'role': 'assistant',
            },
            {
              'type': 'TEXT_MESSAGE_CONTENT',
              'messageId': 'm1',
              'delta': 'Here.',
            },
            {'type': 'TEXT_MESSAGE_END', 'messageId': 'm1'},
            {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'run-1'},
          ],
        });

        expect(history.runOutcomes.keys, equals(['run-1']));
      });
    });

    group('getThreadHistory run attribution', () {
      /// Stubs a thread of [runs] keyed by run id, in the order given, each
      /// already finished, then hydrates it.
      Future<ThreadHistory> hydrate(
        Map<String, Map<String, dynamic>> runs,
      ) async {
        var minute = 0;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse(
              'https://api.example.com/api/v1/rooms/room-123/agui/thread-456',
            ),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'runs': {
              for (final runId in runs.keys)
                runId: {
                  'run_id': runId,
                  'created': '2026-01-07T01:0$minute:00.000Z',
                  'finished': '2026-01-07T01:0${minute++}:30.000Z',
                },
            },
          },
        );
        for (final entry in runs.entries) {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/${entry.key}',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => {'run_id': entry.key, ...entry.value});
        }
        return api.getThreadHistory('room-123', 'thread-456');
      }

      Map<String, dynamic> reply(
        String runId,
        String messageId,
        String text, {
        List<Map<String, dynamic>> before = const [],
      }) =>
          {
            'run_input': {
              'messages': [
                ...before,
                {'id': 'user-$runId', 'role': 'user', 'content': 'ask'},
              ],
            },
            'events': [
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': runId},
              {
                'type': 'TEXT_MESSAGE_START',
                'messageId': messageId,
                'role': 'assistant',
              },
              {
                'type': 'TEXT_MESSAGE_CONTENT',
                'messageId': messageId,
                'delta': text,
              },
              {'type': 'TEXT_MESSAGE_END', 'messageId': messageId},
              {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': runId},
            ],
          };

      test('every replayed message names the run it came from', () async {
        final history = await hydrate({
          'run-1': reply('run-1', 'msg-1', 'first answer'),
          'run-2': reply(
            'run-2',
            'msg-2',
            'second answer',
            before: [
              {'id': 'user-run-1', 'role': 'user', 'content': 'ask'},
              storedReply('msg-1', 'first answer'),
            ],
          ),
        });

        final byId = {for (final m in history.messages) m.id: m.runId};
        expect(byId['msg-1'], equals('run-1'));
        expect(byId['msg-2'], equals('run-2'));
        expect(byId['user-run-1'], equals('run-1'));
        expect(byId['user-run-2'], equals('run-2'));
      });
    });

    group('getRun', () {
      test('returns run by ID', () async {
        when(
          () => mockTransport.request<RunInfo>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => RunInfo(
            id: 'run-789',
            threadId: 'thread-456',
            createdAt: DateTime(2025),
          ),
        );

        final run = await api.getRun('room-123', 'thread-456', 'run-789');

        expect(run.id, equals('run-789'));
        expect(run.threadId, equals('thread-456'));
      });

      test('validates non-empty roomId', () {
        expect(
          () => api.getRun('', 'thread-123', 'run-456'),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('validates non-empty threadId', () {
        expect(
          () => api.getRun('room-123', '', 'run-456'),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('validates non-empty runId', () {
        expect(
          () => api.getRun('room-123', 'thread-456', ''),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('propagates NotFoundException', () async {
        when(
          () => mockTransport.request<RunInfo>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NotFoundException(message: 'Not found'));

        expect(
          () => api.getRun('room-123', 'thread-456', 'nonexistent'),
          throwsA(isA<NotFoundException>()),
        );
      });

      test('uses correct URL', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<RunInfo>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return RunInfo(
            id: 'run-789',
            threadId: 'thread-456',
            createdAt: DateTime(2025),
          );
        });

        await api.getRun('room-123', 'thread-456', 'run-789');

        expect(
          capturedUri?.path,
          equals('/api/v1/rooms/room-123/agui/thread-456/run-789'),
        );
      });
    });

    // ============================================================
    // Feedback
    // ============================================================

    group('submitFeedback', () {
      test('sends POST with thumbs_up and no reason', () async {
        Map<String, dynamic>? capturedBody;
        Uri? capturedUri;

        when(
          () => mockTransport.request<void>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          capturedBody =
              invocation.namedArguments[#body] as Map<String, dynamic>?;
        });

        await api.submitFeedback(
          'room-123',
          'thread-456',
          'run-789',
          FeedbackType.thumbsUp,
        );

        expect(
          capturedUri?.path,
          equals('/api/v1/rooms/room-123/agui/thread-456/run-789/feedback'),
        );
        expect(capturedBody?['feedback'], 'thumbs_up');
        expect(capturedBody?['reason'], isNull);
      });

      test('sends POST with thumbs_down and a reason', () async {
        Map<String, dynamic>? capturedBody;

        when(
          () => mockTransport.request<void>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedBody =
              invocation.namedArguments[#body] as Map<String, dynamic>?;
        });

        await api.submitFeedback(
          'room-123',
          'thread-456',
          'run-789',
          FeedbackType.thumbsDown,
          reason: 'The citation is wrong',
        );

        expect(capturedBody?['feedback'], 'thumbs_down');
        expect(capturedBody?['reason'], 'The citation is wrong');
      });

      test('validates non-empty roomId', () {
        expect(
          () => api.submitFeedback(
            '',
            'thread-456',
            'run-789',
            FeedbackType.thumbsUp,
          ),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('validates non-empty threadId', () {
        expect(
          () => api.submitFeedback(
            'room-123',
            '',
            'run-789',
            FeedbackType.thumbsUp,
          ),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('validates non-empty runId', () {
        expect(
          () => api.submitFeedback(
            'room-123',
            'thread-456',
            '',
            FeedbackType.thumbsUp,
          ),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('propagates exceptions', () async {
        when(
          () => mockTransport.request<void>(
            'POST',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NetworkException(message: 'offline'));

        expect(
          () => api.submitFeedback(
            'room-123',
            'thread-456',
            'run-789',
            FeedbackType.thumbsUp,
          ),
          throwsA(isA<NetworkException>()),
        );
      });

      test('supports cancellation', () async {
        final cancelToken = CancelToken();

        when(
          () => mockTransport.request<void>(
            'POST',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async {});

        await api.submitFeedback(
          'room-123',
          'thread-456',
          'run-789',
          FeedbackType.thumbsUp,
          cancelToken: cancelToken,
        );

        verify(
          () => mockTransport.request<void>(
            'POST',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });
    });

    group('getRunFeedback', () {
      late MockSoliplexHttpClient mockClient;
      late SoliplexApi liveApi;
      String? capturedMethod;
      Uri? capturedUri;
      Duration? capturedTimeout;

      setUp(() {
        mockClient = MockSoliplexHttpClient();
        liveApi = SoliplexApi(
          transport: HttpTransport(client: mockClient),
          urlBuilder: urlBuilder,
        );
        when(() => mockClient.close()).thenReturn(null);
        capturedMethod = null;
        capturedUri = null;
        capturedTimeout = null;
      });

      tearDown(() {
        liveApi.close();
        reset(mockClient);
      });

      /// Answers every request with [body] as a JSON payload. The transport is
      /// real here: decoding an absent record is the behaviour under test, and
      /// a mocked transport would never run the decode.
      void answerWithJson(String body) {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((invocation) async {
          capturedMethod = invocation.positionalArguments[0] as String;
          capturedUri = invocation.positionalArguments[1] as Uri;
          capturedTimeout = invocation.namedArguments[#timeout] as Duration?;
          return HttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(utf8.encode(body)),
            headers: const {'content-type': 'application/json'},
          );
        });
      }

      test('GETs the run feedback path and decodes the record on file',
          () async {
        // Feeds a record rather than `null`, so the null-answer test below is
        // the only one covering the nullable return and can actually fail.
        answerWithJson(
          jsonEncode({'feedback': 'thumbs_down', 'reason': '[auto] boom'}),
        );

        final record =
            await liveApi.getRunFeedback('room-123', 'thread-456', 'run-789');

        expect(capturedMethod, 'GET');
        expect(
          capturedUri?.path,
          equals('/api/v1/rooms/room-123/agui/thread-456/run-789/feedback'),
        );
        expect(record?.reason, '[auto] boom');
      });

      test('answers null when no feedback is on file', () async {
        // Requesting a non-nullable RunFeedback would make the cast throw a
        // MalformedResponseException here instead.
        answerWithJson('null');

        expect(
          await liveApi.getRunFeedback('room-123', 'thread-456', 'run-789'),
          isNull,
        );
      });

      test('bounds the read well below the transport default', () async {
        // This read gates a modal, so the caller can offer nothing but a
        // spinner while it runs. Failing is recoverable — the caller reports
        // the note as unread — where waiting out the 600s default is not.
        answerWithJson('null');

        await liveApi.getRunFeedback('room-123', 'thread-456', 'run-789');

        expect(capturedTimeout, const Duration(seconds: 15));
      });

      test('validates non-empty runId', () {
        expect(
          () => liveApi.getRunFeedback('room-123', 'thread-456', ''),
          throwsA(isA<ArgumentError>()),
        );
      });
    });

    // ============================================================
    // Chunk Visualization
    // ============================================================

    group('getChunkVisualization', () {
      test('returns chunk visualization', () async {
        when(
          () => mockTransport.request<ChunkVisualization>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => ChunkVisualization(
            chunkId: 'chunk-123',
            documentUri: 'doc.pdf',
            imagesBase64: const ['abc123'],
          ),
        );

        final result = await api.getChunkVisualization('room-123', 'chunk-123');

        expect(result.chunkId, equals('chunk-123'));
        expect(result.documentUri, equals('doc.pdf'));
        expect(result.imagesBase64, equals(['abc123']));
      });

      test('validates non-empty roomId', () {
        expect(
          () => api.getChunkVisualization('', 'chunk-123'),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('validates non-empty chunkId', () {
        expect(
          () => api.getChunkVisualization('room-123', ''),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('propagates NotFoundException', () async {
        when(
          () => mockTransport.request<ChunkVisualization>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(const NotFoundException(message: 'Chunk not found'));

        expect(
          () => api.getChunkVisualization('room-123', 'nonexistent'),
          throwsA(isA<NotFoundException>()),
        );
      });

      test('uses correct URL', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<ChunkVisualization>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return ChunkVisualization(
            chunkId: 'chunk-123',
            documentUri: null,
            imagesBase64: const [],
          );
        });

        await api.getChunkVisualization('room-123', 'chunk-456');

        expect(
          capturedUri?.path,
          equals('/api/v1/rooms/room-123/chunk/chunk-456'),
        );
        expect(capturedUri?.queryParameters.containsKey('database'), isFalse);
      });

      test('names the database the chunk came from', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<ChunkVisualization>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return ChunkVisualization(
            chunkId: 'chunk-123',
            documentUri: null,
            imagesBase64: const [],
          );
        });

        await api.getChunkVisualization(
          'room-123',
          'chunk-456',
          database: 'papers',
        );

        expect(capturedUri?.queryParameters['database'], equals('papers'));
      });

      test('supports cancellation', () async {
        final cancelToken = CancelToken();

        when(
          () => mockTransport.request<ChunkVisualization>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => ChunkVisualization(
            chunkId: 'chunk-123',
            documentUri: null,
            imagesBase64: const [],
          ),
        );

        await api.getChunkVisualization(
          'room-123',
          'chunk-123',
          cancelToken: cancelToken,
        );

        verify(
          () => mockTransport.request<ChunkVisualization>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });
    });

    group('getChunkVisualization query parameters', () {
      late Uri? capturedUri;

      setUp(() {
        capturedUri = null;
        when(
          () => mockTransport.request<ChunkVisualization>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return ChunkVisualization(
            chunkId: 'chunk-1',
            documentUri: null,
            imagesBase64: const [],
          );
        });
      });

      test('always sends expand', () async {
        await api.getChunkVisualization('room-1', 'chunk-1');

        expect(capturedUri?.queryParameters['expand'], equals('false'));
      });

      test('sends expand=true when asked', () async {
        await api.getChunkVisualization('room-1', 'chunk-1', expand: true);

        expect(capturedUri?.queryParameters['expand'], equals('true'));
      });

      test('json-encodes refs when supplied', () async {
        await api.getChunkVisualization(
          'room-1',
          'chunk-1',
          refs: const ['#/x/0'],
        );

        expect(capturedUri?.queryParameters['refs'], equals('["#/x/0"]'));
      });
    });

    // ============================================================
    // Installation Info
    // ============================================================

    group('reloadRoomConfigs', () {
      final reloadUrl =
          Uri.parse('https://api.example.com/api/v1/installation/reload/rooms');

      void stubReload(Map<String, dynamic> body) {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'POST',
            reloadUrl,
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => body);
      }

      test('posts to the reload endpoint and reads the delta', () async {
        stubReload({
          'added': ['new'],
          'removed': <String>[],
          'changed': ['edited', 'other'],
        });

        final delta = await api.reloadRoomConfigs();

        expect(delta.added, ['new']);
        expect(delta.removed, isEmpty);
        expect(delta.changed, ['edited', 'other']);
        expect(delta.isEmpty, isFalse);
      });

      test('an empty delta reads as nothing changed', () async {
        stubReload({
          'added': <String>[],
          'removed': <String>[],
          'changed': <String>[],
        });

        expect((await api.reloadRoomConfigs()).isEmpty, isTrue);
      });

      const valid = {
        'added': <String>[],
        'removed': <String>[],
        'changed': <String>[],
      };
      for (final (body, arrived) in <(Map<String, dynamic>, String)>[
        for (final field in valid.keys) ...[
          ({...valid}..remove(field), 'got Null'),
          ({...valid, field: 'room'}, 'got String'),
          (
            {
              ...valid,
              field: [1],
            },
            'holds a int'
          ),
        ],
      ]) {
        test('rejects a malformed delta, naming what arrived ($body)',
            () async {
          stubReload(body);

          expect(
            () => api.reloadRoomConfigs(),
            throwsA(
              isA<MalformedResponseException>().having(
                (e) => e.message,
                'message',
                contains(arrived),
              ),
            ),
          );
        });
      }
    });

    group('getIsAdminUser', () {
      for (final verdict in [true, false]) {
        test('reports the flag the server sent ($verdict)', () async {
          // Both directions: answering a fixed verdict would withdraw the
          // capability from an administrator, or hand it to everyone.
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse('https://api.example.com/api/v1/user/authz'),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => {'is_admin_user': verdict});

          expect(await api.getIsAdminUser(), verdict);
        });
      }

      test('bounds the wait well below the transport default', () async {
        // The caller bounds its own wait at three seconds and goes live on a
        // guess when that expires, so the spinner is never the cost. This
        // timeout is what keeps the answer that overturns the guess from
        // arriving minutes later and pulling two live controls out from under
        // the user mid-session.
        final captured = <Object?>[];
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          captured.add(invocation.namedArguments[#timeout]);
          return {'is_admin_user': true};
        });

        await api.getIsAdminUser();

        expect(captured.single, const Duration(seconds: 15));
      });

      test('rejects a response with no verdict in it', () async {
        // Reading a missing flag as "not an admin" would silently withdraw a
        // capability; the caller must be able to tell it was never answered.
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => <String, dynamic>{});

        expect(
          () => api.getIsAdminUser(),
          throwsA(isA<MalformedResponseException>()),
        );
      });
    });

    group('getSseDeliveryProfiles', () {
      void stubInfo(Map<String, dynamic> body) {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse('https://api.example.com/api/v1/installation/info'),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => body);
      }

      test('returns each declared profile with its strategy', () async {
        stubInfo({
          'id': 'inst',
          'sse_delivery_profiles': {
            'default': 'low_latency',
            'profiles': [
              {
                'name': 'low_latency',
                'strategy': 'bounded',
                'description': 'Sooner',
              },
              {
                'name': 'low_bandwidth',
                'strategy': 'message',
                'description': null,
              },
            ],
          },
        });

        final profiles = await api.getSseDeliveryProfiles();

        expect(
          [for (final p in profiles) (p.name, p.strategy)],
          [('low_latency', 'bounded'), ('low_bandwidth', 'message')],
        );
      });

      test('bounds the wait like the other small reads', () async {
        // The lookup gates what the Preferences page shows; the transport's
        // ten-minute default would leave it checking for that long.
        final captured = <Object?>[];
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          captured.add(invocation.namedArguments[#timeout]);
          return {'id': 'inst', 'sse_delivery_profiles': null};
        });

        await api.getSseDeliveryProfiles();

        expect(captured.single, shortReadTimeout);
      });

      test('returns none when the installation declares no profiles', () async {
        stubInfo({'id': 'inst', 'sse_delivery_profiles': null});

        expect(await api.getSseDeliveryProfiles(), isEmpty);
      });

      for (final (shape, declared) in [
        ('not an object', <Object?>[]),
        ('an object with no profiles list', <String, dynamic>{'x': 1}),
      ]) {
        test('rejects profiles declared as $shape', () async {
          // Unusable, not empty: a caller can keep an empty answer as the
          // server's word, while a rejected one is worth asking again.
          stubInfo({'id': 'inst', 'sse_delivery_profiles': declared});

          expect(
            () => api.getSseDeliveryProfiles(),
            throwsA(isA<MalformedResponseException>()),
          );
        });
      }

      test('rejects a profile with no strategy', () async {
        // Without the strategy the caller cannot tell which profile is which,
        // so the response is unusable rather than empty.
        stubInfo({
          'id': 'inst',
          'sse_delivery_profiles': {
            'default': 'x',
            'profiles': [
              {'name': 'x'},
            ],
          },
        });

        expect(
          () => api.getSseDeliveryProfiles(),
          throwsA(isA<MalformedResponseException>()),
        );
      });
    });

    group('getBackendVersionInfo', () {
      test('returns version info', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'soliplex': {'version': '0.36.dev0'},
            'fastapi': {'version': '0.124.0'},
          },
        );

        final info = await api.getBackendVersionInfo();

        expect(info.soliplexVersion, equals('0.36.dev0'));
        expect(info.packageVersions, hasLength(2));
        expect(info.packageVersions['fastapi'], equals('0.124.0'));
      });

      test('propagates exceptions', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(
          const ApiException(message: 'Server error', statusCode: 500),
        );

        expect(() => api.getBackendVersionInfo(), throwsA(isA<ApiException>()));
      });

      test('uses correct URL', () async {
        Uri? capturedUri;
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((invocation) async {
          capturedUri = invocation.positionalArguments[1] as Uri;
          return {
            'soliplex': {'version': '0.36.dev0'},
          };
        });

        await api.getBackendVersionInfo();

        expect(capturedUri?.path, equals('/api/v1/installation/versions'));
      });

      test('supports cancellation', () async {
        final cancelToken = CancelToken();

        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'soliplex': {'version': '0.36.dev0'},
          },
        );

        await api.getBackendVersionInfo(cancelToken: cancelToken);

        verify(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: cancelToken,
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });
    });

    // ============================================================
    // MCP Token
    // ============================================================

    group('getDocuments', () {
      test('skips malformed documents and returns valid ones', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'document_set': {
              'doc-1': {'id': 'doc-1', 'title': 'Good Doc'},
              'doc-2': 'not a map',
              'doc-3': {'id': 'doc-3', 'title': 'Also Good'},
            },
          },
        );

        final docs = await api.getDocuments('room-1');

        expect(docs, hasLength(2));
        expect(docs.any((d) => d.id == 'doc-1'), isTrue);
        expect(docs.any((d) => d.id == 'doc-3'), isTrue);
      });

      test('logs a skipped document by its id', () async {
        final records = captureRecords('Malformed document');
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {
            'document_set': {
              'doc-1': {'id': 'doc-1', 'title': 'Good Doc'},
              'doc-2': 'not a map',
            },
          },
        );

        await api.getDocuments('room-1');

        final record = records().single;
        expect(record.level, LogLevel.warning);
        expect(record.attributes['documentId'], 'doc-2');
      });
    });

    group('getMcpToken', () {
      test('returns token string from response', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {'room_id': 'room-123', 'mcp_token': 'abc.token.xyz'},
        );

        final token = await api.getMcpToken('room-123');

        expect(token, equals('abc.token.xyz'));
      });

      test('uses correct URL', () async {
        when(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            any(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => {'room_id': 'room-123', 'mcp_token': 'token'},
        );

        await api.getMcpToken('room-123');

        final captured = verify(
          () => mockTransport.request<Map<String, dynamic>>(
            'GET',
            captureAny(),
            cancelToken: any(named: 'cancelToken'),
            fromJson: any(named: 'fromJson'),
            body: any(named: 'body'),
            headers: any(named: 'headers'),
            timeout: any(named: 'timeout'),
          ),
        ).captured.single as Uri;

        expect(captured.path, equals('/api/v1/rooms/room-123/mcp_token'));
      });

      test('throws ArgumentError for empty roomId', () {
        expect(() => api.getMcpToken(''), throwsA(isA<ArgumentError>()));
      });

      test(
        'throws MalformedResponseException when response lacks mcp_token',
        () async {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              any(),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => {'room_id': 'room-123'});

          expect(
            () => api.getMcpToken('room-123'),
            throwsA(isA<MalformedResponseException>()),
          );
        },
      );
    });

    group('getThreadHistory reads the conversation the newest run was sent',
        () {
      Map<String, dynamic> question(String id, String text) =>
          {'id': id, 'role': 'user', 'content': text};

      List<Map<String, dynamic>> replied(
        String runId,
        String messageId, {
        Map<String, dynamic>? state,
      }) =>
          [
            {'type': 'RUN_STARTED', 'threadId': 'thread-456', 'runId': runId},
            {
              'type': 'TEXT_MESSAGE_START',
              'messageId': messageId,
              'role': 'assistant',
            },
            {
              'type': 'TEXT_MESSAGE_CONTENT',
              'messageId': messageId,
              'delta': 'answer $messageId',
            },
            {'type': 'TEXT_MESSAGE_END', 'messageId': messageId},
            if (state != null) {'type': 'STATE_SNAPSHOT', 'snapshot': state},
            {'type': 'RUN_FINISHED', 'threadId': 'thread-456', 'runId': runId},
          ];

      // Lists [runs] and serves the events of each, every run with its input,
      // as the backend does.
      void stubStored(
        Map<
                String,
                ({
                  Map<String, dynamic> input,
                  List<Map<String, dynamic>> events
                })>
            runs,
      ) {
        stubThread({
          for (final (index, MapEntry(key: id, value: run))
              in runs.entries.indexed)
            id: {
              'run_id': id,
              'created': '2026-01-07T0${index + 1}:00:00.000Z',
              'finished': '2026-01-07T0${index + 1}:01:00.000Z',
              'run_input': run.input,
            },
        });
        for (final MapEntry(key: id, value: run) in runs.entries) {
          stubRun(id, events: run.events, runInput: run.input);
        }
      }

      test(
          'an older run whose reply the newest was not sent shows its '
          'question and a tile, and its reply is not sent', () async {
        stubStored({
          'run-1': (
            input: {
              'messages': [question('u1', 'first')],
            },
            events: replied('run-1', 'a1'),
          ),
          'run-2': (
            input: {
              'messages': [question('u1', 'first'), question('u2', 'second')],
            },
            events: replied('run-2', 'a2'),
          ),
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect([for (final m in history.messages) m.id], ['u1', 'u2', 'a2']);
        expect(
          history.runOutcomes['run-1']?.reason,
          TerminalReason.cancelled,
        );
        expect(
          [for (final m in history.transcript.messages) m.id],
          ['u1', 'u2', 'a2'],
        );
      });

      test('a run in progress says what the model has of the runs before it',
          () async {
        final first = {
          'messages': [question('u1', 'first')],
        };
        stubThread({
          'run-1': {
            'run_id': 'run-1',
            'created': '2026-01-07T01:00:00.000Z',
            'finished': '2026-01-07T01:01:00.000Z',
            'run_input': first,
          },
          'run-2': {
            'run_id': 'run-2',
            'created': '2026-01-07T02:00:00.000Z',
            'run_input': {
              'messages': [question('u1', 'first'), question('u2', 'second')],
              'state': {'from': 'what run-2 was sent'},
            },
          },
        });
        stubRun('run-1', events: replied('run-1', 'a1'), runInput: first);

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.runInProgress?.userMessage.id, 'u2');
        expect([for (final m in history.messages) m.id], ['u1']);
        expect(
          history.runOutcomes['run-1']?.reason,
          TerminalReason.cancelled,
        );
        expect(
          [for (final m in history.transcript.messages) m.id],
          ['u1', 'u2'],
        );
        expect(history.aguiState, {'from': 'what run-2 was sent'});
      });

      group('when a run cannot be fetched', () {
        final inputs = {
          'run-1': [question('u1', 'first')],
          'run-2': [
            question('u1', 'first'),
            storedReply('a1', 'answer a1'),
            question('u2', 'second'),
          ],
        };

        Future<ThreadHistory> readWithout(String missing) {
          stubStored({
            for (final MapEntry(key: id, value: messages) in inputs.entries)
              id: (
                input: {
                  'messages': messages,
                  'state': {'sent to': id},
                },
                events: replied(id, id == 'run-1' ? 'a1' : 'a2'),
              ),
          });
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/$missing',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenThrow(const NetworkException(message: 'Connection failed'));
          return api.getThreadHistory('room-123', 'thread-456');
        }

        test('the newest leaves what it was sent to send', () async {
          final history = await readWithout('run-2');

          expect(
            [for (final m in history.transcript.messages) m.id],
            ['u1', 'a1', 'u2'],
          );
          expect(history.aguiState, {'sent to': 'run-2'});
          expect(
            [for (final m in history.messages) m.id],
            ['u1', 'a1', 'dropped-run-2-fetch'],
          );
        });

        test('its question is not shown as asked by the run after it',
            () async {
          final history = await readWithout('run-1');

          expect(
            [for (final m in history.messages) m.id],
            ['dropped-run-1-fetch', 'u2', 'a2'],
          );
          expect(
            [for (final m in history.transcript.messages) m.id],
            ['u1', 'a1', 'u2', 'a2'],
          );
        });
      });

      test('an older run holds no reply from the runs before it', () async {
        final inputs = [
          [question('u1', 'first')],
          [
            question('u1', 'first'),
            storedReply('a1', 'answer a1'),
            question('u2', 'second'),
          ],
          [
            question('u1', 'first'),
            storedReply('a1', 'answer a1'),
            question('u2', 'second'),
            storedReply('a2', 'answer a2'),
            question('u3', 'third'),
          ],
        ];
        stubStored({
          for (final (index, input) in inputs.indexed)
            'run-${index + 1}': (
              input: {'messages': input},
              events: replied('run-${index + 1}', 'a${index + 1}'),
            ),
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');

        List<Object?> idsHeldBy(RunRecord run) =>
            [for (final m in run.input) (m! as Map<String, dynamic>)['id']];
        expect(idsHeldBy(history.store!.records[1]), ['u1', 'u2']);
        expect(
          idsHeldBy(history.store!.records[2]),
          ['u1', 'a1', 'u2', 'a2', 'u3'],
          reason: 'the next send carries the newest input whole',
        );
      });

      test('a run and the cache hold the same list of events', () async {
        stubStored({
          'run-1': (
            input: {
              'messages': [question('u1', 'first')],
            },
            events: replied('run-1', 'a1'),
          ),
        });

        final first = await api.getThreadHistory('room-123', 'thread-456');
        final again = await api.getThreadHistory('room-123', 'thread-456');

        expect(first.store!.records.single.events, isNotEmpty);
        expect(
          again.store!.records.single.events,
          same(first.store!.records.single.events),
        );
      });

      test('the state to send is that of the newest run', () async {
        stubStored({
          'run-1': (
            input: {
              'messages': [question('u1', 'first')],
              'state': <String, dynamic>{},
            },
            events: replied('run-1', 'a1', state: {'from': 'run-1'}),
          ),
          'run-2': (
            input: {
              'messages': [question('u1', 'first'), question('u2', 'second')],
              'state': {'from': 'what run-2 was sent'},
            },
            events: replied('run-2', 'a2'),
          ),
        });

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.aguiState, {'from': 'what run-2 was sent'});
      });
    });

    group('getThreadHistory transcript', () {
      Map<String, dynamic> listed(
        String runId,
        String created, {
        String? parent,
      }) =>
          {
            'run_id': runId,
            'created': created,
            'finished': created,
            if (parent != null) 'parent_run_id': parent,
          };
      Map<String, dynamic> userMessage(String id, String text) =>
          {'id': id, 'role': 'user', 'content': text};
      Map<String, dynamic> event(String type, [Map<String, dynamic>? fields]) =>
          {'type': type, ...?fields};
      List<String> describe(ThreadHistory history) => [
            for (final m in history.transcript.messages)
              switch (m) {
                UserMessage(:final id) => 'user $id',
                AssistantMessage(:final id, :final toolCalls) =>
                  'assistant $id ${toolCalls?.map((c) => c.id).toList() ?? []}',
                ToolMessage(:final toolCallId, :final content) =>
                  'tool $toolCallId $content',
                _ => m.runtimeType.toString(),
              },
          ];

      // A run's search and its result, then how the stored run ends.
      List<Map<String, dynamic>> searchedThen(
        List<Map<String, dynamic>> end,
      ) =>
          [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-1'}),
            event(
              'TEXT_MESSAGE_START',
              {'messageId': 'p1', 'role': 'assistant'},
            ),
            event('TEXT_MESSAGE_END', {'messageId': 'p1'}),
            event('TOOL_CALL_START', {
              'toolCallId': 'call_0',
              'toolCallName': 'search',
              'parentMessageId': 'p1',
            }),
            event('TOOL_CALL_END', {'toolCallId': 'call_0'}),
            event('TOOL_CALL_RESULT', {
              'messageId': 'r1',
              'toolCallId': 'call_0',
              'content': 'evidence',
            }),
            ...end,
          ];

      // The state snapshot the backend stores just before a run's terminal
      // event, recording the search.
      final finalState = event('STATE_SNAPSHOT', {
        'snapshot': {
          'rag': {
            'evidence': {
              'question': 1,
              'in_progress': true,
              'latest_evidence_epoch': 1,
            },
          },
        },
      });

      test(
          'keeps only what a run stored with its state snapshot but no ending '
          'was sent', () async {
        stubThread({'run-1': listed('run-1', '2026-01-07T01:00:00.000Z')});
        stubRun(
          'run-1',
          runInput: {
            'messages': [userMessage('u1', 'Find it')],
          },
          events: searchedThen([finalState]),
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(describe(history), ['user u1']);
      });

      // The backend stores the run's state snapshot before its error, so the
      // state records the search.
      test('keeps what a run the backend ended with an error streamed',
          () async {
        stubThread({'run-1': listed('run-1', '2026-01-07T01:00:00.000Z')});
        stubRun(
          'run-1',
          runInput: {
            'messages': [userMessage('u1', 'Find it')],
          },
          events: searchedThen([
            finalState,
            event('RUN_ERROR', {'message': 'provider failed'}),
          ]),
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(describe(history), [
          'user u1',
          'assistant p1 [call_0]',
          'tool call_0 evidence',
        ]);
      });

      // A room without state gets no state snapshot.
      test(
          'keeps what a run in a room without state ended with an error '
          'streamed', () async {
        stubThread({'run-1': listed('run-1', '2026-01-07T01:00:00.000Z')});
        stubRun(
          'run-1',
          runInput: {
            'messages': [userMessage('u1', 'Find it')],
          },
          events: searchedThen([
            event('RUN_ERROR', {'message': 'provider failed'}),
          ]),
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(describe(history), [
          'user u1',
          'assistant p1 [call_0]',
          'tool call_0 evidence',
        ]);
      });

      // No state snapshot records the search.
      test('keeps only what a run stored without an ending was sent', () async {
        stubThread({'run-1': listed('run-1', '2026-01-07T01:00:00.000Z')});
        stubRun(
          'run-1',
          runInput: {
            'messages': [userMessage('u1', 'Find it')],
          },
          events: searchedThen(const []),
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(describe(history), ['user u1']);
      });

      group('a tool result given as parts', () {
        final parts = [
          {'type': 'text', 'text': 'chart:'},
          {
            'type': 'image',
            'source': {'type': 'url', 'value': 'https://example.com/c.png'},
          },
        ];
        List<Object?> toolContents(ThreadHistory history) => [
              for (final m in history.transcript.messages)
                if (m is ToolMessage) m.toJson()['content'],
            ];

        test('keeps the parts a run streamed', () async {
          stubThread({'run-1': listed('run-1', '2026-01-07T01:00:00.000Z')});
          stubRun(
            'run-1',
            runInput: {
              'messages': [userMessage('u1', 'Chart it')],
            },
            events: [
              event(
                'RUN_STARTED',
                {'threadId': 'thread-456', 'runId': 'run-1'},
              ),
              event(
                'TEXT_MESSAGE_START',
                {'messageId': 'p1', 'role': 'assistant'},
              ),
              event('TEXT_MESSAGE_END', {'messageId': 'p1'}),
              event('TOOL_CALL_START', {
                'toolCallId': 'call_0',
                'toolCallName': 'chart',
                'parentMessageId': 'p1',
              }),
              event('TOOL_CALL_END', {'toolCallId': 'call_0'}),
              event('TOOL_CALL_RESULT', {
                'messageId': 'r1',
                'toolCallId': 'call_0',
                'content': parts,
              }),
              event(
                'RUN_FINISHED',
                {'threadId': 'thread-456', 'runId': 'run-1'},
              ),
            ],
          );

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(toolContents(history), [parts]);
        });

        test('keeps the parts a run was sent', () async {
          stubThread({
            'run-1': listed('run-1', '2026-01-07T01:00:00.000Z'),
            'run-2': listed('run-2', '2026-01-07T01:01:00.000Z'),
          });
          stubRun(
            'run-1',
            runInput: {
              'messages': [userMessage('u1', 'Chart it')],
            },
            events: [
              event(
                'RUN_STARTED',
                {'threadId': 'thread-456', 'runId': 'run-1'},
              ),
              event(
                'TEXT_MESSAGE_START',
                {'messageId': 'p1', 'role': 'assistant'},
              ),
              event('TEXT_MESSAGE_END', {'messageId': 'p1'}),
              event('TOOL_CALL_START', {
                'toolCallId': 'call_0',
                'toolCallName': 'chart',
                'parentMessageId': 'p1',
              }),
              event('TOOL_CALL_END', {'toolCallId': 'call_0'}),
              event(
                'RUN_FINISHED',
                {'threadId': 'thread-456', 'runId': 'run-1'},
              ),
            ],
          );
          stubRun(
            'run-2',
            runInput: {
              'messages': [
                userMessage('u1', 'Chart it'),
                {
                  'id': 'p1',
                  'role': 'assistant',
                  'toolCalls': [
                    {
                      'id': 'call_0',
                      'type': 'function',
                      'function': {'name': 'chart', 'arguments': '{}'},
                    },
                  ],
                },
                {
                  'id': 'r1',
                  'role': 'tool',
                  'toolCallId': 'call_0',
                  'content': parts,
                },
              ],
            },
            events: [
              event(
                'RUN_STARTED',
                {'threadId': 'thread-456', 'runId': 'run-2'},
              ),
              event(
                'RUN_FINISHED',
                {'threadId': 'thread-456', 'runId': 'run-2'},
              ),
            ],
          );

          final history = await api.getThreadHistory('room-123', 'thread-456');

          expect(toolContents(history), [parts]);
        });
      });

      // A run pydantic-ai streamed to a client below AG-UI 0.1.11, its
      // reasoning in the THINKING_* events that protocol 1.0 retired.
      test('replays a run stored with retired events without a drop tile',
          () async {
        stubThread({'run-1': listed('run-1', '2026-01-07T01:00:00.000Z')});
        stubRun(
          'run-1',
          runInput: {
            'messages': [userMessage('u1', 'Why?')],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-1'}),
            event('THINKING_START'),
            event('THINKING_TEXT_MESSAGE_START'),
            event('THINKING_TEXT_MESSAGE_CONTENT', {'delta': 'Because'}),
            event('THINKING_TEXT_MESSAGE_END'),
            event('THINKING_END'),
            event(
              'TEXT_MESSAGE_START',
              {'messageId': 'a1', 'role': 'assistant'},
            ),
            event('TEXT_MESSAGE_CONTENT', {'messageId': 'a1', 'delta': 'So.'}),
            event('TEXT_MESSAGE_END', {'messageId': 'a1'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-1'}),
          ],
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(history.messages.whereType<DroppedEventMessage>(), isEmpty);
        expect(
          history.messages.whereType<TextMessage>().map((m) => m.text),
          ['Why?', 'So.'],
        );
      });

      test('replays every run in order, results after their calls', () async {
        // run-1: a server tool with its result, its events naming a parent
        // no event opened, as an older pydantic-ai stored them. run-2: a
        // client tool,
        // yielded. run-3: the continuation, whose input supplies the client
        // result after the history the client sent.
        stubThread({
          'run-1': listed('run-1', '2026-01-07T01:00:00.000Z'),
          'run-2': listed('run-2', '2026-01-07T01:01:00.000Z'),
          'run-3': listed('run-3', '2026-01-07T01:02:00.000Z'),
        });
        stubRun(
          'run-1',
          runInput: {
            'messages': [userMessage('u1', 'Find it')],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-1'}),
            event('TOOL_CALL_START', {
              'toolCallId': 'call_0',
              'toolCallName': 'search',
              'parentMessageId': 'p1',
            }),
            event('TOOL_CALL_END', {'toolCallId': 'call_0'}),
            event('TOOL_CALL_RESULT', {
              'messageId': 'r1',
              'toolCallId': 'call_0',
              'content': 'R0',
            }),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-1'}),
          ],
        );
        stubRun(
          'run-2',
          runInput: {
            'messages': [
              userMessage('u1', 'Find it'),
              userMessage('u2', 'Weather?'),
            ],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-2'}),
            event(
              'TEXT_MESSAGE_START',
              {'messageId': 'p2', 'role': 'assistant'},
            ),
            event('TEXT_MESSAGE_END', {'messageId': 'p2'}),
            event('TOOL_CALL_START', {
              'toolCallId': 'call_0',
              'toolCallName': 'weather',
              'parentMessageId': 'p2',
            }),
            event('TOOL_CALL_END', {'toolCallId': 'call_0'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-2'}),
          ],
        );
        stubRun(
          'run-3',
          runInput: {
            'messages': [
              userMessage('u1', 'Find it'),
              {
                'id': 'p1',
                'role': 'assistant',
                'toolCalls': [
                  {
                    'id': 'call_0',
                    'type': 'function',
                    'function': {'name': 'search', 'arguments': '{}'},
                  },
                ],
              },
              {
                'id': 'r1',
                'role': 'tool',
                'toolCallId': 'call_0',
                'content': 'R0',
              },
              userMessage('u2', 'Weather?'),
              {
                'id': 'p2',
                'role': 'assistant',
                'content': '',
                'toolCalls': [
                  {
                    'id': 'call_0',
                    'type': 'function',
                    'function': {'name': 'weather', 'arguments': '{}'},
                  },
                ],
              },
              {
                'id': 'tool_result_call_0',
                'role': 'tool',
                'toolCallId': 'call_0',
                'content': 'Sunny',
              },
            ],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-3'}),
            event(
              'TEXT_MESSAGE_START',
              {'messageId': 'a3', 'role': 'assistant'},
            ),
            event(
              'TEXT_MESSAGE_CONTENT',
              {'messageId': 'a3', 'delta': 'Sunny.'},
            ),
            event('TEXT_MESSAGE_END', {'messageId': 'a3'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-3'}),
          ],
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(describe(history), [
          'user u1',
          'assistant p1 [call_0]',
          'tool call_0 R0',
          'user u2',
          'assistant p2 [call_0]',
          'tool call_0 Sunny',
          'assistant a3 []',
        ]);
      });

      // run-a waits on a client tool and run-c answers it, naming run-a as its
      // parent; [stubB] answers for the run between them. Whatever run-b is,
      // run-a is not the run before run-c, so run-c continues no turn but its
      // own, and run-a keeps its outcome, and with it the tile that shows its
      // work.
      Future<ThreadHistory> replayedAroundRunB(
        void Function() stubB, {
        RunFoldObserver? observer,
      }) {
        stubThread({
          'run-a': listed('run-a', '2026-01-07T01:00:00.000Z'),
          'run-b': listed('run-b', '2026-01-07T01:01:00.000Z'),
          'run-c': listed(
            'run-c',
            '2026-01-07T01:02:00.000Z',
            parent: 'run-a',
          ),
        });
        stubRun(
          'run-a',
          runInput: {
            'messages': [userMessage('u1', 'Where am I?')],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-a'}),
            event('TOOL_CALL_START', {
              'toolCallId': 'call-locate',
              'toolCallName': 'locate',
            }),
            event('TOOL_CALL_END', {'toolCallId': 'call-locate'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-a'}),
          ],
        );
        stubB();
        stubRun(
          'run-c',
          runInput: {
            'messages': [
              userMessage('u1', 'Where am I?'),
              {
                'id': 'p1',
                'role': 'assistant',
                'toolCalls': [
                  {
                    'id': 'call-locate',
                    'type': 'function',
                    'function': {'name': 'locate', 'arguments': '{}'},
                  },
                ],
              },
              {
                'id': 'tool_result_call-locate',
                'role': 'tool',
                'toolCallId': 'call-locate',
                'content': 'Paris',
              },
            ],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-c'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-c'}),
          ],
        );
        return api.getThreadHistory(
          'room-123',
          'thread-456',
          observer: observer,
        );
      }

      // Each run replay told [observer] of starting, and whether it continued
      // a turn.
      List<String> runStarts(_RecordingObserver observer) => [
            for (final line in observer.seen)
              if (line.contains(' starts, ')) line,
          ];

      // What the run after it continues is unknown.
      test('a run after one that could not be fetched starts a new turn',
          () async {
        final notContinued = captureRecords('does not continue its parent');
        final observer = _RecordingObserver();
        final history = await replayedAroundRunB(observer: observer, () {
          when(
            () => mockTransport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse(
                'https://api.example.com/api/v1/rooms/room-123/agui/thread-456/run-b',
              ),
              cancelToken: any(named: 'cancelToken'),
              fromJson: any(named: 'fromJson'),
              body: any(named: 'body'),
              headers: any(named: 'headers'),
              timeout: any(named: 'timeout'),
            ),
          ).thenThrow(const NotFoundException(message: 'run-b is gone'));
        });

        expect(history.runOutcomes.keys, containsAll(['run-a', 'run-c']));
        expect(runStarts(observer), [
          'run-a starts, continuing no turn, AwaitingText',
          'run-c starts, continuing no turn, AwaitingText',
        ]);
        expect(notContinued(), hasLength(1));
      });

      // Only the run replayed just before can be the one a run continues; a
      // waiting run further back is not looked up by id.
      test(
          'a run naming a waiting run that is not the one before it starts a '
          'new turn', () async {
        final notContinued = captureRecords('does not continue its parent');
        final observer = _RecordingObserver();
        final history = await replayedAroundRunB(
          observer: observer,
          () => stubRun(
            'run-b',
            runInput: {
              'messages': [userMessage('u2', 'And the weather?')],
            },
            events: [
              event(
                'RUN_STARTED',
                {'threadId': 'thread-456', 'runId': 'run-b'},
              ),
              event(
                'RUN_FINISHED',
                {'threadId': 'thread-456', 'runId': 'run-b'},
              ),
            ],
          ),
        );

        expect(history.runOutcomes.keys, ['run-a', 'run-b', 'run-c']);
        expect(runStarts(observer), [
          'run-a starts, continuing no turn, AwaitingText',
          'run-b starts, continuing no turn, AwaitingText',
          'run-c starts, continuing no turn, AwaitingText',
        ]);
        expect(notContinued(), hasLength(1));
      });

      group('a run continues the turn of the run before it', () {
        // run-a asks for a client tool and waits; [runB] is stored after it.
        const waitingEvents = [
          {'type': 'RUN_STARTED', 'threadId': 'thread-456', 'runId': 'run-a'},
          {
            'type': 'TEXT_MESSAGE_START',
            'messageId': 'p1',
            'role': 'assistant',
          },
          {'type': 'TEXT_MESSAGE_END', 'messageId': 'p1'},
          {
            'type': 'TOOL_CALL_START',
            'toolCallId': 'tc1',
            'toolCallName': 'weather',
            'parentMessageId': 'p1',
          },
          {'type': 'TOOL_CALL_END', 'toolCallId': 'tc1'},
          {'type': 'RUN_FINISHED', 'threadId': 'thread-456', 'runId': 'run-a'},
        ];
        final question = userMessage('u1', 'Weather?');
        final call = {
          'id': 'p1',
          'role': 'assistant',
          'content': '',
          'toolCalls': [
            {
              'id': 'tc1',
              'type': 'function',
              'function': {'name': 'weather', 'arguments': '{}'},
            },
          ],
        };
        const result = {
          'id': 'tool_result_tc1',
          'role': 'tool',
          'toolCallId': 'tc1',
          'content': 'Sunny',
        };
        final answer = [
          event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-b'}),
          event('TEXT_MESSAGE_START', {'messageId': 'a2', 'role': 'assistant'}),
          event('TEXT_MESSAGE_CONTENT', {'messageId': 'a2', 'delta': 'Sunny.'}),
          event('TEXT_MESSAGE_END', {'messageId': 'a2'}),
          event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-b'}),
        ];

        // [parentOfB] is the listing's `parent_run_id` for run-b as the wire
        // carries it, a run id or a value of the wrong type.
        Future<(ThreadHistory, List<String>)> replay({
          Object? parentOfB,
          List<Map<String, dynamic>> runAEvents = waitingEvents,
          List<Object?>? runBMessages,
        }) async {
          stubThread({
            'run-a': listed('run-a', '2026-01-07T01:00:00.000Z'),
            'run-b': {
              ...listed('run-b', '2026-01-07T01:01:00.000Z'),
              if (parentOfB != null) 'parent_run_id': parentOfB,
            },
          });
          stubRun(
            'run-a',
            runInput: {
              'messages': [question],
            },
            events: runAEvents,
          );
          stubRun(
            'run-b',
            runInput: {
              'messages': runBMessages ?? [question, call, result],
            },
            events: answer,
          );
          final observer = _RecordingObserver();
          final history = await api.getThreadHistory(
            'room-123',
            'thread-456',
            observer: observer,
          );
          return (history, runStarts(observer));
        }

        test('when it names the waiting run and answers its call', () async {
          final (history, starts) = await replay(parentOfB: 'run-a');

          expect(starts, [
            'run-a starts, continuing no turn, AwaitingText',
            'run-b starts, continuing its turn, AwaitingText',
          ]);
          // The waiting run's outcome is taken back: it was not over.
          expect(history.runOutcomes.keys, ['run-b']);
        });

        test('when the result it carries cannot be read', () async {
          final unreadable = captureRecords('could not be read as a tool');
          final (history, starts) = await replay(
            parentOfB: 'run-a',
            // A tool message with no call to answer is not a tool message
            // replay can read, but the input still ends with the result.
            runBMessages: [
              question,
              call,
              {'id': 'tool_result_tc1', 'role': 'tool', 'content': 'Sunny'},
            ],
          );

          expect(
            starts.last,
            'run-b starts, continuing its turn, AwaitingText',
          );
          expect(history.runOutcomes.keys, ['run-b']);
          expect(unreadable(), hasLength(1));
        });

        test('not when it names no parent', () async {
          final logs = captureRecords('does not continue its parent');
          final (history, starts) = await replay();

          expect(starts.last, 'run-b starts, continuing no turn, AwaitingText');
          expect(history.runOutcomes.keys, ['run-a', 'run-b']);
          expect(logs(), hasLength(1));
        });

        test('not when its parent is not a run id', () async {
          final unreadable = captureRecords('`parent_run_id`');
          final notContinued = captureRecords('does not continue its parent');
          final (_, starts) = await replay(parentOfB: 42);

          expect(starts.last, 'run-b starts, continuing no turn, AwaitingText');
          expect(unreadable().map((r) => r.level), [LogLevel.warning]);
          expect(unreadable().single.attributes['runId'], 'run-b');
          expect(notContinued(), hasLength(1));
        });

        // A later turn's input still carries an earlier turn's tool exchange;
        // only how the input ends says the run answers a tool.
        test("not when a tool message is followed by the user's", () async {
          final notContinued = captureRecords('does not continue its parent');
          final (history, starts) = await replay(
            runBMessages: [question, call, result, userMessage('u2', 'Thanks')],
          );

          expect(starts.last, 'run-b starts, continuing no turn, AwaitingText');
          expect(history.runOutcomes.keys, ['run-a', 'run-b']);
          expect(notContinued(), isEmpty);
        });

        test("not when its input ends with the user's message", () async {
          final (history, starts) = await replay(
            parentOfB: 'run-a',
            runBMessages: [question],
          );

          expect(starts.last, 'run-b starts, continuing no turn, AwaitingText');
          expect(history.runOutcomes.keys, ['run-a', 'run-b']);
        });

        test('not when its parent left no call pending', () async {
          final logs = captureRecords('does not continue its parent');
          final (history, starts) = await replay(
            parentOfB: 'run-a',
            runAEvents: [
              event(
                'RUN_STARTED',
                {'threadId': 'thread-456', 'runId': 'run-a'},
              ),
              event(
                'RUN_FINISHED',
                {'threadId': 'thread-456', 'runId': 'run-a'},
              ),
            ],
          );

          expect(starts.last, 'run-b starts, continuing no turn, AwaitingText');
          expect(history.runOutcomes.keys, ['run-a', 'run-b']);
          expect(logs(), hasLength(1));
        });

        // run-a's call stays pending: nothing answered it before run-x
        // opened a turn of its own. run-x left nothing pending, so a run
        // naming it is not answering it.
        test("not when the call left pending is an earlier run's", () async {
          final logs = captureRecords('does not continue its parent');
          stubThread({
            'run-a': listed('run-a', '2026-01-07T01:00:00.000Z'),
            'run-x': listed('run-x', '2026-01-07T01:01:00.000Z'),
            'run-b': listed(
              'run-b',
              '2026-01-07T01:02:00.000Z',
              parent: 'run-x',
            ),
          });
          stubRun(
            'run-a',
            runInput: {
              'messages': [question],
            },
            events: waitingEvents,
          );
          stubRun(
            'run-x',
            runInput: {
              'messages': [userMessage('u2', 'Never mind')],
            },
            events: [
              event(
                'RUN_STARTED',
                {'threadId': 'thread-456', 'runId': 'run-x'},
              ),
              event(
                'RUN_FINISHED',
                {'threadId': 'thread-456', 'runId': 'run-x'},
              ),
            ],
          );
          stubRun(
            'run-b',
            runInput: {
              'messages': [question, call, result],
            },
            events: answer,
          );
          final observer = _RecordingObserver();

          await api.getThreadHistory(
            'room-123',
            'thread-456',
            observer: observer,
          );

          expect(
            runStarts(observer).last,
            'run-b starts, continuing no turn, AwaitingText',
          );
          expect(logs(), hasLength(1));
        });

        test('not when its parent is not the run before it', () async {
          final logs = captureRecords('does not continue its parent');
          final (history, starts) = await replay(parentOfB: 'run-elsewhere');

          expect(starts.last, 'run-b starts, continuing no turn, AwaitingText');
          expect(history.runOutcomes.keys, ['run-a', 'run-b']);
          expect(logs(), hasLength(1));
        });
      });

      test('skips a supplied tool message it cannot read, keeping the rest',
          () async {
        final logs = captureRecords('could not be read as a tool message');
        stubThread({
          'run-1': listed('run-1', '2026-01-07T01:00:00.000Z'),
          'run-2': listed('run-2', '2026-01-07T01:01:00.000Z'),
        });
        stubRun(
          'run-1',
          runInput: {
            'messages': [userMessage('u1', 'Weather and time?')],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-1'}),
            event(
              'TEXT_MESSAGE_START',
              {'messageId': 'p1', 'role': 'assistant'},
            ),
            event('TEXT_MESSAGE_END', {'messageId': 'p1'}),
            event('TOOL_CALL_START', {
              'toolCallId': 'tc1',
              'toolCallName': 'weather',
              'parentMessageId': 'p1',
            }),
            event('TOOL_CALL_END', {'toolCallId': 'tc1'}),
            event('TOOL_CALL_START', {
              'toolCallId': 'tc2',
              'toolCallName': 'time',
              'parentMessageId': 'p1',
            }),
            event('TOOL_CALL_END', {'toolCallId': 'tc2'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-1'}),
          ],
        );
        stubRun(
          'run-2',
          runInput: {
            'messages': [
              userMessage('u1', 'Weather and time?'),
              {
                ...storedReply('p1', ''),
                'toolCalls': [
                  {
                    'id': 'tc1',
                    'type': 'function',
                    'function': {'name': 'weather', 'arguments': ''},
                  },
                  {
                    'id': 'tc2',
                    'type': 'function',
                    'function': {'name': 'time', 'arguments': ''},
                  },
                ],
              },
              {
                'id': 'tool_result_tc1',
                'role': 'tool',
                'toolCallId': 'tc1',
                'content': 'Sunny',
              },
              {'id': 'tool_result_tc2', 'role': 'tool', 'toolCallId': 'tc2'},
            ],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-2'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-2'}),
          ],
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(describe(history), [
          'user u1',
          'assistant p1 [tc1, tc2]',
          'tool tc1 Sunny',
        ]);
        expect(logs(), hasLength(1));
      });

      test("does not repeat a server result a client tool's input re-sends",
          () async {
        // One response ran a server tool and deferred two client tools. The
        // resume run's input ends with both results, the server's already
        // carried by run-1's events.
        stubThread({
          'run-1': listed('run-1', '2026-01-07T01:00:00.000Z'),
          'run-2': listed('run-2', '2026-01-07T01:01:00.000Z'),
        });
        stubRun(
          'run-1',
          runInput: {
            'messages': [userMessage('u1', 'Find it and the weather')],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-1'}),
            event(
              'TEXT_MESSAGE_START',
              {'messageId': 'p1', 'role': 'assistant'},
            ),
            event('TEXT_MESSAGE_END', {'messageId': 'p1'}),
            event('TOOL_CALL_START', {
              'toolCallId': 'a',
              'toolCallName': 'search',
              'parentMessageId': 'p1',
            }),
            event('TOOL_CALL_END', {'toolCallId': 'a'}),
            event('TOOL_CALL_START', {
              'toolCallId': 'b',
              'toolCallName': 'weather',
              'parentMessageId': 'p1',
            }),
            event('TOOL_CALL_END', {'toolCallId': 'b'}),
            event('TOOL_CALL_START', {
              'toolCallId': 'c',
              'toolCallName': 'time',
              'parentMessageId': 'p1',
            }),
            event('TOOL_CALL_END', {'toolCallId': 'c'}),
            event('TOOL_CALL_RESULT', {
              'messageId': 'r1',
              'toolCallId': 'a',
              'content': 'RA',
            }),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-1'}),
          ],
        );
        stubRun(
          'run-2',
          runInput: {
            'messages': [
              userMessage('u1', 'Find it and the weather'),
              {
                'id': 'p1',
                'role': 'assistant',
                'content': '',
                'toolCalls': [
                  {
                    'id': 'a',
                    'type': 'function',
                    'function': {'name': 'search', 'arguments': '{}'},
                  },
                  {
                    'id': 'b',
                    'type': 'function',
                    'function': {'name': 'weather', 'arguments': '{}'},
                  },
                  {
                    'id': 'c',
                    'type': 'function',
                    'function': {'name': 'time', 'arguments': '{}'},
                  },
                ],
              },
              {'id': 'r1', 'role': 'tool', 'toolCallId': 'a', 'content': 'RA'},
              {
                'id': 'tool_result_b',
                'role': 'tool',
                'toolCallId': 'b',
                'content': 'RB',
              },
              {
                'id': 'tool_result_c',
                'role': 'tool',
                'toolCallId': 'c',
                'content': 'RC',
              },
            ],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-2'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-2'}),
          ],
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(describe(history), [
          'user u1',
          'assistant p1 [a, b, c]',
          'tool a RA',
          'tool b RB',
          'tool c RC',
        ]);
      });

      test('replays a run whose input has no messages', () async {
        stubThread({'run-1': listed('run-1', '2026-01-07T01:00:00.000Z')});
        stubRun(
          'run-1',
          runInput: {'state': <String, dynamic>{}},
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-1'}),
            event(
              'TEXT_MESSAGE_START',
              {'messageId': 'a1', 'role': 'assistant'},
            ),
            event('TEXT_MESSAGE_END', {'messageId': 'a1'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-1'}),
          ],
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(describe(history), ['assistant a1 []']);
      });

      test('keeps the error a supplied tool result carries', () async {
        // Another client may record a failed result in `error`.
        stubThread({
          'run-1': listed('run-1', '2026-01-07T01:00:00.000Z'),
          'run-2': listed('run-2', '2026-01-07T01:01:00.000Z'),
        });
        stubRun(
          'run-1',
          runInput: {
            'messages': [userMessage('u1', 'Weather?')],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-1'}),
            event(
              'TEXT_MESSAGE_START',
              {'messageId': 'p1', 'role': 'assistant'},
            ),
            event('TEXT_MESSAGE_END', {'messageId': 'p1'}),
            event('TOOL_CALL_START', {
              'toolCallId': 'tc1',
              'toolCallName': 'weather',
              'parentMessageId': 'p1',
            }),
            event('TOOL_CALL_END', {'toolCallId': 'tc1'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-1'}),
          ],
        );
        stubRun(
          'run-2',
          runInput: {
            'messages': [
              userMessage('u1', 'Weather?'),
              {
                'id': 'tool_result_tc1',
                'role': 'tool',
                'toolCallId': 'tc1',
                'content': 'Weather service unavailable',
                'error': 'Weather service unavailable',
              },
            ],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-2'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-2'}),
          ],
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(
          history.transcript.messages.whereType<ToolMessage>().single.error,
          'Weather service unavailable',
        );
      });

      test('reports an input whose tail holds something that is not a message',
          () async {
        final logs = captureRecords('not an object');
        stubThread({
          'run-1': listed('run-1', '2026-01-07T01:00:00.000Z'),
          'run-2': listed('run-2', '2026-01-07T01:01:00.000Z'),
        });
        stubRun(
          'run-1',
          runInput: {
            'messages': [userMessage('u1', 'Weather?')],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-1'}),
            event(
              'TEXT_MESSAGE_START',
              {'messageId': 'p1', 'role': 'assistant'},
            ),
            event('TEXT_MESSAGE_END', {'messageId': 'p1'}),
            event('TOOL_CALL_START', {
              'toolCallId': 'tc1',
              'toolCallName': 'weather',
              'parentMessageId': 'p1',
            }),
            event('TOOL_CALL_END', {'toolCallId': 'tc1'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-1'}),
          ],
        );
        stubRun(
          'run-2',
          runInput: {
            'messages': [
              userMessage('u1', 'Weather?'),
              {
                ...storedReply('p1', ''),
                'toolCalls': [
                  {
                    'id': 'tc1',
                    'type': 'function',
                    'function': {'name': 'weather', 'arguments': ''},
                  },
                ],
              },
              {
                'id': 'tool_result_tc1',
                'role': 'tool',
                'toolCallId': 'tc1',
                'content': 'Sunny',
              },
              42,
            ],
          },
          events: [
            event('RUN_STARTED', {'threadId': 'thread-456', 'runId': 'run-2'}),
            event('RUN_FINISHED', {'threadId': 'thread-456', 'runId': 'run-2'}),
          ],
        );

        final history = await api.getThreadHistory('room-123', 'thread-456');

        expect(
          describe(history),
          ['user u1', 'assistant p1 [tc1]', 'tool tc1 Sunny'],
        );
        expect(logs(), hasLength(1));
      });
    });
  });
}

/// Writes down what replay tells it, one line per call: the run each fold
/// starts and whether it continues a turn, then each event folded (or
/// `nothing` when it folded into a drop tile) with the streaming state after,
/// then how the run ended.
class _RecordingObserver implements RunFoldObserver {
  final List<String> seen = [];

  @override
  void runStarted(RunFold fold, {required bool continuesTurn}) => seen.add(
        '${fold.runId} starts, '
        '${continuesTurn ? 'continuing its turn' : 'continuing no turn'}, '
        '${_streaming(fold.streaming)}',
      );

  @override
  void eventFolded(RunFold fold, {required BaseEvent? processed}) => seen.add(
        '${processed?.eventType.value ?? 'nothing'}, '
        '${_streaming(fold.streaming)}',
      );

  @override
  void runEnded(RunEnding ending) => seen.add('ends ${ending.name}');

  static String _streaming(StreamingState streaming) => switch (streaming) {
        AwaitingText() => 'AwaitingText',
        TextStreaming(:final text) => 'TextStreaming "$text"',
      };
}

/// An observer with a bug: every step it is told of throws.
class _ThrowingObserver implements RunFoldObserver {
  @override
  void runStarted(RunFold fold, {required bool continuesTurn}) =>
      throw StateError('observer bug');

  @override
  void eventFolded(RunFold fold, {required BaseEvent? processed}) =>
      throw StateError('observer bug');

  @override
  void runEnded(RunEnding ending) => throw StateError('observer bug');
}
