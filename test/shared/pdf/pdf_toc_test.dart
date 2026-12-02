import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_toc.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_toc_panel.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdfrx_document_view.dart';

PdfOutlineNode _node(
  String title,
  PdfDest? dest, [
  List<PdfOutlineNode> children = const [],
]) =>
    PdfOutlineNode(title: title, dest: dest, children: children);

void main() {
  group('tocEntriesFromOutline', () {
    test('keeps titles, pages and nesting', () {
      final entries = tocEntriesFromOutline([
        _node('1 Introduction', const PdfDest(1, PdfDestCommand.fit, null), [
          _node('1.1 Scope', const PdfDest(2, PdfDestCommand.fit, null)),
        ]),
        _node('2 Method', const PdfDest(4, PdfDestCommand.fit, null)),
      ]);

      expect(entries, const [
        PdfTocEntry(
          title: '1 Introduction',
          page: 1,
          children: [PdfTocEntry(title: '1.1 Scope', page: 2)],
        ),
        PdfTocEntry(title: '2 Method', page: 4),
      ]);
    });

    test('takes the height an XYZ or FitH destination names', () {
      final entries = tocEntriesFromOutline([
        _node('XYZ', const PdfDest(3, PdfDestCommand.xyz, [72, 700, 0])),
        _node('XYZ, no top', const PdfDest(3, PdfDestCommand.xyz, [72])),
        _node('FitH', const PdfDest(5, PdfDestCommand.fitH, [512])),
        _node('FitBH', const PdfDest(5, PdfDestCommand.fitBH, [300])),
        _node('FitR', const PdfDest(6, PdfDestCommand.fitR, [0, 0, 9, 9])),
      ]);

      expect(entries.map((e) => e.top), [700, null, 512, 300, null]);
    });

    test('drops a node that leads nowhere, keeping its children', () {
      final entries = tocEntriesFromOutline([
        _node('Part I', null, [
          _node('Chapter 1', const PdfDest(2, PdfDestCommand.fit, null)),
        ]),
        _node('   ', const PdfDest(3, PdfDestCommand.fit, null), [
          _node('Chapter 2', const PdfDest(4, PdfDestCommand.fit, null)),
        ]),
      ]);

      expect(entries.map((e) => e.title), ['Chapter 1', 'Chapter 2']);
    });

    test('trims titles', () {
      final entries = tocEntriesFromOutline([
        _node('  Summary\n', const PdfDest(1, PdfDestCommand.fit, null)),
      ]);

      expect(entries.single.title, 'Summary');
    });
  });

  group('currentTocPath', () {
    const scope = PdfTocEntry(title: '1.1', page: 2);
    const results = PdfTocEntry(title: '1.2', page: 5);
    const intro = PdfTocEntry(
      title: '1',
      page: 2,
      children: [scope, results],
    );
    const method = PdfTocEntry(title: '2', page: 8);
    const entries = [intro, method];

    test('is the last heading started by the page, and its parents', () {
      expect(currentTocPath(entries, 3), [intro, scope]);
      expect(currentTocPath(entries, 5), [intro, results]);
      expect(currentTocPath(entries, 9), [method]);
    });

    test('is empty before the first heading', () {
      expect(currentTocPath(entries, 1), isEmpty);
    });
  });
}
