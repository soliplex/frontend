import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:file_picker/file_picker.dart' show FilePickerPlatform;
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SemanticsRole;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_client/soliplex_client.dart' show appendUserMessage;
import 'package:soliplex_client/src/application/run_store.dart'
    show ThreadListing;
import 'package:soliplex_frontend/src/modules/room/ui/context_gauge.dart';
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

import 'package:soliplex_frontend/src/stores/lobby_read_markers.dart';
import 'package:soliplex_frontend/src/shared/unread_dot.dart';
import 'package:soliplex_frontend/src/modules/room/ui/unread_divider.dart';
import 'package:soliplex_frontend/src/modules/room/agent_runtime_manager.dart';
import 'package:soliplex_frontend/src/stores/document_selections.dart';
import 'package:soliplex_frontend/src/modules/room/message_expansions.dart';
import 'package:soliplex_frontend/src/modules/room/room_providers.dart';
import 'package:soliplex_frontend/src/stores/run_registry.dart';
import 'package:soliplex_frontend/src/stores/thread_anchor_storage.dart';
import 'package:soliplex_frontend/src/stores/thread_read_markers.dart';
import 'package:soliplex_frontend/src/modules/room/ui/chat_classification.dart';
import 'package:soliplex_frontend/src/modules/room/ui/chat_input.dart';
import 'package:soliplex_frontend/src/modules/room/ui/collapse_folders_button.dart';
import 'package:soliplex_frontend/src/modules/room/ui/file_list_row.dart';
import 'package:soliplex_frontend/src/modules/room/ui/file_sort_bar.dart';
import 'package:soliplex_frontend/src/modules/room/ui/message_timeline.dart';
import 'package:soliplex_frontend/src/modules/room/ui/room_rail.dart';
import 'package:soliplex_frontend/src/modules/room/ui/upload_entry_row.dart';
import 'package:soliplex_frontend/src/modules/room/ui/upload_event_banner.dart';
import 'package:soliplex_frontend/src/shared/type_to_focus.dart';
import 'package:soliplex_frontend/src/modules/room/file_sort.dart';
import 'package:soliplex_frontend/src/modules/room/file_sort_preference.dart';
import 'package:soliplex_frontend/src/core/stored_flag.dart';
import 'package:soliplex_frontend/src/modules/room/ui/room_screen.dart';
import 'package:soliplex_frontend/src/modules/room/ui/send_error_banner.dart';
import 'package:soliplex_frontend/src/modules/room/ui/thread_sidebar.dart';
import 'package:soliplex_frontend/src/modules/room/ui/thread_tile.dart';
import 'package:soliplex_frontend/src/modules/room/file_downloads_registry.dart';
import 'package:soliplex_frontend/src/modules/room/upload_tracker_registry.dart';
import 'package:soliplex_frontend/src/modules/room/ui/thread_state_warning_banner.dart';
import 'package:soliplex_frontend/src/modules/room/ui/file_preview/file_preview_page.dart'
    show FilePreviewPage;
import 'package:soliplex_frontend/src/modules/auth/auth_tokens.dart';
import 'package:soliplex_frontend/src/modules/auth/server_entry.dart';

import '../../../helpers/a2ui_fixtures.dart';
import '../../../helpers/fake_platform_file.dart';
import '../../../helpers/fakes.dart';
import '../../../helpers/file_name_finder.dart';
import '../../../helpers/held_file_picker.dart';
import '../../../helpers/live_session.dart';
import '../image_fixtures.dart';
import '../../../helpers/test_server_entry.dart';

class _BlockingThreadsApi extends FakeSoliplexApi {
  final _completer = Completer<List<ThreadInfo>>();

  void completeThreads(List<ThreadInfo> threads) {
    if (!_completer.isCompleted) _completer.complete(threads);
  }

  @override
  Future<List<ThreadInfo>> getThreads(
    String roomId, {
    CancelToken? cancelToken,
  }) =>
      _completer.future;
}

/// Holds every room-upload listing open, so the files button stays loading.
class _BlockingRoomUploadsApi extends FakeSoliplexApi {
  final _never = Completer<List<FileUpload>>();

  @override
  Future<List<FileUpload>> getRoomUploads(
    String roomId, {
    CancelToken? cancelToken,
  }) =>
      _never.future;
}

/// Holds `room-1`'s document fetch open until [firstRoomDocuments] is
/// completed, while every other room resolves immediately to an empty corpus.
class _StaleDocumentsApi extends FakeSoliplexApi {
  final firstRoomDocuments = Completer<List<RagDocument>>();

  @override
  Future<List<RagDocument>> getDocuments(
    String roomId, {
    CancelToken? cancelToken,
  }) =>
      roomId == 'room-1' ? firstRoomDocuments.future : Future.value(const []);
}

/// A [FakeSoliplexApi] whose room-list fetch fails with an [AuthException],
/// exercising the rail's session-expiry funnel.
class _RoomsAuthErrorApi extends FakeSoliplexApi {
  @override
  Future<List<Room>> getRooms({CancelToken? cancelToken}) async {
    throw const AuthException(message: 'expired');
  }
}

/// A [FakeSoliplexApi] whose room-list fetch is denied with a 403, exercising
/// the rail's inline permission affordance (not a re-auth funnel or a retry).
class _RoomsPermissionDeniedApi extends FakeSoliplexApi {
  @override
  Future<List<Room>> getRooms({CancelToken? cancelToken}) async {
    throw const PermissionDeniedException(
        statusCode: 403, message: 'forbidden');
  }
}

/// A stream client whose every run streams what a test adds to [events].
class _ScriptedAgUiStreamClient extends FakeAgUiStreamClient {
  final events = StreamController<BaseEvent>();

  @override
  Stream<DecodeOutcome> runAgent(
    String endpoint,
    SimpleRunAgentInput input, {
    CancelToken? cancelToken,
    ResumePolicy? resumePolicy,
    void Function(ReconnectStatus)? onReconnectStatus,
  }) =>
      events.stream.map((event) => DecodedEvent(event, const {}));
}

/// A stream client that keeps each run's input and streams what a test adds
/// to [events], so a run stays going until the test closes it.
class _HeldAgUiStreamClient extends RecordingAgUiStreamClient {
  final events = StreamController<DecodeOutcome>();

  @override
  Stream<DecodeOutcome> runAgent(
    String endpoint,
    SimpleRunAgentInput input, {
    CancelToken? cancelToken,
    ResumePolicy? resumePolicy,
    void Function(ReconnectStatus)? onReconnectStatus,
  }) {
    inputs.add(input);
    return events.stream;
  }
}

/// A scripted stream client whose every run reports a reconnect under way.
class _ReconnectingAgUiStreamClient extends _ScriptedAgUiStreamClient {
  @override
  Stream<DecodeOutcome> runAgent(
    String endpoint,
    SimpleRunAgentInput input, {
    CancelToken? cancelToken,
    ResumePolicy? resumePolicy,
    void Function(ReconnectStatus)? onReconnectStatus,
  }) {
    onReconnectStatus?.call(const Reconnecting(attempt: 1));
    return super.runAgent(endpoint, input, cancelToken: cancelToken);
  }
}

/// The room module's route shape: sibling routes whose pages share one key and
/// update one another in place, so one [RoomScreen] follows a change of thread
/// through `didUpdateWidget` — the auto-selected thread, or a direct switch.
/// [_buildRouted] nests keyed pages instead, mounting a screen per route.
/// `/away` is a page to push over the room.
GoRouter _roomModuleRouter({
  required ServerEntry entry,
  required AgentRuntimeManager runtimeManager,
  required RunRegistry registry,
  required UploadTrackerRegistry uploadRegistry,
  required FileDownloadsRegistry downloadRegistry,
  required FileSortPreference fileSort,
  required StoredFlag threadSidebarHidden,
  String? threadId,
}) {
  GoRoute route(String path) => GoRoute(
        path: path,
        pageBuilder: (context, state) => NoTransitionPage(
          key: const ValueKey<String>('room'),
          child: RoomScreen(
            appName: 'Test App',
            serverEntry: entry,
            roomId: state.pathParameters['roomId']!,
            threadId: state.pathParameters['threadId'],
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ),
      );
  return GoRouter(
    initialLocation: threadId != null
        ? '/room/${entry.alias}/room-1/thread/$threadId'
        : '/room/${entry.alias}/room-1',
    routes: [
      route('/room/:alias/:roomId'),
      route('/room/:alias/:roomId/thread/:threadId'),
      GoRoute(path: '/away', builder: (_, __) => const Text('away')),
    ],
  );
}

Widget _buildRouted({
  required ServerEntry entry,
  required AgentRuntimeManager runtimeManager,
  required RunRegistry registry,
  required UploadTrackerRegistry uploadRegistry,
  required FileDownloadsRegistry downloadRegistry,
  required FileSortPreference fileSort,
  required StoredFlag threadSidebarHidden,
  String roomId = 'room-1',
  String? threadId,
}) {
  final router = GoRouter(
    initialLocation: threadId != null
        ? '/room/${entry.alias}/$roomId/thread/$threadId'
        : '/room/${entry.alias}/$roomId',
    routes: [
      GoRoute(
        path: '/room/:alias/:roomId',
        builder: (ctx, state) => RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: state.pathParameters['roomId']!,
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
        routes: [
          GoRoute(
            path: 'thread/:threadId',
            builder: (ctx, state) => RoomScreen(
              appName: 'Test App',
              serverEntry: entry,
              roomId: state.pathParameters['roomId']!,
              threadId: state.pathParameters['threadId'],
              runtimeManager: runtimeManager,
              registry: registry,
              uploadRegistry: uploadRegistry,
              downloadRegistry: downloadRegistry,
              fileSort: fileSort,
              threadSidebarHidden: threadSidebarHidden,
              documentSelections: DocumentSelections(),
            ),
          ),
          GoRoute(
            path: 'info',
            builder: (ctx, state) =>
                const Scaffold(body: Text('room info page')),
          ),
        ],
      ),
    ],
  );
  return MaterialApp.router(routerConfig: router);
}

void main() {
  group('shouldFocusInputOnKey', () {
    KeyDownEvent down(LogicalKeyboardKey key) => KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyA,
          logicalKey: key,
          timeStamp: Duration.zero,
        );

    bool shouldFocus(
      KeyEvent event, {
      bool meta = false,
      bool control = false,
      bool alt = false,
    }) =>
        shouldFocusInputOnKey(
          event,
          isMetaPressed: meta,
          isControlPressed: control,
          isAltPressed: alt,
        );

    test('a typed character pulls focus to the composer', () {
      expect(shouldFocus(down(LogicalKeyboardKey.keyA)), isTrue);
    });

    test('a bare shift press does not steal focus', () {
      // Shift is a modifier key, so pressing it alone is not typing — even
      // though it is not a command modifier (Shift+letter still types, covered
      // by the plain-character case above).
      expect(shouldFocus(down(LogicalKeyboardKey.shiftLeft)), isFalse);
    });

    test('a character with meta held does not steal focus', () {
      // e.g. Cmd+C / Cmd+A — must leave the transcript selection intact.
      expect(shouldFocus(down(LogicalKeyboardKey.keyC), meta: true), isFalse);
    });

    test('a character with control alone held does not steal focus', () {
      // e.g. Ctrl+C / Ctrl+A on Windows/Linux — must leave the selection.
      expect(
          shouldFocus(down(LogicalKeyboardKey.keyC), control: true), isFalse);
    });

    test('an AltGr (control+alt) character focuses the composer', () {
      // Windows synthesizes AltGr as Ctrl+Alt to compose special characters;
      // that composed keystroke must still focus-and-type, not read as a
      // shortcut.
      expect(
        shouldFocus(down(LogicalKeyboardKey.keyQ), control: true, alt: true),
        isTrue,
      );
    });

    test('a plain alt/option character focuses the composer', () {
      expect(shouldFocus(down(LogicalKeyboardKey.keyE), alt: true), isTrue);
    });

    test('Tab and Shift+Tab do not steal focus', () {
      // Keyboard traversal must move focus where it goes, not into the
      // composer first.
      expect(shouldFocus(down(LogicalKeyboardKey.tab)), isFalse);
    });

    test('a bare modifier key does not steal focus', () {
      // Pressing Cmd alone (before C) must not clear the selection.
      expect(shouldFocus(down(LogicalKeyboardKey.metaLeft)), isFalse);
    });

    test('a key-up event does not steal focus', () {
      expect(
        shouldFocus(
          KeyUpEvent(
            physicalKey: PhysicalKeyboardKey.keyA,
            logicalKey: LogicalKeyboardKey.keyA,
            timeStamp: Duration.zero,
          ),
        ),
        isFalse,
      );
    });
  });

  group('shouldPasteIntoChatInputOnKey', () {
    KeyDownEvent down(LogicalKeyboardKey key) => KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyV,
          logicalKey: key,
          timeStamp: Duration.zero,
        );

    KeyRepeatEvent repeat(LogicalKeyboardKey key) => KeyRepeatEvent(
          physicalKey: PhysicalKeyboardKey.keyV,
          logicalKey: key,
          timeStamp: Duration.zero,
        );

    bool shouldPaste(
      KeyEvent event, {
      TargetPlatform platform = TargetPlatform.macOS,
      bool meta = false,
      bool control = false,
      bool alt = false,
      bool includeRepeats = false,
    }) =>
        shouldPasteIntoChatInputOnKey(
          event,
          platform: platform,
          isMetaPressed: meta,
          isControlPressed: control,
          isAltPressed: alt,
          includeRepeats: includeRepeats,
        );

    test('each platform pastes with its own command modifier', () {
      // Matching the chord Flutter binds for a focused field, so the composer
      // answers the same keystroke whether or not it has focus.
      for (final platform in [TargetPlatform.macOS, TargetPlatform.iOS]) {
        expect(
          shouldPaste(down(LogicalKeyboardKey.keyV),
              platform: platform, meta: true),
          isTrue,
          reason: '$platform pastes with meta',
        );
        expect(
          shouldPaste(down(LogicalKeyboardKey.keyV),
              platform: platform, control: true),
          isFalse,
          reason: '$platform reads control+V as scroll-page-down',
        );
      }
      for (final platform in [
        TargetPlatform.linux,
        TargetPlatform.windows,
        TargetPlatform.android,
        TargetPlatform.fuchsia,
      ]) {
        expect(
          shouldPaste(down(LogicalKeyboardKey.keyV),
              platform: platform, control: true),
          isTrue,
          reason: '$platform pastes with control',
        );
        expect(
          shouldPaste(down(LogicalKeyboardKey.keyV),
              platform: platform, meta: true),
          isFalse,
          reason: '$platform leaves meta+V alone',
        );
      }
    });

    test('holding both command modifiers does not paste', () {
      // Neither platform's paste chord, so it belongs to whatever else answers
      // it — the composer reports a match handled, so it matches exactly.
      expect(
        shouldPaste(down(LogicalKeyboardKey.keyV), meta: true, control: true),
        isFalse,
      );
      expect(
        shouldPaste(down(LogicalKeyboardKey.keyV),
            platform: TargetPlatform.linux, meta: true, control: true),
        isFalse,
      );
    });

    test('control+alt+V does not paste', () {
      expect(
        shouldPaste(down(LogicalKeyboardKey.keyV),
            platform: TargetPlatform.linux, control: true, alt: true),
        isFalse,
      );
    });

    test('a bare V does not paste', () {
      expect(shouldPaste(down(LogicalKeyboardKey.keyV)), isFalse);
    });

    test('meta with another character does not paste', () {
      // Cmd+C and Cmd+A must stay with the transcript's selection.
      expect(shouldPaste(down(LogicalKeyboardKey.keyC), meta: true), isFalse);
      expect(shouldPaste(down(LogicalKeyboardKey.keyA), meta: true), isFalse);
    });

    test('a key-up event does not paste', () {
      expect(
        shouldPaste(
          KeyUpEvent(
            physicalKey: PhysicalKeyboardKey.keyV,
            logicalKey: LogicalKeyboardKey.keyV,
            timeStamp: Duration.zero,
          ),
          meta: true,
        ),
        isFalse,
      );
    });

    test('a repeat claims no chord of its own', () {
      // Every repeat while the chord is held would otherwise start a clipboard
      // read of its own and pour the same text in again.
      expect(shouldPaste(repeat(LogicalKeyboardKey.keyV), meta: true), isFalse);
    });

    test('a repeat counts for a caller that asks for repeats', () {
      // Retiring a read in flight has to answer the same repeats the focused
      // field's own binding does, which is a broader set than this claims.
      expect(
        shouldPaste(
          repeat(LogicalKeyboardKey.keyV),
          meta: true,
          includeRepeats: true,
        ),
        isTrue,
      );
    });
  });

  group('insertPastedText', () {
    test('appends when the composer has never held a selection', () {
      // Where a TextEditingValue starts before anything places a caret in it.
      const value = TextEditingValue(
        text: 'draft',
        selection: TextSelection.collapsed(offset: -1),
      );

      final pasted = insertPastedText(value, ' pasted');

      expect(pasted.text, 'draft pasted');
      expect(pasted.selection, const TextSelection.collapsed(offset: 12));
    });

    test('appends when the selection outruns the text', () {
      // The offsets are non-negative, so the selection reads as valid, but
      // replaceRange would throw on them.
      const value = TextEditingValue(
        text: 'short',
        selection: TextSelection(baseOffset: 0, extentOffset: 99),
      );

      final pasted = insertPastedText(value, '!');

      expect(pasted.text, 'short!');
      expect(pasted.selection, const TextSelection.collapsed(offset: 6));
    });

    test('inserts at the caret', () {
      const value = TextEditingValue(
        text: 'ac',
        selection: TextSelection.collapsed(offset: 1),
      );

      final pasted = insertPastedText(value, 'b');

      expect(pasted.text, 'abc');
      expect(pasted.selection, const TextSelection.collapsed(offset: 2));
    });
  });

  late FakeSoliplexApi api;
  late ServerEntry entry;
  late AgentRuntimeManager runtimeManager;
  late RunRegistry registry;
  late Signal<Map<String, ServerEntry>> servers;
  late UploadTrackerRegistry uploadRegistry;
  late FileDownloadsRegistry downloadRegistry;

  /// What each download saved, by file name.
  late Map<String, Uint8List> savedBytes;
  late FileSortPreference fileSort;
  late StoredFlag threadSidebarHidden;

  setUp(() {
    api = FakeSoliplexApi();
    // The room rail lists the server's rooms; give it something to load so it
    // doesn't sit in its error state during room-screen tests.
    api.nextRooms = [
      Room(id: 'room-1', name: 'Test Room'),
    ];
    api.nextThreads = [
      ThreadInfo(
        id: 'thread-1',
        roomId: 'room-1',
        name: 'Test thread',
        createdAt: DateTime(2026, 3, 1),
      ),
    ];
    api.nextThreadHistory = ThreadHistory(messages: const []);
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
    savedBytes = {};
    downloadRegistry = FileDownloadsRegistry(
      servers: servers,
      saveFile: ({required String fileName, required Uint8List bytes}) async {
        savedBytes[fileName] = bytes;
        return '/tmp/$fileName';
      },
      isWeb: false,
    );
    fileSort = FileSortPreference();
    threadSidebarHidden = testStoredFlag();
  });

  tearDown(() async {
    await runtimeManager.dispose();
    registry.dispose();
    uploadRegistry.dispose();
    downloadRegistry.dispose();
    servers.dispose();
  });

  testWidgets('wide layout shows thread sidebar', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Test thread'), findsOneWidget);
  });

  testWidgets('the header keeps a server name that looks like a URL',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // The scheme is stripped from an address, never from a name the operator
    // chose — running the regex over displayName would mangle this one.
    final named = createTestServerEntry(name: 'https://prod (legacy)');

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: named,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('https://prod (legacy)'), findsOneWidget);
  });

  Future<void> openThread(
    WidgetTester tester, {
    String? threadId = 'thread-1',
    double width = 1200,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(ProviderScope(
        overrides: [
          messageExpansionsProvider.overrideWithValue(MessageExpansions()),
        ],
        child: MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: entry,
            roomId: 'room-1',
            threadId: threadId,
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        )));
    await tester.pumpAndSettle();
  }

  group('a thread that lacks its latest run', () {
    const notice =
        "Couldn't load the latest messages. Retry to continue this thread.";
    bool composerEnabled(WidgetTester tester) =>
        tester.widget<ChatInput>(find.byType(ChatInput)).enabled;

    setUp(() => api.nextThreadRuns = threadWithFinishedRun(lacking: true));

    testWidgets('shuts the composer until a retry reads the run',
        (tester) async {
      await openThread(tester);
      expect(find.text('Hello'), findsOneWidget);
      expect(find.text(notice), findsOneWidget);
      expect(composerEnabled(tester), isFalse);

      api.nextThreadRuns = threadWithFinishedRun(lacking: false);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text(notice), findsNothing);
      expect(composerEnabled(tester), isTrue);
    });

    testWidgets('is one opened again whose load failed', (tester) async {
      runtimeManager.getRuntime(entry.connection).ensureThreadState(
        (
          serverId: entry.connection.serverId,
          roomId: 'room-1',
          threadId: 'thread-1',
        ),
      ).load(threadWithFinishedRun(lacking: false), observer: null);
      api.nextThreadHistoryError =
          const NetworkException(message: 'Connection failed');

      await openThread(tester);

      expect(find.text('Hi there'), findsOneWidget);
      expect(find.text(notice), findsOneWidget);
      expect(composerEnabled(tester), isFalse);
    });

    testWidgets('takes a message when the backend failed the load',
        (tester) async {
      runtimeManager.getRuntime(entry.connection).ensureThreadState(
        (
          serverId: entry.connection.serverId,
          roomId: 'room-1',
          threadId: 'thread-1',
        ),
      ).load(threadWithFinishedRun(lacking: false), observer: null);
      api.nextThreadHistoryError =
          const ApiException(message: 'HTTP 500', statusCode: 500);

      await openThread(tester);

      expect(find.text("Couldn't load the latest messages."), findsOneWidget);
      expect(find.text('HTTP 500'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(composerEnabled(tester), isTrue);
    });

    testWidgets(
        'says why, and offers no retry, when a retry cannot load the thread',
        (tester) async {
      runtimeManager.getRuntime(entry.connection).ensureThreadState(
        (
          serverId: entry.connection.serverId,
          roomId: 'room-1',
          threadId: 'thread-1',
        ),
      ).load(threadWithFinishedRun(lacking: false), observer: null);
      api.nextThreadHistoryError =
          const NotFoundException(message: 'No such room');

      await openThread(tester);

      expect(find.text('Hi there'), findsOneWidget);
      expect(find.text("Couldn't load the latest messages."), findsOneWidget);
      expect(find.text('No such room'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(composerEnabled(tester), isTrue);
    });

    testWidgets('marks what the load adds to the messages held as new',
        (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      entry = createTestServerEntry(api: api, auth: authWithIdentity());
      await ThreadAnchorStorage.saveRoom(
        serverId: entry.serverId,
        userId: testUserIdentity,
        roomId: 'room-1',
        anchors: const {'thread-1': 'a-1'},
      );
      final held = threadWithFinishedRun(lacking: false);
      runtimeManager.getRuntime(entry.connection).ensureThreadState(
        (
          serverId: entry.connection.serverId,
          roomId: 'room-1',
          threadId: 'thread-1',
        ),
      ).load(held, observer: null);
      api.nextThreadRuns = RunStore('thread-1', records: [
        ...held.records,
        ...threadWithRunInProgress(
          runId: 'run-2',
          question: UserMessage(id: 'u-2', content: 'From elsewhere'),
        ).records,
      ]);
      api.threadRunsGate = Completer<void>();

      await openThread(tester);
      expect(find.text('Hi there'), findsOneWidget);
      expect(find.text('From elsewhere'), findsNothing);

      api.threadRunsGate!.complete();
      await tester.pumpAndSettle();

      expect(find.text('From elsewhere'), findsOneWidget);
      expect(find.byType(UnreadDivider), findsOneWidget);
    });

    testWidgets(
        'marks what a retry adds as new after the backend failed the load',
        (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      entry = createTestServerEntry(api: api, auth: authWithIdentity());
      await ThreadAnchorStorage.saveRoom(
        serverId: entry.serverId,
        userId: testUserIdentity,
        roomId: 'room-1',
        anchors: const {'thread-1': 'a-1'},
      );
      final held = threadWithFinishedRun(lacking: false);
      runtimeManager.getRuntime(entry.connection).ensureThreadState(
        (
          serverId: entry.connection.serverId,
          roomId: 'room-1',
          threadId: 'thread-1',
        ),
      ).load(held, observer: null);
      api.nextThreadRuns = RunStore('thread-1', records: [
        ...held.records,
        ...threadWithRunInProgress(
          runId: 'run-2',
          question: UserMessage(id: 'u-2', content: 'From elsewhere'),
        ).records,
      ]);
      api.nextThreadHistoryError =
          const ApiException(message: 'HTTP 500', statusCode: 500);

      await openThread(tester);
      expect(find.text('Hi there'), findsOneWidget);
      expect(find.text('From elsewhere'), findsNothing);

      api.nextThreadHistoryError = null;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(find.text('From elsewhere'), findsOneWidget);
      expect(find.byType(UnreadDivider), findsOneWidget);
    });

    /// Opens a thread read to its end before, whose load the backend fails.
    Future<void> openReadThreadFailing(
      WidgetTester tester,
      FakeAgUiStreamClient stream,
    ) async {
      SharedPreferences.setMockInitialValues(const {});
      entry = createTestServerEntry(
        api: api,
        auth: authWithIdentity(),
        agUiStreamClient: stream,
      );
      await ThreadAnchorStorage.saveRoom(
        serverId: entry.serverId,
        userId: testUserIdentity,
        roomId: 'room-1',
        anchors: const {'thread-1': 'a-1'},
      );
      runtimeManager.getRuntime(entry.connection).ensureThreadState(
        (
          serverId: entry.connection.serverId,
          roomId: 'room-1',
          threadId: 'thread-1',
        ),
      ).load(threadWithFinishedRun(lacking: false), observer: null);
      api.nextThreadHistoryError =
          const ApiException(message: 'HTTP 500', statusCode: 500);
      await openThread(tester);
      expect(find.text('Retry'), findsOneWidget);
    }

    testWidgets('does not mark a message sent instead of a retry as new',
        (tester) async {
      final stream = _HeldAgUiStreamClient();
      addTearDown(stream.events.close);
      await openReadThreadFailing(tester, stream);
      api.nextCreateRun = RunInfo(
        id: 'run-2',
        threadId: 'thread-1',
        createdAt: DateTime.utc(2026),
      );

      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        'A question',
      );
      await tester.pump();
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(stream.inputs, hasLength(1));
      expect(find.text('A question'), findsOneWidget);
      expect(find.byType(UnreadDivider), findsNothing);
    });

    testWidgets('marks a run that a retry finds going, and follows, as new',
        (tester) async {
      final stream = FollowableAgUiStreamClient();
      addTearDown(stream.followed.close);
      await openReadThreadFailing(tester, stream);

      api
        ..nextThreadHistoryError = null
        ..nextThreadRuns = RunStore('thread-1', records: [
          ...threadWithFinishedRun(lacking: false).records,
          ...threadWithRunInProgress(
            runId: 'run-2',
            question: UserMessage(id: 'u-2', content: 'From elsewhere'),
          ).records,
        ]);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(stream.followed.hasListener, isTrue);
      expect(find.text('From elsewhere'), findsOneWidget);
      expect(find.byType(UnreadDivider), findsOneWidget);
    });

    testWidgets('takes no suggestion until a retry loads it', (tester) async {
      api.nextRoom = const Room(
        id: 'room-1',
        name: 'General',
        suggestions: ['Ask me anything'],
      );
      final unwritten = RunStore('thread-1', records: [
        RunRecord(
          runId: 'run-1',
          parentRunId: null,
          input: const [],
          state: const {},
          events: const [],
          created: DateTime.utc(2026),
          finished: false,
        ),
      ]);
      runtimeManager.getRuntime(entry.connection).ensureThreadState(
        (
          serverId: entry.connection.serverId,
          roomId: 'room-1',
          threadId: 'thread-1',
        ),
      ).load(unwritten, observer: null);
      api.nextThreadHistoryError =
          const NetworkException(message: 'Connection failed');
      VoidCallback? onTap() => tester
          .widget<InkWell>(find.ancestor(
            of: find.text('Ask me anything'),
            matching: find.byType(InkWell),
          ))
          .onTap;

      await openThread(tester);
      expect(find.text(notice), findsOneWidget);
      expect(onTap(), isNull);

      api
        ..nextThreadHistoryError = null
        ..nextThreadRuns = unwritten;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(onTap(), isNotNull);
    });

    testWidgets('offers the retry again when one fails', (tester) async {
      await openThread(tester);

      api.nextThreadHistoryError =
          const NetworkException(message: 'Connection failed');
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text(notice), findsOneWidget);
      expect(composerEnabled(tester), isFalse);

      api
        ..nextThreadHistoryError = null
        ..nextThreadRuns = threadWithFinishedRun(lacking: false);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(composerEnabled(tester), isTrue);
    });
  });

  group('thread sidebar toggle', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(const {});
    });

    ScrollableState timeline(WidgetTester tester) =>
        tester.state<ScrollableState>(
          find
              .descendant(
                of: find.byType(MessageTimeline),
                matching: find.byType(Scrollable),
              )
              .first,
        );

    testWidgets(
        'hiding and showing keeps the composer mounted and the timeline '
        'where it was scrolled', (tester) async {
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
      // Wide enough that the chat column is capped either way, so the
      // timeline's text does not reflow and its offset can be compared exactly.
      await openThread(tester, width: 1600);

      final scrollable = timeline(tester);
      final start = scrollable.position.pixels;
      final target = scrollable.position.maxScrollExtent / 2;
      expect(target, isNot(start), reason: 'the scroll must be observable');
      scrollable.position.jumpTo(target);
      await tester.pump();
      // The composer's draft lives in the screen's state and would outlive a
      // remount, so the composer's own element is what shows it was kept.
      final composerElement = tester.element(find.byType(ChatInput));

      void expectChatKept() {
        expect(tester.element(find.byType(ChatInput)), same(composerElement));
        expect(timeline(tester).position.pixels, target);
      }

      await tester.tap(find.byTooltip('Hide threads'));
      await tester.pumpAndSettle();

      expect(find.byType(ThreadSidebar), findsNothing);
      expectChatKept();

      await tester.tap(find.byTooltip('Show threads'));
      await tester.pumpAndSettle();

      expect(find.byType(ThreadSidebar), findsOneWidget);
      expectChatKept();
    });

    testWidgets('hiding is remembered across a restart', (tester) async {
      await openThread(tester);

      await tester.tap(find.byTooltip('Hide threads'));
      await tester.pumpAndSettle();

      final restarted = testStoredFlag();
      await restarted.load();
      expect(restarted.isOn.value, isTrue);
    });

    testWidgets(
        'narrow layout has no toggle, and its drawer lists threads even when '
        'hiding was stored', (tester) async {
      await threadSidebarHidden.set(true);
      await openThread(tester, width: 500);

      expect(find.byTooltip('Hide threads'), findsNothing);
      expect(find.byTooltip('Show threads'), findsNothing);

      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();

      expect(find.byType(ThreadSidebar), findsOneWidget);
      expect(find.text('Test thread'), findsOneWidget);
    });

    testWidgets('the rail still shows another thread is unread while hidden',
        (tester) async {
      final activity = DateTime.utc(2026, 6, 1, 10, 0, 30);
      // thread-1 is open and read; thread-2 has fresh activity and no marker.
      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 5, 1),
        ),
        ThreadInfo(
          id: 'thread-2',
          roomId: 'room-1',
          name: 'Second thread',
          createdAt: DateTime(2026, 3, 1),
          lastActivity: activity,
        ),
      ];
      api.roomsStats = {'room-1': RoomStats(lastActivity: activity)};
      await threadSidebarHidden.set(true);

      await withClock(Clock(() => DateTime.utc(2026, 6, 1, 11)), () async {
        await openThread(tester);
      });

      expect(find.text('Second thread'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(RoomRail),
          matching: find.byType(UnreadDot),
        ),
        findsOneWidget,
      );
    });
  });

  const banner = 'of the model\'s context';
  const messageBanner = 'This message may not fit in the remaining context.';
  const totalBanner = 'This message brings the conversation to';

  /// The window rides on the room; the measurement on the thread's
  /// history. Neither is fetched on its own.
  void measure({required int? window, required int tokens}) {
    api.nextRoom = Room(
      id: 'room-1',
      name: 'General',
      agent: DefaultRoomAgent(
        id: 'room-room-1',
        providerType: 'ollama',
        contextWindow: window,
      ),
    );
    api.nextThreadHistory = ThreadHistory(
      messages: const [],
      latestMeasurement: MeasuredRun(
        usage: RunUsage(
          runId: 'run-1',
          finalInputTokens: tokens,
        ),
        coveredMessages: 0,
      ),
    );
  }

  group('the context warning banner', () {
    testWidgets('stays away while there is room', (tester) async {
      measure(window: 32768, tokens: 1000);

      await openThread(tester);

      expect(find.textContaining(banner), findsNothing);
    });

    testWidgets('appears once a small window passes 80%', (tester) async {
      measure(window: 32768, tokens: 27000);

      await openThread(tester);

      expect(
          find.text('This conversation is using 82% of the model\'s context. '
              'Starting a new thread keeps answers complete.'),
          findsOneWidget);
    });

    testWidgets('names its dismiss to a screen reader', (tester) async {
      measure(window: 32768, tokens: 27000);

      await openThread(tester);

      expect(find.byTooltip('Dismiss'), findsOneWidget);
    });

    testWidgets("a reconnect banner names its dismiss to a screen reader",
        (tester) async {
      final stream = _ReconnectingAgUiStreamClient();
      addTearDown(stream.events.close);
      entry = createTestServerEntry(api: api, agUiStreamClient: stream);
      measure(window: 32768, tokens: 1000);
      api.nextCreateRun = RunInfo(
        id: 'run-2',
        threadId: 'thread-1',
        createdAt: DateTime(2026, 3, 1, 0, 2),
      );
      await openThread(tester);

      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        'A question',
      );
      await tester.pump();
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Reconnecting… (attempt 1)'), findsOneWidget);
      expect(find.byTooltip('Dismiss'), findsOneWidget);
    });

    testWidgets('never reads 100% before the window is exceeded',
        (tester) async {
      measure(window: 16384, tokens: 16310);

      await openThread(tester);

      expect(
          find.text('This conversation is using 99% of the model\'s context. '
              'Starting a new thread keeps answers complete.'),
          findsOneWidget);
    });

    testWidgets('reads the run a restored thread already finished',
        (tester) async {
      // Re-entering a thread that ran this session restores it from the
      // registry. The history fetch still runs, but its measurement covers
      // fewer messages than the restored run's, so the ended run's count is
      // the one read.
      measure(window: 32768, tokens: 1);
      List<DecodeOutcome> replied(String runId) => [
            for (final event in [
              RunStartedEvent(threadId: 'thread-1', runId: runId),
              TextMessageStartEvent(messageId: 'a-$runId'),
              TextMessageContentEvent(messageId: 'a-$runId', delta: 'Reply'),
              TextMessageEndEvent(messageId: 'a-$runId'),
              RunFinishedEvent(threadId: 'thread-1', runId: runId),
            ])
              DecodedEvent(event, const {}),
          ];
      api.nextThreadRuns = RunStore(
        'thread-1',
        listing: ThreadListing(
          documentFilter: null,
          databaseSources: null,
          scopeWarnings: const {},
          latestUsage: RunUsage(runId: 'run-1', finalInputTokens: 1),
          unusedInitialRunId: null,
        ),
        records: [
          RunRecord(
            runId: 'run-1',
            parentRunId: null,
            input: const [],
            state: const {},
            events: replied('run-1'),
            created: DateTime.utc(2026),
            finished: true,
          ),
        ],
      );
      api.nextRunUsage = RunUsage(
        runId: 'run-restored',
        finalInputTokens: 27000,
      );
      final key = (
        serverId: entry.serverId,
        roomId: 'room-1',
        threadId: 'thread-1',
      );
      final question =
          UserMessage(id: 'u-restored', content: 'the restored question');
      final runs = runtimeManager
          .getRuntime(entry.connection)
          .ensureThreadState(key)
          .runs
        ..open(
          runId: 'run-restored',
          parentRunId: null,
          messages: [question],
          state: const {},
        );
      for (final outcome in replied('run-restored')) {
        runs.add('run-restored', outcome);
      }
      runs.setLocalStatus('run-restored', null);
      final session = ManualAgentSession(key);
      registry.register(key, session);
      session.completeAsCompleted(
        runId: 'run-restored',
        conversation: Conversation.empty(threadId: 'thread-1'),
      );
      await tester.pump();

      await openThread(tester);

      expect(find.textContaining(banner), findsOneWidget);
      expect(api.runUsageRequests, ['run-restored']);
    });

    testWidgets('can be dismissed', (tester) async {
      measure(window: 32768, tokens: 27000);
      await openThread(tester);
      expect(find.textContaining(banner), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find
              .ancestor(
                of: find.textContaining(banner),
                matching: find.byType(Row),
              )
              .first,
          matching: find.byIcon(Icons.close),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining(banner), findsNothing);
    });

    testWidgets('appearing leaves a pinned question where it is',
        (tester) async {
      // The run's usage carries the reading past 80% only once it ends,
      // after its question is pinned at the top above a long reply.
      final stream = _ScriptedAgUiStreamClient();
      addTearDown(stream.events.close);
      entry = createTestServerEntry(api: api, agUiStreamClient: stream);
      measure(window: 32768, tokens: 1000);
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage(
            id: 'u-1',
            user: ChatUser.user,
            createdAt: DateTime(2026, 3, 1),
            text: 'First question',
          ),
          TextMessage(
            id: 'a-1',
            user: ChatUser.assistant,
            createdAt: DateTime(2026, 3, 1, 0, 1),
            text: 'First answer',
          ),
        ],
        latestMeasurement: MeasuredRun(
          usage: RunUsage(runId: 'run-1', finalInputTokens: 1000),
          coveredMessages: 2,
        ),
      );
      api.nextCreateRun = RunInfo(
        id: 'run-2',
        threadId: 'thread-1',
        createdAt: DateTime(2026, 3, 1, 0, 2),
      );
      api.nextRunUsage = RunUsage(runId: 'run-2', finalInputTokens: 27000);
      await openThread(tester);

      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        'The pinned question',
      );
      await tester.pump();
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      stream.events
        ..add(RunStartedEvent(threadId: 'thread-1', runId: 'run-2'))
        ..add(const TextMessageStartEvent(messageId: 'a-2'))
        ..add(
          TextMessageContentEvent(
            messageId: 'a-2',
            delta: 'A long reply. ' * 400,
          ),
        )
        ..add(const TextMessageEndEvent(messageId: 'a-2'));
      // A running reply animates and never settles; this outlasts the
      // pin's scroll.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }

      final question = find.text('The pinned question');
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(MessageTimeline),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      final pinnedPixels = position.pixels;
      final pinnedTop = tester.getTopLeft(question).dy;
      expect(find.textContaining(banner), findsNothing);
      expect(
        position.maxScrollExtent - pinnedPixels,
        greaterThan(100),
        reason: 'the reply runs on below the fold under the pinned question',
      );

      stream.events
          .add(const RunFinishedEvent(threadId: 'thread-1', runId: 'run-2'));
      await tester.pumpAndSettle();

      expect(find.textContaining(banner), findsOneWidget);
      expect(position.pixels, pinnedPixels);
      expect(tester.getTopLeft(question).dy, pinnedTop);
    });

    testWidgets('hides when the draft that raised it is cleared',
        (tester) async {
      // 20000 of 32768 is 61%; the draft pushes it past 80%.
      measure(window: 32768, tokens: 20000);
      await openThread(tester);
      final composer = find.descendant(
        of: find.byType(ChatInput),
        matching: find.byType(TextField),
      );

      await tester.enterText(composer, 'pad ' * 9000);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining(totalBanner), findsOneWidget);
      expect(find.textContaining('This conversation'), findsNothing);

      await tester.enterText(composer, '');
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.textContaining(totalBanner), findsNothing);
    });

    testWidgets('names the conversation when it is full without the draft',
        (tester) async {
      // 27000 of 32768 is 82% before anything is typed.
      measure(window: 32768, tokens: 27000);
      await openThread(tester);

      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        'pad ' * 600,
      );
      await tester.pump(const Duration(milliseconds: 400));

      expect(
          find.text('This conversation is using 82% of the model\'s context. '
              'Starting a new thread keeps answers complete.'),
          findsOneWidget);
      expect(find.textContaining(messageBanner), findsNothing);
    });

    testWidgets('names the message when its draft fills the window',
        (tester) async {
      // 27000 of 32768 is 82%; the draft carries it over the window.
      measure(window: 32768, tokens: 27000);
      await openThread(tester);

      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        'pad ' * 9000,
      );
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text(messageBanner), findsOneWidget);
      expect(find.textContaining(banner), findsNothing);
    });

    testWidgets(
        'gives the total share when its draft brings it near the window',
        (tester) async {
      // 20000 of 32768 is 61%; the draft carries the total past 80% and
      // short of the window, so the request fits.
      measure(window: 32768, tokens: 20000);
      await openThread(tester);

      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        'pad ' * 7000,
      );
      await tester.pump(const Duration(milliseconds: 400));

      final total = tester
          .widget<ContextGauge>(find.byType(ContextGauge))
          .usage
          .fractionUsed!;
      expect(total, inInclusiveRange(0.8, 0.99));
      expect(
          find.text('This message brings the conversation to '
              '~${(total * 100).round()}% of the model\'s context.'),
          findsOneWidget);
      expect(find.text(messageBanner), findsNothing);
    });

    testWidgets(
        'says the conversation exceeds the window when it alone is over',
        (tester) async {
      measure(window: 32768, tokens: 40000);

      await openThread(tester);

      expect(
          find.text('This conversation exceeds the model\'s context. '
              'Starting a new thread keeps answers complete.'),
          findsOneWidget);
    });

    testWidgets('marks a conversation share that is partly estimated',
        (tester) async {
      // The measurement covers none of the transcript, so its one message
      // is estimated on top of it.
      measure(window: 32768, tokens: 27000);
      api.nextThreadHistory = ThreadHistory(
        messages: const [],
        transcript: appendUserMessage(
          Conversation.empty(threadId: 'thread-1'),
          TextMessage.create(
            id: 'u-1',
            user: ChatUser.user,
            text: 'A question the measurement does not cover',
          ),
        ).transcript,
        latestMeasurement: MeasuredRun(
          usage: RunUsage(runId: 'run-1', finalInputTokens: 27000),
          coveredMessages: 0,
        ),
      );

      await openThread(tester);

      expect(
          find.text('This conversation is using ~82% of the model\'s context. '
              'Starting a new thread keeps answers complete.'),
          findsOneWidget);
    });

    testWidgets('warns about a draft in a thread switched to directly',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      api.nextThreads = [
        for (final id in ['thread-a', 'thread-b'])
          ThreadInfo(
            id: id,
            roomId: 'room-1',
            name: id,
            createdAt: DateTime(2026, 3, 1),
          ),
      ];
      measure(window: 32768, tokens: 1000);
      final router = _roomModuleRouter(
        entry: entry,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        threadId: 'thread-a',
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      expect(find.textContaining(banner), findsNothing);

      measure(window: 32768, tokens: 20000);
      router.go('/room/${entry.alias}/room-1/thread/thread-b');
      await tester.pumpAndSettle();
      expect(find.textContaining(totalBanner), findsNothing);

      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        'pad ' * 9000,
      );
      await tester.pump(const Duration(milliseconds: 400));

      expect(
        tester
            .widget<ContextGauge>(find.byType(ContextGauge))
            .usage
            .draftTokens,
        greaterThan(0),
        reason: 'the reading has the draft',
      );
      expect(find.textContaining(totalBanner), findsOneWidget);
    });
  });

  group('the context gauge', () {
    testWidgets('counts a message sent inside the debounce once',
        (tester) async {
      measure(window: 32768, tokens: 20000);
      final gate = api.createRunGate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      await openThread(tester);
      const message = 'a message sent before the draft estimate settles';

      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        message,
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final usage =
          tester.widget<ContextGauge>(find.byType(ContextGauge)).usage;
      expect(usage.draftTokens, 0);
      expect(usage.estimatedTokens, estimateDraftTokens(message));
    });

    testWidgets('counts an image in the composer', (tester) async {
      measure(window: 32768, tokens: 1000);
      await openThread(tester);

      tester
          .widget<ChatInput>(find.byType(ChatInput))
          .controller!
          .insertImagesAtCaret([
        ImagePart(bytes: onePixelPng, mimeType: 'image/png'),
      ]);
      await tester.pump(const Duration(milliseconds: 400));

      expect(
        tester
            .widget<ContextGauge>(find.byType(ContextGauge))
            .usage
            .draftTokens,
        greaterThan(2000),
      );
    });

    testWidgets('leaves a thread switched to without the draft typed elsewhere',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      api.nextThreads = [
        for (final id in ['thread-a', 'thread-b'])
          ThreadInfo(
            id: id,
            roomId: 'room-1',
            name: id,
            createdAt: DateTime(2026, 3, 1),
          ),
      ];
      measure(window: 32768, tokens: 1000);
      final router = _roomModuleRouter(
        entry: entry,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        threadId: 'thread-a',
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        'pad ' * 600,
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        tester
            .widget<ContextGauge>(find.byType(ContextGauge))
            .usage
            .draftTokens,
        greaterThan(0),
        reason: 'the draft registers in thread A',
      );

      router.go('/room/${entry.alias}/room-1/thread/thread-b');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 400));

      expect(
        tester
            .widget<ContextGauge>(find.byType(ContextGauge))
            .usage
            .draftTokens,
        0,
      );
      expect(
        tester.widget<ChatInput>(find.byType(ChatInput)).controller!.text,
        isEmpty,
        reason: 'the gauge and the composer agree that thread B has no draft',
      );
    });

    testWidgets('is not shown by the welcome composer', (tester) async {
      api.nextThreads = const [];

      await openThread(tester, threadId: null);

      expect(find.byType(ChatInput), findsOneWidget);
      expect(find.byType(ContextGauge), findsNothing);
    });

    testWidgets('fits the composer at the narrowest width with its buttons',
        (tester) async {
      api.nextRoom = Room(
        id: 'room-1',
        name: 'General',
        acceptsThreadUploads: true,
        agent: const DefaultRoomAgent(
          id: 'room-room-1',
          providerType: 'ollama',
          contextWindow: 32768,
        ),
      );
      api.nextDocuments = const [RagDocument(id: '1', title: 'Report.pdf')];
      api.nextThreadHistory = ThreadHistory(
        messages: const [],
        latestMeasurement: MeasuredRun(
          usage: RunUsage(runId: 'run-1', finalInputTokens: 27000),
          coveredMessages: 0,
        ),
      );
      tester.view.physicalSize = Size(SoliplexBreakpoints.mobile, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: 'thread-1',
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          enableDocumentFilter: true,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(ContextGauge), findsOneWidget);
      expect(find.byTooltip('More actions'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('follows the thread view after leaving the room and returning',
        (tester) async {
      // A room showing no thread keeps the screen from rebuilding the
      // reading, so returning must not reuse the one bound to the disposed
      // view. A fresh view must read the fresh history.
      measure(window: 32768, tokens: 1000);
      api.nextThreads = const [];
      await openThread(tester);

      Future<void> show({required String roomId, String? threadId}) async {
        await tester.pumpWidget(MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: entry,
            roomId: roomId,
            threadId: threadId,
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ));
        await tester.pumpAndSettle();
      }

      await show(roomId: 'room-2');
      measure(window: 32768, tokens: 27000);
      await show(roomId: 'room-1', threadId: 'thread-1');

      expect(
        tester.widget<ContextGauge>(find.byType(ContextGauge)).usage.tokens,
        27000,
      );
    });

    testWidgets(
        'selecting the first thread under a pushed page leaves one room '
        'screen', (tester) async {
      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First',
          createdAt: DateTime(2026, 3, 1),
        ),
      ];
      api.threadsGate = Completer<void>();
      final router = _roomModuleRouter(
        entry: entry,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pump();
      unawaited(router.push('/away'));
      await tester.pumpAndSettle();

      api.threadsGate!.complete();
      await tester.pumpAndSettle();

      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        '/room/${entry.alias}/room-1/thread/thread-1',
      );
      expect(find.byType(RoomScreen, skipOffstage: false), findsOneWidget);
    });

    testWidgets(
        'selecting the first thread replaces the browser history entry of the '
        'room', (tester) async {
      final reports = <Map<Object?, Object?>>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.navigation,
        (call) async {
          if (call.method == 'routeInformationUpdated') {
            reports.add(call.arguments as Map<Object?, Object?>);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.navigation, null),
      );
      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First',
          createdAt: DateTime(2026, 3, 1),
        ),
      ];
      api.threadsGate = Completer<void>();
      final router = _roomModuleRouter(
        entry: entry,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pump();

      api.threadsGate!.complete();
      await tester.pumpAndSettle();

      final report = reports.last;
      expect(
        report['uri'],
        '/room/${entry.alias}/room-1/thread/thread-1',
      );
      expect(report['replace'], isTrue);
    });

    testWidgets('follows the draft in a thread selected after the room opens',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      measure(window: 32768, tokens: 20000);

      final router = _roomModuleRouter(
        entry: entry,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();

      ContextUsage reading() =>
          tester.widget<ContextGauge>(find.byType(ContextGauge)).usage;
      expect(reading().tokens, 20000, reason: 'the first thread is shown');

      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        'a draft the ring has to count',
      );
      await tester.pump(const Duration(milliseconds: 400));

      expect(reading().draftTokens, greaterThan(0));
      expect(reading().isExact, isFalse);
    });
  });

  testWidgets('narrow layout shows AppBar', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pump();

    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byIcon(Icons.menu), findsOneWidget);
    expect(
      find.byTooltip(
        MaterialLocalizations.of(tester.element(find.byType(AppBar)))
            .openAppDrawerTooltip,
      ),
      findsOneWidget,
    );
  });

  group('a pick that outlives the screen', () {
    /// Opens a thread's upload picker and leaves the screen while the picker
    /// is still open, returning the picker so the test can answer it.
    Future<HeldFilePicker> leaveDuringPick(
      WidgetTester tester,
      _RecordingSink sink,
    ) async {
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      final picker = HeldFilePicker();
      final platformPicker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = picker;
      addTearDown(() => FilePickerPlatform.instance = platformPicker);
      api.nextRoom = const Room(
        id: 'room-1',
        name: 'General',
        acceptsThreadUploads: true,
      );
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: 'thread-1',
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Upload to thread'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Files…'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      return picker;
    }

    testWidgets('records a picker that failed after the screen closed',
        (tester) async {
      final sink = _RecordingSink('soliplex_frontend.room_screen');
      final picker = await leaveDuringPick(tester, sink);

      final cause = Exception('picker failed late');
      picker.answer.completeError(cause);
      await tester.pump();

      final failed =
          sink.records.singleWhere((r) => r.message == 'Pick failed');
      expect(failed.level, LogLevel.error);
      expect(failed.error, same(cause));
    });

    testWidgets('records a file that failed after the screen closed',
        (tester) async {
      final sink = _RecordingSink('soliplex_frontend.room_screen');
      final picker = await leaveDuringPick(tester, sink);

      // No path: the native picker reports it as that file's failure.
      picker.answer.complete([FakePlatformFile(name: 'lost.txt', size: 1)]);
      await tester.pump();

      final failed = sink.records.singleWhere(
        (r) => r.message == 'Pick failed for lost.txt',
      );
      expect(failed.level, LogLevel.error);
      expect(failed.error, isA<StateError>());
    });
  });

  group('server label in header', () {
    testWidgets('shows the server name beside the room name', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(id: 'room-1', name: 'General');
      final namedEntry = createTestServerEntry(api: api, name: 'Prod API');

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: namedEntry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('General'), findsOneWidget);
      expect(find.text('Prod API'), findsOneWidget);
    });

    testWidgets('falls back to the server address when the server is unnamed',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(id: 'room-1', name: 'General');
      // The default `entry` carries no name, so the header shows its address.

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      // The `http(s)://` scheme is dropped in favour of a leading link glyph
      // (issue #485), so the address shows without its scheme.
      expect(find.text('test-server:8000'), findsOneWidget);
      expect(find.text('http://test-server:8000'), findsNothing);
      expect(find.byIcon(Icons.link), findsOneWidget);
    });

    testWidgets(
        'grows the toolbar so the title is not clipped at large '
        'text scale', (tester) async {
      tester.view.physicalSize = const Size(430, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // An OS text size past the point where the two-line title outgrows the
      // standard toolbar, which a fixed toolbar clips without warning.
      tester.platformDispatcher.textScaleFactorTestValue = 3.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      api.nextRoom = const Room(id: 'room-1', name: 'General');

      await tester.pumpWidget(MaterialApp(
        // The toolbar is sized from the app's own type scale; Material's
        // defaults are short enough that the title never outgrows the bar.
        theme: lowerBrandTheme(const BrandTheme.soliplex(), Brightness.light),
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      Rect inAppBar(Finder matching) => tester.getRect(
          find.descendant(of: find.byType(AppBar), matching: matching));

      // Both ends of the title stay inside the bar. The toolbar centres an
      // oversized title, so it spills top and bottom at once.
      final appBarRect = tester.getRect(find.byType(AppBar));
      expect(inAppBar(find.text('General')).top,
          greaterThanOrEqualTo(appBarRect.top));
      expect(inAppBar(find.byIcon(Icons.link)).bottom,
          lessThanOrEqualTo(appBarRect.bottom));
      expect(inAppBar(find.text('test-server:8000')).bottom,
          lessThanOrEqualTo(appBarRect.bottom));
    });

    testWidgets(
        'narrow AppBar fits the stacked room and server title without overflow',
        (tester) async {
      tester.view.physicalSize = const Size(500, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(id: 'room-1', name: 'General');
      final namedEntry = createTestServerEntry(api: api, name: 'Prod API');

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: namedEntry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      // The two-line title sits in the fixed-height AppBar toolbar; both lines
      // must fit without a RenderFlex overflow.
      expect(
        find.descendant(
            of: find.byType(AppBar), matching: find.text('General')),
        findsOneWidget,
      );
      expect(
        find.descendant(
            of: find.byType(AppBar), matching: find.text('Prod API')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('room header placement', () {
    Future<void> pumpRoom(
      WidgetTester tester, {
      required double width,
      ThemeData? theme,
    }) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
    }

    // The title assertions below count matches across the whole tree, which is
    // unambiguous only for a fixture like this one: the rail names its room
    // 'Test Room', and RoomWelcome prints the room name a second time for a
    // room carrying a welcome message, suggestions, or quizzes.
    testWidgets('narrow layout draws the room title once, in the AppBar',
        (tester) async {
      api.nextRoom = const Room(id: 'room-1', name: 'General');

      await pumpRoom(tester, width: 400);

      // One title in the whole tree — no in-page header repeating the AppBar's.
      expect(find.text('General'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byIcon(Icons.info_outline),
        ),
        findsOneWidget,
      );
    });

    testWidgets('wide layout draws the room title once, in the in-page header',
        (tester) async {
      api.nextRoom = const Room(id: 'room-1', name: 'General');

      await pumpRoom(tester, width: 1200);

      // No AppBar on wide, so the in-page header is the sole title and the
      // info action is in the body.
      expect(find.byType(AppBar), findsNothing);
      expect(find.text('General'), findsOneWidget);
      expect(find.byIcon(Icons.info_outline), findsOneWidget);
    });

    testWidgets(
        'narrow layout hoists the documents toggle into the AppBar, where it '
        'still opens the file panel', (tester) async {
      api.nextRoom = const Room(
        id: 'room-1',
        name: 'Attachable',
        acceptsRoomUploads: true,
        acceptsThreadUploads: true,
      );
      api.nextThreads = const [];
      api.nextRoomUploads = [
        FileUpload(
          filename: 'shared.pdf',
          url: Uri.parse('https://example.com/shared.pdf'),
        ),
      ];

      // The narrowest supported width, where the two-line title and both
      // actions compete for the toolbar.
      await pumpRoom(tester, width: 320);

      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byIcon(Icons.folder),
        ),
        findsOneWidget,
      );

      // The toggle sits in the AppBar while the panel it opens renders in the
      // body column, so the tap has to carry across subtrees.
      await tester.tap(find.byIcon(Icons.folder));
      await tester.pumpAndSettle();

      expect(find.text('shared.pdf'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    group('confidentiality marking', () {
      // A deployment that configures markings; a stock build configures none,
      // which is what every other test in this file runs on.
      ThemeData markedTheme() => ThemeData(
            extensions: [
              ClassificationTheme(
                defaultId: 'restricted',
                levels: const [
                  ClassificationLevel(
                    id: 'restricted',
                    label: 'RESTRICTED',
                    background: Color(0xFFEEDDDD),
                    foreground: Color(0xFF441111),
                  ),
                ],
              ),
            ],
          );

      testWidgets(
          'narrow layout carries it under the AppBar and under the '
          'composer', (tester) async {
        api.nextRoom = const Room(id: 'room-1', name: 'General');

        await pumpRoom(tester, width: 400, theme: markedTheme());

        // Banded below the toolbar, not inside it: the marking is chrome of
        // its own, never competing with the room name for the bar's width.
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('RESTRICTED'),
          ),
          findsNothing,
        );
        expect(find.text('RESTRICTED'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets('wide layout carries it under the in-page header',
          (tester) async {
        api.nextRoom = const Room(id: 'room-1', name: 'General');

        await pumpRoom(tester, width: 1200, theme: markedTheme());

        // No AppBar on wide; the band sits under the in-page header instead.
        expect(find.byType(AppBar), findsNothing);
        expect(find.text('RESTRICTED'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      // The marking gets a row of its own so the header's width stays with
      // identification. Mounted in the title instead, a twelve-character
      // label starved the room name to zero width and overflowed the row at
      // both layouts' worst widths — invisible at the 400px the tests above
      // run at, which is why these two widths are pinned.
      for (final (width, layout) in [
        (320.0, 'narrowest phone'),
        (600.0, 'tablet breakpoint, where the chat pane is at its narrowest'),
      ]) {
        testWidgets(
            'a long marking leaves the room name legible at $width '
            '($layout)', (tester) async {
          const name = 'Quarterly Budget Planning';
          api.nextRoom = const Room(id: 'room-1', name: name);

          await pumpRoom(
            tester,
            width: width,
            theme: ThemeData(
              extensions: [
                ClassificationTheme(
                  defaultId: 'confidential',
                  levels: const [
                    ClassificationLevel(
                      id: 'confidential',
                      label: 'CONFIDENTIAL',
                      background: Color(0xFFEEDDDD),
                      foreground: Color(0xFF441111),
                    ),
                  ],
                ),
              ],
            ),
          );

          expect(tester.takeException(), isNull);
          expect(find.text('CONFIDENTIAL'), findsOneWidget);
          // Legible, not merely present: a name squeezed to a few characters
          // identifies nothing.
          expect(tester.getSize(find.text(name)).width, greaterThan(100));
        });
      }

      testWidgets('an unconfigured deployment gets the disclaimer but no band',
          (tester) async {
        api.nextRoom = const Room(id: 'room-1', name: 'General');

        await pumpRoom(tester, width: 400);

        // The band is always mounted and collapses to nothing, so its size is
        // the assertion — `findsNothing` on it would pass for the wrong reason.
        expect(tester.getSize(find.byType(ChatClassificationBand)), Size.zero);
        // The disclaimer under the composer is not a marking and shares none
        // of the band's gating, so it stands on an unmarked deployment too.
        expect(
          find.text('Test App is AI and can make mistakes.'),
          findsOneWidget,
        );
      });
    });
  });

  testWidgets(
      'narrow layout: tapping drawer icon opens drawer with thread list',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byType(Drawer), findsNothing);

    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();

    expect(find.byType(Drawer), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(Drawer),
        matching: find.text('Test thread'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('narrow layout: drawer thread tile spinner appears and clears',
      (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();

    final key = (
      serverId: entry.serverId,
      roomId: 'room-1',
      threadId: 'thread-1',
    );
    final session = ManualAgentSession(key);
    registry.register(key, session);
    await tester.pump();

    final spinnerInDrawer = find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(CircularProgressIndicator),
    );
    expect(spinnerInDrawer, findsOneWidget);

    session.completeAsCancelled();
    await tester.pump();
    await tester.pump();

    expect(spinnerInDrawer, findsNothing);
  });

  testWidgets('wide layout: sidebar thread tile spinner appears and clears',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    final key = (
      serverId: entry.serverId,
      roomId: 'room-1',
      threadId: 'thread-1',
    );
    final session = ManualAgentSession(key);
    registry.register(key, session);
    await tester.pump();

    final spinnerInSidebar = find.descendant(
      of: find.byType(ThreadSidebar),
      matching: find.byType(CircularProgressIndicator),
    );
    expect(spinnerInSidebar, findsOneWidget);

    session.completeAsCancelled();
    await tester.pump();
    await tester.pump();

    expect(spinnerInSidebar, findsNothing);
  });

  testWidgets('a finished run elsewhere on the server refetches room activity',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();
    final before = api.getRoomsStatsCallCount;

    // A run finishes in another room on this server (a background reply). It
    // must refetch the activity batch so that room's rail dot lights even
    // though you've stayed in room-1.
    final key = (
      serverId: entry.serverId,
      roomId: 'room-2',
      threadId: 'thread-bg',
    );
    final session = ManualAgentSession(key);
    registry.register(key, session);
    session.completeAsCancelled();

    // The refetch is debounced; advance past the window.
    await tester.pump(const Duration(milliseconds: 350));

    expect(api.getRoomsStatsCallCount, before + 1);
  });

  testWidgets('shows RoomWelcome fallback when no thread selected',
      (tester) async {
    // No threads → auto-select never fires → no-thread content shown
    api.nextThreads = const [];
    api.nextRoom = Room(id: 'room-1', name: 'My Room');

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Select a thread'), findsOneWidget);
  });

  testWidgets('shows error banner after create thread failure', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    api.nextThreads = const [];
    api.nextCreateThreadError = Exception('network error');

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.error_outline), findsOneWidget);
  });

  testWidgets('auto-selects first thread when threadId is null',
      (tester) async {
    await tester.pumpWidget(_buildRouted(
      entry: entry,
      runtimeManager: runtimeManager,
      registry: registry,
      uploadRegistry: uploadRegistry,
      downloadRegistry: downloadRegistry,
      fileSort: fileSort,
      threadSidebarHidden: threadSidebarHidden,
    ));
    await tester.pumpAndSettle();

    // After auto-select, the thread name should be visible (loaded in sidebar
    // or message area)
    expect(find.text('Test thread'), findsWidgets);
  });

  testWidgets('shows loading indicator while threads are loading',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final blockingApi = _BlockingThreadsApi();
    blockingApi.nextRoom = Room(id: 'room-1', name: 'My Room');
    blockingApi.nextThreadHistory = ThreadHistory(messages: const []);
    final blockingEntry = createTestServerEntry(api: blockingApi);

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: blockingEntry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    blockingApi.completeThreads(const []);
  });

  testWidgets(
      'hides the files button when both room and thread scopes are empty',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    api.nextRoom = const Room(
      id: 'room-1',
      name: 'Attachable',
      acceptsRoomUploads: true,
      acceptsThreadUploads: true,
    );
    api.nextThreads = const [];
    // nextRoomUploads / nextThreadUploads default to empty → the files
    // button must not render when both scopes are Loaded([]).

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    // The files button appears only when a section has something to show;
    // its absence confirms the empty-scope case hides it.
    expect(find.byIcon(Icons.folder), findsNothing);
  });

  testWidgets(
      'expanded file panel omits the Thread section when thread scope is empty',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    api.nextRoom = const Room(
      id: 'room-1',
      name: 'Attachable',
      acceptsRoomUploads: true,
      acceptsThreadUploads: true,
    );
    api.nextThreads = const [];
    api.nextRoomUploads = [
      FileUpload(
        filename: 'shared.pdf',
        url: Uri.parse('https://example.com/shared.pdf'),
      ),
    ];

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    // Tap the documents button to expand the file panel.
    await tester.tap(find.byIcon(Icons.folder));
    await tester.pumpAndSettle();

    expect(find.text('ROOM'), findsOneWidget);
    expect(find.text('THREAD'), findsNothing,
        reason: 'empty thread scope should not render a Thread label');
    expect(find.text('shared.pdf'), findsOneWidget);
  });

  /// Opens the files panel of a room screen on [threadId], downloads its one
  /// upload, `notes.md`, then previews it, expecting [content] from both.
  Future<void> downloadThenPreviewNotes(
    WidgetTester tester, {
    required String? threadId,
    required String content,
  }) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    api.nextThreads = const [];
    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: threadId,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.folder));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Download'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Saved'), findsOneWidget);
    expect(utf8.decode(savedBytes['notes.md']!), content);
    await tester.pump(const Duration(seconds: 2));

    await tester.tap(find.byTooltip('Preview'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(FilePreviewPage),
        matching: find.textContaining(content),
      ),
      findsOneWidget,
    );
  }

  FileUpload notesUpload() => FileUpload(
        filename: 'notes.md',
        url: Uri.parse('https://example.com/notes.md'),
      );

  testWidgets('a room upload opens its preview and downloads', (tester) async {
    api.nextRoom = const Room(
      id: 'room-1',
      name: 'Attachable',
      acceptsRoomUploads: true,
    );
    api.nextRoomUploads = [notesUpload()];
    api.roomUploadBytes['notes.md'] =
        Uint8List.fromList(utf8.encode('Shared meeting notes'));

    await downloadThenPreviewNotes(
      tester,
      threadId: null,
      content: 'Shared meeting notes',
    );
  });

  testWidgets(
      "a thread upload previews and downloads from the thread's uploads",
      (tester) async {
    api.nextRoom = const Room(
      id: 'room-1',
      name: 'Attachable',
      acceptsThreadUploads: true,
    );
    api.nextThreadUploads = [notesUpload()];
    api.threadUploadBytes[('thread-1', 'notes.md')] =
        Uint8List.fromList(utf8.encode('Thread notes'));
    // A room upload of the same name, which the thread's row must not fetch.
    api.roomUploadBytes['notes.md'] =
        Uint8List.fromList(utf8.encode('Room notes'));

    await downloadThenPreviewNotes(
      tester,
      threadId: 'thread-1',
      content: 'Thread notes',
    );
  });

  Future<void> openFilePanel(
    WidgetTester tester, {
    required bool? userHasWrite,
    bool acceptsRoomUploads = true,
    bool isAdmin = false,
    Object? adminCheckError,
  }) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    api.nextRoom = Room(
      id: 'room-1',
      name: 'Attachable',
      acceptsRoomUploads: acceptsRoomUploads,
      acceptsThreadUploads: true,
      userHasWrite: userHasWrite,
    );
    api.nextThreads = const [];
    api.nextIsAdminUser = isAdmin;
    api.nextIsAdminUserThrow = adminCheckError;
    api.nextRoomUploads = [
      FileUpload(
        filename: 'shared.pdf',
        url: Uri.parse('https://example.com/shared.pdf'),
      ),
    ];
    api.nextThreadUploads = [
      FileUpload(
        filename: 'mine.pdf',
        url: Uri.parse('https://example.com/mine.pdf'),
      ),
    ];

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: 'thread-1',
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.folder));
    await tester.pumpAndSettle();
  }

  testWidgets('the file panel offers delete on room uploads only',
      (tester) async {
    await openFilePanel(tester, userHasWrite: true);

    expect(find.text('mine.pdf'), findsOneWidget);
    // One button, on the room's file: a thread upload has no delete.
    expect(find.byTooltip('Delete'), findsOneWidget);
  });

  // As on the room info screen: the permission as returned or, when it is
  // not, the administrator check.
  for (final (userHasWrite, isAdmin, offered) in [
    (false, true, false),
    (null, true, true),
    (null, false, false),
  ]) {
    testWidgets(
        'the file panel ${offered ? 'offers' : 'offers no'} delete when the '
        'permission is $userHasWrite and the user is '
        '${isAdmin ? '' : 'not '}an administrator', (tester) async {
      await openFilePanel(
        tester,
        userHasWrite: userHasWrite,
        isAdmin: isAdmin,
      );

      expect(find.text('shared.pdf'), findsOneWidget);
      expect(
        find.byTooltip('Delete'),
        offered ? findsOneWidget : findsNothing,
      );
    });
  }

  testWidgets(
      'the file panel offers no delete when the administrator check cannot '
      'answer', (tester) async {
    await openFilePanel(
      tester,
      userHasWrite: null,
      isAdmin: true,
      adminCheckError: const NetworkException(message: 'offline'),
    );

    expect(find.text('shared.pdf'), findsOneWidget);
    expect(find.byTooltip('Delete'), findsNothing);
  });

  group('a screen open over the room', () {
    Future<void> show(
      WidgetTester tester, {
      String roomId = 'room-1',
      String? threadId,
    }) async {
      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: roomId,
          threadId: threadId,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> openOverRoom(WidgetTester tester) async {
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(RoomScreen)),
          builder: (_) => const Text('Over the room'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Over the room'), findsOneWidget);
    }

    testWidgets('closes when the reader moves to another room', (tester) async {
      await show(tester);
      await openOverRoom(tester);

      await show(tester, roomId: 'room-2');

      expect(find.text('Over the room'), findsNothing);
    });

    // A screen over the room acts on what it captured, so it stays correct
    // in another thread of the same room.
    testWidgets('stays when the thread changes', (tester) async {
      await show(tester, threadId: 'thread-1');
      await openOverRoom(tester);

      await show(tester, threadId: 'thread-2');

      expect(find.text('Over the room'), findsOneWidget);
    });
  });

  testWidgets('the file panel offers no delete in a room without room uploads',
      (tester) async {
    await openFilePanel(
      tester,
      userHasWrite: true,
      acceptsRoomUploads: false,
    );

    expect(find.text('shared.pdf'), findsOneWidget);
    expect(find.byTooltip('Delete'), findsNothing);
  });

  testWidgets('shows the files button when room has uploads', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    api.nextRoom = const Room(
      id: 'room-1',
      name: 'Attachable',
      acceptsRoomUploads: true,
      acceptsThreadUploads: true,
    );
    api.nextThreads = const [];
    api.nextRoomUploads = [
      FileUpload(
        filename: 'shared.pdf',
        url: Uri.parse('https://example.com/shared.pdf'),
      ),
    ];

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.folder), findsOneWidget);
    // The tooltip breaks the count down by section.
    expect(find.byTooltip('1 room'), findsOneWidget);
  });

  group('files button tiers', () {
    Future<void> pumpRoomWithFiles(WidgetTester tester, Size window) async {
      tester.view.physicalSize = window;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(
        id: 'room-1',
        name: 'Attachable',
        acceptsRoomUploads: true,
        acceptsThreadUploads: true,
      );
      api.nextThreads = const [];
      // Gives the composer a collapse of its own to compare the header with.
      api.nextDocuments = const [RagDocument(id: '1', title: 'Report.pdf')];
      api.nextRoomUploads = [
        for (final name in ['a.pdf', 'b.pdf'])
          FileUpload(
            filename: name,
            url: Uri.parse('https://example.com/$name'),
          ),
      ];

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          enableDocumentFilter: true,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Finder filesButton() => find.byTooltip('2 room');

    testWidgets('a wide pane labels the folder with the file count',
        (tester) async {
      await pumpRoomWithFiles(tester, const Size(1200, 800));

      expect(
        find.descendant(of: filesButton(), matching: find.text('2 files')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: filesButton(), matching: find.byType(Badge)),
        findsNothing,
      );
    });

    testWidgets('a narrow window badges the folder with the file count',
        (tester) async {
      await pumpRoomWithFiles(tester, const Size(400, 800));

      expect(find.byType(AppBar), findsOneWidget, reason: 'precondition');
      expect(
        find.descendant(of: filesButton(), matching: find.byType(Badge)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: filesButton(), matching: find.text('2')),
        findsOneWidget,
      );
      expect(find.text('2 files'), findsNothing);
    });

    testWidgets('the header goes compact at the same width as the composer',
        (tester) async {
      // Windows wide enough for the sidebar layout, whose sidebars leave the
      // chat pane on either side of SoliplexBreakpoints.tablet.
      await pumpRoomWithFiles(tester, const Size(900, 800));
      expect(find.byType(AppBar), findsNothing, reason: 'precondition');

      final seen = <bool>{};
      for (var width = 900.0; width <= 1060; width += 8) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
        final headerCompact = find
            .descendant(of: filesButton(), matching: find.byType(Badge))
            .evaluate()
            .isNotEmpty;
        final composerCollapsed =
            find.byTooltip('More actions').evaluate().isNotEmpty;
        expect(headerCompact, composerCollapsed, reason: 'at $width wide');
        seen.add(headerCompact);
      }
      expect(seen, {true, false}, reason: 'the sweep crosses the threshold');
    });

    testWidgets('an open panel shows the open folder', (tester) async {
      await pumpRoomWithFiles(tester, const Size(1200, 800));

      expect(
        find.descendant(of: filesButton(), matching: find.byIcon(Icons.folder)),
        findsOneWidget,
      );

      await tester.tap(filesButton());
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: filesButton(),
          matching: find.byIcon(Icons.folder_open),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the room title tooltip names the room and its server',
        (tester) async {
      await pumpRoomWithFiles(tester, const Size(400, 800));

      expect(find.byTooltip('Attachable\n${entry.listLabel}'), findsOneWidget);
    });
  });

  testWidgets('Shift+Tab walks back from the composer past its buttons',
      (tester) async {
    // A key that moves focus must not pull it into the composer first, or
    // traversal from the composer can never get past its nearest button.
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    api.nextRoom = const Room(
      id: 'room-1',
      name: 'Attachable',
      acceptsRoomUploads: true,
      acceptsThreadUploads: true,
    );

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: 'thread-1',
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    String? focusedTooltip() => FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<Tooltip>()
        ?.message;
    Future<void> shiftTab() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
      await tester.pump();
    }

    await tester.tap(find.byType(TextField).last);
    await tester.pump();

    await shiftTab();
    expect(focusedTooltip(), 'Upload to thread');
    await shiftTab();
    expect(focusedTooltip(), 'Add image');
  });

  testWidgets('the files button shows error_outline when room uploads fail',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    api.nextRoom = const Room(
      id: 'room-1',
      name: 'Attachable',
      acceptsRoomUploads: true,
      acceptsThreadUploads: true,
    );
    api.nextThreads = const [];
    api.nextRoomUploadsError =
        const ApiException(statusCode: 500, message: 'boom');

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: entry,
        roomId: 'room-1',
        threadId: null,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pumpAndSettle();

    // The files button shows error_outline in place of the folder when the
    // room scope is UploadsFailed.
    expect(
      find.descendant(
        of: find.byTooltip('Files'),
        matching: find.byIcon(Icons.error_outline),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the files button is still a button while it spins',
      (tester) async {
    // The spinner's loading-spinner role must not merge into the button,
    // where the web would announce it in place of the button role.
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final blockingApi = _BlockingRoomUploadsApi()
      ..nextRooms = [Room(id: 'room-1', name: 'Test Room')]
      ..nextRoom = const Room(
        id: 'room-1',
        name: 'Attachable',
        acceptsRoomUploads: true,
        acceptsThreadUploads: true,
      )
      ..nextThreads = const [];

    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: createTestServerEntry(api: blockingApi),
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pump();
      await tester.pump();

      final button = find.byTooltip('Files');
      expect(
        find.descendant(
            of: button, matching: find.byType(CircularProgressIndicator)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: button, matching: find.text('Files')),
        findsOneWidget,
      );
      final data = tester.getSemantics(button).getSemanticsData();
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.role, SemanticsRole.none);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('ChatInput is disabled during MessagesLoading', (tester) async {
    // Use a blocking API to keep thread history in loading state
    final blockingApi = _BlockingThreadsApi();
    blockingApi.nextThreads = [
      ThreadInfo(
        id: 'thread-1',
        roomId: 'room-1',
        name: 'Test thread',
        createdAt: DateTime(2026, 3, 1),
      ),
    ];
    final blockingEntry = createTestServerEntry(api: blockingApi);

    await tester.pumpWidget(MaterialApp(
      home: RoomScreen(
        appName: 'Test App',
        serverEntry: blockingEntry,
        roomId: 'room-1',
        threadId: 'thread-1',
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        documentSelections: DocumentSelections(),
      ),
    ));
    await tester.pump();

    final textField = tester.widget<TextField>(find.byType(TextField));
    expect(textField.readOnly, isTrue);

    blockingApi.completeThreads(blockingApi.nextThreads!);
  });

  group('attachment detection', () {
    testWidgets(
        'the room scope renders when only threads '
        'accept uploads', (tester) async {
      // Records into the scope directly rather than through a pick: there is
      // no seam to drive the picker, so what this pins is the rendering gate,
      // not the routing into it. The routing is why the gate matters — a pick
      // made in the welcome composer is filed against the room scope, there
      // being no thread yet to route it to — and it has no coverage.
      //
      // The surface is the attached-files control and its panel, not the event
      // banner, which only reports transitions of uploads it saw start.
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(
        id: 'room-1',
        name: 'Plain',
        acceptsThreadUploads: true,
      );
      api.nextThreads = const [];

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      uploadRegistry
          .trackerFor(entry: entry, roomId: 'room-1')
          .recordClientError(
            roomId: 'room-1',
            filename: 'notes.pdf',
            message: 'Could not read the file.',
          );
      await tester.pumpAndSettle();

      // The control reports the failure before it is opened, and opening it
      // names the file that failed.
      await tester.tap(find.byIcon(Icons.error_outline));
      await tester.pumpAndSettle();

      expect(find.text('notes.pdf'), findsOneWidget);
      expect(find.text('Could not read the file.'), findsOneWidget);
    });

    testWidgets("a failed row's tint shows in the panel", (tester) async {
      // The panel's background sits over whatever is drawn on a Material
      // beneath it, so a tint drawn there is hidden; the rendered pixels are
      // what tell.
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      api.nextRoom = const Room(
        id: 'room-1',
        name: 'Plain',
        acceptsThreadUploads: true,
      );
      api.nextThreads = const [];
      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
      uploadRegistry
          .trackerFor(entry: entry, roomId: 'room-1')
          .recordClientError(
            roomId: 'room-1',
            filename: 'notes.pdf',
            message: 'Could not read the file.',
          );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.error_outline));
      await tester.pumpAndSettle();

      final row = tester.getRect(
        find.ancestor(
          of: find.text('notes.pdf'),
          matching: find.byType(UploadEntryRow),
        ),
      );
      // Clear of the row's text and icons.
      final spot = Offset(row.left + row.width * 0.6, row.center.dy);
      final tint = Theme.of(tester.element(find.text('notes.pdf')))
          .colorScheme
          .errorContainer;

      final pixel = await tester.runAsync(() async {
        final image =
            await captureImage(tester.element(find.byType(RoomScreen)));
        final bytes = await image.toByteData();
        final i = (spot.dy.round() * image.width + spot.dx.round()) * 4;
        return Color.fromARGB(
          bytes!.getUint8(i + 3),
          bytes.getUint8(i),
          bytes.getUint8(i + 1),
          bytes.getUint8(i + 2),
        );
      });

      expect(pixel, tint);
    });

    testWidgets('the attached-files panel closes with its last row',
        (tester) async {
      // The control that opens the panel is the only thing that closes it, and
      // it is withdrawn once neither scope has anything to show. Dismissing
      // the last row is the ordinary way to reach that, so a panel that
      // outlived the control would hold the viewport for the rest of the visit.
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(
        id: 'room-1',
        name: 'Plain',
        acceptsThreadUploads: true,
      );
      api.nextThreads = const [];

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      uploadRegistry
          .trackerFor(entry: entry, roomId: 'room-1')
          .recordClientError(
            roomId: 'room-1',
            filename: 'notes.pdf',
            message: 'Could not read the file.',
          );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.error_outline));
      await tester.pumpAndSettle();
      expect(find.text('notes.pdf'), findsOneWidget);

      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pumpAndSettle();

      expect(find.text('notes.pdf'), findsNothing);
      // The panel renders nothing of its own once both scopes are empty, so
      // its absence is only observable through its key.
      expect(find.byKey(filePanelKey), findsNothing);

      // And the ask lapsed with it. Left set, the flag would reopen the panel
      // over the conversation the moment anything landed in either scope —
      // taking 40% of the viewport with no tap behind it.
      uploadRegistry
          .trackerFor(entry: entry, roomId: 'room-1')
          .recordClientError(
            roomId: 'room-1',
            filename: 'later.pdf',
            message: 'Could not read the file.',
          );
      await tester.pumpAndSettle();

      expect(find.byKey(filePanelKey), findsNothing);
      // The control is back, so the user can still open it deliberately.
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
    });

    testWidgets(
        'the attached-files panel does not follow the user into '
        'another thread', (tester) async {
      // The panel is opened over one conversation, and the flag that holds it
      // open is not the panel. A scope fetched for the first time reads as
      // content while it loads, so a flag left set would pop a spinner over
      // the arriving thread and close again when the fetch landed.
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(
        id: 'room-1',
        name: 'Plain',
        acceptsThreadUploads: true,
      );
      api.nextThreads = const [];

      Widget screen(String? threadId) => MaterialApp(
            home: RoomScreen(
              appName: 'Test App',
              serverEntry: entry,
              roomId: 'room-1',
              threadId: threadId,
              runtimeManager: runtimeManager,
              registry: registry,
              uploadRegistry: uploadRegistry,
              downloadRegistry: downloadRegistry,
              fileSort: fileSort,
              threadSidebarHidden: threadSidebarHidden,
              documentSelections: DocumentSelections(),
            ),
          );

      await tester.pumpWidget(screen(null));
      await tester.pumpAndSettle();

      uploadRegistry
          .trackerFor(entry: entry, roomId: 'room-1')
          .recordClientError(
            roomId: 'room-1',
            filename: 'notes.pdf',
            message: 'Could not read the file.',
          );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.error_outline));
      await tester.pumpAndSettle();
      expect(find.byKey(filePanelKey), findsOneWidget);

      await tester.pumpWidget(screen('thread-1'));
      await tester.pump();

      expect(find.byKey(filePanelKey), findsNothing);
    });

    testWidgets('the thread view keeps the room-scope banner', (tester) async {
      // Inside a thread there is only one banner, and it subscribes to both
      // scopes. Gating it on the thread capability alone drops room-scope
      // events in a room that takes room uploads and not thread ones — the
      // shape the welcome view's banner comment reasons about, which does not
      // transfer here because that one subscribes to the room scope only.
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(
        id: 'room-1',
        name: 'RoomUploadsOnly',
        acceptsRoomUploads: true,
      );
      api.nextThreads = const [];

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: 'thread-1',
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(UploadEventBanner), findsOneWidget);
    });

    testWidgets('the room upload banner is wired into the welcome view',
        (tester) async {
      // Presence, deliberately: this pins that the banner is mounted at all.
      // The gate's other direction is unobservable — the banner reports only
      // transitions of uploads it saw start, and the sole producer of a
      // room-scope pending row is the room-info card, which is itself gated on
      // the room capability. So a room without it has nothing to show whether
      // the banner is mounted or not.
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(
        id: 'room-1',
        name: 'Plain',
        acceptsRoomUploads: true,
      );
      api.nextThreads = const [];

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(UploadEventBanner), findsOneWidget);
    });

    testWidgets(
        'welcome composer hides attach when the room accepts no thread uploads',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Room capability on, thread capability off: the composer gate is
      // thread-scoped, so reading the room field would wrongly show attach.
      api.nextRoom = const Room(
        id: 'room-1',
        name: 'Plain',
        acceptsRoomUploads: true,
      );
      api.nextThreads = const [];

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.attach_file), findsNothing);
    });

    testWidgets('gives the composer a scope that changes with the thread',
        (tester) async {
      // ChatInput drops a pick that comes back after the conversation moved on
      // by comparing this value across the picker's await, and the composer
      // deliberately survives a thread change, so nothing else would catch it.
      // Supplying a constant here — or dropping the argument — puts one
      // thread's images into another with every test still green.
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(id: 'room-1', name: 'Plain');
      api.nextThreads = const [];

      Future<Object?> scopeFor(String? threadId) async {
        await tester.pumpWidget(MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: entry,
            roomId: 'room-1',
            threadId: threadId,
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ));
        await tester.pumpAndSettle();
        return tester.widget<ChatInput>(find.byType(ChatInput)).composerScope;
      }

      final welcome = await scopeFor(null);
      final first = await scopeFor('thread-1');
      final second = await scopeFor('thread-2');

      expect(first, isNotNull, reason: 'a null scope never changes');
      expect(first, isNot(second));
      expect(first, isNot(welcome));
    });

    testWidgets(
        'welcome composer shows attach when the room accepts thread uploads',
        (tester) async {
      // The mirror of the hiding case above: room capability off, thread
      // capability on. The pair is what catches the two fields being swapped,
      // which either one alone would read as correct.
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(
        id: 'room-1',
        name: 'Attachable',
        acceptsThreadUploads: true,
      );
      api.nextThreads = const [];

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.attach_file), findsOneWidget);
    });

    testWidgets('a room that accepts no uploads can still add an image',
        (tester) async {
      // An inline image travels in the message, not as a file uploaded to the
      // thread, so the affordance this room has no paperclip for must remain.
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      api.nextRoom = const Room(id: 'room-1', name: 'Plain');
      api.nextThreads = const [];

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.attach_file), findsNothing);
      expect(find.byTooltip('Add image'), findsOneWidget);
    });
  });

  group('workspace files', () {
    setUpAll(registerLiveSessionFallbacks);

    // One per test, held across that test's re-pumps.
    late MessageExpansions expansions;

    setUp(() {
      expansions = MessageExpansions();
      api.nextThreads = [
        for (final id in ['thread-1', 'thread-2'])
          ThreadInfo(
            id: id,
            roomId: 'room-1',
            name: 'Thread $id',
            createdAt: DateTime(2026, 3, 1),
          ),
      ];
    });

    WorkdirFile file(String name) => WorkdirFile(
          filename: name,
          url: Uri.parse('https://example.com/$name'),
        );

    Widget screen(String? threadId, {String roomId = 'room-1'}) =>
        ProviderScope(
          overrides: [
            messageExpansionsProvider.overrideWithValue(expansions),
          ],
          child: MaterialApp(
            // The files panel's rows and the workspace pill read the brand
            // theme.
            theme:
                lowerBrandTheme(const BrandTheme.soliplex(), Brightness.light),
            home: RoomScreen(
              appName: 'Test App',
              serverEntry: entry,
              roomId: roomId,
              threadId: threadId,
              runtimeManager: runtimeManager,
              registry: registry,
              uploadRegistry: uploadRegistry,
              downloadRegistry: downloadRegistry,
              fileSort: fileSort,
              threadSidebarHidden: threadSidebarHidden,
              documentSelections: DocumentSelections(),
            ),
          ),
        );

    void wideView(WidgetTester tester) {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    testWidgets('dated workspace files enable Modified beside undated uploads',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      wideView(tester);
      api
        ..nextRoom = const Room(
          id: 'room-1',
          name: 'Attachable',
          acceptsRoomUploads: true,
        )
        ..nextRoomUploads = [
          FileUpload(
            filename: 'undated.pdf',
            url: Uri.parse('https://example.com/undated.pdf'),
          ),
        ]
        ..nextWorkdirFiles = [
          WorkdirFile(
            filename: 'old.csv',
            url: Uri.parse('https://example.com/old.csv'),
            modifiedAt: DateTime.utc(2026, 1, 1),
          ),
          WorkdirFile(
            filename: 'new.csv',
            url: Uri.parse('https://example.com/new.csv'),
            modifiedAt: DateTime.utc(2026, 1, 3),
          ),
        ];
      await tester.pumpWidget(screen('thread-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.folder));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Modified'));
      await tester.pumpAndSettle();

      expect(fileSort.sort.value, FileSort.newestFirst);
      expect(
        tester.getTopLeft(findFileName('new.csv')).dy,
        lessThan(tester.getTopLeft(findFileName('old.csv')).dy),
      );
    });

    testWidgets('lists them under the files button', (tester) async {
      wideView(tester);
      api.nextWorkdirFiles = [file('report.csv')];

      await tester.pumpWidget(screen('thread-1'));
      await tester.pumpAndSettle();

      expect(find.byTooltip('1 in workspace'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.folder));
      await tester.pumpAndSettle();

      expect(find.text('WORKSPACE'), findsOneWidget);
      expect(findFileName('report.csv'), findsOneWidget);
    });

    testWidgets('the files button counts nothing until every section loads',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      api
        ..nextRoom = const Room(
          id: 'room-1',
          name: 'Attachable',
          acceptsRoomUploads: true,
          acceptsThreadUploads: true,
        )
        ..nextRoomUploads = [
          FileUpload(filename: 'a.pdf', url: Uri.parse('https://x/a.pdf')),
        ]
        ..nextThreadUploads = [
          FileUpload(filename: 'b.pdf', url: Uri.parse('https://x/b.pdf')),
        ]
        ..nextWorkdirFiles = [file('c.csv')];
      final gate = api.workdirFilesGate = Completer<void>();

      await tester.pumpWidget(screen('thread-1'));
      await tester.pumpAndSettle();

      // Both upload lists have loaded; a total without the workspace would
      // read as complete. The compact form's only text is the badge's count.
      final pending = find.byTooltip('Files');
      expect(pending, findsOneWidget);
      expect(
        find.descendant(of: pending, matching: find.byType(Text)),
        findsNothing,
      );

      gate.complete();
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byTooltip('1 room · 1 thread · 1 in workspace'),
          matching: find.text('3'),
        ),
        findsOneWidget,
      );
    });

    testWidgets(
        'a download under way still shows after leaving the room and '
        'coming back', (tester) async {
      wideView(tester);
      api.nextWorkdirFiles = [file('report.csv')];
      final bytes = api.workdirFileBytes = Completer<Uint8List>();
      Finder spinner() => find.byType(FileRowActionProgress);
      Future<void> openFiles() async {
        await tester.tap(find.byTooltip('1 in workspace'));
        await tester.pump(const Duration(milliseconds: 500));
      }

      await tester.pumpWidget(screen('thread-1'));
      await tester.pumpAndSettle();
      await openFiles();
      await tester.tap(find.byTooltip('Download'));
      await tester.pump();
      expect(spinner(), findsOneWidget);

      // Another room, then away from rooms altogether, so the screen that
      // started the download is gone.
      await tester.pumpWidget(screen(null, roomId: 'room-2'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(screen('thread-1'));
      await tester.pump(const Duration(milliseconds: 500));
      await openFiles();

      expect(spinner(), findsOneWidget);
      bytes.complete(Uint8List(1));
      await tester.pump();
      expect(find.byTooltip('Saved'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets(
        "a download shows in its own thread, not in another's file of "
        'the same name', (tester) async {
      wideView(tester);
      api.nextWorkdirFiles = [file('report.csv')];
      final bytes = api.workdirFileBytes = Completer<Uint8List>();
      Future<void> openFiles() async {
        await tester.tap(find.byTooltip('1 in workspace'));
        await tester.pump(const Duration(milliseconds: 500));
      }

      await tester.pumpWidget(screen('thread-1'));
      await tester.pumpAndSettle();
      await openFiles();
      await tester.tap(find.byTooltip('Download'));
      await tester.pump();
      expect(find.byType(FileRowActionProgress), findsOneWidget);

      await tester.pumpWidget(screen('thread-2'));
      await tester.pump(const Duration(milliseconds: 500));
      await openFiles();

      expect(find.byType(FileRowActionProgress), findsNothing);
      expect(find.byTooltip('Download'), findsOneWidget);
      bytes.complete(Uint8List(1));
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets(
        "a download shows in its own room, not in another's file of "
        'the same name', (tester) async {
      wideView(tester);
      api.nextWorkdirFiles = [file('report.csv')];
      final bytes = api.workdirFileBytes = Completer<Uint8List>();
      Future<void> openFiles() async {
        await tester.tap(find.byTooltip('1 in workspace'));
        await tester.pump(const Duration(milliseconds: 500));
      }

      await tester.pumpWidget(screen('thread-1'));
      await tester.pumpAndSettle();
      await openFiles();
      await tester.tap(find.byTooltip('Download'));
      await tester.pump();
      expect(find.byType(FileRowActionProgress), findsOneWidget);

      await tester.pumpWidget(screen('thread-1', roomId: 'room-2'));
      await tester.pump(const Duration(milliseconds: 500));
      await openFiles();

      expect(find.byType(FileRowActionProgress), findsNothing);
      expect(find.byTooltip('Download'), findsOneWidget);
      bytes.complete(Uint8List(1));
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('a folder toggle rebuilds the files section, not the room',
        (tester) async {
      wideView(tester);
      api.nextWorkdirFiles = [file('reports/a.csv')];
      await tester.pumpWidget(screen('thread-1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('1 in workspace'));
      await tester.pumpAndSettle();

      await tester.tap(findFolderPath('reports'));

      expect(tester.element(find.byType(RoomScreen)).dirty, isFalse);
      await tester.pump();
      expect(findFileName('a.csv'), findsNothing);
    });

    testWidgets('a closed folder stays closed when the panel reopens',
        (tester) async {
      wideView(tester);
      api.nextWorkdirFiles = [file('reports/a.csv')];
      await tester.pumpWidget(screen('thread-1'));
      await tester.pumpAndSettle();
      final filesButton = find.byTooltip('1 in workspace');

      await tester.tap(filesButton);
      await tester.pumpAndSettle();
      await tester.tap(findFolderPath('reports'));
      await tester.pumpAndSettle();
      expect(findFileName('a.csv'), findsNothing);

      await tester.tap(filesButton);
      await tester.pumpAndSettle();
      await tester.tap(filesButton);
      await tester.pumpAndSettle();

      expect(findFolderPath('reports'), findsOneWidget);
      expect(findFileName('a.csv'), findsNothing);
    });

    testWidgets('a server without workspaces never shows the files button',
        (tester) async {
      // Every open fetches the list, and a server that keeps no workspaces
      // answers 404 every time. A fetch in flight must not read as content, or
      // the button would flash on every thread switch.
      wideView(tester);
      api.nextWorkdirFilesError =
          const NotFoundException(message: 'x', resource: '/x');
      // Every upload count is zero here, so the files button would carry the
      // tooltip 'Files' whatever its icon: folder, spinner or error glyph.
      Finder filesButton() => find.byTooltip('Files');

      await tester.pumpWidget(screen('thread-1'));
      expect(filesButton(), findsNothing);
      await tester.pump();
      expect(filesButton(), findsNothing);
      await tester.pumpAndSettle();
      expect(filesButton(), findsNothing);

      await tester.pumpWidget(screen('thread-2'));
      expect(filesButton(), findsNothing);
      await tester.pump();
      expect(filesButton(), findsNothing);
      expect(api.workdirListRequests, ['thread-1', 'thread-2'],
          reason: 'precondition: both threads were asked');
    });

    testWidgets('a retry keeps the panel open until the files arrive',
        (tester) async {
      wideView(tester);
      api.nextWorkdirFilesError = const NetworkException(message: 'down');

      await tester.pumpWidget(screen('thread-1'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byTooltip('Files'),
          matching: find.byIcon(Icons.error_outline),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Files'));
      await tester.pumpAndSettle();
      expect(find.textContaining("Couldn't load files"), findsOneWidget);

      api.nextWorkdirFilesError = null;
      api.nextWorkdirFiles = [file('a.csv')];
      final gate = api.workdirFilesGate = Completer<void>();
      await tester.tap(find.byTooltip('Retry'));
      await tester.pump();

      expect(find.byKey(filePanelKey), findsOneWidget);
      expect(find.textContaining("Couldn't load files"), findsOneWidget);

      gate.complete();
      await tester.pumpAndSettle();

      expect(findFileName('a.csv'), findsOneWidget);
    });

    /// Opens thread-1 with a run in flight and lets its first listing land.
    Future<LiveSession> openRunningThread(WidgetTester tester) async {
      final key = (
        serverId: entry.serverId,
        roomId: 'room-1',
        threadId: 'thread-1',
      );
      final live = startLiveSession(key: key, runId: 'run-1');
      registry.register(key, live.session);
      await tester.pump();
      live.events.add(
        RunStartedEvent(threadId: 'thread-1', runId: 'run-1').toJson(),
      );

      await tester.pumpWidget(screen('thread-1'));
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      return live;
    }

    void completeRun(LiveSession live) => live.events
      ..add(const TextMessageStartEvent(messageId: 'm1').toJson())
      ..add(
        const TextMessageContentEvent(messageId: 'm1', delta: 'Done.').toJson(),
      )
      ..add(const TextMessageEndEvent(messageId: 'm1').toJson())
      ..add(
        const RunFinishedEvent(threadId: 'thread-1', runId: 'run-1').toJson(),
      );

    Future<void> pumpFrames(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
    }

    testWidgets('a run ending refetches the list', (tester) async {
      wideView(tester);
      api.nextWorkdirFiles = [file('a.csv')];
      final live = await openRunningThread(tester);
      expect(find.textContaining('to the workspace'), findsNothing,
          reason: 'precondition: the first listing is not news');

      api.nextWorkdirFiles = [file('a.csv'), file('b.csv')];
      completeRun(live);
      await pumpFrames(tester);

      expect(find.text('Added b.csv to the workspace'), findsOneWidget);
    });

    testWidgets('Show opens the files panel on the added file', (tester) async {
      wideView(tester);
      api.nextWorkdirFiles = [file('a.csv')];
      final live = await openRunningThread(tester);
      expect(find.byKey(filePanelKey), findsNothing, reason: 'precondition');

      api.nextWorkdirFiles = [file('a.csv'), file('b.csv')];
      completeRun(live);
      await pumpFrames(tester);
      await tester.tap(find.text('Show'));
      await pumpFrames(tester);

      expect(
        find.descendant(
          of: find.byKey(filePanelKey),
          matching: findFileName('b.csv'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('Show opens the closed folder of the added file',
        (tester) async {
      wideView(tester);
      api.nextWorkdirFiles = [file('reports/a.csv')];
      final live = await openRunningThread(tester);
      await tester.tap(find.byTooltip('1 in workspace'));
      await pumpFrames(tester);
      await tester.tap(findFolderPath('reports'));
      await pumpFrames(tester);
      expect(findFileName('a.csv'), findsNothing, reason: 'precondition');

      api.nextWorkdirFiles = [file('reports/a.csv'), file('reports/b.csv')];
      completeRun(live);
      await pumpFrames(tester);
      await tester.tap(find.text('Show'));
      await pumpFrames(tester);

      expect(
        find.descendant(
          of: find.byKey(filePanelKey),
          matching: findFileName('b.csv'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('Show keeps an open files panel open', (tester) async {
      wideView(tester);
      api.nextWorkdirFiles = [file('a.csv')];
      final live = await openRunningThread(tester);
      await tester.tap(find.byTooltip('1 in workspace'));
      await pumpFrames(tester);
      expect(find.byKey(filePanelKey), findsOneWidget, reason: 'precondition');

      api.nextWorkdirFiles = [file('a.csv'), file('b.csv')];
      completeRun(live);
      await pumpFrames(tester);
      await tester.tap(find.text('Show'));
      await pumpFrames(tester);

      expect(
        find.descendant(
          of: find.byKey(filePanelKey),
          matching: findFileName('b.csv'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('leaving a running thread does not refetch it', (tester) async {
      wideView(tester);
      final live = await openRunningThread(tester);
      final beforeSwitch = api.workdirListRequests.length;
      expect(beforeSwitch, greaterThan(0), reason: 'precondition');

      await tester.pumpWidget(screen('thread-2'));
      await pumpFrames(tester);

      expect(api.workdirListRequests.sublist(beforeSwitch), ['thread-2']);

      live.session.cancel();
      await tester.pump();
    });
  });

  group('document filter button visibility', () {
    Future<void> pumpRoom(WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          enableDocumentFilter: true,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('hidden when the room has no filterable documents',
        (tester) async {
      api.nextDocuments = const [];

      await pumpRoom(tester);

      expect(find.byTooltip('Filter documents'), findsNothing);
    });

    testWidgets('shown when the room has filterable documents', (tester) async {
      api.nextDocuments = const [RagDocument(id: '1', title: 'Report.pdf')];

      await pumpRoom(tester);

      expect(find.byTooltip('Filter documents'), findsOneWidget);
    });

    testWidgets(
        'shown when the document fetch fails so the affordance '
        'is not lost on a transient error', (tester) async {
      api.nextDocumentsError = Exception('network down');

      await pumpRoom(tester);

      expect(find.byTooltip('Filter documents'), findsOneWidget);
    });

    testWidgets(
        'a slow fetch from the previous room cannot reveal the button '
        'after switching to an empty room', (tester) async {
      final staleApi = _StaleDocumentsApi()
        ..nextThreads = const []
        ..nextThreadHistory = ThreadHistory(messages: const []);
      final staleEntry = createTestServerEntry(api: staleApi);

      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Widget roomScreen(String roomId) => MaterialApp(
            home: RoomScreen(
              appName: 'Test App',
              serverEntry: staleEntry,
              roomId: roomId,
              threadId: null,
              runtimeManager: runtimeManager,
              registry: registry,
              uploadRegistry: uploadRegistry,
              downloadRegistry: downloadRegistry,
              fileSort: fileSort,
              threadSidebarHidden: threadSidebarHidden,
              enableDocumentFilter: true,
              documentSelections: DocumentSelections(),
            ),
          );

      // room-1's fetch is in flight and held open by the completer.
      await tester.pumpWidget(roomScreen('room-1'));
      await tester.pumpAndSettle();

      // Switch to room-2, which resolves to an empty corpus.
      await tester.pumpWidget(roomScreen('room-2'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Filter documents'), findsNothing);

      // room-1's now-stale fetch resolves with documents; it must not
      // resurrect the button for the empty room-2.
      staleApi.firstRoomDocuments
          .complete(const [RagDocument(id: '1', title: 'Report.pdf')]);
      await tester.pumpAndSettle();

      expect(find.byTooltip('Filter documents'), findsNothing);
    });
  });

  group('thread state warning banner', () {
    Future<void> pumpRoom(WidgetTester tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(MaterialApp(
        theme: soliplexLightTheme(),
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: 'thread-1',
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('a legacy thread shows the banner; closing hides it',
        (tester) async {
      api.nextThreadHistory = ThreadHistory(
        messages: const [],
        aguiState: {
          'rag': <String, dynamic>{
            'citations': [
              {'document_id': 'd', 'chunk_id': 'c', 'content': 'x'},
            ],
          },
        },
      );

      await pumpRoom(tester);
      final text = threadStateWarningText(ThreadStateWarning.legacyCitations);
      expect(find.text(text), findsOneWidget);

      await tester.tap(find.descendant(
        of: find.byType(ThreadStateWarningBanner),
        matching: find.byTooltip('Dismiss'),
      ));
      await tester.pumpAndSettle();

      expect(find.text(text), findsNothing);
    });

    testWidgets('a well-formed thread shows no banner', (tester) async {
      api.nextThreadHistory = ThreadHistory(messages: const []);

      await pumpRoom(tester);

      expect(find.byType(ThreadStateWarningBanner), findsNothing);
    });
  });

  group('database selector', () {
    Room roomWith(List<String> names) => Room(
          id: 'room-1',
          name: 'Test Room',
          skills: {
            'rag': RoomSkill(
              name: 'rag',
              description: '',
              stateNamespace: 'rag',
              extraParameters: {'database_names': names},
            ),
          },
        );

    Future<void> pumpRoom(WidgetTester tester, {String? threadId}) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(MaterialApp(
        theme: soliplexLightTheme(),
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: threadId,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('offers the databases the room manifest names', (tester) async {
      api.nextRoom = roomWith(['papers', 'wiki']);

      await pumpRoom(tester);

      expect(find.text('papers'), findsOneWidget);
      expect(find.text('wiki'), findsOneWidget);
      expect(find.text('Searching all 2 databases'), findsOneWidget);
    });

    testWidgets('offers nothing for a single database', (tester) async {
      api.nextRoom = roomWith(['only']);

      await pumpRoom(tester);

      expect(find.text('only'), findsNothing);
      expect(find.textContaining('Searching'), findsNothing);
    });

    testWidgets('a tap narrows the selection; the last one stays',
        (tester) async {
      api.nextRoom = roomWith(['papers', 'wiki']);

      await pumpRoom(tester);
      await tester.tap(find.text('wiki'));
      await tester.pumpAndSettle();

      expect(find.text('Searching 1 of 2 databases'), findsOneWidget);

      // The remaining one cannot be deselected.
      await tester.tap(find.text('papers'));
      await tester.pumpAndSettle();

      expect(find.text('Searching 1 of 2 databases'), findsOneWidget);

      // Re-selecting the other returns to the default.
      await tester.tap(find.text('wiki'));
      await tester.pumpAndSettle();

      expect(find.text('Searching all 2 databases'), findsOneWidget);
    });

    testWidgets('a thread\'s history seeds its selection', (tester) async {
      api.nextRoom = roomWith(['papers', 'wiki']);
      api.nextThreadHistory = ThreadHistory(
        messages: const [],
        databaseSources: const ['wiki'],
      );

      await pumpRoom(tester, threadId: 'thread-1');

      expect(find.text('Searching 1 of 2 databases'), findsOneWidget);
    });

    testWidgets('a history naming every database reads as the default',
        (tester) async {
      api.nextRoom = roomWith(['papers', 'wiki']);
      api.nextThreadHistory = ThreadHistory(
        messages: const [],
        databaseSources: const ['wiki', 'papers'],
      );

      await pumpRoom(tester, threadId: 'thread-1');

      expect(find.text('Searching all 2 databases'), findsOneWidget);
    });

    /// Opens thread-1 on a stream client that keeps what each send carries.
    Future<RecordingAgUiStreamClient> pumpThread(WidgetTester tester) async {
      final stream = RecordingAgUiStreamClient();
      api.nextCreateRun = RunInfo(
        id: 'run-1',
        threadId: 'thread-1',
        createdAt: DateTime(2026, 3, 1),
      );
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(MaterialApp(
        theme: soliplexLightTheme(),
        home: RoomScreen(
          appName: 'Test App',
          serverEntry:
              createTestServerEntry(api: api, agUiStreamClient: stream),
          roomId: 'room-1',
          threadId: 'thread-1',
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
      return stream;
    }

    /// Sends a message and returns the `rag` state the run carried.
    Future<Map<String, dynamic>> sendAndReadRag(
      WidgetTester tester,
      RecordingAgUiStreamClient stream,
    ) async {
      await tester.enterText(
        find.descendant(
          of: find.byType(ChatInput),
          matching: find.byType(TextField),
        ),
        'Hello',
      );
      await tester.pump();
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
      final state = stream.inputs.single.state as Map<String, dynamic>;
      return state['rag'] as Map<String, dynamic>;
    }

    testWidgets('a send carries the thread\'s selection', (tester) async {
      api.nextRoom = roomWith(['papers', 'wiki']);

      final stream = await pumpThread(tester);
      await tester.tap(find.widgetWithText(FilterChip, 'wiki'));
      await tester.pumpAndSettle();

      expect(
        await sendAndReadRag(tester, stream),
        containsPair('sources', ['papers']),
      );
    });

    testWidgets('the first message freezes the set, and the chips stay',
        (tester) async {
      api.nextRoom = roomWith(['papers', 'wiki']);

      final stream = await pumpThread(tester);

      // Open before the first message: the tap narrows the set.
      await tester.tap(find.widgetWithText(FilterChip, 'wiki'));
      await tester.pumpAndSettle();
      expect(find.text('Searching 1 of 2 databases'), findsOneWidget);

      expect(
        await sendAndReadRag(tester, stream),
        containsPair('sources', ['papers']),
      );

      // Frozen afterwards: the chips remain, disabled, still naming the set.
      expect(find.widgetWithText(FilterChip, 'papers'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, 'wiki'), findsOneWidget);
      expect(find.text('Searching 1 of 2 databases'), findsOneWidget);
      for (final chip
          in tester.widgetList<FilterChip>(find.byType(FilterChip))) {
        expect(chip.onSelected, isNull, reason: 'renders as disabled');
      }

      // And a tap on one changes nothing.
      await tester.tap(find.widgetWithText(FilterChip, 'papers'));
      await tester.pumpAndSettle();
      expect(find.text('Searching 1 of 2 databases'), findsOneWidget);
    });

    testWidgets('a thread that already has messages opens frozen',
        (tester) async {
      api.nextRoom = roomWith(['papers', 'wiki']);
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage.create(
            id: 'u1',
            user: ChatUser.user,
            text: 'Earlier question',
          ),
        ],
        databaseSources: const ['wiki'],
      );

      await pumpRoom(tester, threadId: 'thread-1');

      expect(find.text('Searching 1 of 2 databases'), findsOneWidget);
      for (final chip
          in tester.widgetList<FilterChip>(find.byType(FilterChip))) {
        expect(chip.onSelected, isNull);
      }
    });

    testWidgets('a send clears a narrowed selection its room no longer offers',
        (tester) async {
      // Narrowed to `B` while the room listed it; the room now has only `A`.
      api.nextRoom = roomWith(['A']);
      api.nextThreadHistory = ThreadHistory(
        messages: const [],
        aguiState: const {
          'rag': {
            'sources': ['B'],
          },
        },
        databaseSources: const ['B'],
      );

      final stream = await pumpThread(tester);

      expect(
        await sendAndReadRag(tester, stream),
        containsPair('sources', isNull),
      );
    });
  });

  group('rail rooms', () {
    Widget roomScreen(String roomId) => MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: entry,
            roomId: roomId,
            threadId: null,
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        );

    testWidgets('are not refetched on an in-server room switch',
        (tester) async {
      await tester.pumpWidget(roomScreen('room-1'));
      await tester.pumpAndSettle();
      expect(api.getRoomsCallCount, 1);

      await tester.pumpWidget(roomScreen('room-2'));
      await tester.pumpAndSettle();
      expect(api.getRoomsCallCount, 1);
    });

    testWidgets('are refetched when the server changes', (tester) async {
      Widget roomScreenFor(ServerEntry e) => MaterialApp(
            home: RoomScreen(
              appName: 'Test App',
              serverEntry: e,
              roomId: 'room-1',
              threadId: null,
              runtimeManager: runtimeManager,
              registry: registry,
              uploadRegistry: uploadRegistry,
              downloadRegistry: downloadRegistry,
              fileSort: fileSort,
              threadSidebarHidden: threadSidebarHidden,
              documentSelections: DocumentSelections(),
            ),
          );

      await tester.pumpWidget(roomScreenFor(
          createTestServerEntry(api: api, serverId: 'http://server-a:8000')));
      await tester.pumpAndSettle();
      expect(api.getRoomsCallCount, 1);

      await tester.pumpWidget(roomScreenFor(
          createTestServerEntry(api: api, serverId: 'http://server-b:8000')));
      await tester.pumpAndSettle();
      expect(api.getRoomsCallCount, 2);
    });

    testWidgets(
        'an auth failure funnels to the session without an error affordance',
        (tester) async {
      final auth = authInActiveSession();
      final authedEntry = createTestServerEntry(
        api: _RoomsAuthErrorApi()
          ..nextThreads = []
          ..nextThreadHistory = ThreadHistory(messages: const []),
        requiresAuth: true,
        auth: auth,
        httpClient: FakeHttpClient()
          ..onRequest = (_, __) async => HttpResponse(
                statusCode: 200,
                bodyBytes: Uint8List.fromList(utf8.encode('{}')),
              ),
      );

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: authedEntry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      // Not pumpAndSettle: the rail's loading spinner never stops, since the
      // auth funnel deliberately leaves the rooms fetch in its loading state.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(auth.session.value, isA<ExpiredSession>());
      // The rail leaves the loading state in place rather than surfacing its
      // own retry affordance, so the route guard's redirect isn't pre-empted.
      expect(find.byTooltip('Failed to load rooms'), findsNothing);
    });

    testWidgets(
        'a permission denial surfaces inline without funneling to re-auth',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final auth = authInActiveSession();
      final deniedEntry = createTestServerEntry(
        api: _RoomsPermissionDeniedApi()
          ..nextThreads = []
          ..nextThreadHistory = ThreadHistory(messages: const []),
        requiresAuth: true,
        auth: auth,
        httpClient: FakeHttpClient()
          ..onRequest = (_, __) async => HttpResponse(
                statusCode: 200,
                bodyBytes: Uint8List.fromList(utf8.encode('{}')),
              ),
      );

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: deniedEntry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      // A 403 is not an auth failure: the session stays active (no re-auth
      // funnel) and the rail shows a distinct, non-retryable affordance
      // rather than the generic "try again" error.
      expect(auth.session.value, isA<ActiveSession>());
      expect(
        find.byTooltip("You don't have permission to view rooms"),
        findsOneWidget,
      );
      expect(find.byTooltip('Failed to load rooms'), findsNothing);
    });

    testWidgets(
        'a slow rooms fetch from the previous server cannot overwrite the '
        'current server rooms', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final gateA = Completer<void>();
      final apiA = FakeSoliplexApi()
        ..nextRooms = [Room(id: 'a1', name: 'Xenon')]
        ..nextThreads = []
        ..nextThreadHistory = ThreadHistory(messages: const [])
        ..roomsGate = gateA;
      final apiB = FakeSoliplexApi()
        ..nextRooms = [Room(id: 'b1', name: 'Yttrium')]
        ..nextThreads = []
        ..nextThreadHistory = ThreadHistory(messages: const []);

      final entryA =
          createTestServerEntry(api: apiA, serverId: 'http://server-a:8000');
      final entryB =
          createTestServerEntry(api: apiB, serverId: 'http://server-b:8000');

      Widget roomScreenFor(ServerEntry e) => MaterialApp(
            home: RoomScreen(
              appName: 'Test App',
              serverEntry: e,
              roomId: 'room-1',
              threadId: null,
              runtimeManager: runtimeManager,
              registry: registry,
              uploadRegistry: uploadRegistry,
              downloadRegistry: downloadRegistry,
              fileSort: fileSort,
              threadSidebarHidden: threadSidebarHidden,
              documentSelections: DocumentSelections(),
            ),
          );

      // Server A's rooms fetch is in flight, held open.
      await tester.pumpWidget(roomScreenFor(entryA));
      await tester.pump();

      // Switch to server B, whose rooms resolve immediately.
      await tester.pumpWidget(roomScreenFor(entryB));
      await tester.pumpAndSettle();

      // Server A's now-stale fetch resolves; it must not overwrite B's rooms.
      gateA.complete();
      await tester.pumpAndSettle();

      expect(find.text('Y'), findsOneWidget); // Yttrium
      expect(find.text('X'), findsNothing); // Xenon must not appear
    });
  });

  group('the unread anchor', () {
    testWidgets('advances to a tile the timeline shows, not one it filters out',
        (tester) async {
      // A run that only opened a message to name a tool call leaves that
      // message committed and shows its outcome tile instead. Anchoring on the
      // committed one resolves to nothing when the thread reopens, and the
      // "New messages" line is silently never drawn again.
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      final signedInEntry =
          createTestServerEntry(api: api, auth: authWithIdentity());
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage.create(id: 'u1', user: ChatUser.user, text: 'ask'),
          const TextMessage(
            id: 'm1',
            user: ChatUser.assistant,
            createdAt: null,
            text: '',
            runId: 'run-1',
            namedByToolCall: true,
          ),
        ],
        runOutcomes: {
          'run-1': NoResponseTile.finished(
            runId: 'run-1',
            thinkingText: 'weighing it',
          ),
        },
      );

      await tester.pumpWidget(ProviderScope(
        overrides: [
          messageExpansionsProvider.overrideWithValue(MessageExpansions()),
        ],
        child: MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: signedInEntry,
            roomId: 'room-1',
            threadId: 'thread-1',
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      final anchors = await ThreadAnchorStorage.loadRoom(
        serverId: signedInEntry.serverId,
        userId: testUserIdentity,
        roomId: 'room-1',
      );
      expect(anchors['thread-1'], equals(noResponseMessageId('run-1')));
    });
  });

  group('thread unread dot', () {
    Finder threadUnreadDots() => find.descendant(
          of: find.byType(ThreadSidebar),
          matching: find.byType(UnreadDot),
        );

    testWidgets(
        'leaving a thread clears the false unread dot for activity seen '
        'while it was open', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      final open = DateTime.utc(2026, 6, 1, 10);
      final activity = DateTime.utc(2026, 6, 1, 10, 0, 30);
      final leave = DateTime.utc(2026, 6, 1, 10, 1);
      var now = open;

      // thread-1's last activity is newer than the moment it is opened — a
      // reply that streamed in while it was the open thread.
      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: activity,
        ),
        ThreadInfo(
          id: 'thread-2',
          roomId: 'room-1',
          name: 'Second thread',
          createdAt: DateTime(2026, 3, 1),
        ),
      ];

      await withClock(Clock(() => now), () async {
        await tester.pumpWidget(_buildRouted(
          entry: entry,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          threadId: 'thread-1',
        ));
        await tester.pumpAndSettle();

        // While thread-1 is open it is excluded from the unread set, so its
        // newer activity does not light a dot.
        expect(threadUnreadDots(), findsNothing);

        // Leave thread-1 for thread-2.
        now = leave;
        await tester.tap(find.text('Second thread'));
        await tester.pumpAndSettle();

        // thread-1 was read up to the activity that arrived while it was open,
        // so leaving it must not surface a false unread dot.
        expect(threadUnreadDots(), findsNothing);
      });
    });

    testWidgets('disposing stamps the open thread read as of now',
        (tester) async {
      SharedPreferences.setMockInitialValues(const {});

      final open = DateTime.utc(2026, 6, 1, 10);
      final leave = DateTime.utc(2026, 6, 1, 10, 1);
      var now = open;

      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 6, 1, 10, 0, 30),
        ),
      ];

      final signedInEntry =
          createTestServerEntry(api: api, auth: authWithIdentity());

      await withClock(Clock(() => now), () async {
        await tester.pumpWidget(MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: signedInEntry,
            roomId: 'room-1',
            threadId: 'thread-1',
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ));
        await tester.pumpAndSettle();

        // Leave the room entirely (back to the lobby) — the screen disposes.
        now = leave;
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();

        final markers = await ThreadReadMarkerStorage.loadRoom(
          serverId: signedInEntry.serverId,
          userId: testUserIdentity,
          roomId: 'room-1',
        );
        expect(markers['thread-1'], leave);
      });
    });

    testWidgets('switching rooms stamps the left room\'s open thread read',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      final open = DateTime.utc(2026, 6, 1, 10);
      final leave = DateTime.utc(2026, 6, 1, 10, 1);
      var now = open;

      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 6, 1, 10, 0, 30),
        ),
      ];

      final signedInEntry =
          createTestServerEntry(api: api, auth: authWithIdentity());

      Widget roomScreen(String roomId) => MaterialApp(
            home: RoomScreen(
              appName: 'Test App',
              serverEntry: signedInEntry,
              roomId: roomId,
              threadId: roomId == 'room-1' ? 'thread-1' : null,
              runtimeManager: runtimeManager,
              registry: registry,
              uploadRegistry: uploadRegistry,
              downloadRegistry: downloadRegistry,
              fileSort: fileSort,
              threadSidebarHidden: threadSidebarHidden,
              documentSelections: DocumentSelections(),
            ),
          );

      await withClock(Clock(() => now), () async {
        await tester.pumpWidget(roomScreen('room-1'));
        await tester.pumpAndSettle();

        // Switch to room-2 — the left room's open thread must be stamped under
        // room-1's coordinates, not the room we're entering.
        now = leave;
        await tester.pumpWidget(roomScreen('room-2'));
        await tester.pumpAndSettle();

        final markers = await ThreadReadMarkerStorage.loadRoom(
          serverId: signedInEntry.serverId,
          userId: testUserIdentity,
          roomId: 'room-1',
        );
        expect(markers['thread-1'], leave);
      });
    });

    testWidgets(
        'a server switch stamps the left server under its own user, not the '
        'incoming one', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      final open = DateTime.utc(2026, 6, 1, 10);
      final leave = DateTime.utc(2026, 6, 1, 10, 1);
      var now = open;

      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 6, 1, 10, 0, 30),
        ),
      ];

      const serverA = 'http://server-a:8000';
      final entryAlice = createTestServerEntry(
        api: api,
        serverId: serverA,
        auth: authWithIdentity(sub: 'alice'),
      );
      final entryBob = createTestServerEntry(
        api: FakeSoliplexApi(),
        serverId: 'http://server-b:8000',
        auth: authWithIdentity(sub: 'bob'),
      );

      Widget roomScreen(ServerEntry e) => MaterialApp(
            home: RoomScreen(
              appName: 'Test App',
              serverEntry: e,
              roomId: 'room-1',
              threadId: 'thread-1',
              runtimeManager: runtimeManager,
              registry: registry,
              uploadRegistry: uploadRegistry,
              downloadRegistry: downloadRegistry,
              fileSort: fileSort,
              threadSidebarHidden: threadSidebarHidden,
              documentSelections: DocumentSelections(),
            ),
          );

      await withClock(Clock(() => now), () async {
        await tester.pumpWidget(roomScreen(entryAlice));
        await tester.pumpAndSettle();

        // Switch servers (alice -> bob) in place. The left server's stamp must
        // be filed under alice, never bob — reading userId off the (advanced)
        // widget at flush time would misfile it under bob.
        now = leave;
        await tester.pumpWidget(roomScreen(entryBob));
        await tester.pumpAndSettle();

        expect(
          await ThreadReadMarkerStorage.loadRoom(
            serverId: serverA,
            userId: testIdentityFor('alice'),
            roomId: 'room-1',
          ),
          containsPair('thread-1', leave),
        );
        expect(
          await ThreadReadMarkerStorage.loadRoom(
            serverId: serverA,
            userId: testIdentityFor('bob'),
            roomId: 'room-1',
          ),
          isEmpty,
        );
      });
    });

    testWidgets(
        'an unauthenticated server persists read state to the shared bucket',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      final open = DateTime.utc(2026, 6, 1, 10);
      final leave = DateTime.utc(2026, 6, 1, 10, 1);
      var now = open;

      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 6, 1, 10, 0, 30),
        ),
      ];

      // The default entry has no signed-in user (currentUserId == null) — a
      // server requiring no sign-in. Its read state must still persist, under
      // the shared unauthenticated bucket, rather than being silently dropped.
      final anonEntry = createTestServerEntry(api: api);

      await withClock(Clock(() => now), () async {
        await tester.pumpWidget(MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: anonEntry,
            roomId: 'room-1',
            threadId: 'thread-1',
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ));
        await tester.pumpAndSettle();

        now = leave;
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();

        final markers = await ThreadReadMarkerStorage.loadRoom(
          serverId: anonEntry.serverId,
          userId: null,
          roomId: 'room-1',
        );
        expect(markers['thread-1'], leave);
      });
    });

    testWidgets(
        'a logout while in a room stamps the open thread under the logged-in '
        'user, not the unauthenticated bucket', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      final open = DateTime.utc(2026, 6, 1, 10);
      final leave = DateTime.utc(2026, 6, 1, 10, 1);
      var now = open;

      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 6, 1, 10, 0, 30),
        ),
      ];

      final aliceEntry =
          createTestServerEntry(api: api, auth: authWithIdentity(sub: 'alice'));

      await withClock(Clock(() => now), () async {
        await tester.pumpWidget(MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: aliceEntry,
            roomId: 'room-1',
            threadId: 'thread-1',
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ));
        await tester.pumpAndSettle();

        // Log out while the room is still mounted, then let it dispose. The
        // dispose stamp must use the userId captured at tracker creation
        // (alice), not the now-null live session — otherwise alice's read state
        // leaks into the shared unauthenticated bucket.
        now = leave;
        aliceEntry.auth.logout();
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();

        expect(
          await ThreadReadMarkerStorage.loadRoom(
            serverId: aliceEntry.serverId,
            userId: testIdentityFor('alice'),
            roomId: 'room-1',
          ),
          containsPair('thread-1', leave),
        );
        expect(
          await ThreadReadMarkerStorage.loadRoom(
            serverId: aliceEntry.serverId,
            userId: null,
            roomId: 'room-1',
          ),
          isEmpty,
        );
      });
    });
  });

  group('thread disappearance pruning', () {
    // Opens a thread tile's overflow menu, taps Delete, and confirms the dialog.
    Future<void> deleteViaMenu(WidgetTester tester, Finder menu) async {
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete')); // overflow-menu item
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last); // confirm-dialog action
      await tester.pumpAndSettle();
    }

    testWidgets(
        'deleting the open thread does not re-stamp it read on the way out',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 1),
        ),
      ];

      // Routed, because deleting the open thread navigates off it.
      await tester.pumpWidget(_buildRouted(
        entry: entry,
        runtimeManager: runtimeManager,
        registry: registry,
        uploadRegistry: uploadRegistry,
        downloadRegistry: downloadRegistry,
        fileSort: fileSort,
        threadSidebarHidden: threadSidebarHidden,
        threadId: 'thread-1',
      ));
      await tester.pumpAndSettle();

      // Deleting the open thread leaves it. The exit re-stamp must skip the
      // just-deleted thread, or it writes an orphan "read" marker for a thread
      // that no longer exists.
      await deleteViaMenu(
        tester,
        find.descendant(
          of: find.byType(ThreadSidebar),
          matching: find.byIcon(Icons.more_vert),
        ),
      );

      expect(
        await ThreadReadMarkerStorage.loadRoom(
          serverId: entry.serverId,
          userId: null,
          roomId: 'room-1',
        ),
        isEmpty,
      );
    });

    testWidgets(
        'deleting a thread sweeps its stored markers and anchors, sparing '
        'the sibling', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      final signedInEntry =
          createTestServerEntry(api: api, auth: authWithIdentity());
      final seen = DateTime.utc(2026, 6, 1);
      // thread-1 (the delete target) and thread-3 (an untouched sibling) carry
      // stored read state; thread-2 is only there to stay open, so deleting
      // thread-1 does not navigate.
      await ThreadReadMarkerStorage.saveRoom(
        serverId: signedInEntry.serverId,
        userId: testUserIdentity,
        roomId: 'room-1',
        markers: {'thread-1': seen, 'thread-3': seen},
      );
      await ThreadAnchorStorage.saveRoom(
        serverId: signedInEntry.serverId,
        userId: testUserIdentity,
        roomId: 'room-1',
        anchors: {'thread-1': 'm1', 'thread-3': 'm3'},
      );

      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 3),
        ),
        ThreadInfo(
          id: 'thread-2',
          roomId: 'room-1',
          name: 'Second thread',
          createdAt: DateTime(2026, 3, 2),
        ),
        ThreadInfo(
          id: 'thread-3',
          roomId: 'room-1',
          name: 'Third thread',
          createdAt: DateTime(2026, 3, 1),
        ),
      ];

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: signedInEntry,
          roomId: 'room-1',
          threadId: 'thread-2',
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      // Delete the non-open thread-1 from the sidebar (no navigation follows,
      // since thread-2 stays the active thread).
      await deleteViaMenu(
        tester,
        find.descendant(
          of: find.ancestor(
            of: find.text('First thread'),
            matching: find.byType(ThreadTile),
          ),
          matching: find.byIcon(Icons.more_vert),
        ),
      );

      final markers = await ThreadReadMarkerStorage.loadRoom(
        serverId: signedInEntry.serverId,
        userId: testUserIdentity,
        roomId: 'room-1',
      );
      expect(markers.containsKey('thread-1'), isFalse);
      expect(markers['thread-3'], seen);

      final anchors = await ThreadAnchorStorage.loadRoom(
        serverId: signedInEntry.serverId,
        userId: testUserIdentity,
        roomId: 'room-1',
      );
      expect(anchors.containsKey('thread-1'), isFalse);
      expect(anchors['thread-3'], 'm3');
    });

    testWidgets(
        'a thread absent from the first load is not pruned (no baseline)',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      final seen = DateTime.utc(2026, 6, 1);
      // thread-9 has stored read state but is not in the room's first thread
      // list. With no prior baseline to diff against, a cold load must never
      // read its absence as a deletion and prune it.
      await ThreadReadMarkerStorage.saveRoom(
        serverId: entry.serverId,
        userId: null,
        roomId: 'room-1',
        markers: {'thread-9': seen},
      );
      await ThreadAnchorStorage.saveRoom(
        serverId: entry.serverId,
        userId: null,
        roomId: 'room-1',
        anchors: {'thread-9': 'm9'},
      );

      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 1),
        ),
      ];

      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: 'thread-1',
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();

      // thread-9 survives the cold load untouched (opening thread-1 may stamp
      // its own marker, which is fine — the point is thread-9 is not pruned).
      final markers = await ThreadReadMarkerStorage.loadRoom(
          serverId: entry.serverId, userId: null, roomId: 'room-1');
      expect(markers['thread-9'], seen);
      final anchors = await ThreadAnchorStorage.loadRoom(
          serverId: entry.serverId, userId: null, roomId: 'room-1');
      expect(anchors['thread-9'], 'm9');
    });
  });

  group('room unread rollup', () {
    Finder railUnreadDots() => find.descendant(
          of: find.byType(RoomRail),
          matching: find.byType(UnreadDot),
        );

    testWidgets(
        'a room stays unread while a thread is unread, then clears once every '
        'thread is read', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      final activity = DateTime.utc(2026, 6, 1, 10, 0, 30);

      // thread-1 is the open thread (old, read). thread-2 has fresh activity
      // and no marker, so it is unread; the room must stay unread while it is.
      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 5, 1),
        ),
        ThreadInfo(
          id: 'thread-2',
          roomId: 'room-1',
          name: 'Second thread',
          createdAt: DateTime(2026, 3, 1),
          lastActivity: activity,
        ),
      ];
      // The server's room-activity batch lights room-1's rail dot.
      api.roomsStats = {'room-1': RoomStats(lastActivity: activity)};

      // Stamp reads "now", past the activity, so opening the unread thread
      // resolves it.
      await withClock(Clock(() => DateTime.utc(2026, 6, 1, 11)), () async {
        await tester.pumpWidget(_buildRouted(
          entry: entry,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          threadId: 'thread-1',
        ));
        await tester.pumpAndSettle();

        // thread-2 is unread, so the room rolls up to unread: its rail dot lit.
        expect(railUnreadDots(), findsOneWidget);

        // Open thread-2 — the last unread thread. It reads as read, the rollup
        // recomputes, and the room is stamped read.
        await tester.tap(find.text('Second thread'));
        await tester.pumpAndSettle();

        expect(railUnreadDots(), findsNothing);
      });
    });

    testWidgets(
        'the open room does not light its own rail dot when only its own '
        'activity is newer than the marker', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      // A single open thread. The room-activity batch reports newer activity
      // than the room was stamped read from the thread list — the reply the
      // user just sent and is watching land. With no unread sibling thread,
      // the open room must not light its own rail dot.
      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 6, 1, 10),
        ),
      ];
      api.roomsStats = {
        'room-1': RoomStats(lastActivity: DateTime.utc(2026, 6, 1, 12)),
      };

      await withClock(Clock(() => DateTime.utc(2026, 6, 1, 11)), () async {
        await tester.pumpWidget(_buildRouted(
          entry: entry,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          threadId: 'thread-1',
        ));
        await tester.pumpAndSettle();

        expect(railUnreadDots(), findsNothing);
      });
    });

    testWidgets(
        'leaving the room marks it read so the lobby agrees the user caught up',
        (tester) async {
      SharedPreferences.setMockInitialValues(const {});

      final open = DateTime.utc(2026, 6, 1, 10);
      final leave = DateTime.utc(2026, 6, 1, 10, 1);
      var now = open;

      // A single thread whose activity (e.g. a message the user just sent) is
      // newer than the room was first marked read. The lobby reads the
      // room-level marker, so leaving must advance it past that activity.
      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 6, 1, 10, 0, 30),
        ),
      ];

      await withClock(Clock(() => now), () async {
        await tester.pumpWidget(MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: entry,
            roomId: 'room-1',
            threadId: 'thread-1',
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ));
        await tester.pumpAndSettle();

        // Leave to the lobby — the screen disposes.
        now = leave;
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();

        final markers = await LobbyReadMarkerStorage.loadServer(
            serverId: entry.serverId, userId: null);
        expect(markers['room-1'], leave);
      });
    });

    testWidgets(
        'leaving the room does not mark it read while a thread is unread',
        (tester) async {
      SharedPreferences.setMockInitialValues(const {});

      final open = DateTime.utc(2026, 6, 1, 10);
      final leave = DateTime.utc(2026, 6, 1, 10, 1);
      var now = open;

      // thread-1 is open (old, read). thread-2 has fresh activity and no
      // marker, so it is unread; leaving must not mark the room read over it.
      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 5, 1),
        ),
        ThreadInfo(
          id: 'thread-2',
          roomId: 'room-1',
          name: 'Second thread',
          createdAt: DateTime(2026, 3, 1),
          lastActivity: DateTime.utc(2026, 6, 1, 10, 0, 30),
        ),
      ];

      await withClock(Clock(() => now), () async {
        await tester.pumpWidget(MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: entry,
            roomId: 'room-1',
            threadId: 'thread-1',
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ));
        await tester.pumpAndSettle();

        now = leave;
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();

        final markers = await LobbyReadMarkerStorage.loadServer(
            serverId: entry.serverId, userId: null);
        expect(markers['room-1'], isNull);
      });
    });

    testWidgets('switching rooms marks the left room read when caught up',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      final open = DateTime.utc(2026, 6, 1, 10);
      final leave = DateTime.utc(2026, 6, 1, 10, 1);
      var now = open;

      // Signed in: the left room's marker must persist under the user's bucket,
      // not the unauthenticated one — the room-screen captures the identity at
      // open and files the leave stamp against it.
      final authedEntry =
          createTestServerEntry(api: api, auth: authWithIdentity());

      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 6, 1, 10, 0, 30),
        ),
      ];

      Widget roomScreen(String roomId) => MaterialApp(
            home: RoomScreen(
              appName: 'Test App',
              serverEntry: authedEntry,
              roomId: roomId,
              threadId: roomId == 'room-1' ? 'thread-1' : null,
              runtimeManager: runtimeManager,
              registry: registry,
              uploadRegistry: uploadRegistry,
              downloadRegistry: downloadRegistry,
              fileSort: fileSort,
              threadSidebarHidden: threadSidebarHidden,
              documentSelections: DocumentSelections(),
            ),
          );

      await withClock(Clock(() => now), () async {
        await tester.pumpWidget(roomScreen('room-1'));
        await tester.pumpAndSettle();

        now = leave;
        await tester.pumpWidget(roomScreen('room-2'));
        await tester.pumpAndSettle();

        final markers = await LobbyReadMarkerStorage.loadServer(
            serverId: authedEntry.serverId, userId: testUserIdentity);
        expect(markers['room-1'], leave);
      });
    });

    testWidgets(
        'a logout while in a room stamps the left room under the logged-in '
        'user, not the unauthenticated bucket', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues(const {});

      final open = DateTime.utc(2026, 6, 1, 10);
      final leave = DateTime.utc(2026, 6, 1, 10, 1);
      var now = open;

      api.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'First thread',
          createdAt: DateTime(2026, 3, 2),
          lastActivity: DateTime.utc(2026, 6, 1, 10, 0, 30),
        ),
      ];

      final aliceEntry =
          createTestServerEntry(api: api, auth: authWithIdentity(sub: 'alice'));

      await withClock(Clock(() => now), () async {
        await tester.pumpWidget(MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: aliceEntry,
            roomId: 'room-1',
            threadId: 'thread-1',
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ));
        await tester.pumpAndSettle();

        // Log out while mounted, then let the screen dispose. The room-level
        // leave stamp (which the lobby reads) must file under alice, captured
        // at open, not the now-null live session.
        now = leave;
        aliceEntry.auth.logout();
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();

        expect(
          await LobbyReadMarkerStorage.loadServer(
              serverId: aliceEntry.serverId, userId: testIdentityFor('alice')),
          containsPair('room-1', leave),
        );
        expect(
          await LobbyReadMarkerStorage.loadServer(
              serverId: aliceEntry.serverId, userId: null),
          isEmpty,
        );
      });
    });
  });

  testWidgets('the room-info button navigates to the room info route',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_buildRouted(
      entry: entry,
      runtimeManager: runtimeManager,
      registry: registry,
      uploadRegistry: uploadRegistry,
      downloadRegistry: downloadRegistry,
      fileSort: fileSort,
      threadSidebarHidden: threadSidebarHidden,
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Room info'));
    await tester.pumpAndSettle();

    expect(find.text('room info page'), findsOneWidget);
  });

  group('paste into the unfocused composer', () {
    /// Declares a test that presses a chord on [platform], which decides which
    /// chord the screen reads as paste. Defaults to a platform that pastes with
    /// meta, since that is the modifier [sendChord] holds.
    ///
    /// The override has to be undone inside the body — the test binding checks
    /// the foundation debug variables before any `tearDown` runs.
    void testChord(
      String description,
      Future<void> Function(WidgetTester) body, {
      TargetPlatform platform = TargetPlatform.macOS,
    }) {
      testWidgets(description, (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        try {
          await body(tester);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    /// Answers `Clipboard.getData` with whatever [respond] returns. Throwing
    /// from [respond] stands in for a platform that refuses the read.
    void mockClipboard(FutureOr<Object?> Function() respond) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return await respond();
        return null;
      });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
    }

    void mockClipboardText(String text) =>
        mockClipboard(() => <String, Object?>{'text': text});

    /// A thread still loading its messages, and a thread streaming a run, both
    /// animate a spinner forever, so `settle: false` callers drain a couple of
    /// frames instead of waiting for quiet.
    Future<void> drainFrames(WidgetTester tester,
        {required bool settle}) async {
      if (settle) {
        await tester.pumpAndSettle();
      } else {
        await tester.pump();
        await tester.pump();
      }
    }

    /// Holds [modifier] down over [key]. Reports whether anything claimed the
    /// [key] press, which is what decides between the composer acting on a
    /// chord and the platform keeping its own meaning for it.
    Future<bool> sendChord(
      WidgetTester tester,
      LogicalKeyboardKey key, {
      LogicalKeyboardKey modifier = LogicalKeyboardKey.metaLeft,
    }) async {
      await tester.sendKeyDownEvent(modifier);
      final claimed = await tester.sendKeyDownEvent(key);
      await tester.sendKeyUpEvent(key);
      await tester.sendKeyUpEvent(modifier);
      return claimed;
    }

    Future<bool> pressChord(
      WidgetTester tester,
      LogicalKeyboardKey key, {
      LogicalKeyboardKey modifier = LogicalKeyboardKey.metaLeft,
      bool settle = true,
    }) async {
      final claimed = await sendChord(tester, key, modifier: modifier);
      await drainFrames(tester, settle: settle);
      return claimed;
    }

    Future<TextField> pumpRoom(WidgetTester tester,
        {bool settle = true, Size? surfaceSize}) async {
      if (surfaceSize != null) {
        await tester.binding.setSurfaceSize(surfaceSize);
        addTearDown(() => tester.binding.setSurfaceSize(null));
      }
      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: 'thread-1',
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await drainFrames(tester, settle: settle);
      return tester.widget<TextField>(find.byType(TextField));
    }

    testChord('one paste chord focuses the composer and inserts the text',
        (tester) async {
      mockClipboardText('from the clipboard');
      final composer = await pumpRoom(tester);
      expect(composer.focusNode!.hasFocus, isFalse);

      final claimed = await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(composer.focusNode!.hasFocus, isTrue);
      expect(composer.controller!.text, 'from the clipboard');
      // Claiming reports that the composer answered the chord, so nothing else
      // treats it as unhandled. On web it also suppresses the browser's own
      // paste, which would otherwise add a second copy.
      expect(claimed, isTrue);
    });

    testChord('control+V pastes on a platform that pastes with control',
        (tester) async {
      // The screen reads each modifier off the keyboard separately and hands
      // them to the predicate; only pressing the chord proves control reaches
      // it, and with it every non-Apple platform.
      mockClipboardText('from the clipboard');
      final composer = await pumpRoom(tester);

      await pressChord(tester, LogicalKeyboardKey.keyV,
          modifier: LogicalKeyboardKey.controlLeft);

      expect(composer.controller!.text, 'from the clipboard');
    }, platform: TargetPlatform.linux);

    testChord(
        'pastes over the composer selection, keeping the rest of the '
        'draft', (tester) async {
      mockClipboardText('take');
      final composer = await pumpRoom(tester);
      composer.controller!.value = const TextEditingValue(
        text: 'keep drop keep',
        selection: TextSelection(baseOffset: 5, extentOffset: 9),
      );

      await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(composer.controller!.text, 'keep take keep');
      expect(
        composer.controller!.selection,
        const TextSelection.collapsed(offset: 9),
      );
    });

    testChord('copy leaves the composer unfocused and empty', (tester) async {
      mockClipboardText('from the clipboard');
      final composer = await pumpRoom(tester);

      await pressChord(tester, LogicalKeyboardKey.keyC);

      expect(composer.focusNode!.hasFocus, isFalse);
      expect(composer.controller!.text, isEmpty);
    });

    testChord('a dialog above the room keeps the chord', (tester) async {
      // Whatever the dialog puts in front of the user owns the keyboard. Text
      // routed into the draft behind it would land where the caret is not, and
      // the dialog's own field would come up empty.
      mockClipboardText('from the clipboard');
      final composer = await pumpRoom(tester);
      unawaited(showDialog<void>(
        context: tester.element(find.byType(RoomScreen)),
        builder: (_) => const AlertDialog(content: Text('above the room')),
      ));
      await tester.pumpAndSettle();

      final claimed = await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(claimed, isFalse);
      expect(composer.controller!.text, isEmpty);
      expect(composer.focusNode!.hasFocus, isFalse);
    });

    testChord(
        'a thread still loading its messages takes neither the text '
        'nor the chord', (tester) async {
      mockClipboardText('from the clipboard');
      final blockingApi = _BlockingThreadsApi();
      blockingApi.nextThreads = [
        ThreadInfo(
          id: 'thread-1',
          roomId: 'room-1',
          name: 'Test thread',
          createdAt: DateTime(2026, 3, 1),
        ),
      ];
      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: createTestServerEntry(api: blockingApi),
          roomId: 'room-1',
          threadId: 'thread-1',
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pump();
      final composer = tester.widget<TextField>(find.byType(TextField));
      expect(composer.readOnly, isTrue);

      final claimed =
          await pressChord(tester, LogicalKeyboardKey.keyV, settle: false);

      expect(composer.controller!.text, isEmpty);
      expect(composer.focusNode!.hasFocus, isFalse);
      expect(claimed, isFalse);

      blockingApi.completeThreads(blockingApi.nextThreads!);
    });

    testChord('a run in flight takes neither the text nor the chord',
        (tester) async {
      mockClipboardText('from the clipboard');
      api.nextThreads = const [];
      final key =
          (serverId: entry.serverId, roomId: 'room-1', threadId: 'thread-1');
      final session = ManualAgentSession(key);
      registry.register(key, session);
      final composer = await pumpRoom(tester, settle: false);

      // A RunningState loads the messages and marks the run live in one step,
      // so the composer is enabled and the run alone holds it read-only —
      // otherwise this could not tell the two halves of the guard apart.
      session.emit(RunningState(
        threadKey: key,
        runId: 'run-1',
        conversation: Conversation(threadId: 'thread-1', messages: const []),
        streaming: const AwaitingText(),
      ));
      await tester.pump();
      expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isTrue);

      final claimed =
          await pressChord(tester, LogicalKeyboardKey.keyV, settle: false);

      expect(composer.controller!.text, isEmpty);
      expect(composer.focusNode!.hasFocus, isFalse);
      expect(claimed, isFalse);
    });

    testChord('an image-only clipboard moves focus and inserts nothing',
        (tester) async {
      mockClipboard(() => null);
      final composer = await pumpRoom(tester);
      composer.controller!.text = 'draft';

      await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(composer.focusNode!.hasFocus, isTrue);
      expect(composer.controller!.text, 'draft');
    });

    testChord('an empty clipboard leaves a selected draft in place',
        (tester) async {
      // Pasting nothing over a selection would delete it. The clipboard is the
      // one place that text could have come from, so there is nothing to
      // replace it with and the selection stands.
      mockClipboardText('');
      final composer = await pumpRoom(tester);
      composer.controller!.value = const TextEditingValue(
        text: 'keep drop keep',
        selection: TextSelection(baseOffset: 5, extentOffset: 9),
      );

      await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(composer.controller!.text, 'keep drop keep');
    });

    testChord('a refused clipboard read leaves the draft alone',
        (tester) async {
      // A browser withholding `readText` is a steady state the user meets on
      // every keypress, so it is reported below the error level, and carries the
      // code that separates it from a genuinely broken clipboard channel.
      final sink = _RecordingSink('soliplex_frontend.room_screen');
      LogManager.instance.addSink(sink);
      addTearDown(() => LogManager.instance.removeSink(sink));
      mockClipboard(
        () => throw PlatformException(code: 'paste_fail'),
      );
      final composer = await pumpRoom(tester);
      composer.controller!.text = 'draft';

      await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(composer.controller!.text, 'draft');
      final refusal = sink.records.singleWhere(
        (r) => r.message.contains('refused a clipboard read'),
      );
      expect(refusal.level, LogLevel.warning);
      expect(refusal.attributes['code'], 'paste_fail');
    });

    testChord('a thread switch during the read drops the paste',
        (tester) async {
      final read = Completer<Map<String, Object?>>();
      mockClipboard(() => read.future);
      final composer = await pumpRoom(tester);

      await sendChord(tester, LogicalKeyboardKey.keyV);
      await tester.pump();

      // The clipboard answers only after the user has moved on. The draft the
      // chord measured is gone, so its text must not land in the new one.
      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: 'thread-2',
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
      read.complete(<String, Object?>{'text': 'from the clipboard'});
      await tester.pumpAndSettle();

      expect(composer.controller!.text, isEmpty);
    });

    testChord('a dialog opened during the read drops the paste',
        (tester) async {
      // The chord was legal when it was pressed; by the time the clipboard
      // answers, a dialog owns the keyboard and its field is where the user is
      // typing. The draft behind it must not collect the text.
      final read = Completer<Map<String, Object?>>();
      mockClipboard(() => read.future);
      final composer = await pumpRoom(tester);

      await sendChord(tester, LogicalKeyboardKey.keyV);
      await tester.pump();
      unawaited(showDialog<void>(
        context: tester.element(find.byType(RoomScreen)),
        builder: (_) => const AlertDialog(content: Text('above the room')),
      ));
      await tester.pumpAndSettle();
      read.complete(<String, Object?>{'text': 'from the clipboard'});
      await tester.pumpAndSettle();

      expect(composer.controller!.text, isEmpty);
    });

    testChord('leaving the room during the read throws nothing',
        (tester) async {
      // The composer's controller is disposed with the screen, and reading the
      // clipboard can outlast a consent prompt, so the paste has to notice the
      // screen is gone rather than write into a disposed controller.
      final read = Completer<Map<String, Object?>>();
      var reads = 0;
      mockClipboard(() {
        reads++;
        return read.future;
      });
      await pumpRoom(tester);

      await sendChord(tester, LogicalKeyboardKey.keyV);
      await tester.pump();

      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pumpAndSettle();
      read.complete(<String, Object?>{'text': 'from the clipboard'});
      await tester.pumpAndSettle();

      // Without the read there is nothing to survive, so name it rather than
      // let the test pass for having done nothing.
      expect(reads, 1);
      expect(tester.takeException(), isNull);
    });

    testChord('a focused composer pastes once, through the platform',
        (tester) async {
      // The screen abstains once the composer has focus, and that abstention is
      // load-bearing: claiming the chord does not stop the focused field's own
      // paste, so answering it here too would insert the clipboard twice.
      mockClipboardText('from the clipboard');
      final composer = await pumpRoom(tester);
      composer.focusNode!.requestFocus();
      await tester.pumpAndSettle();

      await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(composer.controller!.text, 'from the clipboard');
    });

    testChord('a second chord during the read pastes once, not twice',
        (tester) async {
      // The first chord moves focus and leaves a read in flight, so the second
      // reaches the focused field and pastes through the platform. The read
      // still owed an answer must not insert the same clipboard again.
      final read = Completer<Map<String, Object?>>();
      mockClipboard(() => read.future);
      final composer = await pumpRoom(tester);

      await sendChord(tester, LogicalKeyboardKey.keyV);
      await tester.pump();
      expect(composer.focusNode!.hasFocus, isTrue);

      await sendChord(tester, LogicalKeyboardKey.keyV);
      await tester.pump();
      read.complete(<String, Object?>{'text': 'from the clipboard'});
      await tester.pumpAndSettle();

      expect(composer.controller!.text, 'from the clipboard');
    });

    testChord('the open drawer keeps the chord and the clipboard out',
        (tester) async {
      // The drawer covers the composer without pushing a route, so the room
      // still reads as the current one. Text routed into the composer now would
      // land where the user cannot see it.
      mockClipboardText('from the clipboard');
      final composer =
          await pumpRoom(tester, surfaceSize: const Size(400, 800));
      tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await tester.pumpAndSettle();

      final claimed = await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(composer.controller!.text, isEmpty);
      expect(composer.focusNode!.hasFocus, isFalse);
      expect(claimed, isFalse);
    });

    testChord('a drawer opened during the read drops the paste',
        (tester) async {
      // Same obstacle arriving mid-read as the dialog case: by the time the
      // clipboard answers, the composer is behind the scrim.
      final read = Completer<Map<String, Object?>>();
      mockClipboard(() => read.future);
      final composer =
          await pumpRoom(tester, surfaceSize: const Size(400, 800));

      await sendChord(tester, LogicalKeyboardKey.keyV);
      await tester.pump();

      tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await tester.pumpAndSettle();
      read.complete(<String, Object?>{'text': 'from the clipboard'});
      await tester.pumpAndSettle();

      expect(composer.controller!.text, isEmpty);
    });

    testChord('widening away from an open drawer keeps the chord working',
        (tester) async {
      // The drawer only exists in the narrow layout, and its removal reports no
      // close. A guard that took the Scaffold's word for it would stay shut here
      // for the life of the screen.
      mockClipboardText('from the clipboard');
      final composer =
          await pumpRoom(tester, surfaceSize: const Size(400, 800));
      tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await tester.pumpAndSettle();
      await tester.binding.setSurfaceSize(const Size(1200, 800));
      await tester.pumpAndSettle();

      await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(composer.controller!.text, 'from the clipboard');
    });

    testChord('the open drawer keeps plain typing out of the composer too',
        (tester) async {
      // Type-to-focus shares the guard the chord uses, so a composer behind the
      // scrim must not take focus from an ordinary keystroke either.
      final composer =
          await pumpRoom(tester, surfaceSize: const Size(400, 800));
      tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
      await tester.pumpAndSettle();

      expect(composer.focusNode!.hasFocus, isFalse);
    });

    /// Draws [child] over the room, where a focused widget in it is outside
    /// the composer.
    Future<void> showOverRoom(WidgetTester tester, Widget child) async {
      final entry = OverlayEntry(builder: (_) => Material(child: child));
      addTearDown(() => entry
        ..remove()
        ..dispose());
      tester.state<NavigatorState>(find.byType(Navigator)).overlay!.insert(
            entry,
          );
      await tester.pump();
    }

    /// Draws the name form as an A2UI surface over the room.
    Future<void> showNameForm(WidgetTester tester) async {
      final store = A2uiSurfaceStore();
      addTearDown(store.dispose);
      store.apply('a2ui-surface-call_1', nameFormContent());
      await showOverRoom(
        tester,
        A2uiSurfaceView(store: store, messageId: 'a2ui-surface-call_1'),
      );
    }

    testChord('an A2UI text field keeps its typing and its paste',
        (tester) async {
      // Typing in a form the agent drew must stay there, not jump to the
      // composer on the first keystroke.
      mockClipboardText('from the clipboard');
      final composer = await pumpRoom(tester);
      await showNameForm(tester);
      final field = find.descendant(
        of: find.byType(A2uiSurfaceView),
        matching: find.byType(EditableText),
      );
      await tester.tap(field);
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
      await pressChord(tester, LogicalKeyboardKey.keyV);
      await tester.pumpAndSettle();

      expect(
        tester.widget<EditableText>(field).focusNode.hasFocus,
        isTrue,
      );
      expect(composer.focusNode!.hasFocus, isFalse);
      expect(composer.controller!.text, isEmpty);
    });

    testChord('a focused A2UI button keeps the arrow keys', (tester) async {
      // Arrows move between a surface's controls, so they belong to it.
      final composer = await pumpRoom(tester);
      await showNameForm(tester);
      final button = Focus.of(tester.element(find.text('Submit')));
      button.requestFocus();
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();

      expect(composer.focusNode!.hasFocus, isFalse);
    });

    testChord('selected answer text leaves typing and paste to the composer',
        (tester) async {
      // Read-only text takes focus to be selected and copied, but nothing
      // typed or pasted can land in it.
      mockClipboardText('from the clipboard');
      final composer = await pumpRoom(tester);
      final answer = FocusNode();
      addTearDown(answer.dispose);
      await showOverRoom(
        tester,
        SelectableText('An answer', focusNode: answer),
      );
      answer.requestFocus();
      await tester.pump();

      await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(composer.controller!.text, 'from the clipboard');
    });

    testChord('a drawer dragged shut lets the chord through again',
        (tester) async {
      // A drag that carries the drawer the whole way closed settles it without
      // running the close animation, so neither the drawer's own state nor the
      // route it borrows announces the close. Only whether the drawer is on
      // screen answers for this one.
      mockClipboardText('from the clipboard');
      final composer =
          await pumpRoom(tester, surfaceSize: const Size(400, 800));
      tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await tester.pumpAndSettle();

      // Slowly, and ending at rest: a flick would settle it by animation
      // instead, which is the path that does announce itself.
      final gesture = await tester.startGesture(const Offset(150, 400));
      for (var i = 0; i < 14; i++) {
        await gesture.moveBy(const Offset(-30, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsNothing);

      await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(composer.controller!.text, 'from the clipboard');
    }, platform: TargetPlatform.iOS);

    testChord('a room with no thread yet takes the paste for its first message',
        (tester) async {
      // Opening a room and pasting straight into the welcome composer, before
      // any thread exists. The composer is enabled by the absence of a thread
      // rather than by a loaded one, and reads its session state from the room.
      mockClipboardText('from the clipboard');
      api.nextThreads = const [];
      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: null,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
      final composer = tester.widget<TextField>(find.byType(TextField));
      expect(composer.focusNode!.hasFocus, isFalse);

      await pressChord(tester, LogicalKeyboardKey.keyV);

      expect(composer.focusNode!.hasFocus, isTrue);
      expect(composer.controller!.text, 'from the clipboard');
    });

    testChord('a room switch during the read drops the paste, threads or not',
        (tester) async {
      // Neither room has a thread, so the draft changes owner by the room alone.
      // Comparing the active thread would see null on both sides and let the
      // text land in a room the user never pasted into.
      final read = Completer<Map<String, Object?>>();
      mockClipboard(() => read.future);
      api.nextThreads = const [];
      Widget room(String id) => MaterialApp(
            home: RoomScreen(
              appName: 'Test App',
              serverEntry: entry,
              roomId: id,
              threadId: null,
              runtimeManager: runtimeManager,
              registry: registry,
              uploadRegistry: uploadRegistry,
              downloadRegistry: downloadRegistry,
              fileSort: fileSort,
              threadSidebarHidden: threadSidebarHidden,
              documentSelections: DocumentSelections(),
            ),
          );
      await tester.pumpWidget(room('room-1'));
      await tester.pumpAndSettle();

      await sendChord(tester, LogicalKeyboardKey.keyV);
      await tester.pump();

      await tester.pumpWidget(room('room-2'));
      await tester.pumpAndSettle();
      read.complete(<String, Object?>{'text': 'from the clipboard'});
      await tester.pumpAndSettle();

      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
    });

    testChord('a repeat while the read is pending pastes once, not twice',
        (tester) async {
      // Holding the chord repeats, and Flutter's binding for a focused field
      // answers repeats with a paste of its own. The read the first press
      // started must stand down rather than insert on top of it.
      final firstRead = Completer<Map<String, Object?>>();
      var reads = 0;
      mockClipboard(
        () => reads++ == 0 ? firstRead.future : <String, Object?>{'text': 'X'},
      );
      final composer = await pumpRoom(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.pump();
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyV);
      await tester.pumpAndSettle();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      expect(composer.controller!.text, 'X',
          reason: 'the repeat pastes through the platform');

      firstRead.complete(<String, Object?>{'text': 'X'});
      await tester.pumpAndSettle();

      expect(composer.controller!.text, 'X');
    });
  });

  group('reporting a failed run', () {
    /// A thread whose transcript carries one failed run. The outcome tile
    /// names its own run, as synthesis stamps it; the user message carries the
    /// association its own actions resolve through.
    void seedFailedRun() {
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage(
            id: 'user-1',
            user: ChatUser.user,
            createdAt: DateTime(2026, 3, 1),
            text: 'summarise the report',
          ),
          NoResponseTile.failed(
            runId: 'run-9',
            createdAt: DateTime(2026, 3, 1),
            thinkingText: 'thinking',
            errorDetail: 'upstream exploded',
          ),
        ],
        messageStates: {
          'user-1': MessageState(
            userMessageId: 'user-1',
            sourceReferences: const [],
            runId: 'run-9',
          ),
        },
      );
    }

    /// The same failed run, recorded rather than rendered: the transcript
    /// holds no tile for it, so the timeline has to derive one from the record
    /// of how the run ended — and that tile's actions have no message to take
    /// their run from.
    void seedFailedRunWithNoTile() {
      api.nextThreadHistory = ThreadHistory(
        messages: [
          TextMessage(
            id: 'user-1',
            user: ChatUser.user,
            createdAt: DateTime(2026, 3, 1),
            text: 'summarise the report',
          ),
        ],
        messageStates: {
          'user-1': MessageState(
            userMessageId: 'user-1',
            sourceReferences: const [],
            runId: 'run-9',
          ),
        },
        runOutcomes: {
          'run-9': NoResponseTile.failed(
            runId: 'run-9',
            createdAt: DateTime(2026, 3, 1),
            thinkingText: 'thinking',
            errorDetail: 'upstream exploded',
          ),
        },
      );
    }

    Future<void> openRoom(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          messageExpansionsProvider.overrideWithValue(MessageExpansions()),
        ],
        child: MaterialApp(
          home: RoomScreen(
            appName: 'Test App',
            serverEntry: entry,
            roomId: 'room-1',
            threadId: 'thread-1',
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    /// The dialog's field, not the composer's — both are on screen.
    final dialogField = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );

    /// The transcript sliver places the tile far below the viewport, so the
    /// affordance has to be scrolled into view before it can be tapped.
    Future<void> tapReport(WidgetTester tester) async {
      final report = find.text('View or add a note');
      await tester.ensureVisible(report);
      await tester.pumpAndSettle();
      await tester.tap(report);
      await tester.pumpAndSettle();
    }

    testWidgets('files a thumbs-down against the run the tile names',
        (tester) async {
      // The whole wire, end to end: the timeline and tile forwards, the runId
      // the resolver supplied, and the polarity room_screen hard-codes. A
      // thumbs-up here would replace the auto-filed failure and drop the run
      // out of the triage queue this feature exists to fill.
      seedFailedRun();
      await openRoom(tester);

      await tapReport(tester);

      expect(
        api.requestedRunFeedback.single,
        (roomId: 'room-1', threadId: 'thread-1', runId: 'run-9'),
      );

      await tester.enterText(dialogField, 'it lost my attachment');
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();

      final filed = api.submittedFeedback.single;
      expect(filed.roomId, 'room-1');
      expect(filed.threadId, 'thread-1');
      expect(filed.runId, 'run-9');
      expect(filed.feedback, FeedbackType.thumbsDown);
      expect(filed.reason, 'it lost my attachment');
      expect(find.text('Tell us why'), findsNothing);
    });

    testWidgets('a tile the timeline derived can still report its run',
        (tester) async {
      // Nothing in the transcript names this run — the tile is minted from the
      // record of how it ended, and takes its run from the same place. Without
      // that, the action is simply absent and the failure is unreportable.
      seedFailedRunWithNoTile();
      await openRoom(tester);

      await tapReport(tester);

      expect(
        api.requestedRunFeedback.single,
        (roomId: 'room-1', threadId: 'thread-1', runId: 'run-9'),
      );

      await tester.enterText(dialogField, 'never came back');
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();

      final filed = api.submittedFeedback.single;
      expect(filed.runId, 'run-9');
      expect(filed.feedback, FeedbackType.thumbsDown);
      expect(filed.reason, 'never came back');
    });

    testWidgets('prefills the note already on file', (tester) async {
      seedFailedRun();
      api.nextRunFeedback =
          const RunFeedback(reason: '[auto] Run failed: server error');
      await openRoom(tester);

      await tapReport(tester);

      // Submitting untouched sends back exactly what was on file, which is
      // what stops an edit from destroying the auto-filed record.
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();

      expect(
        api.submittedFeedback.single.reason,
        '[auto] Run failed: server error',
      );
    });

    testWidgets('keeps the dialog open when the write is rejected',
        (tester) async {
      seedFailedRun();
      api.nextSubmitFeedbackError = const NetworkException(message: 'offline');
      await openRoom(tester);

      await tapReport(tester);
      await tester.enterText(dialogField, 'worth keeping');
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();

      expect(find.text('Tell us why'), findsOneWidget);
      expect(find.text('worth keeping'), findsOneWidget);
    });
  });

  group('files panel order', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    FileUpload upload(String name, {DateTime? modifiedAt, int? sizeBytes}) =>
        FileUpload(
          filename: name,
          url: Uri.parse('https://example.com/$name'),
          modifiedAt: modifiedAt,
          sizeBytes: sizeBytes,
        );

    Future<void> openPanel(
      WidgetTester tester, {
      String? threadId,
      Size window = const Size(1200, 800),
    }) async {
      tester.view.physicalSize = window;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      api.nextRoom = const Room(
        id: 'room-1',
        name: 'Attachable',
        acceptsRoomUploads: true,
        acceptsThreadUploads: true,
      );
      api.nextThreads = const [];
      await tester.pumpWidget(MaterialApp(
        home: RoomScreen(
          appName: 'Test App',
          serverEntry: entry,
          roomId: 'room-1',
          threadId: threadId,
          runtimeManager: runtimeManager,
          registry: registry,
          uploadRegistry: uploadRegistry,
          downloadRegistry: downloadRegistry,
          fileSort: fileSort,
          threadSidebarHidden: threadSidebarHidden,
          documentSelections: DocumentSelections(),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.folder));
      await tester.pumpAndSettle();
    }

    /// The right edge of the files panel's content, inside its margin and
    /// its padding.
    double panelInnerRight(WidgetTester tester) =>
        tester.getRect(find.byKey(filePanelKey)).right - 2 * SoliplexSpacing.s2;

    List<String> rowsInOrder(WidgetTester tester, List<String> names) =>
        [...names]..sort((a, b) => tester
            .getTopLeft(find.text(a))
            .dy
            .compareTo(tester.getTopLeft(find.text(b)).dy));

    Future<void> tapSegment(WidgetTester tester, String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    testWidgets('the files panel lists room uploads by name', (tester) async {
      api.nextRoomUploads = [upload('b.pdf'), upload('a.pdf')];

      await openPanel(tester);

      expect(rowsInOrder(tester, ['a.pdf', 'b.pdf']), ['a.pdf', 'b.pdf']);
    });

    testWidgets(
        'tapping Size orders room uploads largest first, again smallest first',
        (tester) async {
      api.nextRoomUploads = [
        upload('small.pdf', sizeBytes: 1),
        upload('large.pdf', sizeBytes: 3),
        upload('mid.pdf', sizeBytes: 2),
      ];
      const names = ['small.pdf', 'large.pdf', 'mid.pdf'];
      await openPanel(tester);

      await tapSegment(tester, 'Size');
      expect(rowsInOrder(tester, names), ['large.pdf', 'mid.pdf', 'small.pdf']);
      expect(fileSort.sort.value, FileSort.largestFirst);

      await tapSegment(tester, 'Size');
      expect(rowsInOrder(tester, names), ['small.pdf', 'mid.pdf', 'large.pdf']);
      expect(fileSort.sort.value, FileSort.smallestFirst);
    });

    testWidgets('a failed upload stays first when the order reverses',
        (tester) async {
      api.nextRoomUploads = [upload('a.pdf'), upload('b.pdf')];
      await openPanel(tester);
      uploadRegistry
          .trackerFor(entry: entry, roomId: 'room-1')
          .recordClientError(
            roomId: 'room-1',
            filename: 'z.pdf',
            message: 'Could not read the file.',
          );
      await tester.pumpAndSettle();
      const names = ['a.pdf', 'b.pdf', 'z.pdf'];

      await tapSegment(tester, 'Name');
      expect(rowsInOrder(tester, names), ['z.pdf', 'a.pdf', 'b.pdf']);

      await tapSegment(tester, 'Name');
      expect(rowsInOrder(tester, names), ['z.pdf', 'b.pdf', 'a.pdf']);
    });

    group('collapse all folders', () {
      setUp(() {
        api.nextWorkdirFiles = [
          WorkdirFile(
            filename: 'reports/a.csv',
            url: Uri.parse('https://example.com/reports/a.csv'),
          ),
        ];
      });

      testWidgets('closes the workspace folders', (tester) async {
        await openPanel(tester, threadId: 'thread-1');
        expect(findFileName('a.csv'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.unfold_less));
        await tester.pumpAndSettle();

        expect(findFileName('a.csv'), findsNothing);
      });

      testWidgets('reads disabled once it has closed them', (tester) async {
        await openPanel(tester, threadId: 'thread-1');

        await tester.tap(find.byIcon(Icons.unfold_less));
        await tester.pumpAndSettle();

        expect(
          find.bySemanticsLabel('Collapse all folders: No folder is open'),
          findsOneWidget,
        );
      });

      testWidgets('leaves the sort bar the full row without folders',
          (tester) async {
        api.nextWorkdirFiles = [
          WorkdirFile(
            filename: 'notes.txt',
            url: Uri.parse('https://example.com/notes.txt'),
          ),
        ];
        await openPanel(tester, threadId: 'thread-1');

        expect(
          tester.getRect(find.byType(FileSortBar)).right,
          panelInnerRight(tester),
        );
      });

      for (final (width, textScale) in [
        (320.0, 1.0),
        (1200.0, 1.0),
        (1200.0, 2.0)
      ]) {
        testWidgets(
            'sits right of the sort bar at its height, '
            '$width wide, text at ${textScale}x', (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await openPanel(
            tester,
            threadId: 'thread-1',
            window: Size(width, 800),
          );

          final bar = tester.getRect(find.byType(FileSortBar));
          final collapse = tester.getRect(find.descendant(
            of: find.byType(CollapseFoldersButton),
            matching: find.byType(InkWell),
          ));
          expect(collapse.height, bar.height);
          expect(collapse.top, bar.top);
          expect(collapse.left - bar.right, SoliplexSpacing.s2);
          expect(collapse.right, panelInnerRight(tester));
        });
      }
    });

    testWidgets('the sort bar stays in view while the lists scroll',
        (tester) async {
      api.nextRoomUploads = [
        for (var i = 0; i < 40; i++) upload('f${'$i'.padLeft(2, '0')}.pdf'),
      ];
      await openPanel(tester);
      final barTop = tester.getTopLeft(find.text('Name')).dy;
      final firstRowTop = tester.getTopLeft(find.text('f00.pdf')).dy;

      await tester.drag(find.text('f00.pdf'), const Offset(0, -2000));
      await tester.pumpAndSettle();

      expect(tester.getTopLeft(find.text('f00.pdf')).dy, lessThan(firstRowTop));
      expect(tester.getTopLeft(find.text('Name')).dy, barTop);
    });

    testWidgets(
        'uploads, workspace files and workspace folders share an icon column',
        (tester) async {
      api
        ..nextThreadUploads = [upload('up.pdf')]
        ..nextWorkdirFiles = [
          WorkdirFile(
            filename: 'notes.txt',
            url: Uri.parse('https://example.com/notes.txt'),
          ),
          WorkdirFile(
            filename: 'reports/a.csv',
            url: Uri.parse('https://example.com/reports/a.csv'),
          ),
        ];
      await openPanel(tester, threadId: 'thread-1');
      double iconLeft(Finder name) => tester
          .getTopLeft(find
              .descendant(
                of: find.ancestor(
                  of: name,
                  matching: find.byType(FileListRow),
                ),
                matching: find.byType(Icon),
              )
              .first)
          .dx;
      final uploadIconLeft = iconLeft(find.text('up.pdf'));

      expect(iconLeft(findFileName('notes.txt')), uploadIconLeft);
      expect(
        tester.getTopLeft(find.byIcon(Icons.folder_open_outlined)).dx,
        uploadIconLeft,
      );
    });

    testWidgets('a stored Modified with no dated entry renders Name A to Z',
        (tester) async {
      await fileSort.setSort(FileSort.newestFirst);
      api.nextRoomUploads = [upload('b.pdf'), upload('a.pdf')];

      await openPanel(tester);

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
        find.bySemanticsLabel(
          'Modified: None of these files has a modified time',
        ),
        findsOneWidget,
      );
      expect(fileSort.sort.value, FileSort.newestFirst);
    });

    testWidgets('tapping Name where a stored Modified fell back gives Z to A',
        (tester) async {
      await fileSort.setSort(FileSort.newestFirst);
      api.nextRoomUploads = [upload('a.pdf'), upload('b.pdf')];
      await openPanel(tester);

      await tapSegment(tester, 'Name');

      expect(rowsInOrder(tester, ['a.pdf', 'b.pdf']), ['b.pdf', 'a.pdf']);
      expect(fileSort.sort.value, FileSort.nameZToA);
    });

    testWidgets('thread uploads follow the chosen order', (tester) async {
      // Name order is the reverse of size order, so only the sort gives
      // b.pdf first.
      api.nextThreadUploads = [
        upload('a.pdf', sizeBytes: 1),
        upload('b.pdf', sizeBytes: 3),
      ];
      await openPanel(tester, threadId: 'thread-1');

      await tapSegment(tester, 'Size');

      expect(rowsInOrder(tester, ['a.pdf', 'b.pdf']), ['b.pdf', 'a.pdf']);
    });
  });

  group('an A2UI form in a thread', () {
    setUpAll(registerLiveSessionFallbacks);

    testWidgets(
        'answers its run and sends what was typed when Submit is tapped',
        (tester) async {
      final stored = StoredHistoryApi()
        ..nextRooms = [Room(id: 'room-1', name: 'Test Room')]
        ..nextThreads = [
          ThreadInfo(
            id: 'thread-1',
            roomId: 'room-1',
            name: 'Test thread',
            createdAt: DateTime(2026, 3, 1),
          ),
        ]
        ..nextCreateRun = RunInfo(
          id: 'run-2',
          threadId: 'thread-1',
          createdAt: DateTime(2026, 3, 1),
        )
        // A run whose only answer is the form.
        ..stored = [
          (
            runId: 'run-1',
            userMessageId: 'u1',
            prompt: 'Ask my name',
            events: [
              RunStartedEvent(threadId: 'thread-1', runId: 'run-1'),
              const ToolCallStartEvent(
                toolCallId: 'call_1',
                toolCallName: 'generate_a2ui',
              ),
              const ToolCallEndEvent(toolCallId: 'call_1'),
              ActivitySnapshotEvent(
                messageId: a2uiSurfaceId,
                activityType: a2uiSurfaceActivityType,
                content: nameFormContent(),
              ),
              RunFinishedEvent(threadId: 'thread-1', runId: 'run-1'),
            ],
          ),
        ];
      final stream = _HeldAgUiStreamClient();
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(ProviderScope(
        overrides: [
          messageExpansionsProvider.overrideWithValue(MessageExpansions()),
        ],
        child: MaterialApp(
          theme: soliplexLightTheme(),
          home: RoomScreen(
            appName: 'Test App',
            serverEntry:
                createTestServerEntry(api: stored, agUiStreamClient: stream),
            roomId: 'room-1',
            threadId: 'thread-1',
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: uploadRegistry,
            downloadRegistry: downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            documentSelections: DocumentSelections(),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('What should I call you?'), findsOneWidget);
      expect(find.text('Run finished without a response'), findsNothing);
      expect(find.text('Report a problem'), findsNothing);

      final field = find.descendant(
        of: find.byType(A2uiSurfaceView),
        matching: find.byType(TextField),
      );
      bool formEnabled() =>
          tester.widget<A2uiSurfaceView>(find.byType(A2uiSurfaceView)).enabled;
      await tester.enterText(field, 'Ada');
      await tester.tap(find.text('Submit'));
      // Not settled: the running turn animates until it ends.
      await tester.pump();
      await tester.pump();

      expect(formEnabled(), isFalse, reason: 'the turn it started is going');
      final runId = stream.inputs.single.runId!;
      stream.events
        ..add(DecodedEvent(
          RunStartedEvent(threadId: 'thread-1', runId: runId),
          const {},
        ))
        ..add(DecodedEvent(
          RunFinishedEvent(threadId: 'thread-1', runId: runId),
          const {},
        ));
      await stream.events.close();
      await tester.pumpAndSettle();
      // The action is now the latest user turn, so the form stays read-only
      // after the turn it started ends.
      expect(formEnabled(), isFalse, reason: 'the user has moved past it');
      expect(find.byType(SendErrorBanner), findsNothing);

      final sent = stream.inputs.single.forwardedProps as Map<String, dynamic>;
      final userAction = (sent['a2uiAction'] as Map)['userAction'] as Map;
      expect(userAction['name'], 'submit_name');
      expect(userAction['context'], {'name': 'Ada'});
    });
  });
}

class _RecordingSink implements LogSink {
  _RecordingSink(this.loggerName);

  final String loggerName;
  final List<LogRecord> records = [];

  @override
  void write(LogRecord record) {
    if (record.loggerName == loggerName) records.add(record);
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}
