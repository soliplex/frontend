import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/pdf/indexed_badge.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_document_view.dart';

void main() {
  group('showsIndexedBadge', () {
    final blocks = {
      2: [
        const PdfTextBlock(
          box: PdfPassageBox(
            page: 2,
            left: 10,
            top: 700,
            right: 110,
            bottom: 650,
          ),
          text: 'Indexed',
        ),
      ],
    };

    test('badges a page with indexed text while every block is marked', () {
      expect(showsIndexedBadge(blocks, framed: true, page: 2), isTrue);
    });

    test('leaves a page without indexed text unbadged', () {
      expect(showsIndexedBadge(blocks, framed: true, page: 1), isFalse);
    });

    test('shows no badge while the blocks are not marked', () {
      expect(showsIndexedBadge(blocks, framed: false, page: 2), isFalse);
    });

    test('shows no badge without blocks', () {
      expect(showsIndexedBadge(null, framed: true, page: 2), isFalse);
    });
  });

  group('IndexedBadge', () {
    testWidgets('lets a gesture on it reach the page under it', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => tapped = true,
                child: const SizedBox.expand(),
              ),
              const Positioned(left: 0, top: 0, child: IndexedBadge()),
            ],
          ),
        ),
      );

      await tester.tap(find.byType(IndexedBadge), warnIfMissed: false);

      expect(tapped, isTrue);
    });

    testWidgets('is still read by a screen reader', (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          const MaterialApp(home: Center(child: IndexedBadge())),
        );

        expect(find.bySemanticsLabel('Indexed: whole page'), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    });
  });
}
