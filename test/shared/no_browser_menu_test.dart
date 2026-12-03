import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/no_browser_menu.dart';

void main() {
  late List<bool> browserMenu;

  setUp(() => browserMenu = []);

  Future<void> show(WidgetTester tester, {bool covered = true}) =>
      tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: covered
                ? NoBrowserMenu(
                    setBrowserMenu: browserMenu.add,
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
}
