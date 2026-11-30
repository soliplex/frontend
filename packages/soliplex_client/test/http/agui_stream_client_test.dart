import 'dart:async';
import 'dart:convert';

import 'package:ag_ui/ag_ui.dart' hide CancelToken;
import 'package:fake_async/fake_async.dart';
import 'package:mocktail/mocktail.dart';
import 'package:soliplex_client/src/application/decode_outcome.dart';
import 'package:soliplex_client/src/errors/exceptions.dart';
import 'package:soliplex_client/src/http/agui_stream_client.dart';
import 'package:soliplex_client/src/http/http_response.dart';
import 'package:soliplex_client/src/http/http_transport.dart';
import 'package:soliplex_client/src/http/request_timeouts.dart';
import 'package:soliplex_client/src/http/resume_policy.dart';
import 'package:soliplex_client/src/utils/cancel_token.dart';
import 'package:soliplex_client/src/utils/url_builder.dart';
import 'package:soliplex_logging/soliplex_logging.dart';
import 'package:test/test.dart';

import '_constant_random.dart';

class MockHttpTransport extends Mock implements HttpTransport {}

/// Encodes a list of SSE events into a byte stream.
///
/// Each event is a JSON object wrapped in `data: ...\n\n`.
Stream<List<int>> sseByteStream(List<Map<String, dynamic>> events) {
  final buffer = StringBuffer();
  for (final event in events) {
    buffer
      ..writeln('data: ${json.encode(event)}')
      ..writeln();
  }
  return Stream.value(utf8.encode(buffer.toString()));
}

/// Encodes (id, event) pairs into a byte stream with explicit `id:` fields.
Stream<List<int>> sseByteStreamWithIds(
  List<(String, Map<String, dynamic>)> events,
) {
  final buffer = StringBuffer();
  for (final (id, event) in events) {
    buffer
      ..writeln('id: $id')
      ..writeln('data: ${json.encode(event)}')
      ..writeln();
  }
  return Stream.value(utf8.encode(buffer.toString()));
}

/// Emits bytes for [events] with ids, then errors with [error], to
/// simulate a mid-stream connection drop.
Stream<List<int>> sseByteStreamThenError(
  List<(String, Map<String, dynamic>)> events,
  Object error,
) {
  final controller = StreamController<List<int>>();
  Future<void>(() async {
    final buffer = StringBuffer();
    for (final (id, event) in events) {
      buffer
        ..writeln('id: $id')
        ..writeln('data: ${json.encode(event)}')
        ..writeln();
    }
    controller.add(utf8.encode(buffer.toString()));
    // Yield so the parser can process before we inject the error.
    await Future<void>.delayed(Duration.zero);
    controller.addError(error);
    await controller.close();
  });
  return controller.stream;
}

/// Emits [raw] SSE text verbatim, then errors. For bodies the JSON-encoding
/// helpers cannot express, such as an `id:` paired with an empty `data:`.
Stream<List<int>> sseRawThenError(String raw, Object error) {
  final controller = StreamController<List<int>>();
  Future<void>(() async {
    controller.add(utf8.encode(raw));
    // Yield so the parser can process before we inject the error.
    await Future<void>.delayed(Duration.zero);
    controller.addError(error);
    await controller.close();
  });
  return controller.stream;
}

/// Fast policy for unit tests — minimal backoff, no jitter.
const _fastPolicy = ResumePolicy(
  initialBackoff: Duration(milliseconds: 1),
  maxBackoff: Duration(milliseconds: 2),
  jitter: 0,
);

/// Extracts the [BaseEvent]s from a list of [DecodeOutcome]s, dropping
/// [DecodeFailed] entries. Test helper for assertions that only care about
/// the structurally-valid events the run produced.
List<BaseEvent> _decodedOnly(List<DecodeOutcome> outcomes) =>
    outcomes.whereType<DecodedEvent>().map((d) => d.event).toList();

void main() {
  late MockHttpTransport mockTransport;
  late AgUiStreamClient client;

  const baseUrl = 'https://api.test/v1';

  setUpAll(() {
    registerFallbackValue(Uri.parse('https://example.com'));
    registerFallbackValue(CancelToken());
  });

  setUp(() {
    mockTransport = MockHttpTransport();
    client = AgUiStreamClient(
      httpTransport: mockTransport,
      urlBuilder: UrlBuilder(baseUrl),
    );
    when(() => mockTransport.close()).thenReturn(null);
  });

  tearDown(() {
    client.close();
    reset(mockTransport);
  });

  group('AgUiStreamClient', () {
    const endpoint = 'rooms/test-room/agui/thread-1/run-1';
    const input = SimpleRunAgentInput();

    group('runAgent', () {
      test('parses single SSE events into BaseEvents', () async {
        final events = [
          {'type': 'RUN_STARTED', 'threadId': 'thread-1', 'runId': 'run-1'},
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
          {'type': 'RUN_FINISHED', 'threadId': 'thread-1', 'runId': 'run-1'},
        ];

        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(
            statusCode: 200,
            body: sseByteStream(events),
          ),
        );

        final result =
            _decodedOnly(await client.runAgent(endpoint, input).toList());

        expect(result, hasLength(5));
        expect(result[0], isA<RunStartedEvent>());
        expect(result[1], isA<TextMessageStartEvent>());
        expect(result[2], isA<TextMessageContentEvent>());
        expect((result[2] as TextMessageContentEvent).delta, 'Hello');
        expect(result[3], isA<TextMessageEndEvent>());
        expect(result[4], isA<RunFinishedEvent>());
      });

      test('declares the protocol version it speaks', () async {
        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(
            statusCode: 200,
            body: sseByteStream([
              {'type': 'RUN_STARTED', 'threadId': 't', 'runId': 'r'},
              {'type': 'RUN_FINISHED', 'threadId': 't', 'runId': 'r'},
            ]),
          ),
        );

        await client.runAgent(endpoint, input).toList();

        final body = verify(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: captureAny(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).captured.single as Map<String, dynamic>;
        expect(body['protocolVersion'], '1.0');
      });

      test('parses batched SSE events (JSON array)', () async {
        final batch = [
          {'type': 'RUN_STARTED', 'threadId': 'thread-1', 'runId': 'run-1'},
          {'type': 'RUN_FINISHED', 'threadId': 'thread-1', 'runId': 'run-1'},
        ];

        // Encode the array as a single SSE data line.
        final sseBody = StringBuffer()
          ..writeln('data: ${json.encode(batch)}')
          ..writeln();

        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(
            statusCode: 200,
            body: Stream.value(utf8.encode(sseBody.toString())),
          ),
        );

        final result =
            _decodedOnly(await client.runAgent(endpoint, input).toList());

        expect(result, hasLength(2));
        expect(result[0], isA<RunStartedEvent>());
        expect(result[1], isA<RunFinishedEvent>());
      });

      test('skips SSE messages with empty data', () async {
        // Build a stream with one empty-data message and one real event.
        final sseBody = StringBuffer()
          ..writeln('data: ')
          ..writeln()
          ..writeln(
            'data: ${json.encode({
                  'type': 'RUN_STARTED',
                  'threadId': 't-1',
                  'runId': 'r-1',
                })}',
          )
          ..writeln();

        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(
            statusCode: 200,
            body: Stream.value(utf8.encode(sseBody.toString())),
          ),
        );

        final result =
            _decodedOnly(await client.runAgent(endpoint, input).toList());

        expect(result, hasLength(1));
        expect(result[0], isA<RunStartedEvent>());
      });
    });

    group('error handling', () {
      test('propagates AuthException from transport on 401', () async {
        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenThrow(
          const AuthException(message: 'Unauthorized', statusCode: 401),
        );

        expect(
          () => client.runAgent(endpoint, input).toList(),
          throwsA(isA<AuthException>()),
        );
      });

      test('propagates PermissionDeniedException from transport on 403',
          () async {
        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenThrow(
          const PermissionDeniedException(
            message: 'Forbidden',
            statusCode: 403,
          ),
        );

        expect(
          () => client.runAgent(endpoint, input).toList(),
          throwsA(isA<PermissionDeniedException>()),
        );
      });

      test('propagates ApiException from transport on 500', () async {
        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenThrow(
          const ApiException(message: 'Internal Server Error', statusCode: 500),
        );

        expect(
          () => client.runAgent(endpoint, input).toList(),
          throwsA(
            isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500),
          ),
        );
      });

      test('yields DecodeFailed for unknown event types', () async {
        final events = [
          {'type': 'RUN_STARTED', 'threadId': 't-1', 'runId': 'r-1'},
          {'type': 'TOTALLY_UNKNOWN_EVENT', 'foo': 'bar'},
          {'type': 'RUN_FINISHED', 'threadId': 't-1', 'runId': 'r-1'},
        ];

        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(
            statusCode: 200,
            body: sseByteStream(events),
          ),
        );

        final result = await client.runAgent(endpoint, input).toList();

        expect(result, hasLength(3));
        expect(result[0], isA<DecodedEvent>());
        expect((result[0] as DecodedEvent).event, isA<RunStartedEvent>());
        expect(result[1], isA<DecodeFailed>());
        expect((result[1] as DecodeFailed).rawData, equals(events[1]));
        expect(result[2], isA<DecodedEvent>());
        expect((result[2] as DecodedEvent).event, isA<RunFinishedEvent>());
      });

      test('yields DecodeFailed for malformed JSON', () async {
        final sseBody = StringBuffer()
          ..writeln('data: not valid json at all')
          ..writeln()
          ..writeln(
            'data: ${json.encode({
                  'type': 'RUN_STARTED',
                  'threadId': 't-1',
                  'runId': 'r-1',
                })}',
          )
          ..writeln();

        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(
            statusCode: 200,
            body: Stream.value(utf8.encode(sseBody.toString())),
          ),
        );

        final result = await client.runAgent(endpoint, input).toList();

        expect(result, hasLength(2));
        expect(result[0], isA<DecodeFailed>());
        // Top-level JSON parse failure carries the raw String as rawData.
        expect(
          (result[0] as DecodeFailed).rawData,
          equals('not valid json at all'),
        );
        expect(result[1], isA<DecodedEvent>());
        expect((result[1] as DecodedEvent).event, isA<RunStartedEvent>());
      });

      test('yields DecodeFailed for a body that ends mid-event', () async {
        // A body closing cleanly part-way through an event: the parser flushes
        // the buffered `data:` at end-of-stream, so the truncated payload
        // surfaces as a drop tile. It must not be discarded silently — a clean
        // close leaves no stream error, so no resume is attempted, making this
        // the only signal that the backend sent something that was lost.
        final truncated = StringBuffer()
          ..writeln(
            'data: ${json.encode({
                  'type': 'RUN_STARTED',
                  'threadId': 't-1',
                  'runId': 'r-1',
                })}',
          )
          ..writeln()
          // No trailing blank line: this event is never terminated.
          ..write('data: {"type":"TEXT_MESSAGE_CON');

        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(
            statusCode: 200,
            body: Stream.value(utf8.encode(truncated.toString())),
          ),
        );

        final result = await client.runAgent(endpoint, input).toList();

        expect(result, hasLength(2));
        expect(result[0], isA<DecodedEvent>());
        expect((result[0] as DecodedEvent).event, isA<RunStartedEvent>());
        expect(result[1], isA<DecodeFailed>());
        expect(
          (result[1] as DecodeFailed).rawData,
          equals('{"type":"TEXT_MESSAGE_CON'),
        );
      });

      test(
        'mixed batch yields DecodeFailed per undecodable item',
        () async {
          final batch = [
            {'type': 'RUN_STARTED', 'threadId': 't-1', 'runId': 'r-1'},
            {'type': 'TOTALLY_UNKNOWN_EVENT', 'a': 1},
            'not even an object',
            {'type': 'RUN_FINISHED', 'threadId': 't-1', 'runId': 'r-1'},
          ];
          final sseBody = StringBuffer()
            ..writeln('data: ${json.encode(batch)}')
            ..writeln();

          when(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer(
            (_) async => StreamedHttpResponse(
              statusCode: 200,
              body: Stream.value(utf8.encode(sseBody.toString())),
            ),
          );

          final result = await client.runAgent(endpoint, input).toList();

          expect(result, hasLength(4));
          expect(result.whereType<DecodeFailed>(), hasLength(2));
          expect(result.whereType<DecodedEvent>(), hasLength(2));
        },
      );

      test(
        'top-level `data: null` yields DecodeFailed(rawData: null), '
        'no reconnect',
        () async {
          // Pre-fix this hit `jsonData as Object` which throws TypeError;
          // the outer SSE catch routed the throw as a stream error and
          // triggered a reconnect attempt. The contract is "decode
          // failure → drop tile carrier", not "decode failure → reconnect".
          final sseBody = StringBuffer()
            ..writeln('data: null')
            ..writeln()
            ..writeln(
              'data: ${json.encode({
                    'type': 'RUN_STARTED',
                    'threadId': 't-1',
                    'runId': 'r-1',
                  })}',
            )
            ..writeln();

          when(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer(
            (_) async => StreamedHttpResponse(
              statusCode: 200,
              body: Stream.value(utf8.encode(sseBody.toString())),
            ),
          );

          final result = await client.runAgent(endpoint, input).toList();

          expect(result, hasLength(2));
          expect(result[0], isA<DecodeFailed>());
          expect((result[0] as DecodeFailed).rawData, isNull);
          expect(result[1], isA<DecodedEvent>());
          expect((result[1] as DecodedEvent).event, isA<RunStartedEvent>());
        },
      );

      test('null item inside a batch yields per-item DecodeFailed', () async {
        // Pre-fix this hit `item as Object` for the null item, which
        // throws and aborts the surrounding batch via the outer SSE
        // catch. Each non-Map item must produce its own DecodeFailed
        // so surrounding valid items still surface.
        final batch = <dynamic>[
          null,
          {'type': 'RUN_STARTED', 'threadId': 't-1', 'runId': 'r-1'},
        ];
        final sseBody = StringBuffer()
          ..writeln('data: ${json.encode(batch)}')
          ..writeln();

        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(
            statusCode: 200,
            body: Stream.value(utf8.encode(sseBody.toString())),
          ),
        );

        final result = await client.runAgent(endpoint, input).toList();

        expect(result, hasLength(2));
        expect(result[0], isA<DecodeFailed>());
        expect((result[0] as DecodeFailed).rawData, isNull);
        expect(result[1], isA<DecodedEvent>());
        expect((result[1] as DecodedEvent).event, isA<RunStartedEvent>());
      });

      test('propagates CancelledException from transport', () async {
        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenThrow(const CancelledException());

        expect(
          () => client.runAgent(endpoint, input).toList(),
          throwsA(isA<CancelledException>()),
        );
      });
    });

    group('resume', () {
      test('resumes after mid-stream drop using Last-Event-ID', () async {
        // Reconnect lifecycle flows through the `onReconnectStatus`
        // callback — never as synthetic events on the `BaseEvent`
        // stream.
        final statuses = <ReconnectStatus>[];
        final resumeClient = AgUiStreamClient(
          httpTransport: mockTransport,
          urlBuilder: UrlBuilder(baseUrl),
          resumePolicy: _fastPolicy,
        );
        addTearDown(resumeClient.close);

        // First call: 2 events with ids, then a connection drop.
        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(
            statusCode: 200,
            body: sseByteStreamThenError(
              [
                (
                  'run-1:0',
                  {
                    'type': 'RUN_STARTED',
                    'threadId': 't-1',
                    'runId': 'run-1',
                  },
                ),
                (
                  'run-1:1',
                  {
                    'type': 'TEXT_MESSAGE_START',
                    'messageId': 'm-1',
                    'role': 'assistant',
                  },
                ),
              ],
              const NetworkException(message: 'connection reset'),
            ),
          ),
        );

        final outcomes = <DecodeOutcome>[];
        final run = resumeClient.runAgent(
          endpoint,
          input,
          onReconnectStatus: statuses.add,
        );
        final iterator = StreamIterator<DecodeOutcome>(run);

        // Drain the first two real events. Then re-stub the transport
        // for the resume request before consuming further.
        await iterator.moveNext();
        outcomes.add(iterator.current);
        await iterator.moveNext();
        outcomes.add(iterator.current);

        // Swap the stub to return events 2..3 + RUN_FINISHED.
        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(
            statusCode: 200,
            body: sseByteStreamWithIds([
              (
                'run-1:2',
                {
                  'type': 'TEXT_MESSAGE_CONTENT',
                  'messageId': 'm-1',
                  'delta': 'hi',
                },
              ),
              (
                'run-1:3',
                {'type': 'TEXT_MESSAGE_END', 'messageId': 'm-1'},
              ),
              (
                'run-1:4',
                {
                  'type': 'RUN_FINISHED',
                  'threadId': 't-1',
                  'runId': 'run-1',
                },
              ),
            ]),
          ),
        );

        while (await iterator.moveNext()) {
          outcomes.add(iterator.current);
        }
        final events = _decodedOnly(outcomes);

        // Verify second call included Last-Event-ID.
        final captured = verify(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: captureAny(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).captured;
        expect(captured, hasLength(2));
        final firstHeaders = captured[0] as Map<String, String>;
        final secondHeaders = captured[1] as Map<String, String>;
        expect(firstHeaders.containsKey('Last-Event-ID'), isFalse);
        expect(secondHeaders['Last-Event-ID'], 'run-1:1');

        // Reconnect lifecycle on the callback, in order.
        expect(statuses, hasLength(2));
        expect(statuses[0], isA<Reconnecting>());
        expect((statuses[0] as Reconnecting).attempt, 1);
        expect((statuses[0] as Reconnecting).lastEventId, 'run-1:1');
        expect(statuses[1], isA<Reconnected>());
        expect((statuses[1] as Reconnected).attempt, 1);

        // No CustomEvents leaked into the BaseEvent stream.
        expect(events.whereType<CustomEvent>(), isEmpty);

        // Run events delivered end-to-end.
        expect(events.whereType<RunStartedEvent>(), hasLength(1));
        expect(events.whereType<TextMessageContentEvent>(), hasLength(1));
        expect(events.whereType<RunFinishedEvent>(), hasLength(1));
      });

      test(
        'multi-resume: cursor preserved across two consecutive drops',
        () async {
          // Two consecutive drops → Reconnecting × 2, Reconnected × 1.
          // Resume #1 fails at the transport layer (no body events
          // yielded → no Reconnected fires); resume #2 succeeds and
          // fires Reconnected once.
          final statuses = <ReconnectStatus>[];
          final resumeClient = AgUiStreamClient(
            httpTransport: mockTransport,
            urlBuilder: UrlBuilder(baseUrl),
            resumePolicy: _fastPolicy,
          );
          addTearDown(resumeClient.close);

          var callCount = 0;
          when(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer((_) async {
            callCount++;
            if (callCount == 1) {
              // Initial: yield :0 with id, then drop.
              return StreamedHttpResponse(
                statusCode: 200,
                body: sseByteStreamThenError(
                  [
                    (
                      'run-1:0',
                      {
                        'type': 'RUN_STARTED',
                        'threadId': 't-1',
                        'runId': 'run-1',
                      },
                    ),
                  ],
                  const NetworkException(message: 'drop 1'),
                ),
              );
            }
            if (callCount == 2) {
              // Resume #1: transport rejects connection — no body
              // events ever flow, so no Reconnected fires.
              throw const NetworkException(message: 'drop 2');
            }
            // Resume #2: yield finish.
            return StreamedHttpResponse(
              statusCode: 200,
              body: sseByteStreamWithIds([
                (
                  'run-1:1',
                  {
                    'type': 'RUN_FINISHED',
                    'threadId': 't-1',
                    'runId': 'run-1',
                  },
                ),
              ]),
            );
          });

          final events = _decodedOnly(
            await resumeClient
                .runAgent(
                  endpoint,
                  input,
                  onReconnectStatus: statuses.add,
                )
                .toList(),
          );

          expect(callCount, 3);

          final captured = verify(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: captureAny(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).captured;
          expect(captured, hasLength(3));
          final h1 = captured[0] as Map<String, String>;
          final h2 = captured[1] as Map<String, String>;
          final h3 = captured[2] as Map<String, String>;
          expect(h1.containsKey('Last-Event-ID'), isFalse);
          // Both resumes carry the cursor from the only event yielded
          // so far. Resume #1 didn't yield, so the cursor stays at :0.
          expect(h2['Last-Event-ID'], 'run-1:0');
          expect(h3['Last-Event-ID'], 'run-1:0');

          // Reconnecting × 2, Reconnected × 1.
          expect(statuses.whereType<Reconnecting>(), hasLength(2));
          expect(statuses.whereType<Reconnected>(), hasLength(1));
          expect(statuses.whereType<ReconnectFailed>(), isEmpty);
          expect(statuses.first, isA<Reconnecting>());
          expect((statuses[0] as Reconnecting).attempt, 1);
          expect((statuses[1] as Reconnecting).attempt, 2);
          expect(statuses.last, isA<Reconnected>());
          expect((statuses.last as Reconnected).attempt, 2);

          expect(events.whereType<RunFinishedEvent>(), hasLength(1));
        },
      );

      test(
        'retry-budget exhausted: throws NetworkException with marker prefix',
        () async {
          // `streamResumeFailedPrefix` must be the exact prefix of the
          // thrown `NetworkException` message on retry exhaustion.
          final statuses = <ReconnectStatus>[];
          final resumeClient = AgUiStreamClient(
            httpTransport: mockTransport,
            urlBuilder: UrlBuilder(baseUrl),
            resumePolicy: const ResumePolicy(
              maxAttempts: 2,
              initialBackoff: Duration(milliseconds: 1),
              maxBackoff: Duration(milliseconds: 1),
              jitter: 0,
            ),
          );
          addTearDown(resumeClient.close);

          var callCount = 0;
          when(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer((_) async {
            callCount++;
            if (callCount == 1) {
              return StreamedHttpResponse(
                statusCode: 200,
                body: sseByteStreamThenError(
                  [
                    (
                      'run-2:0',
                      {
                        'type': 'RUN_STARTED',
                        'threadId': 't-1',
                        'runId': 'run-2',
                      },
                    ),
                  ],
                  const NetworkException(message: 'drop 1'),
                ),
              );
            }
            throw NetworkException(message: 'drop $callCount');
          });

          await expectLater(
            resumeClient
                .runAgent(
                  endpoint,
                  input,
                  onReconnectStatus: statuses.add,
                )
                .toList(),
            throwsA(
              isA<NetworkException>().having(
                (e) => e.message,
                'message',
                startsWith(streamResumeFailedPrefix),
              ),
            ),
          );

          // Reconnecting × 2, then ReconnectFailed × 1.
          expect(statuses.whereType<Reconnecting>(), hasLength(2));
          expect(statuses.whereType<ReconnectFailed>(), hasLength(1));
          expect(statuses.last, isA<ReconnectFailed>());
          expect((statuses.last as ReconnectFailed).attempt, 2);
          expect(callCount, 3); // initial + 2 retries
        },
      );

      test(
        'retry exhaustion throws StreamResumeFailed; per-item DecodeFailed '
        'is yielded inline before the throw',
        () async {
          final resumeClient = AgUiStreamClient(
            httpTransport: mockTransport,
            urlBuilder: UrlBuilder(baseUrl),
            resumePolicy: const ResumePolicy(
              maxAttempts: 1,
              initialBackoff: Duration(milliseconds: 1),
              maxBackoff: Duration(milliseconds: 1),
              jitter: 0,
            ),
          );
          addTearDown(resumeClient.close);

          // Initial: yield a batch with 2 undecodable items + one good
          // event with id, then drop.
          final batch = [
            {'type': 'RUN_STARTED', 'threadId': 't-1', 'runId': 'run-3'},
            {'type': 'TOTALLY_UNKNOWN_EVENT', 'a': 1},
            'plain string in batch',
          ];
          final initialBytes = StreamController<List<int>>();
          unawaited(
            Future<void>(() async {
              final buf = StringBuffer()
                ..writeln('id: run-3:0')
                ..writeln('data: ${json.encode(batch)}')
                ..writeln();
              initialBytes.add(utf8.encode(buf.toString()));
              await Future<void>.delayed(Duration.zero);
              initialBytes.addError(const NetworkException(message: 'drop'));
              await initialBytes.close();
            }),
          );

          var callCount = 0;
          when(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer((_) async {
            callCount++;
            if (callCount == 1) {
              return StreamedHttpResponse(
                statusCode: 200,
                body: initialBytes.stream,
              );
            }
            // Resume attempt fails terminally.
            throw const NetworkException(message: 'drop again');
          });

          // Drain through the iterator so we can collect the
          // pre-failure outcomes before the resume exhausts.
          final outcomes = <DecodeOutcome>[];
          await expectLater(
            () async {
              await for (final outcome
                  in resumeClient.runAgent(endpoint, input)) {
                outcomes.add(outcome);
              }
            }(),
            throwsA(
              isA<StreamResumeFailedException>().having(
                (e) => e.message,
                'message',
                startsWith(streamResumeFailedPrefix),
              ),
            ),
          );

          expect(outcomes.whereType<DecodeFailed>(), hasLength(2));
          expect(outcomes.whereType<DecodedEvent>(), hasLength(1));
        },
      );

      test(
        'no-cursor mid-flight drop rethrows raw error without marker',
        () async {
          // When the stream errors before any id has been seen, no
          // resume is possible — so the failure must surface as the
          // original exception, not be re-labelled as a resume failure
          // (which would mislead consumers into showing reconnect copy
          // for a connection that never reconnected).
          final resumeClient = AgUiStreamClient(
            httpTransport: mockTransport,
            urlBuilder: UrlBuilder(baseUrl),
            resumePolicy: _fastPolicy,
          );
          addTearDown(resumeClient.close);

          // Yield one event WITHOUT an id, then drop.
          final controller = StreamController<List<int>>();
          unawaited(
            Future<void>(() async {
              final buf = StringBuffer()
                ..writeln(
                  'data: ${json.encode({
                        'type': 'RUN_STARTED',
                        'threadId': 't-1',
                        'runId': 'r-1',
                      })}',
                )
                ..writeln();
              controller.add(utf8.encode(buf.toString()));
              await Future<void>.delayed(Duration.zero);
              controller.addError(const NetworkException(message: 'mid drop'));
              await controller.close();
            }),
          );

          when(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer(
            (_) async => StreamedHttpResponse(
              statusCode: 200,
              body: controller.stream,
            ),
          );

          await expectLater(
            resumeClient.runAgent(endpoint, input).toList(),
            throwsA(
              isA<NetworkException>().having(
                (e) => e.message,
                'message',
                allOf(
                  equals('mid drop'),
                  isNot(startsWith(streamResumeFailedPrefix)),
                ),
              ),
            ),
          );
          // No retry attempt was made — there was no cursor.
          verify(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).called(1);
        },
      );

      test(
        'a mid-stream parse failure is retried and keeps the parser detail',
        () async {
          // A FormatException out of the parser is not classified apart from a
          // network drop: the same exception is raised both by the per-event
          // `data:` cap and by a response that closes cleanly mid-multi-byte
          // character, and the latter is recoverable by resume. So it retries,
          // and the parser's message must survive into the final error so an
          // oversized event is still diagnosable.
          final resumeClient = AgUiStreamClient(
            httpTransport: mockTransport,
            urlBuilder: UrlBuilder(baseUrl),
            resumePolicy: _fastPolicy,
          );
          addTearDown(resumeClient.close);

          Stream<List<int>> parseFailingBody() async* {
            // An id is emitted first, so a cursor exists and the resume path
            // is eligible. Every attempt fails the same way.
            yield utf8.encode(
              'id: e1\ndata: ${json.encode({
                    'type': 'RUN_STARTED',
                    'threadId': 't-1',
                    'runId': 'r-1',
                  })}\n\n',
            );
            throw const FormatException(
              'SSE data field exceeds 8388608-code-unit limit',
            );
          }

          when(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer(
            (_) async => StreamedHttpResponse(
              statusCode: 200,
              body: parseFailingBody(),
            ),
          );

          await expectLater(
            resumeClient.runAgent(endpoint, input).toList(),
            throwsA(
              isA<StreamResumeFailedException>()
                  .having(
                    (e) => e.message,
                    'message',
                    allOf(
                      startsWith(streamResumeFailedPrefix),
                      // The cap and its overage stay visible for diagnosis.
                      contains('8388608-code-unit limit'),
                    ),
                  )
                  .having(
                    (e) => e.originalError,
                    'originalError',
                    isA<FormatException>(),
                  ),
            ),
          );

          // The initial attempt plus the full resume budget.
          verify(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).called(_fastPolicy.maxAttempts + 1);
        },
      );

      test(
        'a resume that advances the cursor without decoding anything earns '
        'a fresh budget',
        () async {
          // The budget is keyed to the resume cursor, not to decodable
          // output. A message carrying an `id:` with an empty `data:` moves
          // the cursor while yielding no outcome, so the drop after it is a
          // new failure point and earns a full budget. Only an attempt that
          // ends on the cursor it started from is treated as permanent.
          final resumeClient = AgUiStreamClient(
            httpTransport: mockTransport,
            urlBuilder: UrlBuilder(baseUrl),
            resumePolicy: _fastPolicy,
          );
          addTearDown(resumeClient.close);

          var callCount = 0;
          when(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer((_) async {
            callCount++;
            if (callCount == 1) {
              return StreamedHttpResponse(
                statusCode: 200,
                body: sseByteStreamThenError(
                  [
                    (
                      'e1',
                      {
                        'type': 'RUN_STARTED',
                        'threadId': 't-1',
                        'runId': 'r-1',
                      },
                    ),
                  ],
                  const NetworkException(message: 'drop at e1'),
                ),
              );
            }
            if (callCount == 2) {
              // Cursor e1 → e2 with nothing decodable in between.
              return StreamedHttpResponse(
                statusCode: 200,
                body: sseRawThenError(
                  'id: e2\ndata:\n\n',
                  const NetworkException(message: 'drop at e2'),
                ),
              );
            }
            // Emits no id, so the cursor stays at e2 from here on and the
            // budget counts down to exhaustion.
            return StreamedHttpResponse(
              statusCode: 200,
              body: sseByteStreamThenError(
                const [],
                const NetworkException(message: 'stuck at e2'),
              ),
            );
          });

          await expectLater(
            resumeClient.runAgent(endpoint, input).toList(),
            throwsA(isA<StreamResumeFailedException>()),
          );

          // The initial attempt, the cursor-advancing resume that reset the
          // budget, then the full budget spent at a cursor that never moves.
          verify(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).called(_fastPolicy.maxAttempts + 2);
        },
      );

      test(
        'initial-connect failure rethrows raw NetworkException without marker',
        () async {
          // The marker prefix is reserved for resume-attempt failures.
          // An initial POST that fails must surface the original
          // exception unchanged so callers can react accordingly.
          final resumeClient = AgUiStreamClient(
            httpTransport: mockTransport,
            urlBuilder: UrlBuilder(baseUrl),
            resumePolicy: _fastPolicy,
          );
          addTearDown(resumeClient.close);

          when(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenThrow(const NetworkException(message: 'connect refused'));

          await expectLater(
            resumeClient.runAgent(endpoint, input).toList(),
            throwsA(
              isA<NetworkException>().having(
                (e) => e.message,
                'message',
                isNot(startsWith(streamResumeFailedPrefix)),
              ),
            ),
          );
          verify(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).called(1);
        },
      );

      test(
        'auth error during resume → ReconnectFailed + NetworkException',
        () async {
          final statuses = <ReconnectStatus>[];
          final resumeClient = AgUiStreamClient(
            httpTransport: mockTransport,
            urlBuilder: UrlBuilder(baseUrl),
            resumePolicy: _fastPolicy,
          );
          addTearDown(resumeClient.close);

          var callCount = 0;
          when(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer((_) async {
            callCount++;
            if (callCount == 1) {
              return StreamedHttpResponse(
                statusCode: 200,
                body: sseByteStreamThenError(
                  [
                    (
                      'run-3:0',
                      {
                        'type': 'RUN_STARTED',
                        'threadId': 't-1',
                        'runId': 'run-3',
                      },
                    ),
                  ],
                  const NetworkException(message: 'drop'),
                ),
              );
            }
            throw const AuthException(message: 'Unauthorized', statusCode: 401);
          });

          await expectLater(
            resumeClient
                .runAgent(
                  endpoint,
                  input,
                  onReconnectStatus: statuses.add,
                )
                .toList(),
            throwsA(
              isA<NetworkException>().having(
                (e) => e.message,
                'message',
                startsWith(streamResumeFailedPrefix),
              ),
            ),
          );

          expect(statuses.whereType<Reconnecting>(), hasLength(1));
          expect(statuses.whereType<ReconnectFailed>(), hasLength(1));
        },
      );
    });

    group('followRun', () {
      String dataFrame(String id, Map<String, dynamic> event) =>
          'id: $id\ndata: ${json.encode(event)}\n\n';

      const runStarted = {
        'type': 'RUN_STARTED',
        'threadId': 'thread-1',
        'runId': 'run-1',
      };

      void stubBody(Stream<List<int>> body) {
        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(statusCode: 200, body: body),
        );
      }

      test(
          "opens the run's stream from its first stored event and sends no "
          'input', () async {
        stubBody(
          sseByteStreamWithIds([
            ('run-1:0', runStarted),
            (
              'run-1:1',
              {
                'type': 'RUN_FINISHED',
                'threadId': 'thread-1',
                'runId': 'run-1',
              },
            ),
          ]),
        );

        final events =
            _decodedOnly(await client.followRun(endpoint, 'run-1').toList());

        expect(events.first, isA<RunStartedEvent>());
        expect(events.last, isA<RunFinishedEvent>());
        final request = verify(
          () => mockTransport.requestStream(
            captureAny(),
            captureAny(),
            headers: captureAny(named: 'headers'),
            body: captureAny(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).captured;
        expect(request[0], 'POST');
        expect(request[1], Uri.parse('$baseUrl/$endpoint'));
        final headers = request[2] as Map<String, String>;
        expect(headers['Last-Event-ID'], 'run-1:-1');
        expect(request[3], isNull);
      });

      test(
          'a first request that fails throws its own error and is not retried '
          'as a resume', () async {
        final statuses = <ReconnectStatus>[];
        final following = AgUiStreamClient(
          httpTransport: mockTransport,
          urlBuilder: UrlBuilder(baseUrl),
          resumePolicy: _fastPolicy,
        );
        addTearDown(following.close);
        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenThrow(const NetworkException(message: 'connection refused'));

        await expectLater(
          following
              .followRun(endpoint, 'run-1', onReconnectStatus: statuses.add)
              .toList(),
          throwsA(
            isA<NetworkException>().having(
              (e) => e.message,
              'message',
              'connection refused',
            ),
          ),
        );
        expect(statuses, isEmpty);
      });

      test('a follow that drops before any event resumes from the first event',
          () async {
        final following = AgUiStreamClient(
          httpTransport: mockTransport,
          urlBuilder: UrlBuilder(baseUrl),
          resumePolicy: _fastPolicy,
        );
        addTearDown(following.close);
        final cursors = <String?>[];
        var attempt = 0;
        when(
          () => mockTransport.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((invocation) async {
          final headers =
              invocation.namedArguments[#headers] as Map<String, String>;
          cursors.add(headers['Last-Event-ID']);
          attempt++;
          return StreamedHttpResponse(
            statusCode: 200,
            body: attempt == 1
                ? Stream<List<int>>.error(
                    const NetworkException(message: 'connection reset'),
                  )
                : sseByteStreamWithIds([
                    ('run-1:0', runStarted),
                    (
                      'run-1:1',
                      {
                        'type': 'RUN_FINISHED',
                        'threadId': 'thread-1',
                        'runId': 'run-1',
                      },
                    ),
                  ]),
          );
        });

        final events =
            _decodedOnly(await following.followRun(endpoint, 'run-1').toList());

        expect(cursors, ['run-1:-1', 'run-1:-1']);
        expect(events.first, isA<RunStartedEvent>());
        expect(events.last, isA<RunFinishedEvent>());
      });

      test(
          'ends without an error once no event has arrived for the HTTP '
          'timeout, counting events and not keepalives, and logs why',
          () async {
        final sink = MemorySink();
        LogManager.instance.addSink(sink);
        addTearDown(() => LogManager.instance.removeSink(sink));
        var done = false;
        Object? error;
        final outcomes = <DecodeOutcome>[];
        fakeAsync((async) {
          final body = StreamController<List<int>>();
          addTearDown(() => unawaited(body.close()));
          stubBody(body.stream);
          final keepalives = Timer.periodic(
            const Duration(seconds: 15),
            (_) => body.add(utf8.encode(': keepalive\n\n')),
          );
          addTearDown(keepalives.cancel);
          client.followRun(endpoint, 'run-1').listen(
                outcomes.add,
                onError: (Object e) => error = e,
                onDone: () => done = true,
              );

          body.add(utf8.encode(dataFrame('run-1:0', runStarted)));
          async.elapse(const Duration(minutes: 5));
          body.add(
            utf8.encode(
              dataFrame('run-1:1', {
                'type': 'TEXT_MESSAGE_START',
                'messageId': 'm-1',
                'role': 'assistant',
              }),
            ),
          );
          async.elapse(defaultHttpTimeout - const Duration(seconds: 1));
          expect(
            body.hasListener,
            isTrue,
            reason: 'an event restarts the bound',
          );

          async.elapse(const Duration(seconds: 2));
          expect(
            body.hasListener,
            isFalse,
            reason: 'the connection is released',
          );
        });
        // Cancelling the test's body controller completes in the root zone,
        // so the end of the stream is delivered once the fake clock is gone.
        await pumpEventQueue();
        expect(done, isTrue);
        expect(error, isNull);
        expect(_decodedOnly(outcomes), hasLength(2));
        final records =
            sink.records.where((r) => r.message.contains('no event')).toList();
        expect(records, hasLength(1));
        expect(records.single.level, LogLevel.warning);
        expect(records.single.attributes['lastEventId'], 'run-1:1');
      });
    });

    group('runAgent idle', () {
      test('a run this client started keeps its connection through silence',
          () {
        fakeAsync((async) {
          final body = StreamController<List<int>>();
          addTearDown(() => unawaited(body.close()));
          when(
            () => mockTransport.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer(
            (_) async =>
                StreamedHttpResponse(statusCode: 200, body: body.stream),
          );
          client.runAgent(endpoint, input).listen((_) {});

          async.elapse(defaultHttpTimeout * 2);

          expect(body.hasListener, isTrue);
        });
      });
    });

    group('raceBackoff (cancel-aware backoff)', () {
      test('returns normally when delay elapses without cancellation', () {
        fakeAsync((async) {
          final token = CancelToken();
          var completed = false;
          unawaited(
            AgUiStreamClient.raceBackoff(const Duration(seconds: 1), token)
                .then((_) => completed = true),
          );

          async.elapse(const Duration(milliseconds: 999));
          expect(completed, isFalse);
          async.elapse(const Duration(milliseconds: 2));
          expect(completed, isTrue);
        });
      });

      test('throws CancelledException promptly when cancelled mid-delay',
          () async {
        final token = CancelToken();
        final stopwatch = Stopwatch()..start();
        // Cancel after 10ms while a 5-second backoff is in progress.
        Future<void>.delayed(
          const Duration(milliseconds: 10),
          () => token.cancel('user cancel'),
        );

        await expectLater(
          AgUiStreamClient.raceBackoff(const Duration(seconds: 5), token),
          throwsA(isA<CancelledException>()),
        );
        // The cancel-aware race must resolve well before the full
        // backoff. Generous 1-second cap protects against CI jitter
        // while still proving we didn't sit on the 5-second delay.
        expect(stopwatch.elapsedMilliseconds, lessThan(1000));
      });

      test('without a token, just delays', () {
        fakeAsync((async) {
          var completed = false;
          unawaited(
            AgUiStreamClient.raceBackoff(const Duration(seconds: 1), null)
                .then((_) => completed = true),
          );
          async.elapse(const Duration(milliseconds: 1001));
          expect(completed, isTrue);
        });
      });

      test('backoff respects maxBackoff under worst-case +jitter', () {
        // Pins the `backoffFor` contract: the post-jitter result must
        // not exceed `maxBackoff`. `backoffFor` is pure math (returns
        // a `Duration` without sleeping), so values are kept small
        // for readability — the contract holds regardless of magnitude.
        final policy = ResumePolicy(
          initialBackoff: const Duration(milliseconds: 10),
          maxBackoff: const Duration(milliseconds: 100),
          jitter: 0.5,
          random: ConstantRandom(0.999),
        );
        // attempt 5: raw = 10 * 2^4 = 160 ms → cap to 100 ms.
        // jitterFactor ≈ 1.499 applied to the 100 ms cap → re-clamped
        // back to 100 ms by the post-jitter clamp.
        expect(
          policy.backoffFor(5),
          const Duration(milliseconds: 100),
        );
        // Higher attempts: ramp keeps growing; cap holds.
        expect(
          policy.backoffFor(10),
          const Duration(milliseconds: 100),
        );
      });

      test('cancel cancels the underlying delay Timer', () {
        // Pins that cancel actually stops the delay Timer instead of
        // leaving it to expire on its own — verified via
        // `FakeAsync.pendingTimers`. At high cap durations and
        // frequent cancels, a leaked timer per cancel would
        // accumulate in the event loop.
        fakeAsync((async) {
          final token = CancelToken();
          unawaited(
            AgUiStreamClient.raceBackoff(const Duration(seconds: 5), token)
                .catchError((_) {}),
          );
          // Microtasks drain so the Timer is registered.
          async.elapse(Duration.zero);
          expect(async.pendingTimers, hasLength(1));

          token.cancel('user');
          // Drain microtasks so the cancel handler runs and cancels
          // the timer; we don't elapse the full 5 s.
          async.elapse(Duration.zero);
          expect(
            async.pendingTimers,
            isEmpty,
            reason: 'cancel must cancel the underlying delay Timer',
          );
        });
      });
    });
  });
}
