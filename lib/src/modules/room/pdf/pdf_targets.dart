import 'package:soliplex_client/soliplex_client.dart'
    show RagDocument, ServedFile, SoliplexApi;

import '../../../shared/document_display.dart';
import '../../../shared/pdf/pdf_document_view.dart';
import '../../../shared/pdf/pdf_source.dart';
import '../file_source.dart';
import 'pdf_quote.dart';

/// The PDF viewer's target for [file], listed by [source].
PdfOpenTarget pdfTargetFor(FileSource source, ServedFile file) =>
    switch (source) {
      RoomUploadSource(:final roomId) =>
        RoomUploadPdf(roomId: roomId, filename: file.filename),
      ThreadUploadSource(:final roomId, :final threadId) => ThreadUploadPdf(
          roomId: roomId,
          threadId: threadId,
          filename: file.filename,
        ),
      WorkspaceFileSource(:final roomId, :final threadId) =>
        WorkdirPdf(roomId: roomId, threadId: threadId, file: file),
    };

/// The list [target]'s file is in, so the viewer's download of it is its
/// row's; null for a link or a RAG document, which no file list holds.
FileSource? fileSourceOf(PdfOpenTarget target) => switch (target) {
      RoomUploadPdf(:final roomId) => RoomUploadSource(roomId: roomId),
      ThreadUploadPdf(:final roomId, :final threadId) =>
        ThreadUploadSource(roomId: roomId, threadId: threadId),
      WorkdirPdf(:final roomId, :final threadId) =>
        WorkspaceFileSource(roomId: roomId, threadId: threadId),
      LinkPdf() || CitationPdfTarget() || RagDocumentPdf() => null,
    };

/// How the viewer opens [target]: room files through [api], with this
/// client's credentials; a link as itself, with none.
PdfViewerSource pdfViewerSourceFor(PdfOpenTarget target, SoliplexApi api) =>
    switch (target) {
      RoomUploadPdf(:final roomId, :final filename) => PdfViewerSource(
          title: filename,
          origin: 'Room upload',
          cacheKey: target.key,
          load: PdfLoadBytes(
            (onProgress, cancelToken) => api.getRoomUploadFile(
              roomId,
              filename,
              cancelToken: cancelToken,
              onProgress: onProgress,
            ),
          ),
        ),
      ThreadUploadPdf(:final roomId, :final threadId, :final filename) =>
        PdfViewerSource(
          title: filename,
          origin: 'Thread upload',
          cacheKey: target.key,
          load: PdfLoadBytes(
            (onProgress, cancelToken) => api.getThreadUploadFile(
              roomId,
              threadId,
              filename,
              cancelToken: cancelToken,
              onProgress: onProgress,
            ),
          ),
        ),
      WorkdirPdf(:final roomId, :final threadId, :final file) =>
        PdfViewerSource(
          title: file.basename,
          origin: 'Workspace file',
          cacheKey: target.key,
          sizeBytes: file.sizeBytes,
          load: PdfLoadBytes(
            (onProgress, cancelToken) => api.getThreadWorkdirFile(
              roomId,
              threadId,
              file.filename,
              cancelToken: cancelToken,
              onProgress: onProgress,
            ),
          ),
        ),
      RagDocumentPdf(:final roomId, :final documentId) => PdfViewerSource(
          title: target.title,
          origin: 'Room document',
          cacheKey: target.key,
          whenGone: _noStoredPdf,
          load: PdfLoadBytes(
            (onProgress, cancelToken) => api.getRagDocumentFile(
              roomId,
              documentId,
              cancelToken: cancelToken,
              onProgress: onProgress,
            ),
          ),
        ),
      CitationPdfTarget(:final roomId, :final documentId, :final database) =>
        PdfViewerSource(
          title: target.title,
          origin: 'Cited document',
          cacheKey: target.key,
          load: PdfLoadBytes(
            (onProgress, cancelToken) => api.getRagDocumentFile(
              roomId,
              documentId,
              database: database,
              cancelToken: cancelToken,
              onProgress: onProgress,
            ),
          ),
        ),
      LinkPdf(:final uri) => PdfViewerSource(
          title: target.title,
          origin: 'Linked from ${uri.host}',
          cacheKey: target.key,
          load: PdfLoadUri(uri),
        ),
    };

/// A listed document's file came back 404. The client can't tell which of
/// [SoliplexApi.getRagDocumentFile]'s causes it was, so the text names
/// those a document listed as a PDF can meet rather than guess.
const _noStoredPdf = (
  heading: 'No PDF of this document is available',
  detail: 'The document may have been removed, its original may not have '
      'been kept, or this server may not serve document files.',
);

/// Whether [document] was indexed from a PDF, as far as the listing says:
/// its `content_type` metadata, or, where that is missing or empty, a `.pdf`
/// at the end of its URI's path.
bool isPdfDocument(RagDocument document) {
  final type = document.metadata['content_type'];
  if (type is String && type.isNotEmpty) {
    return type.split(';').first.trim().toLowerCase() == 'application/pdf';
  }
  final path = Uri.tryParse(document.uri)?.path ?? document.uri;
  return path.toLowerCase().endsWith('.pdf');
}

/// [document] as the viewer opens it. The lists offer only those indexed
/// from a PDF ([isPdfDocument]).
RagDocumentPdf ragDocumentPdf(RagDocument document, {required String roomId}) =>
    RagDocumentPdf(
      roomId: roomId,
      documentId: document.id,
      title: DocumentDisplay(document).name,
    );

/// How the viewer fetches [target]'s text as the server indexed it — by
/// OCR, for a scan — for a scanned page's paragraphs, *Show indexed text*,
/// and the Contents of a document without an outline; null for a file not
/// opened from the room's RAG documents.
Future<List<PdfTextBlock>> Function()? indexedTextFor(
  PdfOpenTarget target,
  SoliplexApi api,
) =>
    switch (target) {
      RagDocumentPdf(:final roomId, :final documentId) => () =>
          _indexedText(api, roomId: roomId, documentId: documentId),
      CitationPdfTarget(:final roomId, :final documentId, :final database) =>
        () => _indexedText(
              api,
              roomId: roomId,
              documentId: documentId,
              database: database,
            ),
      RoomUploadPdf() || ThreadUploadPdf() || WorkdirPdf() || LinkPdf() => null,
    };

Future<List<PdfTextBlock>> _indexedText(
  SoliplexApi api, {
  required String roomId,
  required String documentId,
  String? database,
}) async {
  final text = await api.getDocumentText(
    roomId,
    documentId,
    database: database,
  );
  return [
    // A block with no text would get a bracket and a tap target that opens
    // an empty sheet.
    for (final block in text.blocks)
      if (block.text.trim().isNotEmpty)
        PdfTextBlock(
          box: PdfPassageBox(
            page: block.box.page,
            left: block.box.left,
            top: block.box.top,
            right: block.box.right,
            bottom: block.box.bottom,
          ),
          text: block.text,
          label: block.label,
        ),
  ];
}

/// The PDF a link in a message names, or null for a link the viewer should
/// leave to the browser.
///
/// A link to one of [serverUrl]'s own upload routes — same scheme, host and
/// port — opens as that upload, fetched with this client's credentials.
/// Any other `http(s)` link whose path ends in `.pdf` opens as a public
/// document, with none: credentials never follow a link off the server.
PdfOpenTarget? pdfTargetForHref(String href, {required Uri serverUrl}) {
  final uri = Uri.tryParse(href);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  if (!uri.path.toLowerCase().endsWith('.pdf')) return null;
  if (_sameOrigin(uri, serverUrl)) {
    final upload = _uploadTarget(uri.pathSegments);
    if (upload != null) return upload;
  }
  return LinkPdf(uri);
}

bool _sameOrigin(Uri a, Uri b) =>
    a.scheme == b.scheme && a.host == b.host && a.port == b.port;

/// Reads `…/uploads/{room}/file/{name}` and
/// `…/uploads/{room}/thread/{thread}/file/{name}`, the backend's upload
/// routes, from the end of [segments].
PdfOpenTarget? _uploadTarget(List<String> segments) {
  final n = segments.length;
  if (n >= 4 && segments[n - 4] == 'uploads' && segments[n - 2] == 'file') {
    return RoomUploadPdf(roomId: segments[n - 3], filename: segments[n - 1]);
  }
  if (n >= 6 &&
      segments[n - 6] == 'uploads' &&
      segments[n - 4] == 'thread' &&
      segments[n - 2] == 'file') {
    return ThreadUploadPdf(
      roomId: segments[n - 5],
      threadId: segments[n - 3],
      filename: segments[n - 1],
    );
  }
  return null;
}

/// The file a quote read back from a sent message came from, found by its
/// [title] — which is all such a quote records.
///
/// Files opened this session come first, as the likeliest; then the
/// thread's uploads, the room's, and the thread's workspace. Null when none
/// carries the name, as when the file has since been removed.
PdfOpenTarget? resolveQuoteTarget(
  String title, {
  required Iterable<PdfOpenTarget> opened,
  required Iterable<PdfOpenTarget> threadUploads,
  required Iterable<PdfOpenTarget> roomUploads,
  required Iterable<PdfOpenTarget> workdirFiles,
}) {
  for (final candidates in [opened, threadUploads, roomUploads, workdirFiles]) {
    for (final target in candidates) {
      if (target.title == title) return target;
    }
  }
  return null;
}
