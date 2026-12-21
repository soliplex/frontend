import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_client/soliplex_client.dart'
    show
        ApiException,
        CancelToken,
        CancelledException,
        DownloadProgress,
        NetworkException,
        NotFoundException;
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_frontend/src/shared/download_feedback.dart';
import 'package:soliplex_frontend/src/shared/file_size.dart';
import 'package:soliplex_frontend/src/shared/notice_pill.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_document_view.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_header_layout.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_source.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_toc.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_viewer_pane.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../helpers/selectable_finder.dart';
import 'fake_pdf_document.dart';

final _pdf = Uint8List.fromList([0x25, 0x50, 0x44, 0x46]);

void main() {
  late FakePdfDocumentViews views;
  late int fetches;
  late Signal<DownloadFeedbackState> downloadState;
  late int starts;

  /// The last start's attempt. A test completes it to end the attempt.
  late Completer<void> attempt;

  /// Where the last start was asked from.
  BuildContext? startedFrom;
  late List<PdfSelectedText> asked;

  setUp(() {
    views = FakePdfDocumentViews();
    fetches = 0;
    downloadState = Signal<DownloadFeedbackState>(const DownloadIdle());
    starts = 0;
    startedFrom = null;
    asked = [];
  });

  PdfViewerSource bytesSource({
    Future<Uint8List> Function(
      DownloadProgress onProgress,
      CancelToken cancelToken,
    )? fetch,
    int? sizeBytes,
    String key = 'thread-upload:r/t/report.pdf',
    String title = 'report.pdf',
  }) =>
      PdfViewerSource(
        title: title,
        origin: 'Thread upload',
        cacheKey: key,
        sizeBytes: sizeBytes,
        load: PdfLoadBytes(
          fetch ??
              (_, __) async {
                fetches++;
                return _pdf;
              },
        ),
      );

  final linkSource = PdfViewerSource(
    title: 'paper.pdf',
    origin: 'Linked from example.com',
    cacheKey: 'link:example.com/paper.pdf',
    load: PdfLoadUri(Uri.parse('https://example.com/paper.pdf')),
  );

  Future<void> pump(
    WidgetTester tester,
    PdfViewerSource source, {
    int initialPage = 1,
    int openCount = 0,
    PdfPassage? passage,
    Widget? banner,
    bool canAsk = true,
    bool canDownload = true,
    Future<List<PdfTextBlock>> Function()? loadIndexedText,
    Set<int>? citedPages,
    PdfExpand? expand,
    PdfFullScreen? fullScreen,
  }) =>
      tester.pumpWidget(
        MaterialApp(
          theme: soliplexLightTheme(),
          home: Scaffold(
            body: PdfViewerPane(
              source: source,
              initialPage: initialPage,
              openCount: openCount,
              passage: passage,
              banner: banner,
              documentViewFactory: views.call,
              onClose: () {},
              onAskAbout: canAsk ? asked.add : null,
              download: canDownload
                  ? PdfDownload(
                      state: () => downloadState.value,
                      start: (context) {
                        if (!downloadState.value.canStart) {
                          return Future.value();
                        }
                        starts++;
                        startedFrom = context;
                        return (attempt = Completer<void>()).future;
                      },
                    )
                  : null,
              loadIndexedText: loadIndexedText,
              citedPages: citedPages,
              expand: expand,
              fullScreen: fullScreen,
            ),
          ),
        ),
      );

  /// The View menu's entry for [label]: the item takes the tap, not its
  /// text.
  Finder menuItem(String label) => find.ancestor(
        of: find.text(label),
        matching: find.byType(CheckedPopupMenuItem<VoidCallback?>),
      );

  Future<void> toggleView(WidgetTester tester, String label) async {
    await tester.tap(find.byTooltip('View'));
    await tester.pumpAndSettle();
    await tester.tap(menuItem(label));
    await tester.pumpAndSettle();
  }

  /// Whether the View menu shows [label] ticked: opens the menu to read it,
  /// and closes it again.
  Future<bool> checkedInView(WidgetTester tester, String label) async {
    await tester.tap(find.byTooltip('View'));
    await tester.pumpAndSettle();
    final checked = tester
        .widget<CheckedPopupMenuItem<VoidCallback?>>(menuItem(label))
        .checked;
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    return checked;
  }

  IconButton button(WidgetTester tester, String tooltip) =>
      tester.widget<IconButton>(
        find.ancestor(
          of: find.byTooltip(tooltip),
          matching: find.byType(IconButton),
        ),
      );

  group('opening', () {
    testWidgets('fetches the bytes and hands them to the document',
        (tester) async {
      await pump(tester, bytesSource(), initialPage: 3);
      await tester.pump();

      expect(fetches, 1);
      expect(views.last.bytes, _pdf);
      expect(views.last.uri, isNull);
      expect(views.last.sourceName, 'thread-upload:r/t/report.pdf');
      expect(views.last.initialPage, 3);
    });

    testWidgets('waits for the server until the response starts',
        (tester) async {
      final pending = Completer<Uint8List>();
      await pump(tester, bytesSource(fetch: (_, __) => pending.future));

      expect(find.text('Waiting for the server…'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(views.requests, isEmpty);

      pending.complete(_pdf);
      await tester.pump();
      expect(views.requests, hasLength(1));
    });

    group('while downloading', () {
      const mb = 1024 * 1024;
      late DownloadProgress report;
      late Completer<Uint8List> pending;

      PdfViewerSource downloading({int? sizeBytes}) {
        pending = Completer<Uint8List>();
        return bytesSource(
          sizeBytes: sizeBytes,
          fetch: (onProgress, _) {
            report = onProgress;
            return pending.future;
          },
        );
      }

      LinearProgressIndicator bar(WidgetTester tester) =>
          tester.widget(find.byType(LinearProgressIndicator));

      testWidgets('fills a bar against the stated size', (tester) async {
        await pump(tester, downloading());
        report(12 * mb, 40 * mb);
        await tester.pump();

        expect(find.text('Downloading'), findsOneWidget);
        expect(find.text('12 MB of 40 MB'), findsOneWidget);
        expect(find.text('Waiting for the server…'), findsNothing);
        expect(bar(tester).value, 0.3);
        expect(bar(tester).semanticsLabel, 'Downloading report.pdf');
        expect(find.byType(CircularProgressIndicator), findsNothing);
      });

      testWidgets(
          'measures against the listed size when the response '
          'states none', (tester) async {
        await pump(tester, downloading(sizeBytes: 40 * mb));
        report(12 * mb, null);
        await tester.pump();

        expect(find.text('12 MB of 40 MB'), findsOneWidget);
        expect(bar(tester).value, 0.3);
      });

      testWidgets('prefers the stated size to the listed one', (tester) async {
        await pump(tester, downloading(sizeBytes: 30 * mb));
        report(12 * mb, 40 * mb);
        await tester.pump();

        expect(find.text('12 MB of 40 MB'), findsOneWidget);
      });

      testWidgets('spins and counts bytes when no size is known',
          (tester) async {
        await pump(tester, downloading());
        report(12 * mb, null);
        await tester.pump();

        expect(find.text('Downloading 12 MB…'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsNothing);
      });

      testWidgets('spins and counts bytes once more arrive than the size',
          (tester) async {
        await pump(tester, downloading());
        report(50 * mb, 40 * mb);
        await tester.pump();

        expect(find.text('Downloading 50 MB…'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsNothing);
      });

      testWidgets('fills the bar once every byte has arrived', (tester) async {
        await pump(tester, downloading());
        report(40 * mb, 40 * mb);
        await tester.pump();

        expect(bar(tester).value, 1);
        expect(find.text('40 MB of 40 MB'), findsOneWidget);
      });

      testWidgets('spins when the stated size is zero', (tester) async {
        await pump(tester, downloading());
        report(0, 0);
        await tester.pump();

        expect(find.text('Downloading 0 B…'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsNothing);
      });

      testWidgets('ignores progress from a fetch the file changed under',
          (tester) async {
        await pump(tester, downloading());
        final stale = report;
        await pump(
          tester,
          bytesSource(
            key: 'thread-upload:r/t/other.pdf',
            fetch: (_, __) => Completer<Uint8List>().future,
          ),
        );

        stale(12 * mb, 40 * mb);
        await tester.pump();

        expect(find.text('Waiting for the server…'), findsOneWidget);
        expect(find.text('12 MB of 40 MB'), findsNothing);
      });
    });

    testWidgets('prepares the pages until the document is ready',
        (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();

      expect(views.requests, hasLength(1));
      expect(find.text('Preparing pages…'), findsOneWidget);

      views.ready();
      await tester.pump();
      expect(find.text('Preparing pages…'), findsNothing);
    });

    testWidgets('shows that a link is opening while the viewer downloads it',
        (tester) async {
      await pump(tester, linkSource);

      expect(find.text('Opening paper.pdf…'), findsOneWidget);

      views.ready();
      await tester.pump();
      expect(find.text('Opening paper.pdf…'), findsNothing);
    });

    testWidgets('replaces the preparing message when the viewer fails',
        (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();

      views.last.onLoadFailed(Exception('bad'), null);
      await tester.pump();
      expect(find.text('Preparing pages…'), findsNothing);
    });

    testWidgets('loads a link without fetching anything itself',
        (tester) async {
      await pump(tester, linkSource);

      expect(views.last.uri, Uri.parse('https://example.com/paper.pdf'));
      expect(views.last.bytes, isNull);
    });

    testWidgets('shows the title, the origin and, once open, the page',
        (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();

      expect(find.text('report.pdf'), findsOneWidget);
      expect(selectionRegionOf(find.text('report.pdf')), findsOneWidget);
      expect(find.text('Thread upload'), findsOneWidget);

      views.ready();
      await tester.pump();
      expect(find.text('Thread upload · Page 1 of 5'), findsOneWidget);

      views.document.report(const PdfViewStatus(pageNumber: 4, pageCount: 5));
      await tester.pump();
      expect(find.text('Thread upload · Page 4 of 5'), findsOneWidget);
    });
  });

  group('reading progress', () {
    Future<void> openAt(WidgetTester tester, double? progress) async {
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      views.document.report(
        PdfViewStatus(pageNumber: 1, pageCount: 5, scrollProgress: progress),
      );
      await tester.pump();
    }

    testWidgets('fills a bar as far as the view has scrolled', (tester) async {
      await openAt(tester, 0.25);

      final bar = find.bySemanticsLabel('Reading progress');
      expect(bar, findsOneWidget);
      expect(tester.getSemantics(bar).value, '25%');
      expect(
        tester
            .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
            .widthFactor,
        0.25,
      );

      views.document.report(
        const PdfViewStatus(pageNumber: 4, pageCount: 5, scrollProgress: 0.75),
      );
      await tester.pump();
      expect(tester.getSemantics(bar).value, '75%');
    });

    testWidgets('shows no bar while the whole document fits in view',
        (tester) async {
      await openAt(tester, null);

      expect(find.bySemanticsLabel('Reading progress'), findsNothing);
    });
  });

  group('size cap', () {
    testWidgets('turns away a file listed as too large, without fetching it',
        (tester) async {
      await pump(tester, bytesSource(sizeBytes: pdfViewerSizeCapBytes + 1));

      expect(find.text('Too large to open here'), findsOneWidget);
      expect(fetches, 0);
      expect(views.requests, isEmpty);

      await tester.tap(find.text('Download'));
      await tester.pump();
      expect(starts, 1);
      expect(fetches, 0, reason: 'its download fetches it, not the viewer');
    });

    testWidgets('turns away a fetched file over the cap, offering its download',
        (tester) async {
      await pump(
        tester,
        bytesSource(
            fetch: (_, __) async => Uint8List(pdfViewerSizeCapBytes + 1)),
      );
      await tester.pump();

      expect(find.text('Too large to open here'), findsOneWidget);
      await tester.tap(find.text('Download'));
      await tester.pump();
      expect(starts, 1);
    });

    group('while downloading', () {
      late DownloadProgress report;
      late CancelToken sent;
      late Completer<Uint8List> pending;

      PdfViewerSource downloading() {
        pending = Completer<Uint8List>();
        return bytesSource(
          fetch: (onProgress, cancelToken) {
            report = onProgress;
            sent = cancelToken;
            return pending.future;
          },
        );
      }

      /// Fails the stopped fetch the way the API does once its token is
      /// cancelled.
      Future<void> endFetch(WidgetTester tester) async {
        pending.completeError(const CancelledException());
        await tester.pump();
      }

      testWidgets('stops at a response that states a size over the cap',
          (tester) async {
        await pump(tester, downloading());
        report(0, pdfViewerSizeCapBytes + 1);
        await tester.pump();
        await endFetch(tester);

        expect(sent.isCancelled, isTrue);
        expect(find.text('Too large to open here'), findsOneWidget);
        expect(
          find.text(
            'report.pdf is ${formatFileSize(pdfViewerSizeCapBytes + 1)}. '
            'The viewer opens files up to '
            '${formatFileSize(pdfViewerSizeCapBytes)}.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining("Couldn't"), findsNothing);
      });

      testWidgets('stops once the bytes of an unstated size pass the cap',
          (tester) async {
        await pump(tester, downloading());
        report(pdfViewerSizeCapBytes, null);
        await tester.pump();
        expect(sent.isCancelled, isFalse);

        report(pdfViewerSizeCapBytes + 1, null);
        await tester.pump();
        await endFetch(tester);

        expect(sent.isCancelled, isTrue);
        expect(
          find.text(
            'report.pdf is larger than '
            '${formatFileSize(pdfViewerSizeCapBytes)}, the most the viewer '
            'opens.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining("Couldn't"), findsNothing);
      });

      testWidgets('downloads a file whose stated size is the cap',
          (tester) async {
        await pump(tester, downloading());
        report(0, pdfViewerSizeCapBytes);
        await tester.pump();

        expect(sent.isCancelled, isFalse);
        expect(find.text('Downloading'), findsOneWidget);
      });
    });
  });

  group('Download', () {
    Future<void> pumpTooLarge(WidgetTester tester) =>
        pump(tester, bytesSource(sizeBytes: pdfViewerSizeCapBytes + 1));

    SoliplexButton bodyButton(WidgetTester tester, String label) =>
        tester.widget<SoliplexButton>(
          find.ancestor(
            of: find.text(label),
            matching: find.byType(SoliplexButton),
          ),
        );

    testWidgets('asks to start from within the viewer, which is on screen',
        (tester) async {
      await pump(tester, bytesSource(sizeBytes: pdfViewerSizeCapBytes + 1));

      await tester.tap(find.byTooltip('Download'));
      await tester.pump();

      final context = startedFrom!;
      expect(context.mounted, isTrue);
      expect(
        context.findAncestorWidgetOfExactType<PdfViewerPane>(),
        isNotNull,
        reason: 'a confirm shown from here needs no screen behind the viewer',
      );
    });

    testWidgets('shows a running download on its controls, which wait',
        (tester) async {
      await pumpTooLarge(tester);
      downloadState.value = const DownloadRunning();
      await tester.pump();

      expect(bodyButton(tester, 'Download').isLoading, isTrue);
      expect(find.byTooltip('Downloading'), findsOneWidget);
      await tester.tap(find.byTooltip('Downloading'));
      await tester.pump();
      expect(starts, 0);
    });

    testWidgets('shows a saved download in the header', (tester) async {
      await pumpTooLarge(tester);
      downloadState.value = const DownloadSaved();
      await tester.pump();

      expect(find.byTooltip('Saved'), findsOneWidget);
      await tester.tap(find.byTooltip('Saved'));
      await tester.pump();
      expect(starts, 0, reason: 'a save that shows starts no second one');
    });

    testWidgets("the page's button starts nothing while a save shows",
        (tester) async {
      await pumpTooLarge(tester);
      downloadState.value = const DownloadSaved();
      await tester.pump();

      await tester.tap(find.text('Saved'));
      await tester.pump();
      expect(starts, 0);
    });

    testWidgets('shows why a download failed, and retries it', (tester) async {
      await pumpTooLarge(tester);
      downloadState.value =
          const DownloadFailed('Server is temporarily unavailable');
      await tester.pump();

      expect(find.text('Server is temporarily unavailable'), findsOneWidget);
      expect(
        find.byTooltip(
          'Download failed: Server is temporarily unavailable. Tap to retry.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Retry download'));
      await tester.pump();
      expect(starts, 1);
    });

    testWidgets('is not offered where the file cannot be fetched',
        (tester) async {
      for (final error in [
        const NotFoundException(message: 'gone'),
        ArgumentError.value('a/b.pdf', 'filename'),
      ]) {
        await pump(
          tester,
          bytesSource(
            key: 'room-upload:r/${error.runtimeType}',
            fetch: (_, __) async => throw error,
          ),
        );
        await tester.pump();

        expect(find.byTooltip('Download'), findsNothing,
            reason: '${error.runtimeType}');
      }
    });

    testWidgets("follows another file's download once it replaces this one",
        (tester) async {
      final other = Signal<DownloadFeedbackState>(const DownloadIdle());
      Widget viewer(PdfViewerSource source, PdfDownload download) =>
          MaterialApp(
            theme: soliplexLightTheme(),
            home: Scaffold(
              body: PdfViewerPane(
                source: source,
                documentViewFactory: views.call,
                onClose: () {},
                download: download,
              ),
            ),
          );
      await tester.pumpWidget(
        viewer(
          bytesSource(sizeBytes: pdfViewerSizeCapBytes + 1),
          PdfDownload(state: () => downloadState.value, start: (_) async {}),
        ),
      );
      await tester.pumpWidget(
        viewer(
          bytesSource(
            key: 'workdir:r/t/other.pdf',
            sizeBytes: pdfViewerSizeCapBytes + 1,
          ),
          PdfDownload(state: () => other.value, start: (_) async {}),
        ),
      );

      other.value = const DownloadFailed('Server is temporarily unavailable');
      await tester.pump();

      expect(
        find.byTooltip(
          'Download failed: Server is temporarily unavailable. Tap to retry.',
        ),
        findsOneWidget,
      );
      expect(find.text('Retry download'), findsOneWidget);
    });

    group('failed with the document open', () {
      Future<void> pumpOpen(WidgetTester tester) async {
        await pump(tester, bytesSource());
        await tester.pump();
        views.ready();
        await tester.pump();
      }

      const reason = 'Server is temporarily unavailable';
      final notice =
          find.widgetWithText(NoticePill, 'Download failed: $reason');

      testWidgets('says why under the header, and retries', (tester) async {
        await pumpOpen(tester);
        downloadState.value = DownloadFailed(reason);
        await tester.pump();

        expect(notice, findsOneWidget);
        expect(
          find.ancestor(
            of: notice,
            matching: find.byWidgetPredicate(
              (w) => w is Semantics && (w.properties.liveRegion ?? false),
            ),
          ),
          findsOneWidget,
          reason: 'a screen reader hears it',
        );
        await tester.tap(
          find.descendant(of: notice, matching: find.text('Retry')),
        );
        await tester.pump();
        expect(starts, 1);
      });

      testWidgets('is not said twice where the page already says why',
          (tester) async {
        await pump(tester, bytesSource(sizeBytes: pdfViewerSizeCapBytes + 1));
        downloadState.value = DownloadFailed(reason);
        await tester.pump();

        expect(find.text(reason), findsOneWidget);
        expect(find.byType(NoticePill), findsNothing);
      });

      testWidgets("follows another open file's download", (tester) async {
        final other = Signal<DownloadFeedbackState>(const DownloadIdle());
        Widget viewer(PdfViewerSource source, PdfDownload download) =>
            MaterialApp(
              theme: soliplexLightTheme(),
              home: Scaffold(
                body: PdfViewerPane(
                  source: source,
                  documentViewFactory: views.call,
                  onClose: () {},
                  download: download,
                ),
              ),
            );
        await tester.pumpWidget(
          viewer(
            bytesSource(),
            PdfDownload(state: () => downloadState.value, start: (_) async {}),
          ),
        );
        await tester.pump();
        views.ready();
        await tester.pump();
        await tester.pumpWidget(
          viewer(
            bytesSource(key: 'workdir:r/t/other.pdf'),
            PdfDownload(state: () => other.value, start: (_) async {}),
          ),
        );
        await tester.pump();
        views.ready();
        await tester.pump();

        other.value = DownloadFailed(reason);
        await tester.pump();

        expect(notice, findsOneWidget);
      });

      testWidgets('is not said twice on the "not a PDF" page', (tester) async {
        await pump(tester, bytesSource());
        await tester.pump();
        views.last.onLoadFailed(Exception('not a PDF'), null);
        await tester.pump();
        downloadState.value = DownloadFailed(reason);
        await tester.pump();

        expect(find.text(reason), findsOneWidget);
        expect(find.byType(NoticePill), findsNothing);
      });

      testWidgets('is not said twice on the password-protected page',
          (tester) async {
        await pump(tester, bytesSource());
        await tester.pump();
        // The opening spinner turns behind the dialog, so this pumps past
        // the dialog's transitions rather than settle.
        unawaited(Future.value(views.last.passwordProvider()));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.text('Cancel'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        views.last.onLoadFailed(Exception('password'), null);
        await tester.pump();
        downloadState.value = DownloadFailed(reason);
        await tester.pump();

        expect(find.text('report.pdf is password-protected'), findsOneWidget);
        expect(find.text(reason), findsOneWidget);
        expect(find.byType(NoticePill), findsNothing);
      });

      testWidgets('once dismissed, shows again for the next failure',
          (tester) async {
        await pumpOpen(tester);
        downloadState.value = DownloadFailed(reason);
        await tester.pump();

        await tester.tap(
          find.descendant(of: notice, matching: find.byTooltip('Dismiss')),
        );
        await tester.pumpAndSettle();
        expect(notice, findsNothing);
        expect(
          find.byTooltip('Download failed: $reason. Tap to retry.'),
          findsOneWidget,
          reason: 'the header still shows the failure',
        );

        downloadState.value = const DownloadRunning();
        await tester.pump();
        downloadState.value = DownloadFailed(reason);
        await tester.pumpAndSettle();
        expect(notice, findsOneWidget);
      });
    });

    testWidgets('is not offered without a download to start', (tester) async {
      await pump(tester, linkSource, canDownload: false);

      expect(find.byTooltip('Download'), findsNothing);
    });
  });

  group('failures', () {
    testWidgets('a file that is gone offers no retry', (tester) async {
      await pump(
        tester,
        bytesSource(
          fetch: (_, __) async =>
              throw const NotFoundException(message: 'gone'),
        ),
      );
      await tester.pump();

      expect(find.text('This file is no longer available'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets("a file that is gone says the source's reason when it has one",
        (tester) async {
      await pump(
        tester,
        PdfViewerSource(
          title: 'report.pdf',
          origin: 'Room document',
          cacheKey: 'rag-document:r//doc-1',
          whenGone: (heading: 'No PDF here', detail: 'None was kept.'),
          load: PdfLoadBytes(
            (_, __) async => throw const NotFoundException(message: 'gone'),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('No PDF here'), findsOneWidget);
      expect(find.text('None was kept.'), findsOneWidget);
      expect(find.text('This file is no longer available'), findsNothing);
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets('any other fetch failure retries', (tester) async {
      var attempts = 0;
      await pump(
        tester,
        bytesSource(
          fetch: (_, __) async {
            attempts++;
            if (attempts == 1) {
              throw const ApiException(message: 'boom', statusCode: 500);
            }
            return _pdf;
          },
        ),
      );
      await tester.pump();
      expect(find.text("Couldn't load report.pdf"), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();
      expect(attempts, 2);
      expect(views.last.bytes, _pdf);
    });

    testWidgets('says a download that outlasted its deadline took too long',
        (tester) async {
      await pump(
        tester,
        bytesSource(
          fetch: (_, __) async => throw const NetworkException(
            message: 'Download timed out after 600s',
            isTimeout: true,
          ),
        ),
      );
      await tester.pump();

      expect(find.text("Couldn't load report.pdf"), findsOneWidget);
      expect(find.text('The download took too long.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('asks to check the connection after a network failure',
        (tester) async {
      await pump(
        tester,
        bytesSource(
          fetch: (_, __) async =>
              throw const NetworkException(message: 'Connection refused'),
        ),
      );
      await tester.pump();

      expect(
        find.text('Check the connection and try again.'),
        findsOneWidget,
      );
    });

    testWidgets('a fetch refused for its address offers no retry',
        (tester) async {
      await pump(
        tester,
        bytesSource(
          fetch: (_, __) async => throw ArgumentError.value(
            'a/b.pdf',
            'filename',
            'must be one path segment',
          ),
        ),
      );
      await tester.pump();

      expect(find.text("Couldn't open report.pdf"), findsOneWidget);
      expect(
        find.text("Its address isn't one this app can request."),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsNothing);
      expect(find.text('Download'), findsNothing);
    });

    testWidgets('a range error from the fetch offers a retry', (tester) async {
      await pump(
        tester,
        bytesSource(fetch: (_, __) async => throw RangeError.range(5, 0, 3)),
      );
      await tester.pump();

      expect(find.text("Couldn't load report.pdf"), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('a cancelled fetch offers a retry', (tester) async {
      await pump(
        tester,
        bytesSource(
          fetch: (_, __) async =>
              throw const CancelledException(reason: 'HTTP client closed'),
        ),
      );
      await tester.pump();

      expect(find.text("Couldn't load report.pdf"), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('cancels its download when it closes', (tester) async {
      late CancelToken sent;
      await pump(
        tester,
        bytesSource(
          fetch: (_, cancelToken) {
            sent = cancelToken;
            return Completer<Uint8List>().future;
          },
        ),
      );
      expect(sent.isCancelled, isFalse);

      await tester.pumpWidget(const SizedBox());

      expect(sent.isCancelled, isTrue);
    });

    testWidgets('cancels the download of a file it no longer shows',
        (tester) async {
      final sent = <CancelToken>[];
      Future<Uint8List> hold(DownloadProgress _, CancelToken cancelToken) {
        sent.add(cancelToken);
        return Completer<Uint8List>().future;
      }

      await pump(tester, bytesSource(fetch: hold));
      await pump(
        tester,
        bytesSource(key: 'thread-upload:r/t/other.pdf', fetch: hold),
      );

      expect([for (final token in sent) token.isCancelled], [true, false]);
    });

    testWidgets('a fetch that finishes after the file changed is dropped',
        (tester) async {
      final stale = Completer<Uint8List>();
      await pump(tester, bytesSource(fetch: (_, __) => stale.future));
      await pump(tester, bytesSource(key: 'thread-upload:r/t/other.pdf'));
      await tester.pump();

      stale.complete(Uint8List.fromList([1, 2, 3]));
      await tester.pump();

      expect(views.last.bytes, _pdf);
    });

    testWidgets('a fetch that fails after the file changed is ignored',
        (tester) async {
      final stale = Completer<Uint8List>();
      await pump(tester, bytesSource(fetch: (_, __) => stale.future));
      await pump(tester, bytesSource(key: 'thread-upload:r/t/other.pdf'));
      await tester.pump();

      stale.completeError(const ApiException(message: 'late', statusCode: 500));
      await tester.pump();

      expect(find.textContaining("Couldn't"), findsNothing);
      expect(views.last.bytes, _pdf);
    });

    testWidgets(
        'a link that fails to load offers the browser, not a '
        'download', (tester) async {
      await pump(tester, linkSource, canDownload: false);
      views.last.onLoadFailed(Exception('CORS'), null);
      await tester.pump();

      expect(find.text("Couldn't open this PDF here"), findsOneWidget);
      expect(find.text('Open in browser'), findsOneWidget);
      expect(find.text('Download'), findsNothing);
    });

    testWidgets('a file that does not open offers its download',
        (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();
      views.last.onLoadFailed(Exception('not a PDF'), null);
      await tester.pump();

      expect(find.text("Couldn't open report.pdf"), findsOneWidget);
      await tester.tap(find.text('Download'));
      await tester.pump();
      expect(starts, 1);
    });

    testWidgets('a failure from a superseded load is ignored', (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();
      final stale = views.last;

      await pump(tester, bytesSource(key: 'thread-upload:r/t/other.pdf'));
      await tester.pump();
      stale.onLoadFailed(Exception('late'), null);
      await tester.pump();

      expect(find.textContaining("Couldn't"), findsNothing);
    });
  });

  group('logging', () {
    late MemorySink sink;

    setUp(() {
      sink = MemorySink();
      LogManager.instance.addSink(sink);
    });

    tearDown(LogManager.instance.reset);

    LogRecord recordOf(String message) =>
        sink.records.where((record) => record.message == message).single;

    testWidgets('keeps the whole of an address the client refuses',
        (tester) async {
      final refused = ArgumentError.value(
        'a/b.pdf',
        'filename',
        'must be one path segment',
      );
      await pump(
        tester,
        bytesSource(
          key: 'room-upload:r/a/b.pdf',
          fetch: (_, __) async => throw refused,
        ),
      );
      await tester.pump();

      final record = recordOf('Fetching a PDF failed');
      expect(record.error, same(refused));
      expect(
          record.attributes, containsPair('source', 'room-upload:r/a/b.pdf'));
    });

    testWidgets('keeps only the type of any other Error', (tester) async {
      await pump(
        tester,
        bytesSource(
          fetch: (_, __) async => throw StateError('text its thrower wrote'),
        ),
      );
      await tester.pump();

      final record = recordOf('Fetching a PDF failed');
      expect(record.error, isNull);
      expect(record.stackTrace, isNotNull);
      expect(record.attributes, containsPair('failure', 'StateError'));
      expect(
        '${record.message} ${record.attributes}',
        isNot(contains('text its thrower wrote')),
      );
    });

    testWidgets('keeps the whole of an API exception from a fetch',
        (tester) async {
      const error = ApiException(message: 'boom', statusCode: 500);
      await pump(tester, bytesSource(fetch: (_, __) async => throw error));
      await tester.pump();

      final record = recordOf('Fetching a PDF failed');
      expect(record.error, same(error));
      expect(
        record.attributes,
        containsPair('source', 'thread-upload:r/t/report.pdf'),
      );
    });
  });

  group('passwords', () {
    // The opening spinner turns behind the dialog until the document is
    // ready, so these pump past the dialog's transition rather than settle.
    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('asks for a password and hands it to the document',
        (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();

      final answer = views.last.passwordProvider();
      await settle(tester);
      expect(find.text('Password required'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'hunter2');
      await tester.tap(find.text('Open'));
      await settle(tester);

      expect(await answer, 'hunter2');
    });

    testWidgets('says the last one was wrong when asked again', (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();

      unawaited(Future.value(views.last.passwordProvider()));
      await settle(tester);
      await tester.tap(find.text('Open'));
      await settle(tester);
      unawaited(Future.value(views.last.passwordProvider()));
      await settle(tester);

      expect(find.text('Incorrect password'), findsOneWidget);
    });

    testWidgets('gives up after three tries', (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();

      for (var i = 0; i < 3; i++) {
        unawaited(Future.value(views.last.passwordProvider()));
        await settle(tester);
        await tester.tap(find.text('Open'));
        await settle(tester);
      }
      expect(await views.last.passwordProvider(), isNull);
      expect(find.text('Password required'), findsNothing);
    });

    testWidgets('a document that fails after a password prompt is protected',
        (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();

      unawaited(Future.value(views.last.passwordProvider()));
      await settle(tester);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      views.last.onLoadFailed(Exception('password'), null);
      await tester.pump();

      expect(find.text('report.pdf is password-protected'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);
    });
  });

  group('Ask about this', () {
    testWidgets('appears while text is selected and hands the selection on',
        (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();
      expect(find.text('Ask about this'), findsNothing);

      views.document
        ..report(const PdfViewStatus(hasSelection: true))
        ..selection = const PdfSelectedText(text: 'cited line', pageNumber: 2);
      await tester.pump();
      await tester.tap(find.text('Ask about this'));
      await tester.pump();

      expect(asked.single.text, 'cited line');
      expect(asked.single.pageNumber, 2);
    });

    testWidgets('is offered to the document context menu', (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();

      views.document.selection =
          const PdfSelectedText(text: 'from the menu', pageNumber: 1);
      views.last.onAskAbout!();
      await tester.pump();

      expect(asked.single.text, 'from the menu');
    });

    testWidgets('is not offered where there is nothing to ask', (tester) async {
      await pump(tester, bytesSource(), canAsk: false);
      await tester.pump();
      views.ready();
      views.document.report(const PdfViewStatus(hasSelection: true));
      await tester.pump();

      expect(find.text('Ask about this'), findsNothing);
      expect(views.last.onAskAbout, isNull);
    });
  });

  group('Expand', () {
    testWidgets('offers to expand, then to reset', (tester) async {
      await pump(
        tester,
        bytesSource(),
        expand: PdfExpand(reset: false, onPressed: () {}),
      );
      expect(
        (button(tester, 'Expand viewer').icon as Icon).icon,
        Icons.open_in_full,
      );

      await pump(
        tester,
        bytesSource(),
        expand: PdfExpand(reset: true, onPressed: () {}),
      );
      expect(
        (button(tester, 'Reset layout').icon as Icon).icon,
        Icons.close_fullscreen,
      );
    });
  });

  group('Full screen', () {
    testWidgets('offers to enter, then to exit', (tester) async {
      await pump(
        tester,
        bytesSource(),
        fullScreen: PdfFullScreen(exit: false, onPressed: () {}),
      );
      expect(
        (button(tester, 'Full screen').icon as Icon).icon,
        Icons.fullscreen,
      );

      await pump(
        tester,
        bytesSource(),
        fullScreen: PdfFullScreen(exit: true, onPressed: () {}),
      );
      expect(
        (button(tester, 'Exit full screen').icon as Icon).icon,
        Icons.fullscreen_exit,
      );
      expect(find.byTooltip('Full screen'), findsNothing);
    });
  });

  group('title', () {
    const longTitle = 'a-quarterly-report-on-retrieval-quality-and-latency-'
        'across-every-deployment-region.pdf';

    testWidgets('Copy file name copies the whole title', (tester) async {
      final copied = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await pump(tester, bytesSource(title: longTitle));

      await tester.tap(find.byTooltip('Copy file name'));
      await tester.pump();

      expect(copied, [longTitle]);
      // Unmounting cancels the check's revert timer.
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('hovering the title shows the whole name', (tester) async {
      await pump(tester, bytesSource(title: longTitle));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      await mouse.moveTo(tester.getCenter(find.text(longTitle)));
      await tester.pump(const Duration(seconds: 1));

      expect(
        find.text(longTitle),
        findsNWidgets(2),
        reason: 'the title, and its tooltip',
      );
    });

    testWidgets(
        'a long title ends in an ellipsis, with Copy file name on screen, at '
        'the narrowest pane', (tester) async {
      tester.view.physicalSize = const Size(PdfViewerPane.minWidth, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester, bytesSource(title: longTitle), canDownload: false);

      final title = tester.getRect(find.text(longTitle));
      final copy = tester.getRect(find.byTooltip('Copy file name'));
      expect(title.right, lessThanOrEqualTo(copy.left));
      expect(copy.right, lessThanOrEqualTo(PdfViewerPane.minWidth));
      expect(
        tester
            .renderObject<RenderParagraph>(
              find.descendant(
                of: find.text(longTitle),
                matching: find.byType(RichText),
              ),
            )
            .didExceedMaxLines,
        isTrue,
      );
    });
  });

  group('header layout', () {
    const view = 'View';
    const download = 'Download';
    const search = 'Search in document';
    const fullScreen = 'Full screen';
    const expand = 'Expand viewer';
    const all = {view, download, search, fullScreen, expand};
    const touch = TargetPlatform.android;
    const desktop = TargetPlatform.macOS;

    void setWidth(WidgetTester tester, double width) {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    /// Opens a document with every collapsible control: View (from its
    /// cited pages), Download, Search, Full screen and Expand. With [opened]
    /// false, the document is still opening.
    Future<void> open(
      WidgetTester tester, {
      PdfViewerSource? source,
      VoidCallback? onExpand,
      VoidCallback? onFullScreen,
      bool opened = true,
    }) async {
      await pump(
        tester,
        source ?? bytesSource(),
        citedPages: const {2},
        expand: PdfExpand(reset: false, onPressed: onExpand ?? () {}),
        fullScreen:
            PdfFullScreen(exit: false, onPressed: onFullScreen ?? () {}),
      );
      await tester.pump();
      if (!opened) return;
      // An outline puts the Contents button in the leading slot, which the
      // layout counts as a button. Without it, the slot holds the narrower
      // file icon, and the title has more room than the layout counts.
      views.document.outline = const [PdfTocEntry(title: 'One', page: 1)];
      views.ready();
      await tester.pumpAndSettle();
    }

    testWidgets(
      'sizes its controls as the theme sizes an IconButton',
      (tester) async {
        late ThemeData theme;
        await tester.pumpWidget(
          MaterialApp(
            theme: soliplexLightTheme(),
            home: Builder(
              builder: (context) {
                theme = Theme.of(context);
                return Center(
                  child: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () {},
                  ),
                );
              },
            ),
          ),
        );

        expect(
          tester.getSize(find.byType(IconButton)).width,
          pdfHeaderButtonWidth(theme),
        );
      },
      variant: TargetPlatformVariant(const {touch, desktop}),
    );

    for (final (platform, rows) in [
      (
        touch,
        [
          (592.0, false, all, false),
          (591.0, false, {search, fullScreen, expand}, true),
          (544.0, false, {search, fullScreen, expand}, true),
          (543.0, false, {fullScreen, expand}, true),
          (496.0, false, {fullScreen, expand}, true),
          (495.0, false, {expand}, true),
          (448.0, false, {expand}, true),
          (447.0, false, <String>{}, true),
          (400.0, false, <String>{}, true),
          (640.0, true, all, true),
          (639.0, true, {download, search, fullScreen, expand}, true),
          (592.0, true, {download, search, fullScreen, expand}, true),
          (591.0, true, {search, fullScreen, expand}, true),
          (544.0, true, {search, fullScreen, expand}, true),
          (543.0, true, {fullScreen, expand}, true),
        ],
      ),
      (
        desktop,
        [
          (520.0, false, all, false),
          (519.0, false, {search, fullScreen, expand}, true),
          (480.0, false, {search, fullScreen, expand}, true),
          (479.0, false, {fullScreen, expand}, true),
          (440.0, false, {fullScreen, expand}, true),
          (439.0, false, {expand}, true),
          (400.0, false, {expand}, true),
          (399.0, false, <String>{}, true),
          (360.0, false, <String>{}, true),
          (560.0, true, all, true),
          (559.0, true, {download, search, fullScreen, expand}, true),
          (520.0, true, {download, search, fullScreen, expand}, true),
          (519.0, true, {search, fullScreen, expand}, true),
          (480.0, true, {search, fullScreen, expand}, true),
          (479.0, true, {fullScreen, expand}, true),
        ],
      ),
    ]) {
      for (final (width, isLink, shown, more) in rows) {
        final kind = isLink ? 'a link' : 'a fetched file';
        testWidgets(
          '$kind at $width px shows ${shown.isEmpty ? 'no control' : shown}'
          '${more ? ' and More' : ''}',
          (tester) async {
            setWidth(tester, width);
            await open(tester, source: isLink ? linkSource : null);

            for (final control in all) {
              expect(
                find.byTooltip(control),
                shown.contains(control) ? findsOneWidget : findsNothing,
                reason: control,
              );
            }
            expect(
                find.byTooltip('More'), more ? findsOneWidget : findsNothing);

            final titleColumn = tester.getSize(
              find
                  .ancestor(
                    of: find.text(isLink ? 'paper.pdf' : 'report.pdf'),
                    matching: find.byType(Expanded),
                  )
                  .first,
            );
            final copy = tester.getSize(find.byTooltip('Copy file name'));
            expect(
              titleColumn.width - copy.width,
              greaterThanOrEqualTo(pdfHeaderTitleFloor),
            );
          },
          variant: TargetPlatformVariant.only(platform),
        );
      }
    }

    testWidgets(
        'puts Zoom first and More beside Close, the next control to move '
        'into More beside it', (tester) async {
      await open(tester, source: linkSource);

      const tooltips = [
        'Zoom out',
        'Zoom in',
        expand,
        fullScreen,
        search,
        download,
        view,
        'More',
        'Close',
      ];
      final lefts = [
        for (final tooltip in tooltips)
          tester.getTopLeft(find.byTooltip(tooltip)).dx,
      ];
      expect(lefts, orderedEquals([...lefts]..sort()), reason: '$tooltips');
    });

    group('View before the document opens', () {
      bool viewEnabled(WidgetTester tester) => tester
          .widget<PopupMenuButton<VoidCallback?>>(
            find.ancestor(
              of: find.byTooltip(view),
              matching: find.byType(PopupMenuButton<VoidCallback?>),
            ),
          )
          .enabled;

      Set<String> shownControls() => {
            for (final control in all)
              if (find.byTooltip(control).evaluate().isNotEmpty) control,
          };

      testWidgets('counts toward the layout before the document opens',
          (tester) async {
        setWidth(tester, 500);
        await pump(
          tester,
          bytesSource(),
          citedPages: const {2},
          expand: PdfExpand(reset: false, onPressed: () {}),
        );
        await tester.pump();
        final before = shownControls();
        final moreBefore = find.byTooltip('More').evaluate().length;
        expect(before, {search, expand});
        expect(moreBefore, 1);

        views.ready();
        await tester.pump();

        expect(shownControls(), before);
        expect(find.byTooltip('More'), findsNWidgets(moreBefore));
      });

      for (final (label, passage, loadIndexedText) in [
        (
          'a passage',
          const PdfPassage(
            anchor: [
              PdfPassageBox(
                  page: 1, left: 10, top: 500, right: 300, bottom: 450),
            ],
          ),
          null,
        ),
        ('indexed text', null, () async => const <PdfTextBlock>[]),
      ]) {
        testWidgets('shows for $label alone', (tester) async {
          await pump(
            tester,
            bytesSource(),
            passage: passage,
            loadIndexedText: loadIndexedText,
          );
          await tester.pump();

          expect(find.byTooltip(view), findsOneWidget);
        });
      }

      testWidgets('is disabled until the document opens', (tester) async {
        await pump(tester, bytesSource(), citedPages: const {2});
        await tester.pump();
        expect(viewEnabled(tester), isFalse);

        views.ready();
        await tester.pump();
        expect(viewEnabled(tester), isTrue);
      });

      testWidgets('is absent once the document cannot open', (tester) async {
        await pump(tester, bytesSource(), citedPages: const {2});
        await tester.pump();
        views.last.onLoadFailed(Exception('not a PDF'), null);
        await tester.pump();

        expect(find.byTooltip(view), findsNothing);
      });

      testWidgets('is absent for a document too large to open', (tester) async {
        await pump(
          tester,
          bytesSource(sizeBytes: pdfViewerSizeCapBytes + 1),
          citedPages: const {2},
        );

        expect(find.byTooltip(view), findsNothing);
      });
    });

    group('More at the narrowest pane', () {
      Future<void> choose(WidgetTester tester, String label) async {
        await tester.tap(find.byTooltip('More'));
        await tester.pumpAndSettle();
        // The entry takes the tap, not its text.
        await tester.tap(
          find.ancestor(
            of: find.text(label),
            matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
          ),
        );
        await tester.pumpAndSettle();
      }

      testWidgets(
          'lists the moved controls in header order, View as a section, '
          'then its own', (tester) async {
        setWidth(tester, PdfViewerPane.minWidth);
        await open(tester, source: linkSource);

        await tester.tap(find.byTooltip('More'));
        await tester.pumpAndSettle();

        const labels = [
          expand,
          fullScreen,
          search,
          download,
          'View',
          'Only cited pages',
          'Open in browser',
        ];
        final tops = [
          for (final label in labels) tester.getTopLeft(find.text(label)).dy,
        ];
        expect(tops, orderedEquals([...tops]..sort()), reason: '$labels');
      });

      testWidgets('offers no Open in browser for a fetched file',
          (tester) async {
        setWidth(tester, PdfViewerPane.minWidth);
        await open(tester);

        await tester.tap(find.byTooltip('More'));
        await tester.pumpAndSettle();

        expect(find.text(search), findsOneWidget);
        expect(find.text('Open in browser'), findsNothing);
      });

      testWidgets('lists Search disabled and no View before the document opens',
          (tester) async {
        setWidth(tester, PdfViewerPane.minWidth);
        await open(tester, opened: false);

        await tester.tap(find.byTooltip('More'));
        // The shimmer of the contents being read never settles.
        await tester.pump(const Duration(seconds: 1));

        expect(find.text('View'), findsNothing);
        expect(
          tester
              .widget<PopupMenuItem<VoidCallback?>>(
                find.ancestor(
                  of: find.text(search),
                  matching: find.byType(PopupMenuItem<VoidCallback?>),
                ),
              )
              .enabled,
          isFalse,
        );
      });

      testWidgets('toggles a View option', (tester) async {
        setWidth(tester, PdfViewerPane.minWidth);
        await open(tester);

        await choose(tester, 'Only cited pages');

        expect(views.document.onlyPages.last, {2});
      });

      testWidgets('opens and closes the search bar', (tester) async {
        setWidth(tester, PdfViewerPane.minWidth);
        await open(tester);

        await choose(tester, search);
        expect(find.byType(TextField), findsOneWidget);

        await choose(tester, 'Close search');
        expect(find.byType(TextField), findsNothing);
      });

      testWidgets('offers no download while one runs', (tester) async {
        setWidth(tester, PdfViewerPane.minWidth);
        await open(tester);

        await choose(tester, download);

        downloadState.value = const DownloadRunning();
        await tester.tap(find.byTooltip('More'));
        await tester.pumpAndSettle();
        final entry = tester.widget<PopupMenuItem<VoidCallback?>>(
          find.ancestor(
            of: find.text('Downloading'),
            matching: find.byType(PopupMenuItem<VoidCallback?>),
          ),
        );
        expect(entry.enabled, isFalse);
      });

      group('a download started while Download is in More', () {
        const other = 'thread-upload:r/t/other.pdf';

        testWidgets('says it runs, then that it saved, under the header',
            (tester) async {
          setWidth(tester, PdfViewerPane.minWidth);
          await open(tester);

          await choose(tester, download);
          downloadState.value = const DownloadRunning();
          await tester.pump();
          expect(find.text('Downloading report.pdf'), findsOneWidget);

          downloadState.value = const DownloadSaved();
          attempt.complete();
          await tester.pump();
          expect(find.text('Downloading report.pdf'), findsNothing);
          expect(find.text('Saved report.pdf'), findsOneWidget);
        });

        testWidgets('keeps saying it runs when a start arrives during it',
            (tester) async {
          setWidth(tester, PdfViewerPane.minWidth);
          downloadState.value = const DownloadFailed('No connection');
          await open(tester);

          await tester.tap(find.text('Retry'));
          downloadState.value = const DownloadRunning();
          // Tapped again before the notice rebuilds without its Retry.
          await tester.tap(find.text('Retry'));
          await tester.pump();

          expect(find.text('Downloading report.pdf'), findsOneWidget);
        });

        testWidgets('says it saved for as long as the save shows',
            (tester) async {
          setWidth(tester, PdfViewerPane.minWidth);
          await open(tester);
          await choose(tester, download);
          downloadState.value = const DownloadSaved();
          attempt.complete();
          await tester.pump();

          await tester.pump(successNoticeDismissDelay);
          expect(find.text('Saved report.pdf'), findsOneWidget);

          downloadState.value = const DownloadIdle();
          await tester.pump();
          expect(find.text('Saved report.pdf'), findsNothing);
        });

        testWidgets('says nothing of a later download once its own save ends',
            (tester) async {
          setWidth(tester, PdfViewerPane.minWidth);
          await open(tester);
          await choose(tester, download);
          downloadState.value = const DownloadRunning();
          await tester.pump();
          expect(find.text('Downloading report.pdf'), findsOneWidget);
          downloadState.value = const DownloadSaved();
          attempt.complete();
          await tester.pump();
          downloadState.value = const DownloadIdle();
          await tester.pump();

          downloadState.value = const DownloadRunning();
          await tester.pump();

          expect(find.text('Downloading report.pdf'), findsNothing);
        });

        testWidgets(
            'says nothing of a later download once its own ended unsaved',
            (tester) async {
          setWidth(tester, PdfViewerPane.minWidth);
          await open(tester);
          await choose(tester, download);
          // Declined at its confirm: the state never left idle.
          attempt.complete();
          await tester.pump();

          downloadState.value = const DownloadRunning();
          await tester.pump();

          expect(find.text('Downloading report.pdf'), findsNothing);
        });

        testWidgets(
            'says nothing of a later download once one from the page has '
            'saved', (tester) async {
          setWidth(tester, PdfViewerPane.minWidth);
          await pump(tester, bytesSource());
          await tester.pump();
          // A password the reader cannot give: the page offers its own
          // Download, and Try again.
          unawaited(Future.value(views.last.passwordProvider()));
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          await tester.tap(find.text('Cancel'));
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          views.last.onLoadFailed(Exception('password'), null);
          await tester.pump();
          await tester.tap(find.text('Download'));
          downloadState.value = const DownloadSaved();
          attempt.complete();
          await tester.pump();
          downloadState.value = const DownloadIdle();
          await tester.pump();
          await tester.tap(find.text('Try again'));
          await tester.pump();
          views.ready();
          await tester.pump();

          downloadState.value = const DownloadRunning();
          await tester.pump();

          expect(find.text('Downloading report.pdf'), findsNothing);
        });

        testWidgets('says how its download goes on its own file alone',
            (tester) async {
          setWidth(tester, PdfViewerPane.minWidth);
          await open(tester);
          await choose(tester, download);
          downloadState.value = const DownloadRunning();
          await tester.pump();

          await open(tester,
              source: bytesSource(key: other, title: 'other.pdf'));
          expect(find.text('Downloading other.pdf'), findsNothing);

          await open(tester);
          expect(find.text('Downloading report.pdf'), findsOneWidget);
        });

        testWidgets(
            "keeps saying how a second file's download goes once the first "
            "file's attempt ends", (tester) async {
          setWidth(tester, PdfViewerPane.minWidth);
          await open(tester);
          await choose(tester, download);
          final first = attempt;
          await open(tester,
              source: bytesSource(key: other, title: 'other.pdf'));
          await choose(tester, download);
          // One state stands for both files: the first file's save, then
          // the second file's download.
          downloadState.value = const DownloadSaved();
          first.complete();
          await tester.pump();

          downloadState.value = const DownloadRunning();
          await tester.pump();

          expect(find.text('Downloading other.pdf'), findsOneWidget);
        });

        testWidgets('ends quietly when the viewer closes before its save ends',
            (tester) async {
          setWidth(tester, PdfViewerPane.minWidth);
          await open(tester);
          await choose(tester, download);
          downloadState.value = const DownloadSaved();
          attempt.complete();
          await tester.pump();

          await tester.pumpWidget(const SizedBox());
          downloadState.value = const DownloadIdle();
          await tester.pump();

          expect(tester.takeException(), isNull);
        });

        testWidgets('says nothing of the save once its running is dismissed',
            (tester) async {
          setWidth(tester, PdfViewerPane.minWidth);
          await open(tester);
          await choose(tester, download);
          downloadState.value = const DownloadRunning();
          await tester.pump();

          await tester.tap(find.byTooltip('Dismiss'));
          downloadState.value = const DownloadSaved();
          attempt.complete();
          await tester.pump();

          expect(find.text('Saved report.pdf'), findsNothing);
        });

        testWidgets('says no more once dismissed', (tester) async {
          setWidth(tester, PdfViewerPane.minWidth);
          await open(tester);
          await choose(tester, download);
          downloadState.value = const DownloadSaved();
          attempt.complete();
          await tester.pump();

          await tester.tap(find.byTooltip('Dismiss'));
          await tester.pump();

          expect(find.text('Saved report.pdf'), findsNothing);
        });

        testWidgets('says nothing while Download is in the header',
            (tester) async {
          await open(tester);

          await tester.tap(find.byTooltip(download));
          downloadState.value = const DownloadRunning();
          await tester.pump();

          expect(find.text('Downloading report.pdf'), findsNothing);
        });

        testWidgets('says nothing of a download not started in this viewer',
            (tester) async {
          downloadState.value = const DownloadSaved();
          setWidth(tester, PdfViewerPane.minWidth);
          await open(tester);

          expect(find.text('Saved report.pdf'), findsNothing);
        });

        testWidgets(
            'says it runs once the header narrows and Download moves into '
            'More', (tester) async {
          await open(tester);
          await tester.tap(find.byTooltip(download));
          downloadState.value = const DownloadRunning();
          await tester.pump();

          setWidth(tester, PdfViewerPane.minWidth);
          await tester.pump();

          expect(find.text('Downloading report.pdf'), findsOneWidget);
        });
      });

      testWidgets('expands the viewer', (tester) async {
        var expanded = 0;
        setWidth(tester, PdfViewerPane.minWidth);
        await open(tester, onExpand: () => expanded++);

        await choose(tester, expand);

        expect(expanded, 1);
      });

      testWidgets('enters full screen', (tester) async {
        var entered = 0;
        setWidth(tester, PdfViewerPane.minWidth);
        await open(tester, onFullScreen: () => entered++);

        await choose(tester, fullScreen);

        expect(entered, 1);
      });
    });
  });

  group('controls', () {
    testWidgets('searches as the user types and steps through matches',
        (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();

      await tester.tap(find.byTooltip('Search in document'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'retrieval');
      expect(views.document.searches.last, 'retrieval');

      views.document.report(
        const PdfViewStatus(matchCount: 3, currentMatch: 0),
      );
      await tester.pump();
      expect(find.text('1 of 3'), findsOneWidget);

      await tester.tap(find.byTooltip('Next match'));
      await tester.tap(find.byTooltip('Previous match'));
      expect(
        views.document.calls,
        containsAllInOrder(['nextMatch', 'previousMatch']),
      );

      await tester.tap(find.byTooltip('Close search'));
      await tester.pump();
      expect(views.document.searches.last, '', reason: 'closing clears it');
      expect(find.byType(TextField), findsNothing);
    });

    Future<void> searchWithMatches(
      WidgetTester tester, {
      PdfPassage? passage,
    }) async {
      await pump(tester, bytesSource(), passage: passage);
      await tester.pump();
      views.ready();
      await tester.pump();
      await tester.tap(find.byTooltip('Search in document'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'retrieval');
      views.document.report(
        const PdfViewStatus(matchCount: 47, currentMatch: 15),
      );
      await tester.pump();
      views.document.calls.clear();
    }

    testWidgets('labels the keyboard action Search', (tester) async {
      await searchWithMatches(tester);

      expect(
        tester.testTextInput.setClientArgs?['inputAction'],
        TextInputAction.search.toString(),
      );
    });

    testWidgets('Enter steps forward and Shift+Enter back', (tester) async {
      await searchWithMatches(tester);

      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);

      expect(views.document.calls, ['nextMatch', 'previousMatch']);
    });

    testWidgets('F3 steps forward and Shift+F3 back', (tester) async {
      await searchWithMatches(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.f3);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f3);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);

      expect(views.document.calls, ['nextMatch', 'previousMatch']);
    });

    testWidgets('Escape clears the search and keeps the passage',
        (tester) async {
      const passage = PdfPassage(
        anchor: [
          PdfPassageBox(page: 1, left: 10, top: 700, right: 200, bottom: 680),
        ],
      );
      await searchWithMatches(tester, passage: passage);
      final shown = [...views.document.passages];
      expect(shown, contains(passage));

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(views.document.searches.last, '');
      expect(find.byType(TextField), findsNothing);
      expect(views.document.passages, shown);
    });

    testWidgets('announces the current match politely', (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await searchWithMatches(tester);

        final node =
            tester.getSemantics(find.bySemanticsLabel('Match 16 of 47'));
        expect(node.flagsCollection.isLiveRegion, isTrue);
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('announces a search with no current match', (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await searchWithMatches(tester);
        views.document.report(const PdfViewStatus());
        await tester.pump();

        final node = tester.getSemantics(find.bySemanticsLabel('No matches'));
        expect(node.flagsCollection.isLiveRegion, isTrue);
      } finally {
        semantics.dispose();
      }
    });

    /// Pumps the pane with [beside] to its left, and opens its document.
    /// The pane moves to a new parent as [moved] turns true. Returns the
    /// home route's context.
    Future<BuildContext> pumpWithBeside(
      WidgetTester tester,
      Widget beside, {
      required ValueNotifier<bool> moved,
    }) async {
      final paneKey = GlobalKey();
      late BuildContext home;
      await tester.pumpWidget(
        MaterialApp(
          theme: soliplexLightTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                home = context;
                return ValueListenableBuilder(
                  valueListenable: moved,
                  builder: (context, isMoved, _) {
                    final pane = PdfViewerPane(
                      key: paneKey,
                      source: bytesSource(),
                      documentViewFactory: views.call,
                      onClose: () {},
                    );
                    return Row(
                      children: [
                        SizedBox(width: 200, child: beside),
                        Expanded(
                          child: isMoved ? KeyedSubtree(child: pane) : pane,
                        ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();
      views.ready();
      await tester.pump();
      return home;
    }

    for (final (last, inPane) in [('beside it', false), ('in it', true)]) {
      testWidgets(
          'a move under a dialog leaves focus in the dialog, with focus last '
          '$last', (tester) async {
        final moved = ValueNotifier(false);
        addTearDown(moved.dispose);
        final outside = FocusNode();
        addTearDown(outside.dispose);
        final inDialog = FocusNode();
        addTearDown(inDialog.dispose);
        final home = await pumpWithBeside(
          tester,
          TextField(focusNode: outside),
          moved: moved,
        );
        await tester.tap(find.byType(TextField));
        await tester.pump();
        expect(outside.hasPrimaryFocus, isTrue);
        if (inPane) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(
            FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<PdfViewerPane>(),
            isNotNull,
          );
        }
        unawaited(
          showDialog<void>(
            context: home,
            builder: (_) => Dialog(
              child: TextField(focusNode: inDialog, autofocus: true),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(inDialog.hasPrimaryFocus, isTrue);
        final pane = tester.state(find.byType(PdfViewerPane));

        moved.value = true;
        await tester.pumpAndSettle();

        expect(tester.state(find.byType(PdfViewerPane)), same(pane));
        expect(inDialog.hasPrimaryFocus, isTrue);
      });
    }

    group('find shortcut', () {
      bool focusInPane() =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<PdfViewerPane>() !=
          null;

      /// A spot in the header between its controls, which takes no focus.
      Offset blankHeaderSpot(WidgetTester tester) {
        final copy = tester.getRect(find.byTooltip('Copy file name'));
        final zoom = tester.getRect(find.byTooltip('Zoom out'));
        expect(copy.right, lessThan(zoom.left), reason: 'a gap between');
        return Offset((copy.right + zoom.left) / 2, zoom.center.dy);
      }

      /// Pumps the pane, opens its document when [ready], and tabs to the
      /// pane's first control, so focus is inside the pane.
      Future<void> focusPane(WidgetTester tester, {bool ready = true}) async {
        await pump(tester, bytesSource());
        await tester.pump();
        if (ready) {
          views.ready();
          await tester.pump();
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(
          focusInPane(),
          isTrue,
          reason: 'a control in the pane holds focus',
        );
      }

      /// Presses [key] with [held] down. Returns whether the app handled
      /// [key], which keeps it from the browser on the web.
      Future<bool> press(
        WidgetTester tester,
        LogicalKeyboardKey key, {
        required List<LogicalKeyboardKey> held,
      }) async {
        for (final modifier in held) {
          await tester.sendKeyDownEvent(modifier);
        }
        final handled = await tester.sendKeyDownEvent(key);
        await tester.sendKeyUpEvent(key);
        for (final modifier in held.reversed) {
          await tester.sendKeyUpEvent(modifier);
        }
        // Cmd+F's field asks for focus after the frame that builds it.
        await tester.pump();
        await tester.pump();
        return handled;
      }

      Future<bool> pressF(WidgetTester tester, LogicalKeyboardKey modifier) =>
          press(tester, LogicalKeyboardKey.keyF, held: [modifier]);

      EditableText field(WidgetTester tester) =>
          tester.widget<EditableText>(find.byType(EditableText));

      testWidgets('Tab skips the pane itself', (tester) async {
        await focusPane(tester);

        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          isNot('PDF viewer'),
        );
      });

      testWidgets(
        'Cmd+F opens the search with the field focused',
        (tester) async {
          await focusPane(tester);

          expect(await pressF(tester, LogicalKeyboardKey.metaLeft), isTrue);

          expect(find.byType(TextField), findsOneWidget);
          expect(field(tester).focusNode.hasFocus, isTrue);
        },
        variant: TargetPlatformVariant(
          const {TargetPlatform.macOS, TargetPlatform.iOS},
        ),
      );

      testWidgets(
        'Ctrl+F opens the search with the field focused',
        (tester) async {
          await focusPane(tester);

          await pressF(tester, LogicalKeyboardKey.controlLeft);

          expect(find.byType(TextField), findsOneWidget);
          expect(field(tester).focusNode.hasFocus, isTrue);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.windows),
      );

      testWidgets(
        'Ctrl+F on a Mac opens nothing',
        (tester) async {
          await focusPane(tester);

          await pressF(tester, LogicalKeyboardKey.controlLeft);

          expect(find.byType(TextField), findsNothing);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      Future<void> searchFor(WidgetTester tester, String query) async {
        await focusPane(tester);
        await tester.tap(find.byTooltip('Search in document'));
        await tester.pump();
        await tester.enterText(find.byType(TextField), query);
      }

      testWidgets(
        'Cmd+F with the search open focuses the field again',
        (tester) async {
          await searchFor(tester, 'retrieval');
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(field(tester).focusNode.hasFocus, isFalse);

          await pressF(tester, LogicalKeyboardKey.metaLeft);

          expect(field(tester).focusNode.hasFocus, isTrue);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      testWidgets(
        'Cmd+F after a click on blank header focuses the field again',
        (tester) async {
          await searchFor(tester, 'retrieval');
          await tester.tapAt(blankHeaderSpot(tester));
          await tester.pump();
          expect(field(tester).focusNode.hasFocus, isFalse);

          expect(await pressF(tester, LogicalKeyboardKey.metaLeft), isTrue);

          expect(field(tester).focusNode.hasFocus, isTrue);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      testWidgets(
        'Cmd+F after a click on the pane takes focus from a button beside it',
        (tester) async {
          final moved = ValueNotifier(false);
          addTearDown(moved.dispose);
          final button = FocusNode();
          addTearDown(button.dispose);
          await pumpWithBeside(
            tester,
            TextButton(
              focusNode: button,
              onPressed: () {},
              child: const Text('Beside'),
            ),
            moved: moved,
          );
          button.requestFocus();
          await tester.pump();
          await tester.tapAt(
            blankHeaderSpot(tester),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();

          expect(await pressF(tester, LogicalKeyboardKey.metaLeft), isTrue);

          expect(field(tester).focusNode.hasFocus, isTrue);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      testWidgets('a drag across the pane focuses it', (tester) async {
        await pump(tester, bytesSource());
        await tester.pump();
        views.ready();
        await tester.pump();

        await tester.dragFrom(blankHeaderSpot(tester), const Offset(0, 200));
        await tester.pump();

        expect(focusInPane(), isTrue);
      });

      // The field already holds focus, so its select-all on focus does not
      // run.
      testWidgets(
        'Cmd+F in the search field selects the whole query',
        (tester) async {
          await searchFor(tester, 'retrieval');
          expect(
            field(tester).controller.selection,
            const TextSelection.collapsed(offset: 9),
          );

          await pressF(tester, LogicalKeyboardKey.metaLeft);

          expect(
            field(tester).controller.selection,
            const TextSelection(baseOffset: 0, extentOffset: 9),
          );
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      testWidgets(
        'Cmd+F before the document opens leaves the search closed',
        (tester) async {
          await focusPane(tester, ready: false);

          expect(await pressF(tester, LogicalKeyboardKey.metaLeft), isFalse);
          views.ready();
          await tester.pump();

          expect(find.byType(TextField), findsNothing);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      for (final (name, modifier, platforms) in [
        (
          'Cmd',
          LogicalKeyboardKey.metaLeft,
          {TargetPlatform.macOS, TargetPlatform.iOS},
        ),
        ('Ctrl', LogicalKeyboardKey.controlLeft, {TargetPlatform.windows}),
      ]) {
        testWidgets(
          '$name+G steps forward and Shift+$name+G back, in the field and out',
          (tester) async {
            await searchWithMatches(tester);
            final shift = LogicalKeyboardKey.shiftLeft;
            final g = LogicalKeyboardKey.keyG;
            expect(field(tester).focusNode.hasFocus, isTrue);
            expect(await press(tester, g, held: [modifier]), isTrue);
            expect(await press(tester, g, held: [shift, modifier]), isTrue);

            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pump();
            expect(field(tester).focusNode.hasFocus, isFalse);
            expect(await press(tester, g, held: [modifier]), isTrue);
            expect(await press(tester, g, held: [shift, modifier]), isTrue);

            expect(views.document.calls, [
              'nextMatch',
              'previousMatch',
              'nextMatch',
              'previousMatch',
            ]);
          },
          variant: TargetPlatformVariant(platforms),
        );
      }

      testWidgets(
        'Ctrl+G on a Mac does not step',
        (tester) async {
          await searchWithMatches(tester);

          final handled = await press(
            tester,
            LogicalKeyboardKey.keyG,
            held: [LogicalKeyboardKey.controlLeft],
          );

          expect(handled, isFalse);
          expect(views.document.calls, isEmpty);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      testWidgets(
        'Cmd+G and Shift+Cmd+G with the search closed pass the key on',
        (tester) async {
          await focusPane(tester);
          final meta = LogicalKeyboardKey.metaLeft;
          final shift = LogicalKeyboardKey.shiftLeft;
          final g = LogicalKeyboardKey.keyG;

          expect(await press(tester, g, held: [meta]), isFalse);
          expect(await press(tester, g, held: [shift, meta]), isFalse);
          expect(views.document.calls, isEmpty);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );
    });

    // With pages hidden, a search finds matches without going to one.
    for (final (count, label) in [(3, '3 matches'), (1, '1 match')]) {
      testWidgets('counts $label while none is chosen', (tester) async {
        await pump(tester, bytesSource());
        await tester.pump();
        views.ready();
        await tester.pump();
        await tester.tap(find.byTooltip('Search in document'));
        await tester.pump();
        await tester.enterText(find.byType(TextField), 'retrieval');

        views.document.report(PdfViewStatus(matchCount: count));
        await tester.pump();

        expect(find.text(label), findsOneWidget);
      });
    }

    testWidgets('says when nothing matched', (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();
      await tester.tap(find.byTooltip('Search in document'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'absent');
      await tester.pump();

      expect(find.text('No matches'), findsOneWidget);
    });

    testWidgets('zooms from the header', (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();

      await tester.tap(find.byTooltip('Zoom in'));
      await tester.tap(find.byTooltip('Zoom out'));
      expect(views.document.calls, ['zoomIn', 'zoomOut']);
    });

    testWidgets('disables zoom until the document opens', (tester) async {
      IconButton zoom(String tooltip) => tester.widget<IconButton>(
            find.ancestor(
              of: find.byTooltip(tooltip),
              matching: find.byType(IconButton),
            ),
          );
      await pump(tester, bytesSource());
      await tester.pump();

      expect(zoom('Zoom in').onPressed, isNull);
      expect(zoom('Zoom out').onPressed, isNull);

      views.ready();
      await tester.pump();
      expect(zoom('Zoom in').onPressed, isNotNull);
      expect(zoom('Zoom out').onPressed, isNotNull);
    });

    testWidgets('shows no More for a fetched file with room for every control',
        (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();

      expect(find.byTooltip('More'), findsNothing);
    });

    testWidgets('offers the browser in More for a link', (tester) async {
      await pump(tester, linkSource, canDownload: false);
      views.ready();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      expect(find.text('Open in browser'), findsOneWidget);
    });

    testWidgets('a new page for the same document moves to it', (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();

      await pump(tester, bytesSource(), initialPage: 4);
      expect(views.document.calls, ['goToPage 4']);
      expect(fetches, 1, reason: 'not fetched again');
    });

    testWidgets('opened again at the same page, goes back to it',
        (tester) async {
      await pump(tester, bytesSource(), initialPage: 4);
      await tester.pump();
      views.ready();
      await tester.pump();

      await pump(tester, bytesSource(), initialPage: 4);
      expect(views.document.calls, isEmpty, reason: 'not opened again');

      await pump(tester, bytesSource(), initialPage: 4, openCount: 1);
      expect(views.document.calls, ['goToPage 4']);
      expect(fetches, 1, reason: 'not fetched again');
    });

    testWidgets('another document replaces this one', (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();

      await pump(tester, bytesSource(key: 'room-upload:r/other.pdf'));
      await tester.pump();
      expect(fetches, 2);
      expect(views.last.sourceName, 'room-upload:r/other.pdf');
    });
  });

  group('passages', () {
    const first = PdfPassage(
      anchor: [
        PdfPassageBox(page: 2, left: 10, top: 700, right: 300, bottom: 650),
      ],
    );
    const second = PdfPassage(
      anchor: [
        PdfPassageBox(page: 3, left: 10, top: 500, right: 300, bottom: 450),
      ],
      context: [
        PdfPassageBox(page: 3, left: 10, top: 600, right: 300, bottom: 510),
      ],
    );

    testWidgets('marks the passage once the document is open', (tester) async {
      await pump(tester, bytesSource(), passage: first);
      await tester.pump();
      expect(views.document.passages, isEmpty, reason: 'not open yet');

      views.ready();
      await tester.pump();
      expect(views.document.passages, [first]);
    });

    testWidgets('another passage in the same document moves to it',
        (tester) async {
      await pump(tester, bytesSource(), passage: first);
      await tester.pump();
      views.ready();
      await tester.pump();

      await pump(tester, bytesSource(), passage: second);
      await pump(tester, bytesSource(), passage: second);
      await pump(tester, bytesSource());

      // Context is left out until Show context is on.
      expect(views.document.passages, [
        first,
        PdfPassage(anchor: second.anchor),
        null,
      ]);
      expect(fetches, 1, reason: 'not fetched again');
    });

    group('with boxes on pages the document lacks', () {
      const kept = PdfPassageBox(
        page: 2,
        left: 10,
        top: 700,
        right: 300,
        bottom: 650,
      );
      PdfPassageBox on(int page) => PdfPassageBox(
          page: page, left: 10, top: 500, right: 300, bottom: 450);
      final offPages = PdfPassage(
        anchor: [on(0), kept, on(9)],
        context: [on(7), on(3)],
      );

      late MemorySink sink;

      setUp(() {
        sink = MemorySink();
        LogManager.instance.addSink(sink);
      });

      tearDown(LogManager.instance.reset);

      List<LogRecord> dropped() => sink.records
          .where(
            (r) =>
                r.message == 'Passage boxes fall on pages the document lacks',
          )
          .toList();

      testWidgets('marks only the boxes it has, and logs the rest',
          (tester) async {
        await pump(tester, bytesSource(), passage: offPages);
        await tester.pump();
        views.ready();
        await tester.pump();

        expect(views.document.passages, [
          const PdfPassage(anchor: [kept]),
        ]);
        final record = dropped().single;
        expect(record.level, LogLevel.warning);
        expect(record.attributes, {
          'source': 'thread-upload:r/t/report.pdf',
          'pages': [0, 7, 9],
          'pageCount': 5,
        });
      });

      testWidgets('logs them for another passage in the same document',
          (tester) async {
        await pump(tester, bytesSource(), passage: first);
        await tester.pump();
        views.ready();
        await tester.pump();
        expect(dropped(), isEmpty);

        await pump(tester, bytesSource(), passage: offPages);

        expect(views.document.passages.last, const PdfPassage(anchor: [kept]));
        expect(dropped().single.attributes['pages'], [0, 7, 9]);
      });

      testWidgets('leaves out context boxes it lacks, with Show context on',
          (tester) async {
        await pump(tester, bytesSource(), passage: offPages);
        await tester.pump();
        views.ready();
        await tester.pump();

        await toggleView(tester, 'Show context');

        expect(
          views.document.passages.last,
          PdfPassage(anchor: const [kept], context: [on(3)]),
        );
      });

      testWidgets('marks the context when the anchor is all off the document',
          (tester) async {
        final contextOnly = PdfPassage(anchor: [on(9)], context: [kept]);
        await pump(tester, bytesSource(), passage: contextOnly);
        await tester.pump();
        views.ready();
        await tester.pump();

        expect(views.document.passages, [
          const PdfPassage(anchor: [], context: [kept]),
        ]);
      });
    });

    testWidgets('opened again with the same passage, marks it and moves to it',
        (tester) async {
      await pump(tester, bytesSource(), initialPage: 2, passage: first);
      await tester.pump();
      views.ready();
      await tester.pump();

      await pump(
        tester,
        bytesSource(),
        initialPage: 2,
        passage: first,
        openCount: 1,
      );

      expect(views.document.passages, [first, first]);
      expect(views.document.reveals, [true, true]);
      expect(views.document.calls, ['goToPage 2']);
    });

    testWidgets('shows the banner under the header', (tester) async {
      await pump(
        tester,
        bytesSource(),
        banner: const Text('Citation 1 of 2'),
      );
      expect(find.text('Citation 1 of 2'), findsOneWidget);
    });

    test("a passage starts on its anchor's lowest page, else its context's",
        () {
      expect(first.firstPage, 2);
      expect(
        const PdfPassage(anchor: [], context: [
          PdfPassageBox(page: 5, left: 0, top: 1, right: 1, bottom: 0),
        ]).firstPage,
        5,
      );
      expect(const PdfPassage(anchor: []).firstPage, isNull);
      PdfPassageBox on(int page) =>
          PdfPassageBox(page: page, left: 0, top: 1, right: 1, bottom: 0);
      expect(PdfPassage(anchor: [on(4), on(2), on(3)]).firstPage, 2);
      expect(
        PdfPassage(anchor: const [], context: [on(6), on(5)]).firstPage,
        5,
      );
      expect(second, isNot(first));
      expect(
        second.hashCode,
        PdfPassage(
          anchor: [...second.anchor],
          context: [...second.context],
        ).hashCode,
      );
    });
  });

  group('view options', () {
    const passage = PdfPassage(
      anchor: [
        PdfPassageBox(page: 3, left: 10, top: 500, right: 300, bottom: 450),
      ],
      context: [
        PdfPassageBox(page: 3, left: 10, top: 600, right: 300, bottom: 510),
      ],
    );

    Future<void> open(
      WidgetTester tester, {
      Set<int>? citedPages = const {2, 4},
      PdfPassage? passage = passage,
      Future<List<PdfTextBlock>> Function()? load,
      bool onlyCited = true,
    }) async {
      await pump(
        tester,
        bytesSource(),
        passage: passage,
        citedPages: citedPages,
        loadIndexedText: load,
      );
      await tester.pump();
      views.ready();
      await tester.pump();
      // Only cited pages is off by default. Most of these tests are about
      // the pages it shows.
      if (onlyCited) await toggleView(tester, 'Only cited pages');
    }

    testWidgets('shows every page, and the passage, by default',
        (tester) async {
      await open(tester, onlyCited: false);

      expect(views.document.onlyPages, [null]);
      expect(find.textContaining('cited pages shown'), findsNothing);
      expect(
        views.document.passages.single,
        PdfPassage(anchor: passage.anchor),
      );
    });

    testWidgets('shows only the cited pages, and the passage, once asked',
        (tester) async {
      await open(tester);

      // The passage's own page joins the citations'.
      expect(views.document.onlyPages.last, {2, 3, 4});
      expect(find.textContaining('3 cited pages shown'), findsOneWidget);
      expect(
        views.document.passages.last,
        PdfPassage(anchor: passage.anchor),
      );
    });

    testWidgets('another document starts with Only cited pages off',
        (tester) async {
      await open(tester);

      await pump(
        tester,
        bytesSource(key: 'thread-upload:r/t/other.pdf'),
        passage: passage,
        citedPages: const {2, 4},
      );
      await tester.pump();
      views.ready();
      await tester.pump();

      expect(views.document.onlyPages.last, isNull);
      expect(find.textContaining('cited pages shown'), findsNothing);
      expect(await checkedInView(tester, 'Only cited pages'), isFalse);
    });

    group('cited pages the document lacks', () {
      late MemorySink sink;

      setUp(() {
        sink = MemorySink();
        LogManager.instance.addSink(sink);
      });

      tearDown(LogManager.instance.reset);

      List<LogRecord> dropped() => sink.records
          .where((r) => r.message == 'Cited pages fall outside the document')
          .toList();

      testWidgets('are left out, and logged', (tester) async {
        await open(tester, citedPages: const {2, 99});

        expect(views.document.onlyPages.last, {2, 3});
        expect(find.textContaining('2 cited pages shown'), findsOneWidget);
        final record = dropped().single;
        expect(record.level, LogLevel.warning);
        expect(record.attributes, {
          'source': 'thread-upload:r/t/report.pdf',
          'requested': [2, 99],
          'kept': [2],
          'pageCount': 5,
        });
      });

      testWidgets(
          'leave Only cited pages off and fixed, saying why, when they are '
          'all it names', (tester) async {
        await open(
          tester,
          citedPages: const {99},
          passage: null,
          load: () async => const [],
          onlyCited: false,
        );

        await tester.tap(find.byTooltip('View'));
        await tester.pumpAndSettle();
        final item = tester.widget<CheckedPopupMenuItem<VoidCallback?>>(
          menuItem('Only cited pages'),
        );
        expect(item.enabled, isFalse);
        expect(item.checked, isFalse);
        expect(
          find.text('None of the cited pages is in this document'),
          findsOneWidget,
        );
        expect(dropped().single.attributes['kept'], isEmpty);
      });

      testWidgets('are logged once more when the cited pages change',
          (tester) async {
        await open(tester);
        expect(dropped(), isEmpty, reason: 'all in the document');

        await pump(
          tester,
          bytesSource(),
          passage: passage,
          citedPages: const {2, 98},
        );
        await toggleView(tester, 'Show context');

        expect(dropped().single.attributes['requested'], [2, 98]);
      });

      testWidgets('are not logged again for another passage', (tester) async {
        await open(tester, citedPages: const {2, 99});

        await pump(
          tester,
          bytesSource(),
          passage: const PdfPassage(
            anchor: [
              PdfPassageBox(
                  page: 4, left: 10, top: 500, right: 300, bottom: 450),
            ],
          ),
          citedPages: const {2, 99},
        );

        expect(dropped(), hasLength(1));
      });

      testWidgets("leave a passage's pages the document lacks to its own log",
          (tester) async {
        await open(
          tester,
          passage: const PdfPassage(
            anchor: [
              PdfPassageBox(
                  page: 9, left: 10, top: 500, right: 300, bottom: 450),
            ],
          ),
        );

        expect(dropped(), isEmpty);
      });
    });

    testWidgets('lists what the document offers, with its defaults',
        (tester) async {
      await open(tester, load: () async => const [], onlyCited: false);

      expect(await checkedInView(tester, 'Only cited pages'), isFalse);
      expect(await checkedInView(tester, 'Show context'), isFalse);
      expect(await checkedInView(tester, 'Show indexed text'), isFalse);
    });

    PdfPassageBox on(int page) =>
        PdfPassageBox(page: page, left: 10, top: 500, right: 300, bottom: 450);

    /// The View menu's *Show context* entry for [passage], read with the
    /// menu open.
    Future<CheckedPopupMenuItem<VoidCallback?>> contextItem(
      WidgetTester tester,
      PdfPassage passage,
    ) async {
      await open(tester, passage: passage);
      await tester.tap(find.byTooltip('View'));
      await tester.pumpAndSettle();
      return tester.widget<CheckedPopupMenuItem<VoidCallback?>>(
        menuItem('Show context'),
      );
    }

    testWidgets('offers Show context, off, for an anchor and its context',
        (tester) async {
      final item = await contextItem(
        tester,
        PdfPassage(anchor: [on(2)], context: [on(3)]),
      );

      expect(item.enabled, isTrue);
      expect(item.checked, isFalse);
    });

    // The fake document has five pages.
    for (final (name, shown) in <(String, PdfPassage)>[
      ('no context', PdfPassage(anchor: [on(2)])),
      (
        'its context all off the document',
        PdfPassage(anchor: [on(2)], context: [on(9)]),
      ),
    ]) {
      testWidgets('shows Show context off and fixed for a passage with $name',
          (tester) async {
        final item = await contextItem(tester, shown);

        expect(item.enabled, isFalse);
        expect(item.checked, isFalse);
        expect(find.text('This passage has no context'), findsOneWidget);
        Color? colorOf(String text) => tester
            .widget<RichText>(
              find.descendant(
                of: find.text(text),
                matching: find.byType(RichText),
              ),
            )
            .text
            .style
            ?.color;
        expect(
          colorOf('This passage has no context'),
          colorOf('Show context'),
          reason: 'the note greys with its entry',
        );
      });
    }

    for (final (name, shown) in <(String, PdfPassage)>[
      ('context alone', PdfPassage(anchor: const [], context: [on(3)])),
      (
        'its anchor all off the document',
        PdfPassage(anchor: [on(9)], context: [on(3)]),
      ),
    ]) {
      testWidgets('shows Show context on and fixed for a passage with $name',
          (tester) async {
        final item = await contextItem(tester, shown);

        expect(item.enabled, isFalse);
        expect(item.checked, isTrue);
        expect(find.text('Only the context could be marked'), findsOneWidget);
      });
    }

    testWidgets('offers no Show context without a passage', (tester) async {
      await open(tester, passage: null);

      await tester.tap(find.byTooltip('View'));
      await tester.pumpAndSettle();

      expect(menuItem('Only cited pages'), findsOneWidget);
      expect(menuItem('Show context'), findsNothing);
    });

    // The fake document has five pages; the citations name 2 and 4.
    for (final (name, contextOnly) in <(String, PdfPassage)>[
      ('context alone', PdfPassage(anchor: const [], context: [on(5)])),
      (
        'its anchor all off the document',
        PdfPassage(anchor: [on(9)], context: [on(5)]),
      ),
    ]) {
      testWidgets('shows the context page of a passage with $name',
          (tester) async {
        await open(tester, passage: contextOnly);

        expect(views.document.onlyPages.last, {2, 4, 5});
      });
    }

    testWidgets("shows the context's pages while Show context is on",
        (tester) async {
      await open(tester,
          passage: PdfPassage(anchor: [on(3)], context: [on(5)]));
      expect(views.document.onlyPages.last, {2, 3, 4});

      await toggleView(tester, 'Show context');
      expect(views.document.onlyPages.last, {2, 3, 4, 5});

      await toggleView(tester, 'Show context');
      expect(views.document.onlyPages.last, {2, 3, 4});
    });

    testWidgets("adds a new passage's page to the cited pages", (tester) async {
      await open(tester);

      await pump(
        tester,
        bytesSource(),
        passage: PdfPassage(anchor: [on(5)]),
        citedPages: const {2, 4},
      );

      expect(views.document.onlyPages.last, {2, 4, 5});
    });

    testWidgets('follows the cited pages when only they change',
        (tester) async {
      await open(tester);

      await pump(
        tester,
        bytesSource(),
        passage: passage,
        citedPages: const {1, 2},
      );

      expect(views.document.onlyPages.last, {1, 2, 3});
    });

    for (final (name, uncited) in <(String, Set<int>?)>[
      ('none', null),
      ('only pages the document lacks', {99}),
    ]) {
      testWidgets('keeps Only cited pages on through citations naming $name',
          (tester) async {
        // Without a passage, whose page would show on its own.
        await open(tester, passage: null);

        await pump(tester, bytesSource(), citedPages: uncited);
        expect(views.document.onlyPages.last, isNull);

        await pump(tester, bytesSource(), citedPages: const {2, 4});
        expect(views.document.onlyPages.last, {2, 4});
      });
    }

    testWidgets('shows every page once Only cited pages is off',
        (tester) async {
      await open(tester);

      await toggleView(tester, 'Only cited pages');
      expect(views.document.onlyPages.last, isNull);
      expect(find.textContaining('cited pages shown'), findsNothing);

      await toggleView(tester, 'Only cited pages');
      expect(views.document.onlyPages.last, {2, 3, 4});
    });

    testWidgets('Show context marks it without moving the view',
        (tester) async {
      await open(tester);

      await toggleView(tester, 'Show context');

      expect(views.document.passages.last, passage);
      expect(views.document.reveals.last, isFalse);
    });

    testWidgets('follows the document showing every page for a search',
        (tester) async {
      await open(tester);

      // As the document does when going to a match on a hidden page.
      views.document.report(
        views.document.status.value.copyWith(onlyPages: () => null),
      );
      await tester.pump();

      // A new passage, stepping to another citation, keeps every page.
      await pump(
        tester,
        bytesSource(),
        passage: const PdfPassage(
          anchor: [
            PdfPassageBox(page: 2, left: 0, top: 1, right: 1, bottom: 0),
          ],
        ),
        citedPages: const {2, 4},
      );
      expect(views.document.onlyPages.last, isNull);

      // The option is off, so choosing it turns it on.
      await toggleView(tester, 'Only cited pages');
      expect(views.document.onlyPages.last, {2, 4});
    });

    testWidgets('expects the page count before the document is handed over',
        (tester) async {
      await pump(tester, bytesSource(), citedPages: const {2});
      await tester.pump();
      views.document.report(const PdfViewStatus(pageNumber: 1));

      expect(views.ready, throwsAssertionError);
    });

    testWidgets('offers no View menu where there is nothing to choose',
        (tester) async {
      await open(tester, citedPages: null, passage: null, onlyCited: false);

      expect(find.byTooltip('View'), findsNothing);
      expect(views.document.onlyPages, [null]);
    });

    testWidgets(
        'offers no View menu where the passage is off the document and '
        'nothing else is offered', (tester) async {
      await open(
        tester,
        citedPages: null,
        passage: PdfPassage(anchor: [on(9)]),
        onlyCited: false,
      );

      expect(find.byTooltip('View'), findsNothing);
    });
  });

  group('indexed text', () {
    const heading = PdfTextBlock(
      box: PdfPassageBox(page: 1, left: 10, top: 760, right: 200, bottom: 740),
      text: 'Chunking',
    );
    const paragraph = PdfTextBlock(
      box: PdfPassageBox(page: 1, left: 10, top: 700, right: 300, bottom: 650),
      text: 'Keep chunks large\nenough to carry their definitions.',
    );
    // As the real document reports them: with its page count.
    const typed = PdfViewStatus(pageNumber: 1, pageCount: 5);
    const scanned =
        PdfViewStatus(pageNumber: 1, pageCount: 5, textlessPages: {1});
    const hint =
        'Scanned pages: tap a paragraph to read, copy or ask about its text';

    late int loads;

    setUp(() => loads = 0);

    Future<List<PdfTextBlock>> loadText() async {
      loads++;
      return const [heading, paragraph];
    }

    Future<void> open(
      WidgetTester tester, {
      Future<List<PdfTextBlock>> Function()? load,
      PdfViewStatus status = scanned,
      bool canAsk = true,
    }) async {
      await pump(
        tester,
        bytesSource(),
        loadIndexedText: load ?? loadText,
        canAsk: canAsk,
      );
      await tester.pump();
      views.ready();
      views.document.report(status);
      await tester.pump();
    }

    testWidgets('makes a scanned page tappable, unframed, with the hint',
        (tester) async {
      await open(tester);

      expect(loads, 1);
      expect(views.document.textBlocks.last.blocks, [heading, paragraph]);
      expect(views.document.textBlocks.last.framed, isFalse);
      expect(find.text(hint), findsOneWidget);
    });

    testWidgets('gives no hint when no paragraph lies on a scanned page',
        (tester) async {
      // A picture-only cover: textless, while the indexed text is all on
      // the pages that follow.
      const onPageTwo = PdfTextBlock(
        box:
            PdfPassageBox(page: 2, left: 10, top: 700, right: 300, bottom: 650),
        text: 'The survey began in spring.',
      );
      await open(tester, load: () async => const [onPageTwo]);

      expect(views.document.textBlocks.last.blocks, [onPageTwo]);
      expect(find.text(hint), findsNothing);

      views.document.report(scanned.copyWith(textlessPages: {1, 2}));
      await tester.pump();
      expect(find.text(hint), findsOneWidget);
    });

    group('a scanned page with no paragraph', () {
      const message = 'No indexed text lies on the pages without text';
      const onPageTwo = PdfTextBlock(
        box:
            PdfPassageBox(page: 2, left: 10, top: 700, right: 300, bottom: 650),
        text: 'The survey began in spring.',
      );
      final checked = scanned.copyWith(checkedEveryPage: true);

      late MemorySink sink;

      setUp(() {
        sink = MemorySink();
        LogManager.instance.addSink(sink);
        addTearDown(LogManager.instance.reset);
      });

      List<LogRecord> logged() =>
          sink.records.where((r) => r.message == message).toList();

      testWidgets('is logged once every page is checked, and only once',
          (tester) async {
        await open(tester, load: () async => const [onPageTwo]);
        expect(logged(), isEmpty, reason: 'pages are still being checked');

        views.document.report(checked);
        await tester.pump();
        views.document.report(checked.copyWith(pageNumber: 2));
        await tester.pump();

        final record = logged().single;
        expect(
          record.attributes,
          containsPair('source', 'thread-upload:r/t/report.pdf'),
        );
        expect(record.attributes, containsPair('textlessPages', [1]));
        expect(record.attributes, containsPair('blocks', 1));
      });

      testWidgets('is logged when the text arrives after the check ends',
          (tester) async {
        final fetch = Completer<List<PdfTextBlock>>();
        await open(tester, load: () => fetch.future);
        views.document.report(checked);
        await tester.pump();
        expect(logged(), isEmpty, reason: 'no text yet');

        fetch.complete(const [onPageTwo]);
        await tester.pump();

        expect(logged(), hasLength(1));
      });

      testWidgets('is not logged when a paragraph lies on a scanned page',
          (tester) async {
        await open(tester, status: checked);

        expect(logged(), isEmpty);
      });

      testWidgets('is not logged when every page has text', (tester) async {
        await open(tester, load: () async => const [onPageTwo]);

        views.document.report(checked.copyWith(textlessPages: {}));
        await tester.pump();

        expect(logged(), isEmpty);
      });
    });

    testWidgets('waits for a page without text of its own', (tester) async {
      // With an outline, nothing else asks for the text: a document without
      // one fetches it at once, for its headings.
      views.document.outline = const [PdfTocEntry(title: 'One', page: 1)];
      await open(tester, status: typed);

      expect(loads, 0);
      expect(find.text(hint), findsNothing);

      views.document.report(scanned);
      await tester.pump();
      expect(loads, 1);
      expect(find.text(hint), findsOneWidget);
    });

    testWidgets('frames every block while Show indexed text is on',
        (tester) async {
      await open(tester, status: typed);

      await toggleView(tester, 'Show indexed text');
      expect(views.document.textBlocks.last.framed, isTrue);
      expect(find.text(hint), findsNothing, reason: 'no scanned page');

      await toggleView(tester, 'Show indexed text');
      expect(views.document.textBlocks.last.framed, isFalse);
      expect(loads, 1, reason: 'kept once fetched');
    });

    testWidgets('says so when Show indexed text cannot be had', (tester) async {
      await open(
        tester,
        status: typed,
        load: () async => throw const ApiException(
          message: 'boom',
          statusCode: 500,
        ),
      );

      await toggleView(tester, 'Show indexed text');

      expect(find.text("Couldn't load the indexed text."), findsOneWidget);
      expect(views.document.textBlocks, isEmpty);
      expect(await checkedInView(tester, 'Show indexed text'), isFalse);
    });

    testWidgets('says so when Show indexed text joins a fetch that then fails',
        (tester) async {
      final fetch = Completer<List<PdfTextBlock>>();
      await open(tester, load: () => fetch.future);

      // The contents also wait on the pending fetch, and their shimmer
      // repeats until it ends, so pumpAndSettle would time out: the menu is
      // pumped through instead.
      await tester.tap(find.byTooltip('View'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(menuItem('Show indexed text'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      fetch.completeError(
        const ApiException(message: 'boom', statusCode: 500),
      );
      await tester.pumpAndSettle();

      expect(find.text("Couldn't load the indexed text."), findsOneWidget);
      expect(await checkedInView(tester, 'Show indexed text'), isFalse);
    });

    testWidgets('Show indexed text tries again after a quiet failure',
        (tester) async {
      await open(
        tester,
        load: () async {
          loads++;
          if (loads == 1) {
            throw const ApiException(message: 'boom', statusCode: 500);
          }
          return const [heading, paragraph];
        },
      );
      expect(find.byType(SnackBar), findsNothing);

      await toggleView(tester, 'Show indexed text');

      expect(loads, 2);
      expect(views.document.textBlocks.last.blocks, [heading, paragraph]);
      expect(views.document.textBlocks.last.framed, isTrue);
    });

    testWidgets('a scan whose text cannot be had stays as it is',
        (tester) async {
      await open(
        tester,
        load: () async => throw const ApiException(
          message: 'boom',
          statusCode: 500,
        ),
      );

      expect(find.text(hint), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      views.document.report(scanned.copyWith(pageNumber: 2));
      await tester.pump();
      expect(views.document.textBlocks, isEmpty, reason: 'not tried again');
    });

    testWidgets('an Error from the fetch is logged by type, not tried again',
        (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(LogManager.instance.reset);
      await open(
        tester,
        load: () async {
          loads++;
          throw StateError('text its thrower wrote');
        },
      );

      views.document.report(scanned.copyWith(pageNumber: 2));
      await tester.pump();

      expect(loads, 1);
      final record = sink.records
          .where((r) => r.message == 'Fetching the indexed text failed')
          .single;
      expect(record.error, isNull);
      expect(record.attributes, containsPair('failure', 'StateError'));
      expect(
        record.attributes,
        containsPair('source', 'thread-upload:r/t/report.pdf'),
      );
      expect(
        '${record.message} ${record.attributes}',
        isNot(contains('text its thrower wrote')),
      );
    });

    testWidgets('a reopened document does not fetch a failed text again',
        (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(LogManager.instance.reset);
      await open(
        tester,
        status: typed,
        load: () async {
          loads++;
          throw StateError('boom');
        },
      );
      expect(loads, 1, reason: 'fetched for the headings');

      views.last.onReady(views.document);
      await tester.pump();
      await tester.pump();

      expect(loads, 1);
      expect(
        sink.records
            .where((r) => r.message == 'Fetching the indexed text failed'),
        hasLength(1),
      );
    });

    testWidgets('shows the blocks again in a reopened document',
        (tester) async {
      await open(tester);

      views.last.onReady(views.document);
      await tester.pump();

      expect(views.document.textBlocks, hasLength(2));
      expect(views.document.textBlocks.last.blocks, [heading, paragraph]);
    });

    testWidgets('another document starts with Show indexed text off',
        (tester) async {
      await open(tester, status: typed);
      await toggleView(tester, 'Show indexed text');

      await pump(
        tester,
        bytesSource(key: 'thread-upload:r/t/other.pdf'),
        loadIndexedText: loadText,
      );
      await tester.pump();
      views.ready();
      views.document.report(scanned);
      await tester.pump();

      expect(views.document.textBlocks.last.framed, isFalse);
      expect(await checkedInView(tester, 'Show indexed text'), isFalse);
    });

    testWidgets('says nothing of a fetch for a document since replaced',
        (tester) async {
      // With an outline, the next document doesn't fetch its own text for
      // headings, so any blocks shown would be the replaced fetch's.
      views.document.outline = const [PdfTocEntry(title: 'One', page: 1)];
      final fetch = Completer<List<PdfTextBlock>>();
      await open(
        tester,
        status: typed,
        load: () => fetch.future,
      );
      await toggleView(tester, 'Show indexed text');

      await pump(
        tester,
        bytesSource(key: 'thread-upload:r/t/other.pdf'),
        loadIndexedText: loadText,
      );
      await tester.pump();
      views.ready();
      fetch.complete(const [heading]);
      await tester.pump();

      expect(find.byType(SnackBar), findsNothing);
      expect(views.document.textBlocks, isEmpty);
    });

    testWidgets('says so when Show indexed text meets an Error',
        (tester) async {
      await open(
        tester,
        status: typed,
        load: () async => throw StateError('boom'),
      );

      await toggleView(tester, 'Show indexed text');

      expect(find.text("Couldn't load the indexed text."), findsOneWidget);
      expect(await checkedInView(tester, 'Show indexed text'), isFalse);
    });

    Future<void> tapBlock(WidgetTester tester, PdfTextBlock block) async {
      views.last.onTextBlockTap!(block);
      await tester.pumpAndSettle();
    }

    testWidgets('a tapped block opens its text, marked as chosen',
        (tester) async {
      await open(tester);
      await tapBlock(tester, paragraph);

      expect(find.text('OCR text, p. 1'), findsOneWidget);
      expect(find.text(paragraph.text), findsOneWidget);
      expect(views.document.textBlocks.last.selected, paragraph);

      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.text('OCR text, p. 1'), findsNothing);
      expect(views.document.textBlocks.last.selected, isNull);
    });

    testWidgets('copies the block', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await open(tester);
      await tapBlock(tester, paragraph);

      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      expect(copied, ['Keep chunks large enough to carry their definitions.']);
    });

    testWidgets('asks about the block', (tester) async {
      await open(tester);
      await tapBlock(tester, heading);

      await tester.tap(find.text('Ask about this'));
      await tester.pumpAndSettle();

      expect(asked.single.text, 'Chunking');
      expect(asked.single.pageNumber, 1);
      expect(find.text('OCR text, p. 1'), findsNothing);
    });

    testWidgets('asks about the part selected', (tester) async {
      await open(tester);
      await tapBlock(tester, paragraph);

      final editable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      editable.userUpdateTextEditingValue(
        editable.textEditingValue.copyWith(
          selection: const TextSelection(baseOffset: 5, extentOffset: 17),
        ),
        SelectionChangedCause.drag,
      );
      await tester.pump();
      expect(find.text('Copy selection'), findsOneWidget);

      await tester.tap(find.text('Ask about this'));
      await tester.pumpAndSettle();

      expect(asked.single.text, 'chunks large');
    });

    testWidgets('offers no asking where there is nothing to ask',
        (tester) async {
      await open(tester, canAsk: false);
      await tapBlock(tester, heading);

      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Ask about this'), findsNothing);
    });

    test('blocks and statuses compare by value', () {
      expect(
        heading,
        PdfTextBlock(box: heading.box, text: heading.text),
      );
      expect(
        heading.hashCode,
        PdfTextBlock(box: heading.box, text: heading.text).hashCode,
      );
      expect(heading, isNot(paragraph));
      expect(
        scanned,
        const PdfViewStatus(pageNumber: 1, pageCount: 5, textlessPages: {1}),
      );
      expect(
        scanned.hashCode,
        const PdfViewStatus(pageNumber: 1, pageCount: 5, textlessPages: {1})
            .hashCode,
      );
      expect(scanned, isNot(typed));
      expect(
        const PdfViewStatus().copyWith(textlessPages: {2}).textlessPages,
        {2},
      );
      final only = const PdfViewStatus().copyWith(onlyPages: () => {1, 3});
      expect(only, const PdfViewStatus(onlyPages: {3, 1}));
      expect(only.hashCode, const PdfViewStatus(onlyPages: {3, 1}).hashCode);
      expect(only, isNot(const PdfViewStatus()));
      expect(only.copyWith(pageNumber: 2).onlyPages, {1, 3});
      final reading =
          const PdfViewStatus().copyWith(readingPosition: (page: 2, top: 90));
      expect(reading, const PdfViewStatus(readingPosition: (page: 2, top: 90)));
      expect(
        reading.hashCode,
        const PdfViewStatus(readingPosition: (page: 2, top: 90)).hashCode,
      );
      expect(reading, isNot(const PdfViewStatus()));
      expect(
          reading.copyWith(pageNumber: 3).readingPosition, (page: 2, top: 90));
      const entry = PdfTocEntry(title: 'Summary', page: 2);
      final jumped = const PdfViewStatus().copyWith(jumpedTo: () => entry);
      expect(jumped, const PdfViewStatus(jumpedTo: entry));
      expect(jumped.hashCode, const PdfViewStatus(jumpedTo: entry).hashCode);
      // An equal entry elsewhere in the Contents is another jump.
      expect(
        jumped,
        isNot(
          PdfViewStatus(
            jumpedTo: PdfTocEntry(title: entry.title, page: entry.page),
          ),
        ),
      );
      expect(jumped.copyWith(pageNumber: 3).jumpedTo, same(entry));
      expect(jumped.copyWith(jumpedTo: () => null).jumpedTo, isNull);
      final scrolled = const PdfViewStatus().copyWith(scrollProgress: () => .5);
      expect(scrolled, const PdfViewStatus(scrollProgress: .5));
      expect(
          scrolled.hashCode, const PdfViewStatus(scrollProgress: .5).hashCode);
      expect(scrolled, isNot(const PdfViewStatus()));
      expect(scrolled.copyWith(pageNumber: 3).scrollProgress, .5);
      expect(
          scrolled.copyWith(scrollProgress: () => null).scrollProgress, isNull);
    });
  });
  group('contents', () {
    const scope = PdfTocEntry(title: '1.1 Scope', page: 2, top: 640);
    const intro = PdfTocEntry(
      title: '1 Introduction',
      page: 1,
      children: [scope],
    );
    const method = PdfTocEntry(title: '2 Method', page: 4);

    Future<void> open(WidgetTester tester, {Set<int>? citedPages}) async {
      views.document.outline = const [intro, method];
      await pump(tester, bytesSource(), citedPages: citedPages);
      await tester.pump();
      views.ready();
      await tester.pump();
    }

    testWidgets('offers no Contents for a document without an outline',
        (tester) async {
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();

      expect(find.byTooltip('Contents'), findsNothing);
      expect(find.byIcon(Icons.picture_as_pdf_outlined), findsOneWidget);
    });

    testWidgets(
        'an Error reading the outline offers no Contents, logged by type',
        (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(LogManager.instance.reset);
      views.document.outlineError = StateError('text its thrower wrote');
      await open(tester);

      expect(find.byTooltip('Contents'), findsNothing);
      final record = sink.records
          .where((r) => r.message == 'Reading the PDF outline failed')
          .single;
      expect(record.error, isNull);
      expect(record.stackTrace, isNotNull);
      expect(record.attributes, {
        'source': 'thread-upload:r/t/report.pdf',
        'failure': 'StateError',
      });
    });

    testWidgets('keeps the whole of an Exception reading the outline',
        (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(LogManager.instance.reset);
      final failure = Exception('outline: error 3');
      views.document.outlineError = failure;
      await open(tester);

      expect(find.byTooltip('Contents'), findsNothing);
      final record = sink.records
          .where((r) => r.message == 'Reading the PDF outline failed')
          .single;
      expect(record.error, same(failure));
      expect(record.attributes, {'source': 'thread-upload:r/t/report.pdf'});
    });

    testWidgets('opens beside the document on a wide pane', (tester) async {
      await open(tester);

      expect(find.byIcon(Icons.picture_as_pdf_outlined), findsNothing);
      final view =
          tester.element(find.byKey(const ValueKey('fake-pdf-document')));
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();

      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('1 Introduction'), findsOneWidget);
      expect(find.text('1.1 Scope'), findsOneWidget);
      expect(find.text('2 Method'), findsOneWidget);
      // The document kept its view: opening the contents built none anew.
      expect(
        tester.element(find.byKey(const ValueKey('fake-pdf-document'))),
        same(view),
      );

      await tester.tap(find.text('2 Method'));
      await tester.pump();
      expect(views.document.entries, [method]);
      // Still open beside the document, for the next jump.
      expect(find.text('1 Introduction'), findsOneWidget);

      await tester.tap(find.byTooltip('Close contents').first);
      await tester.pump();
      expect(find.text('1 Introduction'), findsNothing);
    });

    testWidgets('collapses and expands a heading', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('Collapse'));
      await tester.pump();
      expect(find.text('1.1 Scope'), findsNothing);

      await tester.tap(find.bySemanticsLabel('Expand'));
      await tester.pump();
      expect(find.text('1.1 Scope'), findsOneWidget);
    });

    testWidgets('marks the heading the reader is in', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();

      Color? fill(String title) => tester
          .widget<Material>(
            find
                .ancestor(of: find.text(title), matching: find.byType(Material))
                .first,
          )
          .color;
      final current = Theme.of(
        tester.element(find.text('2 Method')),
      ).colorScheme.secondaryContainer;

      Future<void> readAt(PdfReadingPosition position) async {
        views.document.report(
          PdfViewStatus(pageNumber: position.page, readingPosition: position),
        );
        await tester.pump();
      }

      await readAt((page: 1, top: 792));
      expect(fill('1 Introduction'), current);

      // Page 2, above the heading 1.1 starts at.
      await readAt((page: 2, top: 700));
      expect(fill('1 Introduction'), current);
      expect(fill('1.1 Scope'), isNot(current));

      await readAt((page: 2, top: 640));
      expect(fill('1.1 Scope'), current);
      expect(fill('1 Introduction'), isNot(current));

      // Collapsed, the heading the reader is inside stands for 1.1.
      await tester.tap(find.bySemanticsLabel('Collapse'));
      await tester.pump();
      expect(find.text('1.1 Scope'), findsNothing);
      expect(fill('1 Introduction'), current);
    });

    testWidgets('marks the heading jumped to while the jump stands',
        (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();
      final current = Theme.of(
        tester.element(find.text('2 Method')),
      ).colorScheme.secondaryContainer;
      bool marked(String title) =>
          tester
              .widget<Material>(
                find
                    .ancestor(
                      of: find.text(title),
                      matching: find.byType(Material),
                    )
                    .first,
              )
              .color ==
          current;

      await tester.tap(find.text('1 Introduction'));
      await tester.pump();
      // The reader is in 1.1, but the jump went to 1.
      views.document.report(
        PdfViewStatus(
          pageNumber: 2,
          readingPosition: (page: 2, top: 640),
          jumpedTo: views.document.entries.single,
        ),
      );
      await tester.pump();
      expect(marked('1 Introduction'), isTrue);
      expect(marked('1.1 Scope'), isFalse);

      views.document.report(
        const PdfViewStatus(
          pageNumber: 2,
          readingPosition: (page: 2, top: 640),
        ),
      );
      await tester.pump();
      expect(marked('1.1 Scope'), isTrue);
    });

    testWidgets('opens with the heading jumped to marked, its parents open',
        (tester) async {
      const chapter = PdfTocEntry(
        title: 'Chapter 1.1',
        page: 2,
        children: [PdfTocEntry(title: 'Section 1.1.1', page: 3)],
      );
      views.document.outline = const [
        PdfTocEntry(title: 'Part 1', page: 1, children: [chapter]),
      ];
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Expand'));
      await tester.pump();
      await tester.tap(find.text('Section 1.1.1'));
      await tester.pump();
      await tester.tap(find.byTooltip('Close contents').first);
      await tester.pump();
      // The reader is on page 1, but the jump went to 1.1.1.
      views.document.report(
        PdfViewStatus(
          pageNumber: 1,
          readingPosition: (page: 1, top: 792),
          jumpedTo: views.document.entries.single,
        ),
      );
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();

      final current = Theme.of(
        tester.element(find.text('Part 1')),
      ).colorScheme.secondaryContainer;
      expect(
        tester
            .widget<Material>(
              find
                  .ancestor(
                    of: find.text('Section 1.1.1'),
                    matching: find.byType(Material),
                  )
                  .first,
            )
            .color,
        current,
      );
    });

    testWidgets('opens scrolled to the heading the reader is in',
        (tester) async {
      views.document.outline = [
        for (var page = 1; page <= 60; page++)
          PdfTocEntry(title: 'Chapter $page', page: page),
      ];
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();
      views.document.report(
        const PdfViewStatus(
          pageNumber: 50,
          readingPosition: (page: 50, top: 792),
        ),
      );
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();
      await tester.pump();

      final list = tester.getRect(
        find
            .ancestor(
              of: find.text('Chapter 1'),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      final row = tester.getRect(find.text('Chapter 50'));
      expect(list.top <= row.top && row.bottom <= list.bottom, isTrue);
    });

    testWidgets('keeps every row as the mark moves', (tester) async {
      await open(tester);
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();
      final scope = tester.element(find.text('1.1 Scope'));

      views.document.report(
        const PdfViewStatus(
          pageNumber: 2,
          readingPosition: (page: 2, top: 640),
        ),
      );
      await tester.pump();

      // A row built anew gets a new semantics node, which the web engine
      // leaves without aria-current.
      expect(tester.element(find.text('1.1 Scope')), same(scope));
    });

    testWidgets('tells assistive technology which heading is current',
        (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await open(tester);
        await tester.tap(find.byTooltip('Contents'));
        await tester.pump();
        views.document.report(
          const PdfViewStatus(
            pageNumber: 2,
            readingPosition: (page: 2, top: 640),
          ),
        );
        await tester.pump();

        expect(
          tester.getSemantics(find.text('1.1 Scope')),
          isSemantics(isSelected: true),
        );
        // Only the current heading carries the state, so no other reads as
        // "not selected".
        expect(
          tester.getSemantics(find.text('2 Method')),
          isNot(isSemantics(hasSelectedState: true)),
        );

        // A heading with headings under it, whose row also holds a toggle.
        views.document.report(
          const PdfViewStatus(
            pageNumber: 2,
            readingPosition: (page: 2, top: 700),
          ),
        );
        await tester.pump();
        expect(
          tester.getSemantics(find.text('1 Introduction')),
          isSemantics(isSelected: true),
        );
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('opens in a sheet on a narrow pane, which a jump closes',
        (tester) async {
      tester.view.physicalSize = const Size(480, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);

      await tester.tap(find.byTooltip('Contents'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);

      await tester.tap(find.text('1.1 Scope'));
      await tester.pumpAndSettle();
      expect(views.document.entries, [scope]);
      expect(find.byType(BottomSheet), findsNothing);
    });

    testWidgets('a jump off the cited pages turns Only cited pages off',
        (tester) async {
      await open(tester, citedPages: {1});
      await toggleView(tester, 'Only cited pages');
      expect(views.document.status.value.onlyPages, {1});
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();

      await tester.tap(find.text('2 Method'));
      await tester.pump();
      // The real document shows every page before going to a hidden one.
      views.document.showOnlyPages(null);
      await tester.pump();

      await tester.tap(find.byTooltip('View'));
      await tester.pumpAndSettle();
      final item = tester.widget<CheckedPopupMenuItem<VoidCallback?>>(
        find.widgetWithText(
            CheckedPopupMenuItem<VoidCallback?>, 'Only cited pages'),
      );
      expect(item.checked, isFalse);
    });

    PdfTextBlock heading(String text, {int page = 1, double top = 700}) =>
        PdfTextBlock(
          box: PdfPassageBox(
            page: page,
            left: 72,
            top: top,
            right: 72 + text.length * 6.0,
            bottom: top - 10,
          ),
          text: text,
          label: 'section_header',
        );

    testWidgets('infers headings from the indexed text without an outline',
        (tester) async {
      var loads = 0;
      await pump(
        tester,
        bytesSource(),
        loadIndexedText: () async {
          loads++;
          return [heading('1 Scope'), heading('2 Method', page: 3)];
        },
      );
      await tester.pump();
      views.ready();
      await tester.pump();
      await tester.pump();

      expect(loads, 1);
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();
      expect(find.text('Headings detected automatically'), findsOneWidget);
      expect(find.text('1 Scope'), findsOneWidget);

      await tester.tap(find.text('2 Method'));
      await tester.pump();
      expect(views.document.entries.single.page, 3);
    });

    testWidgets('prefers the outline to inferring headings', (tester) async {
      var loads = 0;
      views.document.outline = const [intro, method];
      await pump(
        tester,
        bytesSource(),
        loadIndexedText: () async {
          loads++;
          return [heading('1 Scope'), heading('2 Method')];
        },
      );
      await tester.pump();
      views.ready();
      await tester.pump();
      await tester.pump();

      expect(loads, 0);
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();
      expect(find.text('1 Introduction'), findsOneWidget);
      expect(find.text('Headings detected automatically'), findsNothing);
    });

    testWidgets('prefers tagged headings to inferring headings',
        (tester) async {
      var loads = 0;
      views.document.tagged = const [
        PdfTocEntry(
          title: 'Report',
          page: 1,
          top: 760,
          children: [PdfTocEntry(title: 'Findings', page: 2, top: 700)],
        ),
      ];
      await pump(
        tester,
        bytesSource(),
        loadIndexedText: () async {
          loads++;
          return [heading('1 Scope'), heading('2 Method')];
        },
      );
      await tester.pump();
      views.ready();
      await tester.pump();
      await tester.pump();

      expect(loads, 0);
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();
      expect(find.text('Findings'), findsOneWidget);
      expect(find.text('Headings detected automatically'), findsNothing);
    });

    testWidgets('offers tagged headings when the outline cannot be read',
        (tester) async {
      views.document.outlineError = StateError('unreadable outline');
      views.document.tagged = const [
        PdfTocEntry(title: 'Findings', page: 2, top: 700),
      ];
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();

      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();
      expect(find.text('Findings'), findsOneWidget);
    });

    testWidgets('prefers the outline to tagged headings', (tester) async {
      views.document.tagged = const [
        PdfTocEntry(title: 'Findings', page: 2, top: 700),
      ];
      await open(tester);

      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();
      expect(find.text('1 Introduction'), findsOneWidget);
      expect(find.text('Findings'), findsNothing);
    });

    testWidgets('drops tagged headings read for a document since replaced',
        (tester) async {
      final pending = Completer<List<PdfTocEntry>>();
      views.document.taggedLater = pending.future;
      await pump(tester, bytesSource());
      await tester.pump();
      views.ready();
      await tester.pump();

      views.document = FakePdfDocument();
      await pump(tester, bytesSource(key: 'thread-upload:r/t/other.pdf'));
      await tester.pump();
      views.ready();
      await tester.pump();
      pending.complete(const [PdfTocEntry(title: 'Findings', page: 2)]);
      await tester.pump();

      expect(find.byTooltip('Contents'), findsNothing);
    });

    testWidgets(
        'an Error reading the tags is logged by type, and headings are '
        'inferred', (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(LogManager.instance.reset);
      views.document.taggedError = StateError('text its thrower wrote');
      await pump(
        tester,
        bytesSource(),
        loadIndexedText: () async => [heading('1 Scope'), heading('2 Method')],
      );
      await tester.pump();
      views.ready();
      await tester.pump();
      await tester.pump();

      final record = sink.records
          .where((r) => r.message == 'Reading the PDF structure tags failed')
          .single;
      expect(record.error, isNull);
      expect(record.stackTrace, isNotNull);
      expect(record.attributes, {
        'source': 'thread-upload:r/t/report.pdf',
        'failure': 'StateError',
      });
      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();
      expect(find.text('Headings detected automatically'), findsOneWidget);
    });

    testWidgets(
        'infers headings only from pages the document has, logging the '
        'rest', (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(LogManager.instance.reset);
      await pump(
        tester,
        bytesSource(),
        loadIndexedText: () async => [
          heading('1 Scope'),
          heading('2 Method', page: 5),
          heading('3 Elsewhere', page: 9),
          heading('4 Beyond', page: 7),
          heading('0 Before', page: 0),
        ],
      );
      await tester.pump();
      views.ready();
      await tester.pump();
      await tester.pump();

      await tester.tap(find.byTooltip('Contents'));
      await tester.pump();
      expect(find.text('2 Method'), findsOneWidget);
      expect(find.text('3 Elsewhere'), findsNothing);
      expect(find.text('4 Beyond'), findsNothing);
      expect(find.text('0 Before'), findsNothing);
      final record = sink.records
          .where(
            (r) =>
                r.message == 'Indexed text falls on pages the document lacks',
          )
          .single;
      expect(record.level, LogLevel.warning);
      expect(record.attributes, {
        'source': 'thread-upload:r/t/report.pdf',
        'pages': [0, 7, 9],
        'pageCount': 5,
      });
    });

    testWidgets('offers no Contents when the indexed text has no headings',
        (tester) async {
      await pump(
        tester,
        bytesSource(),
        loadIndexedText: () async => [heading('Only one')],
      );
      await tester.pump();
      views.ready();
      await tester.pump();
      await tester.pump();

      expect(find.byTooltip('Contents'), findsNothing);
    });

    testWidgets("reads the next document's outline afresh", (tester) async {
      await open(tester);
      expect(find.byTooltip('Contents'), findsOneWidget);

      views.document.outline = const [];
      await pump(tester, bytesSource(key: 'thread-upload:r/t/other.pdf'));
      await tester.pump();
      views.ready();
      await tester.pump();

      expect(find.byTooltip('Contents'), findsNothing);
    });

    group('while reading', () {
      Future<void> openReading(
        WidgetTester tester, {
        Future<List<PdfTextBlock>> Function()? loadIndexedText,
        String key = 'thread-upload:r/t/report.pdf',
      }) async {
        await pump(
          tester,
          bytesSource(key: key),
          loadIndexedText: loadIndexedText,
        );
        await tester.pump();
        views.ready();
        await tester.pump();
      }

      testWidgets('says so while the file is fetched and opened',
          (tester) async {
        final pending = Completer<Uint8List>();
        await pump(tester, bytesSource(fetch: (_, __) => pending.future));

        expect(find.byTooltip('Reading contents'), findsOneWidget);
        expect(find.byIcon(Icons.picture_as_pdf_outlined), findsNothing);

        pending.complete(_pdf);
        await tester.pump();
        expect(find.byTooltip('Reading contents'), findsOneWidget);
      });

      testWidgets('turns to the file icon when the document fails to open',
          (tester) async {
        await pump(tester, bytesSource());
        await tester.pump();

        views.last.onLoadFailed(Exception('bad'), null);
        await tester.pump();

        expect(find.byTooltip('Reading contents'), findsNothing);
        expect(find.byIcon(Icons.picture_as_pdf_outlined), findsOneWidget);
      });

      testWidgets('stops when the file is too large to open', (tester) async {
        await pump(
          tester,
          bytesSource(
            fetch: (_, __) async => Uint8List(pdfViewerSizeCapBytes + 1),
          ),
        );
        await tester.pump();

        expect(find.byTooltip('Reading contents'), findsNothing);
      });

      testWidgets('says so in place of the file icon until the outline is read',
          (tester) async {
        final outline = Completer<List<PdfTocEntry>>();
        views.document.outlineLater = outline.future;
        await openReading(tester);

        expect(find.byTooltip('Reading contents'), findsOneWidget);
        expect(find.byIcon(Icons.picture_as_pdf_outlined), findsNothing);

        outline.complete(const [intro, method]);
        await tester.pump();

        expect(find.byTooltip('Reading contents'), findsNothing);
        expect(find.byTooltip('Contents'), findsOneWidget);
      });

      testWidgets('turns to the file icon when the document has no contents',
          (tester) async {
        final outline = Completer<List<PdfTocEntry>>();
        views.document.outlineLater = outline.future;
        await openReading(tester);
        expect(find.byTooltip('Reading contents'), findsOneWidget);

        outline.complete(const []);
        await tester.pump();

        expect(find.byTooltip('Reading contents'), findsNothing);
        expect(find.byTooltip('Contents'), findsNothing);
        expect(find.byIcon(Icons.picture_as_pdf_outlined), findsOneWidget);
      });

      testWidgets('lasts while the indexed text is fetched for headings',
          (tester) async {
        final fetch = Completer<List<PdfTextBlock>>();
        await openReading(tester, loadIndexedText: () => fetch.future);

        expect(find.byTooltip('Reading contents'), findsOneWidget);

        fetch.complete([heading('1 Scope'), heading('2 Method')]);
        await tester.pump();

        expect(find.byTooltip('Reading contents'), findsNothing);
        expect(find.byTooltip('Contents'), findsOneWidget);
      });

      testWidgets('reads to a screen reader as a disabled button',
          (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          views.document.outlineLater = Completer<List<PdfTocEntry>>().future;
          await openReading(tester);

          expect(
            tester.getSemantics(find.byTooltip('Reading contents')),
            containsSemantics(
              tooltip: 'Reading contents',
              isButton: true,
              hasEnabledState: true,
              isEnabled: false,
            ),
          );
        } finally {
          semantics.dispose();
        }
      });

      testWidgets(
          "ends with the replacing document's read, the replaced one's pending",
          (tester) async {
        views.document.outlineLater = Completer<List<PdfTocEntry>>().future;
        await openReading(tester);
        expect(find.byTooltip('Reading contents'), findsOneWidget);

        views.document = FakePdfDocument();
        await openReading(tester, key: 'thread-upload:r/t/other.pdf');

        expect(find.byTooltip('Reading contents'), findsNothing);
        expect(find.byIcon(Icons.picture_as_pdf_outlined), findsOneWidget);
      });

      testWidgets(
          "a replaced document's outline arriving leaves the next one reading",
          (tester) async {
        final first = Completer<List<PdfTocEntry>>();
        views.document.outlineLater = first.future;
        await openReading(tester);

        views.document = FakePdfDocument()
          ..outlineLater = Completer<List<PdfTocEntry>>().future;
        await openReading(tester, key: 'thread-upload:r/t/other.pdf');
        first.complete(const []);
        await tester.pump();

        expect(find.byTooltip('Reading contents'), findsOneWidget);
      });
    });
  });
}
