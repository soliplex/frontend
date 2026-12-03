import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/pdf/heading_inference.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_document_view.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_toc.dart';

/// A block as the indexer reports one: [height] points tall, its top
/// [top] points up page [page], [left] points in. Heights and indents here
/// are those measured on the documents the inference was tuned on.
PdfTextBlock _block(
  String text, {
  int page = 1,
  double top = 700,
  double left = 72,
  double height = 10,
  double? width,
  String label = 'section_header',
}) =>
    PdfTextBlock(
      box: PdfPassageBox(
        page: page,
        left: left,
        top: top,
        right: left + (width ?? text.length * height * 0.6),
        bottom: top - height,
      ),
      text: text,
      label: label,
    );

/// The inferred tree as indented lines, for comparing at a glance.
List<String> _outline(List<PdfTocEntry> entries, [int depth = 0]) => [
      for (final entry in entries) ...[
        '${'  ' * depth}${entry.title}',
        ..._outline(entry.children, depth + 1),
      ],
    ];

void main() {
  group('inferHeadings', () {
    test('nests numbered headings by their numbering', () {
      // The DocBook release notes: numbering and sizes agree.
      final entries = inferHeadings([
        _block('Release Notes for the DocBook XSL', height: 17, left: 99),
        _block('Contents', page: 2, height: 12, left: 57),
        _block('1 Release Notes: 1.79.2', page: 10, height: 12, left: 57),
        _block('Some prose.', page: 10, top: 650, label: 'text'),
        _block('3 Release Notes: 1.79.1', page: 10, top: 600, height: 12),
        _block('3.1 Gentext', page: 10, top: 530, left: 57),
        _block('3.2 Common', page: 11, left: 57),
        _block('4 Release Notes: 1.79.0', page: 30, height: 12, left: 57),
        _block('4.1 Gentext', page: 31, left: 57),
      ]);

      expect(_outline(entries), [
        'Release Notes for the DocBook XSL',
        'Contents',
        '1 Release Notes: 1.79.2',
        '3 Release Notes: 1.79.1',
        '  3.1 Gentext',
        '  3.2 Common',
        '4 Release Notes: 1.79.0',
        '  4.1 Gentext',
      ]);
    });

    test('keeps an unnumbered heading at the top, holding nothing', () {
      final entries = inferHeadings([
        _block('2 Methods'),
        _block('2.1 Data', top: 650),
        _block('Example', top: 600),
        _block('2.2 Model', top: 550),
        _block('3 Results', top: 500),
      ]);

      expect(_outline(entries), [
        '2 Methods',
        '  2.1 Data',
        '  2.2 Model',
        'Example',
        '3 Results',
      ]);
    });

    test('keeps where each heading is', () {
      final entries = inferHeadings([
        _block('1 Scope', page: 3, top: 640),
        _block('2 Method', page: 5, top: 512),
      ]);

      expect(entries.map((e) => (e.page, e.top)), [(3, 640), (5, 512)]);
    });

    test('nests unnumbered headings by size, larger above smaller', () {
      final entries = inferHeadings([
        _block('Introduction', height: 14),
        _block('Background', top: 600, height: 11),
        _block('Prior work', top: 500, height: 11),
        _block('Method', page: 2, height: 14),
        _block('Setup', page: 2, top: 600, height: 11),
      ]);

      expect(_outline(entries), [
        'Introduction',
        '  Background',
        '  Prior work',
        'Method',
        '  Setup',
      ]);
    });

    test('keeps a lone largest heading at the top, holding nothing', () {
      final entries = inferHeadings([
        _block('A Report', height: 20),
        _block('Introduction', top: 600, height: 14),
        _block('Background', top: 500, height: 11),
        _block('Method', page: 2, height: 14),
      ]);

      expect(_outline(entries), [
        'A Report',
        'Introduction',
        '  Background',
        'Method',
      ]);
    });

    test('keeps a heading the indexer calls a title at the top', () {
      final entries = inferHeadings([
        _block('Handbook', label: 'title'),
        _block('Introduction', top: 600),
        _block('Method', top: 500),
      ]);

      expect(_outline(entries), ['Handbook', 'Introduction', 'Method']);
    });

    test('splits headings of one size by indent', () {
      // A man page: the subsections are a tenth smaller, too little to
      // tell, but 15 points further in.
      final entries = inferHeadings([
        _block('NAME', top: 749),
        _block('COMMAND LINE OPTIONS', top: 597),
        _block('Normal Options', top: 568, left: 87, height: 9),
        _block('Printer Tweaking Options', page: 2, top: 671, left: 87),
        _block('EXAMPLES', page: 2, top: 343),
      ]);

      expect(_outline(entries), [
        'NAME',
        'COMMAND LINE OPTIONS',
        '  Normal Options',
        '  Printer Tweaking Options',
        'EXAMPLES',
      ]);
    });

    test("treats OCR's jitter in height as one size", () {
      // The scan of the same man page: one level's boxes run 10 to 13.
      final entries = inferHeadings([
        _block('NAME', top: 751, left: 70, height: 12),
        _block('SYNOPSIS', top: 722, left: 71, height: 11),
        _block('DESCRIPTION', top: 692, left: 71, height: 10),
        _block('COMMAND LINE OPTIONS', top: 599, left: 71, height: 12),
        _block('Normal Options', top: 571, left: 84, height: 13),
        _block('Debugging Options', page: 2, top: 414, left: 86, height: 12),
        _block('EXAMPLES', page: 2, top: 345, left: 71, height: 11),
      ]);

      expect(_outline(entries), [
        'NAME',
        'SYNOPSIS',
        'DESCRIPTION',
        'COMMAND LINE OPTIONS',
        '  Normal Options',
        '  Debugging Options',
        'EXAMPLES',
      ]);
    });

    test('takes a lone outlying indent for a centred heading, not a tier', () {
      final entries = inferHeadings([
        _block('Introduction'),
        _block('Prose.', top: 650, width: 450, label: 'text'),
        _block('Abstract', top: 600, left: 260),
        _block('Method', top: 500),
        _block('Results', page: 2),
      ]);

      expect(
        _outline(entries),
        ['Introduction', 'Abstract', 'Method', 'Results'],
      );
    });

    test('goes by place on the page, not by the reading order given', () {
      // The indexer put the foot of the page first.
      final entries = inferHeadings([
        _block('COMMAND LINE OPTIONS', top: 700),
        _block('FILES', top: 245),
        _block('Printer Tweaking Options', top: 673, left: 87),
        _block('Debugging Options', top: 414, left: 87),
      ]);

      expect(_outline(entries), [
        'COMMAND LINE OPTIONS',
        '  Printer Tweaking Options',
        '  Debugging Options',
        'FILES',
      ]);
    });

    test('reads the left column before the right', () {
      final entries = inferHeadings([
        _block('Right', top: 750, left: 320),
        _block('Right prose.', top: 730, left: 320, width: 240, label: 'text'),
        _block('Left', top: 500, left: 40),
        _block('Left prose.', top: 480, left: 40, width: 240, label: 'text'),
      ]);

      expect(_outline(entries), ['Left', 'Right']);
    });

    test('leaves out what only looks like a heading', () {
      final entries = inferHeadings([
        _block('NAME'),
        _block('-p paper', top: 650, left: 108),
        _block('/usr/bin/foo2zjs', top: 640, left: 108),
        _block('3', top: 630),
        _block('foo2zjs(1)', top: 800, label: 'page_header'),
        _block('Prints a page.', top: 620, label: 'text'),
        _block('x' * 121, top: 610),
        // Four lines of text in a box labelled a heading.
        _block(
          'A paragraph the indexer took for a heading',
          top: 600,
          height: 40,
          width: 60,
        ),
        _block('EXAMPLES', top: 500),
      ]);

      expect(_outline(entries), ['NAME', 'EXAMPLES']);
    });

    test('leaves out a heading whose box has no finite size', () {
      // A coordinate past a double's range decodes from JSON as Infinity.
      final entries = inferHeadings([
        _block('NAME'),
        _block('Endless', top: 650, height: double.infinity),
        _block('Flat', top: 640, height: 0),
        _block('EXAMPLES', top: 500),
      ]);

      expect(_outline(entries), ['NAME', 'EXAMPLES']);
    });

    test('keeps a heading wrapped onto a second line at its size', () {
      final entries = inferHeadings([
        _block('Chapter one', height: 14),
        _block(
          'A section title long enough to wrap onto a second line',
          top: 600,
          height: 22,
          width: 180,
        ),
        _block('Chapter two', page: 2, height: 14),
      ]);

      expect(_outline(entries), [
        'Chapter one',
        '  A section title long enough to wrap onto a second line',
        'Chapter two',
      ]);
    });

    test('collapses runs of whitespace in titles', () {
      final entries = inferHeadings([
        _block('Getting\n  started'),
        _block('Next', top: 600),
      ]);

      expect(entries.first.title, 'Getting started');
    });

    test('gives nothing for fewer than two headings', () {
      expect(inferHeadings([_block('Lonely')]), isEmpty);
      expect(inferHeadings([_block('Prose', label: 'text')]), isEmpty);
      expect(inferHeadings(const []), isEmpty);
    });
  });

  group('linesIn', () {
    test('counts a heading that fits its width as one line', () {
      expect(linesIn(characters: 4, width: 33, height: 10), 1);
      expect(linesIn(characters: 40, width: 426, height: 17), 1);
    });

    test('counts a box too narrow for its text as more lines', () {
      expect(linesIn(characters: 47, width: 227, height: 22), 2);
    });
  });
}
