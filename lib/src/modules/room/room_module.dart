import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_module.dart';
import '../../core/page_key.dart';
import '../../core/stored_flag.dart';
import '../auth/require_connected_server.dart';
import '../auth/server_manager.dart';
import '../../stores/lobby_read_markers.dart'
    show RoomReadMarkers, ServerReadMarkers;
import 'agent_runtime_manager.dart';
import 'file_sort_preference.dart';
import '../../stores/database_selections.dart';
import '../../stores/document_selections.dart';
import 'message_expansions.dart';
import 'room_providers.dart';
import '../../stores/run_registry.dart';
import 'ui/room_info_screen.dart';
import 'ui/room_screen.dart';
import 'file_downloads_registry.dart';
import 'pdf/pending_quotes.dart';
import 'upload_tracker_registry.dart';
import 'user_switch_teardown.dart';

class RoomAppModule extends AppModule {
  RoomAppModule({
    required this.serverManager,
    required this.runtimeManager,
    required this.registry,
    required this.roomReadMarkers,
    required this.serverReadMarkers,
    required this.documentSelections,
    required this.databaseSelections,
    required this.appName,
    required this.fileSort,
    required this.threadSidebarHidden,
    this.logo,
    this.enableDocumentFilter = false,
  })  : _messageExpansions = MessageExpansions(),
        _uploadRegistry = UploadTrackerRegistry(servers: serverManager.servers),
        _downloadRegistry =
            FileDownloadsRegistry(servers: serverManager.servers),
        _pendingQuotes = PendingQuotesRegistry(servers: serverManager.servers) {
    _userSwitchTeardown = UserSwitchTeardown(
      servers: serverManager.servers,
      runtimeManager: runtimeManager,
      registry: registry,
      uploadRegistry: _uploadRegistry,
      downloadRegistry: _downloadRegistry,
      documentSelections: documentSelections,
      databaseSelections: databaseSelections,
      pendingQuotes: _pendingQuotes,
    );
  }

  final ServerManager serverManager;
  final AgentRuntimeManager runtimeManager;

  /// Shared with the lobby; owned and disposed by `StoresAppModule`, like the
  /// other stores below.
  final RunRegistry registry;

  /// Shared room read markers, also watched by the lobby so a room stamped read
  /// here clears its lobby unread dot immediately.
  final RoomReadMarkers roomReadMarkers;

  /// Shared server read markers, also watched by the lobby. A server marker
  /// floors every room and thread on the server for the rail's unread checks.
  final ServerReadMarkers serverReadMarkers;

  /// Cleared on server removal by the stores' `RemovedServerCleanup`, and on a
  /// user switch by this module's [UserSwitchTeardown].
  final DocumentSelections documentSelections;
  final DatabaseSelections databaseSelections;

  /// The product's own name — the room-info screen's branded header, and the
  /// AI disclaimer under the chat composer.
  final String appName;

  /// The order of every file list. Loading it is the caller's to do; until
  /// it loads, the lists show its default.
  final FileSortPreference fileSort;

  /// Whether the room screen's wide layout hides the thread sidebar. Loading
  /// it is the caller's to do; until it loads, the sidebar shows.
  final StoredFlag threadSidebarHidden;
  final Widget? logo;
  final bool enableDocumentFilter;

  final MessageExpansions _messageExpansions;
  final UploadTrackerRegistry _uploadRegistry;
  final FileDownloadsRegistry _downloadRegistry;
  final PendingQuotesRegistry _pendingQuotes;
  late final UserSwitchTeardown _userSwitchTeardown;

  @override
  String get namespace => 'room';

  @override
  ModuleRoutes build() => ModuleRoutes(
        overrides: [
          messageExpansionsProvider.overrideWithValue(_messageExpansions),
        ],
        routes: [
          GoRoute(
            path: '/room/:serverAlias/:roomId/info',
            redirect: (context, state) => requireConnectedServer(
              serverManager,
              state.pathParameters['serverAlias'],
            ),
            pageBuilder: (context, state) {
              final alias = state.pathParameters['serverAlias']!;
              final entry = serverManager.entryByAlias(alias)!;
              return NoTransitionPage(
                key: locationPageKey(state),
                child: RoomInfoScreen(
                  serverEntry: entry,
                  roomId: state.pathParameters['roomId']!,
                  toolRegistryResolver: runtimeManager.toolRegistryResolver,
                  uploadRegistry: _uploadRegistry,
                  downloadRegistry: _downloadRegistry,
                  fileSort: fileSort,
                  appName: appName,
                  logo: logo,
                ),
              );
            },
          ),
          _buildRoute('/room/:serverAlias/:roomId'),
          _buildRoute('/room/:serverAlias/:roomId/thread/:threadId'),
        ],
      );

  /// One key for every room and thread route, so [RoomScreen] keeps one State
  /// across them. Its didUpdateWidget closes what a room change leaves. These
  /// routes are reached only with `go`: a pushed one could put two pages with
  /// this key on the Navigator.
  static const _roomPageKey = ValueKey<String>('room');

  GoRoute _buildRoute(String path) {
    return GoRoute(
      path: path,
      redirect: (context, state) => requireConnectedServer(
        serverManager,
        state.pathParameters['serverAlias'],
      ),
      pageBuilder: (context, state) {
        final alias = state.pathParameters['serverAlias']!;
        final entry = serverManager.entryByAlias(alias)!;
        return NoTransitionPage(
          key: _roomPageKey,
          child: RoomScreen(
            serverEntry: entry,
            roomId: state.pathParameters['roomId']!,
            threadId: state.pathParameters['threadId'],
            appName: appName,
            runtimeManager: runtimeManager,
            registry: registry,
            uploadRegistry: _uploadRegistry,
            downloadRegistry: _downloadRegistry,
            fileSort: fileSort,
            threadSidebarHidden: threadSidebarHidden,
            enableDocumentFilter: enableDocumentFilter,
            documentSelections: documentSelections,
            databaseSelections: databaseSelections,
            roomReadMarkers: roomReadMarkers,
            serverReadMarkers: serverReadMarkers,
            pendingQuotes: _pendingQuotes,
          ),
        );
      },
    );
  }

  @override
  Future<void> onDispose() async {
    _userSwitchTeardown.dispose();
    await runtimeManager.dispose();
    _uploadRegistry.dispose();
    _downloadRegistry.dispose();
    _pendingQuotes.dispose();
  }
}
