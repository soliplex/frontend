import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_frontend/src/modules/auth/inactivity_logout_storage.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

/// Storage that refuses a write without throwing, as Android does when its
/// commit fails.
class _RefusingPreferences extends Fake implements SharedPreferences {
  @override
  Future<bool> setBool(String key, bool value) async => false;

  @override
  Future<bool> remove(String key) async => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LocalInactivityLogoutFlagStorage', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('isMarked returns false when the flag was never set', () async {
      final storage = LocalInactivityLogoutFlagStorage();

      expect(await storage.isMarked('server-a'), isFalse);
    });

    test('mark sets the flag so isMarked returns true', () async {
      final storage = LocalInactivityLogoutFlagStorage();

      await storage.mark('server-a');

      expect(await storage.isMarked('server-a'), isTrue);
    });

    test('isMarked does not clear the flag', () async {
      final storage = LocalInactivityLogoutFlagStorage();

      await storage.mark('server-a');
      await storage.isMarked('server-a');

      expect(await storage.isMarked('server-a'), isTrue);
    });

    test('clear removes the flag', () async {
      final storage = LocalInactivityLogoutFlagStorage();

      await storage.mark('server-a');
      await storage.clear('server-a');

      expect(await storage.isMarked('server-a'), isFalse);
    });

    test('flags are scoped per server id', () async {
      final storage = LocalInactivityLogoutFlagStorage();

      await storage.mark('server-a');

      expect(await storage.isMarked('server-b'), isFalse);
      expect(await storage.isMarked('server-a'), isTrue);
    });

    test('logs a write that the platform refuses', () async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final storage = LocalInactivityLogoutFlagStorage(
        prefsFactory: () async => _RefusingPreferences(),
      );

      await storage.mark('server-a');
      await storage.clear('server-a');

      expect(
        [for (final record in sink.records) record.level],
        [LogLevel.error, LogLevel.error],
      );
    });

    group('degrades gracefully when the storage layer throws', () {
      // A thrown PlatformException from SharedPreferences must not wedge
      // the auth flow (isMarked runs before sign-in) or surface as an
      // error (mark/clear are best-effort side effects).
      LocalInactivityLogoutFlagStorage failing() =>
          LocalInactivityLogoutFlagStorage(
            prefsFactory: () => Future.error(StateError('prefs unavailable')),
          );

      test('isMarked returns false instead of throwing', () async {
        expect(await failing().isMarked('server-a'), isFalse);
      });

      test('mark completes without throwing', () async {
        await expectLater(failing().mark('server-a'), completes);
      });

      test('clear completes without throwing', () async {
        await expectLater(failing().clear('server-a'), completes);
      });
    });
  });
}
