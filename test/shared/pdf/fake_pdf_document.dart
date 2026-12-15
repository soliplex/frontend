import 'package:flutter/widgets.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_document_view.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_toc.dart';

/// Stands in for pdfrx: records what the viewer asks of the document, and
/// lets a test set what the document reports.
class FakePdfDocument implements PdfDocumentController {
  final statusSignal = signal(const PdfViewStatus(pageNumber: 1, pageCount: 5));
  final calls = <String>[];
  final searches = <String>[];

  /// What [takeSelection] gives next.
  PdfSelectedText? selection;

  /// Every passage [showPassage] was asked to mark, in order.
  final passages = <PdfPassage?>[];

  @override
  ReadonlySignal<PdfViewStatus> get status => statusSignal;

  void report(PdfViewStatus status) => statusSignal.value = status;

  @override
  Future<void> goToPage(int pageNumber) async =>
      calls.add('goToPage $pageNumber');

  @override
  Future<void> zoomIn() async => calls.add('zoomIn');

  @override
  Future<void> zoomOut() async => calls.add('zoomOut');

  @override
  void search(String query) => searches.add(query);

  @override
  Future<void> nextMatch() async => calls.add('nextMatch');

  @override
  Future<void> previousMatch() async => calls.add('previousMatch');

  /// Whether each of [passages] was to be brought into view.
  final reveals = <bool>[];

  @override
  Future<void> showPassage(PdfPassage? passage, {bool reveal = true}) async {
    passages.add(passage);
    reveals.add(reveal);
  }

  /// Every call to [showTextBlocks], in order.
  final textBlocks = <({
    List<PdfTextBlock>? blocks,
    PdfTextBlock? selected,
    bool framed,
  })>[];

  @override
  void showTextBlocks(
    List<PdfTextBlock>? blocks, {
    PdfTextBlock? selected,
    bool framed = false,
  }) =>
      textBlocks.add((blocks: blocks, selected: selected, framed: framed));

  /// Every page set [showOnlyPages] was asked for, in order; each is also
  /// reported in the status, as the real document does.
  final onlyPages = <Set<int>?>[];

  @override
  void showOnlyPages(Set<int>? pages) {
    onlyPages.add(pages);
    report(statusSignal.value.copyWith(onlyPages: () => pages));
  }

  /// What [loadOutline] gives.
  List<PdfTocEntry> outline = const [];

  /// Every entry [goToEntry] was asked to go to, in order.
  final entries = <PdfTocEntry>[];

  /// Thrown by [loadOutline] in place of [outline], when set.
  Object? outlineError;

  /// Waited for by [loadOutline] in place of [outline], when set.
  Future<List<PdfTocEntry>>? outlineLater;

  @override
  Future<List<PdfTocEntry>> loadOutline() async {
    if (outlineError case final error?) throw error;
    return outlineLater ?? outline;
  }

  /// What [loadTaggedHeadings] gives.
  List<PdfTocEntry> tagged = const [];

  /// Thrown by [loadTaggedHeadings] in place of [tagged], when set.
  Object? taggedError;

  /// Waited for by [loadTaggedHeadings] in place of [tagged], when set.
  Future<List<PdfTocEntry>>? taggedLater;

  @override
  Future<List<PdfTocEntry>> loadTaggedHeadings() async {
    if (taggedError case final error?) throw error;
    return taggedLater ?? tagged;
  }

  @override
  Future<void> goToEntry(PdfTocEntry entry) async => entries.add(entry);

  @override
  Future<PdfSelectedText?> takeSelection() async {
    calls.add('takeSelection');
    final taken = selection;
    selection = null;
    return taken;
  }
}

/// A [PdfDocumentViewFactory] whose views do nothing on their own: a test
/// reads [requests] and drives them by calling [PdfDocumentViewRequest]'s
/// callbacks, or [ready] to open the last one.
class FakePdfDocumentViews {
  /// With [readyOnBuild], each view opens its document after its first
  /// frame, once, as pdfrx does once it has laid one out. Otherwise a test
  /// opens it with [ready]. With [password] as well, each view first asks
  /// for the password once, and opens only on the right one.
  FakePdfDocumentViews({this.readyOnBuild = false, this.password});

  final bool readyOnBuild;
  final String? password;
  final requests = <PdfDocumentViewRequest>[];

  /// What each view opens; a test replaces it to open another document.
  FakePdfDocument document = FakePdfDocument();

  PdfDocumentViewRequest get last => requests.last;

  /// The view the latest request is shown in, while it is mounted.
  _FakeViewState? _current;

  Widget call(PdfDocumentViewRequest request) {
    requests.add(request);
    return _FakeView(views: this, request: request);
  }

  /// Opens the last requested document with [document] — unless
  /// [readyOnBuild] has opened it already.
  void ready() {
    if (readyOnBuild && (_current?.opened ?? false)) return;
    last.onReady(document);
  }
}

class _FakeView extends StatefulWidget {
  const _FakeView({required this.views, required this.request});

  final FakePdfDocumentViews views;
  final PdfDocumentViewRequest request;

  @override
  State<_FakeView> createState() => _FakeViewState();
}

class _FakeViewState extends State<_FakeView> {
  var opened = false;

  @override
  void initState() {
    super.initState();
    widget.views._current = this;
    if (widget.views.readyOnBuild) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted || opened) return;
        if (widget.views.password case final password?) {
          if (await widget.request.passwordProvider() != password) return;
          if (!mounted || opened) return;
        }
        opened = true;
        widget.request.onReady(widget.views.document);
      });
    }
  }

  @override
  void didUpdateWidget(_FakeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    widget.views._current = this;
  }

  @override
  void dispose() {
    if (identical(widget.views._current, this)) widget.views._current = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      const SizedBox.expand(key: ValueKey('fake-pdf-document'));
}
