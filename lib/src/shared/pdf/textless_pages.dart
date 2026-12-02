import 'package:pdfrx/pdfrx.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

final _logger = LogManager.instance.getLogger('soliplex_frontend.pdf_viewer');

/// Whether a page carrying [text] counts as having no text of its own:
/// fewer than 16 characters, whitespace aside — a scan, perhaps with a
/// stray OCR'd page number or a watermark.
bool isTextless(String text) => text.replaceAll(RegExp(r'\s'), '').length < 16;

/// Checks every page of [document] for text of its own, in order, waiting
/// for pages pdfrx has not loaded yet. Each time it finds a textless page it
/// calls [report] with every one found so far, as a new unmodifiable set.
/// Stops when the document closes, and once [stopped] says so after the
/// page it is reading. [source] names the document in the log, identifiers
/// only.
Future<void> findTextlessPages(
  PdfDocument document, {
  required String source,
  required bool Function() stopped,
  required void Function(Set<int> textlessPages) report,
}) async {
  final found = <int>{};
  var failureLogged = false;
  for (final listed in document.pages) {
    // pdfrx replaces a page with a new object once it loads; this waits for
    // that one, and is null if the document closes before it does.
    final page = await listed.waitForLoaded();
    if (page == null) return;
    final PdfPageRawText? text;
    try {
      text = await page.loadText();
    } on Object catch (error, stackTrace) {
      if (stopped()) return;
      // A page whose text can't be read is left as it is: it still has
      // whatever selection pdfrx can give it. The PDF runtime writes the
      // failure's text, about a document that may hold anything, so only
      // its shape is logged; and only the first, so a runtime that fails
      // every page doesn't write a record per page.
      if (!failureLogged) {
        failureLogged = true;
        _logger.warning(
          "Reading a PDF page's text failed; skipping it",
          stackTrace: stackTrace,
          attributes: {
            'source': source,
            'page': page.pageNumber,
            'failure': describeFailure(error),
          },
        );
      }
      continue;
    }
    // A loaded page gives no text only once its document is closed, and so
    // will every page after it.
    if (stopped() || text == null) return;
    if (isTextless(text.fullText)) {
      found.add(page.pageNumber);
      report(Set.unmodifiable(found));
    }
  }
}
