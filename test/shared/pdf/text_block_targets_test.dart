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
    const blockRects = [
      Rect.fromLTRB(2, 10, 9, 50),
      Rect.fromLTRB(60, 60, 99, 100),
    ];
    const targets = [
      Rect.fromLTRB(10, 10, 34, 50),
      Rect.fromLTRB(100, 60, 124, 100),
    ];

    Future<List<PdfTextBlock>> pumpTargets(
      WidgetTester tester, {
      List<Rect> blockRects = blockRects,
      List<Rect> targets = targets,
      void Function(PdfTextBlock block)? onTap,
    }) async {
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
                blockRects: blockRects,
                targets: targets,
                onTap: onTap ?? opened.add,
              ),
            ),
          ),
        ),
      );
      return opened;
    }

    test('refuses targets that do not line up with the blocks', () {
      expect(
        () => TextBlockTargets(
          blocks: blocks,
          blockRects: blockRects,
          targets: const [],
          onTap: (_) {},
        ),
        throwsAssertionError,
      );
      expect(
        () => TextBlockTargets(
          blocks: blocks,
          blockRects: const [],
          targets: targets,
          onTap: (_) {},
        ),
        throwsAssertionError,
      );
    });

    Rect buttonRect(String label) =>
        find.semantics.byLabel(label).evaluate().single.rect;

    testWidgets('gives a screen reader a button over each block and target', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await pumpTargets(tester);

        expect(buttonRect('First block'), const Rect.fromLTRB(2, 10, 34, 50));
        expect(
          buttonRect('Second block'),
          const Rect.fromLTRB(60, 60, 124, 100),
        );
        final node = find.semantics.byLabel('First block').evaluate().single;
        expect(node.flagsCollection.isButton, isTrue);
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('keeps a button over a block whose target is empty', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        await pumpTargets(
          tester,
          blockRects: const [
            Rect.fromLTRB(10, 100, 50, 120),
            Rect.fromLTRB(60, 60, 99, 100),
          ],
          // A target of no width, which leaves the button the block's.
          targets: const [
            Rect.fromLTRB(51, 100, 51, 120),
            Rect.fromLTRB(100, 60, 124, 100),
          ],
        );

        expect(
          buttonRect('First block'),
          const Rect.fromLTRB(10, 100, 51, 120),
        );
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('moves each button with its block and target', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        void open(PdfTextBlock _) {}
        await pumpTargets(tester, onTap: open);
        await pumpTargets(
          tester,
          blockRects: [for (final r in blockRects) r.translate(30, 0)],
          targets: [for (final r in targets) r.translate(30, 0)],
          onTap: open,
        );

        expect(buttonRect('First block'), const Rect.fromLTRB(32, 10, 64, 50));
      } finally {
        semantics.dispose();
      }
    });

    testWidgets("opens a block through the latest tap callback", (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        final first = <PdfTextBlock>[];
        final latest = <PdfTextBlock>[];
        await pumpTargets(tester, onTap: first.add);
        await pumpTargets(tester, onTap: latest.add);

        tester.semantics.tap(find.semantics.byLabel('Second block'));

        expect(first, isEmpty);
        expect(latest, [blocks[1]]);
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
                  blockRects: blockRects,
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
