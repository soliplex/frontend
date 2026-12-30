import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_frontend/src/core/inactivity/last_activity.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

const _limit = Duration(minutes: 15);
final _start = DateTime.utc(2026, 1, 1, 12);

T _at<T>(Duration sinceStart, T Function() body) =>
    withClock(Clock.fixed(_start.add(sinceStart)), body);

/// Storage that refuses a write without throwing, as Android does when its
/// commit fails.
class _RefusingPreferences extends Fake implements SharedPreferences {
  @override
  Future<bool> setInt(String key, int value) async => false;
}

/// What the next start of the app reads.
Future<LastActivity> _restarted() async {
  final activity = LastActivity();
  await activity.load();
  return activity;
}

void main() {
  late MemorySink sink;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    sink = MemorySink();
    LogManager.instance.addSink(sink);
  });

  tearDown(() => LogManager.instance.removeSink(sink));

  test('is past the limit once the whole limit has gone by', () {
    final activity = LastActivity();
    _at(Duration.zero, activity.record);

    expect(
      _at(_limit - const Duration(seconds: 1), () => activity.isPast(_limit)),
      isFalse,
    );
    expect(_at(_limit, () => activity.isPast(_limit)), isTrue);
  });

  test('an unreadable time is past the limit, and the failure is logged',
      () async {
    final activity = LastActivity(
      prefsFactory: () async => throw Exception('store unavailable'),
    );

    await _at(Duration.zero, activity.load);

    expect(_at(Duration.zero, () => activity.isPast(_limit)), isTrue);
    expect(sink.records.single.level, LogLevel.error);
    expect(sink.records.single.error, isNull);
  });

  test('a time over a minute in the future is past the limit', () {
    final activity = LastActivity();
    _at(const Duration(seconds: 61), activity.record);

    expect(_at(Duration.zero, () => activity.isPast(_limit)), isTrue);
  });

  test('a time up to a minute in the future is not past the limit', () {
    final activity = LastActivity();
    _at(const Duration(seconds: 60), activity.record);

    expect(_at(Duration.zero, () => activity.isPast(_limit)), isFalse);
  });

  test('saves again only after the save interval', () async {
    final activity = LastActivity();
    _at(Duration.zero, activity.record);
    await pumpEventQueue();
    const soon = Duration(seconds: 29);
    _at(soon, activity.record);
    await pumpEventQueue();

    expect(activity.at, _start.add(soon));
    expect((await _restarted()).at!.isAtSameMomentAs(_start), isTrue);

    const later = Duration(seconds: 30);
    _at(later, activity.record);
    await pumpEventQueue();

    expect(
      (await _restarted()).at!.isAtSameMomentAs(_start.add(later)),
      isTrue,
    );
  });

  test('saves after the clock moves back', () async {
    final activity = LastActivity();
    _at(const Duration(seconds: 20), activity.record);
    await pumpEventQueue();
    _at(Duration.zero, activity.record);
    await pumpEventQueue();

    expect((await _restarted()).at!.isAtSameMomentAs(_start), isTrue);
  });

  test('logs a failed save', () async {
    final activity = LastActivity(
      prefsFactory: () async => throw Exception('store unavailable'),
    );

    activity.record();
    await pumpEventQueue();

    expect(sink.records.single.level, LogLevel.error);
    expect(sink.records.single.error, isNull);
  });

  test('logs a save that the platform refuses', () async {
    final activity = LastActivity(
      prefsFactory: () async => _RefusingPreferences(),
    );

    activity.record();
    await pumpEventQueue();

    expect(sink.records.single.level, LogLevel.error);
  });
}
