import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_agent/soliplex_agent.dart' show Room, ThreadInfo;
import 'package:soliplex_client/soliplex_client.dart'
    show PermissionDeniedException;

import '../../../shared/close_own_route.dart';
import '../../../core/activity_read.dart';
import '../../../core/app_identity.dart';
import '../../../core/routes.dart';
import '../../../shared/mark_read_context_menu.dart';
import '../../../status_message/ui/status_message_banner.dart';
import '../../auth/server_entry.dart';
import '../../auth/server_manager.dart';
import '../../../stores/run_registry.dart';
import '../../../shared/thread_properties_dialog.dart';
import '../../../stores/labels_state.dart';
import '../../../stores/lobby_read_markers.dart'
    show RoomReadMarkers, ServerReadMarkers;
import '../global_threads_state.dart';
import '../lobby_sort_mode.dart';
import '../lobby_state.dart';
import '../lobby_tab.dart';
import '../lobby_view_mode.dart';
import '../room_activity_format.dart';
import '../room_grouping.dart';
import '../room_reloads.dart';
import 'global_threads_view.dart';
import 'labels_view.dart';
import 'room_card.dart';
import 'room_grid_card.dart';
import 'room_grid_layout.dart';
import 'server_sidebar.dart';
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

const double _sidebarWidth = 240;

/// Fixed width of the sort dropdown on wide layouts, so it doesn't stretch to
/// the full row and crowd the view-mode toggle beside it.
const double _sortControlWidth = 184;

final Logger _logger = LogManager.instance.getLogger('soliplex.lobby_screen');

class LobbyScreen extends StatefulWidget {
  const LobbyScreen({
    super.key,
    required this.serverManager,
    required this.identity,
    this.registry,
    this.roomReadMarkers,
    this.serverReadMarkers,
    this.apiResolver,
    this.initialServerId,
    this.threadsState,
    this.roomReloads,
  });

  final ServerManager serverManager;

  /// Brand identity for the sidebar header (logo + app name).
  final AppIdentity identity;

  /// Shared run registry, forwarded to [LobbyState] so a background run
  /// finishing while the user sits in the lobby refreshes the room's unread
  /// dot. Null in tests, where run-completion refresh is not exercised.
  final RunRegistry? registry;

  /// Shared room read markers, forwarded to [LobbyState]. Null in tests, where
  /// each screen gets its own isolated store.
  final RoomReadMarkers? roomReadMarkers;

  /// Shared server read markers, forwarded to [LobbyState]. Null in tests, where
  /// each screen gets its own isolated store.
  final ServerReadMarkers? serverReadMarkers;

  /// Test seam forwarded to [LobbyState]; production uses the default
  /// per-entry API resolver.
  @visibleForTesting
  final ApiResolver? apiResolver;

  /// Server to open selected on arrival (from `/lobby?server=<id>`), overriding
  /// the persisted/first-server default. Ignored when it names no known server.
  final String? initialServerId;

  /// The cross-room thread listing. The lobby module owns one so its pages
  /// and scroll position survive opening a thread and coming back. Null in
  /// tests, where the screen makes and disposes its own.
  final GlobalThreadsState? threadsState;

  /// Room config reloads, owned by the lobby module so they outlive this
  /// screen (see [RoomReloads]). Null in tests, where the screen makes its
  /// own.
  final RoomReloads? roomReloads;

  @override
  State<LobbyScreen> createState() => _LobbyScreenState();
}

class _LobbyScreenState extends State<LobbyScreen> {
  late final LobbyState _state;
  late final GlobalThreadsState _threadsState;
  late final LabelsState _labelsState;
  late final RoomReloads _roomReloads;

  late final void Function() _unfollowThreads;
  late final void Function() _unfollowLabels;

  /// The label the labels tab should highlight, set when a thread's
  /// properties dialog jumps there to edit one. Keyed by server, because
  /// label ids are per server: another server's label may share the id.
  ({String serverId, int labelId})? _highlightedLabel;

  @override
  void initState() {
    super.initState();
    _roomReloads = widget.roomReloads ??
        RoomReloads(
          entryResolver: (id) => widget.serverManager.servers.value[id],
          apiResolver: widget.apiResolver,
        );
    _state = LobbyState(
      serverManager: widget.serverManager,
      apiResolver: widget.apiResolver,
      registry: widget.registry,
      roomReadMarkers: widget.roomReadMarkers,
      serverReadMarkers: widget.serverReadMarkers,
      initialServerId: widget.initialServerId,
      roomReloads: _roomReloads,
    );
    _threadsState = widget.threadsState ??
        GlobalThreadsState(
          entryResolver: (id) => widget.serverManager.servers.value[id],
          apiResolver: widget.apiResolver,
        );
    _labelsState = LabelsState(
      entryResolver: (id) => widget.serverManager.servers.value[id],
      apiResolver: widget.apiResolver,
    );
    _unfollowThreads = _threadsState.follow(
      selection: _state.selectedServerId,
      servers: widget.serverManager.servers,
    );
    _unfollowLabels = _labelsState.follow(
      selection: _state.selectedServerId,
      servers: widget.serverManager.servers,
    );
  }

  @override
  void dispose() {
    _unfollowLabels();
    _unfollowThreads();
    _labelsState.dispose();
    if (widget.threadsState == null) _threadsState.dispose();
    _state.dispose();
    super.dispose();
  }

  void _onAddServer() => context.go(AppRoutes.home);

  void _onDiagnostics() => context.push(AppRoutes.diagnostics);

  void _onVersions() => context.push(AppRoutes.versions);

  void _onPreferences() => context.push(AppRoutes.preferences);

  void _onRoomTap(String serverId, String roomId) {
    final entry = widget.serverManager.servers.value[serverId];
    assert(entry != null, 'Room tap for unknown serverId: $serverId');
    if (entry == null) return;
    // Opening a room does NOT mark it read: the room screen's per-thread rollup
    // owns room read state (a room stays unread while any thread is unread).
    // Marking read here would clobber that and hide genuinely-unread threads.
    context.go(AppRoutes.room(entry.alias, roomId));
  }

  void _onThreadTap(String roomId, String threadId) {
    // The listing holds one server's threads, so the thread is on it.
    final serverId = _threadsState.serverId;
    if (serverId == null) return;
    final entry = widget.serverManager.servers.value[serverId];
    assert(entry != null, 'Thread tap for unknown serverId: $serverId');
    if (entry == null) return;
    context.go(AppRoutes.thread(entry.alias, roomId, threadId));
  }

  Future<void> _onThreadAction(
    ThreadInfo thread,
    ThreadRowAction action,
  ) async {
    switch (action) {
      case ThreadRowAction.properties:
        // The row may be older than the thread: the assistant labels it
        // after its first run.
        final current = await _threadsState.currentProperties(thread);
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (_) => ThreadPropertiesDialog(
            thread: current,
            labels: _labelsState.catalogue,
            onSave: ({
              required name,
              required description,
              required labelIds,
            }) =>
                _threadsState.saveProperties(
              current,
              name: name,
              description: description,
              labelIds: labelIds,
            ),
            // Only offered to someone who has a labels tab to land on.
            onEditLabel: _isLabelAdmin ? _onEditLabel : null,
          ),
        );
      case ThreadRowAction.rename:
        await showDialog<void>(
          context: context,
          builder: (_) => _RenameThreadDialog(
            thread: thread,
            onSave: (name) => _threadsState.rename(thread, name),
          ),
        );
      case ThreadRowAction.delete:
        await showDialog<void>(
          context: context,
          builder: (_) => _DeleteThreadDialog(
            thread: thread,
            onDelete: () => _threadsState.delete(thread),
          ),
        );
    }
  }

  /// Whether the selected server lets this user curate labels.
  bool get _isLabelAdmin {
    final serverId = _state.selectedServerId.value;
    return serverId != null && (_state.labelAdmins.value[serverId] ?? false);
  }

  /// Jumps to the labels tab and opens [labelId]'s editor, leaving its row
  /// highlighted once the editor closes.
  Future<void> _onEditLabel(int labelId) async {
    final serverId = _labelsState.serverId;
    if (serverId == null) return;
    setState(
      () => _highlightedLabel = (serverId: serverId, labelId: labelId),
    );
    _state.setActiveTab(LobbyTab.labels);

    final label = _labelsState.catalogue.value
        .where((label) => label.id == labelId)
        .firstOrNull;
    if (label == null) return;
    await showDialog<void>(
      context: context,
      builder: (_) => LabelEditorDialog(state: _labelsState, existing: label),
    );
  }

  void _onTabChanged(LobbyTab tab) {
    // The highlight marks where a jump landed; once the user moves on,
    // it would only point at a row they are no longer looking for.
    if (tab != LobbyTab.labels && _highlightedLabel != null) {
      setState(() => _highlightedLabel = null);
    }
    _state.setActiveTab(tab);
  }

  void _onInfoTap(String serverId, String roomId) {
    final entry = widget.serverManager.servers.value[serverId];
    assert(entry != null, 'Info tap for unknown serverId: $serverId');
    if (entry == null) return;
    context.push(AppRoutes.roomInfo(entry.alias, roomId));
  }

  void _onSignIn(String serverId) {
    final entry = widget.serverManager.servers.value[serverId];
    assert(entry != null, 'Sign-in tap for unknown serverId: $serverId');
    if (entry == null) return;
    context.go(
      AppRoutes.homeWithUrl(
        entry.serverUrl.toString(),
        returnTo: AppRoutes.lobby,
      ),
    );
  }

  Future<void> _onReloadRooms(String serverId) async {
    // Named in the message because it may end after the admin has switched
    // to another server.
    var server = serverId;
    ScaffoldMessengerState? messenger;
    try {
      // The app's messenger outlives this screen, so a reload that ends after
      // the user has opened a room still reports how it went.
      messenger = ScaffoldMessenger.of(context);
      server =
          widget.serverManager.servers.value[serverId]?.listLabel ?? serverId;
      final outcome = await _roomReloads.reload(serverId);
      // Queued rather than replacing the current one, which may be another
      // screen's message.
      messenger.showSnackBar(
        SnackBar(content: Text(roomReloadMessage(server, outcome))),
      );
    } catch (e, st) {
      // Every failure of the request becomes an outcome, so what lands here
      // is a fault around it: no entry for the server, an effect of marking
      // the session expired, or a fault once the request had ended. This
      // catch cannot tell them apart, and after the last the rooms may have
      // reloaded, so it reports the reload as unconfirmed. A fault here may
      // carry anything, so only its shape is logged.
      _logger.error(
        'A room reload ended without an outcome',
        stackTrace: st,
        attributes: {'serverId': serverId, 'failure': describeFailure(e)},
      );
      messenger?.showSnackBar(
        SnackBar(
          content: Text(roomReloadMessage(server, const RoomReloadFailed())),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final servers = widget.serverManager.servers.watch(context);
    final roomsByServer = _state.roomsByServer.watch(context);
    final viewMode = _state.viewMode.watch(context);
    final searchQuery = _state.searchQuery.watch(context);
    final selectedServerId = _state.selectedServerId.watch(context);
    final sortMode = _state.sortMode.watch(context);
    final roomActivity = _state.roomActivity.watch(context);
    final roomReadMarkers = _state.roomReadMarkers.watch(context);
    final serverReadMarkers = _state.serverReadMarkers.watch(context);
    final activityLoading = _state.activityLoading.watch(context);
    final activeTab = _state.activeTab.watch(context);
    final labelAdmins = _state.labelAdmins.watch(context);
    final reloadingRooms = _roomReloads.reloading.watch(context);

    // Non-administrators get no labels tab at all rather than a
    // read-only one: every control on it is an administrator action, and
    // the catalogue stays discoverable through the '@label' autocomplete
    // and a thread's properties.
    final isAdmin =
        selectedServerId != null && (labelAdmins[selectedServerId] ?? false);

    // Reloading room configs is an administrator action too, gated by the
    // same verdict as the labels tab.
    final reloadRoomsButton = isAdmin
        ? _ReloadRoomsButton(
            busy: reloadingRooms.contains(selectedServerId),
            onPressed: () => _onReloadRooms(selectedServerId),
          )
        : null;

    final tabsSection = LobbyTabsSection(
      tabs: visibleLobbyTabs(isAdmin: isAdmin),
      activeTab: activeTab,
      onTabChanged: _onTabChanged,
      threads: _threadsState,
      labels: _labelsState,
      onThreadTap: _onThreadTap,
      onThreadAction: _onThreadAction,
      onSignIn: () {
        final serverId = _threadsState.serverId;
        if (serverId != null) _onSignIn(serverId);
      },
      selectedLabelId: _highlightedLabel?.serverId == selectedServerId
          ? _highlightedLabel?.labelId
          : null,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        // Persistent sidebar / two-pane layout is a desktop affordance; the
        // tablet band (600–840) uses the drawer, per the design spec.
        final isWide = constraints.maxWidth >= SoliplexBreakpoints.desktop;
        return isWide
            ? _WideLayout(
                servers: servers,
                identity: widget.identity,
                roomsByServer: roomsByServer,
                viewMode: viewMode,
                onViewModeChanged: _state.setViewMode,
                searchQuery: searchQuery,
                onSearchChanged: _state.setSearchQuery,
                sortMode: sortMode,
                onSortModeChanged: _state.setSortMode,
                roomActivity: roomActivity,
                roomReadMarkers: roomReadMarkers,
                serverReadMarkers: serverReadMarkers,
                activityLoading: activityLoading,
                selectedServerId: selectedServerId,
                onSelectServer: _state.selectServer,
                onMarkServerRead: _state.markServerRead,
                serverManager: widget.serverManager,
                onAddServer: _onAddServer,
                onDiagnostics: _onDiagnostics,
                onVersions: _onVersions,
                onPreferences: _onPreferences,
                onRoomTap: _onRoomTap,
                onMarkRoomRead: _state.markRoomRead,
                onInfoTap: _onInfoTap,
                onSignIn: _onSignIn,
                tabsSection: tabsSection,
                reloadRoomsButton: reloadRoomsButton,
              )
            : _NarrowLayout(
                servers: servers,
                identity: widget.identity,
                roomsByServer: roomsByServer,
                viewMode: viewMode,
                onViewModeChanged: _state.setViewMode,
                searchQuery: searchQuery,
                onSearchChanged: _state.setSearchQuery,
                sortMode: sortMode,
                onSortModeChanged: _state.setSortMode,
                roomActivity: roomActivity,
                roomReadMarkers: roomReadMarkers,
                serverReadMarkers: serverReadMarkers,
                activityLoading: activityLoading,
                selectedServerId: selectedServerId,
                onSelectServer: _state.selectServer,
                onMarkServerRead: _state.markServerRead,
                serverManager: widget.serverManager,
                onAddServer: _onAddServer,
                onDiagnostics: _onDiagnostics,
                onVersions: _onVersions,
                onPreferences: _onPreferences,
                onRoomTap: _onRoomTap,
                onMarkRoomRead: _state.markRoomRead,
                onInfoTap: _onInfoTap,
                onSignIn: _onSignIn,
                tabsSection: tabsSection,
                reloadRoomsButton: reloadRoomsButton,
              );
      },
    );
  }
}

class _WideLayout extends StatelessWidget {
  const _WideLayout({
    required this.servers,
    required this.identity,
    required this.roomsByServer,
    required this.viewMode,
    required this.onViewModeChanged,
    required this.searchQuery,
    required this.onSearchChanged,
    required this.sortMode,
    required this.onSortModeChanged,
    required this.roomActivity,
    required this.roomReadMarkers,
    required this.serverReadMarkers,
    required this.activityLoading,
    required this.selectedServerId,
    required this.onSelectServer,
    required this.onMarkServerRead,
    required this.serverManager,
    required this.onAddServer,
    required this.onDiagnostics,
    required this.onVersions,
    required this.onPreferences,
    required this.onRoomTap,
    required this.onMarkRoomRead,
    required this.onInfoTap,
    required this.onSignIn,
    required this.tabsSection,
    this.reloadRoomsButton,
  });

  final LobbyTabsSection tabsSection;

  /// The administrator's room-reload control, or null for anyone else.
  final Widget? reloadRoomsButton;
  final Map<String, ServerEntry> servers;
  final AppIdentity identity;
  final Map<String, ServerRooms> roomsByServer;
  final LobbyViewMode viewMode;
  final void Function(LobbyViewMode) onViewModeChanged;
  final String searchQuery;
  final void Function(String) onSearchChanged;
  final LobbySortMode sortMode;
  final void Function(LobbySortMode) onSortModeChanged;
  final Map<RoomActivityKey, DateTime?> roomActivity;
  final Map<RoomActivityKey, DateTime> roomReadMarkers;
  final Map<String, DateTime> serverReadMarkers;
  final bool activityLoading;
  final String? selectedServerId;
  final void Function(String serverId) onSelectServer;
  final void Function(String serverId) onMarkServerRead;
  final ServerManager serverManager;
  final VoidCallback onAddServer;
  final VoidCallback onDiagnostics;
  final VoidCallback onVersions;
  final VoidCallback onPreferences;
  final void Function(String serverId, String roomId) onRoomTap;
  final void Function(String serverId, String roomId) onMarkRoomRead;
  final void Function(String serverId, String roomId) onInfoTap;
  final void Function(String serverId) onSignIn;

  @override
  Widget build(BuildContext context) {
    // No AppBar in this two-pane layout, so SafeArea keeps the sidebar and
    // room pane clear of the status bar, home indicator, and side notches.
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            SizedBox(
              width: _sidebarWidth,
              child: ServerSidebar(
                servers: servers,
                serverManager: serverManager,
                identity: identity,
                selectedServerId: selectedServerId,
                onSelectServer: onSelectServer,
                onSignIn: onSignIn,
                onMarkServerRead: onMarkServerRead,
                onAddServer: onAddServer,
                onDiagnostics: onDiagnostics,
                onVersions: onVersions,
                onPreferences: onPreferences,
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: _RoomContent(
                roomsByServer: roomsByServer,
                servers: servers,
                viewMode: viewMode,
                onViewModeChanged: onViewModeChanged,
                searchQuery: searchQuery,
                onSearchChanged: onSearchChanged,
                sortMode: sortMode,
                onSortModeChanged: onSortModeChanged,
                roomActivity: roomActivity,
                roomReadMarkers: roomReadMarkers,
                serverReadMarkers: serverReadMarkers,
                activityLoading: activityLoading,
                selectedServerId: selectedServerId,
                onRoomTap: onRoomTap,
                onMarkRoomRead: onMarkRoomRead,
                onInfoTap: onInfoTap,
                onAddServer: onAddServer,
                onSignIn: onSignIn,
                tabsSection: tabsSection,
                reloadRoomsButton: reloadRoomsButton,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NarrowLayout extends StatelessWidget {
  const _NarrowLayout({
    required this.servers,
    required this.identity,
    required this.roomsByServer,
    required this.viewMode,
    required this.onViewModeChanged,
    required this.searchQuery,
    required this.onSearchChanged,
    required this.sortMode,
    required this.onSortModeChanged,
    required this.roomActivity,
    required this.roomReadMarkers,
    required this.serverReadMarkers,
    required this.activityLoading,
    required this.selectedServerId,
    required this.onSelectServer,
    required this.onMarkServerRead,
    required this.serverManager,
    required this.onAddServer,
    required this.onDiagnostics,
    required this.onVersions,
    required this.onPreferences,
    required this.onRoomTap,
    required this.onMarkRoomRead,
    required this.onInfoTap,
    required this.onSignIn,
    required this.tabsSection,
    this.reloadRoomsButton,
  });

  final LobbyTabsSection tabsSection;

  /// The administrator's room-reload control, or null for anyone else.
  final Widget? reloadRoomsButton;
  final Map<String, ServerEntry> servers;
  final AppIdentity identity;
  final Map<String, ServerRooms> roomsByServer;
  final LobbyViewMode viewMode;
  final void Function(LobbyViewMode) onViewModeChanged;
  final String searchQuery;
  final void Function(String) onSearchChanged;
  final LobbySortMode sortMode;
  final void Function(LobbySortMode) onSortModeChanged;
  final Map<RoomActivityKey, DateTime?> roomActivity;
  final Map<RoomActivityKey, DateTime> roomReadMarkers;
  final Map<String, DateTime> serverReadMarkers;
  final bool activityLoading;
  final String? selectedServerId;
  final void Function(String serverId) onSelectServer;
  final void Function(String serverId) onMarkServerRead;
  final ServerManager serverManager;
  final VoidCallback onAddServer;
  final VoidCallback onDiagnostics;
  final VoidCallback onVersions;
  final VoidCallback onPreferences;
  final void Function(String serverId, String roomId) onRoomTap;
  final void Function(String serverId, String roomId) onMarkRoomRead;
  final void Function(String serverId, String roomId) onInfoTap;
  final void Function(String serverId) onSignIn;

  @override
  Widget build(BuildContext context) {
    final selectedEntry =
        selectedServerId == null ? null : servers[selectedServerId];
    return Scaffold(
      appBar: AppBar(
        leading: Builder(
          builder: (context) => IconButton(
            icon: const Icon(Icons.menu),
            onPressed: () => Scaffold.of(context).openDrawer(),
          ),
        ),
        // Name the selected server on the menu-button row rather than in a
        // header row of its own below the bar. The drawer holds the sidebar,
        // so the bar would otherwise carry only the menu button.
        title: selectedEntry == null
            ? null
            : Text(
                // A name when the server publishes one, else its address with
                // the scheme dropped — matching the room header's server line
                // (issue #485).
                selectedEntry.listLabel,
                style: Theme.of(context).textTheme.titleMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
      ),
      drawer: Drawer(
        // A Drawer adds no inset of its own, so SafeArea keeps the brand
        // header and account bar clear of the status bar and home indicator.
        child: SafeArea(
          // Builder gives a context under this Scaffold so selecting a server
          // can close the drawer before revealing its rooms.
          child: Builder(
            builder: (drawerContext) => ServerSidebar(
              servers: servers,
              serverManager: serverManager,
              identity: identity,
              selectedServerId: selectedServerId,
              onSelectServer: (id) {
                onSelectServer(id);
                Scaffold.of(drawerContext).closeDrawer();
              },
              onSignIn: onSignIn,
              onMarkServerRead: onMarkServerRead,
              onAddServer: onAddServer,
              onDiagnostics: onDiagnostics,
              onVersions: onVersions,
              onPreferences: onPreferences,
            ),
          ),
        ),
      ),
      // The AppBar consumes the top inset; SafeArea adds the bottom (home
      // indicator) and side guards so the room list clears those edges.
      body: SafeArea(
        top: false,
        child: _RoomContent(
          roomsByServer: roomsByServer,
          servers: servers,
          viewMode: viewMode,
          onViewModeChanged: onViewModeChanged,
          searchQuery: searchQuery,
          onSearchChanged: onSearchChanged,
          sortMode: sortMode,
          onSortModeChanged: onSortModeChanged,
          roomActivity: roomActivity,
          roomReadMarkers: roomReadMarkers,
          serverReadMarkers: serverReadMarkers,
          activityLoading: activityLoading,
          selectedServerId: selectedServerId,
          onRoomTap: onRoomTap,
          onMarkRoomRead: onMarkRoomRead,
          onInfoTap: onInfoTap,
          onAddServer: onAddServer,
          onSignIn: onSignIn,
          tabsSection: tabsSection,
          reloadRoomsButton: reloadRoomsButton,
        ),
      ),
    );
  }
}

class _RoomContent extends StatelessWidget {
  const _RoomContent({
    required this.roomsByServer,
    required this.servers,
    required this.viewMode,
    required this.onViewModeChanged,
    required this.searchQuery,
    required this.onSearchChanged,
    required this.sortMode,
    required this.onSortModeChanged,
    required this.roomActivity,
    required this.roomReadMarkers,
    required this.serverReadMarkers,
    required this.activityLoading,
    required this.selectedServerId,
    required this.onRoomTap,
    required this.onMarkRoomRead,
    required this.onInfoTap,
    required this.onAddServer,
    required this.onSignIn,
    required this.tabsSection,
    this.reloadRoomsButton,
  });

  final LobbyTabsSection tabsSection;

  /// The administrator's room-reload control, or null for anyone else.
  final Widget? reloadRoomsButton;

  final Map<String, ServerRooms> roomsByServer;
  final Map<String, ServerEntry> servers;
  final LobbyViewMode viewMode;
  final void Function(LobbyViewMode) onViewModeChanged;
  final String searchQuery;
  final void Function(String) onSearchChanged;
  final LobbySortMode sortMode;
  final void Function(LobbySortMode) onSortModeChanged;
  final Map<RoomActivityKey, DateTime?> roomActivity;
  final Map<RoomActivityKey, DateTime> roomReadMarkers;
  final Map<String, DateTime> serverReadMarkers;
  final bool activityLoading;
  final String? selectedServerId;
  final void Function(String serverId, String roomId) onRoomTap;
  final void Function(String serverId, String roomId) onMarkRoomRead;
  final void Function(String serverId, String roomId) onInfoTap;
  final VoidCallback onAddServer;
  final void Function(String serverId) onSignIn;

  @override
  Widget build(BuildContext context) {
    if (servers.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('No servers connected'),
            const SizedBox(height: SoliplexSpacing.s4),
            SoliplexButton.filled(
              onPressed: onAddServer,
              child: const Text('Add Server'),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // At tablet width and up the pane is "wide": the controls show the
        // roomier labelled sort dropdown and the list/grid toggle, and the
        // persisted view mode is honoured. Below it the sort collapses to an
        // icon, the toggle is hidden, and the view is forced to list. Grid
        // availability equals width today; a future grid-disable flag would
        // AND into this.
        final isWide = constraints.maxWidth >= SoliplexBreakpoints.tablet;
        final effectiveViewMode = isWide ? viewMode : LobbyViewMode.list;
        final selectedEntry =
            selectedServerId == null ? null : servers[selectedServerId];
        return Column(
          children: [
            // The selected server is named in the AppBar (narrow) or the
            // always-visible sidebar (wide), so no in-pane title band is
            // needed — it would just repeat what's already on screen.
            if (selectedEntry != null)
              StatusMessageBanner(
                key: ValueKey(selectedEntry.serverUrl),
                baseUrl: selectedEntry.serverUrl,
                client: selectedEntry.httpClient,
                serverLabel: selectedEntry.displayName,
              ),
            // The tabs are sections of the selected server: the threads
            // tab aggregates that server's rooms, not every server's.
            LobbyTabBar(
              tabs: tabsSection.tabs,
              activeIndex: tabsSection.activeIndex,
              onTabChanged: tabsSection.onTabChanged,
            ),
            if (tabsSection.tabs[tabsSection.activeIndex] == LobbyTab.rooms)
              Padding(
                // A non-scrolling bottom gap (matching the list's item
                // spacing) so scrolled room titles/descriptions keep a gutter
                // under the filter row instead of butting flush against it
                // (issue #464). The ListView's own top padding scrolls away,
                // so the gap has to live here, outside the scroll view.
                padding: const EdgeInsets.fromLTRB(SoliplexSpacing.s4,
                    SoliplexSpacing.s2, SoliplexSpacing.s4, SoliplexSpacing.s3),
                child: _LobbyControls(
                  viewMode: viewMode,
                  onViewModeChanged: onViewModeChanged,
                  isWide: isWide,
                  searchQuery: searchQuery,
                  onSearchChanged: onSearchChanged,
                  sortMode: sortMode,
                  onSortModeChanged: onSortModeChanged,
                  sortLoading: activityLoading,
                  reloadRoomsButton: reloadRoomsButton,
                ),
              ),
            Expanded(
              // IndexedStack rather than a conditional so each tab keeps its
              // scroll position when the user flips between them — the
              // threads list may be many pages deep by then.
              child: IndexedStack(
                index: tabsSection.activeIndex,
                sizing: StackFit.expand,
                children: [
                  for (final tab in tabsSection.tabs)
                    switch (tab) {
                      LobbyTab.rooms =>
                        _buildSelectedServer(context, effectiveViewMode),
                      LobbyTab.threads => GlobalThreadsView(
                          // A fresh view per server, so a switch clears the
                          // search box with the filter it typed.
                          key: ValueKey(tabsSection.threads.serverId),
                          state: tabsSection.threads,
                          labels: tabsSection.labels,
                          roomNames: _roomNames(),
                          onThreadTap: tabsSection.onThreadTap,
                          onThreadAction: tabsSection.onThreadAction,
                          onSignIn: tabsSection.onSignIn,
                        ),
                      LobbyTab.labels => LabelsView(
                          state: tabsSection.labels,
                          selectedLabelId: tabsSection.selectedLabelId,
                        ),
                    },
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// Display names for the selected server's rooms, keyed by id.
  ///
  /// The threads listing only knows a thread's room id; the names are
  /// already loaded here, so resolving them locally avoids asking the
  /// backend to repeat itself on every page.
  Map<String, String> _roomNames() {
    final id = selectedServerId;
    if (id == null) return const {};
    final serverRooms = roomsByServer[id];
    if (serverRooms is! RoomsLoaded) return const {};
    return {
      for (final room in serverRooms.rooms) room.id: room.name,
    };
  }

  Widget _buildSelectedServer(BuildContext context, LobbyViewMode viewMode) {
    final id = selectedServerId;
    // No selection yet — the persisted choice loads asynchronously on launch.
    // Show the same loading indicator the rooms-loading state uses so cold
    // start reads as spinner -> rooms with no flash of a blank pane.
    if (id == null) {
      return const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: SoliplexSpacing.s4),
            child: LinearProgressIndicator(),
          ),
        ],
      );
    }
    // Every server in the set has a room state by the time it can be selected:
    // _onServersChanged fetches (-> RoomsLoading) for a connected server, and
    // its synchronous auth-subscription fire routes a not-connected one through
    // _onAuthChanged (-> RoomsExpired / RoomsSignedOut). A missing entry should
    // not happen; assert in debug and fall back to a blank pane in release
    // rather than throwing in front of the user.
    final serverRooms = roomsByServer[id];
    if (serverRooms == null) {
      assert(false, 'Selected server "$id" has no room state');
      return const SizedBox.shrink();
    }

    return ListView(
      // The sidebar names the selected server, so the pane omits an address
      // heading; the top padding stands in for it.
      padding: const EdgeInsets.only(top: SoliplexSpacing.s2),
      children: [
        _ServerSection(
          serverId: id,
          serverRooms: serverRooms,
          viewMode: viewMode,
          searchQuery: searchQuery,
          sortMode: sortMode,
          roomActivity: roomActivity,
          roomReadMarkers: roomReadMarkers,
          serverReadMarkers: serverReadMarkers,
          onRoomTap: onRoomTap,
          onMarkRoomRead: onMarkRoomRead,
          onInfoTap: onInfoTap,
          onSignIn: onSignIn,
        ),
      ],
    );
  }
}

/// The lobby's control row: a room-name filter, a sort control, and the
/// view-mode toggle.
///
/// Stateful so the search field's [TextEditingController] survives the
/// signal-driven rebuilds (every keystroke updates the query signal) and
/// the wide/narrow layout switch. Below the tablet width the sort control
/// collapses to an icon button and the toggle is hidden.
class _LobbyControls extends StatefulWidget {
  const _LobbyControls({
    required this.viewMode,
    required this.onViewModeChanged,
    required this.isWide,
    required this.searchQuery,
    required this.onSearchChanged,
    required this.sortMode,
    required this.onSortModeChanged,
    required this.sortLoading,
    this.reloadRoomsButton,
  });

  final LobbyViewMode viewMode;
  final void Function(LobbyViewMode) onViewModeChanged;

  /// Whether the pane is at tablet width or wider — drives the roomier
  /// labelled sort dropdown and the list/grid toggle together.
  final bool isWide;
  final String searchQuery;
  final void Function(String) onSearchChanged;
  final LobbySortMode sortMode;
  final void Function(LobbySortMode) onSortModeChanged;
  final bool sortLoading;

  /// The administrator's room-reload control, or null for anyone else.
  final Widget? reloadRoomsButton;

  @override
  State<_LobbyControls> createState() => _LobbyControlsState();
}

class _LobbyControlsState extends State<_LobbyControls> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.searchQuery)
      ..addListener(_handleChanged);
  }

  void _handleChanged() {
    widget.onSearchChanged(_controller.text);
    // Refresh the clear-button affordance as the field empties/fills.
    setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_handleChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final search = SoliplexInput(
      controller: _controller,
      hintText: 'Filter rooms',
      leadingIcon: const Icon(Icons.search),
      textInputAction: TextInputAction.search,
      trailingIcon: _controller.text.isEmpty
          ? null
          : IconButton(
              icon: const Icon(Icons.clear),
              tooltip: 'Clear filter',
              onPressed: _controller.clear,
            ),
    );
    // "Recent activity" orders rooms by their last activity, which the backend
    // reports via a stats fetch that may still be in flight, so the ordering
    // can take a moment to populate; the dropdown stays live (so the user can
    // switch back) and a small spinner sits beside it while that fetch runs.
    final sort = SoliplexDropdown<LobbySortMode>(
      leadingIcon: const Icon(Icons.sort),
      initialValue: widget.sortMode,
      onSelected: (mode) =>
          widget.onSortModeChanged(mode ?? LobbySortMode.none),
      entries: [
        for (final (mode, label) in _sortOptions)
          SoliplexDropdownEntry(value: mode, label: label),
      ],
    );
    final busy = widget.sortLoading &&
            (widget.sortMode == LobbySortMode.recentActivity ||
                widget.sortMode == LobbySortMode.unreadFirst)
        ? const Padding(
            padding: EdgeInsets.only(left: SoliplexSpacing.s2),
            child: SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        : const SizedBox.shrink();
    final reloadRoomsButton = widget.reloadRoomsButton;

    // The roomier labelled sort and the list/grid toggle appear together at
    // tablet width and up (isWide). Below it the sort collapses to an icon
    // button sharing the search row and the toggle is hidden — one breakpoint
    // drives both, so they flip at the same point.
    if (widget.isWide) {
      return Row(
        children: [
          Expanded(child: search),
          const SizedBox(width: SoliplexSpacing.s3),
          SizedBox(width: _sortControlWidth, child: sort),
          busy,
          const SizedBox(width: SoliplexSpacing.s3),
          _ViewModeToggle(
            viewMode: widget.viewMode,
            onChanged: widget.onViewModeChanged,
          ),
          if (reloadRoomsButton != null) ...[
            const SizedBox(width: SoliplexSpacing.s2),
            reloadRoomsButton,
          ],
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: search),
        const SizedBox(width: SoliplexSpacing.s2),
        _CompactSortButton(
          sortMode: widget.sortMode,
          onSortModeChanged: widget.onSortModeChanged,
        ),
        busy,
        if (reloadRoomsButton != null) reloadRoomsButton,
      ],
    );
  }
}

/// Reloads the selected server's room configs. Holds its slot while a reload
/// runs, showing a spinner in place of the glyph so the row does not shift.
class _ReloadRoomsButton extends StatelessWidget {
  const _ReloadRoomsButton({required this.busy, required this.onPressed});

  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Reload room configs',
      onPressed: busy ? null : onPressed,
      icon: busy
          ? const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.sync),
    );
  }
}

/// What the lobby tells an administrator once a room reload has ended.
@visibleForTesting
String roomReloadMessage(String server, RoomReloadOutcome outcome) {
  final message = switch (outcome) {
    RoomsReloaded(:final delta) when delta.isEmpty =>
      'Room configs are already up to date',
    RoomsReloaded(:final delta) => 'Rooms reloaded: ${[
        if (delta.added.isNotEmpty) '${delta.added.length} added',
        if (delta.removed.isNotEmpty) '${delta.removed.length} removed',
        if (delta.changed.isNotEmpty) '${delta.changed.length} changed',
      ].join(', ')}',
    RoomReloadNeedsRestart() => 'This server runs several workers and '
        'cannot reload rooms in place. Restart it to pick up room changes.',
    RoomReloadRefused() => 'The server refused to reload rooms',
    RoomReloadSignedOut() => 'Sign in again to reload rooms',
    RoomReloadUnsupported() => 'This server cannot reload rooms. '
        'Restart it to pick up room changes.',
    RoomReloadUnreadable() => "The server's reply could not be read; "
        'the rooms may have been reloaded.',
    RoomReloadFailed() => 'Could not confirm the rooms were reloaded',
  };
  return '$server: $message';
}

class _ViewModeToggle extends StatelessWidget {
  const _ViewModeToggle({required this.viewMode, required this.onChanged});

  final LobbyViewMode viewMode;
  final void Function(LobbyViewMode) onChanged;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<LobbyViewMode>(
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(
          value: LobbyViewMode.list,
          icon: Icon(Icons.view_list),
          tooltip: 'List view',
        ),
        ButtonSegment(
          value: LobbyViewMode.grid,
          icon: Icon(Icons.grid_view),
          tooltip: 'Grid view',
        ),
      ],
      selected: {viewMode},
      onSelectionChanged: (selection) => onChanged(selection.first),
    );
  }
}

/// The lobby's sort options as (mode, label) pairs, shared by the wide-layout
/// labelled dropdown and the phone [_CompactSortButton] so the two can't drift.
const _sortOptions = <(LobbySortMode, String)>[
  (LobbySortMode.none, 'None'),
  (LobbySortMode.recentActivity, 'Recent'),
  (LobbySortMode.unreadFirst, 'Unread'),
];

/// Compact sort control for phone layouts: an icon button that opens a menu of
/// the sort options, so sorting can share the search row instead of claiming a
/// full-width dropdown on a line of its own. The wide layout keeps the labelled
/// [SoliplexDropdown]. The glyph tints to `primary` while a non-default sort is
/// active, so the current ordering reads at a glance without opening the menu.
class _CompactSortButton extends StatelessWidget {
  const _CompactSortButton({
    required this.sortMode,
    required this.onSortModeChanged,
  });

  final LobbySortMode sortMode;
  final void Function(LobbySortMode) onSortModeChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = sortMode != LobbySortMode.none;
    return PopupMenuButton<LobbySortMode>(
      icon: Icon(
        Icons.sort,
        color: active ? scheme.primary : scheme.onSurfaceVariant,
      ),
      tooltip: 'Sort rooms',
      onSelected: onSortModeChanged,
      itemBuilder: (context) => [
        for (final (mode, label) in _sortOptions)
          CheckedPopupMenuItem(
            value: mode,
            checked: sortMode == mode,
            child: Text(label),
          ),
      ],
    );
  }
}

class _ServerSection extends StatelessWidget {
  const _ServerSection({
    required this.serverId,
    required this.serverRooms,
    required this.viewMode,
    required this.searchQuery,
    required this.sortMode,
    required this.roomActivity,
    required this.roomReadMarkers,
    required this.serverReadMarkers,
    required this.onRoomTap,
    required this.onMarkRoomRead,
    required this.onInfoTap,
    required this.onSignIn,
  });

  final String serverId;
  final ServerRooms serverRooms;
  final LobbyViewMode viewMode;
  final String searchQuery;
  final LobbySortMode sortMode;
  final Map<RoomActivityKey, DateTime?> roomActivity;
  final Map<RoomActivityKey, DateTime> roomReadMarkers;
  final Map<String, DateTime> serverReadMarkers;
  final void Function(String serverId, String roomId) onRoomTap;
  final void Function(String serverId, String roomId) onMarkRoomRead;
  final void Function(String serverId, String roomId) onInfoTap;
  final void Function(String serverId) onSignIn;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        switch (serverRooms) {
          RoomsLoading() => const Padding(
              padding: EdgeInsets.symmetric(horizontal: SoliplexSpacing.s4),
              child: LinearProgressIndicator(),
            ),
          RoomsFailed(:final error) => Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: SoliplexSpacing.s4),
              child: SelectableText(switch (error) {
                PermissionDeniedException() =>
                  "You don't have permission to view rooms on this server.",
                _ => 'Failed to load rooms: $error',
              }),
            ),
          RoomsLoaded(:final rooms) => _buildRooms(context, rooms),
          RoomsExpired() => _reauthPanel(
              context,
              title: 'Session expired',
              body: 'Sign in again to view rooms on this server.',
            ),
          RoomsSignedOut() => _reauthPanel(
              context,
              title: 'Signed out',
              body: 'Sign in to view rooms on this server.',
            ),
        },
      ],
    );
  }

  /// Inline panel for a not-connected server: a heading, a one-line
  /// explanation, and a button that routes to the server's sign-in flow.
  Widget _reauthPanel(
    BuildContext context, {
    required String title,
    required String body,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: SoliplexSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: SoliplexSpacing.s1),
          Text(body, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: SoliplexSpacing.s3),
          SoliplexButton.filled(
            onPressed: () => onSignIn(serverId),
            child: const Text('Sign in'),
          ),
        ],
      ),
    );
  }

  Widget _buildRooms(BuildContext context, List<Room> rooms) {
    final query = searchQuery.trim().toLowerCase();
    final matches = query.isEmpty
        ? rooms
        : rooms
            .where((room) => room.name.toLowerCase().contains(query))
            .toList();

    if (matches.isEmpty) {
      // A server with no rooms and no active filter renders nothing, as
      // before. The "no matches" copy is reserved for an active filter.
      if (query.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.fromLTRB(
            SoliplexSpacing.s4, 0, SoliplexSpacing.s4, SoliplexSpacing.s2),
        child: Text(
          'No rooms match "${searchQuery.trim()}".',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        ),
      );
    }

    return switch (sortMode) {
      LobbySortMode.none => _buildBlock(context, matches),
      LobbySortMode.recentActivity => _buildRecencyGroups(context, matches),
      LobbySortMode.unreadFirst => _buildUnreadGroups(context, matches),
    };
  }

  /// Sorts [rooms] by recency and groups them under "Today / Yesterday / …"
  /// date-bucket headers, like an LLM chat history.
  Widget _buildRecencyGroups(BuildContext context, List<Room> rooms) {
    final ordered = sortRoomsByRecency(rooms, _activityFor);
    final groups = <ActivityBucket, List<Room>>{};
    for (final room in ordered) {
      (groups[bucketFor(_activityFor(room))] ??= []).add(room);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final bucket in ActivityBucket.values)
          if (groups[bucket] case final bucketRooms?) ...[
            _GroupHeader(label: bucket.label),
            _buildBlock(context, bucketRooms),
          ],
      ],
    );
  }

  /// Splits [rooms] into an Unread section above a Read section, each
  /// recency-ordered. A section with no rooms renders no header, so an
  /// all-read list shows only "Read" and an all-unread list only "Unread".
  Widget _buildUnreadGroups(BuildContext context, List<Room> rooms) {
    final parts = partitionByUnread(rooms, _isUnread, _activityFor);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (parts.unread.isNotEmpty) ...[
          _GroupHeader(label: 'Unread'),
          _buildBlock(context, parts.unread),
        ],
        if (parts.read.isNotEmpty) ...[
          _GroupHeader(label: 'Read'),
          _buildBlock(context, parts.read),
        ],
      ],
    );
  }

  DateTime? _activityFor(Room room) =>
      roomActivity[(serverId: serverId, roomId: room.id)];

  bool _isUnread(Room room) {
    final key = (serverId: serverId, roomId: room.id);
    return isActivityUnread(
      roomActivity[key],
      latestSeen(roomReadMarkers[key], serverReadMarkers[serverId]),
    );
  }

  /// Renders [rooms] in the active view mode (no grouping).
  Widget _buildBlock(BuildContext context, List<Room> rooms) {
    return switch (viewMode) {
      LobbyViewMode.list => Padding(
          // Match the section heading and the grid's s4 gutter so list rows
          // align with everything around them instead of hugging the edge.
          padding: const EdgeInsets.symmetric(horizontal: SoliplexSpacing.s4),
          child: Column(
            children: [
              for (final room in rooms)
                MarkReadContextMenu(
                  onMarkRead: _isUnread(room)
                      ? () => onMarkRoomRead(serverId, room.id)
                      : null,
                  child: RoomCard(
                    room: room,
                    activityTime: _activityFor(room),
                    isUnread: _isUnread(room),
                    onTap: () => onRoomTap(serverId, room.id),
                    onInfoTap: () => onInfoTap(serverId, room.id),
                  ),
                ),
            ],
          ),
        ),
      LobbyViewMode.grid => _RoomGrid(
          serverId: serverId,
          rooms: rooms,
          activityFor: _activityFor,
          isUnread: _isUnread,
          onRoomTap: onRoomTap,
          onMarkRoomRead: onMarkRoomRead,
          onInfoTap: onInfoTap,
        ),
    };
  }
}

/// Responsive grid of [RoomGridCard]s for a single server's rooms.
///
/// Lives inside the outer room `ListView`, so it lays the cards out as a
/// [Column] of [IntrinsicHeight] rows rather than a nested scrollable grid.
/// Each row stretches its cells with [Expanded] so cards in a row share the
/// tallest one's height. Only the column count comes from [roomGridColumns].
class _RoomGrid extends StatelessWidget {
  const _RoomGrid({
    required this.serverId,
    required this.rooms,
    required this.activityFor,
    required this.isUnread,
    required this.onRoomTap,
    required this.onMarkRoomRead,
    required this.onInfoTap,
  });

  final String serverId;
  final List<Room> rooms;
  final DateTime? Function(Room) activityFor;
  final bool Function(Room) isUnread;
  final void Function(String serverId, String roomId) onRoomTap;
  final void Function(String serverId, String roomId) onMarkRoomRead;
  final void Function(String serverId, String roomId) onInfoTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: SoliplexSpacing.s4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          const spacing = SoliplexSpacing.s3;
          final columns = roomGridColumns(constraints.maxWidth);
          // Lay the cards out as explicit rows rather than a Wrap so each row
          // can be wrapped in an IntrinsicHeight: cards in the same row then
          // share the tallest one's height and read as a regular grid,
          // instead of each sizing to its own text. Cells stretch and the
          // last row is padded with empty slots to keep widths uniform.
          final rows = <Widget>[];
          for (var start = 0; start < rooms.length; start += columns) {
            final end =
                start + columns < rooms.length ? start + columns : rooms.length;
            final rowRooms = rooms.sublist(start, end);
            rows.add(
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < columns; i++) ...[
                      if (i > 0) const SizedBox(width: spacing),
                      Expanded(
                        child: i < rowRooms.length
                            ? MarkReadContextMenu(
                                onMarkRead: isUnread(rowRooms[i])
                                    ? () =>
                                        onMarkRoomRead(serverId, rowRooms[i].id)
                                    : null,
                                child: RoomGridCard(
                                  room: rowRooms[i],
                                  activityTime: activityFor(rowRooms[i]),
                                  isUnread: isUnread(rowRooms[i]),
                                  onTap: () =>
                                      onRoomTap(serverId, rowRooms[i].id),
                                  onInfoTap: () =>
                                      onInfoTap(serverId, rowRooms[i].id),
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }
          return Column(
            children: [
              for (var r = 0; r < rows.length; r++) ...[
                if (r > 0) const SizedBox(height: spacing),
                rows[r],
              ],
            ],
          );
        },
      ),
    );
  }
}

/// A recency-bucket section header: a muted label with a trailing rule, used
/// to separate "Today", "Yesterday", ... groups when sorting by activity.
class _GroupHeader extends StatelessWidget {
  _GroupHeader({required this.label})
      : super(key: ValueKey('lobby-section-header-$label'));

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(SoliplexSpacing.s4, SoliplexSpacing.s3,
          SoliplexSpacing.s4, SoliplexSpacing.s2),
      child: Row(
        children: [
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: SoliplexSpacing.s3),
          const Expanded(child: Divider()),
        ],
      ),
    );
  }
}

/// Renames a thread from the lobby's aggregated listing.
///
/// A separate, smaller dialog than the full properties one: renaming is
/// the common case, and making people wade through a label picker to
/// change a title would be a worse trade than a little duplication.
class _RenameThreadDialog extends StatefulWidget {
  const _RenameThreadDialog({required this.thread, required this.onSave});

  final ThreadInfo thread;

  /// Returns null on success or a reason to show inline.
  final Future<String?> Function(String name) onSave;

  @override
  State<_RenameThreadDialog> createState() => _RenameThreadDialogState();
}

class _RenameThreadDialogState extends State<_RenameThreadDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.thread.name);
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name.addListener(_onChanged);
  }

  @override
  void dispose() {
    _name
      ..removeListener(_onChanged)
      ..dispose();
    super.dispose();
  }

  void _onChanged() => setState(() {});

  bool get _canSubmit => _name.text.trim().isNotEmpty && !_busy;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });

    final reason = await widget.onSave(_name.text.trim());

    if (!mounted) return;
    if (reason == null) {
      closeOwnRoute(context);
      return;
    }
    setState(() {
      _busy = false;
      _error = reason;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Rename thread'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SoliplexInput(
              label: 'Name',
              controller: _name,
              autofocus: true,
              onSubmitted: _canSubmit ? (_) => _submit() : null,
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: SoliplexSpacing.s2),
                child: Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        SoliplexButton.text(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        SoliplexButton.text(
          onPressed: _canSubmit ? _submit : null,
          isLoading: _busy,
          child: const Text('Rename'),
        ),
      ],
    );
  }
}

/// Confirms deleting a thread from the lobby's aggregated listing.
class _DeleteThreadDialog extends StatefulWidget {
  const _DeleteThreadDialog({required this.thread, required this.onDelete});

  final ThreadInfo thread;

  /// Returns null on success or a reason to show inline.
  final Future<String?> Function() onDelete;

  @override
  State<_DeleteThreadDialog> createState() => _DeleteThreadDialogState();
}

class _DeleteThreadDialogState extends State<_DeleteThreadDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });

    final reason = await widget.onDelete();

    if (!mounted) return;
    if (reason == null) {
      closeOwnRoute(context);
      return;
    }
    setState(() {
      _busy = false;
      _error = reason;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name =
        widget.thread.hasName ? widget.thread.name : 'this untitled thread';
    return AlertDialog(
      title: const Text('Delete thread'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Delete "$name"? Its messages go with it.'),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: SoliplexSpacing.s2),
              child: Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
        ],
      ),
      actions: [
        SoliplexButton.text(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        SoliplexButton.text(
          onPressed: _busy ? null : _submit,
          isLoading: _busy,
          intent: ButtonIntent.danger,
          child: const Text('Delete'),
        ),
      ],
    );
  }
}
