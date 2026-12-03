import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/no_browser_menu.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

void main() {
  late List<bool> browserMenu;

  setUp(() => browserMenu = []);

  Future<void> recordBrowserMenu(bool enabled) async =>
      browserMenu.add(enabled);

  Future<void> show(
    WidgetTester tester, {
    bool covered = true,
    Future<void> Function(bool enabled)? setBrowserMenu,
  }) =>
      tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: covered
                ? NoBrowserMenu(
                    setBrowserMenu: setBrowserMenu ?? recordBrowserMenu,
                    child: const SizedBox(width: 100, height: 100),
                  )
                : const SizedBox(width: 100, height: 100),
          ),
        ),
      );

  Future<TestGesture> mouseAt(WidgetTester tester, Offset at) async {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: at);
    await tester.pump();
    return mouse;
  }

  testWidgets('turns the browser menu off while the pointer is over it',
      (tester) async {
    await show(tester);
    final mouse = await mouseAt(tester, const Offset(300, 300));

    await mouse.moveTo(const Offset(50, 50));
    await tester.pump();
    expect(browserMenu, [false]);

    await mouse.moveTo(const Offset(300, 300));
    await tester.pump();
    expect(browserMenu, [false, true]);
  });

  testWidgets(
      'turns the browser menu back on when it goes with the pointer '
      'over it', (tester) async {
    await show(tester);
    await mouseAt(tester, const Offset(50, 50));
    expect(browserMenu, [false]);

    await show(tester, covered: false);

    expect(browserMenu, [false, true]);
  });

  testWidgets('leaves the browser menu alone when it goes without the pointer',
      (tester) async {
    await show(tester);
    await mouseAt(tester, const Offset(300, 300));

    await show(tester, covered: false);

    expect(browserMenu, isEmpty);
  });

  testWidgets('logs a failure to turn the browser menu off', (tester) async {
    final sink = MemorySink();
    LogManager.instance.addSink(sink);
    addTearDown(LogManager.instance.reset);
    final failure = PlatformException(code: 'unavailable');
    await show(tester, setBrowserMenu: (_) async => throw failure);

    await mouseAt(tester, const Offset(50, 50));

    final record = sink.records.single;
    expect(record.level, LogLevel.warning);
    expect(record.message, 'Turning the browser menu off failed');
    expect(record.error, same(failure));
  });

  testWidgets('logs a failure to turn the browser menu back on as it goes',
      (tester) async {
    final sink = MemorySink();
    LogManager.instance.addSink(sink);
    addTearDown(LogManager.instance.reset);
    final failure = PlatformException(code: 'unavailable');
    await show(
      tester,
      setBrowserMenu: (enabled) async {
        if (enabled) throw failure;
      },
    );
    await mouseAt(tester, const Offset(50, 50));

    await show(tester, covered: false);

    final record = sink.records.single;
    expect(record.level, LogLevel.warning);
    expect(record.message, 'Turning the browser menu on failed');
    expect(record.error, same(failure));
  });
}
