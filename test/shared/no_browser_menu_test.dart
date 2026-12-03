import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/no_browser_menu.dart';

void main() {
  late List<bool> blocked;

  setUp(() => blocked = []);

  Future<void> show(WidgetTester tester, {bool covered = true}) =>
      tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: covered
                ? NoBrowserMenu(
                    blockBrowserMenu: blocked.add,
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

  testWidgets('blocks the browser menu while the pointer is over it',
      (tester) async {
    await show(tester);
    final mouse = await mouseAt(tester, const Offset(300, 300));

    await mouse.moveTo(const Offset(50, 50));
    await tester.pump();
    expect(blocked, [true]);

    await mouse.moveTo(const Offset(300, 300));
    await tester.pump();
    expect(blocked, [true, false]);
  });

  testWidgets('unblocks the browser menu when it goes with the pointer over it',
      (tester) async {
    await show(tester);
    await mouseAt(tester, const Offset(50, 50));
    expect(blocked, [true]);

    await show(tester, covered: false);

    expect(blocked, [true, false]);
  });

  testWidgets('leaves the browser menu alone when it goes without the pointer',
      (tester) async {
    await show(tester);
    await mouseAt(tester, const Offset(300, 300));

    await show(tester, covered: false);

    expect(blocked, isEmpty);
  });
}
