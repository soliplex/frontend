import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
// HttpTransport uses our local CancelToken, not ag_ui's.
// Hide ag_ui's CancelToken to avoid ambiguity.
import 'package:soliplex_client/soliplex_client.dart' hide CancelToken;
import 'package:soliplex_client/src/api/mappers.dart';
import 'package:soliplex_client/src/utils/cancel_token.dart';
import 'package:soliplex_logging/soliplex_logging.dart';
import 'package:test/test.dart';

class MockSoliplexHttpClient extends Mock implements SoliplexHttpClient {}

void main() {
  late MockSoliplexHttpClient mockClient;
  late HttpTransport transport;

  setUpAll(() {
    registerFallbackValue(Uri.parse('https://example.com'));
  });

  setUp(() {
    mockClient = MockSoliplexHttpClient();
    transport = HttpTransport(client: mockClient);

    // Setup default close behavior
    when(() => mockClient.close()).thenReturn(null);
  });

  tearDown(() {
    transport.close();
    reset(mockClient);
  });

  HttpResponse jsonResponse(
    int statusCode, {
    Object? body,
    Map<String, String>? headers,
  }) {
    final json = body != null ? jsonEncode(body) : '';
    return HttpResponse(
      statusCode: statusCode,
      bodyBytes: Uint8List.fromList(utf8.encode(json)),
      headers: {'content-type': 'application/json', ...?headers},
    );
  }

  HttpResponse textResponse(int statusCode, String body) {
    return HttpResponse(
      statusCode: statusCode,
      bodyBytes: Uint8List.fromList(utf8.encode(body)),
      headers: const {'content-type': 'text/plain'},
    );
  }

  HttpResponse emptyResponse(int statusCode) {
    return HttpResponse(statusCode: statusCode, bodyBytes: Uint8List(0));
  }

  group('HttpTransport', () {
    group('request - successful responses', () {
      test('returns parsed JSON for 200 response', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => jsonResponse(200, body: {'id': 1, 'name': 'test'}),
        );

        final result = await transport.request<Map<String, dynamic>>(
          'GET',
          Uri.parse('https://api.example.com/data'),
        );

        expect(result['id'], equals(1));
        expect(result['name'], equals('test'));
      });

      test('uses fromJson converter when provided', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async =>
              jsonResponse(200, body: {'id': '1', 'name': 'Test Room'}),
        );

        final result = await transport.request<Room>(
          'GET',
          Uri.parse('https://api.example.com/rooms/1'),
          fromJson: roomFromJson,
        );

        expect(result.name, equals('Test Room'));
        expect(result.id, equals('1'));
      });

      test('handles 201 Created response', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => jsonResponse(201, body: {'id': 'new-id'}));

        final result = await transport.request<Map<String, dynamic>>(
          'POST',
          Uri.parse('https://api.example.com/items'),
          body: {'name': 'New Item'},
        );

        expect(result['id'], equals('new-id'));
      });

      test('handles 204 No Content response', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => emptyResponse(204));

        final result = await transport.request<Map<String, dynamic>?>(
          'DELETE',
          Uri.parse('https://api.example.com/items/1'),
        );

        expect(result, isNull);
      });

      test('returns raw string for non-JSON response', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => textResponse(200, 'Hello, World!'));

        final result = await transport.request<String>(
          'GET',
          Uri.parse('https://api.example.com/text'),
        );

        expect(result, equals('Hello, World!'));
      });

      test('detects JSON by content starting with {', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => HttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(utf8.encode('{"key": "value"}')),
          ),
        );

        final result = await transport.request<Map<String, dynamic>>(
          'GET',
          Uri.parse('https://api.example.com/data'),
        );

        expect(result['key'], equals('value'));
      });

      test('detects JSON by content starting with [', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => HttpResponse(
            statusCode: 200,
            bodyBytes: Uint8List.fromList(utf8.encode('[1, 2, 3]')),
          ),
        );

        final result = await transport.request<List<dynamic>>(
          'GET',
          Uri.parse('https://api.example.com/items'),
        );

        expect(result, equals([1, 2, 3]));
      });
    });

    group('request - HTTP methods', () {
      test('forwards GET request', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => jsonResponse(200, body: {}));

        await transport.request<void>(
          'GET',
          Uri.parse('https://api.example.com'),
        );

        verify(
          () => mockClient.request(
            'GET',
            Uri.parse('https://api.example.com'),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('forwards POST request with JSON body', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => jsonResponse(201, body: {}));

        await transport.request<void>(
          'POST',
          Uri.parse('https://api.example.com/items'),
          body: {'name': 'Test'},
        );

        verify(
          () => mockClient.request(
            'POST',
            Uri.parse('https://api.example.com/items'),
            headers: {'content-type': 'application/json'},
            body: '{"name":"Test"}',
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('forwards PUT request', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => jsonResponse(200, body: {}));

        await transport.request<void>(
          'PUT',
          Uri.parse('https://api.example.com/items/1'),
          body: {'name': 'Updated'},
        );

        verify(
          () => mockClient.request(
            'PUT',
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('forwards DELETE request', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => emptyResponse(204));

        await transport.request<void>(
          'DELETE',
          Uri.parse('https://api.example.com/items/1'),
        );

        verify(
          () => mockClient.request(
            'DELETE',
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('forwards PATCH request', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => jsonResponse(200, body: {}));

        await transport.request<void>(
          'PATCH',
          Uri.parse('https://api.example.com/items/1'),
          body: {'name': 'Patched'},
        );

        verify(
          () => mockClient.request(
            'PATCH',
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });
    });

    group('request - headers', () {
      test('passes custom headers to client', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => jsonResponse(200, body: {}));

        await transport.request<void>(
          'GET',
          Uri.parse('https://api.example.com'),
          headers: {'Authorization': 'Bearer token', 'X-Custom': 'value'},
        );

        verify(
          () => mockClient.request(
            any(),
            any(),
            headers: {'Authorization': 'Bearer token', 'X-Custom': 'value'},
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('adds content-type header for JSON body', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => jsonResponse(200, body: {}));

        await transport.request<void>(
          'POST',
          Uri.parse('https://api.example.com'),
          body: {'key': 'value'},
        );

        verify(
          () => mockClient.request(
            any(),
            any(),
            headers: {'content-type': 'application/json'},
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });

      test('does not override existing content-type header', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => jsonResponse(200, body: {}));

        await transport.request<void>(
          'POST',
          Uri.parse('https://api.example.com'),
          headers: {'content-type': 'application/x-custom'},
          body: {'key': 'value'},
        );

        verify(
          () => mockClient.request(
            any(),
            any(),
            headers: {'content-type': 'application/x-custom'},
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).called(1);
      });
    });

    group('request - timeout', () {
      test('uses default timeout when not specified', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => jsonResponse(200, body: {}));

        await transport.request<void>(
          'GET',
          Uri.parse('https://api.example.com'),
        );

        verify(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: defaultHttpTimeout,
          ),
        ).called(1);
      });

      test('uses per-request timeout when specified', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => jsonResponse(200, body: {}));

        await transport.request<void>(
          'GET',
          Uri.parse('https://api.example.com'),
          timeout: const Duration(seconds: 5),
        );

        verify(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: const Duration(seconds: 5),
          ),
        ).called(1);
      });
    });

    group('request - exception mapping', () {
      test(
        'throws AuthException for 401 response with server message',
        () async {
          when(
            () => mockClient.request(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => jsonResponse(401, body: {'message': 'Unauthorized'}),
          );

          await expectLater(
            transport.request<void>(
              'GET',
              Uri.parse('https://api.example.com'),
            ),
            throwsA(
              isA<AuthException>()
                  .having((e) => e.statusCode, 'statusCode', 401)
                  .having((e) => e.message, 'message', 'Unauthorized')
                  .having(
                    (e) => e.serverMessage,
                    'serverMessage',
                    'Unauthorized',
                  ),
            ),
          );
        },
      );

      test('throws AuthException for 401 without server message', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => HttpResponse(statusCode: 401, bodyBytes: Uint8List(0)),
        );

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(
            isA<AuthException>()
                .having((e) => e.statusCode, 'statusCode', 401)
                .having((e) => e.message, 'message', 'HTTP 401')
                .having((e) => e.serverMessage, 'serverMessage', isNull),
          ),
        );
      });

      test('throws PermissionDeniedException for 403 response', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => jsonResponse(403, body: {'error': 'Forbidden'}),
        );

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(
            isA<PermissionDeniedException>()
                .having((e) => e.statusCode, 'statusCode', 403)
                .having((e) => e.message, 'message', 'Forbidden')
                .having((e) => e.serverMessage, 'serverMessage', 'Forbidden'),
          ),
        );
      });

      test('403 is not caught as AuthException', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => jsonResponse(403, body: {'error': 'Forbidden'}),
        );

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(isNot(isA<AuthException>())),
        );
      });

      test(
        'throws NotFoundException for 404 response with server message',
        () async {
          when(
            () => mockClient.request(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async =>
                jsonResponse(404, body: {'detail': 'Resource not found'}),
          );

          await expectLater(
            transport.request<void>(
              'GET',
              Uri.parse('https://api.example.com/items/999'),
            ),
            throwsA(
              isA<NotFoundException>()
                  .having((e) => e.resource, 'resource', '/items/999')
                  .having((e) => e.message, 'message', 'Resource not found')
                  .having(
                    (e) => e.serverMessage,
                    'serverMessage',
                    'Resource not found',
                  ),
            ),
          );
        },
      );

      test(
        'throws ApiException for 400 Bad Request with server message',
        () async {
          when(
            () => mockClient.request(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer(
            (_) async => jsonResponse(400, body: {'message': 'Invalid input'}),
          );

          await expectLater(
            transport.request<void>(
              'POST',
              Uri.parse('https://api.example.com'),
            ),
            throwsA(
              isA<ApiException>()
                  .having((e) => e.statusCode, 'statusCode', 400)
                  .having((e) => e.message, 'message', 'Invalid input')
                  .having(
                    (e) => e.serverMessage,
                    'serverMessage',
                    'Invalid input',
                  ),
            ),
          );
        },
      );

      test('throws ApiException for 500 Internal Server Error', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => jsonResponse(500, body: {'message': 'Server error'}),
        );

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(
            isA<ApiException>()
                .having((e) => e.statusCode, 'statusCode', 500)
                .having((e) => e.message, 'message', 'Server error')
                .having(
                  (e) => e.serverMessage,
                  'serverMessage',
                  'Server error',
                ),
          ),
        );
      });

      test('throws ApiException for 502 Bad Gateway', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => textResponse(502, 'Bad Gateway'));

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(
            isA<ApiException>().having((e) => e.statusCode, 'statusCode', 502),
          ),
        );
      });

      test('uses HTTP status as message when no JSON error message', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => emptyResponse(500));

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(
            isA<ApiException>()
                .having((e) => e.message, 'message', 'HTTP 500')
                .having((e) => e.serverMessage, 'serverMessage', isNull),
          ),
        );
      });

      group('server reason', () {
        Future<SoliplexException> failedWith(Object body) async {
          when(
            () => mockClient.request(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              timeout: any(named: 'timeout'),
            ),
          ).thenAnswer((_) async => jsonResponse(403, body: body));
          try {
            await transport.request<void>(
              'GET',
              Uri.parse('https://api.example.com'),
            );
          } on SoliplexException catch (e) {
            return e;
          }
          fail('request did not throw');
        }

        test('ignores a blank reason', () async {
          final error = await failedWith({'detail': '  '});

          expect(error.message, 'HTTP 403');
        });

        test('skips a key that is not a string', () async {
          final error = await failedWith({
            'error': [
              {'msg': 'Field required', 'input': 'the user prompt'},
            ],
            'detail': 'Not permitted',
          });

          expect(error.message, 'Not permitted');
        });

        test('removes credentials echoed in the reason', () async {
          final error = await failedWith({
            'detail': 'Rejected Bearer abcdefghij0123456789 and '
                'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2ln',
          });

          expect(error.message, 'Rejected [REDACTED] and [REDACTED]');
        });

        test('keeps a reason that only names a credential', () async {
          final error = await failedWith({'detail': 'Missing Bearer token'});

          expect(error.message, 'Missing Bearer token');
        });

        test('caps a long reason without splitting a character', () async {
          final error = await failedWith({'detail': '😀' * 300});

          expect(error.message, '${'😀' * 200}…');
        });
      });

      test('passes through NetworkException from client', () async {
        const networkError = NetworkException(message: 'Connection refused');

        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(networkError);

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(equals(networkError)),
        );
      });

      test('passes through timeout NetworkException from client', () async {
        const timeoutError = NetworkException(
          message: 'Request timed out',
          isTimeout: true,
        );

        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenThrow(timeoutError);

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(
            isA<NetworkException>().having(
              (e) => e.isTimeout,
              'isTimeout',
              true,
            ),
          ),
        );
      });
    });

    group('request - CancelToken', () {
      test(
        'throws CancelledException when token is already cancelled',
        () async {
          final token = CancelToken()..cancel('Pre-cancelled');

          await expectLater(
            transport.request<void>(
              'GET',
              Uri.parse('https://api.example.com'),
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

          // Client should not be called
          verifyNever(
            () => mockClient.request(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              timeout: any(named: 'timeout'),
            ),
          );
        },
      );

      test(
        'throws CancelledException when token cancelled during request',
        () async {
          final token = CancelToken();
          final completer = Completer<HttpResponse>();

          when(
            () => mockClient.request(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              timeout: any(named: 'timeout'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer((_) async {
            // Cancel after request starts
            token.cancel('Cancelled mid-flight');
            return completer.future;
          });

          // Complete the request (but token is already cancelled)
          completer.complete(jsonResponse(200, body: {}));

          await expectLater(
            transport.request<void>(
              'GET',
              Uri.parse('https://api.example.com'),
              cancelToken: token,
            ),
            throwsA(
              isA<CancelledException>().having(
                (e) => e.reason,
                'reason',
                'Cancelled mid-flight',
              ),
            ),
          );
        },
      );

      test('succeeds when token is not cancelled', () async {
        final token = CancelToken();

        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((_) async => jsonResponse(200, body: {'result': 'ok'}));

        final result = await transport.request<Map<String, dynamic>>(
          'GET',
          Uri.parse('https://api.example.com'),
          cancelToken: token,
        );

        expect(result['result'], equals('ok'));
      });
    });

    group('requestStream', () {
      test('returns StreamedHttpResponse for 200', () async {
        final controller = StreamController<List<int>>();

        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
          ),
        ).thenAnswer(
          (_) async =>
              StreamedHttpResponse(statusCode: 200, body: controller.stream),
        );

        final response = await transport.requestStream(
          'GET',
          Uri.parse('https://api.example.com/stream'),
        );

        expect(response.statusCode, equals(200));

        final chunks = <List<int>>[];
        final completer = Completer<void>();

        response.body.listen(chunks.add, onDone: completer.complete);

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

      test('forwards headers and JSON body to client', () async {
        final controller = StreamController<List<int>>.broadcast();

        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
          ),
        ).thenAnswer(
          (_) async =>
              StreamedHttpResponse(statusCode: 200, body: controller.stream),
        );

        final response = await transport.requestStream(
          'POST',
          Uri.parse('https://api.example.com/stream'),
          headers: {'Authorization': 'Bearer token'},
          body: {'prompt': 'Hello'},
        );

        expect(response.statusCode, equals(200));

        verify(
          () => mockClient.requestStream(
            'POST',
            Uri.parse('https://api.example.com/stream'),
            headers: {
              'Authorization': 'Bearer token',
              'content-type': 'application/json',
            },
            body: '{"prompt":"Hello"}',
          ),
        ).called(1);

        unawaited(controller.close());
      });

      test('throws AuthException for 401 status', () async {
        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
          ),
        ).thenAnswer(
          (_) async => const StreamedHttpResponse(
            statusCode: 401,
            body: Stream.empty(),
            reasonPhrase: 'Unauthorized',
          ),
        );

        await expectLater(
          transport.requestStream(
            'GET',
            Uri.parse('https://api.example.com/stream'),
          ),
          throwsA(
            isA<AuthException>().having((e) => e.statusCode, 'statusCode', 401),
          ),
        );
      });

      test('throws ApiException for 500 status', () async {
        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
          ),
        ).thenAnswer(
          (_) async => const StreamedHttpResponse(
            statusCode: 500,
            body: Stream.empty(),
            reasonPhrase: 'Internal Server Error',
          ),
        );

        await expectLater(
          transport.requestStream(
            'GET',
            Uri.parse('https://api.example.com/stream'),
          ),
          throwsA(
            isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500),
          ),
        );
      });

      test('throws NotFoundException for 404 status', () async {
        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
          ),
        ).thenAnswer(
          (_) async => const StreamedHttpResponse(
            statusCode: 404,
            body: Stream.empty(),
            reasonPhrase: 'Not Found',
          ),
        );

        await expectLater(
          transport.requestStream(
            'GET',
            Uri.parse('https://api.example.com/items/999'),
          ),
          throwsA(
            isA<NotFoundException>().having(
              (e) => e.resource,
              'resource',
              '/items/999',
            ),
          ),
        );
      });

      group('refusal reason', () {
        void stubRefusal(StreamedHttpResponse response) {
          when(
            () => mockClient.requestStream(
              any(),
              any(),
              headers: any(named: 'headers'),
              body: any(named: 'body'),
              cancelToken: any(named: 'cancelToken'),
            ),
          ).thenAnswer((_) async => response);
        }

        StreamedHttpResponse refusal(
          int statusCode,
          String reasonPhrase, {
          String? contentType,
          String body = '',
        }) =>
            StreamedHttpResponse(
              statusCode: statusCode,
              reasonPhrase: reasonPhrase,
              headers: {if (contentType != null) 'content-type': contentType},
              body: Stream.value(utf8.encode(body)),
            );

        Future<SoliplexException> refusedWith(
          StreamedHttpResponse response,
        ) async {
          stubRefusal(response);
          try {
            await transport.requestStream(
              'POST',
              Uri.parse('https://api.example.com/agui/t/r'),
            );
          } on SoliplexException catch (e) {
            return e;
          }
          fail('requestStream did not throw');
        }

        MemorySink captureLogs() {
          final sink = MemorySink();
          LogManager.instance.addSink(sink);
          addTearDown(() => LogManager.instance.removeSink(sink));
          return sink;
        }

        test('uses the JSON detail as the message', () async {
          final error = await refusedWith(
            refusal(
              403,
              'Forbidden',
              contentType: 'application/json',
              body: '{"detail": "Not permitted to run in this room"}',
            ),
          );

          expect(
            error,
            isA<PermissionDeniedException>()
                .having((e) => e.statusCode, 'statusCode', 403)
                .having(
                  (e) => e.serverMessage,
                  'serverMessage',
                  'Not permitted to run in this room',
                ),
          );
          expect(error.message, 'Not permitted to run in this room');
        });

        test('falls back to status and reason phrase without a body', () async {
          final error = await refusedWith(refusal(403, 'Forbidden'));

          expect(error.message, 'HTTP 403: Forbidden');
        });

        test('logs the refusal with its content type and size', () async {
          final sink = captureLogs();

          await refusedWith(
            refusal(
              403,
              'Forbidden',
              contentType: 'application/json',
              body: '{"detail": "Not permitted"}',
            ),
          );

          final record = sink.records.single;
          expect(record.level, LogLevel.warning);
          expect(record.attributes, {
            'statusCode': 403,
            'path': '/agui/t/r',
            'contentType': 'application/json',
            'bodyBytesRead': 27,
            'bodyRead': 'complete',
            'reason': 'Not permitted',
          });
        });

        test('logs the Server header of whoever refused the stream', () async {
          final sink = captureLogs();

          await refusedWith(
            const StreamedHttpResponse(
              statusCode: 403,
              reasonPhrase: 'Forbidden',
              headers: {'server': 'awselb/2.0'},
              body: Stream.empty(),
            ),
          );

          expect(sink.records.single.attributes['server'], 'awselb/2.0');
        });

        test('logs no text of an HTML page', () async {
          final sink = captureLogs();
          const page =
              '<html><body>Request blocked. Your IP: 10.1.2.3</body></html>';

          await refusedWith(
            refusal(403, 'Forbidden', contentType: 'text/html', body: page),
          );

          final record = sink.records.single;
          expect(record.attributes.containsKey('reason'), isFalse);
          expect(
            record.attributes.values.map((v) => '$v'),
            everyElement(isNot(contains('10.1.2.3'))),
          );
        });

        test('stops reading an error body that never ends', () {
          fakeAsync((async) {
            var cancelled = false;
            final body = StreamController<List<int>>(
              onCancel: () => cancelled = true,
            );
            stubRefusal(
              StreamedHttpResponse(
                statusCode: 403,
                reasonPhrase: 'Forbidden',
                body: body.stream,
              ),
            );
            final sink = captureLogs();

            Object? thrown;
            transport
                .requestStream('POST', Uri.parse('https://api.example.com/x'))
                .then<void>((_) {}, onError: (Object e) => thrown = e);
            async.flushMicrotasks();
            body.add([1, 2, 3]);
            async.elapse(const Duration(seconds: 2));

            expect(thrown, isA<PermissionDeniedException>());
            expect(cancelled, isTrue);
            expect(sink.records.single.attributes['bodyRead'], 'timeout');
          });
        });

        test('throws a cancellation that arrives during the read', () {
          fakeAsync((async) {
            final token = CancelToken();
            var cancelled = false;
            final body = StreamController<List<int>>(
              onCancel: () => cancelled = true,
            );
            stubRefusal(
              StreamedHttpResponse(
                statusCode: 403,
                reasonPhrase: 'Forbidden',
                body: body.stream,
              ),
            );

            final sink = captureLogs();

            Object? thrown;
            transport
                .requestStream(
                  'POST',
                  Uri.parse('https://api.example.com/x'),
                  cancelToken: token,
                )
                .then<void>((_) {}, onError: (Object e) => thrown = e);
            async.flushMicrotasks();
            token.cancel('user stopped');
            async.flushMicrotasks();

            expect(thrown, isA<CancelledException>());
            expect(cancelled, isTrue);
            final record = sink.records.single;
            expect(record.attributes['statusCode'], 403);
            expect(record.attributes['bodyRead'], 'cancelled');
          });
        });

        test('reports a body whose cancel fails', () async {
          final body = StreamController<List<int>>(
            onCancel: () => Future<void>.error(StateError('cancel failed')),
          )..add(List.filled(4096, 0x61));
          final sink = captureLogs();

          await refusedWith(
            StreamedHttpResponse(
              statusCode: 403,
              reasonPhrase: 'Forbidden',
              body: body.stream,
            ),
          );
          await pumpEventQueue();

          expect(
            sink.records.map((r) => r.attributes['failure']),
            contains('StateError'),
          );
        });

        test('records a body that failed mid-read', () async {
          final sink = captureLogs();

          await refusedWith(
            StreamedHttpResponse(
              statusCode: 403,
              reasonPhrase: 'Forbidden',
              body: Stream.error(StateError('reset')),
            ),
          );

          expect(
            sink.records.single.attributes['bodyRead'],
            'error: StateError',
          );
        });

        test('stops reading an error body past its size cap', () {
          fakeAsync((async) {
            var cancelled = false;
            final body = StreamController<List<int>>(
              onCancel: () => cancelled = true,
            );
            stubRefusal(
              StreamedHttpResponse(
                statusCode: 403,
                reasonPhrase: 'Forbidden',
                body: body.stream,
              ),
            );
            final sink = captureLogs();

            Object? thrown;
            transport
                .requestStream('POST', Uri.parse('https://api.example.com/x'))
                .then<void>((_) {}, onError: (Object e) => thrown = e);
            async.flushMicrotasks();
            for (var i = 0; i < 10; i++) {
              body.add(List.filled(1024, 0x61));
            }
            async.flushMicrotasks();

            expect(thrown, isA<PermissionDeniedException>());
            expect(cancelled, isTrue);
            expect(sink.records.single.attributes['bodyBytesRead'], 4096);
            expect(sink.records.single.attributes['bodyRead'], 'limit');
          });
        });
      });

      test('throws CancelledException when token already cancelled', () async {
        final token = CancelToken()..cancel('Pre-cancelled');

        await expectLater(
          transport.requestStream(
            'GET',
            Uri.parse('https://api.example.com/stream'),
            cancelToken: token,
          ),
          throwsA(isA<CancelledException>()),
        );
      });

      test('releases a paused stream as soon as the token is cancelled',
          () async {
        final token = CancelToken();
        var released = false;
        final body = StreamController<List<int>>(
          onCancel: () => released = true,
        );
        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(statusCode: 200, body: body.stream),
        );
        final response = await transport.requestStream(
          'GET',
          Uri.parse('https://api.example.com/stream'),
          cancelToken: token,
        );
        final listener = response.body.listen(null, onError: (Object _) {})
          ..pause();
        addTearDown(listener.cancel);

        token.cancel('closed');
        await pumpEventQueue();

        expect(released, isTrue);
      });

      test('logs a failed release of a cancelled stream', () async {
        final sink = MemorySink();
        LogManager.instance.addSink(sink);
        addTearDown(() => LogManager.instance.removeSink(sink));
        final token = CancelToken();
        final body = StreamController<List<int>>(
          onCancel: () => Future<void>.error(StateError('release failed')),
        );
        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async => StreamedHttpResponse(statusCode: 200, body: body.stream),
        );
        final response = await transport.requestStream(
          'GET',
          Uri.parse('https://api.example.com/stream'),
          cancelToken: token,
        );
        response.body.listen(null, onError: (Object _) {});

        token.cancel('closed');
        await pumpEventQueue();

        expect(
          sink.records.map((r) => (r.message, r.attributes['failure'])),
          [('Could not cancel a response body', 'StateError')],
        );
      });

      test('cancels stream when token is cancelled', () async {
        final token = CancelToken();
        final controller = StreamController<List<int>>();

        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async =>
              StreamedHttpResponse(statusCode: 200, body: controller.stream),
        );

        final response = await transport.requestStream(
          'GET',
          Uri.parse('https://api.example.com/stream'),
          cancelToken: token,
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

        // Send some data
        controller.add([1, 2, 3]);
        await Future<void>.delayed(Duration.zero);

        // Cancel the token
        token.cancel('User cancelled');

        await completer.future;

        expect(errors, hasLength(1));
        expect(errors.first, isA<CancelledException>());
        expect(
          (errors.first as CancelledException).reason,
          equals('User cancelled'),
        );

        await controller.close();
      });

      test('stream completes normally when not cancelled', () async {
        final token = CancelToken();
        final controller = StreamController<List<int>>();

        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async =>
              StreamedHttpResponse(statusCode: 200, body: controller.stream),
        );

        final response = await transport.requestStream(
          'GET',
          Uri.parse('https://api.example.com/stream'),
          cancelToken: token,
        );

        final chunks = <List<int>>[];
        final completer = Completer<void>();

        response.body.listen(chunks.add, onDone: completer.complete);

        controller
          ..add([1, 2, 3])
          ..add([4, 5]);
        await controller.close();

        await completer.future;

        expect(
          chunks,
          equals([
            [1, 2, 3],
            [4, 5],
          ]),
        );
      });

      test('works without cancel token', () async {
        final controller = StreamController<List<int>>();

        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
          ),
        ).thenAnswer(
          (_) async =>
              StreamedHttpResponse(statusCode: 200, body: controller.stream),
        );

        final response = await transport.requestStream(
          'GET',
          Uri.parse('https://api.example.com/stream'),
        );

        final chunks = <List<int>>[];
        final completer = Completer<void>();

        response.body.listen(chunks.add, onDone: completer.complete);

        controller.add([1, 2, 3]);
        await controller.close();

        await completer.future;

        expect(chunks, hasLength(1));
      });

      test('supports pause and resume with cancel token', () async {
        final controller = StreamController<List<int>>();

        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer(
          (_) async =>
              StreamedHttpResponse(statusCode: 200, body: controller.stream),
        );

        final token = CancelToken();
        final response = await transport.requestStream(
          'GET',
          Uri.parse('https://api.example.com/stream'),
          cancelToken: token,
        );

        final chunks = <List<int>>[];
        final subscription = response.body.listen(chunks.add);

        // Add first chunk
        controller.add([1, 2, 3]);
        await Future<void>.delayed(Duration.zero);
        expect(chunks, hasLength(1));

        // Pause the subscription
        subscription.pause();
        await Future<void>.delayed(Duration.zero);

        // Add chunk while paused (will be buffered)
        controller.add([4, 5, 6]);
        await Future<void>.delayed(Duration.zero);

        // Resume the subscription
        subscription.resume();
        await Future<void>.delayed(Duration.zero);

        // Buffered chunk should now be received
        expect(chunks, hasLength(2));

        await subscription.cancel();
        await controller.close();
      });
    });

    group('close', () {
      test('delegates to client', () {
        transport.close();

        verify(() => mockClient.close()).called(1);
      });
    });

    group('error message extraction', () {
      test('extracts message field from JSON error', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async =>
              jsonResponse(400, body: {'message': 'Custom error message'}),
        );

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(
            isA<ApiException>().having(
              (e) => e.message,
              'message',
              'Custom error message',
            ),
          ),
        );
      });

      test('extracts error field from JSON error', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => jsonResponse(400, body: {'error': 'Error field value'}),
        );

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(
            isA<ApiException>().having(
              (e) => e.message,
              'message',
              'Error field value',
            ),
          ),
        );
      });

      test('extracts detail field from JSON error', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async =>
              jsonResponse(400, body: {'detail': 'Detail field value'}),
        );

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(
            isA<ApiException>().having(
              (e) => e.message,
              'message',
              'Detail field value',
            ),
          ),
        );
      });

      test('prefers message over error over detail', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async => jsonResponse(
            400,
            body: {
              'message': 'Message field',
              'error': 'Error field',
              'detail': 'Detail field',
            },
          ),
        );

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(
            isA<ApiException>().having(
              (e) => e.message,
              'message',
              'Message field',
            ),
          ),
        );
      });

      test('includes body in ApiException', () async {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer(
          (_) async =>
              jsonResponse(400, body: {'message': 'Error', 'code': 123}),
        );

        await expectLater(
          transport.request<void>('GET', Uri.parse('https://api.example.com')),
          throwsA(
            isA<ApiException>().having(
              (e) => e.body,
              'body',
              contains('"code":123'),
            ),
          ),
        );
      });
    });

    group('download', () {
      final uri = Uri.parse('https://api.example.com/file');

      void stubStream(Future<StreamedHttpResponse> Function() answer) {
        when(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        ).thenAnswer((_) => answer());
      }

      /// A body for a fake-time test. Its cancel returns a future from the
      /// test's zone: a source whose cancel returns none makes the
      /// transport's cancellation wrapper finish on the root zone, which
      /// fakeAsync never runs.
      StreamController<List<int>> fakeTimeBody({void Function()? onCancel}) =>
          StreamController(onCancel: () async => onCancel?.call());

      StreamedHttpResponse ok(
        Stream<List<int>> body, {
        Map<String, String> headers = const {},
      }) =>
          StreamedHttpResponse(statusCode: 200, headers: headers, body: body);

      test('returns every chunk joined and counts bytes per chunk', () async {
        stubStream(
          () async => ok(
            Stream.fromIterable([
              [1, 2, 3],
              [4, 5],
            ]),
            headers: {'content-length': '5'},
          ),
        );
        final progress = <(int, int?)>[];

        final bytes = await transport.download(
          uri,
          onProgress: (received, total) => progress.add((received, total)),
        );

        expect(bytes, [1, 2, 3, 4, 5]);
        expect(progress, [(0, 5), (3, 5), (5, 5)]);
      });

      for (final (header, total) in [
        (null, null),
        ('-1', null),
      ]) {
        test('takes Content-Length $header as total $total', () async {
          stubStream(
            () async => ok(
              const Stream.empty(),
              headers: {if (header != null) 'content-length': header},
            ),
          );
          final totals = <int?>[];

          await transport.download(
            uri,
            onProgress: (_, total) => totals.add(total),
          );

          expect(totals, [total]);
        });
      }

      test('passes on the refusal of a missing file', () async {
        stubStream(
          () async =>
              const StreamedHttpResponse(statusCode: 404, body: Stream.empty()),
        );

        await expectLater(
          transport.download(uri),
          throwsA(isA<NotFoundException>()),
        );
      });

      test('throws CancelledException for a cancel as the last chunk arrives',
          () async {
        final token = CancelToken();
        stubStream(() async => ok(Stream.value([1, 2, 3])));

        await expectLater(
          transport.download(
            uri,
            cancelToken: token,
            onProgress: (received, _) {
              if (received == 3) token.cancel('closed');
            },
          ),
          throwsA(isA<CancelledException>()),
        );
      });

      test('throws CancelledException and releases the body when cancelled',
          () async {
        var bodyCancelled = false;
        final body = StreamController<List<int>>(
          onCancel: () => bodyCancelled = true,
        );
        stubStream(() async => ok(body.stream));
        final token = CancelToken();

        final download = transport.download(uri, cancelToken: token);
        await pumpEventQueue();
        body.add([1]);
        token.cancel('closed');

        await expectLater(
          download,
          throwsA(
            isA<CancelledException>()
                .having((e) => e.reason, 'reason', 'closed'),
          ),
        );
        expect(bodyCancelled, isTrue);
      });

      test('times out a stalled body and releases it', () {
        fakeAsync((async) {
          var bodyCancelled = false;
          final body = fakeTimeBody(onCancel: () => bodyCancelled = true);
          stubStream(
            () async => ok(body.stream, headers: {'content-length': '40'}),
          );
          Object? failure;

          transport.download(uri).then<void>(
                (_) {},
                onError: (Object e) => failure = e,
              );
          async.flushMicrotasks();
          body.add([1, 2, 3]);
          async.elapse(const Duration(seconds: 599));
          expect(failure, isNull);

          async.elapse(const Duration(seconds: 1));
          expect(
            failure,
            isA<NetworkException>()
                .having((e) => e.isTimeout, 'isTimeout', isTrue)
                .having(
                  (e) => e.message,
                  'message',
                  'Download timed out after 600s with 3 of 40 bytes received',
                ),
          );
          expect(bodyCancelled, isTrue);
        });
      });

      test('counts the wait for headers against the same deadline', () {
        fakeAsync((async) {
          final body = fakeTimeBody();
          stubStream(() async {
            await Future<void>.delayed(const Duration(seconds: 400));
            return ok(body.stream);
          });
          Object? failure;

          transport.download(uri).then<void>(
                (_) {},
                onError: (Object e) => failure = e,
              );
          async.elapse(const Duration(seconds: 600));

          expect(
            failure,
            isA<NetworkException>()
                .having((e) => e.isTimeout, 'isTimeout', isTrue),
          );
        });
      });

      test('sends nothing for a token already cancelled', () async {
        final token = CancelToken()..cancel('closed');

        await expectLater(
          transport.download(uri, cancelToken: token),
          throwsA(
            isA<CancelledException>()
                .having((e) => e.reason, 'reason', 'closed'),
          ),
        );
        verifyNever(
          () => mockClient.requestStream(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            cancelToken: any(named: 'cancelToken'),
          ),
        );
      });

      test('times out through a platform client that aborts', () {
        fakeAsync((async) {
          final throughClient = HttpTransport(
            client: DartHttpClient(client: _ResponselessClient()),
          );
          final caller = CancelToken();
          Object? failure;

          throughClient.download(uri, cancelToken: caller).then<void>(
                (_) {},
                onError: (Object e) => failure = e,
              );
          async.elapse(const Duration(seconds: 600));

          expect(
            failure,
            isA<NetworkException>()
                .having((e) => e.isTimeout, 'isTimeout', isTrue)
                .having(
                  (e) => e.message,
                  'message',
                  'Download timed out after 600s before the body started',
                ),
          );
          expect(caller.isCancelled, isFalse);
        });
      });

      test('times out a body of no stated size with the bytes received', () {
        fakeAsync((async) {
          final body = fakeTimeBody();
          stubStream(() async => ok(body.stream));
          Object? failure;

          transport.download(uri).then<void>(
                (_) {},
                onError: (Object e) => failure = e,
              );
          async.flushMicrotasks();
          body.add([1, 2, 3]);
          async.elapse(const Duration(seconds: 600));

          expect(
            failure,
            isA<NetworkException>().having(
              (e) => e.message,
              'message',
              'Download timed out after 600s with 3 bytes received',
            ),
          );
        });
      });

      test('uses a deadline the caller gives', () {
        fakeAsync((async) {
          stubStream(() async => ok(fakeTimeBody().stream));
          Object? failure;

          transport
              .download(uri, timeout: const Duration(seconds: 5))
              .then<void>(
                (_) {},
                onError: (Object e) => failure = e,
              );
          async.elapse(const Duration(seconds: 4));
          expect(failure, isNull);

          async.elapse(const Duration(seconds: 1));
          expect(
            failure,
            isA<NetworkException>()
                .having((e) => e.isTimeout, 'isTimeout', isTrue),
          );
        });
      });

      for (final (moment, failAt) in [
        ('the response starts', 0),
        ('a chunk', 1),
      ]) {
        test(
            'ends with the error onProgress throws at $moment, and releases '
            'the body', () async {
          var bodyCancelled = false;
          final body = StreamController<List<int>>(
            onCancel: () => bodyCancelled = true,
          );
          stubStream(() async => ok(body.stream));
          final thrown = StateError('progress failed');

          final download = expectLater(
            transport.download(
              uri,
              onProgress: (received, _) {
                if (received == failAt) throw thrown;
              },
            ),
            throwsA(same(thrown)),
          );
          await pumpEventQueue();
          body
            ..add([1])
            ..add([2]);

          await download;
          expect(bodyCancelled, isTrue);
        });
      }

      test('ends with the error the body fails with', () async {
        final body = StreamController<List<int>>();
        stubStream(() async => ok(body.stream));
        const dropped = NetworkException(message: 'connection reset');

        final download = transport.download(uri);
        await pumpEventQueue();
        body
          ..add([1])
          ..addError(dropped);

        await expectLater(download, throwsA(same(dropped)));
      });

      test('leaves no timer running once the download ends', () {
        fakeAsync((async) {
          final body = fakeTimeBody()..add([1]);
          unawaited(body.close());
          stubStream(() async => ok(body.stream));

          transport.download(uri);
          async.flushMicrotasks();

          expect(async.pendingTimers, isEmpty);
        });
      });
    });

    group('request - malformed response hardening', () {
      void stubResponse(HttpResponse response) {
        when(
          () => mockClient.request(
            any(),
            any(),
            headers: any(named: 'headers'),
            body: any(named: 'body'),
            timeout: any(named: 'timeout'),
          ),
        ).thenAnswer((_) async => response);
      }

      // 0xFF is never a valid leading UTF-8 byte.
      final invalidUtf8 = Uint8List.fromList([0xff, 0xfe, 0xff]);

      test(
        'non-UTF-8 error body preserves the status (ApiException), not a '
        'decode error that would defeat retry/re-auth classification',
        () async {
          stubResponse(HttpResponse(statusCode: 500, bodyBytes: invalidUtf8));
          await expectLater(
            transport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse('https://api.example.com'),
            ),
            throwsA(
              isA<ApiException>()
                  .having((e) => e.statusCode, 'statusCode', 500),
            ),
          );
        },
      );

      test('non-UTF-8 success body throws MalformedResponseException',
          () async {
        stubResponse(
          HttpResponse(
            statusCode: 200,
            bodyBytes: invalidUtf8,
            headers: const {'content-type': 'application/json'},
          ),
        );
        await expectLater(
          transport.request<Map<String, dynamic>>(
            'GET',
            Uri.parse('https://api.example.com'),
          ),
          throwsA(isA<MalformedResponseException>()),
        );
      });

      test(
        'undecodable JSON body throws MalformedResponseException whose message '
        'carries the underlying decode error',
        () async {
          stubResponse(textResponse(200, '{"broken": '));
          await expectLater(
            transport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse('https://api.example.com'),
            ),
            throwsA(
              isA<MalformedResponseException>().having(
                (e) => e.message,
                'message',
                contains('FormatException'),
              ),
            ),
          );
        },
      );

      test(
        'empty body with a non-nullable expected type throws '
        'MalformedResponseException',
        () async {
          stubResponse(emptyResponse(200));
          await expectLater(
            transport.request<Map<String, dynamic>>(
              'GET',
              Uri.parse('https://api.example.com'),
            ),
            throwsA(isA<MalformedResponseException>()),
          );
        },
      );

      test(
        'a SoliplexException from the fromJson mapper is not downgraded to '
        'MalformedResponseException',
        () async {
          stubResponse(
            HttpResponse(
              statusCode: 200,
              bodyBytes: Uint8List.fromList(utf8.encode('{"x": 1}')),
              headers: const {'content-type': 'application/json'},
            ),
          );
          await expectLater(
            transport.request<Room>(
              'GET',
              Uri.parse('https://api.example.com'),
              fromJson: (_) =>
                  throw const AuthException(message: 'boom', statusCode: 401),
            ),
            throwsA(isA<AuthException>()),
          );
        },
      );
    });
  });
}

/// Never answers. A request's abort trigger fails it the way http's clients
/// do.
class _ResponselessClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final pending = Completer<http.StreamedResponse>();
    if (request case http.Abortable(:final abortTrigger?)) {
      abortTrigger.whenComplete(
        () => pending.completeError(http.RequestAbortedException(request.url)),
      );
    }
    return pending.future;
  }
}
