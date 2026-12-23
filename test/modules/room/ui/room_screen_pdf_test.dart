import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_frontend/src/core/stored_flag.dart';
import 'package:soliplex_frontend/src/modules/auth/server_entry.dart';
import 'package:soliplex_frontend/src/modules/room/agent_runtime_manager.dart';
import 'package:soliplex_frontend/src/modules/room/file_downloads_registry.dart';
import 'package:soliplex_frontend/src/modules/room/file_sort_preference.dart';
import 'package:soliplex_frontend/src/modules/room/pdf/pdf_quote.dart';
import 'package:soliplex_frontend/src/modules/room/pdf/pending_quotes.dart';
import 'package:soliplex_frontend/src/modules/room/pdf/quote_cards.dart';
import 'package:soliplex_frontend/src/modules/room/pdf/quoted_context.dart';
import 'package:soliplex_frontend/src/modules/room/ui/chat_input.dart';
import 'package:soliplex_frontend/src/modules/room/ui/chunk_visualization_page.dart';
import 'package:soliplex_frontend/src/modules/room/ui/file_row_download_action.dart';
import 'package:soliplex_frontend/src/modules/room/ui/message_timeline.dart';
import 'package:soliplex_frontend/src/modules/room/ui/room_rail.dart';
import 'package:soliplex_frontend/src/modules/room/ui/room_screen.dart';
import 'package:soliplex_frontend/src/modules/room/ui/start_download.dart';
import 'package:soliplex_frontend/src/modules/room/ui/thread_sidebar.dart';
import 'package:soliplex_frontend/src/modules/room/ui/workspace_files_section.dart';
import 'package:soliplex_frontend/src/modules/room/upload_tracker_registry.dart';
import 'package:soliplex_frontend/src/shared/notice_pill.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_document_view.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_viewer_pane.dart';
import 'package:soliplex_frontend/src/stores/document_selections.dart';
import 'package:soliplex_frontend/src/stores/run_registry.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../../helpers/fakes.dart';
import '../../../helpers/pdf_search_keys.dart';
import '../../../helpers/test_server_entry.dart';
import '../../../shared/pdf/fake_pdf_document.dart';

final _pdf = Uint8List.fromList([0x25, 0x50, 0x44, 0x46]);

/// Serves one room upload's bytes, and counts the fetches.
class _PdfApi extends FakeSoliplexApi {
  final fetched = <String>[];

  /// Thrown by every room upload fetch from now on, when set.
  Object? fetchError;

  /// Holds every room upload fetch from now on until it completes, when set.
  Completer<void>? heldFetch;

  @override
  Future<Uint8List> getRoomUploadFile(
    String roomId,
    String filename, {
    Duration? timeout,
    CancelToken? cancelToken,
    DownloadProgress? onProgress,
  }) async {
    fetched.add('$roomId/$filename');
    if (heldFetch case final held?) await held.future;
    if (fetchError case final error?) throw error;
    return _pdf;
  }

  /// Whether the server has the cited documents' files.
  var hasDocumentFiles = true;

  /// Thrown by every cited document's file fetch from now on, when set.
  Object? documentFileError;

  /// When set, holds every cited document's file fetch, after it reports
  /// 1 MB of 2 MB, until [heldDocumentFetch] completes.
  Completer<void>? heldDocumentFetch;

  /// The token each document fetch was sent.
  final documentFetchTokens = <CancelToken?>[];

  @override
  Future<Uint8List> getRagDocumentFile(
    String roomId,
    String documentId, {
    String? database,
    Duration? timeout,
    CancelToken? cancelToken,
    DownloadProgress? onProgress,
  }) async {
    fetched.add('$roomId/$database/$documentId');
    documentFetchTokens.add(cancelToken);
    if (heldDocumentFetch case final held?) {
      onProgress?.call(1024 * 1024, 2 * 1024 * 1024);
      await held.future;
    }
    if (!hasDocumentFiles) {
      throw const NotFoundException(message: 'document not a local file');
    }
    if (documentFileError case final error?) throw error;
    return utf8.encode('%PDF $roomId/$database/$documentId');
  }

  /// The boxes requests made, as their chunk ids; [boxes] answers them.
  final boxesAsked = <(List<String>, List<String>)>[];
  DocumentBoxes? Function(List<String> chunkIds) boxes = _boxesFor;

  /// Boxes requests held until their completer completes, by first chunk id.
  final heldBoxes = <String, Completer<void>>{};

  @override
  Future<DocumentBoxes> getDocumentBoxes(
    String roomId,
    String documentId, {
    required List<String> chunkIds,
    List<String> contextRefs = const [],
    String? database,
    CancelToken? cancelToken,
  }) async {
    boxesAsked.add((chunkIds, contextRefs));
    if (heldBoxes[chunkIds.first] case final held?) await held.future;
    return boxes(chunkIds) ??
        (throw const ApiException(statusCode: 500, message: 'boom'));
  }

  /// The text requests made, as room/database/document.
  final textAsked = <String>[];

  @override
  Future<DocumentText> getDocumentText(
    String roomId,
    String documentId, {
    String? database,
    CancelToken? cancelToken,
  }) async {
    textAsked.add('$roomId/$database/$documentId');
    return DocumentText(
      documentId: documentId,
      blocks: const [
        DocumentTextBlock(
          box: PassageBox(page: 2, left: 10, top: 700, right: 300, bottom: 650),
          text: 'Recovered by OCR',
          label: 'text',
        ),
      ],
    );
  }

  @override
  Future<ChunkVisualization> getChunkVisualization(
    String roomId,
    String chunkId, {
    List<String>? refs,
    bool expand = false,
    String? database,
    CancelToken? cancelToken,
  }) async =>
      ChunkVisualization(
        chunkId: chunkId,
        documentUri: 'notes.pdf',
        imagesBase64: const [],
      );
}

/// One anchor box per chunk, on the page named by the chunk id's digit.
DocumentBoxes _boxesFor(List<String> chunkIds) => DocumentBoxes(
      documentId: 'doc-1',
      anchor: [
        for (final id in chunkIds)
          PassageBox(
            page: int.parse(id.substring(1)),
            left: 10,
            top: 700,
            right: 300,
            bottom: 650,
          ),
      ],
      context: const [],
    );

PdfPassage _passageOf(List<String> chunkIds) => PdfPassage(
      anchor: [
        for (final box in _boxesFor(chunkIds).anchor)
          PdfPassageBox(
            page: box.page,
            left: box.left,
            top: box.top,
            right: box.right,
            bottom: box.bottom,
          ),
      ],
    );

const _brief = RoomUploadPdf(roomId: 'room-1', filename: 'brief.pdf');
const _waiting = PdfQuote(
  text: 'The waiting passage.',
  documentTitle: 'brief.pdf',
  pageNumber: 3,
  source: _brief,
);

void main() {
  late _PdfApi api;
  late ServerEntry entry;
  late AgentRuntimeManager runtimeManager;
  late RunRegistry registry;
  late Signal<Map<String, ServerEntry>> servers;
  late UploadTrackerRegistry uploadRegistry;
  late FileDownloadsRegistry downloadRegistry;
  late PendingQuotesRegistry quotes;
  late FakePdfDocumentViews views;
  late StoredFlag threadSidebarHidden;
  late List<String> saved;

  /// Whether a save throws, as a platform save dialog can.
  late bool saveFails;

  setUp(() {
    api = _PdfApi()
      ..nextRooms = [Room(id: 'room-1', name: 'Test Room')]
      ..nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'Test thread',
          createdAt: DateTime(2026, 3, 1),
        ),
        ThreadInfo(
          id: 'thread-2',
          roomId: 'room-1',
          name: 'Other thread',
          createdAt: DateTime(2026, 3, 2),
        ),
      ]
      ..nextThreadHistory = ThreadHistory(messages: const []);
    entry = createTestServerEntry(api: api);
    runtimeManager = AgentRuntimeManager(
      platform: TestPlatformConstraints(),
      toolRegistryResolver: (_) async => const ToolRegistry(),
      logger: testLogger(),
      forwardedPropsFor: (_) => () => const {},
      sendFullHistory: () => false,
      servers: emptyServers(),
    );
    registry = RunRegistry(servers: emptyServers());
    servers = Signal({entry.serverId: entry});
    uploadRegistry = UploadTrackerRegistry(servers: servers);
    saved = [];
    saveFails = false;
    downloadRegistry = FileDownloadsRegistry(
      servers: servers,
      saveFile: ({required String fileName, required Uint8List bytes}) async {
        if (saveFails) throw Exception('disk full');
        saved.add(fileName);
        return '/tmp/$fileName';
      },
      isWeb: false,
    );
    quotes = PendingQuotesRegistry(servers: servers);
    views = FakePdfDocumentViews(readyOnBuild: true);
    SharedPreferences.setMockInitialValues(const {});
    threadSidebarHidden = testStoredFlag();
  });

  tearDown(() async {
    await runtimeManager.dispose();
    registry.dispose();
    uploadRegistry.dispose();
    downloadRegistry.dispose();
    quotes.dispose();
    servers.dispose();
  });

  RoomQuotes roomQuotes() => quotes.quotesFor(entry: entry, roomId: 'room-1');

  void setWindow(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  RoomScreen screen({
    String roomId = 'room-1',
    String? threadId = 'thread-1',
    bool enableDocumentFilter = false,
  }) =>
      RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: roomId,
        threadId: threadId,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: FileSortPreference(),
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
        pendingQuotes: quotes,
        pdfDocumentViewFactory: views.call,
        enableDocumentFilter: enableDocumentFilter,
      );

  Future<void> pump(
    WidgetTester tester, {
    String roomId = 'room-1',
    String? threadId = 'thread-1',
    bool enableDocumentFilter = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: soliplexLightTheme(),
        home: screen(
          roomId: roomId,
          threadId: threadId,
          enableDocumentFilter: enableDocumentFilter,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Opens the waiting quote's PDF from its chip above the composer.
  Future<void> openFromChip(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(ChatInput),
        matching: find.textContaining('The waiting passage'),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The divider between the chat and the viewer.
  final pdfDivider = find.byWidgetPredicate(
    (widget) =>
        widget is Semantics &&
        widget.properties.label == 'Resize the PDF viewer',
  );

  ScrollableState timeline(WidgetTester tester) =>
      tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byType(MessageTimeline),
              matching: find.byType(Scrollable),
            )
            .first,
      );

  group('beside the conversation', () {
    testWidgets(
        'a quote chip opens its PDF at its page, with the composer '
        'still in view', (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);

      await openFromChip(tester);

      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(find.byType(ChatInput), findsOneWidget);
      expect(api.fetched, ['room-1/brief.pdf']);
      expect(views.last.initialPage, 3);
      expect(find.byType(Dialog), findsNothing);
    });

    group('the composer after a press on the viewer', () {
      final composer = find.descendant(
        of: find.byType(ChatInput),
        matching: find.byType(EditableText),
      );
      bool composerFocused(WidgetTester tester) =>
          tester.widget<EditableText>(composer).focusNode.hasFocus;

      Future<void> openBeside(WidgetTester tester) async {
        setWindow(tester, const Size(1600, 900));
        roomQuotes().add('thread-1', _waiting);
        await pump(tester);
        await openFromChip(tester);
        views.ready();
        await tester.pump();
        await tester.tap(composer);
        await tester.pump();
        expect(composerFocused(tester), isTrue);
      }

      testWidgets(
        'takes the next typed letter after a click on a viewer button',
        (tester) async {
          await openBeside(tester);
          await tester.tap(
            find.byTooltip('Zoom in'),
            kind: PointerDeviceKind.mouse,
          );
          await tester.pump();
          expect(composerFocused(tester), isFalse, reason: 'click outside');

          await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
          await tester.pump();

          expect(composerFocused(tester), isTrue);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      testWidgets(
        'keeps focus through a tap on a viewer button',
        (tester) async {
          await openBeside(tester);

          await tester.tap(find.byTooltip('Zoom in'));
          await tester.pump();

          expect(composerFocused(tester), isTrue);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );

      testWidgets(
        'gets focus back after a trip to full screen',
        (tester) async {
          await openBeside(tester);

          await tester.tap(find.byTooltip('Full screen'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Exit full screen'));
          await tester.pumpAndSettle();

          expect(find.byType(ChatInput), findsOneWidget, reason: 'beside');
          expect(composerFocused(tester), isTrue);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    });

    testWidgets('Ask about this adds a quote to the thread', (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      views.ready();
      views.document
        ..report(const PdfViewStatus(hasSelection: true))
        ..selection =
            const PdfSelectedText(text: 'A new passage.', pageNumber: 5);
      await tester.pump();

      await tester.tap(find.text('Ask about this'));
      await tester.pump();

      final waiting = roomQuotes().peek('thread-1');
      expect(waiting.map((q) => q.text),
          ['The waiting passage.', 'A new passage.']);
      expect(waiting.last.pageNumber, 5);
      expect(waiting.last.source, _brief);
      expect(find.byType(QuoteCard), findsNWidgets(2));
    });

    testWidgets('Close closes it', (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(PdfViewerPane), findsNothing);
    });

    testWidgets('typing in its search stays in its search', (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      views.ready();
      await tester.pump();

      await tester.tap(find.byTooltip('Search in document'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.pump();

      // Type-to-focus would have moved focus to the composer.
      final focused = FocusManager.instance.primaryFocus!.context!;
      expect(
        find.ancestor(
          of: find.byWidget(focused.widget),
          matching: find.byType(PdfViewerPane),
        ),
        findsOneWidget,
      );
    });

    testWidgets(
        "leaving the thread closes a thread's file but keeps a "
        "room's", (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);

      await pump(tester, threadId: 'thread-2');
      expect(find.byType(PdfViewerPane), findsOneWidget,
          reason: 'a room upload belongs to every thread');
    });

    testWidgets('the divider resizes it', (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      final before = tester.getSize(find.byType(PdfViewerPane)).width;

      await tester.drag(pdfDivider, const Offset(-120, 0));
      await tester.pump();
      // Less than the full 120: the drag spends its first pixels clearing
      // the gesture's slop.
      expect(
        tester.getSize(find.byType(PdfViewerPane)).width,
        greaterThan(before + 60),
        reason: 'dragging toward the chat widens the viewer',
      );
    });

    testWidgets('the divider leaves the chat at least the minimum width',
        (tester) async {
      setWindow(tester, const Size(1280, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);

      await tester.drag(pdfDivider, const Offset(-2000, 0));
      await tester.pump();

      final chatLeft = tester.getTopRight(find.byType(ThreadSidebar)).dx + 1;
      final chatRight = tester.getTopLeft(pdfDivider).dx;
      expect(chatRight - chatLeft, PdfViewerPane.minWidth);
    });

    testWidgets(
        'a content area two minimum widths wide, with no room for the '
        'divider, opens a dialog', (tester) async {
      // The rail (72 + 1) and the sidebar (300 + 1) leave 724 px.
      setWindow(tester, const Size(1098, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);

      expect(find.byType(Dialog), findsOneWidget);
    });
  });

  group('expand to fit', () {
    // The rail and its divider.
    const railWidth = RoomRail.width + 1;

    double paneWidth(WidgetTester tester) =>
        tester.getSize(find.byType(PdfViewerPane)).width;

    Future<void> tapTooltip(WidgetTester tester, String tooltip) async {
      await tester.tap(find.byTooltip(tooltip));
      await tester.pumpAndSettle();
    }

    Future<void> dragDivider(WidgetTester tester, double dx) async {
      await tester.drag(pdfDivider, Offset(dx, 0));
      await tester.pumpAndSettle();
    }

    Future<void> openBeside(WidgetTester tester, {double width = 1600}) async {
      setWindow(tester, Size(width, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
    }

    testWidgets(
        'expanding and resetting keep the composer, its draft and the '
        "timeline's scroll position", (tester) async {
      api.nextThreadHistory = ThreadHistory(
        messages: [
          for (var i = 0; i < 30; i++)
            TextMessage(
              id: 'm-$i',
              user: i.isEven ? ChatUser.user : ChatUser.assistant,
              createdAt: DateTime(2026, 3, 1, 0, i),
              text: 'Message $i. ${'Some words to fill the line. ' * 8}',
            ),
        ],
      );
      await openBeside(tester);
      ScrollableState timeline() => tester.state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(MessageTimeline),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
      final timelineElement = timeline().context;
      final target = timeline().position.maxScrollExtent / 2;
      expect(target, isNot(timeline().position.pixels),
          reason: 'the scroll must be observable');
      timeline().position.jumpTo(target);
      await tester.pump();
      final composer = find.descendant(
        of: find.byType(ChatInput),
        matching: find.byType(TextField),
      );
      await tester.enterText(composer, 'A draft in progress');
      await tester.pump();
      final composerElement = tester.element(find.byType(ChatInput));

      await tapTooltip(tester, 'Expand viewer');

      expect(find.byType(ThreadSidebar), findsNothing);
      expect(tester.element(find.byType(ChatInput)), same(composerElement));
      expect(timeline().context, same(timelineElement));

      await tapTooltip(tester, 'Reset layout');

      expect(find.byType(ThreadSidebar), findsOneWidget);
      expect(tester.element(find.byType(ChatInput)), same(composerElement));
      expect(timeline().context, same(timelineElement));
      // Back at the width it was scrolled at, the timeline lays out as it
      // did, so its offset compares exactly.
      expect(timeline().position.pixels, target);
      expect(
        tester.widget<TextField>(composer).controller!.text,
        'A draft in progress',
      );
    });

    testWidgets(
        'expanding hides the threads and gives the viewer three quarters; '
        'resetting puts both back', (tester) async {
      await openBeside(tester);
      final before = paneWidth(tester);

      await tapTooltip(tester, 'Expand viewer');

      expect(find.byType(ThreadSidebar), findsNothing);
      expect(paneWidth(tester), closeTo((1600 - railWidth) * 0.75, 0.01));

      await tapTooltip(tester, 'Reset layout');

      expect(find.byType(ThreadSidebar), findsOneWidget);
      expect(paneWidth(tester), before);
    });

    testWidgets("expanding leaves the stored threads choice as it was",
        (tester) async {
      await openBeside(tester);

      await tapTooltip(tester, 'Expand viewer');

      expect(threadSidebarHidden.isOn.value, isFalse);
    });

    testWidgets('resetting after a drag goes back to the default split',
        (tester) async {
      await openBeside(tester);
      final initial = paneWidth(tester);
      await dragDivider(tester, -120);

      await tapTooltip(tester, 'Expand viewer');
      await tapTooltip(tester, 'Reset layout');

      expect(paneWidth(tester), initial);
    });

    testWidgets('expanding from a split wider than three quarters keeps it',
        (tester) async {
      // Wide enough that the chat's minimum stays clear of the 80% split.
      await openBeside(tester, width: 2560);
      await dragDivider(tester, -3000);

      await tapTooltip(tester, 'Expand viewer');

      // The drag's widest split, 80%, of the content area without threads.
      expect(paneWidth(tester), closeTo((2560 - railWidth) * 0.8, 0.01));
    });

    testWidgets(
        'with the threads hidden, where the chat minimum already holds the '
        'viewer at its widest, Reset layout goes back to the default split',
        (tester) async {
      await threadSidebarHidden.set(true);
      await openBeside(tester);
      // About 70%, under three quarters: at 1000 px it is the chat's
      // minimum, not the split, that leaves expanding nothing to widen.
      await dragDivider(tester, -380);
      setWindow(tester, const Size(1000, 900));
      await tester.pumpAndSettle();

      await tapTooltip(tester, 'Reset layout');

      expect(paneWidth(tester), closeTo((1000 - railWidth) * 0.45, 0.01));
    });

    testWidgets('hiding and showing the threads keeps a dragged split',
        (tester) async {
      await openBeside(tester);
      await dragDivider(tester, -120);
      final dragged = paneWidth(tester);

      await tapTooltip(tester, 'Hide threads');
      await tapTooltip(tester, 'Show threads');

      expect(paneWidth(tester), dragged);
    });

    testWidgets('a drag while expanded moves the split and stays expanded',
        (tester) async {
      await openBeside(tester);
      await tapTooltip(tester, 'Expand viewer');
      final expanded = paneWidth(tester);

      await dragDivider(tester, 100);

      expect(paneWidth(tester), lessThan(expanded));
      expect(find.byType(ThreadSidebar), findsNothing);
      expect(find.byTooltip('Reset layout'), findsOneWidget);
    });

    testWidgets('resetting keeps the threads hidden when the reader hid them',
        (tester) async {
      await threadSidebarHidden.set(true);
      await openBeside(tester);
      await tapTooltip(tester, 'Expand viewer');

      await tapTooltip(tester, 'Reset layout');

      expect(find.byType(ThreadSidebar), findsNothing);
    });

    testWidgets(
        'Show threads while expanded, after a drag, goes back to the '
        'default split', (tester) async {
      await openBeside(tester);
      final initial = paneWidth(tester);
      await dragDivider(tester, -120);
      await tapTooltip(tester, 'Expand viewer');

      await tapTooltip(tester, 'Show threads');

      expect(find.byType(ThreadSidebar), findsOneWidget);
      expect(paneWidth(tester), initial);
    });

    testWidgets('closing while expanded resets the layout', (tester) async {
      await openBeside(tester);
      final initial = paneWidth(tester);
      await dragDivider(tester, -120);
      await tapTooltip(tester, 'Expand viewer');

      await tapTooltip(tester, 'Close');

      expect(find.byType(ThreadSidebar), findsOneWidget);
      await openFromChip(tester);
      expect(paneWidth(tester), initial);
    });

    testWidgets('closing without expanding keeps a dragged split',
        (tester) async {
      await openBeside(tester);
      await dragDivider(tester, -120);
      final dragged = paneWidth(tester);

      await tapTooltip(tester, 'Close');
      await openFromChip(tester);

      expect(paneWidth(tester), dragged);
    });

    testWidgets('leaving the room while expanded resets the layout',
        (tester) async {
      await openBeside(tester);
      await tapTooltip(tester, 'Expand viewer');

      await pump(tester, roomId: 'room-2', threadId: null);

      expect(find.byType(PdfViewerPane), findsNothing);
      expect(find.byType(ThreadSidebar), findsOneWidget);
    });

    testWidgets(
        "leaving the thread with a thread's file open while expanded "
        'resets the layout', (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add(
        'thread-1',
        const PdfQuote(
          text: 'A thread passage.',
          documentTitle: 'notes.pdf',
          pageNumber: 1,
          source: ThreadUploadPdf(
            roomId: 'room-1',
            threadId: 'thread-1',
            filename: 'notes.pdf',
          ),
        ),
      );
      await pump(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.textContaining('A thread passage'),
        ),
      );
      await tester.pumpAndSettle();
      await tapTooltip(tester, 'Expand viewer');

      await pump(tester, threadId: 'thread-2');

      expect(find.byType(PdfViewerPane), findsNothing);
      expect(find.byType(ThreadSidebar), findsOneWidget);
    });

    testWidgets('opening another PDF while expanded stays expanded',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes()
        ..add('thread-1', _waiting)
        ..add(
          'thread-1',
          const PdfQuote(
            text: 'Another passage.',
            documentTitle: 'other.pdf',
            pageNumber: 1,
            source: RoomUploadPdf(roomId: 'room-1', filename: 'other.pdf'),
          ),
        );
      await pump(tester);
      await openFromChip(tester);
      await tapTooltip(tester, 'Expand viewer');

      await tester.tap(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.textContaining('Another passage'),
        ),
      );
      await tester.pumpAndSettle();

      expect(api.fetched.last, 'room-1/other.pdf');
      expect(find.byTooltip('Reset layout'), findsOneWidget);
    });

    testWidgets(
        'Show threads while expanded, with the threads hidden before, '
        'shows them', (tester) async {
      await threadSidebarHidden.set(true);
      await openBeside(tester);
      await tapTooltip(tester, 'Expand viewer');

      await tapTooltip(tester, 'Show threads');

      expect(find.byType(ThreadSidebar), findsOneWidget);
    });

    testWidgets(
        'expanded, then too narrow for a pane: the dialog offers no Expand, '
        'and closing it resets the layout', (tester) async {
      await openBeside(tester);
      await tapTooltip(tester, 'Expand viewer');

      setWindow(tester, const Size(780, 800));
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byIcon(Icons.open_in_full), findsNothing);
      expect(find.byIcon(Icons.close_fullscreen), findsNothing);
      expect(find.byType(ThreadSidebar), findsNothing);

      await tapTooltip(tester, 'Close');

      expect(find.byType(ThreadSidebar), findsOneWidget);
    });
  });

  group('from the files panel', () {
    testWidgets("a room upload that is a PDF opens in the viewer",
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      api
        ..nextRoom = const Room(
          id: 'room-1',
          name: 'Attachable',
          acceptsRoomUploads: true,
          acceptsThreadUploads: true,
        )
        ..nextRoomUploads = [
          FileUpload(
            filename: 'brief.pdf',
            url: Uri.parse('https://example.com/brief.pdf'),
          ),
          FileUpload(
            filename: 'notes.txt',
            url: Uri.parse('https://example.com/notes.txt'),
          ),
        ];
      await pump(tester);
      await tester.tap(find.byIcon(Icons.folder));
      await tester.pumpAndSettle();

      await tester.tap(find.text('brief.pdf'));
      await tester.pumpAndSettle();

      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(api.fetched, ['room-1/brief.pdf']);
    });
  });

  group("the viewer's Download", () {
    Future<void> openBriefFromFiles(WidgetTester tester) async {
      setWindow(tester, const Size(1600, 900));
      api
        ..nextRoom = const Room(
          id: 'room-1',
          name: 'Attachable',
          acceptsRoomUploads: true,
          acceptsThreadUploads: true,
        )
        ..nextRoomUploads = [
          FileUpload(
            filename: 'brief.pdf',
            url: Uri.parse('https://example.com/brief.pdf'),
          ),
        ];
      await pump(tester);
      await tester.tap(find.byIcon(Icons.folder));
      await tester.pumpAndSettle();
      await tester.tap(find.text('brief.pdf'));
      await tester.pumpAndSettle();
    }

    Finder inViewer(Finder finder) =>
        find.descendant(of: find.byType(PdfViewerPane), matching: finder);
    Finder inRow(Finder finder) => find.descendant(
        of: find.byType(FileRowDownloadAction), matching: finder);

    testWidgets("is the file row's download", (tester) async {
      await openBriefFromFiles(tester);

      await tester.tap(inViewer(find.byTooltip('Download')));
      await tester.pump();
      await tester.pump();

      expect(saved, ['brief.pdf']);
      expect(inViewer(find.byTooltip('Saved')), findsOneWidget);
      expect(inRow(find.byTooltip('Saved')), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      expect(inViewer(find.byTooltip('Download')), findsOneWidget);
      expect(inRow(find.byTooltip('Download')), findsOneWidget);
    });

    testWidgets("is a workspace file's row's download", (tester) async {
      setWindow(tester, const Size(1600, 900));
      api.nextWorkdirFiles = [
        WorkdirFile(
          filename: 'big.pdf',
          url: Uri.parse('https://example.com/big.pdf'),
          sizeBytes: pdfViewerSizeCapBytes + 1,
        ),
      ];
      api
        ..nextRoom = const Room(
          id: 'room-1',
          name: 'Attachable',
          acceptsRoomUploads: true,
        )
        ..nextRoomUploads = [
          FileUpload(
            filename: 'big.pdf',
            url: Uri.parse('https://example.com/big.pdf'),
          ),
        ];
      await pump(tester);
      await tester.tap(find.byIcon(Icons.folder));
      await tester.pumpAndSettle();
      // The room's big.pdf first, then the workspace's, in the same viewer.
      await tester.tap(find.text('big.pdf').first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(WorkspaceFilesSection),
          matching: find.text('big.pdf'),
        ),
      );
      await tester.pumpAndSettle();
      expect(inViewer(find.text('Too large to open here')), findsOneWidget);

      await tester.tap(inViewer(find.byTooltip('Download')));
      await tester.pump();
      await tester.pump();

      expect(saved, ['big.pdf']);
      expect(inViewer(find.byTooltip('Saved')), findsOneWidget);
      expect(inRow(find.byTooltip('Saved')), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('saves the file it shows, not another listed one',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      api
        ..nextRoom = const Room(
          id: 'room-1',
          name: 'Attachable',
          acceptsRoomUploads: true,
        )
        ..nextRoomUploads = [
          FileUpload(
            filename: 'first.pdf',
            url: Uri.parse('https://example.com/first.pdf'),
          ),
          FileUpload(
            filename: 'second.pdf',
            url: Uri.parse('https://example.com/second.pdf'),
          ),
        ];
      await pump(tester);
      await tester.tap(find.byIcon(Icons.folder));
      await tester.pumpAndSettle();
      await tester.tap(find.text('second.pdf'));
      await tester.pumpAndSettle();

      await tester.tap(inViewer(find.byTooltip('Download')));
      await tester.pump();
      await tester.pump();

      expect(saved, ['second.pdf']);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets(
        "asks first for a listed thread upload this device's memory "
        'may not hold', (tester) async {
      setWindow(tester, const Size(1600, 900));
      api
        ..nextRoom = const Room(
          id: 'room-1',
          name: 'Attachable',
          acceptsThreadUploads: true,
        )
        ..nextThreadUploads = [
          FileUpload(
            filename: 'big.pdf',
            url: Uri.parse('https://example.com/big.pdf'),
            sizeBytes: largeDownloadWarningBytes + 1,
          ),
        ]
        ..threadUploadBytes[('thread-1', 'big.pdf')] = _pdf;
      await pump(tester);
      await tester.tap(find.byIcon(Icons.folder));
      await tester.pumpAndSettle();
      await tester.tap(find.text('big.pdf'));
      await tester.pumpAndSettle();

      await tester.tap(inViewer(find.byTooltip('Download')));
      await tester.pumpAndSettle();
      expect(find.text('Download big.pdf?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(saved, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets(
        'a failure dismissed in the viewer shows again when a retry from '
        'its row fails the same way', (tester) async {
      await openBriefFromFiles(tester);
      saveFails = true;
      const notice = "Download failed: Couldn't save the file";

      await tester.tap(inViewer(find.byTooltip('Download')));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(NoticePill, notice), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(NoticePill, notice),
          matching: find.byTooltip('Dismiss'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.widgetWithText(NoticePill, notice), findsNothing);

      await tester.tap(
        inRow(
          find.byTooltip("Download failed: Couldn't save the file. "
              'Tap to retry.'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.widgetWithText(NoticePill, notice), findsOneWidget);
    });

    testWidgets(
        'started from More on a narrow viewer says under the header that it '
        'runs', (tester) async {
      setWindow(tester, const Size(400, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      expect(inViewer(find.byTooltip('Download')), findsNothing,
          reason: 'Download is in More');
      final fetch = api.heldFetch = Completer<void>();

      await tester.tap(inViewer(find.byTooltip('More')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.text('Download'),
          matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
        ),
      );
      await tester.pumpAndSettle();

      expect(inViewer(find.text('Downloading brief.pdf')), findsOneWidget);

      fetch.complete();
      await tester.pumpAndSettle();
      expect(saved, ['brief.pdf']);
      expect(inViewer(find.text('Saved brief.pdf')), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(inViewer(find.text('Saved brief.pdf')), findsNothing);
    });

    testWidgets('that fails after the viewer closed shows on its row',
        (tester) async {
      await openBriefFromFiles(tester);
      api.fetchError = const ApiException(message: 'boom', statusCode: 500);

      await tester.tap(inViewer(find.byTooltip('Download')));
      await tester.tap(inViewer(find.byTooltip('Close')));
      await tester.pumpAndSettle();

      expect(find.byType(PdfViewerPane), findsNothing);
      expect(saved, isEmpty);
      expect(
        inRow(
          find.byTooltip(
            'Download failed: Server is temporarily unavailable. '
            'Tap to retry.',
          ),
        ),
        findsOneWidget,
      );
    });
  });

  group('from a link in an answer', () {
    TextMessage answer(String text) => TextMessage(
          id: 'a1',
          user: ChatUser.assistant,
          createdAt: DateTime(2026, 3, 1),
          text: text,
        );

    testWidgets('a public .pdf link opens as itself, with no credentials',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      api.nextThreadHistory = ThreadHistory(
        messages: [
          answer('[the paper](https://arxiv.org/pdf/2401.1.pdf)'),
        ],
      );
      await pump(tester);

      await tester.tap(find.text('the paper', findRichText: true));
      await tester.pumpAndSettle();

      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(views.last.uri, Uri.parse('https://arxiv.org/pdf/2401.1.pdf'));
      expect(api.fetched, isEmpty);
    });

    testWidgets("a link to the server's own upload opens as that upload",
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      final upload = entry.serverUrl.resolve(
        '/api/v1/uploads/room-1/file/brief.pdf',
      );
      api.nextThreadHistory = ThreadHistory(
        messages: [answer('[brief.pdf]($upload)')],
      );
      await pump(tester);

      await tester.tap(find.text('brief.pdf', findRichText: true));
      await tester.pumpAndSettle();

      expect(api.fetched, ['room-1/brief.pdf']);
      expect(views.last.bytes, isNotNull);
    });

    testWidgets("a link to an upload no list here holds still offers Download",
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      final upload = entry.serverUrl.resolve(
        '/api/v1/uploads/room-2/file/elsewhere.pdf',
      );
      api.nextThreadHistory = ThreadHistory(
        messages: [answer('[elsewhere.pdf]($upload)')],
      );
      await pump(tester);
      await tester.tap(find.text('elsewhere.pdf', findRichText: true));
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byType(PdfViewerPane),
          matching: find.byTooltip('Download'),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(saved, ['elsewhere.pdf']);
      expect(api.fetched.last, 'room-2/elsewhere.pdf');
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('over the conversation', () {
    testWidgets('on a phone it opens as a page, and Back to chat returns',
        (tester) async {
      setWindow(tester, const Size(400, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);

      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(ChatInput), findsNothing, reason: 'covered');

      views.ready();
      views.document
        ..report(const PdfViewStatus(hasSelection: true))
        ..selection = const PdfSelectedText(text: 'Taken here.', pageNumber: 1);
      await tester.pump();
      await tester.tap(find.text('Ask about this'));
      await tester.pumpAndSettle();
      expect(find.text('Added to your message'), findsOneWidget);

      await tester.tap(find.text('Back to chat'));
      await tester.pumpAndSettle();
      expect(find.byType(PdfViewerPane), findsNothing);
      expect(find.byType(QuoteCard), findsNWidgets(2));
    });

    testWidgets("leaving the thread closes a thread's file and what it opened",
        (tester) async {
      setWindow(tester, const Size(900, 800));
      roomQuotes().add(
        'thread-1',
        const PdfQuote(
          text: 'A thread passage.',
          documentTitle: 'notes.pdf',
          pageNumber: 1,
          source: ThreadUploadPdf(
            roomId: 'room-1',
            threadId: 'thread-1',
            filename: 'notes.pdf',
          ),
        ),
      );
      await pump(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.textContaining('A thread passage'),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(PdfViewerPane)),
          builder: (_) => const Text('A prompt'),
        ),
      );
      await tester.pumpAndSettle();

      await pump(tester, threadId: 'thread-2');

      expect(find.byType(PdfViewerPane), findsNothing);
      expect(find.text('A prompt'), findsNothing);
    });

    testWidgets("leaving the thread keeps a room's file shown over the chat",
        (tester) async {
      setWindow(tester, const Size(900, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);

      await pump(tester, threadId: 'thread-2');

      expect(find.byType(PdfViewerPane), findsOneWidget);
    });

    testWidgets('a wide window too crowded for a pane opens a dialog',
        (tester) async {
      // The rail and the sidebar leave the content area under two panes.
      setWindow(tester, const Size(900, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);

      expect(find.byType(Dialog), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(PdfViewerPane), findsNothing);
    });

    testWidgets(
        'widening the window puts the dialog\'s PDF back beside the '
        'chat, keeping the chat mounted', (tester) async {
      setWindow(tester, const Size(900, 800));
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage(
            id: 'a1',
            user: ChatUser.assistant,
            createdAt: DateTime(2026, 3, 1),
            text: 'An answer.',
          ),
        ],
      );
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      expect(find.byType(Dialog), findsOneWidget);
      final composer = tester.element(find.byType(ChatInput));
      final scrollable = timeline(tester);
      api.fetched.clear();

      setWindow(tester, const Size(1600, 900));
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(api.fetched, isEmpty, reason: 'moved, not opened again');
      expect(tester.element(find.byType(ChatInput)), same(composer));
      expect(timeline(tester), same(scrollable));
    });

    testWidgets('widening a phone puts its page back beside the chat',
        (tester) async {
      setWindow(tester, const Size(400, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      expect(find.byType(ChatInput), findsNothing, reason: 'covered');
      api.fetched.clear();

      setWindow(tester, const Size(1600, 900));
      await tester.pumpAndSettle();

      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(find.byType(ChatInput), findsOneWidget);
      expect(api.fetched, isEmpty, reason: 'moved, not opened again');
    });

    testWidgets(
        'widening a phone to a window too crowded for a pane turns its '
        'page into a dialog', (tester) async {
      setWindow(tester, const Size(400, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      final viewer = tester.state(find.byType(PdfViewerPane));

      setWindow(tester, const Size(900, 800));
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsOneWidget);
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
      expect(find.byType(ChatInput), findsOneWidget, reason: 'uncovered');
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(PdfViewerPane), findsNothing);
    });

    testWidgets(
        'a phone widened and narrowed again shows its page once more, and '
        'Close closes it', (tester) async {
      setWindow(tester, const Size(400, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      final viewer = tester.state(find.byType(PdfViewerPane));
      api.fetched.clear();
      setWindow(tester, const Size(1600, 900));
      await tester.pumpAndSettle();
      expect(find.byType(ChatInput), findsOneWidget, reason: 'beside');

      setWindow(tester, const Size(400, 800));
      await tester.pumpAndSettle();
      expect(find.byType(ChatInput), findsNothing, reason: 'covered');
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
      expect(api.fetched, isEmpty, reason: 'moved, not opened again');

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(PdfViewerPane), findsNothing);
    });

    testWidgets(
        'narrowed again, it opens over the chat once more and Close '
        'closes it', (tester) async {
      setWindow(tester, const Size(900, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      setWindow(tester, const Size(1600, 900));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing, reason: 'beside');

      setWindow(tester, const Size(900, 800));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byType(PdfViewerPane), findsOneWidget);

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(PdfViewerPane), findsNothing);

      setWindow(tester, const Size(1600, 900));
      await tester.pumpAndSettle();
      expect(find.byType(PdfViewerPane), findsNothing);
    });

    testWidgets(
        'a window still too crowded for a pane keeps the same dialog as '
        'it resizes', (tester) async {
      setWindow(tester, const Size(900, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      final viewer = tester.state(find.byType(PdfViewerPane));

      setWindow(tester, const Size(900, 700));
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsOneWidget);
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
    });

    testWidgets(
        "a screen the viewer didn't open stays over it when the window "
        'widens. The PDF goes beside the chat once it closes', (tester) async {
      setWindow(tester, const Size(900, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      final viewer = tester.state(find.byType(PdfViewerPane));
      unawaited(
        Navigator.of(tester.element(find.byType(ChatInput))).push(
          DialogRoute<void>(
            context: tester.element(find.byType(ChatInput)),
            barrierDismissible: false,
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Stay signed in'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      setWindow(tester, const Size(1600, 900));
      await tester.pumpAndSettle();
      expect(find.text('Stay signed in'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.byType(PdfViewerPane),
          matching: find.byType(Dialog),
        ),
        findsOneWidget,
        reason: 'still in its dialog',
      );

      await tester.tap(find.text('Stay signed in'));
      await tester.pumpAndSettle();
      expect(find.text('Stay signed in'), findsNothing);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(find.byType(ChatInput), findsOneWidget);
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
    });

    for (final (narrowed, size, asDialog) in [
      ('a phone', const Size(400, 800), false),
      ('a window too crowded for a pane', const Size(900, 800), true),
    ]) {
      testWidgets(
          'a screen over the room stays on top when the window narrows to '
          '$narrowed. The PDF opens over the chat once it closes',
          (tester) async {
        setWindow(tester, const Size(1600, 900));
        roomQuotes().add('thread-1', _waiting);
        await pump(tester);
        await openFromChip(tester);
        expect(find.byType(ChatInput), findsOneWidget, reason: 'beside');
        final viewer = tester.state(find.byType(PdfViewerPane));
        // Closed by removing its route, as the sign-out warning's host does.
        unawaited(
          Navigator.of(tester.element(find.byType(ChatInput))).push(
            DialogRoute<void>(
              context: tester.element(find.byType(ChatInput)),
              barrierDismissible: false,
              builder: (context) => TextButton(
                onPressed: () =>
                    Navigator.of(context).removeRoute(ModalRoute.of(context)!),
                child: const Text('Stay signed in'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        setWindow(tester, size);
        await tester.pumpAndSettle();
        expect(find.text('Stay signed in'), findsOneWidget);
        expect(find.byType(PdfViewerPane), findsNothing, reason: 'not over it');

        await tester.tap(find.text('Stay signed in'));
        await tester.pumpAndSettle();
        expect(find.text('Stay signed in'), findsNothing);
        expect(find.byType(PdfViewerPane), findsOneWidget);
        expect(
          find.byType(Dialog),
          asDialog ? findsOneWidget : findsNothing,
        );
        expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
      });
    }

    testWidgets(
        'a password prompt over the dialog stays when the window widens. '
        'The PDF goes beside the chat once it is answered', (tester) async {
      setWindow(tester, const Size(900, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      final answer = views.last.passwordProvider();
      await tester.pumpAndSettle();

      setWindow(tester, const Size(1600, 900));
      await tester.pumpAndSettle();
      expect(find.text('Password required'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await answer, isNull);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(find.byType(ChatInput), findsOneWidget);
    });

    testWidgets(
        'the same viewer moves between the dialog and the pane, keeping '
        'its document', (tester) async {
      setWindow(tester, const Size(900, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      final viewer = tester.state(find.byType(PdfViewerPane));
      api.fetched.clear();

      setWindow(tester, const Size(1600, 900));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));

      setWindow(tester, const Size(900, 800));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
      expect(api.fetched, isEmpty, reason: 'never fetched again');
    });

    testWidgets(
        'widening moves the viewer beside the chat in the frame its dialog '
        'closes', (tester) async {
      setWindow(tester, const Size(900, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      final viewer = tester.state(find.byType(PdfViewerPane));

      setWindow(tester, const Size(1600, 900));
      await tester.pump();
      expect(find.byType(Dialog), findsOneWidget,
          reason: 'closes a frame later');
      await tester.pump();

      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(ChatInput), findsOneWidget);
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
    });

    testWidgets(
        'narrowing moves the viewer into its dialog in the frame the dialog '
        'opens', (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      final viewer = tester.state(find.byType(PdfViewerPane));

      setWindow(tester, const Size(900, 800));
      await tester.pump();
      expect(find.byType(Dialog), findsNothing, reason: 'opens a frame later');
      // pdfrx refits its zoom to any width it is laid out at, and at zero
      // width that fit is the whole document, which loses the reader's place.
      expect(
        tester.getSize(find.byType(PdfViewerPane, skipOffstage: false)).width,
        PdfViewerPane.minWidth,
        reason: 'held at a width pdfrx can fit',
      );
      await tester.pump();

      expect(
        find.ancestor(
          of: find.byType(PdfViewerPane),
          matching: find.byType(Dialog),
        ),
        findsOneWidget,
      );
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
    });

    // A locked PDF's opening spinner keeps turning behind the password
    // prompt, so pumpAndSettle would time out. These pumps carry the viewer
    // through presenting, fetching and asking.
    Future<void> pumpPastOpening(WidgetTester tester) async {
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
    }

    Future<void> openLockedFromChip(WidgetTester tester) async {
      await tester.tap(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.textContaining('The waiting passage'),
        ),
      );
      await pumpPastOpening(tester);
    }

    Future<void> answerPassword(WidgetTester tester) async {
      await tester.enterText(find.byType(TextField).last, 'secret');
      await tester.tap(find.text('Open'));
      await pumpPastOpening(tester);
    }

    testWidgets(
        'a password given once is not asked for again as the viewer moves',
        (tester) async {
      views = FakePdfDocumentViews(readyOnBuild: true, password: 'secret');
      setWindow(tester, const Size(900, 800));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openLockedFromChip(tester);
      expect(find.text('Password required'), findsOneWidget);
      await answerPassword(tester);
      expect(find.text('Password required'), findsNothing);

      setWindow(tester, const Size(1600, 900));
      await pumpPastOpening(tester);
      expect(find.byType(Dialog), findsNothing, reason: 'beside');
      expect(find.text('Password required'), findsNothing);

      setWindow(tester, const Size(900, 800));
      await pumpPastOpening(tester);
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('Password required'), findsNothing);
      expect(api.fetched, hasLength(1), reason: 'never fetched again');
    });

    testWidgets(
        'a password prompt beside the chat stays when the window narrows. '
        'Answered, the PDF opens over the chat without asking again',
        (tester) async {
      views = FakePdfDocumentViews(readyOnBuild: true, password: 'secret');
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openLockedFromChip(tester);
      final viewer = tester.state(find.byType(PdfViewerPane));

      setWindow(tester, const Size(900, 800));
      await pumpPastOpening(tester);
      expect(find.text('Password required'), findsOneWidget);

      await answerPassword(tester);
      expect(find.text('Password required'), findsNothing);
      expect(
        find.ancestor(
          of: find.byType(PdfViewerPane),
          matching: find.byType(Dialog),
        ),
        findsOneWidget,
      );
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
      expect(api.fetched, hasLength(1), reason: 'never fetched again');
    });

    testWidgets(
        'a menu open over the dialog stays when the window widens. The PDF '
        'goes beside the chat once it closes, and Close then closes it',
        (tester) async {
      setWindow(tester, const Size(900, 800));
      // A link, whose More always has Open in browser.
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage(
            id: 'a1',
            user: ChatUser.assistant,
            createdAt: DateTime(2026, 3, 1),
            text: '[the paper](https://example.com/paper.pdf)',
          ),
        ],
      );
      await pump(tester);
      await tester.tap(find.text('the paper', findRichText: true));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsOneWidget);
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      final menu = find.byType(PopupMenuItem<VoidCallback?>);
      expect(menu, findsWidgets);

      setWindow(tester, const Size(1600, 900));
      await tester.pumpAndSettle();
      expect(menu, findsWidgets);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(menu, findsNothing);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(find.byType(ChatInput), findsOneWidget);

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(PdfViewerPane), findsNothing);
    });
  });

  group('full screen', () {
    Future<void> tapTooltip(WidgetTester tester, String tooltip) async {
      await tester.tap(find.byTooltip(tooltip));
      await tester.pumpAndSettle();
    }

    Future<void> openAt(WidgetTester tester, Size size) async {
      setWindow(tester, size);
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage(
            id: 'a1',
            user: ChatUser.assistant,
            createdAt: DateTime(2026, 3, 1),
            text: 'An answer.',
          ),
        ],
      );
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
    }

    final inDialog = find.ancestor(
      of: find.byType(PdfViewerPane),
      matching: find.byType(Dialog),
    );

    /// The chat is covered by the viewer's page, yet still mounted.
    void expectChatCovered() {
      expect(find.byType(ChatInput), findsNothing, reason: 'covered');
      expect(find.byType(ChatInput, skipOffstage: false), findsOneWidget);
    }

    testWidgets(
        'beside the chat, Full screen shows the same viewer as a page, chat '
        'kept mounted', (tester) async {
      await openAt(tester, const Size(1600, 900));
      final viewer = tester.state(find.byType(PdfViewerPane));
      final composer = tester.element(find.byType(ChatInput));
      final scrollable = timeline(tester);
      api.fetched.clear();

      await tapTooltip(tester, 'Full screen');

      expectChatCovered();
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
      expect(api.fetched, isEmpty, reason: 'moved, not opened again');

      await tapTooltip(tester, 'Exit full screen');
      expect(tester.element(find.byType(ChatInput)), same(composer));
      expect(timeline(tester), same(scrollable));
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
      expect(api.fetched, isEmpty, reason: 'moved, not opened again');
    });

    testWidgets('the search field keeps focus as the viewer moves to a dialog',
        (tester) async {
      await openAt(tester, const Size(1600, 900));
      await tapTooltip(tester, 'Search in document');
      await tester.enterText(pdfSearchField, 'passage');
      expect(pdfSearchFieldFocused(tester), isTrue);

      setWindow(tester, const Size(900, 800));
      await tester.pumpAndSettle();

      expect(inDialog, findsOneWidget);
      expect(pdfSearchFieldFocused(tester), isTrue);
    });

    testWidgets('the search field keeps focus as the viewer moves beside',
        (tester) async {
      await openAt(tester, const Size(900, 800));
      await tapTooltip(tester, 'Search in document');
      await tester.enterText(pdfSearchField, 'passage');

      setWindow(tester, const Size(1600, 900));
      await tester.pumpAndSettle();

      expect(inDialog, findsNothing);
      expect(find.byType(ChatInput), findsOneWidget, reason: 'beside');
      expect(pdfSearchFieldFocused(tester), isTrue);
    });

    testWidgets(
      'the search field keeps its caret as the viewer moves beside',
      (tester) async {
        await openAt(tester, const Size(900, 800));
        await tapTooltip(tester, 'Search in document');
        await tester.enterText(pdfSearchField, 'passage');
        final query = tester.widget<EditableText>(pdfSearchField).controller;
        query.selection = const TextSelection.collapsed(offset: 3);

        setWindow(tester, const Size(1600, 900));
        await tester.pumpAndSettle();

        expect(pdfSearchFieldFocused(tester), isTrue);
        expect(query.selection, const TextSelection.collapsed(offset: 3));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('the search field keeps focus as full screen ends',
        (tester) async {
      await openAt(tester, const Size(1600, 900));
      await tapTooltip(tester, 'Full screen');
      await tapTooltip(tester, 'Search in document');
      await tester.enterText(pdfSearchField, 'passage');

      await tapTooltip(tester, 'Exit full screen');

      expect(find.byType(ChatInput), findsOneWidget, reason: 'beside');
      expect(pdfSearchFieldFocused(tester), isTrue);
    });

    testWidgets('from the dialog, and back to it', (tester) async {
      await openAt(tester, const Size(900, 800));
      expect(inDialog, findsOneWidget);
      final viewer = tester.state(find.byType(PdfViewerPane));
      api.fetched.clear();

      await tapTooltip(tester, 'Full screen');
      expect(find.byType(Dialog), findsNothing);
      expectChatCovered();
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));

      await tapTooltip(tester, 'Exit full screen');
      expect(inDialog, findsOneWidget);
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
      expect(api.fetched, isEmpty, reason: 'moved, not opened again');
    });

    testWidgets('Close in full screen closes the PDF', (tester) async {
      await openAt(tester, const Size(1600, 900));
      await tapTooltip(tester, 'Full screen');

      await tapTooltip(tester, 'Close');

      expect(find.byType(PdfViewerPane), findsNothing);
      expect(find.byType(ChatInput), findsOneWidget, reason: 'on top');

      await openFromChip(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(find.byType(ChatInput), findsOneWidget, reason: 'beside');
    });

    testWidgets('Escape leaves full screen', (tester) async {
      await openAt(tester, const Size(1600, 900));
      final viewer = tester.state(find.byType(PdfViewerPane));
      await tapTooltip(tester, 'Full screen');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(ChatInput), findsOneWidget, reason: 'beside');
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
    });

    testWidgets(
      'Cmd+F still opens the search after the viewer moves to full screen',
      (tester) async {
        await openAt(tester, const Size(1600, 900));
        await tapTooltip(tester, 'Full screen');

        await expectCmdFOpensSearch(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'Cmd+F opens the search as soon as the dialog shows',
      (tester) async {
        await openAt(tester, const Size(900, 800));
        expect(inDialog, findsOneWidget);

        await expectCmdFOpensSearch(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('Escape leaves full screen after a click leaves its search',
        (tester) async {
      await openAt(tester, const Size(1600, 900));
      await tapTooltip(tester, 'Full screen');
      await tapTooltip(tester, 'Search in document');
      await tester.enterText(find.byType(EditableText), 'passage');
      await tester.tapAt(
        tester.getCenter(find.byType(PdfViewerPane)),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.byType(ChatInput), findsOneWidget, reason: 'beside');
    });

    testWidgets('Back leaves full screen and keeps the PDF open',
        (tester) async {
      await openAt(tester, const Size(1600, 900));
      final viewer = tester.state(find.byType(PdfViewerPane));
      await tapTooltip(tester, 'Full screen');

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(ChatInput), findsOneWidget, reason: 'beside');
      expect(tester.state(find.byType(PdfViewerPane)), same(viewer));
    });

    testWidgets('below 600 px, one Back closes the PDF', (tester) async {
      await openAt(tester, const Size(1600, 900));
      await tapTooltip(tester, 'Full screen');
      setWindow(tester, const Size(500, 800));
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byType(PdfViewerPane), findsNothing);
      expect(find.byType(ChatInput), findsOneWidget, reason: 'on top');
    });

    Future<void> askAboutThis(WidgetTester tester) async {
      views.ready();
      views.document
        ..report(const PdfViewStatus(hasSelection: true))
        ..selection = const PdfSelectedText(text: 'Taken here.', pageNumber: 1);
      await tester.pump();
      await tester.tap(find.text('Ask about this'));
      await tester.pumpAndSettle();
    }

    testWidgets('Back to chat leaves full screen', (tester) async {
      await openAt(tester, const Size(1600, 900));
      await tapTooltip(tester, 'Full screen');
      await askAboutThis(tester);

      await tester.tap(find.text('Back to chat'));
      await tester.pumpAndSettle();

      expect(find.byType(ChatInput), findsOneWidget, reason: 'beside');
      expect(find.byType(PdfViewerPane), findsOneWidget);
    });

    testWidgets(
        'Back to chat closes the PDF where the chat has no room beside it',
        (tester) async {
      await openAt(tester, const Size(1600, 900));
      await tapTooltip(tester, 'Full screen');
      setWindow(tester, const Size(900, 800));
      await tester.pumpAndSettle();
      await askAboutThis(tester);

      await tester.tap(find.text('Back to chat'));
      await tester.pumpAndSettle();

      expect(find.byType(PdfViewerPane), findsNothing);
      expect(find.byType(ChatInput), findsOneWidget);
    });

    testWidgets('Full screen is offered only at dialog widths', (tester) async {
      await openAt(tester, const Size(1600, 900));
      await tapTooltip(tester, 'Full screen');
      setWindow(tester, const Size(500, 800));
      await tester.pumpAndSettle();
      expectChatCovered();
      expect(find.byTooltip('Exit full screen'), findsNothing);

      setWindow(tester, const Size(1600, 900));
      await tester.pumpAndSettle();
      expectChatCovered();
      expect(find.byTooltip('Exit full screen'), findsOneWidget);
    });
  });

  group('quotes in the conversation', () {
    Future<void> sendTyped(WidgetTester tester, String text) async {
      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        text,
      );
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
    }

    testWidgets('sending puts the waiting quotes ahead of the text',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      final stream = RecordingAgUiStreamClient();
      api.nextCreateRun = RunInfo(
        id: 'run-1',
        threadId: 'thread-1',
        createdAt: DateTime(2026, 3, 1),
      );
      entry = createTestServerEntry(api: api, agUiStreamClient: stream);
      servers.value = {entry.serverId: entry};
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);

      await sendTyped(tester, 'What does it mean?');

      expect(
        stream.inputs.single.messages!.last,
        isA<UserMessage>().having(
          (message) => (message.messageContent as TextContent).text,
          'text',
          '${formatQuotedContext([_waiting])}What does it mean?',
        ),
      );
      expect(roomQuotes().peek('thread-1'), isEmpty);
    });

    testWidgets('a failed send gives the quotes and the text back',
        (tester) async {
      // The default stream client fails every run.
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);

      await sendTyped(tester, 'What does it mean?');

      expect(roomQuotes().peek('thread-1'), [_waiting]);
      final composer = tester.widget<TextField>(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
      );
      expect(composer.controller!.text, 'What does it mean?');
    });

    testWidgets("a quote card whose file can't be found says so",
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage(
            id: 'u1',
            user: ChatUser.user,
            createdAt: DateTime(2026, 3, 1),
            text: '${formatQuotedContext([
                  const PdfQuote(
                    text: 'An old passage.',
                    documentTitle: 'gone.pdf',
                    pageNumber: 2,
                  ),
                ])}Why?',
          ),
        ],
      );
      await pump(tester);

      await tester.tap(find.byType(QuoteCard));
      await tester.pump();
      expect(find.text("Can't find gone.pdf in this thread."), findsOneWidget);
      expect(find.byType(PdfViewerPane), findsNothing);
    });

    testWidgets('a quote card reopens a file opened this visit',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage(
            id: 'u1',
            user: ChatUser.user,
            createdAt: DateTime(2026, 3, 1),
            text: '${formatQuotedContext([
                  const PdfQuote(
                    text: 'Earlier.',
                    documentTitle: 'brief.pdf',
                    pageNumber: 7,
                  ),
                ])}Why?',
          ),
        ],
      );
      await pump(tester);
      await openFromChip(tester);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byType(QuoteCard),
          matching: find.text('p. 7 · brief.pdf'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(views.last.initialPage, 7);
    });

    testWidgets('a quote card tapped again goes back to its page',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage(
            id: 'u1',
            user: ChatUser.user,
            createdAt: DateTime(2026, 3, 1),
            text: '${formatQuotedContext([
                  const PdfQuote(
                    text: 'Earlier.',
                    documentTitle: 'brief.pdf',
                    pageNumber: 7,
                  ),
                ])}Why?',
          ),
        ],
      );
      await pump(tester);
      await openFromChip(tester);
      final card = find.descendant(
        of: find.byType(QuoteCard),
        matching: find.text('p. 7 · brief.pdf'),
      );
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(views.document.calls, ['goToPage 7']);

      await tester.tap(card);
      await tester.pumpAndSettle();

      expect(views.document.calls, ['goToPage 7', 'goToPage 7']);
      expect(api.fetched, hasLength(1), reason: 'the same file');
    });
  });

  group('from the document filter', () {
    const manual = RagDocument(
      id: 'doc-9',
      title: null,
      uri: 'file:///srv/manual.pdf',
      metadata: {'content_type': 'application/pdf'},
    );

    Future<void> openFromPicker(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Filter documents'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open'));
      await tester.pumpAndSettle();
      views.ready();
    }

    testWidgets('a PDF document opens over the picker, with its text',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      api.nextDocuments = const [
        manual,
        RagDocument(id: 'doc-8', title: null, uri: 'file:///srv/a.docx'),
      ];
      await pump(tester, enableDocumentFilter: true);

      await tester.tap(find.byTooltip('Filter documents'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Open'), findsOneWidget);

      await tester.tap(find.byTooltip('Open'));
      await tester.pumpAndSettle();
      views.ready();
      views.document.report(const PdfViewStatus(textlessPages: {2}));
      await tester.pumpAndSettle();

      expect(utf8.decode(views.last.bytes!), '%PDF room-1/null/doc-9');
      expect(
        views.document.textBlocks.last.blocks?.single.text,
        'Recovered by OCR',
      );
      expect(find.byType(PdfViewerPane), findsOneWidget);
      // Only the citation viewer offers cited pages.
      expect(views.document.onlyPages, [null]);

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(PdfViewerPane), findsNothing);
      expect(find.text('Select documents (2)'), findsOneWidget);
    });

    testWidgets('on a phone it opens as a page over the picker',
        (tester) async {
      setWindow(tester, const Size(400, 800));
      api.nextDocuments = const [manual];
      await pump(tester, enableDocumentFilter: true);

      await openFromPicker(tester);
      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(PdfViewerPane), findsNothing);
      expect(find.text('Select documents (1)'), findsOneWidget);
    });

    testWidgets(
      'Cmd+F searches a document as soon as its viewer shows',
      (tester) async {
        setWindow(tester, const Size(1600, 900));
        api.nextDocuments = const [manual];
        await pump(tester, enableDocumentFilter: true);

        await openFromPicker(tester);
        await tester.pumpAndSettle();

        await expectCmdFOpensSearch(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('a quote taken there is added beneath the picker',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      api.nextDocuments = const [manual];
      await pump(tester, enableDocumentFilter: true);
      await openFromPicker(tester);
      views.document
        ..report(
          const PdfViewStatus(pageNumber: 1, pageCount: 5, hasSelection: true),
        )
        ..selection =
            const PdfSelectedText(text: 'From the manual.', pageNumber: 4);
      await tester.pump();

      await tester.tap(find.text('Ask about this'));
      await tester.pumpAndSettle();
      // The picker is still open beneath: no way back to the chat from here.
      expect(find.text('Added to your message'), findsOneWidget);
      expect(find.text('Back to chat'), findsNothing);

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        roomQuotes().peek('thread-1').single,
        const PdfQuote(
          text: 'From the manual.',
          documentTitle: 'manual.pdf',
          pageNumber: 4,
        ),
      );
    });

    testWidgets("a sent quote's card reopens a document opened there",
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      api
        ..nextDocuments = const [manual]
        ..nextThreadHistory = ThreadHistory(
          messages: [
            TextMessage(
              id: 'u1',
              user: ChatUser.user,
              createdAt: DateTime(2026, 3, 1),
              text: '${formatQuotedContext([
                    const PdfQuote(
                      text: 'Earlier.',
                      documentTitle: 'manual.pdf',
                      pageNumber: 7,
                    ),
                  ])}Why?',
            ),
          ],
        );
      await pump(tester, enableDocumentFilter: true);
      await openFromPicker(tester);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(QuoteCard));
      await tester.pumpAndSettle();

      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(views.last.initialPage, 7);
      expect(utf8.decode(views.last.bytes!), '%PDF room-1/null/doc-9');
    });
  });

  group('from a citation', () {
    SourceReference cited(
      String chunkId, {
      List<String>? chunkIds,
      List<int>? pages,
      List<int> pageNumbers = const [],
      List<String> headings = const [],
      int? index,
    }) =>
        SourceReference(
          documentId: 'doc-1',
          documentUri: 'file:///srv/notes.pdf',
          content: 'Passage $chunkId',
          chunkId: chunkId,
          chunkIds: chunkIds ?? [chunkId],
          documentTitle: 'notes.pdf',
          docItemRefs: ['#/texts/$chunkId'],
          chunkPageNumbers: pages ?? [int.parse(chunkId.substring(1))],
          pageNumbers: pageNumbers,
          headings: headings,
          database: 'notes',
          index: index,
        );

    void seedCitations([List<SourceReference>? references]) {
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage(
            id: 'u1',
            user: ChatUser.user,
            createdAt: DateTime(2026, 3, 1),
            text: 'What do the notes say?',
          ),
          TextMessage(
            id: 'a1',
            user: ChatUser.assistant,
            createdAt: DateTime(2026, 3, 1),
            text: 'They say two things.',
          ),
        ],
        messageStates: {
          'u1': MessageState(
            userMessageId: 'u1',
            sourceReferences: references ??
                [
                  cited('c2'),
                  cited('c4', chunkIds: ['c4', 'c5']),
                ],
          ),
        },
      );
    }

    Future<void> openFirst(WidgetTester tester) async {
      await tester.tap(find.byTooltip('View source PDF').first);
      await tester.pumpAndSettle();
    }

    testWidgets('opens the document beside the chat, marking the passage',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      // The passage's boxes sit on page 4, off the page c2 names.
      api.boxes = (_) => _boxesFor(['c4']);
      await pump(tester);

      await openFirst(tester);

      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(api.fetched, ['room-1/notes/doc-1']);
      expect(api.boxesAsked, hasLength(1));
      expect(api.boxesAsked.single.$1, ['c2']);
      expect(api.boxesAsked.single.$2, ['#/texts/c2']);
      expect(views.last.initialPage, 4, reason: "the passage's page");
      expect(find.text('1 / 2'), findsOneWidget);

      views.ready();
      await tester.pump();
      expect(views.document.passages, [
        _passageOf(['c4']),
      ]);
    });

    testWidgets('shows how much of the document has arrived', (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      final held = api.heldDocumentFetch = Completer<void>();
      addTearDown(held.complete);
      await pump(tester);

      await tester.tap(find.byTooltip('View source PDF').first);
      await tester.pump();
      await tester.pump();

      expect(find.text('1 MB of 2 MB'), findsOneWidget);
    });

    testWidgets('stops the download when the viewer closes', (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      final held = api.heldDocumentFetch = Completer<void>();
      addTearDown(held.complete);
      await pump(tester);
      await tester.tap(find.byTooltip('View source PDF').first);
      await tester.pump();
      await tester.pump();

      await tester.tap(find.byTooltip('Close'));
      await tester.pump();

      expect(api.documentFetchTokens.single?.isCancelled, isTrue);
    });

    for (final (citation, where) in [
      (cited('c3'), 'p. 3'),
      (cited('c3', pages: const [5, 3, 4]), 'pp. 3–5'),
      (cited('c3', headings: const ['Intro']), 'p. 3 · Intro'),
      (
        cited('c3', headings: const ['notes', 'Intro', 'Scope']),
        'p. 3 · Intro · Scope',
      ),
      (cited('c3', pages: const [], headings: const ['Intro']), 'Intro'),
    ]) {
      testWidgets('its strip says where the citation is: $where',
          (tester) async {
        setWindow(tester, const Size(1600, 900));
        seedCitations([citation]);
        await pump(tester);

        await openFirst(tester);

        expect(
          find.descendant(
            of: find.byType(PdfViewerPane),
            matching: find.text(where),
          ),
          findsOneWidget,
        );
      });
    }

    testWidgets('steps only as far as the first and last citation',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      await pump(tester);
      await openFirst(tester);

      bool enabled(String tooltip) =>
          tester
              .widget<IconButton>(
                find.ancestor(
                  of: find.byTooltip(tooltip),
                  matching: find.byType(IconButton),
                ),
              )
              .onPressed !=
          null;
      expect(enabled('Previous citation'), isFalse);
      expect(enabled('Next citation'), isTrue);

      await tester.tap(find.byTooltip('Next citation'));
      await tester.pumpAndSettle();

      expect(enabled('Previous citation'), isTrue);
      expect(enabled('Next citation'), isFalse);
    });

    testWidgets('offers no stepping for a single citation', (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations([cited('c2')]);
      await pump(tester);

      await openFirst(tester);

      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(find.byTooltip('Next citation'), findsNothing);
      expect(find.byTooltip('Previous citation'), findsNothing);
      expect(find.text('1 / 1'), findsNothing);
    });

    testWidgets('steps to the next citation, with every chunk it merged',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      await pump(tester);
      await openFirst(tester);
      views.ready();
      await tester.pump();

      await tester.tap(find.byTooltip('Next citation'));
      await tester.pumpAndSettle();

      expect(find.text('2 / 2'), findsOneWidget);
      expect(api.boxesAsked.last.$1, ['c4', 'c5']);
      expect(views.document.passages.last, _passageOf(['c4', 'c5']));
      expect(api.fetched, hasLength(1), reason: 'the same file');

      await tester.tap(find.byTooltip('Previous citation'));
      await tester.pumpAndSettle();
      expect(views.document.passages.last, _passageOf(['c2']));
      expect(api.boxesAsked, hasLength(2), reason: 'kept from before');
    });

    /// The badge on the viewer's citation strip.
    Finder stripBadge() => find.descendant(
          of: find.byType(PdfViewerPane),
          matching: find.byType(SoliplexBadge),
        );

    testWidgets('numbers its strip as the backend numbered the citation',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations([cited('c2', index: 7)]);
      await pump(tester);

      await openFirst(tester);

      expect(
        find.descendant(of: stripBadge(), matching: find.text('7')),
        findsOneWidget,
      );
    });

    testWidgets('shows no number on its strip when the backend gave none',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      await pump(tester);

      await openFirst(tester);
      await tester.tap(find.byTooltip('Next citation'));
      await tester.pumpAndSettle();

      expect(find.text('2 / 2'), findsOneWidget);
      expect(stripBadge(), findsNothing);
    });

    testWidgets('tapped again, goes back to its passage', (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      await pump(tester);
      await openFirst(tester);
      expect(views.document.passages, [
        _passageOf(['c2']),
      ]);

      await openFirst(tester);

      expect(views.document.calls, ['goToPage 2']);
      expect(views.document.passages, [
        _passageOf(['c2']),
        _passageOf(['c2']),
      ]);
      expect(views.document.reveals.last, isTrue);
      expect(api.boxesAsked, hasLength(1), reason: 'kept from before');
    });

    testWidgets("another of the document's citations opens in the same viewer",
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      await pump(tester);
      await openFirst(tester);

      await tester.tap(find.byTooltip('View source PDF').at(1));
      await tester.pumpAndSettle();

      expect(find.text('2 / 2'), findsOneWidget);
      expect(api.boxesAsked.last.$1, ['c4', 'c5']);
      expect(views.document.passages.last, _passageOf(['c4', 'c5']));
      expect(api.fetched, hasLength(1), reason: 'the same file');
    });

    testWidgets('a passage that arrives after stepping away stays unshown',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      final held = api.heldBoxes['c2'] = Completer<void>();
      await pump(tester);
      await openFirst(tester);

      await tester.tap(find.byTooltip('Next citation'));
      await tester.pumpAndSettle();
      held.complete();
      await tester.pumpAndSettle();

      expect(find.text('2 / 2'), findsOneWidget);
      expect(views.document.passages.last, _passageOf(['c4', 'c5']));
      expect(views.document.passages, isNot(contains(_passageOf(['c2']))));
    });

    testWidgets("says which page a passage it couldn't mark is on",
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      api.boxes = (_) => null;
      await pump(tester);

      await openFirst(tester);

      expect(
        find.text("Couldn't mark the passage — it's on page 2."),
        findsOneWidget,
      );
      expect(views.last.initialPage, 2);
    });

    for (final (name, citation, page) in [
      ("its chunk's lowest page", cited('c2', pages: const [5, 3, 4]), 3),
      (
        'the lowest page it cites, when its chunk names none',
        cited('c2', pages: const [], pageNumbers: const [6, 4]),
        4,
      ),
    ]) {
      testWidgets("opens a passage it couldn't mark at $name", (tester) async {
        setWindow(tester, const Size(1600, 900));
        seedCitations([citation]);
        api.boxes = (_) => null;
        await pump(tester);

        await openFirst(tester);

        expect(
          find.text("Couldn't mark the passage — it's on page $page."),
          findsOneWidget,
        );
        expect(views.last.initialPage, page);
      });
    }

    testWidgets(
        "names no page for a passage it couldn't mark when none is known",
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations([cited('c2', pages: const [])]);
      api.boxes = (_) => null;
      await pump(tester);

      await openFirst(tester);

      expect(find.text("Couldn't mark the passage."), findsOneWidget);
      expect(views.last.initialPage, 1);
    });

    /// The boxes requests made for [chunkId]'s passage.
    int askedFor(String chunkId) =>
        api.boxesAsked.where((asked) => asked.$1.first == chunkId).length;

    /// Steps to the second citation and back to the first.
    Future<void> stepAwayAndBack(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Next citation'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Previous citation'));
      await tester.pumpAndSettle();
    }

    testWidgets('asks again for a passage a server error kept from it',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      api.boxes =
          (_) => throw const ApiException(statusCode: 500, message: 'boom');
      await pump(tester);
      await openFirst(tester);
      expect(
        find.text("Couldn't mark the passage — it's on page 2."),
        findsOneWidget,
      );

      api.boxes = _boxesFor;
      await stepAwayAndBack(tester);

      expect(askedFor('c2'), 2);
      expect(find.textContaining("Couldn't mark"), findsNothing);
      expect(views.document.passages.last, _passageOf(['c2']));
    });

    for (final (name, boxes)
        in <(String, DocumentBoxes? Function(List<String>))>[
      ('is missing', (_) => throw const NotFoundException(message: 'gone')),
      (
        'has no boxes',
        (_) => DocumentBoxes(
            documentId: 'doc-1', anchor: const [], context: const []),
      ),
    ]) {
      testWidgets('does not ask again for a passage that $name',
          (tester) async {
        setWindow(tester, const Size(1600, 900));
        seedCitations();
        api.boxes = boxes;
        await pump(tester);
        await openFirst(tester);

        await stepAwayAndBack(tester);

        expect(askedFor('c2'), 1);
        expect(
          find.text("Couldn't mark the passage — it's on page 2."),
          findsOneWidget,
        );
      });
    }

    testWidgets(
        "says it couldn't mark a passage on pages the document lacks, "
        "and opens at the citation's page", (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      // The fake document has five pages.
      api.boxes = (_) => _boxesFor(['c9']);
      await pump(tester);

      await openFirst(tester);

      expect(
        find.text("Couldn't mark the passage — it's on page 2."),
        findsOneWidget,
      );
      expect(views.last.initialPage, 2);
      // Nothing is marked: at most an empty passage before the page count
      // is known, and none after.
      expect(
        views.document.passages.nonNulls
            .expand((passage) => [...passage.anchor, ...passage.context]),
        isEmpty,
      );
      expect(views.document.passages.last, isNull);
    });

    testWidgets(
        'opens at the context the document has when the anchor is off it',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      // The fake document has five pages.
      const onPage4 =
          PassageBox(page: 4, left: 10, top: 700, right: 300, bottom: 650);
      api.boxes = (_) => DocumentBoxes(
            documentId: 'doc-1',
            anchor: _boxesFor(['c9']).anchor,
            context: const [onPage4],
          );
      await pump(tester);

      await openFirst(tester);

      expect(views.last.initialPage, 4);
      expect(find.textContaining("Couldn't mark"), findsNothing);
      expect(
        views.document.passages.last,
        const PdfPassage(
          anchor: [],
          context: [
            PdfPassageBox(page: 4, left: 10, top: 700, right: 300, bottom: 650),
          ],
        ),
      );
    });

    testWidgets('a cancelled passage fetch says nothing, and is asked again',
        (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(LogManager.instance.reset);
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      api.boxes =
          (_) => throw const CancelledException(reason: 'HTTP client closed');
      await pump(tester);
      await openFirst(tester);

      expect(find.textContaining("Couldn't mark"), findsNothing);
      expect(
        sink.records
            .where((r) => r.message == "Fetching a citation's passage failed"),
        isEmpty,
      );

      api.boxes = _boxesFor;
      await stepAwayAndBack(tester);

      expect(askedFor('c2'), 2);
      expect(views.document.passages.last, _passageOf(['c2']));
    });

    testWidgets('an Error fetching the passage leaves it unmarked, and says so',
        (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(LogManager.instance.reset);
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      api.boxes = (_) => throw StateError('text its thrower wrote');
      await pump(tester);

      await openFirst(tester);

      expect(
        find.text("Couldn't mark the passage — it's on page 2."),
        findsOneWidget,
      );
      final record = sink.records
          .where((r) => r.message == "Fetching a citation's passage failed")
          .single;
      expect(record.error, isNull);
      expect(record.stackTrace, isNotNull);
      expect(record.attributes, {
        'document': 'doc-1',
        'chunk': 'c2',
        'failure': 'StateError',
      });
    });

    testWidgets('can show only the pages its citations come from',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      await pump(tester);
      await openFirst(tester);
      views.ready();
      await tester.pump();

      await tester.tap(find.byTooltip('View'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.text('Only cited pages'),
          matching: find.byType(CheckedPopupMenuItem<VoidCallback?>),
        ),
      );
      await tester.pumpAndSettle();

      // Citations c2 and c4: their pages, with no request for them beyond
      // the shown citation's passage.
      expect(views.document.onlyPages.last, {2, 4});
      expect(api.boxesAsked.map((asked) => asked.$1), [
        ['c2'],
      ]);
    });

    testWidgets('makes the OCR text of its scanned pages tappable',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      await pump(tester);
      await openFirst(tester);
      views.ready();
      views.document.report(
        views.document.status.value.copyWith(textlessPages: {2}),
      );
      await tester.pumpAndSettle();

      expect(api.textAsked, ['room-1/notes/doc-1']);
      expect(views.document.textBlocks.last.blocks, const [
        PdfTextBlock(
          box: PdfPassageBox(
            page: 2,
            left: 10,
            top: 700,
            right: 300,
            bottom: 650,
          ),
          text: 'Recovered by OCR',
          label: 'text',
        ),
      ]);
    });

    testWidgets('an upload offers no view options and no OCR text',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      roomQuotes().add('thread-1', _waiting);
      await pump(tester);
      await openFromChip(tester);
      views.ready();
      views.document.report(const PdfViewStatus(textlessPages: {1}));
      await tester.pump();

      expect(find.byTooltip('View'), findsNothing);
      expect(views.document.onlyPages, [null]);
      expect(views.document.textBlocks, isEmpty);
    });

    testWidgets("shows the rendered pages of a document with no file",
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      api.hasDocumentFiles = false;
      await pump(tester);

      await openFirst(tester);

      expect(find.byType(PdfViewerPane), findsNothing);
      expect(find.byType(ChunkVisualizationPage), findsOneWidget);
    });

    testWidgets(
        'on a phone, shows the rendered pages of a document with no file '
        'in place of the viewer', (tester) async {
      setWindow(tester, const Size(400, 800));
      seedCitations();
      api.hasDocumentFiles = false;
      await pump(tester);

      await openFirst(tester);
      expect(find.byType(ChunkVisualizationPage), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(ChunkVisualizationPage), findsNothing);
      expect(find.byType(PdfViewerPane), findsNothing, reason: 'closed');
      expect(find.byType(ChatInput), findsOneWidget);
    });

    testWidgets('a server error on the file offers a retry, not the pages',
        (tester) async {
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      api.documentFileError =
          const ApiException(statusCode: 500, message: 'boom');
      await pump(tester);

      await openFirst(tester);

      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(find.byType(ChunkVisualizationPage), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('logs which citation fell back to its rendered pages',
        (tester) async {
      final sink = MemorySink();
      LogManager.instance.addSink(sink);
      addTearDown(LogManager.instance.reset);
      setWindow(tester, const Size(1600, 900));
      seedCitations();
      api.hasDocumentFiles = false;
      await pump(tester);

      await openFirst(tester);

      final record = sink.records
          .where(
            (r) =>
                r.message ==
                'Cited PDF unavailable; showing its rendered pages',
          )
          .single;
      expect(record.attributes, {
        'room': 'room-1',
        'database': 'notes',
        'document': 'doc-1',
        'chunk': 'c2',
      });
    });
  });
}
