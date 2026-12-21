import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:soliplex_client/soliplex_client.dart' hide CancelToken;
import 'package:soliplex_client/src/utils/cancel_token.dart';
import 'package:test/test.dart';

class MockHttpClient extends Mock implements http.Client {}

class FakeBaseRequest extends Fake implements http.BaseRequest {}

void main() {
  setUpAll(() {
    registerFallbackValue(FakeBaseRequest());
  });

  group('DartHttpClient', () {
    late MockHttpClient mockClient;
    late DartHttpClient client;

    setUp(() {
      mockClient = MockHttpClient();
      client = DartHttpClient(client: mockClient);
    });

    tearDown(() {
      client.close();
    });

    group('request', () {
      test('performs GET request and returns response', () async {
        final responseBody = utf8.encode('{"data": "test"}');
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: responseBody,
          headers: {'content-type': 'application/json'},
        );

        when(
          () => mockClient.send(any()),
        ).thenAnswer((_) async => streamedResponse);

        final response = await client.request(
          'GET',
          Uri.parse('https://example.com/api'),
        );

        expect(response.statusCode, equals(200));
        expect(response.body, equals('{"data": "test"}'));
        expect(response.contentType, equals('application/json'));
      });

      test('performs POST request with JSON body', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 201,
          body: [],
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        await client.request(
          'POST',
          Uri.parse('https://example.com/api'),
          body: {'key': 'value'},
        );

        expect(capturedRequest?.method, equals('POST'));
        expect(capturedRequest?.body, equals('{"key":"value"}'));
        expect(
          capturedRequest?.headers['content-type'],
          contains('application/json'),
        );
      });

      test('performs POST request with string body', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: [],
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        await client.request(
          'POST',
          Uri.parse('https://example.com/api'),
          body: 'plain text',
        );

        expect(capturedRequest?.body, equals('plain text'));
        expect(
          capturedRequest?.headers['content-type'],
          contains('text/plain'),
        );
      });

      test('performs POST request with bytes body', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: [],
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        await client.request(
          'POST',
          Uri.parse('https://example.com/api'),
          body: [1, 2, 3, 4],
        );

        expect(capturedRequest?.bodyBytes, equals([1, 2, 3, 4]));
        expect(
          capturedRequest?.headers['content-type'],
          contains('application/octet-stream'),
        );
      });

      test('performs POST request with Stream<List<int>> body', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 204,
          body: [],
        );

        http.BaseRequest? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest =
              invocation.positionalArguments[0] as http.BaseRequest;
          // Consume the request body so the pipe's onDone fires and our
          // sink-close callback resolves cleanly.
          await capturedRequest!.finalize().toBytes();
          return streamedResponse;
        });

        final bodyChunks = <List<int>>[
          [1, 2, 3],
          [4, 5, 6, 7],
        ];
        const totalLength = 7;

        await client.request(
          'POST',
          Uri.parse('https://example.com/api'),
          body: Stream<List<int>>.fromIterable(bodyChunks),
          headers: {
            'content-type': 'multipart/form-data; boundary=foo',
            'content-length': '$totalLength',
          },
        );

        expect(capturedRequest, isA<http.StreamedRequest>());
        expect(capturedRequest?.contentLength, equals(totalLength));
        expect(
          capturedRequest?.headers['content-type'],
          contains('multipart/form-data'),
        );
      });

      test(
          'Stream body request throws CancelledException when token already '
          'cancelled', () async {
        final token = CancelToken()..cancel('pre-dispatch');

        when(() => mockClient.send(any())).thenAnswer(
          (_) async => _createStreamedResponse(statusCode: 200, body: []),
        );

        expect(
          client.request(
            'POST',
            Uri.parse('https://example.com/api'),
            body: Stream<List<int>>.fromIterable([
              [1, 2, 3],
            ]),
            headers: {'content-length': '3'},
            cancelToken: token,
          ),
          throwsA(isA<CancelledException>()),
        );
      });

      test('includes custom headers in request', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: [],
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        await client.request(
          'GET',
          Uri.parse('https://example.com/api'),
          headers: {'Authorization': 'Bearer token123'},
        );

        expect(
          capturedRequest?.headers['Authorization'],
          equals('Bearer token123'),
        );
      });

      test('does not override user-provided content-type', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: [],
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        await client.request(
          'POST',
          Uri.parse('https://example.com/api'),
          headers: {'content-type': 'application/xml'},
          body: '<xml>data</xml>',
        );

        // User's content-type is preserved (http package may append charset)
        expect(
          capturedRequest?.headers['content-type'],
          startsWith('application/xml'),
        );
      });

      test(
        'throws NetworkException with isTimeout on request timeout',
        () async {
          when(() => mockClient.send(any())).thenAnswer(
            (_) => Future.delayed(
              const Duration(seconds: 5),
              () => _createStreamedResponse(statusCode: 200, body: []),
            ),
          );

          client = DartHttpClient(
            client: mockClient,
            defaultTimeout: const Duration(milliseconds: 50),
          );

          await expectLater(
            client.request('GET', Uri.parse('https://example.com/api')),
            throwsA(
              isA<NetworkException>().having(
                (e) => e.isTimeout,
                'isTimeout',
                isTrue,
              ),
            ),
          );
        },
      );

      test('throws NetworkException on SocketException', () async {
        when(
          () => mockClient.send(any()),
        ).thenThrow(const SocketException('Connection refused'));

        await expectLater(
          client.request('GET', Uri.parse('https://example.com/api')),
          throwsA(
            isA<NetworkException>().having(
              (e) => e.message,
              'message',
              contains('Connection refused'),
            ),
          ),
        );
      });

      test('throws NetworkException on ClientException', () async {
        when(
          () => mockClient.send(any()),
        ).thenThrow(http.ClientException('Network error'));

        await expectLater(
          client.request('GET', Uri.parse('https://example.com/api')),
          throwsA(isA<NetworkException>()),
        );
      });

      test('throws NetworkException on HttpException', () async {
        when(
          () => mockClient.send(any()),
        ).thenThrow(const HttpException('Invalid response'));

        await expectLater(
          client.request('GET', Uri.parse('https://example.com/api')),
          throwsA(
            isA<NetworkException>().having(
              (e) => e.message,
              'message',
              contains('HttpException'),
            ),
          ),
        );
      });

      test('throws ArgumentError for unsupported body type', () async {
        expect(
          () => client.request(
            'POST',
            Uri.parse('https://example.com/api'),
            body: DateTime.now(),
          ),
          throwsA(isA<ArgumentError>()),
        );
      });

      test('uses custom timeout when provided', () async {
        when(() => mockClient.send(any())).thenAnswer(
          (_) => Future.delayed(
            const Duration(milliseconds: 200),
            () => _createStreamedResponse(statusCode: 200, body: []),
          ),
        );

        await expectLater(
          client.request(
            'GET',
            Uri.parse('https://example.com/api'),
            timeout: const Duration(milliseconds: 50),
          ),
          throwsA(isA<NetworkException>()),
        );
      });

      test('normalizes response headers to lowercase', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: [],
          headers: {'Content-Type': 'application/json', 'X-Custom': 'value'},
        );

        when(
          () => mockClient.send(any()),
        ).thenAnswer((_) async => streamedResponse);

        final response = await client.request(
          'GET',
          Uri.parse('https://example.com/api'),
        );

        expect(response.headers['content-type'], equals('application/json'));
        expect(response.headers['x-custom'], equals('value'));
      });

      test('uppercases HTTP method', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: [],
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        await client.request('get', Uri.parse('https://example.com/api'));

        expect(capturedRequest?.method, equals('GET'));
      });

      test('includes reasonPhrase in response', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 201,
          body: [],
          reasonPhrase: 'Created',
        );

        when(
          () => mockClient.send(any()),
        ).thenAnswer((_) async => streamedResponse);

        final response = await client.request(
          'POST',
          Uri.parse('https://example.com/api'),
        );

        expect(response.reasonPhrase, equals('Created'));
      });

      test('preserves original error in NetworkException', () async {
        const originalError = SocketException('Connection refused');
        when(() => mockClient.send(any())).thenThrow(originalError);

        try {
          await client.request('GET', Uri.parse('https://example.com/api'));
          fail('Expected NetworkException');
        } on NetworkException catch (e) {
          expect(e.originalError, equals(originalError));
          expect(e.stackTrace, isNotNull);
        }
      });

      test('throws NetworkException on response body timeout', () async {
        // Create a stream that delays forever to simulate body timeout
        final bodyController = StreamController<List<int>>();
        final streamedResponse = http.StreamedResponse(
          bodyController.stream,
          200,
          reasonPhrase: 'OK',
        );

        when(
          () => mockClient.send(any()),
        ).thenAnswer((_) async => streamedResponse);

        client = DartHttpClient(
          client: mockClient,
          defaultTimeout: const Duration(milliseconds: 50),
        );

        await expectLater(
          client.request('GET', Uri.parse('https://example.com/api')),
          throwsA(
            isA<NetworkException>()
                .having((e) => e.isTimeout, 'isTimeout', isTrue)
                .having(
                  (e) => e.message,
                  'message',
                  contains('Response body timed out'),
                ),
          ),
        );

        await bodyController.close();
      });

      test('handles TimeoutException with null message', () async {
        when(() => mockClient.send(any())).thenThrow(TimeoutException(null));

        await expectLater(
          client.request('GET', Uri.parse('https://example.com/api')),
          throwsA(
            isA<NetworkException>()
                .having((e) => e.isTimeout, 'isTimeout', isTrue)
                .having(
                  (e) => e.message,
                  'message',
                  equals('Request timed out'),
                ),
          ),
        );
      });

      test('request with no body sends empty request', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: [],
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        await client.request('GET', Uri.parse('https://example.com/api'));

        expect(capturedRequest?.bodyBytes, isEmpty);
      });

      test(
        'request with no headers sends request without custom headers',
        () async {
          final streamedResponse = _createStreamedResponse(
            statusCode: 200,
            body: [],
          );

          http.Request? capturedRequest;
          when(() => mockClient.send(any())).thenAnswer((invocation) async {
            capturedRequest = invocation.positionalArguments[0] as http.Request;
            return streamedResponse;
          });

          await client.request('GET', Uri.parse('https://example.com/api'));

          // Should not have custom headers
          // (only default ones from http package)
          expect(
            capturedRequest?.headers.containsKey('Authorization'),
            isFalse,
          );
        },
      );
    });

    group('requestStream', () {
      test('streams response body chunks', () async {
        final controller = StreamController<List<int>>();
        final streamedResponse = http.StreamedResponse(
          controller.stream,
          200,
          reasonPhrase: 'OK',
        );

        when(
          () => mockClient.send(any()),
        ).thenAnswer((_) async => streamedResponse);

        final response = await client.requestStream(
          'GET',
          Uri.parse('https://example.com/stream'),
        );

        final chunks = <List<int>>[];
        final completer = Completer<void>();

        response.body.listen(
          chunks.add,
          onDone: completer.complete,
          onError: completer.completeError,
        );

        controller
          ..add([1, 2, 3])
          ..add([4, 5, 6]);
        await controller.close();

        await completer.future;

        expect(
          chunks,
          equals([
            [1, 2, 3],
            [4, 5, 6],
          ]),
        );
      });

      test('returns status code from server response', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 500,
          body: utf8.encode('Internal Server Error'),
          reasonPhrase: 'Internal Server Error',
        );

        when(
          () => mockClient.send(any()),
        ).thenAnswer((_) async => streamedResponse);

        final response = await client.requestStream(
          'GET',
          Uri.parse('https://example.com/stream'),
        );

        expect(response.statusCode, equals(500));
        expect(response.reasonPhrase, equals('Internal Server Error'));
        expect(response.isSuccess, isFalse);
      });

      test('throws NetworkException on connection error', () async {
        when(
          () => mockClient.send(any()),
        ).thenThrow(const SocketException('Connection refused'));

        await expectLater(
          client.requestStream('GET', Uri.parse('https://example.com/stream')),
          throwsA(isA<NetworkException>()),
        );
      });

      test('throws NetworkException on client exception', () async {
        when(
          () => mockClient.send(any()),
        ).thenThrow(http.ClientException('Client error'));

        await expectLater(
          client.requestStream('GET', Uri.parse('https://example.com/stream')),
          throwsA(isA<NetworkException>()),
        );
      });

      test('can be cancelled via subscription', () async {
        final controller = StreamController<List<int>>();
        final streamedResponse = http.StreamedResponse(
          controller.stream,
          200,
          reasonPhrase: 'OK',
        );

        when(
          () => mockClient.send(any()),
        ).thenAnswer((_) async => streamedResponse);

        final response = await client.requestStream(
          'GET',
          Uri.parse('https://example.com/stream'),
        );

        final chunks = <List<int>>[];
        final subscription = response.body.listen(chunks.add);

        controller.add([1, 2, 3]);
        await Future<void>.delayed(const Duration(milliseconds: 10));

        await subscription.cancel();

        // Should not add more chunks after cancel
        controller.add([4, 5, 6]);
        await Future<void>.delayed(const Duration(milliseconds: 10));

        expect(
          chunks,
          equals([
            [1, 2, 3],
          ]),
        );

        await controller.close();
      });

      test(
        'converts SocketException during streaming to NetworkException',
        () async {
          final controller = StreamController<List<int>>();
          final streamedResponse = http.StreamedResponse(
            controller.stream,
            200,
            reasonPhrase: 'OK',
          );

          when(
            () => mockClient.send(any()),
          ).thenAnswer((_) async => streamedResponse);

          final response = await client.requestStream(
            'GET',
            Uri.parse('https://example.com/stream'),
          );

          final errors = <Object>[];
          final completer = Completer<void>();

          response.body.listen(
            (_) {},
            onError: (Object e) {
              errors.add(e);
              completer.complete();
            },
            onDone: () {
              if (!completer.isCompleted) completer.complete();
            },
          );

          // Simulate a SocketException during streaming
          controller.addError(const SocketException('Connection lost'));

          await completer.future;

          expect(errors, hasLength(1));
          expect(errors.first, isA<NetworkException>());
          expect(
            (errors.first as NetworkException).message,
            contains('Connection lost'),
          );

          await controller.close();
        },
      );

      test('wraps all stream errors as NetworkException', () async {
        final controller = StreamController<List<int>>();
        final streamedResponse = http.StreamedResponse(
          controller.stream,
          200,
          reasonPhrase: 'OK',
        );

        when(
          () => mockClient.send(any()),
        ).thenAnswer((_) async => streamedResponse);

        final response = await client.requestStream(
          'GET',
          Uri.parse('https://example.com/stream'),
        );

        final errors = <Object>[];
        final completer = Completer<void>();

        response.body.listen(
          (_) {},
          onError: (Object e) {
            errors.add(e);
            completer.complete();
          },
          onDone: () {
            if (!completer.isCompleted) completer.complete();
          },
        );

        // Simulate an error during streaming
        controller.addError(Exception('Some other error'));

        await completer.future;

        expect(errors, hasLength(1));
        // All stream errors are wrapped as NetworkException
        expect(errors.first, isA<NetworkException>());
        expect(
          (errors.first as NetworkException).message,
          contains('Some other error'),
        );

        await controller.close();
      });

      test('handles stream with body parameter', () async {
        final controller = StreamController<List<int>>();
        final streamedResponse = http.StreamedResponse(
          controller.stream,
          200,
          reasonPhrase: 'OK',
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        final response = await client.requestStream(
          'POST',
          Uri.parse('https://example.com/stream'),
          body: {'key': 'value'},
          headers: {'X-Custom': 'header'},
        );

        final chunks = <List<int>>[];
        final completer = Completer<void>();

        response.body.listen(chunks.add, onDone: completer.complete);

        controller.add([1, 2, 3]);
        await controller.close();

        await completer.future;

        expect(capturedRequest?.method, equals('POST'));
        expect(capturedRequest?.body, equals('{"key":"value"}'));
        expect(capturedRequest?.headers['X-Custom'], equals('header'));
        expect(
          chunks,
          equals([
            [1, 2, 3],
          ]),
        );
      });

      test('returns status code and headers', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: utf8.encode('OK'),
          headers: {
            'content-type': 'text/event-stream',
            'x-request-id': 'abc-123',
          },
          reasonPhrase: 'OK',
        );

        when(
          () => mockClient.send(any()),
        ).thenAnswer((_) async => streamedResponse);

        final response = await client.requestStream(
          'GET',
          Uri.parse('https://example.com/stream'),
        );

        expect(response.statusCode, equals(200));
        expect(response.headers['content-type'], equals('text/event-stream'));
        expect(response.headers['x-request-id'], equals('abc-123'));
        expect(response.reasonPhrase, equals('OK'));
        expect(response.isSuccess, isTrue);
      });

      test('returns 401 status code without throwing', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 401,
          body: utf8.encode('Unauthorized'),
          reasonPhrase: 'Unauthorized',
        );

        when(
          () => mockClient.send(any()),
        ).thenAnswer((_) async => streamedResponse);

        final response = await client.requestStream(
          'GET',
          Uri.parse('https://example.com/stream'),
        );

        expect(response.statusCode, equals(401));
        expect(response.reasonPhrase, equals('Unauthorized'));
        expect(response.isSuccess, isFalse);
      });

      test('throws CancelledException when token already cancelled', () async {
        final token = CancelToken()..cancel('Pre-cancelled');

        await expectLater(
          client.requestStream(
            'GET',
            Uri.parse('https://example.com/stream'),
            cancelToken: token,
          ),
          throwsA(
            isA<CancelledException>().having(
              (e) => e.reason,
              'reason',
              'Pre-cancelled',
            ),
          ),
        );

        verifyNever(() => mockClient.send(any()));
      });

      test('throws CancelledException when cancelled after send', () async {
        final token = CancelToken();

        when(() => mockClient.send(any())).thenAnswer((_) async {
          token.cancel('Cancelled after send');
          return _createStreamedResponse(statusCode: 200, body: []);
        });

        await expectLater(
          client.requestStream(
            'GET',
            Uri.parse('https://example.com/stream'),
            cancelToken: token,
          ),
          throwsA(isA<CancelledException>()),
        );
      });

      test('drains response body stream when cancelled after send', () async {
        final token = CancelToken();
        final bodyController = StreamController<List<int>>();
        var streamListened = false;
        var streamCancelled = false;

        final trackedStream = bodyController.stream.transform(
          StreamTransformer<List<int>, List<int>>.fromHandlers(
            handleData: (data, sink) => sink.add(data),
          ),
        );

        final streamedResponse = http.StreamedResponse(
          Stream.multi((controller) {
            streamListened = true;
            final sub = trackedStream.listen(
              controller.add,
              onError: controller.addError,
              onDone: controller.close,
            );
            controller.onCancel = () {
              streamCancelled = true;
              return sub.cancel();
            };
          }),
          200,
          reasonPhrase: 'OK',
        );

        when(() => mockClient.send(any())).thenAnswer((_) async {
          token.cancel('Cancelled after connect');
          return streamedResponse;
        });

        await expectLater(
          client.requestStream(
            'GET',
            Uri.parse('https://example.com/stream'),
            cancelToken: token,
          ),
          throwsA(isA<CancelledException>()),
        );

        // Give the microtask queue time to process the drain
        await Future<void>.delayed(Duration.zero);

        expect(
          streamListened,
          isTrue,
          reason: 'Body stream should be listened to for drain',
        );
        expect(
          streamCancelled,
          isTrue,
          reason: 'Body stream subscription should be cancelled',
        );

        await bodyController.close();
      });

      test('does not wrap CancelledException in NetworkException', () async {
        final token = CancelToken()..cancel('Already cancelled');

        await expectLater(
          client.requestStream(
            'GET',
            Uri.parse('https://example.com/stream'),
            cancelToken: token,
          ),
          throwsA(isA<CancelledException>()),
        );

        // Verify it's NOT a NetworkException
        try {
          await client.requestStream(
            'GET',
            Uri.parse('https://example.com/stream'),
            cancelToken: CancelToken()..cancel(),
          );
          fail('Expected CancelledException');
        } catch (e) {
          expect(e, isNot(isA<NetworkException>()));
          expect(e, isA<CancelledException>());
        }
      });
    });

    group('a token cancelled in flight', () {
      final uri = Uri.parse('https://example.com/file');

      /// Answers like http's clients: a request's abort trigger fails a send
      /// still waiting for its response with [http.RequestAbortedException],
      /// and fails a response already streaming its body with the same.
      void answerUntilAborted({bool withResponse = false}) {
        when(() => mockClient.send(any())).thenAnswer((invocation) {
          final request = invocation.positionalArguments.first;
          final trigger =
              request is http.Abortable ? request.abortTrigger : null;
          final aborted = http.RequestAbortedException(uri);
          if (!withResponse) {
            final pending = Completer<http.StreamedResponse>();
            trigger?.whenComplete(() => pending.completeError(aborted));
            return pending.future;
          }
          final body = StreamController<List<int>>();
          trigger?.whenComplete(() {
            body
              ..addError(aborted)
              ..close();
          });
          return Future.value(http.StreamedResponse(body.stream, 200));
        });
      }

      Matcher cancelledWith(String reason) => throwsA(
            isA<CancelledException>().having((e) => e.reason, 'reason', reason),
          );

      test('aborts a request waiting for its response', () async {
        answerUntilAborted();
        final token = CancelToken();

        final outcome = expectLater(
          client.request('GET', uri, cancelToken: token),
          cancelledWith('closed'),
        );
        token.cancel('closed');

        await outcome;
      });

      test('aborts a stream waiting for its response', () async {
        answerUntilAborted();
        final token = CancelToken();

        final outcome = expectLater(
          client.requestStream('GET', uri, cancelToken: token),
          cancelledWith('closed'),
        );
        token.cancel('closed');

        await outcome;
      });

      test('aborts a HEAD waiting for its response', () async {
        answerUntilAborted();
        final token = CancelToken();

        final outcome = expectLater(
          client.request('HEAD', uri, cancelToken: token),
          cancelledWith('closed'),
        );
        token.cancel('closed');

        await outcome;
      });

      test('lets a write run to completion', () async {
        var aborted = false;
        final respond = Completer<http.StreamedResponse>();
        when(() => mockClient.send(any())).thenAnswer((invocation) {
          final request = invocation.positionalArguments.first;
          if (request is http.Abortable) {
            request.abortTrigger?.whenComplete(() => aborted = true);
          }
          return respond.future;
        });
        final token = CancelToken();

        final outcome = expectLater(
          client.request('POST', uri, body: '{}', cancelToken: token),
          cancelledWith('closed'),
        );
        token.cancel('closed');
        await pumpEventQueue();
        respond.complete(http.StreamedResponse(Stream.value([1]), 200));

        await outcome;
        expect(aborted, isFalse);
      });

      test('reports an abort its token did not cause as a network failure',
          () async {
        when(() => mockClient.send(any()))
            .thenThrow(http.RequestAbortedException(uri));

        await expectLater(
          client.request('GET', uri, cancelToken: CancelToken()),
          throwsA(isA<NetworkException>()),
        );
        await expectLater(
          client.requestStream('GET', uri),
          throwsA(isA<NetworkException>()),
        );
      });

      test('reports a body abort its token did not cause as a network failure',
          () async {
        when(() => mockClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(
            Stream.error(http.RequestAbortedException(uri)),
            200,
          ),
        );

        final response =
            await client.requestStream('GET', uri, cancelToken: CancelToken());

        await expectLater(
          response.body.toList(),
          throwsA(isA<NetworkException>()),
        );
      });

      test(
          'drains a body cancelled as its headers arrive, though its cancel '
          'fails with the abort', () async {
        final token = CancelToken();
        final body = StreamController<List<int>>(
          onCancel: () => Future<void>.error(http.RequestAbortedException(uri)),
        );
        when(() => mockClient.send(any())).thenAnswer((_) async {
          token.cancel('closed');
          return http.StreamedResponse(body.stream, 200);
        });

        await expectLater(
          client.requestStream('GET', uri, cancelToken: token),
          cancelledWith('closed'),
        );
        await pumpEventQueue();
      });

      test('passes on a failed cancel that is not an abort', () async {
        final body = StreamController<List<int>>(
          onCancel: () => Future<void>.error(StateError('release failed')),
        );
        when(() => mockClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(body.stream, 200),
        );

        final response = await client.requestStream('GET', uri);

        await expectLater(
          response.body.listen(null).cancel(),
          throwsA(isA<StateError>()),
        );
      });

      test('pauses the body while its listener is paused', () async {
        final body = StreamController<List<int>>();
        when(() => mockClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(body.stream, 200),
        );
        final response = await client.requestStream('GET', uri);
        final listener = response.body.listen(null);
        addTearDown(listener.cancel);

        listener.pause();
        await pumpEventQueue();
        expect(body.isPaused, isTrue);

        listener.resume();
        await pumpEventQueue();
        expect(body.isPaused, isFalse);
      });

      test('releases an aborted body without failing the cancel', () async {
        // BrowserClient fails the cancel of a body that its abort has already
        // errored, before that error reaches the listener.
        final body = StreamController<List<int>>(
          onCancel: () => Future<void>.error(http.RequestAbortedException(uri)),
        );
        when(() => mockClient.send(any())).thenAnswer(
          (_) async => http.StreamedResponse(body.stream, 200),
        );

        final response = await client.requestStream(
          'GET',
          uri,
          cancelToken: CancelToken(),
        );

        await response.body.listen(null).cancel();
      });

      test('ends a streaming body with the cancellation', () async {
        answerUntilAborted(withResponse: true);
        final token = CancelToken();

        final response =
            await client.requestStream('GET', uri, cancelToken: token);
        final outcome = expectLater(
          response.body.toList(),
          cancelledWith('closed'),
        );
        token.cancel('closed');

        await outcome;
      });
    });

    group('close', () {
      test('closes underlying client', () {
        client.close();

        verify(() => mockClient.close()).called(1);
      });

      test('multiple close calls only close client once', () {
        client
          ..close()
          ..close()
          ..close();

        verify(() => mockClient.close()).called(1);
      });

      test('throws StateError when request called after close', () {
        client.close();

        expect(
          () => client.request('GET', Uri.parse('https://example.com')),
          throwsStateError,
        );
      });

      test('throws StateError when requestStream called after close', () async {
        client.close();

        await expectLater(
          client.requestStream('GET', Uri.parse('https://example.com')),
          throwsStateError,
        );
      });
    });

    group('HTTP methods', () {
      test('supports PUT request', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: [],
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        await client.request(
          'PUT',
          Uri.parse('https://example.com/api'),
          body: {'update': 'data'},
        );

        expect(capturedRequest?.method, equals('PUT'));
      });

      test('supports DELETE request', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 204,
          body: [],
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        await client.request(
          'DELETE',
          Uri.parse('https://example.com/api/123'),
        );

        expect(capturedRequest?.method, equals('DELETE'));
      });

      test('supports PATCH request', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: [],
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        await client.request(
          'PATCH',
          Uri.parse('https://example.com/api/123'),
          body: {'partial': 'update'},
        );

        expect(capturedRequest?.method, equals('PATCH'));
      });

      test('supports HEAD request', () async {
        final streamedResponse = _createStreamedResponse(
          statusCode: 200,
          body: [],
        );

        http.Request? capturedRequest;
        when(() => mockClient.send(any())).thenAnswer((invocation) async {
          capturedRequest = invocation.positionalArguments[0] as http.Request;
          return streamedResponse;
        });

        await client.request('HEAD', Uri.parse('https://example.com/api'));

        expect(capturedRequest?.method, equals('HEAD'));
      });
    });
  });
}

/// Helper to create a StreamedResponse for testing.
http.StreamedResponse _createStreamedResponse({
  required int statusCode,
  required List<int> body,
  Map<String, String>? headers,
  String? reasonPhrase,
}) {
  return http.StreamedResponse(
    Stream.value(body),
    statusCode,
    headers: headers ?? {},
    reasonPhrase: reasonPhrase,
  );
}
