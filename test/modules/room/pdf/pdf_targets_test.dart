import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:soliplex_client/soliplex_client.dart';
import 'package:soliplex_frontend/src/modules/room/file_source.dart';
import 'package:soliplex_frontend/src/modules/room/pdf/pdf_quote.dart';
import 'package:soliplex_frontend/src/modules/room/pdf/pdf_targets.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_source.dart';

import '../../../helpers/fakes.dart';

class _MockApi extends Mock implements SoliplexApi {}

/// Answers every text request with one block whose text is the request, as
/// room/database/document.
class _EchoTextApi extends FakeSoliplexApi {
  @override
  Future<DocumentText> getDocumentText(
    String roomId,
    String documentId, {
    String? database,
    CancelToken? cancelToken,
  }) async =>
      DocumentText(
        documentId: documentId,
        blocks: [
          DocumentTextBlock(
            box:
                const PassageBox(page: 2, left: 1, top: 9, right: 5, bottom: 3),
            text: '$roomId/$database/$documentId',
            label: 'text',
          ),
        ],
      );
}

/// Answers every text request with one block per entry of [texts].
class _TextApi extends FakeSoliplexApi {
  _TextApi(this.texts);

  final List<String> texts;

  @override
  Future<DocumentText> getDocumentText(
    String roomId,
    String documentId, {
    String? database,
    CancelToken? cancelToken,
  }) async =>
      DocumentText(
        documentId: documentId,
        blocks: [
          for (final text in texts)
            DocumentTextBlock(
              box: const PassageBox(
                page: 1,
                left: 0,
                top: 10,
                right: 10,
                bottom: 0,
              ),
              text: text,
              label: 'text',
            ),
        ],
      );
}

SourceReference _cited(
  String chunkId, {
  String documentId = 'doc-1',
  String? database = 'notes',
}) =>
    SourceReference(
      documentId: documentId,
      documentUri: 'file:///srv/notes.pdf',
      content: 'Passage $chunkId',
      chunkId: chunkId,
      documentTitle: 'notes.pdf',
      database: database,
    );

void main() {
  final server = Uri.parse('https://chat.example.com');

  group('pdfTargetForHref', () {
    test("opens the server's room upload route as that upload", () {
      final target = pdfTargetForHref(
        'https://chat.example.com/api/v1/uploads/room-1/file/brief.pdf',
        serverUrl: server,
      );
      expect(
        target,
        const RoomUploadPdf(roomId: 'room-1', filename: 'brief.pdf'),
      );
    });

    test("opens the server's thread upload route as that upload", () {
      final target = pdfTargetForHref(
        'https://chat.example.com/api/v1/uploads/r/thread/t/file/a%20b.pdf',
        serverUrl: server,
      );
      expect(
        target,
        const ThreadUploadPdf(roomId: 'r', threadId: 't', filename: 'a b.pdf'),
      );
    });

    test('an upload route on another origin is only a link', () {
      for (final href in [
        'https://evil.example.com/api/v1/uploads/r/file/a.pdf',
        'http://chat.example.com/api/v1/uploads/r/file/a.pdf',
        'https://chat.example.com:8443/api/v1/uploads/r/file/a.pdf',
      ]) {
        expect(pdfTargetForHref(href, serverUrl: server), isA<LinkPdf>(),
            reason: href);
      }
    });

    test('any other http(s) PDF is a public link', () {
      final target = pdfTargetForHref('https://arxiv.org/pdf/2401.1.PDF',
          serverUrl: server);
      expect(target, isA<LinkPdf>());
      expect(target!.title, '2401.1.PDF');
    });

    test('leaves everything else to the browser', () {
      for (final href in [
        'https://example.com/page.html',
        'https://example.com/a.pdf.html',
        'mailto:someone@example.com',
        'file:///etc/a.pdf',
        'not a url %%%',
      ]) {
        expect(pdfTargetForHref(href, serverUrl: server), isNull, reason: href);
      }
    });
  });

  group('targets', () {
    test('are equal when they name the same file', () {
      expect(
        const RoomUploadPdf(roomId: 'r', filename: 'a.pdf'),
        const RoomUploadPdf(roomId: 'r', filename: 'a.pdf'),
      );
      expect(
        const RoomUploadPdf(roomId: 'r', filename: 'a.pdf'),
        isNot(const ThreadUploadPdf(
            roomId: 'r', threadId: 't', filename: 'a.pdf')),
      );
    });

    test("a link's key leaves out its query", () {
      final link = LinkPdf(Uri.parse('https://e.com/a.pdf?token=secret'));
      expect(link.key, 'link:e.com/a.pdf');
    });

    test('only thread files are thread-scoped', () {
      final file = WorkdirFile(
        filename: 'out/report.pdf',
        url: Uri.parse('https://e.com/x'),
      );
      expect(
        WorkdirPdf(roomId: 'r', threadId: 't', file: file).isThreadScoped,
        isTrue,
      );
      expect(
        const ThreadUploadPdf(roomId: 'r', threadId: 't', filename: 'a')
            .isThreadScoped,
        isTrue,
      );
      expect(
        const RoomUploadPdf(roomId: 'r', filename: 'a').isThreadScoped,
        isFalse,
      );
      expect(LinkPdf(Uri.parse('https://e.com/a.pdf')).isThreadScoped, isFalse);
      expect(
        const RagDocumentPdf(roomId: 'r', documentId: 'doc-1', title: 'x')
            .isThreadScoped,
        isFalse,
      );
    });
  });

  group('pdfTargetFor', () {
    test('a room upload opens as that room upload', () {
      final file =
          FileUpload(filename: 'a.pdf', url: Uri.parse('https://x/a.pdf'));
      expect(
        pdfTargetFor(const RoomUploadSource(roomId: 'r'), file),
        const RoomUploadPdf(roomId: 'r', filename: 'a.pdf'),
      );
    });

    test('a thread upload opens as that thread upload', () {
      final file =
          FileUpload(filename: 'a.pdf', url: Uri.parse('https://x/a.pdf'));
      expect(
        pdfTargetFor(
            const ThreadUploadSource(roomId: 'r', threadId: 't'), file),
        const ThreadUploadPdf(roomId: 'r', threadId: 't', filename: 'a.pdf'),
      );
    });

    test('a workspace file opens as that workspace file, titled by its name',
        () {
      final file = WorkdirFile(
        filename: 'out/a.pdf',
        url: Uri.parse('https://x/out/a.pdf'),
        sizeBytes: 7,
      );
      final target = pdfTargetFor(
        const WorkspaceFileSource(roomId: 'r', threadId: 't'),
        file,
      );
      expect(target, WorkdirPdf(roomId: 'r', threadId: 't', file: file));
      expect(target.title, 'a.pdf');
    });
  });

  group('fileSourceOf', () {
    final file = WorkdirFile(
      filename: 'out/a.pdf',
      url: Uri.parse('https://x/out/a.pdf'),
      sizeBytes: 7,
    );

    for (final source in const <FileSource>[
      RoomUploadSource(roomId: 'r'),
      ThreadUploadSource(roomId: 'r', threadId: 't'),
      WorkspaceFileSource(roomId: 'r', threadId: 't'),
    ]) {
      test('finds the ${source.runtimeType} a file opened from', () {
        expect(fileSourceOf(pdfTargetFor(source, file)), source);
      });
    }

    test('finds none for a link', () {
      expect(fileSourceOf(LinkPdf(Uri.parse('https://x/a.pdf'))), isNull);
    });
  });

  group('pdfViewerSourceFor', () {
    late _MockApi api;
    final bytes = Uint8List.fromList([1]);

    CancelToken? sentToken;

    setUp(() {
      api = _MockApi();
      sentToken = null;
    });

    /// Answers a file fetch with [bytes], after reporting 1 byte of 2, and
    /// keeps the token it was sent.
    Future<Uint8List> reportOneOfTwo(Invocation invocation) async {
      sentToken = invocation.namedArguments[#cancelToken] as CancelToken?;
      (invocation.namedArguments[#onProgress] as DownloadProgress?)?.call(1, 2);
      return bytes;
    }

    /// Expects [source] to fetch [bytes], pass on the progress reported, and
    /// send the viewer's token.
    Future<void> expectFetch(PdfViewerSource source) async {
      final progress = <(int, int?)>[];
      final token = CancelToken();
      final fetched = await (source.load as PdfLoadBytes).fetch(
        (received, total) => progress.add((received, total)),
        token,
      );
      expect(fetched, bytes);
      expect(progress, [(1, 2)]);
      expect(sentToken, same(token));
    }

    test('fetches a room upload through the API', () async {
      when(
        () => api.getRoomUploadFile(
          'r',
          'a.pdf',
          cancelToken: any(named: 'cancelToken'),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer(reportOneOfTwo);
      final source = pdfViewerSourceFor(
        const RoomUploadPdf(roomId: 'r', filename: 'a.pdf'),
        api,
      );
      expect(source.title, 'a.pdf');
      expect(source.origin, 'Room upload');
      await expectFetch(source);
    });

    test("fetches a cited document from the room's RAG database", () async {
      when(
        () => api.getRagDocumentFile(
          'r',
          'doc-1',
          database: 'notes',
          cancelToken: any(named: 'cancelToken'),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer(reportOneOfTwo);
      final source = pdfViewerSourceFor(
        CitationPdfTarget.opened(_cited('c1'), const [], roomId: 'r'),
        api,
      );
      expect(source.title, 'notes.pdf');
      expect(source.origin, 'Cited document');
      expect(source.cacheKey, 'cited-document:r/notes/doc-1');
      // CitationPdfViewer shows a citation's pages when its file is gone.
      expect(source.whenGone, isNull);
      await expectFetch(source);
    });

    test("fetches a listed document from the room's RAG database", () async {
      when(
        () => api.getRagDocumentFile(
          'r',
          'doc-1',
          cancelToken: any(named: 'cancelToken'),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer(reportOneOfTwo);
      final source = pdfViewerSourceFor(
        const RagDocumentPdf(roomId: 'r', documentId: 'doc-1', title: 'a.pdf'),
        api,
      );
      expect(source.title, 'a.pdf');
      expect(source.origin, 'Room document');
      expect(source.whenGone, (
        heading: 'No PDF of this document is available',
        detail: 'The document may have been removed, its original may not '
            'have been kept, or this server may not serve document files.',
      ));
      await expectFetch(source);
    });

    test('fetches a thread upload through the API', () async {
      when(
        () => api.getThreadUploadFile(
          'r',
          't',
          'a.pdf',
          cancelToken: any(named: 'cancelToken'),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer(reportOneOfTwo);
      final source = pdfViewerSourceFor(
        const ThreadUploadPdf(roomId: 'r', threadId: 't', filename: 'a.pdf'),
        api,
      );
      expect(source.origin, 'Thread upload');
      await expectFetch(source);
    });

    test('fetches a workspace file by its path, and knows its size', () async {
      when(
        () => api.getThreadWorkdirFile(
          'r',
          't',
          'out/report.pdf',
          cancelToken: any(named: 'cancelToken'),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer(reportOneOfTwo);
      final file = WorkdirFile(
        filename: 'out/report.pdf',
        url: Uri.parse('https://e.com/x'),
        sizeBytes: 2048,
      );
      final source = pdfViewerSourceFor(
        WorkdirPdf(roomId: 'r', threadId: 't', file: file),
        api,
      );
      expect(source.title, 'report.pdf');
      expect(source.sizeBytes, 2048);
      await expectFetch(source);
    });

    test('loads a link as itself, naming its host', () {
      final uri = Uri.parse('https://arxiv.org/pdf/x.pdf');
      final source = pdfViewerSourceFor(LinkPdf(uri), api);
      expect(source.origin, 'Linked from arxiv.org');
      expect((source.load as PdfLoadUri).uri, uri);
      verifyZeroInteractions(api);
    });
  });

  group('resolveQuoteTarget', () {
    const opened = RoomUploadPdf(roomId: 'r', filename: 'shared.pdf');
    const threadFile =
        ThreadUploadPdf(roomId: 'r', threadId: 't', filename: 'shared.pdf');
    const roomFile = RoomUploadPdf(roomId: 'r', filename: 'only-room.pdf');

    test('prefers a file opened this session', () {
      expect(
        resolveQuoteTarget(
          'shared.pdf',
          opened: const [opened],
          threadUploads: const [threadFile],
          roomUploads: const [],
          workdirFiles: const [],
        ),
        same(opened),
      );
    });

    test('then the thread, then the room', () {
      expect(
        resolveQuoteTarget(
          'shared.pdf',
          opened: const [],
          threadUploads: const [threadFile],
          roomUploads: const [roomFile],
          workdirFiles: const [],
        ),
        same(threadFile),
      );
      expect(
        resolveQuoteTarget(
          'only-room.pdf',
          opened: const [],
          threadUploads: const [threadFile],
          roomUploads: const [roomFile],
          workdirFiles: const [],
        ),
        same(roomFile),
      );
    });

    test('is null for a file no longer there', () {
      expect(
        resolveQuoteTarget(
          'gone.pdf',
          opened: const [],
          threadUploads: const [threadFile],
          roomUploads: const [roomFile],
          workdirFiles: const [],
        ),
        isNull,
      );
    });
  });

  group('CitationPdfTarget.opened', () {
    test("gathers the thread's citations of the document, each chunk once", () {
      final target = CitationPdfTarget.opened(
        _cited('c2'),
        [
          _cited('c1'),
          _cited('c9', documentId: 'doc-2'),
          _cited('c8', database: 'other'),
          _cited('c2'),
          _cited('c1'),
        ],
        roomId: 'r',
      );

      expect(target.citations.map((ref) => ref.chunkId), ['c1', 'c2']);
      expect(target.active, 1);
      expect(target.isThreadScoped, isTrue);
      expect(target.documentId, 'doc-1');
      expect(target.database, 'notes');
    });

    test('keeps a citation the thread does not list yet', () {
      final target = CitationPdfTarget.opened(_cited('c3'), [], roomId: 'r');

      expect(target.citations.single.chunkId, 'c3');
      expect(target.active, 0);
    });

    test('every citation of a document opens the same file', () {
      final first = CitationPdfTarget.opened(_cited('c1'), [], roomId: 'r');
      final second = CitationPdfTarget.opened(_cited('c2'), [], roomId: 'r');

      expect(first, second);
      expect(first.key, second.key);
    });
  });

  group('RAG documents', () {
    test('a listed document is never one of its citations', () {
      // Different titles name the same document, and quotes find their file
      // by title: equal targets would hide one behind the other.
      expect(
        const RagDocumentPdf(roomId: 'r', documentId: 'doc-1', title: 'x'),
        isNot(CitationPdfTarget.opened(
          _cited('c1', database: null),
          const [],
          roomId: 'r',
        )),
      );
    });

    test('isPdfDocument trusts the recorded content type over the name', () {
      expect(
        isPdfDocument(const RagDocument(
          id: '1',
          title: null,
          uri: 'file:///a.bin',
          metadata: {'content_type': 'application/pdf'},
        )),
        isTrue,
      );
      expect(
        isPdfDocument(const RagDocument(
          id: '2',
          title: null,
          uri: 'file:///a.pdf',
          metadata: {'content_type': 'image/png'},
        )),
        isFalse,
      );
    });

    test('isPdfDocument reads the type without parameters or case', () {
      for (final type in [
        'application/pdf; charset=binary',
        'Application/PDF'
      ]) {
        expect(
          isPdfDocument(RagDocument(
            id: '1',
            title: null,
            uri: 'file:///a.bin',
            metadata: {'content_type': type},
          )),
          isTrue,
          reason: type,
        );
      }
    });

    test('isPdfDocument goes by the path where the type is empty', () {
      expect(
        isPdfDocument(const RagDocument(
          id: '1',
          title: null,
          uri: 'file:///a.pdf',
          metadata: {'content_type': ''},
        )),
        isTrue,
      );
    });

    test('isPdfDocument goes by the path where no type is recorded', () {
      expect(
        isPdfDocument(const RagDocument(
          id: '1',
          title: null,
          uri: 'https://e.com/A.PDF?v=2',
        )),
        isTrue,
      );
      expect(
        isPdfDocument(
          const RagDocument(id: '2', title: null, uri: 'file:///a.docx'),
        ),
        isFalse,
      );
    });

    test('ragDocumentPdf names the document as the lists do', () {
      final target = ragDocumentPdf(
        const RagDocument(
          id: 'doc-1',
          title: 'Notes',
          uri: 'file:///srv/notes.pdf',
        ),
        roomId: 'r',
      );
      expect(target.documentId, 'doc-1');
      expect(target.title, 'notes.pdf');
    });
  });

  group('indexedTextFor', () {
    final api = _EchoTextApi();

    test("a listed document's text, with each block's page, edges and label",
        () async {
      final load = indexedTextFor(
        const RagDocumentPdf(roomId: 'r', documentId: 'doc-1', title: 'x'),
        api,
      );
      final block = (await load!()).single;
      expect(block.text, 'r/null/doc-1');
      expect(block.label, 'text');
      expect(
        [
          block.box.page,
          block.box.left,
          block.box.top,
          block.box.right,
          block.box.bottom,
        ],
        [2, 1, 9, 5, 3],
      );
    });

    test("a cited document's text, from the database its citations name",
        () async {
      final load = indexedTextFor(
        CitationPdfTarget.opened(_cited('c1'), const [], roomId: 'r'),
        api,
      );
      expect((await load!()).single.text, 'r/notes/doc-1');
    });

    test('leaves out blocks with no text', () async {
      final load = indexedTextFor(
        const RagDocumentPdf(roomId: 'r', documentId: 'doc-1', title: 'x'),
        _TextApi(['', 'Kept', ' \n\t']),
      );
      expect([for (final block in await load!()) block.text], ['Kept']);
    });

    test('none for a file that was never indexed', () {
      final file = WorkdirFile(
        filename: 'out/report.pdf',
        url: Uri.parse('https://e.com/x'),
      );
      for (final target in [
        const RoomUploadPdf(roomId: 'r', filename: 'a.pdf'),
        const ThreadUploadPdf(roomId: 'r', threadId: 't', filename: 'a.pdf'),
        WorkdirPdf(roomId: 'r', threadId: 't', file: file),
        LinkPdf(Uri.parse('https://e.com/a.pdf')),
      ]) {
        expect(indexedTextFor(target, api), isNull, reason: target.key);
      }
    });
  });
}
