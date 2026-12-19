import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_document_view.dart';
import 'package:soliplex_frontend/src/shared/pdf/text_block_targets.dart';

PdfTextBlock _block(String text) => PdfTextBlock(
      box: const PdfPassageBox(
        page: 1,
        left: 0,
        top: 100,
        right: 100,
        bottom: 0,
      ),
      text: text,
    );

void main() {
  group('textBlockAt', () {
    const first = Rect.fromLTWH(10, 10, 24, 40);
    const second = Rect.fromLTWH(100, 10, 24, 40);

    test('finds the target under a point', () {
      expect(textBlockAt(const [first, second], const Offset(110, 20)), 1);
    });

    test('is null off every target', () {
      expect(textBlockAt(const [first, second], const Offset(60, 20)), isNull);
    });

    test('takes the last of two targets that overlap', () {
      const over = Rect.fromLTWH(20, 10, 24, 40);
      expect(textBlockAt(const [first, over], const Offset(25, 20)), 1);
    });
  });

  group('TextBlockTargets', () {
    final blocks = [_block('First block'), _block('Second block')];
    const targets = [
      Rect.fromLTWH(10, 10, 24, 40),
      Rect.fromLTWH(100, 60, 24, 40),
    ];

    Future<List<PdfTextBlock>> pumpTargets(WidgetTester tester) async {
      final opened = <PdfTextBlock>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 200,
              height: 200,
              child: TextBlockTargets(
                blocks: blocks,
                targets: targets,
                onTap: opened.add,
              ),
            ),
          ),
        ),
      );
      return opened;
    }

    testWidgets('gives a screen reader a button at each target', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await pumpTargets(tester);

        for (final (i, block) in blocks.indexed) {
          final node = find.semantics.byLabel(block.text).evaluate().single;
          expect(node.rect, targets[i]);
          expect(node.flagsCollection.isButton, isTrue);
        }
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('moves each button with its target', (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await pumpTargets(tester);
        const moved = [
          Rect.fromLTWH(40, 10, 24, 40),
          Rect.fromLTWH(130, 60, 24, 40),
        ];
        await tester.pumpWidget(
          MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 200,
                height: 200,
                child: TextBlockTargets(
                  blocks: blocks,
                  targets: moved,
                  onTap: (_) {},
                ),
              ),
            ),
          ),
        );

        final node = find.semantics.byLabel('First block').evaluate().single;
        expect(node.rect, moved.first);
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('lets a tap off every target reach the page under it', (
      tester,
    ) async {
      var pageTapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => pageTapped = true,
                child: const SizedBox.expand(),
              ),
              Positioned(
                left: 0,
                top: 0,
                width: 200,
                height: 200,
                child: TextBlockTargets(
                  blocks: blocks,
                  targets: targets,
                  onTap: (_) {},
                ),
              ),
            ],
          ),
        ),
      );

      await tester.tapAt(const Offset(60, 20));

      expect(pageTapped, isTrue);
    });

    testWidgets("opens a block from its button's tap action", (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final opened = await pumpTargets(tester);

        tester.semantics.tap(find.semantics.byLabel('Second block'));

        expect(opened, [blocks[1]]);
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('shows a hand only over a target', (tester) async {
      await pumpTargets(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(150, 150));
      MouseCursor cursor() =>
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1)!;

      await mouse.moveTo(const Offset(20, 20));
      await tester.pump();
      expect(cursor(), SystemMouseCursors.click);

      await mouse.moveTo(const Offset(60, 20));
      await tester.pump();
      expect(cursor(), isNot(SystemMouseCursors.click));
    });
  });
}
