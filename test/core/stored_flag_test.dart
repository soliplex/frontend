import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_frontend/src/core/stored_flag.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

const _loggerName = 'test.stored_flag';

/// Storage that refuses the write without throwing, as Android does when
/// `commit()` fails.
class _RefusingPrefs extends Fake implements SharedPreferences {
  @override
  Future<bool> setBool(String key, bool value) async => false;
}

StoredFlag _flag({Future<SharedPreferences> Function()? prefsFactory}) =>
    StoredFlag(
      key: 'test_flag',
      label: 'the test flag',
      logger: LogManager.instance.getLogger(_loggerName),
      prefsFactory: prefsFactory,
    );

StoredFlag _failing() =>
    _flag(prefsFactory: () => Future.error(StateError('prefs unavailable')));

/// Captures the flag's error records for the test.
Iterable<LogRecord> Function() _captureErrors() {
  final sink = MemorySink();
  LogManager.instance.addSink(sink);
  addTearDown(() => LogManager.instance.removeSink(sink));
  return () => sink.records.where(
        (r) => r.level == LogLevel.error && r.loggerName == _loggerName,
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('is off before anything is stored', () async {
    final errors = _captureErrors();
    final flag = _flag();

    await flag.load();

    expect(flag.isOn.value, isFalse);
    expect(errors(), isEmpty);
  });

  test('survives a restart', () async {
    await _flag().set(true);

    final restarted = _flag();
    await restarted.load();

    expect(restarted.isOn.value, isTrue);
  });

  test('a read failure leaves it off and names the flag', () async {
    final errors = _captureErrors();
    final flag = _failing();

    await flag.load();

    expect(flag.isOn.value, isFalse);
    expect(
      errors().map((r) => r.message),
      ['Failed to read the test flag; defaulting to off'],
    );
    expect(errors().map((r) => r.attributes), [
      {'key': 'test_flag'},
    ]);
  });

  test('a refused write still applies the value and reports it unsaved',
      () async {
    final errors = _captureErrors();
    final flag = _flag(prefsFactory: () async => _RefusingPrefs());

    final saved = await flag.set(true);

    expect(saved, isFalse);
    expect(flag.isOn.value, isTrue);
    expect(errors().map((r) => r.message), ['Failed to save the test flag']);
    expect(errors().map((r) => r.attributes), [
      {'key': 'test_flag', 'value': true},
    ]);
  });

  test('a write failure still applies the value and reports it unsaved',
      () async {
    final errors = _captureErrors();
    final flag = _failing();

    final saved = await flag.set(true);

    expect(saved, isFalse);
    expect(flag.isOn.value, isTrue);
    expect(errors().map((r) => r.message), ['Failed to save the test flag']);
    expect(errors().map((r) => r.attributes), [
      {'key': 'test_flag', 'value': true},
    ]);
  });
}
