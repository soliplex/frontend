import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:soliplex_frontend/src/shared/pdf/textless_pages.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

const _source = 'rag-document:chat/rag/doc-1';
const _typed = 'A typed page, with plenty of text of its own.';

/// Stands in for pdfrx's document: its [pages] list is replaced page by page
/// as pages load, each load announced on [events], as pdfrx's progressive
/// loading does.
class _Document extends Fake implements PdfDocument {
  final _events = StreamController<PdfDocumentEvent>.broadcast();

  @override
  List<PdfPage> pages = [];

  @override
  Stream<PdfDocumentEvent> get events => _events.stream;

  /// Adds a page, loaded with [text], failing to read with [failure], or,
  /// with [loaded] false, a placeholder.
  void add({String? text, Object? failure, bool loaded = true}) => pages.add(
        _Page(
          this,
          pages.length + 1,
          text: text,
          failure: failure,
          isLoaded: loaded,
        ),
      );

  /// Replaces placeholder [pageNumber] with a loaded page carrying [text].
  void load(int pageNumber, {required String text}) {
    final page = _Page(this, pageNumber, text: text, isLoaded: true);
    pages[pageNumber - 1] = page;
    _events.add(
      PdfDocumentPageStatusChangedEvent(
        this,
        changes: {pageNumber: PdfPageStatusChange.modified(page: page)},
      ),
    );
  }

  Future<void> close() => _events.close();
}

class _Page extends Fake implements PdfPage {
  _Page(
    this.document,
    this.pageNumber, {
    required this.isLoaded,
    this.text,
    this.failure,
  });

  @override
  final PdfDocument document;
  @override
  final int pageNumber;
  @override
  final bool isLoaded;
  final String? text;
  final Object? failure;

  /// As pdfrx's own pages: an unloaded page has no text to give.
  @override
  Future<PdfPageRawText?> loadText() async {
    if (failure case final failure?) throw failure;
    if (!isLoaded) return null;
    return PdfPageRawText(text ?? '', const []);
  }
}

/// Lets pending futures and stream events run.
Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  late _Document document;
  late List<Set<int>> reports;
  late bool stopped;

  setUp(() {
    document = _Document();
    reports = [];
    stopped = false;
  });

  Future<void> scan() => findTextlessPages(
        document,
        source: _source,
        stopped: () => stopped,
        report: reports.add,
      );

  group('findTextlessPages', () {
    test('checks a page that loads after the scan starts', () async {
      document
        ..add(text: _typed)
        ..add(loaded: false);

      final scanning = scan();
      await _settle();
      document.load(2, text: '');
      await scanning;

      expect(reports, [
        {2},
      ]);
    });

    test('does not report a page that loads late with text', () async {
      document
        ..add(text: '')
        ..add(loaded: false);

      final scanning = scan();
      await _settle();
      document.load(2, text: _typed);
      await scanning;

      expect(reports, [
        {1},
      ]);
    });

    test('reports the pages after a typed first page', () async {
      document
        ..add(text: _typed)
        ..add(text: '')
        ..add(text: ' ')
        ..add(text: '7');

      await scan();

      expect(reports.last, {2, 3, 4});
    });

    test('reports each page as found, in a new set each time', () async {
      document
        ..add(text: '')
        ..add(text: _typed)
        ..add(text: '')
        ..add(text: '');

      await scan();

      expect(reports, [
        {1},
        {1, 3},
        {1, 3, 4},
      ]);
      expect(() => reports.first.add(9), throwsUnsupportedError);
    });

    test('stops when the document closes while a page loads', () async {
      document
        ..add(text: '')
        ..add(loaded: false)
        ..add(text: '');

      final scanning = scan();
      await _settle();
      await document.close();
      await scanning;

      expect(reports, [
        {1},
      ]);
    });

    test('stops once told to', () async {
      document
        ..add(text: '')
        ..add(text: '');
      void stopAfterFirst(Set<int> pages) {
        reports.add(pages);
        stopped = true;
      }

      await findTextlessPages(
        document,
        source: _source,
        stopped: () => stopped,
        report: stopAfterFirst,
      );

      expect(reports, [
        {1},
      ]);
    });

    group('a page whose text cannot be read', () {
      late MemorySink sink;

      setUp(() {
        sink = MemorySink();
        LogManager.instance.addSink(sink);
      });

      tearDown(LogManager.instance.reset);

      test('is skipped, the rest checked, and the first failure logged',
          () async {
        document
          ..add(failure: Exception('page text'))
          ..add(failure: StateError('page text'))
          ..add(text: '');

        await scan();

        expect(reports, [
          {3},
        ]);
        final record = sink.records.single;
        expect(record.level, LogLevel.warning);
        expect(record.error, isNull);
        expect(record.attributes['source'], _source);
        expect(record.attributes['page'], 1);
        expect(record.attributes['failure'], '_Exception');
      });

      test('is not logged once the scan is told to stop', () async {
        document.add(failure: StateError('page text'));
        stopped = true;

        await scan();

        expect(sink.records, isEmpty);
      });
    });
  });

  group('isTextless', () {
    test('counts fewer than 16 characters as no text', () {
      expect(isTextless('a' * 15), isTrue);
      expect(isTextless('a' * 16), isFalse);
    });

    test('leaves whitespace out of the count', () {
      expect(isTextless('${'a' * 15}\n \t'), isTrue);
      expect(isTextless(' \n\t '), isTrue);
      expect(isTextless(''), isTrue);
    });
  });
}
