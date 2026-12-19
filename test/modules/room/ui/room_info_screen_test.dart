import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart' show FilePickerPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import 'package:soliplex_frontend/src/modules/auth/server_entry.dart';
import 'package:soliplex_frontend/src/shared/content/code_view.dart';
import 'package:soliplex_frontend/src/shared/content/json_viewer.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_document_view.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_viewer_pane.dart';
import 'package:soliplex_frontend/src/shared/selectable_content.dart';
import 'package:soliplex_frontend/src/modules/room/file_sort.dart';
import 'package:soliplex_frontend/src/modules/room/file_downloads_registry.dart';
import 'package:soliplex_frontend/src/modules/room/file_sort_preference.dart';
import 'package:soliplex_frontend/src/modules/room/ui/file_preview/file_preview_page.dart'
    show FilePreviewPage;
import 'package:soliplex_frontend/src/modules/room/ui/room_info_screen.dart';
import 'package:soliplex_frontend/src/modules/room/upload_tracker_registry.dart';

import '../../../helpers/fake_platform_file.dart';
import '../../../helpers/fakes.dart';
import '../../../helpers/held_file_picker.dart';
import '../../../helpers/test_server_entry.dart';
import '../../../shared/pdf/fake_pdf_document.dart';

const _refusedNote = "You can't add files to this room.";
const _unconfirmedNote =
    'The server did not return whether you can write to this room.';
const _unknownNote = "Couldn't check whether you can add files here.";

const _testRoom = Room(
  id: 'room-1',
  name: 'Test Room',
  description: 'A test room',
  allowMcp: true,
  acceptsRoomUploads: true,
  acceptsThreadUploads: true,
  agent: DefaultRoomAgent(
    id: 'agent-1',
    modelName: 'gpt-4o',
    providerType: 'openai',
    retries: 3,
    systemPrompt: 'You are a helpful assistant.',
  ),
  tools: {
    'search': RoomTool(
      name: 'search',
      description: 'Search the web',
      kind: 'bare',
    ),
  },
  mcpClientToolsets: {
    'stdio-tools': McpClientToolset(kind: 'stdio'),
  },
);

// The members card shows branded badges, which read the Soliplex theme.
final _theme = lowerBrandTheme(const BrandTheme.soliplex(), Brightness.light);

Widget _buildScreen({
  Room? room,
  FakeSoliplexApi? api,
  Future<ToolRegistry> Function(String)? toolRegistryResolver,
  FileSortPreference? fileSort,
  PdfDocumentViewFactory? pdfDocumentViewFactory,
}) {
  final fakeApi = api ?? FakeSoliplexApi();
  fakeApi.nextRoom ??= room ?? _testRoom;
  final entry = createTestServerEntry(api: fakeApi);
  final uploadRegistry = UploadTrackerRegistry(
    servers: Signal<Map<String, ServerEntry>>({entry.serverId: entry}),
  );
  return MaterialApp(
    theme: _theme,
    home: RoomInfoScreen(
      serverEntry: entry,
      roomId: 'room-1',
      toolRegistryResolver:
          toolRegistryResolver ?? (_) async => const ToolRegistry(),
      uploadRegistry: uploadRegistry,
      downloadRegistry: _downloadRegistry(entry),
      fileSort: fileSort ?? FileSortPreference(),
      appName: 'Soliplex',
      pdfDocumentViewFactory:
          pdfDocumentViewFactory ?? FakePdfDocumentViews().call,
    ),
  );
}

/// Serves a RAG document's PDF and indexed text, each naming the request
/// it answers, as room/database/document.
class _DocumentFilesApi extends FakeSoliplexApi {
  @override
  Future<Uint8List> getRagDocumentFile(
    String roomId,
    String documentId, {
    String? database,
    Duration? timeout,
    CancelToken? cancelToken,
  }) async {
    return utf8.encode('%PDF $roomId/$database/$documentId');
  }

  @override
  Future<DocumentText> getDocumentText(
    String roomId,
    String documentId, {
    String? database,
    CancelToken? cancelToken,
  }) async {
    return DocumentText(
      documentId: documentId,
      blocks: [
        DocumentTextBlock(
          box: const PassageBox(page: 1, left: 0, top: 9, right: 9, bottom: 0),
          text: '$roomId/$database/$documentId',
          label: 'text',
        ),
      ],
    );
  }
}

/// Build variant that hands back the [ServerEntry] and
/// [UploadTrackerRegistry] so tests can interact with the tracker
/// (e.g., pre-populate it before the screen mounts).
({
  Widget widget,
  ServerEntry entry,
  UploadTrackerRegistry uploadRegistry,
}) _buildScreenWithRegistry({
  Room? room,
  FakeSoliplexApi? api,
  Future<ToolRegistry> Function(String)? toolRegistryResolver,
}) {
  final fakeApi = api ?? FakeSoliplexApi();
  fakeApi.nextRoom ??= room ?? _testRoom;
  final entry = createTestServerEntry(api: fakeApi);
  final registry = UploadTrackerRegistry(
    servers: Signal<Map<String, ServerEntry>>({entry.serverId: entry}),
  );
  return (
    widget: MaterialApp(
      theme: _theme,
      home: RoomInfoScreen(
        serverEntry: entry,
        roomId: 'room-1',
        toolRegistryResolver:
            toolRegistryResolver ?? (_) async => const ToolRegistry(),
        uploadRegistry: registry,
        downloadRegistry: _downloadRegistry(entry),
        fileSort: FileSortPreference(),
        appName: 'Soliplex',
      ),
    ),
    entry: entry,
    uploadRegistry: registry,
  );
}

/// A download registry for [entry], disposed when the test ends.
FileDownloadsRegistry _downloadRegistry(ServerEntry entry) {
  final registry = FileDownloadsRegistry(
    servers: Signal<Map<String, ServerEntry>>({entry.serverId: entry}),
    saveFile: _saveToTmp,
    isWeb: false,
  );
  addTearDown(registry.dispose);
  return registry;
}

Future<String?> _saveToTmp({
  required String fileName,
  required Uint8List bytes,
}) async =>
    '/tmp/$fileName';

/// Presses Cmd+F with no click first, and expects the viewer's search open
/// with its field focused.
Future<void> _expectCmdFOpensSearch(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pumpAndSettle();

  final field = find.descendant(
    of: find.byType(PdfViewerPane),
    matching: find.byType(EditableText),
  );
  expect(field, findsOneWidget);
  expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
}

void main() {
  group('RoomInfoScreen', () {
    testWidgets('shows loading then room content', (tester) async {
      final api = FakeSoliplexApi()..nextRoom = _testRoom;
      await tester.pumpWidget(_buildScreen(api: api));

      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.pumpAndSettle();

      // Room name and description are displayed in the body
      expect(find.text('Test Room'), findsOneWidget);
      expect(find.text('A test room'), findsOneWidget);
    });

    testWidgets('shows agent card with model info', (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pumpAndSettle();

      expect(find.text('AGENT'), findsOneWidget);
      expect(find.text('gpt-4o'), findsOneWidget);
      expect(find.text('openai'), findsOneWidget);
    });

    testWidgets('the identifiers on this screen can be selected',
        (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pumpAndSettle();

      // One region above every card, rather than a selectable widget per row:
      // a selection widget wins the gesture arena, so one placed inside a card
      // would leave its tap-to-expand rows dead to taps.
      expect(
        find.ancestor(
          of: find.text('gpt-4o'),
          matching: find.byType(SelectableContent),
        ),
        findsOneWidget,
      );
    });

    testWidgets('shows features card', (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pumpAndSettle();

      expect(find.text('FEATURES'), findsOneWidget);
    });

    group('room upload controls', () {
      // Uploading to a room needs its write permission; reading the list does
      // not. [_testRoom] leaves the permission unreported, so these tests run
      // on the administrator check that stands in for it.
      Future<void> pumpAs(
        WidgetTester tester,
        FakeSoliplexApi api, {
        Room? room,
        PdfDocumentViewFactory? pdfDocumentViewFactory,
      }) async {
        await tester.pumpWidget(_buildScreen(
          api: api,
          room: room,
          pdfDocumentViewFactory: pdfDocumentViewFactory,
        ));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          // Not the exact string: the card titles itself 'UPLOADED FILES (n)'
          // once it has any, and this group scrolls to it with and without.
          find.textContaining('UPLOADED FILES'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
      }

      SoliplexButton buttonFor(WidgetTester tester, String label) =>
          tester.widget<SoliplexButton>(
            find.ancestor(
              of: find.text(label),
              matching: find.byType(SoliplexButton),
            ),
          );

      testWidgets('a room upload opens its preview and downloads',
          (tester) async {
        final api = FakeSoliplexApi()
          ..nextRoomUploads = [
            FileUpload(
              filename: 'notes.md',
              url: Uri.parse('https://example.com/notes.md'),
            ),
          ]
          ..roomUploadBytes['notes.md'] =
              Uint8List.fromList(utf8.encode('Shared meeting notes'));
        await pumpAs(tester, api);

        await tester.tap(find.byTooltip('Download'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Saved'), findsOneWidget);
        await tester.pump(const Duration(seconds: 2));

        await tester.tap(find.byTooltip('Preview'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(FilePreviewPage),
            matching: find.textContaining('Shared meeting notes'),
          ),
          findsOneWidget,
        );
      });

      testWidgets('a room upload that is a PDF opens in the PDF viewer',
          (tester) async {
        final views = FakePdfDocumentViews();
        final api = FakeSoliplexApi()
          ..nextRoomUploads = [
            FileUpload(
              filename: 'shared.pdf',
              url: Uri.parse('https://example.com/shared.pdf'),
            ),
          ];
        await pumpAs(tester, api, pdfDocumentViewFactory: views.call);

        await tester.tap(find.text('shared.pdf'));
        await tester.pumpAndSettle();

        expect(find.byType(PdfViewerPane), findsOneWidget);
        expect(find.byType(FilePreviewPage), findsNothing);
      });

      testWidgets(
        'Cmd+F searches a room upload as soon as its viewer shows',
        (tester) async {
          final views = FakePdfDocumentViews(readyOnBuild: true);
          final api = FakeSoliplexApi()
            ..nextRoomUploads = [
              FileUpload(
                filename: 'shared.pdf',
                url: Uri.parse('https://example.com/shared.pdf'),
              ),
            ]
            ..roomUploadBytes['shared.pdf'] = Uint8List.fromList([1, 2, 3]);
          await pumpAs(tester, api, pdfDocumentViewFactory: views.call);
          await tester.tap(find.text('shared.pdf'));
          await tester.pumpAndSettle();

          await _expectCmdFOpensSearch(tester);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      );

      testWidgets('the PDF viewer offers no Expand: no chat is beside it',
          (tester) async {
        final views = FakePdfDocumentViews();
        final api = FakeSoliplexApi()
          ..nextRoomUploads = [
            FileUpload(
              filename: 'shared.pdf',
              url: Uri.parse('https://example.com/shared.pdf'),
            ),
          ];
        await pumpAs(tester, api, pdfDocumentViewFactory: views.call);

        await tester.tap(find.text('shared.pdf'));
        await tester.pumpAndSettle();

        expect(find.byType(PdfViewerPane), findsOneWidget);
        expect(find.byIcon(Icons.open_in_full), findsNothing);
        expect(find.byIcon(Icons.close_fullscreen), findsNothing);
      });

      testWidgets("the PDF viewer offers the upload's download",
          (tester) async {
        final views = FakePdfDocumentViews(readyOnBuild: true);
        final api = FakeSoliplexApi()
          ..nextRoomUploads = [
            FileUpload(
              filename: 'shared.pdf',
              url: Uri.parse('https://example.com/shared.pdf'),
            ),
          ]
          ..roomUploadBytes['shared.pdf'] = Uint8List.fromList([1, 2, 3]);
        await pumpAs(tester, api, pdfDocumentViewFactory: views.call);
        await tester.tap(find.text('shared.pdf'));
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byType(PdfViewerPane),
            matching: find.byTooltip('Download'),
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(
          find.descendant(
            of: find.byType(PdfViewerPane),
            matching: find.byTooltip('Saved'),
          ),
          findsOneWidget,
        );
        await tester.pump(const Duration(seconds: 2));
      });

      testWidgets('a reported write permission offers the controls',
          (tester) async {
        // A user with the room's write permission need not administer the
        // installation, and the administrator check would withhold the
        // controls from them.
        final api = FakeSoliplexApi()..nextIsAdminUser = false;

        await pumpAs(
          tester,
          api,
          room: _testRoom.copyWith(userHasWrite: true),
        );

        expect(buttonFor(tester, 'Upload files to room').isLoading, isFalse);
        expect(buttonFor(tester, 'Upload folder to room').isLoading, isFalse);
      });

      /// Opens the room upload picker and leaves the screen while it is
      /// still open, returning the picker so the test can answer it.
      Future<HeldFilePicker> leaveDuringPick(
        WidgetTester tester,
        MemorySink sink,
      ) async {
        LogManager.instance.addSink(sink);
        addTearDown(() => LogManager.instance.removeSink(sink));
        final picker = HeldFilePicker();
        final platformPicker = FilePickerPlatform.instance;
        FilePickerPlatform.instance = picker;
        addTearDown(() => FilePickerPlatform.instance = platformPicker);
        await pumpAs(
          tester,
          FakeSoliplexApi()..nextIsAdminUser = false,
          room: _testRoom.copyWith(userHasWrite: true),
        );
        await tester.tap(find.text('Upload files to room'));
        await tester.pump();
        await tester.pumpWidget(const SizedBox());
        return picker;
      }

      Iterable<LogRecord> pickFailures(MemorySink sink) => sink.records.where(
            (r) =>
                r.loggerName == 'soliplex.room_info_screen' &&
                r.message == 'Pick failed',
          );

      testWidgets('records a picker that failed after the screen closed',
          (tester) async {
        final sink = MemorySink();
        final picker = await leaveDuringPick(tester, sink);

        final cause = Exception('picker failed late');
        picker.answer.completeError(cause);
        await tester.pump();

        final failed = pickFailures(sink).single;
        expect(failed.level, LogLevel.error);
        expect(failed.error, same(cause));
      });

      testWidgets('records a file that failed after the screen closed',
          (tester) async {
        final sink = MemorySink();
        final picker = await leaveDuringPick(tester, sink);

        // No path: the native picker reports it as that file's failure.
        picker.answer.complete([FakePlatformFile(name: 'lost.txt', size: 1)]);
        await tester.pump();

        final failed = pickFailures(sink).single;
        expect(failed.level, LogLevel.error);
        expect(failed.attributes['filename'], 'lost.txt');
      });

      testWidgets('a user with the write permission can delete a room upload',
          (tester) async {
        final api = FakeSoliplexApi()
          ..nextRoomUploads = [
            FileUpload(
              filename: 'shared.pdf',
              url: Uri.parse('https://example.com/shared.pdf'),
            ),
          ];

        final semantics = tester.ensureSemantics();
        try {
          await pumpAs(
            tester,
            api,
            room: _testRoom.copyWith(userHasWrite: true),
          );
          // Its own control: merged into the card, it would turn the whole
          // card into one button and its name into part of the card's.
          expect(
            tester.getSemantics(find.bySemanticsLabel('Delete')),
            isSemantics(label: 'Delete', isButton: true),
          );
        } finally {
          semantics.dispose();
        }
        await tester.tap(find.byTooltip('Delete'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(SoliplexButton, 'Delete'));
        await tester.pumpAndSettle();

        expect(find.text('shared.pdf'), findsNothing);
      });

      // Delete shares the upload controls' answer: the permission as
      // returned or, when it is not, the administrator check.
      for (final (userHasWrite, isAdmin, offered) in [
        (false, true, false),
        (null, true, true),
        (null, false, false),
      ]) {
        testWidgets(
            'delete is ${offered ? '' : 'not '}offered when the permission '
            'is $userHasWrite and the user is ${isAdmin ? '' : 'not '}an '
            'administrator', (tester) async {
          final api = FakeSoliplexApi()
            ..nextIsAdminUser = isAdmin
            ..nextRoomUploads = [
              FileUpload(
                filename: 'shared.pdf',
                url: Uri.parse('https://example.com/shared.pdf'),
              ),
            ];

          await pumpAs(
            tester,
            api,
            room: Room(
              id: _testRoom.id,
              name: _testRoom.name,
              acceptsRoomUploads: true,
              userHasWrite: userHasWrite,
            ),
          );

          expect(find.text('shared.pdf'), findsOneWidget);
          expect(
            find.byTooltip('Delete'),
            offered ? findsOneWidget : findsNothing,
          );
        });
      }

      testWidgets('no delete while the administrator check cannot answer',
          (tester) async {
        final api = FakeSoliplexApi()
          ..nextIsAdminUserThrow = NetworkException(message: 'offline')
          ..nextRoomUploads = [
            FileUpload(
              filename: 'shared.pdf',
              url: Uri.parse('https://example.com/shared.pdf'),
            ),
          ];

        await pumpAs(tester, api);

        expect(find.text(_unknownNote), findsOneWidget);
        expect(find.byTooltip('Delete'), findsNothing);
      });

      testWidgets('a reported refusal withholds the controls', (tester) async {
        final api = FakeSoliplexApi()..nextIsAdminUser = true;

        await pumpAs(
          tester,
          api,
          room: _testRoom.copyWith(userHasWrite: false),
        );

        expect(find.text('Upload files to room'), findsNothing);
        expect(
          find.text(_refusedNote),
          findsOneWidget,
        );
      });

      testWidgets('an administrator gets the plain empty message',
          (tester) async {
        // The other answer puts a note in the controls' slot. An administrator
        // gets the controls and the empty message alone, and the note is the
        // only thing that tells the two empty states apart.
        final api = FakeSoliplexApi()..nextIsAdminUser = true;

        await pumpAs(tester, api);

        expect(find.text('No uploaded files in this room.'), findsOneWidget);
        expect(
          find.text(_unconfirmedNote),
          findsNothing,
        );
      });

      testWidgets('everyone else gets the list and an explanation',
          (tester) async {
        final api = FakeSoliplexApi()..nextIsAdminUser = false;

        await pumpAs(tester, api);

        expect(find.text('Upload files to room'), findsNothing);
        expect(find.text('Upload folder to room'), findsNothing);
        // The card itself stays: members see what the agent can cite.
        expect(find.text('UPLOADED FILES'), findsOneWidget);
        expect(find.text('No uploaded files in this room.'), findsOneWidget);
        expect(
          find.text(_unconfirmedNote),
          findsOneWidget,
        );
      });

      testWidgets('the explanation does not depend on the list being empty',
          (tester) async {
        // It stands in for the controls, so it belongs wherever they were
        // withdrawn. Carried by the empty message it would be unreachable in
        // exactly the rooms that have something to show, and the controls
        // would vanish with nothing anywhere saying why.
        final api = FakeSoliplexApi()
          ..nextIsAdminUser = false
          ..nextRoomUploads = [
            FileUpload(
              filename: 'shared.pdf',
              url: Uri.parse('https://example.com/shared.pdf'),
            ),
          ];

        await pumpAs(tester, api);

        expect(find.text('shared.pdf'), findsOneWidget);
        expect(find.text('Upload files to room'), findsNothing);
        expect(
          find.text(_unconfirmedNote),
          findsOneWidget,
        );
      });

      testWidgets('an unanswerable check says so and offers a retry',
          (tester) async {
        // Nothing established that the user may upload, so offering the
        // controls could offer an action whose every use fails.
        final api = FakeSoliplexApi()
          ..nextIsAdminUserThrow = NetworkException(message: 'offline');

        await pumpAs(tester, api);

        expect(find.text('Upload files to room'), findsNothing);
        expect(
          find.text(_unknownNote),
          findsOneWidget,
        );
        // Not the note for a "no": the check did not answer at all, which is
        // a different state and must not read like an answer.
        expect(
          find.text(_unconfirmedNote),
          findsNothing,
        );
      });

      testWidgets('the retry asks again', (tester) async {
        // An unanswered check is never kept, so this is a real second request
        // rather than a replayed non-answer.
        final api = FakeSoliplexApi()
          ..nextIsAdminUserThrow = NetworkException(message: 'offline');

        await pumpAs(tester, api);
        expect(api.getIsAdminUserCallCount, 1);

        api
          ..nextIsAdminUserThrow = null
          ..nextIsAdminUser = true;
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        expect(api.getIsAdminUserCallCount, 2);
        // The answer that arrives replaces the unknown, so the controls appear.
        expect(buttonFor(tester, 'Upload files to room').isLoading, isFalse);
      });

      testWidgets('a check still queued at the bound withholds the controls',
          (tester) async {
        // The under-load shape: the request's own timeout starts only once it
        // holds one of six shared connection slots, so an upload already
        // running can keep it queued far past that timeout.
        final gate = Completer<bool>();
        final api = FakeSoliplexApi()..isAdminUserGate = gate;

        await tester.pumpWidget(_buildScreen(api: api));
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));

        expect(find.text('Upload files to room'), findsNothing);
        expect(
          find.text(_unknownNote),
          findsOneWidget,
        );

        // The bound does not end the request: an answer arriving later still
        // replaces what the bound wrote, in either direction.
        gate.complete(true);
        await tester.pumpAndSettle();

        expect(buttonFor(tester, 'Upload files to room').isLoading, isFalse);
      });

      testWidgets('they are present but not usable until the answer arrives',
          (tester) async {
        // An absent control would read as a refusal, so the wait renders as a
        // control on its way instead.
        final gate = Completer<bool>();
        final api = FakeSoliplexApi()..isAdminUserGate = gate;

        // Pumped rather than settled: the loading spinner animates forever, so
        // there is no quiet frame to settle to until the answer lands.
        await tester.pumpWidget(_buildScreen(api: api));
        await tester.pump();
        await tester.pump();

        expect(buttonFor(tester, 'Upload files to room').isLoading, isTrue);
        expect(buttonFor(tester, 'Upload folder to room').isLoading, isTrue);

        gate.complete(true);
        await tester.pumpAndSettle();

        expect(buttonFor(tester, 'Upload files to room').isLoading, isFalse);
        expect(buttonFor(tester, 'Upload folder to room').isLoading, isFalse);
      });

      testWidgets('a "no" after the bound replaces the unknown',
          (tester) async {
        // The other polarity of the late answer: the check outruns the bound,
        // then the installation says the user is not an administrator. The
        // client may say so only once it has been told.
        final gate = Completer<bool>();
        final api = FakeSoliplexApi()..isAdminUserGate = gate;

        await tester.pumpWidget(_buildScreen(api: api));
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));

        gate.complete(false);
        await tester.pumpAndSettle();

        expect(find.text('Upload files to room'), findsNothing);
        expect(
          find.text(_unconfirmedNote),
          findsOneWidget,
        );
        expect(
          find.text(_unknownNote),
          findsNothing,
        );
      });
    });

    testWidgets(
        'hides the uploaded files card when the room accepts no room '
        'uploads', (tester) async {
      // Thread capability on, room capability off: the card is room-scoped, so
      // reading the wrong field would show it and fetch a list the server has
      // no path for.
      await tester.pumpWidget(_buildScreen(
        room: _testRoom.copyWith(acceptsRoomUploads: false),
      ));
      await tester.pumpAndSettle();

      expect(find.text('UPLOADED FILES'), findsNothing);
    });

    testWidgets('shows tools section', (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('TOOLS (1)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('TOOLS (1)'), findsOneWidget);
      expect(find.text('search'), findsOneWidget);
    });

    testWidgets('tool with extra parameters offers Show more', (tester) async {
      final room = _testRoom.copyWith(
        tools: {
          'search': const RoomTool(
            name: 'search',
            description: 'Search the web',
            kind: 'bare',
            extraParameters: {'timeout_s': 30},
          ),
        },
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('search'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('search'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();

      expect(find.text('Extra Parameters'), findsOneWidget);
      expect(find.text('timeout_s'), findsOneWidget);
      expect(find.text('30'), findsOneWidget);
    });

    testWidgets('tool without extra parameters has no Show more',
        (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('search'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('search'));
      await tester.pumpAndSettle();

      // Assert the card actually opened first, so the negative below cannot
      // pass on a card that never expanded.
      expect(find.text('Search the web'), findsOneWidget);
      expect(find.text('Show more'), findsNothing);
    });

    testWidgets('never renders an MCP toolset\'s transport config',
        (tester) async {
      final room = _testRoom.copyWith(
        mcpClientToolsets: {
          'stdio-tools': const McpClientToolset(
            kind: 'stdio',
            toolsetParams: {
              'command': 'uvx',
              'env': {'API_KEY': 'secret:PROD_KEY'},
              'headers': {'Authorization': 'Bearer tok-abc123'},
            },
          ),
        },
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('stdio-tools'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('stdio-tools'));
      await tester.pumpAndSettle();

      // The card opened — the negatives below are about what it withholds.
      expect(find.text('stdio'), findsOneWidget);
      expect(find.text('Show more'), findsNothing);
      expect(find.textContaining('secret:PROD_KEY'), findsNothing);
      expect(find.textContaining('tok-abc123'), findsNothing);
      expect(find.textContaining('uvx'), findsNothing);
    });

    testWidgets('shows MCP toolsets section', (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('MCP CLIENT TOOLSETS (1)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('MCP CLIENT TOOLSETS (1)'), findsOneWidget);
    });

    testWidgets('shows skills section with skills', (tester) async {
      final room = _testRoom.copyWith(
        skills: {
          'web_search': const RoomSkill(
            name: 'Web Search',
            description: 'Search the web',
            source: 'filesystem',
          ),
        },
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('SKILLS (1)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('SKILLS (1)'), findsOneWidget);
    });

    testWidgets('expanding skill shows detail dialog on Show more',
        (tester) async {
      final room = _testRoom.copyWith(
        skills: {
          'web_search': const RoomSkill(
            name: 'Web Search',
            description: 'Search the web',
            source: 'filesystem',
            extraParameters: {'max_results': 5},
          ),
        },
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('web_search'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('web_search'));
      await tester.pumpAndSettle();

      // Skill detail fields visible
      expect(find.text('Search the web'), findsOneWidget);
      expect(find.text('filesystem'), findsOneWidget);

      // Tap "Show more" to open dialog
      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();

      // Dialog shows the skill's extra parameters
      expect(find.text('Extra Parameters'), findsOneWidget);
      expect(find.text('max_results'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
    });

    testWidgets('shows empty skills section when no skills', (tester) async {
      final room = _testRoom.copyWith(skills: const {});
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('SKILLS (0)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('SKILLS (0)'), findsOneWidget);
    });

    testWidgets('shows empty tools section when no tools', (tester) async {
      final room = _testRoom.copyWith(tools: const {});
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('TOOLS (0)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('TOOLS (0)'), findsOneWidget);
    });

    testWidgets('shows empty MCP toolsets section when none', (tester) async {
      final room = _testRoom.copyWith(mcpClientToolsets: const {});
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('MCP CLIENT TOOLSETS (0)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('MCP CLIENT TOOLSETS (0)'), findsOneWidget);
    });

    testWidgets('shows client tools loading then empty', (tester) async {
      final completer = Completer<ToolRegistry>();
      await tester.pumpWidget(
        _buildScreen(
          toolRegistryResolver: (_) => completer.future,
        ),
      );
      // Use pump() — pumpAndSettle would time out on the loading spinner.
      await tester.pump();
      await tester.pump();

      // Scroll to find the CLIENT TOOLS section while loading
      await tester.scrollUntilVisible(
        find.text('CLIENT TOOLS'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('CLIENT TOOLS'), findsOneWidget);

      // Complete with empty registry
      completer.complete(const ToolRegistry());
      await tester.pumpAndSettle();

      expect(find.text('CLIENT TOOLS (0)'), findsOneWidget);
    });

    testWidgets('shows factory agent with extra config', (tester) async {
      final room = _testRoom.copyWith(
        agent: const FactoryRoomAgent(
          id: 'agent-factory',
          factoryName: 'my_module.create_agent',
          extraConfig: {'temperature': 0.7, 'top_k': 50},
        ),
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      expect(find.text('Extra Config'), findsOneWidget);
      expect(find.textContaining('0.7'), findsOneWidget);
    });

    testWidgets('a map value shows the JSON viewer with Tree / Source',
        (tester) async {
      final room = _testRoom.copyWith(
        agent: const FactoryRoomAgent(
          id: 'agent-factory',
          factoryName: 'my_module.create_agent',
          extraConfig: {'temperature': 0.7, 'top_k': 50},
        ),
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      expect(find.text('Tree'), findsOneWidget);
      expect(find.text('Source'), findsOneWidget);
      expect(
        tester.widget<CodeView>(find.byType(CodeView)).code,
        '{\n  "temperature": 0.7,\n  "top_k": 50\n}',
      );
    });

    testWidgets("a map value's viewer leaves selection to the screen",
        (tester) async {
      final room = _testRoom.copyWith(
        agent: const FactoryRoomAgent(
          id: 'agent-factory',
          factoryName: 'my_module.create_agent',
          extraConfig: {'temperature': 0.7, 'top_k': 50},
        ),
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(JsonViewer),
          matching: find.byType(SelectableText),
        ),
        findsNothing,
      );
    });

    testWidgets('a factory agent without extra config omits the block',
        (tester) async {
      final room = _testRoom.copyWith(
        agent: const FactoryRoomAgent(
          id: 'agent-factory',
          factoryName: 'my_module.create_agent',
        ),
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      // The `FactoryRoomAgent` arm is unguarded, so the Extra Config block is
      // withheld by the condition inside it. This fails if that is dropped.
      expect(find.text('Factory'), findsOneWidget);
      expect(find.text('my_module.create_agent'), findsOneWidget);
      expect(find.text('Extra Config'), findsNothing);
    });

    testWidgets('an unknown agent kind shows a Kind row, not a Model row',
        (tester) async {
      final room = _testRoom.copyWith(
        agent: const OtherRoomAgent(id: 'agent-x', kind: 'swarm'),
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      expect(find.text('Kind'), findsOneWidget);
      expect(find.text('swarm'), findsOneWidget);
      expect(find.text('Model'), findsNothing);
    });

    testWidgets('a default agent with no model name omits the Model row',
        (tester) async {
      final room = _testRoom.copyWith(
        agent: const DefaultRoomAgent(
          id: 'agent-1',
          retries: 3,
          providerType: 'openai',
        ),
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      // The row is withheld, not drawn with a blank value beside its label.
      expect(find.text('Model'), findsNothing);
      expect(find.text('Provider'), findsOneWidget);
      expect(find.text('openai'), findsOneWidget);
    });

    testWidgets('a toolset allow-list renders when the backend sends one',
        (tester) async {
      final room = _testRoom.copyWith(
        mcpClientToolsets: {
          'restricted': const McpClientToolset(
            kind: 'http',
            allowedTools: ['read_file', 'write_file'],
          ),
        },
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('restricted'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('restricted'));
      await tester.pumpAndSettle();

      expect(find.text('Allowed Tools'), findsOneWidget);
      expect(find.text('read_file, write_file'), findsOneWidget);
    });

    testWidgets(
        'an empty allow-list shows no row, since it means no restriction',
        (tester) async {
      // A single toolset, so nothing else on screen can supply the row and
      // make the negative below pass for the wrong reason.
      final room = _testRoom.copyWith(
        mcpClientToolsets: {
          'unrestricted': const McpClientToolset(kind: 'stdio'),
        },
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('unrestricted'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('unrestricted'));
      await tester.pumpAndSettle();

      // The card opened, so the absent row below is a decision, not a no-show.
      expect(find.text('stdio'), findsOneWidget);
      expect(find.text('Allowed Tools'), findsNothing);
    });

    testWidgets('an agent of no recognisable shape says so', (tester) async {
      final room = _testRoom.copyWith(
        agent: const OtherRoomAgent(id: 'agent-x', kind: ''),
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      // Not a card with a heading over blank space.
      expect(find.text('AGENT'), findsOneWidget);
      expect(
        find.text('No agent configuration this app reads in this room.'),
        findsOneWidget,
      );
    });

    testWidgets('an agent whose fields all came back empty draws no rows',
        (tester) async {
      // Every value here is what a degraded read produces, so each guard on
      // the card has to withhold its row rather than draw a blank one.
      final room = _testRoom.copyWith(
        agent: const DefaultRoomAgent(
          id: 'agent-1',
          modelName: '',
          providerType: '',
        ),
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      expect(find.text('AGENT'), findsOneWidget);
      expect(find.text('Model'), findsNothing);
      expect(find.text('Provider'), findsNothing);
      expect(find.text('Retries'), findsNothing);
    });

    testWidgets('an unreadable agent block does not claim the room has none',
        (tester) async {
      // Built directly: `copyWith` cannot clear `agent`.
      const room = Room(
        id: 'room-1',
        name: 'Test Room',
        agentUnreadable: true,
      );
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      expect(
        find.text('No readable agent configuration in this room.'),
        findsOneWidget,
      );
      expect(find.text('No agent in this room.'), findsNothing);
    });

    testWidgets('a room configured without an agent still says so',
        (tester) async {
      const room = Room(id: 'room-1', name: 'Test Room');
      await tester.pumpWidget(_buildScreen(room: room));
      await tester.pumpAndSettle();

      expect(find.text('No agent in this room.'), findsOneWidget);
    });

    testWidgets('shows error on fetch failure', (tester) async {
      final api = FakeSoliplexApi()..nextError = Exception('network');
      await tester.pumpWidget(_buildScreen(api: api));
      await tester.pumpAndSettle();

      expect(find.text('Failed to load room'), findsOneWidget);
    });

    testWidgets('expands tool to show details', (tester) async {
      await tester.pumpWidget(_buildScreen());
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('search'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('search'));
      await tester.pumpAndSettle();

      expect(find.text('Search the web'), findsOneWidget);
      expect(find.text('bare'), findsOneWidget);
    });

    testWidgets('shows documents when loaded', (tester) async {
      final api = FakeSoliplexApi()
        ..nextRoom = _testRoom
        ..nextDocuments = const [
          RagDocument(id: 'd1', title: 'Report', uri: '/docs/report.pdf'),
        ];
      await tester.pumpWidget(_buildScreen(api: api));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('DOCUMENTS (1)'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('DOCUMENTS (1)'), findsOneWidget);
    });

    testWidgets('opens a PDF document in the viewer, with its text',
        (tester) async {
      final api = _DocumentFilesApi()
        ..nextRoom = _testRoom
        ..nextDocuments = const [
          RagDocument(id: 'd1', title: 'Report', uri: '/docs/report.pdf'),
        ];
      final views = FakePdfDocumentViews(readyOnBuild: true);
      await tester.pumpWidget(
        _buildScreen(api: api, pdfDocumentViewFactory: views.call),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byTooltip('Open'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byTooltip('Open'));
      await tester.pumpAndSettle();
      views.ready();
      views.document.report(const PdfViewStatus(textlessPages: {1}));
      await tester.pumpAndSettle();

      expect(find.byType(PdfViewerPane), findsOneWidget);
      expect(utf8.decode(views.last.bytes!), '%PDF room-1/null/d1');
      expect(
        views.document.textBlocks.last.blocks?.single.text,
        'room-1/null/d1',
      );
    });

    testWidgets(
      'Cmd+F searches a document as soon as its viewer shows',
      (tester) async {
        final api = _DocumentFilesApi()
          ..nextRoom = _testRoom
          ..nextDocuments = const [
            RagDocument(id: 'd1', title: 'Report', uri: '/docs/report.pdf'),
          ];
        final views = FakePdfDocumentViews(readyOnBuild: true);
        await tester.pumpWidget(
          _buildScreen(api: api, pdfDocumentViewFactory: views.call),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byTooltip('Open'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byTooltip('Open'));
        await tester.pumpAndSettle();

        await _expectCmdFOpensSearch(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('shows retry button on documents error', (tester) async {
      final api = FakeSoliplexApi()
        ..nextRoom = _testRoom
        ..nextDocumentsError = Exception('network');
      await tester.pumpWidget(_buildScreen(api: api));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Failed to load documents'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Failed to load documents'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    });
  });

  group('uploaded files order', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    FileUpload upload(String name, {DateTime? modifiedAt, int? sizeBytes}) =>
        FileUpload(
          filename: name,
          url: Uri.parse('https://example.com/$name'),
          modifiedAt: modifiedAt,
          sizeBytes: sizeBytes,
        );

    Future<void> pumpCard(
      WidgetTester tester,
      FakeSoliplexApi api,
      FileSortPreference fileSort,
    ) async {
      await tester.pumpWidget(_buildScreen(api: api, fileSort: fileSort));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Folders'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
    }

    List<String> rowsInOrder(WidgetTester tester, List<String> names) =>
        [...names]..sort((a, b) => tester
            .getTopLeft(find.text(a))
            .dy
            .compareTo(tester.getTopLeft(find.text(b)).dy));

    testWidgets('a stored Size with no sized upload renders Name A to Z',
        (tester) async {
      final fileSort = FileSortPreference();
      await fileSort.setSort(FileSort.largestFirst);
      final api = FakeSoliplexApi()
        ..nextRoomUploads = [upload('b.pdf'), upload('a.pdf')];

      await pumpCard(tester, api, fileSort);

      expect(rowsInOrder(tester, ['a.pdf', 'b.pdf']), ['a.pdf', 'b.pdf']);
      expect(
        tester
            .getSemantics(find.bySemanticsLabel('Name, A to Z'))
            .getSemanticsData()
            .flagsCollection
            .isSelected
            .toBoolOrNull(),
        isTrue,
      );
      expect(
        find.bySemanticsLabel('Size: None of these files has a size'),
        findsOneWidget,
      );
      expect(fileSort.sort.value, FileSort.largestFirst);
    });

    testWidgets('tapping Name where a stored Size fell back gives Z to A',
        (tester) async {
      final fileSort = FileSortPreference();
      await fileSort.setSort(FileSort.largestFirst);
      final api = FakeSoliplexApi()
        ..nextRoomUploads = [upload('a.pdf'), upload('b.pdf')];
      await pumpCard(tester, api, fileSort);

      await tester.tap(find.text('Name'));
      await tester.pumpAndSettle();

      expect(rowsInOrder(tester, ['a.pdf', 'b.pdf']), ['b.pdf', 'a.pdf']);
      expect(fileSort.sort.value, FileSort.nameZToA);
    });

    testWidgets('a tap on the uploads card bar stores and applies the choice',
        (tester) async {
      final fileSort = FileSortPreference();
      final api = FakeSoliplexApi()
        ..nextRoomUploads = [
          upload('old.pdf', modifiedAt: DateTime.utc(2026, 1, 1)),
          upload('new.pdf', modifiedAt: DateTime.utc(2026, 1, 3)),
          upload('mid.pdf', modifiedAt: DateTime.utc(2026, 1, 2)),
        ];

      await pumpCard(tester, api, fileSort);
      await tester.tap(find.text('Modified'));
      await tester.pumpAndSettle();

      expect(fileSort.sort.value, FileSort.newestFirst);
      expect(
        rowsInOrder(tester, ['old.pdf', 'new.pdf', 'mid.pdf']),
        ['new.pdf', 'mid.pdf', 'old.pdf'],
      );
    });
  });

  group('uploaded files refresh dedupe', () {
    testWidgets('fetches uploads when the tracker is still Loading',
        (tester) async {
      final api = FakeSoliplexApi()..nextRoomUploads = const [];
      await tester.pumpWidget(_buildScreen(api: api));
      await tester.pumpAndSettle();

      expect(api.getRoomUploadsCount, 1);
    });

    testWidgets('skips the fetch when the tracker already has a Loaded list',
        (tester) async {
      final api = FakeSoliplexApi()..nextRoomUploads = const [];
      final built = _buildScreenWithRegistry(api: api);

      // Simulate Room → Info navigation by priming the shared tracker
      // the same way RoomState's constructor would.
      final tracker = built.uploadRegistry.trackerFor(
        entry: built.entry,
        roomId: 'room-1',
      );
      await tracker.refreshRoom('room-1');
      expect(api.getRoomUploadsCount, 1);

      await tester.pumpWidget(built.widget);
      await tester.pumpAndSettle();

      expect(
        api.getRoomUploadsCount,
        1,
        reason: 'info-screen must not refetch when tracker is already Loaded',
      );
    });
    group('members card', () {
      testWidgets('shows for a server administrator', (tester) async {
        await tester.pumpWidget(_buildScreen());
        await tester.pumpAndSettle();

        expect(find.text('MEMBERS'), findsOneWidget);
      });

      testWidgets('is absent for everyone else', (tester) async {
        await tester.pumpWidget(
          _buildScreen(api: FakeSoliplexApi()..nextIsAdminUser = false),
        );
        await tester.pumpAndSettle();

        expect(find.text('MEMBERS'), findsNothing);
      });
    });
  });
}
