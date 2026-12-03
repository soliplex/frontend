import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_document_view.dart';

void main() {
  group('pagesInDocument', () {
    test('keeps the pages the document has, first and last included', () {
      expect(pagesInDocument({1, 3, 5}, pageCount: 5), {1, 3, 5});
    });

    test('drops pages outside the document', () {
      expect(pagesInDocument({0, 2, 6, 99}, pageCount: 5), {2});
    });

    test('shows every page when none of those named exists', () {
      expect(pagesInDocument({0, 6}, pageCount: 5), isNull);
      expect(pagesInDocument({}, pageCount: 5), isNull);
    });

    test('shows every page when asked to', () {
      expect(pagesInDocument(null, pageCount: 5), isNull);
    });
  });

  group('PdfPassage.inDocument', () {
    PdfPassageBox box(int page) =>
        PdfPassageBox(page: page, left: 0, top: 10, right: 10, bottom: 0);

    test('keeps the boxes on pages the document has, first and last', () {
      final passage = PdfPassage(
        anchor: [box(1), box(0), box(5)],
        context: [box(6), box(3)],
      );

      expect(
        passage.inDocument(5),
        PdfPassage(anchor: [box(1), box(5)], context: [box(3)]),
      );
    });

    test('keeps context the document has when its anchor is all off it', () {
      final kept =
          PdfPassage(anchor: [box(9)], context: [box(4)]).inDocument(5);

      expect(kept, PdfPassage(anchor: const [], context: [box(4)]));
      expect(kept?.firstPage, 4);
    });

    test('is null when the document has none of its pages', () {
      expect(
        PdfPassage(anchor: [box(6)], context: [box(0)]).inDocument(5),
        isNull,
      );
    });
  });

  group('PdfViewStatus', () {
    const status = PdfViewStatus(
      pageNumber: 2,
      pageCount: 9,
      hasSelection: true,
      searching: true,
      matchCount: 4,
      currentMatch: 1,
    );

    test('copyWith changes only what it is given', () {
      expect(status.copyWith(), status);
      expect(status.copyWith(pageNumber: 3).pageNumber, 3);
      expect(status.copyWith(pageCount: 10).pageCount, 10);
      expect(status.copyWith(hasSelection: false).hasSelection, isFalse);
      expect(status.copyWith(searching: false).searching, isFalse);
      expect(status.copyWith(matchCount: 0).matchCount, 0);
      expect(status.copyWith(pageNumber: 3).matchCount, 4);
    });

    test('copyWith can clear the current match', () {
      expect(status.copyWith(currentMatch: () => null).currentMatch, isNull);
      expect(status.copyWith(currentMatch: () => 3).currentMatch, 3);
    });

    test('keeps the textless pages it is given from later change', () {
      final pages = {2};
      final copied = status.copyWith(textlessPages: pages);

      pages.add(3);

      expect(copied.textlessPages, {2});
      expect(() => copied.textlessPages.add(4), throwsUnsupportedError);
    });

    test('is equal by value', () {
      const same = PdfViewStatus(
        pageNumber: 2,
        pageCount: 9,
        hasSelection: true,
        searching: true,
        matchCount: 4,
        currentMatch: 1,
      );
      expect(status, same);
      expect(status.hashCode, same.hashCode);
      expect(status, isNot(status.copyWith(matchCount: 5)));
    });
  });

  test('a request opens from bytes or from a URI, not both', () {
    PdfDocumentViewRequest request({Uint8List? bytes, Uri? uri}) =>
        PdfDocumentViewRequest(
          bytes: bytes,
          uri: uri,
          sourceName: 'x',
          onReady: (_) {},
          onLoadFailed: (_, __) {},
          passwordProvider: () => null,
        );

    expect(() => request(bytes: Uint8List(1)), returnsNormally);
    expect(
        () => request(uri: Uri.parse('https://e.com/a.pdf')), returnsNormally);
    expect(() => request(), throwsAssertionError);
    expect(
      () => request(bytes: Uint8List(1), uri: Uri.parse('https://e.com/a.pdf')),
      throwsAssertionError,
    );
  });
}
