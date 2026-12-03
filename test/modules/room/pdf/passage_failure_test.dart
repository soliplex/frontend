import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_client/soliplex_client.dart';
import 'package:soliplex_frontend/src/modules/room/pdf/passage_failure.dart';

void main() {
  group('isPermanentPassageFailure', () {
    for (final (name, failure) in <(String, Object)>[
      ('a missing passage', const NotFoundException(message: 'gone')),
      ('a forbidden one', const PermissionDeniedException(message: 'no')),
      ('a malformed answer', const MalformedResponseException(message: 'x')),
      (
        'a request refused as asked',
        const ApiException(statusCode: 422, message: 'bad ids'),
      ),
      ('a 400', const ApiException(statusCode: 400, message: 'bad')),
      ('an Error', StateError('bug')),
    ]) {
      test('is true for $name', () {
        expect(isPermanentPassageFailure(failure), isTrue);
      });
    }

    for (final (name, failure) in <(String, Object)>[
      ('a server error', const ApiException(statusCode: 500, message: 'x')),
      ('a timeout', const ApiException(statusCode: 408, message: 'slow')),
      ('a rate limit', const ApiException(statusCode: 429, message: 'slow')),
      ('an expired session', const AuthException(message: 'expired')),
      ('a lost connection', const NetworkException(message: 'offline')),
      ('any other Exception', const FormatException('x')),
    ]) {
      test('is false for $name', () {
        expect(isPermanentPassageFailure(failure), isFalse);
      });
    }
  });
}
