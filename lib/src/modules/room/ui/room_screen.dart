import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart' show A2uiSurfaceView;
import 'package:soliplex_agent/soliplex_agent.dart'
    show AgentSessionState, ContextLevel, ContextUsage, ThreadInfo, ThreadKey;
import 'package:soliplex_client/soliplex_client.dart'
    show
        AuthException,
        CancelToken,
        FeedbackType,
        FileUpload,
        MalformedResponseException,
        MessageState,
        PermissionDeniedException,
        RagDatabaseScope,
        RagDocument,
        ReconnectFailed,
        ReconnectStatus,
        Reconnected,
        Reconnecting,
        Room,
        ServedFile,
        SourceReference,
        TextPart,
        ThreadHistory,
        WorkdirFile;
import 'package:soliplex_logging/soliplex_logging.dart';

import 'a2ui/a2ui_scope.dart';
import 'a2ui/url_not_opened_banner.dart';
import '../../../core/activity_read.dart' show currentUserRoomMarkers;
import '../../../core/keyed_storage.dart' show storageUser;
import '../../../core/util/debouncer.dart';
import '../../../core/routes.dart';
import '../../../core/stored_flag.dart';
import '../../../status_message/ui/status_message_banner.dart';
import '../../auth/return_to_storage.dart';
import '../../auth/server_entry.dart';
import '../../../stores/lobby_read_markers.dart';
import '../../../shared/thread_properties_dialog.dart';
import '../../../stores/labels_state.dart';
import '../anchor_tracker.dart';
import '../../../stores/room_run_activity.dart';
import '../room_unread.dart';
import '../../../stores/thread_anchor_storage.dart';
import '../../../stores/thread_read_markers.dart';
import '../thread_read_tracker.dart';
import '../unread_boundary.dart';
import '../../../stores/database_selections.dart';
import '../document_filter_hydration.dart';
import '../rag_state_overlay.dart';
import '../../../stores/document_selections.dart';
import '../file_sort.dart';
import '../file_sort_preference.dart';
import '../file_source.dart';
import '../pick_file.dart';
import '../agent_runtime_manager.dart';
import '../room_state.dart';
import '../../../stores/run_registry.dart';
import '../thread_list_state.dart';
import '../thread_view_state.dart';
import '../lay_out_timeline.dart';
import '../workdir_controller.dart';
import 'approval_handler.dart';
import '../workdir_files_status.dart';
import 'chat_ai_disclaimer.dart';
import 'chat_classification.dart';
import 'chat_input.dart';
import 'chunk_visualization_page.dart';
import 'document_picker.dart';
import 'error_retry_panel.dart';
import 'feedback_reason_dialog.dart';
import 'inline_image_composer_controller.dart';
import 'latest_run_missing_banner.dart';
import 'message_timeline.dart';
import 'async_action_dialog.dart';
import 'room_rail.dart';
import 'room_welcome.dart';
import 'send_error_banner.dart';
import 'start_download.dart';
import 'thread_sidebar.dart';
import 'thread_state_warning_banner.dart';
import 'upload_entry_row.dart';
import 'upload_event_banner.dart';
import 'workspace_event_banner.dart';
import 'collapse_folders_button.dart';
import 'file_sort_bar.dart';
import 'workspace_files_section.dart';
import '../upload_tracker.dart';
import '../file_downloads_registry.dart';
import '../../../shared/adaptive_surface.dart';
import '../../../shared/markdown/markdown_link_scope.dart';
import '../../../shared/pdf/pdf_document_view.dart';
import '../../../shared/pdf/pdf_source.dart';
import '../../../shared/pdf/pdf_viewer_pane.dart';
import '../../../shared/pdf/present_pdf_viewer.dart';
import '../../../shared/pdf/pdfrx_document_view.dart';
import '../pdf/citation_pdf_viewer.dart';
import '../pdf/pdf_quote.dart';
import '../pdf/pdf_targets.dart';
import '../pdf/pending_quotes.dart';
import '../pdf/quoted_context.dart';
import '../pdf/room_pdf_scope.dart';
import '../upload_tracker_registry.dart';
import '../../../shared/selectable_content.dart';
import '../../../shared/type_to_focus.dart';
import 'package:soliplex_design/soliplex_design.dart';

final Logger _logger =
    LogManager.instance.getLogger('soliplex_frontend.room_screen');

/// Whether a key press is [platform]'s paste chord: `V` under the command
/// modifier that platform pastes with — meta on Apple, control elsewhere — and
/// not the other one, and not alt. Matching one chord per platform leaves the
/// rest alone rather than claiming one the host may define for itself.
///
/// Shift is not consulted: a plain-text composer has no paste-and-match-style
/// variant to tell apart. That differs from the `SingleActivator` Flutter binds
/// for a focused field, which matches shift exactly, so the two paths answer
/// slightly different sets of keystrokes.
///
/// Repeats answer only when [includeRepeats] is set. A held chord should start one
/// clipboard read rather than one per repeat, so the press that claims a chord
/// counts key-downs alone; once focus lands, further repeats belong to the
/// focused field's own binding, which does repeat. A caller reconciling itself
/// with that binding — retiring a read the field is about to answer — passes
/// true.
///
/// [shouldFocusChatInputOnKey] refuses shortcut modifiers so transcript copy and
/// select-all keep their selection, which leaves paste with no editable target
/// while the composer is unfocused. This names paste as the one command the
/// composer answers for itself, and matches exactly rather than broadly so every
/// other chord keeps the meaning its platform gives it.
bool shouldPasteIntoChatInputOnKey(
  KeyEvent event, {
  required TargetPlatform platform,
  required bool isMetaPressed,
  required bool isControlPressed,
  required bool isAltPressed,
  bool includeRepeats = false,
}) {
  final isPress =
      event is KeyDownEvent || (includeRepeats && event is KeyRepeatEvent);
  if (!isPress) return false;
  if (event.logicalKey != LogicalKeyboardKey.keyV) return false;
  if (isAltPressed) return false;
  return switch (platform) {
    TargetPlatform.macOS ||
    TargetPlatform.iOS =>
      isMetaPressed && !isControlPressed,
    _ => isControlPressed && !isMetaPressed,
  };
}

/// Replaces [value]'s selection with [pasted] when it has one, otherwise
/// inserts [pasted] at the caret. The caret ends up after the pasted text.
///
/// A selection the text cannot accommodate — never placed, which is where a
/// composer that has not been focused yet starts, or reaching past the end —
/// appends instead, keeping this total for any [TextEditingValue] a caller hands
/// it.
TextEditingValue insertPastedText(TextEditingValue value, String pasted) {
  final length = value.text.length;
  final selection = value.selection.isValid && value.selection.end <= length
      ? value.selection
      : TextSelection.collapsed(offset: length);
  return TextEditingValue(
    text: value.text.replaceRange(selection.start, selection.end, pasted),
    selection: TextSelection.collapsed(offset: selection.start + pasted.length),
  );
}

const double _sidebarWidth = 300;

/// Caps the conversation column (message timeline + chat input) so it stays
/// readable and centered on ultrawide displays instead of stretching edge to
/// edge. Below this width the content fills the available space.
const double _maxContentWidth = SoliplexBreakpoints.desktop;

/// Identifies the files panel.
///
/// The panel renders nothing of its own when every section is empty, so whether
/// it is on screen is otherwise unobservable — and it being on screen with
/// nothing in it, and no control left to close it, is the defect this names.
@visibleForTesting
const Key filePanelKey = Key('room-attached-files-panel');

/// Builds the files button's tooltip from each section's count, e.g.
/// `1 room · 1 thread · 3 in workspace`. `Files` when nothing is counted.
String filesButtonLabel({
  required int roomCount,
  required int threadCount,
  required int workspaceCount,
}) {
  final parts = [
    if (roomCount > 0) '$roomCount room',
    if (threadCount > 0) '$threadCount thread',
    if (workspaceCount > 0) '$workspaceCount in workspace',
  ];
  return parts.isEmpty ? 'Files' : parts.join(' \u00b7 ');
}

/// The files button's visible text in a wide header, e.g. `3 files`. `Files`
/// while the count is unknown because a section is loading or failed.
String filesButtonText(int? count) => switch (count) {
      null => 'Files',
      1 => '1 file',
      _ => '$count files',
    };

class RoomScreen extends StatefulWidget {
  const RoomScreen({
    super.key,
    required this.serverEntry,
    required this.roomId,
    required this.threadId,
    required this.appName,
    required this.runtimeManager,
    required this.registry,
    required this.uploadRegistry,
    required this.downloadRegistry,
    required this.fileSort,
    required this.threadSidebarHidden,
    this.enableDocumentFilter = false,
    required this.documentSelections,
    this.databaseSelections,
    this.roomReadMarkers,
    this.serverReadMarkers,
    this.pendingQuotes,
    this.pdfDocumentViewFactory = pdfrxDocumentView,
  });

  final ServerEntry serverEntry;
  final String roomId;
  final String? threadId;

  /// The product's own name, for the AI disclaimer under the composer.
  final String appName;

  final AgentRuntimeManager runtimeManager;
  final RunRegistry registry;
  final UploadTrackerRegistry uploadRegistry;

  /// Each thread's file downloads, kept across visits to the room.
  final FileDownloadsRegistry downloadRegistry;

  /// The order of the files panel's lists, shared with the room info screen.
  final FileSortPreference fileSort;

  /// Whether the wide layout hides the thread sidebar; the header's toggle
  /// sets it.
  final StoredFlag threadSidebarHidden;
  final bool enableDocumentFilter;
  final DocumentSelections documentSelections;

  /// Shared per-thread RAG database selections. Null in tests, where each
  /// screen gets its own isolated store.
  final DatabaseSelections? databaseSelections;

  /// Shared in-memory room read markers, also watched by the lobby. Stamping a
  /// room read here is visible to the lobby immediately, with no storage race.
  /// Null in tests, where each screen gets its own isolated store.
  final RoomReadMarkers? roomReadMarkers;

  /// Shared in-memory server read markers. A server marker floors every room
  /// and thread on the server, so the rail's unread computations read up to it.
  /// Null in tests, where each screen gets its own isolated store.
  final ServerReadMarkers? serverReadMarkers;

  /// The quotes waiting to go with each thread's next message, kept by the
  /// module so they outlive a visit to another room. Null in tests, where
  /// each screen keeps its own.
  final PendingQuotesRegistry? pendingQuotes;

  /// Builds the PDF viewer's document. pdfrx by default; tests supply a fake
  /// so no widget test loads PDFium.
  final PdfDocumentViewFactory pdfDocumentViewFactory;

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> {
  late RoomState _state;
  late WorkdirController _workdirs;
  void Function()? _autoSelectUnsub;
  final _chatController = InlineImageComposerController();
  final _chatFocusNode = FocusNode();
  bool _filesExpanded = false;

  /// The current server's rooms for the rail; `null` while loading.
  List<Room>? _serverRooms;
  Object? _serverRoomsError;
  CancelToken? _roomsCancelToken;

  /// Last-activity per room id for the current server (from the room stats
  /// batch). Absent/empty when stats are unavailable — which simply shows no
  /// unread dots (graceful on a pre-stats backend). Drives [_unreadRoomIds]
  /// together with [_roomReadMarkers] and [_serverReadMarkers].
  Map<String, DateTime?> _roomActivity = const {};
  CancelToken? _activityCancelToken;

  /// Shared in-memory model of per-`(serverId, roomId)` "last seen" markers,
  /// also watched by the lobby. A room is unread when its last-activity is
  /// newer than its marker; opening a room here stamps "now", clearing its dot
  /// here and — immediately, no storage race — in the lobby.
  late final RoomReadMarkers _roomReadMarkers;

  /// Shared in-memory model of per-`(serverId, userId)` "last seen" markers,
  /// also watched by the lobby. Floors every room and thread on the server: the
  /// rail's unread checks read up to it, so a server marker suppresses their dots.
  late final ServerReadMarkers _serverReadMarkers;

  /// The identity the open room's read markers are scoped to, captured at mount
  /// and re-captured on every room change (like the trackers' coordinates). It
  /// normally changes only on a server switch, but is re-read on every room
  /// change, so an identity change on the same server (a logout/re-login) is
  /// picked up too. Read and write sites resolve it from this field rather than
  /// live off the session so a deferred write after a switch or logout can't
  /// misfile a marker into the wrong user's bucket. Null (a signed-out or no-auth
  /// server) resolves to the shared unauthenticated bucket in the stores.
  String? _userId;

  /// Owns the current room's per-thread "last seen" read markers. Recreated on
  /// room change (like [_anchorTracker]) so its captured coordinates never shift
  /// under an in-flight write. A thread is unread when its
  /// [ThreadInfo.lastActivity] is newer than its marker; opening a thread stamps
  /// "now".
  late ThreadReadTracker _threadReadTracker;

  /// Recreated on room change so a fresh room starts with no frozen boundary
  /// (the divider never carries over from the previous room) and a transient
  /// disk-load failure is retried on the next room rather than disabling the
  /// divider for the rest of the screen's life.
  late AnchorTracker _anchorTracker;

  /// Disposer for the active thread's message subscription that advances the
  /// anchor. Re-wired on thread switch, cancelled on dispose.
  void Function()? _anchorAdvanceUnsub;

  /// Disposer for the active thread's run-end subscription that refetches its
  /// workspace files. Re-wired on thread switch, cancelled on room change and
  /// dispose.
  void Function()? _runEndUnsub;

  /// Disposer for the thread-list subscription that keeps the room read marker
  /// in sync with thread-unread state. Re-wired on room change, cancelled on
  /// dispose.
  void Function()? _roomReadUnsub;

  /// Snapshot of the registry's active run keys, to detect active→terminal
  /// transitions for the rail's room-activity dots. Seeded before subscribing.
  Set<ThreadKey> _previousActiveKeys = const {};

  /// Disposer for the registry subscription that refetches room activity when a
  /// run on this server finishes (so a background reply lights another room's
  /// rail dot). Cancelled on dispose.
  void Function()? _serverActivityUnsub;

  /// Coalesces bursts of run completions into a single room-activity refetch.
  final Debouncer _roomActivityRefresh =
      Debouncer(const Duration(milliseconds: 300));

  bool get _filterEnabled => widget.enableDocumentFilter;

  /// Whether the room exposes any filterable documents/datasets. Resolved
  /// asynchronously by [_refreshFilterableDocuments]; starts `false` so the
  /// filter button pops in once a non-empty corpus is confirmed rather than
  /// flashing and disappearing for empty rooms.
  bool _hasFilterableDocuments = false;

  /// Set when the document fetch fails. We can't tell whether the room has a
  /// corpus, so the filter button stays visible to avoid stripping the
  /// affordance on a transient network error — the picker handles its own
  /// retry.
  bool _filterDocsLoadFailed = false;

  CancelToken? _filterDocsCancelToken;

  late DocumentFilterHydrator _filterHydrator;

  /// The server's label catalogue, for the thread properties dialog.
  late LabelsState _labelsState;

  /// Show the filter button only when filtering is enabled and there is
  /// something to filter (or we failed to find out).
  bool get _showDocumentFilter =>
      _filterEnabled && (_hasFilterableDocuments || _filterDocsLoadFailed);

  DocumentSelections get _documentSelections => widget.documentSelections;

  String get _serverId => widget.serverEntry.serverId;

  Set<RagDocument> get _selectedDocuments => _filterEnabled
      ? _documentSelections.get(
          serverId: _serverId,
          roomId: widget.roomId,
          threadId: widget.threadId,
        )
      : const {};

  void _updateSelection(Set<RagDocument> selection) {
    setState(() {
      _documentSelections.set(
        serverId: _serverId,
        roomId: widget.roomId,
        threadId: widget.threadId,
        docs: selection,
      );
    });
  }

  late final DatabaseSelections _databaseSelections =
      widget.databaseSelections ?? DatabaseSelections();

  /// Stands in for the module's registry in tests that pass none.
  final _ownQuotes = RoomQuotes();

  /// The current room's waiting quotes. Looked up each time: the screen
  /// outlives a switch to another room.
  RoomQuotes get _quotes =>
      widget.pendingQuotes
          ?.quotesFor(entry: widget.serverEntry, roomId: widget.roomId) ??
      _ownQuotes;

  /// The unsent text whose quotes were last put back, so a failed send
  /// returns them once, not on every build that shows the failure.
  String? _quotesRestoredFrom;

  /// The PDF open in the viewer, and the page it was opened at. Beside the
  /// conversation where the content area holds both at [PdfViewerPane]'s
  /// minimum width; otherwise presented over it, as a dialog or a page.
  PdfOpenTarget? _pdfTarget;
  var _pdfPage = 1;

  /// How many times a PDF has been opened here, each a reader's tap: opening
  /// the one showing again takes the viewer back to its page and passage.
  var _pdfOpens = 0;

  /// The viewer's share of the content area's width, beside the chat, until
  /// the reader drags the divider or expands the viewer.
  static const _pdfDefaultFraction = 0.45;

  /// The viewer's share of the content area's width, beside the chat.
  var _pdfPaneFraction = _pdfDefaultFraction;

  /// Whether the reader expanded the viewer: the thread sidebar is hidden,
  /// without touching the stored choice. Expanding sets the split to
  /// [_expandedFraction]; moving the divider afterwards adjusts it and keeps
  /// the viewer expanded. Reset, the thread sidebar toggle, and the viewer
  /// closing end it, at the default split.
  var _pdfExpanded = false;

  /// The least share of the content area expanding gives the viewer, where
  /// the chat's minimum width allows.
  static const _pdfExpandedFraction = 0.75;

  /// Whether the viewer is presented over the conversation rather than
  /// beside it.
  var _pdfPresented = false;

  /// Whether the reader chose full screen. The viewer is then a page filling
  /// the window at any width, until the reader leaves full screen or the PDF
  /// closes.
  var _pdfFullScreen = false;

  /// Whether the reader left full screen with Back to chat. The room's first
  /// layout on top then closes the PDF if the chat has no room beside the
  /// viewer.
  var _pdfChatRequested = false;

  /// The route of the viewer presented over the conversation: null until
  /// that viewer has built, and again once it has closed.
  ModalRoute<bool>? _presentedPdfRoute;

  /// PDFs opened in this room this visit, so a quote read back from a sent
  /// message finds its file first among them.
  final _openedPdfs = <PdfOpenTarget>{};

  /// Holds focus inside the viewer beside the chat, so typing there — in its
  /// search field — stays there rather than moving to the composer.
  final _pdfPaneFocus = FocusNode(debugLabel: 'PDF viewer');

  /// Keeps the open PDF's viewer, with its document, place, search and
  /// password, as it moves between the pane beside the chat and the route
  /// over it.
  final _pdfViewerKey = GlobalKey(debugLabel: 'PDF viewer');

  /// The databases the room's RAG skills search, read from the loaded room.
  /// [RagDatabaseScope.none] until the room manifest lands, so nothing is
  /// sent for a room not yet known to have a choice.
  RagDatabaseScope get _databaseScope {
    final status = _state.room.peek();
    return status is RoomLoaded
        ? RagDatabaseScope.of(status.room)
        : RagDatabaseScope.none;
  }

  /// The current thread's entry as stored — hydrated names the room may no
  /// longer list included. [selectedDatabasesIn] reads it against a scope.
  Set<String> get _storedDatabases => _databaseSelections.get(
        serverId: _serverId,
        roomId: widget.roomId,
        threadId: widget.threadId,
      );

  void _toggleDatabase(
    RagDatabaseScope scope,
    String name, {
    required bool selected,
  }) {
    final next = toggledDatabases(
      scope,
      selectedDatabasesIn(_storedDatabases, scope),
      name,
      selected: selected,
    );
    if (next == null) return;
    setState(() {
      _databaseSelections.set(
        serverId: _serverId,
        roomId: widget.roomId,
        threadId: widget.threadId,
        names: next,
      );
    });
  }

  /// Fetches the room's document corpus to decide whether the filter button
  /// should be shown. No-op when filtering is disabled. Cancels any in-flight
  /// fetch so a room switch can't apply a stale result.
  void _refreshFilterableDocuments() {
    if (!_filterEnabled) return;
    _filterDocsCancelToken?.cancel('refresh');
    final token = CancelToken();
    _filterDocsCancelToken = token;
    widget.serverEntry.connection.api
        .getDocuments(widget.roomId, cancelToken: token)
        .then((docs) {
      if (!mounted || token != _filterDocsCancelToken) return;
      _filterHydrator.setCorpus(docs);
      setState(() {
        _hasFilterableDocuments = docs.isNotEmpty;
        _filterDocsLoadFailed = false;
      });
    }).catchError((Object error, StackTrace stackTrace) {
      if (!mounted || token != _filterDocsCancelToken) return;
      _logger.error(
        'Failed to load filterable documents',
        error: error,
        stackTrace: stackTrace,
      );
      setState(() => _filterDocsLoadFailed = true);
    });
  }

  /// Fetches the current server's room list for the rail. Cancels any
  /// in-flight fetch so a server switch can't apply a stale result.
  void _fetchServerRooms() {
    final entry = widget.serverEntry;
    _roomsCancelToken?.cancel('refresh');
    final token = CancelToken();
    _roomsCancelToken = token;
    // Assigned directly (not via setState): this runs from initState too, and
    // the async callbacks below trigger the rebuild once a result lands.
    _serverRooms = null;
    _serverRoomsError = null;
    entry.connection.api.getRooms(cancelToken: token).then((rooms) {
      if (!mounted || token != _roomsCancelToken) return;
      setState(() => _serverRooms = rooms);
    }).catchError((Object error, StackTrace stackTrace) {
      if (error is AuthException) {
        // The captured entry's session has expired; funnel it so the route
        // guard redirects to login even if we have since switched servers.
        // Leaving the loading state means no error banner flashes first.
        entry.auth.markSessionExpired();
        return;
      }
      if (!mounted || token != _roomsCancelToken) return;
      // A PermissionDeniedException (403) is an expected steady state — the
      // server denies access and re-auth won't help — and the rail surfaces it
      // inline, so keep it below the severe channel reserved for genuine
      // failures. Still log it at debug so a misconfigured ACL leaves a trace.
      if (error is PermissionDeniedException) {
        _logger.debug('Rooms fetch denied (403)');
      } else {
        _logger.error(
          'Failed to load server rooms',
          error: error,
          stackTrace: stackTrace,
        );
      }
      setState(() => _serverRoomsError = error);
    });
  }

  /// Fetches last-activity for the current server's rooms in one batch so the
  /// rail can mark rooms with unseen activity as unread. Mirrors the lobby's
  /// fetch. Degrades to no dots on any failure (e.g. a pre-stats backend 404).
  void _fetchRoomActivity() {
    _activityCancelToken?.cancel('refresh');
    final token = CancelToken();
    _activityCancelToken = token;
    widget.serverEntry.connection.api
        .getRoomsStats(cancelToken: token)
        .then((stats) {
      if (!mounted || token != _activityCancelToken) return;
      setState(() {
        _roomActivity = {
          for (final entry in stats.entries)
            entry.key: entry.value.lastActivity,
        };
      });
      // Room activity is a recompute input that arrives on its own schedule;
      // re-evaluate the room read state now that the stamp guard has it.
      _recomputeRoomRead();
    }).catchError((Object error, StackTrace stackTrace) {
      if (!mounted || token != _activityCancelToken) return;
      _logger.warning(
        'Failed to load room activity; unread dots disabled',
        error: error,
        stackTrace: stackTrace,
      );
      setState(() => _roomActivity = const {});
    });
  }

  /// Loads the current user's room markers for this server once, then
  /// re-evaluates the room read state in case the thread list arrived first.
  Future<void> _loadRoomReadMarkers() async {
    await _roomReadMarkers.ensureLoaded(
        serverId: widget.serverEntry.serverId, userId: _userId);
    if (mounted) _recomputeRoomRead();
  }

  /// Loads the current user's server marker for this server once, then
  /// re-evaluates the room read state in case the thread list arrived first.
  Future<void> _loadServerReadMarkers() async {
    await _serverReadMarkers.ensureLoaded(
        serverId: widget.serverEntry.serverId, userId: _userId);
    if (mounted) _recomputeRoomRead();
  }

  /// Stamps [roomId] on the current server read as of now. Uses "now" (not the
  /// cached activity time) so the marker is at or after any observed activity,
  /// even if the activity batch is stale or pending. Called by
  /// [_recomputeRoomRead] once no thread is unread, and directly from the rail's
  /// context menu to mark a room read on demand (which floors its threads via
  /// the read-up rule). The shared store both persists and notifies its
  /// watchers (this build and the lobby's).
  void _markRoomRead(String roomId) {
    _roomReadMarkers.markRead(
      serverId: widget.serverEntry.serverId,
      userId: _userId,
      roomId: roomId,
      at: clock.now().toUtc(),
    );
  }

  /// The current user's room-level "last seen" for [roomId] on [serverId], via
  /// the shared store's user-scoped key.
  DateTime? _roomSeen(String serverId, String? userId, String roomId) =>
      _roomReadMarkers.value[(
        serverId: serverId,
        userId: storageUser(userId),
        roomId: roomId,
      )];

  /// The current user's server-level "last seen" for [serverId].
  DateTime? _serverSeen(String serverId, String? userId) =>
      _serverReadMarkers.value[(
        serverId: serverId,
        userId: storageUser(userId),
      )];

  /// Marks the room being left read when none of its threads remains unread,
  /// stamping the room-level marker the lobby reads (it has no per-thread
  /// data). The per-thread leave stamp doesn't reach the lobby: only this
  /// marker does, and the in-room recompute can leave it behind activity the
  /// thread list hasn't surfaced yet — a message the user just sent, or a reply
  /// that landed as they left. Skips the stamp while any other thread is still
  /// unread so the room correctly stays unread. Safe from the dispose path: the
  /// store update is just a signal write, not setState.
  void _markRoomReadOnLeave({
    required String serverId,
    required String roomId,
    required String? userId,
    required String? leavingThreadId,
  }) {
    final status = _state.threadList.threads.value;
    if (status is! ThreadsLoaded) return;
    final stillUnread = unreadThreadIds(
      status.threads,
      _threadReadTracker.markers,
      serverId: serverId,
      roomId: roomId,
      selectedThreadId: leavingThreadId,
      roomSeen: _roomSeen(serverId, userId, roomId),
      serverSeen: _serverSeen(serverId, userId),
    ).isNotEmpty;
    if (stillUnread) return;
    _roomReadMarkers.markRead(
      serverId: serverId,
      userId: userId,
      roomId: roomId,
      at: clock.now().toUtc(),
    );
  }

  /// Marks the room read only when no thread is unread. While any thread is
  /// unread, the marker is left untouched so the room stays unread (the lobby
  /// comparison `roomActivity > roomMarker` then reports it). Stamps only on a
  /// genuine unread→read transition to avoid re-persisting on every update.
  void _recomputeRoomRead() {
    final status = _state.threadList.threads.value;
    if (status is! ThreadsLoaded) return;
    final serverId = widget.serverEntry.serverId;
    // Judge "mark read" from the thread list's own latest activity, not the
    // separately-fetched room-activity batch: when the batch refreshes before
    // the thread list does, a stale list must not mark the room read over a
    // thread about to surface as unread.
    if (shouldMarkRoomRead(
      status.threads,
      _threadReadTracker.markers,
      serverId: serverId,
      roomId: widget.roomId,
      roomSeen: _roomSeen(serverId, _userId, widget.roomId),
      serverSeen: _serverSeen(serverId, _userId),
      selectedThreadId: widget.threadId,
    )) {
      _markRoomRead(widget.roomId);
    }
  }

  /// The thread ids last seen in this room's list, for the disappearance diff.
  /// Null until the first `ThreadsLoaded` establishes a baseline, and reset on
  /// room change so a new room never diffs against the previous room's ids.
  Set<String>? _knownThreadIds;

  /// Subscribes the room read marker to thread-list changes. The subscription
  /// fires immediately with the current value, so this also performs the
  /// initial recompute and seeds the disappearance baseline.
  void _watchRoomRead() {
    _roomReadUnsub?.call();
    _knownThreadIds = null; // new room (or first mount) rebuilds the baseline
    _roomReadUnsub = _state.threadList.threads.subscribe((status) {
      if (!mounted) return;
      _pruneVanishedThreads(status);
      _recomputeRoomRead();
    });
  }

  /// Prunes device-local state for threads that vanished from this room's list
  /// (an explicit delete or a refresh that dropped one). Diffs the new loaded set
  /// against the last seen. A non-loaded status is ignored, so the baseline
  /// survives a refresh's loading phase; a null baseline (first load) seeds it and
  /// prunes nothing — a cold load never mass-prunes. A thread deleted while this
  /// room isn't open isn't caught (no baseline on the next open); its stale
  /// markers are harmless and re-derive.
  void _pruneVanishedThreads(ThreadListStatus status) {
    if (status is! ThreadsLoaded) return;
    final live = status.threads.map((t) => t.id).toSet();
    final known = _knownThreadIds;
    _knownThreadIds = live;
    if (known == null) return;
    final serverId = widget.serverEntry.serverId;
    final roomId = widget.roomId;
    for (final threadId in known.where((id) => !live.contains(id))) {
      // Drop from the live trackers first so a later flush can't re-persist it,
      // then clear disk across all users.
      _threadReadTracker.clearThread(threadId);
      _anchorTracker.clearThread(threadId);
      _documentSelections.clearThread(
          serverId: serverId, roomId: roomId, threadId: threadId);
      _databaseSelections.clearThread(
          serverId: serverId, roomId: roomId, threadId: threadId);
      _quotes.clearThread(threadId);
      unawaited(
        ThreadReadMarkerStorage.clearThread(serverId, roomId, threadId)
            .catchError((Object error, StackTrace st) {
          _logger.error(
            'Failed to clear thread read markers for removed thread',
            error: error,
            stackTrace: st,
            attributes: {
              'serverId': serverId,
              'roomId': roomId,
              'threadId': threadId,
            },
          );
        }),
      );
      unawaited(
        ThreadAnchorStorage.clearThread(serverId, roomId, threadId)
            .catchError((Object error, StackTrace st) {
          _logger.warning(
            'Failed to clear thread anchors for removed thread',
            error: error,
            stackTrace: st,
            attributes: {
              'serverId': serverId,
              'roomId': roomId,
              'threadId': threadId,
            },
          );
        }),
      );
    }
  }

  /// Whether [threadId] is present in the room's currently-loaded thread list.
  /// A just-deleted thread is absent, so an exit re-stamp of it would write an
  /// orphan marker for a thread that no longer exists — that is the case this
  /// guards. It also returns false while the list is not `ThreadsLoaded` (a
  /// mid-refresh load/failure); skipping the stamp then is harmless, as the
  /// marker re-derives the next time the thread is opened.
  bool _threadStillListed(String threadId) {
    final status = _state.threadList.threads.value;
    return status is ThreadsLoaded &&
        status.threads.any((t) => t.id == threadId);
  }

  /// Refetches the server's room-activity batch whenever a run on this server
  /// reaches a terminal state. The room-activity stats are otherwise only
  /// fetched on mount and server change, so a background run finishing in a
  /// room you've left would not surface on the rail until you re-entered it or
  /// opened the lobby. Debounced so a burst of completions makes one request.
  /// Survives in-server room switches (subscribed once, reads the current
  /// server id on each emission).
  void _watchServerActivity() {
    _previousActiveKeys = widget.registry.activeKeys.value;
    _serverActivityUnsub = widget.registry.activeKeys.subscribe((keys) {
      if (!mounted) return;
      final completed = serverRunCompleted(
        _previousActiveKeys,
        keys,
        serverId: widget.serverEntry.serverId,
      );
      _previousActiveKeys = keys;
      if (completed) {
        _roomActivityRefresh.run(_fetchRoomActivity);
      }
    });
  }

  /// Ids of the current server's rooms with unread activity, for the rail.
  ///
  /// Other rooms come from the room-activity batch. The open room is judged
  /// from its own thread-unread set instead: the batch counts the user's own
  /// just-seen reply (lighting a false dot for the room they're sitting in),
  /// whereas the thread-unread set excludes the open thread and surfaces only a
  /// genuinely unread sibling thread. Empty when activity is unavailable.
  Set<String> get _unreadRoomIds {
    final serverId = widget.serverEntry.serverId;
    final ids = unreadRoomIds(
      _roomActivity,
      currentUserRoomMarkers(
        _roomReadMarkers.value,
        (_) => storageUser(_userId),
      ),
      serverId: serverId,
      currentRoomId: widget.roomId,
      serverSeen: _serverSeen(serverId, _userId),
    );
    final openRoomUnread = _unreadThreadIds(
      _state.threadList.threads.value,
      _state.activeThreadView?.threadId,
    ).isNotEmpty;
    return openRoomUnread ? {...ids, widget.roomId} : ids;
  }

  /// Marks [threadId] on the current room as read as of now, clearing its
  /// unread dot. No-op when [threadId] is null (no thread open yet).
  void _markThreadRead(String? threadId) {
    if (threadId == null) return;
    _stampThreadRead((
      serverId: widget.serverEntry.serverId,
      roomId: widget.roomId,
      threadId: threadId,
    ));
  }

  /// Stamps [key]'s read marker to now and rebuilds for the cleared dot. When
  /// [recompute] is true (the default) it also re-evaluates the room rollup;
  /// callers that stamp before the room's thread list and coordinates line up
  /// pass false and let a later recompute on matching state do the rollup.
  void _stampThreadRead(ThreadActivityKey key, {bool recompute = true}) {
    _threadReadTracker.stamp(key, clock.now().toUtc());
    if (mounted) setState(() {});
    if (recompute) _recomputeRoomRead();
  }

  /// Stamps the thread that was open before this update as read. Activity that
  /// arrives while a thread is open advances its `lastActivity` past the
  /// open-time marker; without this the thread would surface a false unread dot
  /// the moment it's deselected. Uses [oldWidget]'s coordinates because [widget]
  /// has already advanced to the new thread or room before this runs.
  ///
  /// Skips the room rollup: on a thread switch the incoming thread's open-stamp
  /// recomputes it, and on a room switch `_state` is rebuilt and `_watchRoomRead`
  /// recomputes it — both against a thread list whose coordinates match.
  void _markPreviousThreadRead(RoomScreen oldWidget) {
    final threadId = oldWidget.threadId;
    if (threadId == null) return;
    // A just-deleted thread has already left the list; re-stamping it would
    // write an orphan read marker for a thread that no longer exists.
    if (!_threadStillListed(threadId)) return;
    _stampThreadRead(
      (
        serverId: oldWidget.serverEntry.serverId,
        roomId: oldWidget.roomId,
        threadId: threadId,
      ),
      recompute: false,
    );
  }

  /// Snapshots the previous anchor for [threadId] (frozen for the divider) and
  /// wires a subscription that advances the stored anchor to the last real
  /// message id as messages arrive. Must run after `selectThread([threadId])`.
  void _beginUnreadTracking(String threadId) {
    _anchorAdvanceUnsub?.call();
    _anchorAdvanceUnsub = null;

    _anchorTracker.beginThread((
      serverId: widget.serverEntry.serverId,
      roomId: widget.roomId,
      threadId: threadId,
    ));

    final view = _state.activeThreadView;
    if (view == null || view.threadId != threadId) return;

    _anchorAdvanceUnsub = view.messages.subscribe((status) {
      if (!mounted) return;
      if (status is! MessagesLoaded) return;
      _anchorTracker.advance(
        lastShownMessageId(
          messages: status.messages,
          outcomes: status.runOutcomes,
          bands: view.executionTrackers,
          streaming: view.streamingState.value,
          activeRunId: view.activeRunId.value,
        ),
      );
    });
  }

  /// Fetches the thread's workspace files when it opens and again whenever one
  /// of its runs ends, since a run is what writes them. The run-end refetch is
  /// wired only when [threadId] is the active thread view.
  void _beginWorkdirTracking(String threadId) {
    _runEndUnsub?.call();
    _runEndUnsub = null;
    final workdirs = _workdirs;
    _logger.debug('workspace refresh: thread opened threadId=$threadId');
    unawaited(workdirs.refresh(threadId));

    final view = _state.activeThreadView;
    if (view == null || view.threadId != threadId) return;
    var ended = view.runsEnded.value;
    _runEndUnsub = view.runsEnded.subscribe((count) {
      // Subscribing reports the current count; only a change is a run end.
      if (count == ended) return;
      ended = count;
      _logger.debug(
        'workspace refresh: run ended threadId=$threadId runsEnded=$count',
      );
      unawaited(workdirs.refresh(threadId));
    });
  }

  /// Ids of the room's threads with activity newer than the user last saw.
  /// The selected thread is excluded — you're looking at it, so it reads as
  /// read even if its activity advances while open.
  Set<String> _unreadThreadIds(
    ThreadListStatus status,
    String? selectedThreadId,
  ) {
    if (status is! ThreadsLoaded) return const {};
    final serverId = widget.serverEntry.serverId;
    return unreadThreadIds(
      status.threads,
      _threadReadTracker.markers,
      serverId: serverId,
      roomId: widget.roomId,
      selectedThreadId: selectedThreadId,
      roomSeen: _roomSeen(serverId, _userId, widget.roomId),
      serverSeen: _serverSeen(serverId, _userId),
    );
  }

  Future<void> _openDocumentPicker() async {
    final roomId = widget.roomId;
    final threadId = widget.threadId;
    final result = await showDocumentPicker(
      context: context,
      fetchDocuments: () =>
          widget.serverEntry.connection.api.getDocuments(roomId),
      selected: _documentSelections.get(
          serverId: _serverId, roomId: roomId, threadId: threadId),
      onOpen: _presentDocument,
    );
    if (result != null && mounted) {
      setState(() {
        _documentSelections.set(
          serverId: _serverId,
          roomId: roomId,
          threadId: threadId,
          docs: result,
        );
      });
    }
  }

  /// Opens a document of the room's in the viewer over the document picker,
  /// which stays open beneath it.
  void _presentDocument(RagDocument document) {
    final target = ragDocumentPdf(document, roomId: widget.roomId);
    _openedPdfs.add(target);
    unawaited(
      presentPdfViewer(
        context,
        build: (viewerContext, close) => _buildPdfPane(
          target,
          page: 1,
          onClose: close,
          autofocus: true,
          onQuoteAdded: () => ScaffoldMessenger.of(viewerContext)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              const SnackBar(content: Text('Added to your message')),
            ),
        ),
      ),
    );
  }

  /// Feeds the thread's last-run filter to the hydrator on history load.
  void _onThreadHistoryLoaded(String threadId, ThreadHistory history) {
    if (!mounted) return;
    if (threadId != widget.threadId) return; // stale fetch for another thread
    _applyHydratedDatabases(threadId, history.databaseSources);
    if (!_filterEnabled) return;
    _filterHydrator.setFilter(threadId, history.documentFilter);
  }

  /// Seeds the thread's database selection from its newest run, through
  /// [DatabaseSelections.seed]: an entry the thread already has — a tap during
  /// the async load, a selection moved over from no thread, or one from an
  /// earlier visit — wins. A history whose [ThreadHistory.databaseSources] is
  /// null seeds nothing.
  void _applyHydratedDatabases(String threadId, List<String>? sources) {
    if (sources == null) return;
    setState(() {
      _databaseSelections.seed(
        serverId: _serverId,
        roomId: widget.roomId,
        threadId: threadId,
        names: sources.toSet(),
      );
    });
  }

  /// Seeds the resolved selection — but only if the thread is still active and
  /// the user hasn't already made a selection for it during the async load
  /// (local edit wins).
  void _applyHydratedSelection(String threadId, Set<RagDocument> selection) {
    if (!mounted) return;
    final current = _documentSelections.get(
      serverId: _serverId,
      roomId: widget.roomId,
      threadId: threadId,
    );
    if (!shouldApplyHydratedSelection(
      resolvedThreadId: threadId,
      activeThreadId: widget.threadId,
      resolvedSelectionIsEmpty: selection.isEmpty,
      currentSelectionIsEmpty: current.isEmpty,
    )) {
      return;
    }
    setState(() {
      _documentSelections.set(
        serverId: _serverId,
        roomId: widget.roomId,
        threadId: threadId,
        docs: selection,
      );
    });
  }

  Map<String, dynamic>? _buildStateOverlay() {
    final scope = _databaseScope;
    return buildRagStateOverlay(
      filterEnabled: _filterEnabled,
      selectedDocuments: _selectedDocuments,
      scope: scope,
      selectedDatabases: selectedDatabasesIn(_storedDatabases, scope),
      // A thread narrowed while its room offered a choice keeps that
      // `sources` in its cached state until a send overwrites it.
      clearsNarrowedSources: _storedDatabases.isNotEmpty,
    );
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKey);
    _chatController.addListener(_onDraftChanged);
    _roomReadMarkers = widget.roomReadMarkers ?? RoomReadMarkers();
    _serverReadMarkers = widget.serverReadMarkers ?? ServerReadMarkers();
    _userId = widget.serverEntry.auth.currentUserId.value;
    _state = _createRoomState();
    _filterHydrator =
        DocumentFilterHydrator(onResolved: _applyHydratedSelection);
    _workdirs = _createWorkdirController();
    _refreshFilterableDocuments();
    _fetchServerRooms();
    _fetchRoomActivity();
    unawaited(_loadRoomReadMarkers());
    unawaited(_loadServerReadMarkers());
    _threadReadTracker = _createThreadReadTracker();
    _anchorTracker = _createAnchorTracker();
    // The catalogue for a thread's properties dialog. Loaded here rather
    // than when the dialog opens, so opening it does not stall on a
    // round trip.
    _labelsState = LabelsState(
      entryResolver: (id) =>
          id == widget.serverEntry.serverId ? widget.serverEntry : null,
    )..setServer(widget.serverEntry.serverId);
    // Keep the room's unread dot derived from its threads: watch the thread
    // list and mark the room read only once no thread is unread.
    _watchRoomRead();
    // Refetch the server's room-activity batch when any run on this server
    // finishes, so a background reply lights another room's rail dot even while
    // you stay in the current room.
    _watchServerActivity();
    _markThreadRead(widget.threadId);
    if (widget.threadId != null) {
      _state.selectThread(widget.threadId!);
      _beginUnreadTracking(widget.threadId!);
      _beginWorkdirTracking(widget.threadId!);
    } else {
      _autoSelectFirstThread();
    }
    unawaited(_restorePersistedComposer());
  }

  /// Restores a composer draft that was persisted across an
  /// auth-failure redirect for this `(serverId, roomId)`. No-op if
  /// the controller already has text (user typed something since
  /// mount, or another restoration path already populated it).
  ///
  /// Storage failures are logged at SEVERE and swallowed; an empty
  /// composer is the safe fallback.
  Future<void> _restorePersistedComposer() async {
    try {
      final userId = widget.serverEntry.auth.currentUserId.value;
      if (userId == null) return; // no signed-in user → nothing to restore
      final text = await ReturnToStorage.loadComposer(
        serverId: widget.serverEntry.serverId,
        userId: userId,
        roomId: widget.roomId,
      );
      if (!mounted || text == null) return;
      if (_chatController.text.isNotEmpty) return;
      _chatController.restoreDraft(text);
      // One-shot: clear once restored so subsequent mounts of the same
      // room don't re-pre-fill the box with stale content.
      await ReturnToStorage.clearComposer(
        serverId: widget.serverEntry.serverId,
        userId: userId,
        roomId: widget.roomId,
      );
    } catch (e, st) {
      _logger.error(
        'Failed to restore persisted composer draft',
        error: e,
        stackTrace: st,
      );
    }
  }

  @override
  void didUpdateWidget(RoomScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final serverChanged =
        widget.serverEntry.serverId != oldWidget.serverEntry.serverId;
    final roomChanged = widget.roomId != oldWidget.roomId || serverChanged;
    if (roomChanged || widget.threadId != oldWidget.threadId) {
      _markPreviousThreadRead(oldWidget);
      // The panel belongs to the conversation it was opened over. Left set, it
      // would reopen uninvited on arrival: a scope fetched for the first time
      // reads as content while it loads, so an expanded flag outliving its
      // rows pops a spinner over the incoming thread and closes again when the
      // fetch lands.
      _filesExpanded = false;
      // The viewer shows the room's files; a thread's own, only in that
      // thread. The move from no thread to the one a first send creates keeps
      // it: that is the same conversation.
      final pdf = _pdfTarget;
      if (roomChanged ||
          (pdf != null && pdf.isThreadScoped && oldWidget.threadId != null)) {
        // Screens over the room act on the room that they opened over, so a
        // room change closes them. The viewer is presented only while the
        // room is on top, so on a thread change it is the lowest of them.
        if (roomChanged || _pdfPresented) _closeScreensOverRoomAfterFrame();
        _clearPdf();
      }
    }
    if (roomChanged) {
      _openedPdfs.clear();
      // Mark the room being left read (under its own coordinates) before its
      // _state is torn down, so the lobby agrees the user caught up there.
      // _userId still holds the leaving room's captured identity here (it is
      // re-captured further below), so the leave stamp files under the user who
      // read the room — not a live session read that a mid-flight logout could
      // flip to null and misfile into the unauthenticated bucket.
      _markRoomReadOnLeave(
        serverId: oldWidget.serverEntry.serverId,
        roomId: oldWidget.roomId,
        userId: _userId,
        leavingThreadId: oldWidget.threadId,
      );
      _cancelAutoSelect();
      _roomReadUnsub?.call();
      _roomReadUnsub = null;
      _anchorAdvanceUnsub?.call();
      _anchorAdvanceUnsub = null;
      _runEndUnsub?.call();
      _runEndUnsub = null;
      _state.dispose();
      unawaited(_anchorTracker.dispose());
      unawaited(_threadReadTracker.dispose());
      _chatController.clear();
      // Re-capture the identity for the entered room/server before _watchRoomRead
      // below fires the initial recompute, so it reads the right user's markers.
      // Normally only a server switch changes it; re-reading also picks up an
      // identity change on the same server (a logout/re-login).
      _userId = widget.serverEntry.auth.currentUserId.value;
      _state = _createRoomState();
      _workdirs.dispose();
      _workdirs = _createWorkdirController();
      _anchorTracker = _createAnchorTracker();
      _threadReadTracker = _createThreadReadTracker();
      _hasFilterableDocuments = false;
      _filterDocsLoadFailed = false;
      _filterHydrator =
          DocumentFilterHydrator(onResolved: _applyHydratedSelection);
      _refreshFilterableDocuments();
      _watchRoomRead();
      _markThreadRead(widget.threadId);
      // Room list and room-activity stats are server-scoped: refetch only on
      // a server change, not on every in-server room switch (which would
      // otherwise flash the rail back to a spinner and fire redundant
      // requests). The room's unread dot is kept in sync by _watchRoomRead
      // above, which re-subscribes to the new room's thread list.
      if (serverChanged) {
        _fetchServerRooms();
        _fetchRoomActivity();
        // The read markers are keyed per (server, user); load the entered
        // server's blobs for the current user. Idempotent — a no-op if the
        // lobby already loaded them into the shared store.
        unawaited(_loadRoomReadMarkers());
        unawaited(_loadServerReadMarkers());
      }
      if (widget.threadId != null) {
        _state.selectThread(widget.threadId!);
        _beginUnreadTracking(widget.threadId!);
        _beginWorkdirTracking(widget.threadId!);
      } else {
        _autoSelectFirstThread();
      }
    } else if (widget.threadId != oldWidget.threadId) {
      if (widget.threadId != null) {
        _cancelAutoSelect();
        _chatController.clear();
        _markThreadRead(widget.threadId);
        if (oldWidget.threadId == null) {
          if (_filterEnabled) {
            _documentSelections.migrateToThread(
                serverId: _serverId,
                roomId: widget.roomId,
                threadId: widget.threadId!);
          }
          _databaseSelections.migrateToThread(
              serverId: _serverId,
              roomId: widget.roomId,
              threadId: widget.threadId!);
          _quotes.migrateToThread(widget.threadId!);
        }
        _state.selectThread(widget.threadId!);
        _beginUnreadTracking(widget.threadId!);
        _beginWorkdirTracking(widget.threadId!);
        setState(() {});
      } else {
        _autoSelectFirstThread();
      }
    }
  }

  void _autoSelectFirstThread() {
    final current = _state.threadList.threads.value;
    if (current is ThreadsLoaded && current.threads.isNotEmpty) {
      _navigateToThread(current.threads.first.id);
      return;
    }

    final targetState = _state;
    _autoSelectUnsub = _state.threadList.threads.subscribe((status) {
      if (!mounted || targetState != _state) return;
      if (status is ThreadsLoaded && status.threads.isNotEmpty) {
        _cancelAutoSelect();
        _navigateToThread(status.threads.first.id);
      }
    });
  }

  RoomState _createRoomState() => RoomState(
        serverEntry: widget.serverEntry,
        roomId: widget.roomId,
        runtimeManager: widget.runtimeManager,
        registry: widget.registry,
        uploadRegistry: widget.uploadRegistry,
        onNavigateToThread: (id) => _navigateToThread(id),
        onHistoryLoaded: _onThreadHistoryLoaded,
      );

  WorkdirController _createWorkdirController() => WorkdirController(
        api: widget.serverEntry.connection.api,
        roomId: widget.roomId,
      );

  ThreadReadTracker _createThreadReadTracker() {
    // Capture all three coordinates at creation so the tracker stays bound to the
    // room and user it was created for. Reading userId off the session at
    // flush time would misfile markers: a server switch flushes the old tracker
    // after `widget` has advanced, and a logout drops the session to NoSession
    // (userId null) before the dispose flush — either would write the room's
    // markers to the wrong bucket. The route guard guarantees a signed-in session
    // before the room mounts, so userId is non-null here for auth-required servers.
    final serverId = widget.serverEntry.serverId;
    final userId = widget.serverEntry.auth.currentUserId.value;
    final roomId = widget.roomId;
    final tracker = ThreadReadTracker(
      load: () async {
        final markers = await ThreadReadMarkerStorage.loadRoom(
          serverId: serverId,
          userId: userId,
          roomId: roomId,
        );
        return {
          for (final e in markers.entries)
            (serverId: serverId, roomId: roomId, threadId: e.key): e.value,
        };
      },
      save: (markers) => ThreadReadMarkerStorage.saveRoom(
        serverId: serverId,
        userId: userId,
        roomId: roomId,
        markers: {for (final e in markers.entries) e.key.threadId: e.value},
      ),
    );
    unawaited(tracker.loadFromDisk().then((_) {
      // Markers just loaded; re-evaluate the room read state in case the thread
      // list arrived before them.
      if (mounted) {
        setState(() {});
        _recomputeRoomRead();
      }
    }));
    return tracker;
  }

  AnchorTracker _createAnchorTracker() {
    // Capture all three coordinates at creation (see [_createThreadReadTracker])
    // so the anchor tracker stays bound to the room and user it was created for
    // across a server switch or a logout before its dispose flush.
    final serverId = widget.serverEntry.serverId;
    final userId = widget.serverEntry.auth.currentUserId.value;
    final roomId = widget.roomId;
    final tracker = AnchorTracker(
      load: () async {
        final anchors = await ThreadAnchorStorage.loadRoom(
          serverId: serverId,
          userId: userId,
          roomId: roomId,
        );
        return {
          for (final e in anchors.entries)
            (serverId: serverId, roomId: roomId, threadId: e.key): e.value,
        };
      },
      save: (anchors) => ThreadAnchorStorage.saveRoom(
        serverId: serverId,
        userId: userId,
        roomId: roomId,
        anchors: {for (final e in anchors.entries) e.key.threadId: e.value},
      ),
    );
    unawaited(tracker.loadFromDisk().then((_) {
      if (mounted) setState(() {});
    }));
    return tracker;
  }

  void _navigateToThread(String? threadId) {
    if (!mounted) return;
    final alias = widget.serverEntry.alias;
    final roomId = widget.roomId;
    final path = threadId != null
        ? AppRoutes.thread(alias, roomId, threadId)
        : AppRoutes.room(alias, roomId);
    if (widget.threadId == null) {
      // Router.neglect replaces the room's history entry, so Back leaves the
      // room. context.replace would replace the page on top instead, which
      // with a page pushed over the room adds a second page with its key.
      Router.neglect(context, () => context.go(path));
    } else {
      context.go(path);
    }
  }

  void _cancelAutoSelect() {
    _autoSelectUnsub?.call();
    _autoSelectUnsub = null;
  }

  @override
  void dispose() {
    // Stamp the open thread read on the way out, as the deselect path does:
    // the user has seen this thread's activity, so it must not surface a false
    // unread dot when they return. Save-only — no setState while disposing.
    // Skip a just-deleted thread: stamping it would write an orphan marker.
    final threadId = widget.threadId;
    if (threadId != null && _threadStillListed(threadId)) {
      _threadReadTracker.stamp(
        (
          serverId: widget.serverEntry.serverId,
          roomId: widget.roomId,
          threadId: threadId,
        ),
        clock.now().toUtc(),
      );
    }
    // Bring the room-level marker up to now too, so the lobby reflects that the
    // user caught up here. Reads _state before it is disposed below.
    _markRoomReadOnLeave(
      serverId: widget.serverEntry.serverId,
      roomId: widget.roomId,
      userId: _userId,
      leavingThreadId: threadId,
    );
    _labelsState.dispose();
    _cancelAutoSelect();
    _anchorAdvanceUnsub?.call();
    _runEndUnsub?.call();
    _roomReadUnsub?.call();
    _serverActivityUnsub?.call();
    _roomActivityRefresh.cancel();
    _filterDocsCancelToken?.cancel('disposed');
    _roomsCancelToken?.cancel('disposed');
    _activityCancelToken?.cancel('disposed');
    HardwareKeyboard.instance.removeHandler(_handleKey);
    _state.dispose();
    _workdirs.dispose();
    unawaited(_anchorTracker.dispose());
    unawaited(_threadReadTracker.dispose());
    _chatController.removeListener(_onDraftChanged);
    _chatController.dispose();
    _chatFocusNode.dispose();
    _pdfPaneFocus.dispose();
    _ownQuotes.dispose();
    super.dispose();
  }

  bool _handleKey(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    bool isPasteChord({bool includeRepeats = false}) =>
        shouldPasteIntoChatInputOnKey(
          event,
          platform: defaultTargetPlatform,
          isMetaPressed: keyboard.isMetaPressed,
          isControlPressed: keyboard.isControlPressed,
          isAltPressed: keyboard.isAltPressed,
          includeRepeats: includeRepeats,
        );
    if (_chatFocusNode.hasFocus) {
      // The focused composer answers this chord with the platform's own paste,
      // which runs whatever this handler returns. A read still owed an answer
      // would insert the same clipboard a second time, so retire it — but only
      // while the composer would honour that paste. A read-only one refuses it,
      // and retiring then would have the pending read report a handoff that
      // never happened in place of the loss that did.
      //
      // Repeats count here though they cannot claim a chord of their own: the
      // binding Flutter gives a focused field repeats, so a held chord keeps
      // pasting, and each one owes a pending read the same answer a fresh press
      // would.
      if (isPasteChord(includeRepeats: true) && _composerAcceptsText) {
        _latestPasteChord = Object();
      }
      return false;
    }
    if (_pdfPaneHoldsKeys) return false;
    if (_a2uiSurfaceHasFocus) return false;
    if (!_roomIsFrontmost) return false;
    if (isPasteChord()) {
      // Abstain rather than claim a chord the composer won't act on, so
      // whatever else would answer it still can.
      if (!_composerAcceptsText) return false;
      _chatFocusNode.requestFocus();
      final chord = _latestPasteChord = Object();
      unawaited(_pasteClipboardIntoComposer(chord));
      // Reporting the chord handled answers the platform, not Flutter, whose own
      // dispatch runs either way. Nothing pastes twice because focus applies a
      // microtask later than this keystroke's shortcut dispatch, so the composer
      // is not yet the focused field that paste would reach. On web this also
      // stops the browser adding a copy of its own.
      return true;
    }
    if (!shouldFocusInputOnKey(
      event,
      isMetaPressed: keyboard.isMetaPressed,
      isControlPressed: keyboard.isControlPressed,
      isAltPressed: keyboard.isAltPressed,
    )) {
      return false;
    }
    _chatFocusNode.requestFocus();
    return false;
  }

  /// Whether a node inside the PDF viewer beside the chat holds focus, such
  /// as its search field or its page. The viewer's own node, the one directly
  /// under [_pdfPaneFocus], takes focus from a press on a spot that takes
  /// none. It uses no typed text, so typing still reaches the composer.
  bool get _pdfPaneHoldsKeys =>
      _pdfPaneFocus.hasFocus &&
      FocusManager.instance.primaryFocus?.parent != _pdfPaneFocus;

  /// Whether the composer would take pasted text right now, reading the same
  /// state the chat input renders itself from.
  bool get _composerAcceptsText => composerAcceptsText(
        enabled: _state.activeThreadView?.takesMessages.peek() ?? true,
        sessionState: _composerSessionState.peek(),
      );

  /// The session state the composer renders from: the active thread's while
  /// there is one, otherwise the room's own state for a first message.
  ReadonlySignal<AgentSessionState?> get _composerSessionState =>
      _state.activeThreadView?.sessionState ?? _state.sessionState;

  /// The draft's owner. A room or thread switch replaces one of these and
  /// clears the composer, so a change across an await means the draft a paste
  /// measured may be gone. Deleting the last thread in a room also replaces the
  /// view while leaving the draft alone, and a paste caught by that is dropped
  /// though it could have been kept.
  (RoomState, ThreadViewState?) get _composerTarget =>
      (_state, _state.activeThreadView);

  /// Identifies the paste chord whose read is owed an answer. Every chord
  /// replaces it, so a read that resolves late can tell that a later chord took
  /// over — answered either by the platform's paste into the focused composer or
  /// by a read of its own — and leave the insert to whichever did.
  ///
  /// A token per chord rather than a flag, because two reads can be in flight at
  /// once: one flag would let whichever finished first speak for the other.
  Object? _latestPasteChord;

  /// Marks the drawer so [_roomIsFrontmost] can tell whether it is on screen.
  /// `Scaffold` builds the drawer's own subtree only while it is showing, so this
  /// key holds a context from the first frame of opening until the last frame of
  /// closing, and none while the layout has no drawer at all.
  final _drawerKey = GlobalKey();

  /// Whether the room is the surface the user is typing at: its route on top,
  /// and no drawer over it.
  ///
  /// A drawer hides the composer without pushing a route, so [ModalRoute.isCurrent]
  /// still reports the room as current while text routed in would land where the
  /// user cannot see it. Neither the drawer's own state nor
  /// `Scaffold.onDrawerChanged` can answer for it: the notification is skipped
  /// once the drawer widget goes away, so a viewport crossing
  /// [SoliplexBreakpoints.tablet] never reports the close, and a drag that closes
  /// the drawer outright settles it without one either. Asking whether the
  /// drawer's subtree is mounted sidesteps both.
  bool get _roomIsFrontmost =>
      ModalRoute.of(context)?.isCurrent == true &&
      _drawerKey.currentContext == null;

  /// Whether the keyboard is on a control of an A2UI surface: its keystrokes
  /// and paste are the surface's own.
  static bool get _a2uiSurfaceHasFocus =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<A2uiSurfaceView>() !=
      null;

  /// Pastes the clipboard's text into the composer, unless a later chord
  /// identified by something other than [chord] has taken the paste over.
  /// [_handleKey] establishes before calling this that neither the composer, the
  /// PDF pane nor an A2UI surface has focus, and that no drawer, dialog, or route
  /// sits above this one.
  ///
  /// A failed read is logged and swallowed; the composer keeps whatever it
  /// already held. Pressing the chord again with the composer focused reaches
  /// the platform's own paste, which is the recovery from a refused read.
  Future<void> _pasteClipboardIntoComposer(Object chord) async {
    // The read can take arbitrarily long — a platform may gate it behind a
    // consent prompt, as the browser's clipboard permission does — so record
    // what the chord aimed at and re-check it once the text arrives.
    final target = _composerTarget;
    final attributes = <String, Object?>{
      'serverId': widget.serverEntry.serverId,
      'roomId': widget.roomId,
      'threadId': _state.activeThreadView?.threadId,
    };
    final ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } on PlatformException catch (e, st) {
      // A browser that withholds `readText` from page content. A steady state
      // rather than a malfunction, and one the user meets on every keypress, so
      // it is reported below the error level. Any embedder's clipboard failure
      // arrives this way too, so the code is recorded to tell an outright broken
      // channel from the routine refusal.
      _logger.warning(
        'The platform refused a clipboard read for a composer paste',
        error: e,
        stackTrace: st,
        attributes: {...attributes, 'code': e.code},
      );
      return;
    } catch (e, st) {
      _logger.error(
        'Failed to read the clipboard for a composer paste',
        error: e,
        stackTrace: st,
        attributes: attributes,
      );
      return;
    }
    if (!mounted) return;

    // Records why a read that arrived too late went nowhere. This is the only
    // account of a paste the user watched themselves ask for, so it names which
    // obstacle it hit and where the composer had got to.
    void drop(String reason, {bool costsText = false}) {
      final message = 'Dropped a composer paste: $reason';
      final where = {
        ...attributes,
        'landedOnThreadId': _state.activeThreadView?.threadId,
      };
      if (costsText) {
        _logger.warning(message, attributes: where);
      } else {
        _logger.info(message, attributes: where);
      }
    }

    // A later chord already collected this clipboard, so inserting here would
    // repeat it. Costs the user nothing: the text they asked for did land.
    if (_latestPasteChord != chord) {
      return drop('a later paste chord took it over');
    }

    // Before the obstacles below, because with nothing to insert every one of
    // them ends the same way, and reporting one would claim the paste was
    // thwarted rather than empty.
    final text = data?.text;
    if (text == null || text.isEmpty) {
      // An image-only clipboard lands here, as does an iOS read the user
      // declined and a platform with no clipboard channel at all — none of them
      // carry a text flavor. A browser refusal throws instead and is caught
      // above. `hadData` separates a missing text flavor from a clipboard that
      // really does hold an empty string.
      _logger.info(
        'Paste chord found no clipboard text',
        attributes: {...attributes, 'hadData': data != null},
      );
      return;
    }

    // A dialog, a pushed route, or a drawer that arrived during the read owns the
    // screen now, and text belongs wherever the user is looking instead.
    if (!_roomIsFrontmost) {
      return drop('the room stopped being the frontmost surface');
    }
    if (_composerTarget != target) {
      return drop('the draft it measured was replaced');
    }
    // The composer is read-only until the run settles, so text put there now
    // could be neither edited nor sent — and this is the one obstacle that costs
    // the user text they asked for while the draft is still on screen.
    if (!_composerAcceptsText) {
      return drop('a run took the composer', costsText: true);
    }
    _chatController.value = insertPastedText(_chatController.value, text);
  }

  void _onBackToLobby() => context.go(AppRoutes.lobby);

  /// Drives the user back through sign-in for this server, returning to the
  /// current room/thread afterward. Reached only if an [AuthException]
  /// surfaces in an error panel despite the funnel-to-redirect path.
  void _onReauthenticate() {
    final alias = widget.serverEntry.alias;
    final roomId = widget.roomId;
    final threadId = widget.threadId;
    final returnTo = threadId != null
        ? AppRoutes.thread(alias, roomId, threadId)
        : AppRoutes.room(alias, roomId);
    context.go(
      AppRoutes.homeWithUrl(
        widget.serverEntry.serverUrl.toString(),
        returnTo: returnTo,
      ),
    );
  }

  void _onDiagnostics() => context.push(AppRoutes.diagnostics);

  void _onVersions() => context.push(AppRoutes.versions);

  void _onPreferences() => context.push(AppRoutes.preferences);

  void _onRoomInfo() {
    context.push(
      AppRoutes.roomInfo(widget.serverEntry.alias, widget.roomId),
    );
  }

  Future<List<PickedFile>> _pickWithErrorSurfacing(
    Future<PickFilesResult?> Function() pick, {
    String? threadId,
  }) async {
    final PickFilesResult? result;
    try {
      result = await pick();
    } on PickFilePickerException catch (e, st) {
      // Logged before the guard: a pick that fails after the screen has gone
      // still leaves a record, though there is nowhere left to show it.
      _logger.error(
        'Pick failed',
        error: e.cause,
        stackTrace: st,
      );
      if (!mounted) return const [];
      _state.uploadTracker.recordClientError(
        roomId: widget.roomId,
        threadId: threadId,
        filename: '(unknown)',
        message: pickerErrorMessage(e.cause),
      );
      return const [];
    }
    if (result == null) return const [];
    for (final itemError in result.errors) {
      _logger.error(
        'Pick failed for ${itemError.filename}',
        error: itemError.cause,
      );
    }
    if (!mounted) return const [];
    for (final itemError in result.errors) {
      _state.uploadTracker.recordClientError(
        roomId: widget.roomId,
        threadId: threadId,
        filename: itemError.filename,
        message: pickerErrorMessage(itemError.cause),
      );
    }
    return result.files;
  }

  void _enqueueUploadsToThread(String threadId, List<PickedFile> files) {
    for (final file in files) {
      _state.uploadTracker.uploadToThread(
        roomId: widget.roomId,
        threadId: threadId,
        filename: file.name,
        openStream: file.openStream,
        contentLength: file.size,
        mimeType: file.mimeType,
        webFileBlob: file.webFileBlob,
      );
    }
  }

  Future<void> _pickAndUploadToThread(
    String threadId,
    Future<PickFilesResult?> Function() pick,
  ) async {
    final files = await _pickWithErrorSurfacing(pick, threadId: threadId);
    if (!mounted) return;
    _enqueueUploadsToThread(threadId, files);
  }

  Future<void> _pickAndUploadToNewThread(
    Future<PickFilesResult?> Function() pick,
  ) async {
    // Read errors before thread creation attach to the room scope
    // since there's no thread yet to route them to.
    final files = await _pickWithErrorSurfacing(pick);
    if (files.isEmpty || !mounted) return;

    final threadId = await _state.createThread();
    if (threadId == null || !mounted) return;

    _enqueueUploadsToThread(threadId, files);
  }

  void _onThreadSelected(String threadId) {
    context.go(
      AppRoutes.thread(widget.serverEntry.alias, widget.roomId, threadId),
    );
  }

  void _onQuizTapped(String quizId) {
    context.go(
      AppRoutes.quiz(widget.serverEntry.alias, widget.roomId, quizId),
    );
  }

  /// Opens the note on file for [runId] so the user can read it, add to it, or
  /// replace it.
  ///
  /// The dialog reads the note itself rather than being handed the text: the
  /// tap then opens something immediately instead of waiting a round trip on a
  /// tile that has no state to show a spinner in, and being modal it stops a
  /// second tap from starting a second exchange.
  Future<void> _reportRun(ThreadViewState threadView, String runId) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => FeedbackReasonDialog(
        loadInitialText: () => threadView.fetchRunFeedback(runId),
        onSubmit: (reason) => threadView.submitFeedback(
          runId,
          FeedbackType.thumbsDown,
          reason.trim().isEmpty ? null : reason.trim(),
        ),
      ),
    );
  }

  Future<void> _showRenameDialog(String threadId, String currentName) async {
    await showDialog<void>(
      context: context,
      builder: (_) => RenameDialog(
        initialName: currentName,
        onAction: (name) => _state.threadList.renameThread(threadId, name),
      ),
    );
  }

  Future<void> _showPropertiesDialog(ThreadInfo held) async {
    // The row may be older than the thread (see
    // ThreadListState.currentProperties).
    final thread = await _state.threadList.currentProperties(held);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => ThreadPropertiesDialog(
        thread: thread,
        labels: _labelsState.catalogue,
        onSave: ({
          required name,
          required description,
          required labelIds,
        }) =>
            _state.threadList.saveThreadProperties(
          thread,
          name: name,
          description: description,
          labelIds: labelIds,
        ),
        // No labels tab to jump to from inside a room.
        onEditLabel: null,
      ),
    );
  }

  Future<void> _showDeleteDialog(String threadId) async {
    await showDialog<void>(
      context: context,
      builder: (_) => AsyncActionDialog(
        title: 'Delete Thread',
        contentBuilder: (_) =>
            const Text('Delete this thread? This cannot be undone.'),
        actionLabel: 'Delete',
        isDestructive: true,
        onAction: () => _state.deleteThread(threadId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Rebuild the rail's room dots when a read marker is stamped (here or by
    // the lobby). Marker writes go through the shared store, not setState.
    _roomReadMarkers.markers.watch(context);
    _serverReadMarkers.markers.watch(context);
    final threadListStatus = _state.threadList.threads.watch(context);
    final selectedThreadId = _state.activeThreadView?.threadId;
    final unreadThreadIds =
        _unreadThreadIds(threadListStatus, selectedThreadId);
    final roomStatus = _state.room.watch(context);
    final room = roomStatus is RoomLoaded ? roomStatus.room : null;
    final roomName = room?.name ?? widget.roomId;
    final sidebarHidden =
        widget.threadSidebarHidden.isOn.watch(context) || _pdfExpanded;
    // Under a page the room is offstage. The LayoutBuilder in
    // [_withPdfViewer] keeps the constraints it last had, so it cannot see
    // the content area widen.
    // [presentsAsDialog] subscribes the room to the window's size, so the
    // room rebuilds as the window changes. Once the window fits a dialog, a
    // page that is not full screen comes down. Layout then puts the viewer
    // beside the chat or in a dialog.
    final windowFitsDialog = presentsAsDialog(context);
    if (_presentedPdfRoute is PageRoute &&
        windowFitsDialog &&
        !_pdfFullScreen) {
      _dismissPresentedPdfAfterFrame();
    }

    return Focus(
      autofocus: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= SoliplexBreakpoints.tablet;
          // Wide layouts have no AppBar, so the in-page header carries the
          // thread sidebar toggle, the room title and its trailing actions.
          // Narrow layouts show the title in the AppBar, reach threads through
          // its drawer, and hoist those actions up beside it (issue #465).
          final built = _buildContent(
            room,
            showHeader: isWide,
            sidebarHidden: sidebarHidden,
          );
          final content = built.content;

          if (isWide) {
            final sidebar = ThreadSidebar(
              threadListStatus: threadListStatus,
              selectedThreadId: selectedThreadId,
              onThreadSelected: _onThreadSelected,
              onCreateThread: _state.createThread,
              onRetryThreads: () => _state.threadList.refresh(),
              onReauthenticate: _onReauthenticate,
              quizzes: room?.quizzes ?? const {},
              onQuizTapped: _onQuizTapped,
              onThreadProperties: _showPropertiesDialog,
              onRenameThread: _showRenameDialog,
              onDeleteThread: _showDeleteDialog,
              onMarkThreadRead: (threadId) => _stampThreadRead((
                serverId: widget.serverEntry.serverId,
                roomId: widget.roomId,
                threadId: threadId,
              )),
              runningThreadIds: _state.runningThreadIds,
              unreadThreadIds: unreadThreadIds,
            );
            return Scaffold(
              // No AppBar here, so SafeArea guards every edge: the rail/sidebar
              // headers clear the status bar and side notches, and the chat
              // composer clears the home indicator.
              body: SafeArea(
                child: Row(
                  children: [
                    SizedBox(width: RoomRail.width, child: _buildRail()),
                    const VerticalDivider(width: 1),
                    if (!sidebarHidden) ...[
                      SizedBox(width: _sidebarWidth, child: sidebar),
                      const VerticalDivider(width: 1),
                    ],
                    Expanded(child: content),
                  ],
                ),
              ),
            );
          }

          return Scaffold(
            appBar: AppBar(
              // Grow the toolbar to fit the two-line title so the server line
              // is never clipped at large OS text sizes (issue #485).
              toolbarHeight: _titleBarHeight(context),
              leading: Builder(
                builder: (context) => IconButton(
                  icon: const Icon(Icons.menu),
                  tooltip:
                      MaterialLocalizations.of(context).openAppDrawerTooltip,
                  onPressed: () => Scaffold.of(context).openDrawer(),
                ),
              ),
              title: _roomTitle(roomName),
              actions: built.headerActions,
            ),
            drawer: Drawer(
              key: _drawerKey,
              child: Builder(
                builder: (drawerContext) => SafeArea(
                  // Both panels fold into the drawer on narrow viewports: the
                  // rooms rail on the left, the thread list filling the rest.
                  child: Row(
                    children: [
                      SizedBox(
                        width: RoomRail.width,
                        child: _buildRail(
                          onNavigate: () => Navigator.pop(drawerContext),
                        ),
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: ThreadSidebar(
                          threadListStatus: threadListStatus,
                          selectedThreadId: selectedThreadId,
                          onThreadSelected: (threadId) {
                            Navigator.pop(drawerContext);
                            _onThreadSelected(threadId);
                          },
                          onCreateThread: () {
                            Navigator.pop(drawerContext);
                            _state.createThread();
                          },
                          runningThreadIds: _state.runningThreadIds,
                          unreadThreadIds: unreadThreadIds,
                          onRetryThreads: () => _state.threadList.refresh(),
                          onReauthenticate: _onReauthenticate,
                          quizzes: room?.quizzes ?? const {},
                          onQuizTapped: _onQuizTapped,
                          onThreadProperties: (thread) {
                            // Close the drawer first: the dialog would
                            // otherwise open behind it.
                            Navigator.pop(drawerContext);
                            _showPropertiesDialog(thread);
                          },
                          onRenameThread: (id, name) {
                            Navigator.pop(drawerContext);
                            _showRenameDialog(id, name);
                          },
                          onDeleteThread: (id) {
                            Navigator.pop(drawerContext);
                            _showDeleteDialog(id);
                          },
                          onMarkThreadRead: (threadId) => _stampThreadRead((
                            serverId: widget.serverEntry.serverId,
                            roomId: widget.roomId,
                            threadId: threadId,
                          )),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // The AppBar consumes the top inset; SafeArea adds the bottom (home
            // indicator) and side guards the chat composer otherwise misses.
            body: SafeArea(top: false, child: content),
          );
        },
      ),
    );
  }

  /// Builds the always-visible rooms rail. [onNavigate] (the drawer pop) runs
  /// before any navigation when the rail lives inside the narrow drawer.
  Widget _buildRail({VoidCallback? onNavigate}) {
    final rooms = _serverRooms;
    final order = rooms == null
        ? null
        : orderRoomsForRail(
            rooms,
            _roomActivity,
            _unreadRoomIds,
            selectedRoomId: widget.roomId,
          );
    return RoomRail(
      rooms: order?.rooms,
      dividerIndex: order?.dividerIndex,
      roomsError: _serverRoomsError,
      onRetryRooms: () => setState(_fetchServerRooms),
      unreadRoomIds: _unreadRoomIds,
      onMarkRoomRead: _markRoomRead,
      selectedRoomId: widget.roomId,
      onSelectRoom: (roomId) {
        onNavigate?.call();
        if (roomId == widget.roomId) return;
        context.go(AppRoutes.room(widget.serverEntry.alias, roomId));
      },
      onBackToLobby: () {
        onNavigate?.call();
        _onBackToLobby();
      },
      entry: widget.serverEntry,
      onDiagnostics: () {
        onNavigate?.call();
        _onDiagnostics();
      },
      onVersions: () {
        onNavigate?.call();
        _onVersions();
      },
      onPreferences: () {
        onNavigate?.call();
        _onPreferences();
      },
    );
  }

  void _restoreUnsentText(String? unsentText) {
    if (unsentText == null) return;
    // Quotes went out ahead of the text (see onSend); they go back to the
    // chips, and only what was typed goes back to the field.
    final (:quotes, :rest) = parseQuotedContext(unsentText);
    if (quotes.isNotEmpty && !identical(unsentText, _quotesRestoredFrom)) {
      _quotesRestoredFrom = unsentText;
      final threadId = widget.threadId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _quotes.restore(threadId, quotes);
      });
    }
    if (rest.isEmpty || _chatController.text.isNotEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _chatController.restoreDraft(rest);
    });
  }

  /// Builds the chat content column. [showHeader] draws the in-page header
  /// inside the column; callers that suppress it show the room title elsewhere
  /// and place [headerActions] beside it. [headerActions] is built either way,
  /// so callers that keep the in-page header can ignore it — the header builds
  /// its own copy. [sidebarHidden] is whether the thread sidebar is hidden, by
  /// the stored choice or by an expanded viewer: the state the header's toggle
  /// shows. A tap stores its opposite and ends an expanded viewer.
  ({Widget content, List<Widget> headerActions}) _buildContent(
    Room? room, {
    required bool showHeader,
    required bool sidebarHidden,
  }) {
    final threadView = _state.activeThreadView;
    final roomScopeRenders = _roomScopeRenders(room);
    final messagesStatus = threadView?.messages.watch(context);

    final UploadsStatus roomStatus = roomScopeRenders
        ? _state.uploadTracker.roomUploads(widget.roomId).watch(context)
        : const UploadsLoaded(<DisplayUpload>[]);
    final threadId = threadView?.threadId;
    final threadAttachEnabled =
        threadId != null && (room?.acceptsThreadUploads ?? false);
    final UploadsStatus threadStatus = threadAttachEnabled
        ? _state.uploadTracker
            .threadUploads(widget.roomId, threadId)
            .watch(context)
        : const UploadsLoaded(<DisplayUpload>[]);
    final WorkdirFilesStatus workspaceStatus = threadId != null
        ? _workdirs.files(threadId).watch(context)
        : const WorkdirFilesLoaded(<WorkdirFile>[]);

    // The flag records that the user asked for the panel. With no section
    // able to show anything the control that would take the ask back is gone
    // too, so the ask lapses here rather than reopening the panel over whatever
    // arrives next — dismissing the last row is the ordinary way to get here,
    // and it reads as "done", not as "hold this open".
    //
    // Assigned rather than `setState`: with no content the flag cannot reach
    // this frame's output, since the panel below is gated on it and the control
    // that renders it selected is withheld by the same test. Nothing to
    // rebuild, so nothing to schedule.
    if (!_panelHasContent(roomStatus, threadStatus, workspaceStatus)) {
      _filesExpanded = false;
    }

    final body = threadView == null || messagesStatus == null
        ? _buildNoThreadBody(room)
        : _buildThreadBody(threadView, room, messagesStatus);

    return (
      content: _withPdfViewer(
        showHeader: showHeader,
        sidebarHidden: sidebarHidden,
        chat: Column(
          children: [
            StatusMessageBanner(
              key: ValueKey(widget.serverEntry.serverUrl),
              baseUrl: widget.serverEntry.serverUrl,
              client: widget.serverEntry.httpClient,
              serverLabel: widget.serverEntry.displayName,
            ),
            if (showHeader)
              _buildRoomHeader(
                room,
                roomStatus,
                threadStatus,
                workspaceStatus,
                sidebarHidden: sidebarHidden,
              ),
            // Below the header slot, so the band lands under the app bar on
            // narrow layouts and under the in-page header on wide ones.
            const ChatClassificationBand(),
            if (_filesExpanded)
              _buildFilePanel(
                room,
                roomStatus,
                threadStatus,
                workspaceStatus,
                threadId,
              ),
            Expanded(child: _capWidth(body)),
            _capWidth(_buildChatInput(threadView, room, messagesStatus)),
            // Last in the column so the caveat is the last thing read before
            // sending.
            _capWidth(ChatAiDisclaimer(appName: widget.appName)),
          ],
        ),
      ),
      // Shown only in the narrow layout's AppBar, narrower than
      // SoliplexBreakpoints.tablet and so always compact.
      headerActions: _buildRoomHeaderActions(
        roomStatus,
        threadStatus,
        workspaceStatus,
        Theme.of(context),
        compact: true,
      ),
    );
  }

  /// Puts the PDF viewer beside [chat] when the content area holds both, and
  /// presents it over the chat when it does not or the reader chose full
  /// screen. A presented viewer comes down once the content area holds both,
  /// unless it is full screen. Offers the conversation's quote cards a way to
  /// open it.
  ///
  /// [chat] is always the first child of the same row, so opening and closing
  /// the viewer never re-inflates the conversation: the composer keeps its
  /// text input connection and the timeline its scroll position.
  /// [sidebarHidden] is whether the thread sidebar is hidden, which decides
  /// whether expanding would widen the viewer.
  Widget _withPdfViewer({
    required bool showHeader,
    required bool sidebarHidden,
    required Widget chat,
  }) =>
      RoomPdfScope(
        open: _openPdf,
        openQuote: _openQuote,
        child: MarkdownLinkScope(
          onLink: _openPdfLink,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final total = constraints.maxWidth;
              final target = _pdfTarget;
              final fits = showHeader &&
                  total >= 2 * PdfViewerPane.minWidth + _PdfPaneDivider.width;
              final roomOnTop = ModalRoute.isCurrentOf(context) ?? false;
              // Covered, the room keeps its last width, so the request waits
              // for a layout on top.
              if (_pdfChatRequested && roomOnTop) {
                _pdfChatRequested = false;
                if (!fits) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _closePdf();
                  });
                }
              }
              final presented = target != null && (!fits || _pdfFullScreen);
              final beside =
                  target != null && fits && !_pdfPresented && !_pdfFullScreen;
              final holdViewer = presented &&
                  _presentedPdfRoute == null &&
                  _pdfViewerKey.currentContext != null;
              // The viewer is presented only while the room is the top
              // screen, never over a screen such as a sign-out warning.
              // Reading isCurrentOf above runs this layout again once the
              // room is on top, which presents a viewer that had to wait. It
              // also runs this layout as the presented viewer covers the room.
              // In that frame the route builds first and takes [_pdfViewerKey]
              // from the held viewer. [_presentedPdfRoute] is set by then.
              // The held viewer drops out of the row. Without this layout,
              // Flutter reports a duplicate GlobalKey.
              if (presented && roomOnTop) {
                _presentPdfAfterFrame();
              }
              if (target != null && fits && _pdfPresented && !_pdfFullScreen) {
                _dismissPresentedPdfAfterFrame();
              }
              double paneAt(double fraction) => (total * fraction).clamp(
                    PdfViewerPane.minWidth,
                    total - _PdfPaneDivider.width - PdfViewerPane.minWidth,
                  );
              final paneWidth = beside ? paneAt(_pdfPaneFraction) : 0.0;
              // Expanded, the control offers Reset. Otherwise expanding
              // hides the sidebar, which widens the pane by itself; with it
              // already hidden, only a wider split does, and where neither
              // would change anything the control offers Reset.
              final canExpand = beside &&
                  !_pdfExpanded &&
                  (!sidebarHidden || paneAt(_expandedFraction) > paneWidth);
              return Row(
                children: [
                  Expanded(child: chat),
                  // Holds the viewer, unseen, until the route presenting it
                  // builds and takes it. That is a frame later, or once a
                  // screen over the room closes. Offstage still lays the
                  // viewer out. At the opening zoom,
                  // [KeepPlaceSizeDelegateProvider] refits the zoom to that
                  // width. At zero width the fit is the whole document, which
                  // sends the reader back to the first page.
                  if (holdViewer)
                    SizedBox(
                      width: 0,
                      child: OverflowBox(
                        minWidth: PdfViewerPane.minWidth,
                        maxWidth: PdfViewerPane.minWidth,
                        alignment: Alignment.centerLeft,
                        child: Offstage(
                          child: KeyedSubtree(
                            key: _pdfViewerKey,
                            child: _buildPdfPane(
                              target,
                              page: _pdfPage,
                              onClose: _closePdf,
                              autofocus: false,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (beside) ...[
                    _PdfPaneDivider(
                      onDrag: (dx) => setState(() {
                        _pdfPaneFraction =
                            ((paneWidth - dx) / total).clamp(0.2, 0.8);
                      }),
                    ),
                    SizedBox(
                      width: paneWidth,
                      child: Focus(
                        focusNode: _pdfPaneFocus,
                        skipTraversal: true,
                        child: KeyedSubtree(
                          key: _pdfViewerKey,
                          child: _buildPdfPane(
                            target,
                            page: _pdfPage,
                            onClose: _closePdf,
                            autofocus: false,
                            fullScreen: PdfFullScreen(
                              exit: false,
                              onPressed: _enterFullScreen,
                            ),
                            expand: canExpand
                                ? PdfExpand(
                                    reset: false,
                                    onPressed: _expandPdf,
                                  )
                                : PdfExpand(
                                    reset: true,
                                    onPressed: _resetPdfLayout,
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      );

  /// Opens a `.pdf` link from a message in the viewer: one of the server's
  /// own uploads with this client's credentials, any other with none.
  /// Leaves every other link to the platform.
  bool _openPdfLink(String href) {
    final target = pdfTargetForHref(
      href,
      serverUrl: widget.serverEntry.serverUrl,
    );
    if (target == null) return false;
    _openPdf(target);
    return true;
  }

  void _openPdf(PdfOpenTarget target, {int page = 1}) {
    _openedPdfs.add(target);
    setState(() {
      _pdfTarget = target;
      _pdfPage = page;
      _pdfOpens++;
    });
  }

  /// Opens a cited PDF at the citation's passage, with the thread's other
  /// citations of the document to step through.
  void _openCitation(
    SourceReference cited,
    Map<String, MessageState> messageStates,
  ) =>
      _openPdf(
        CitationPdfTarget.opened(
          cited,
          messageStates.values.expand((state) => state.sourceReferences),
          roomId: widget.roomId,
        ),
      );

  /// The server has no file for a cited document: closes the viewer with
  /// [close] and shows the citation's pages as the server renders them.
  void _showCitationPages(SourceReference citation, VoidCallback close) {
    _logger.info(
      'Cited PDF unavailable; showing its rendered pages',
      attributes: {
        'room': widget.roomId,
        'database': citation.database,
        'document': citation.documentId,
        'chunk': citation.chunkId,
      },
    );
    close();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ChunkVisualizationPage.showCitation(
          context: context,
          api: widget.serverEntry.connection.api,
          roomId: widget.roomId,
          source: citation,
        ),
      );
    });
  }

  void _closePdf() {
    if (_pdfTarget == null) return;
    setState(_clearPdf);
  }

  /// Forgets the open PDF, and with it full screen and an expanded layout.
  /// Callers rebuild.
  void _clearPdf() {
    _pdfTarget = null;
    _pdfFullScreen = false;
    _leaveExpanded();
  }

  /// Shows the viewer as a page filling the window. A viewer presented over
  /// the conversation comes down first, and layout presents it again.
  void _enterFullScreen() {
    setState(() => _pdfFullScreen = true);
    _dismissPresentedPdfAfterFrame();
  }

  /// Takes the full-screen page down. Layout then puts the viewer beside the
  /// chat or in a dialog, as the window has room for.
  void _leaveFullScreen() {
    setState(() => _pdfFullScreen = false);
    _dismissPresentedPdfAfterFrame();
  }

  /// Leaves full screen to show the chat. The viewer stays beside the chat
  /// where both fit, and the PDF closes where they do not.
  void _backToChat() {
    _pdfChatRequested = true;
    _leaveFullScreen();
  }

  /// The split expanding sets: three quarters, or the reader's split if
  /// wider.
  double get _expandedFraction =>
      math.max(_pdfExpandedFraction, _pdfPaneFraction);

  void _expandPdf() => setState(() {
        _pdfPaneFraction = _expandedFraction;
        _pdfExpanded = true;
      });

  void _resetPdfLayout() => setState(_resetSplit);

  /// Leaves expanded mode, if on, for the default split; a split the reader
  /// dragged without expanding is kept. Callers rebuild.
  void _leaveExpanded() {
    if (_pdfExpanded) _resetSplit();
  }

  /// The default split, out of expanded mode. Callers rebuild.
  void _resetSplit() {
    _pdfPaneFraction = _pdfDefaultFraction;
    _pdfExpanded = false;
  }

  /// Reopens the file [quote] came from, at its page. A quote taken this
  /// visit knows its file; one read back from a sent message knows only the
  /// file's name, so it is looked for among the room's.
  void _openQuote(PdfQuote quote) {
    final target = quote.source ?? _findQuotedFile(quote.documentTitle);
    if (target == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("Can't find ${quote.documentTitle} in this thread."),
        ),
      );
      return;
    }
    _openPdf(target, page: quote.pageNumber);
  }

  PdfOpenTarget? _findQuotedFile(String title) {
    final roomId = widget.roomId;
    final threadId = widget.threadId;
    List<PdfOpenTarget> uploads(
      UploadsStatus status,
      PdfOpenTarget Function(String filename) target,
    ) =>
        switch (status) {
          UploadsLoaded(:final uploads) => [
              for (final upload in uploads)
                if (upload is PersistedUpload) target(upload.filename),
            ],
          _ => const [],
        };
    final tracker = _state.uploadTracker;
    return resolveQuoteTarget(
      title,
      opened: _openedPdfs,
      threadUploads: threadId == null
          ? const []
          : uploads(
              tracker.threadUploads(roomId, threadId).peek(),
              (name) => ThreadUploadPdf(
                roomId: roomId,
                threadId: threadId,
                filename: name,
              ),
            ),
      roomUploads: uploads(
        tracker.roomUploads(roomId).peek(),
        (name) => RoomUploadPdf(roomId: roomId, filename: name),
      ),
      workdirFiles: threadId == null
          ? const []
          : switch (_workdirs.files(threadId).peek()) {
              WorkdirFilesLoaded(:final files) => [
                  for (final file in files)
                    WorkdirPdf(roomId: roomId, threadId: threadId, file: file),
                ],
              _ => const [],
            },
    );
  }

  Widget _buildPdfPane(
    PdfOpenTarget target, {
    required int page,
    required VoidCallback onClose,
    VoidCallback? onQuoteAdded,
    PdfFullScreen? fullScreen,
    PdfExpand? expand,
    required bool autofocus,
  }) {
    final api = widget.serverEntry.connection.api;
    if (target is CitationPdfTarget) {
      return CitationPdfViewer(
        key: ValueKey(target.key),
        target: target,
        api: api,
        onUnavailable: (citation) => _showCitationPages(citation, onClose),
        pane: (
          source, {
          required page,
          required passage,
          required banner,
          required citedPages,
          required onPageCount,
        }) =>
            _pdfViewerPane(
          target,
          source,
          page: page,
          passage: passage,
          banner: banner,
          citedPages: citedPages,
          onPageCount: onPageCount,
          onClose: onClose,
          onQuoteAdded: onQuoteAdded,
          fullScreen: fullScreen,
          expand: expand,
          autofocus: autofocus,
        ),
      );
    }
    return _pdfViewerPane(
      target,
      pdfViewerSourceFor(target, api),
      page: page,
      onClose: onClose,
      onQuoteAdded: onQuoteAdded,
      fullScreen: fullScreen,
      expand: expand,
      autofocus: autofocus,
    );
  }

  Widget _pdfViewerPane(
    PdfOpenTarget target,
    PdfViewerSource source, {
    required int page,
    required VoidCallback onClose,
    VoidCallback? onQuoteAdded,
    PdfPassage? passage,
    Widget? banner,
    Set<int>? citedPages,
    void Function(int pageCount)? onPageCount,
    PdfFullScreen? fullScreen,
    PdfExpand? expand,
    required bool autofocus,
  }) =>
      PdfViewerPane(
        source: source,
        initialPage: page,
        openCount: _pdfOpens,
        passage: passage,
        banner: banner,
        loadIndexedText:
            indexedTextFor(target, widget.serverEntry.connection.api),
        citedPages: citedPages,
        onPageCount: onPageCount,
        documentViewFactory: widget.pdfDocumentViewFactory,
        onClose: onClose,
        onAskAbout: (selection) {
          _quotes.add(
            widget.threadId,
            PdfQuote(
              text: selection.text,
              documentTitle: target.title,
              pageNumber: selection.pageNumber,
              source: target,
            ),
          );
          onQuoteAdded?.call();
        },
        download: _pdfDownloadFor(target),
        fullScreen: fullScreen,
        expand: expand,
        autofocus: autofocus,
      );

  /// [target]'s download, the one its row in the files panel shows when a
  /// list here holds the file. Null for a link or a RAG document.
  PdfDownload? _pdfDownloadFor(PdfOpenTarget target) {
    final source = fileSourceOf(target);
    final file = _listedFile(target);
    if (source == null || file == null) return null;
    final downloads = widget.downloadRegistry.downloadsFor(
      entry: widget.serverEntry,
      source: source,
    );
    return PdfDownload(
      state: () => downloads.stateOf(file),
      start: (context) => startDownload(context, downloads, file),
    );
  }

  /// [target]'s file as its list reports it, which a download needs for its
  /// name and size. An upload target carries only its name, so it is looked
  /// up; one no list here holds (another room's or thread's, or a list not
  /// loaded yet) is downloaded by its name, with no size to warn by.
  ServedFile? _listedFile(PdfOpenTarget target) {
    FileUpload? listed(UploadsStatus status, String filename) =>
        switch (status) {
          UploadsLoaded(:final uploads) => [
              for (final upload in uploads)
                if (upload is PersistedUpload && upload.filename == filename)
                  upload.file,
            ].firstOrNull,
          _ => null,
        };
    // Only this room's and this thread's lists are loaded here; asking the
    // tracker for another's would create an entry for it that nothing loads.
    final tracker = _state.uploadTracker;
    final roomId = widget.roomId;
    final threadId = widget.threadId;
    return switch (target) {
      WorkdirPdf(:final file) => file,
      RoomUploadPdf(roomId: final room, :final filename) when room == roomId =>
        listed(tracker.roomUploads(roomId).peek(), filename) ??
            _UnlistedUpload(filename),
      ThreadUploadPdf(
        roomId: final room,
        threadId: final thread,
        :final filename,
      )
          when room == roomId && thread == threadId =>
        listed(tracker.threadUploads(roomId, thread).peek(), filename) ??
            _UnlistedUpload(filename),
      RoomUploadPdf(:final filename) ||
      ThreadUploadPdf(:final filename) =>
        _UnlistedUpload(filename),
      LinkPdf() || CitationPdfTarget() || RagDocumentPdf() => null,
    };
  }

  /// Shows the open PDF over the conversation, where the content area is too
  /// narrow for it beside or the reader chose full screen: a dialog at
  /// [presentsAsDialog] widths, a page of its own below them. In full screen
  /// it is a page at any width. When the reader closes it, the PDF closes.
  /// [_dismissPresentedPdfAfterFrame] takes it down and keeps the PDF open.
  /// [_closeScreensOverRoomAfterFrame] takes it down after the PDF is
  /// cleared. The [_closePdf] that follows then does nothing.
  void _presentPdfAfterFrame() {
    if (_pdfPresented) return;
    _pdfPresented = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final target = _pdfTarget;
      if (!mounted || target == null) {
        _pdfPresented = false;
        return;
      }
      final fullScreen = _pdfFullScreen;
      final dismissedForLayout = await presentPdfViewer(
        context,
        fillWindow: fullScreen,
        build: (viewerContext, close) {
          _presentedPdfRoute = ModalRoute.of(viewerContext);
          // Reading isCurrentOf rebuilds this when the viewer is on top
          // again, as when a menu or another screen over it closes. The room
          // must then lay out again, because a dismiss skips a covered viewer
          // and nothing else retries it.
          if (ModalRoute.isCurrentOf(viewerContext) ?? false) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() {});
            });
          }
          // Reading the window's size rebuilds this as the window resizes.
          // Below dialog widths the viewer is a page anyway, so a full-screen
          // page acts as a plain one: no Full screen control, and Back
          // closes the PDF.
          final atDialogWidths = presentsAsDialog(viewerContext);
          final viewer = KeyedSubtree(
            key: _pdfViewerKey,
            child: _buildPdfPane(
              target,
              page: _pdfPage,
              onClose: close,
              autofocus: true,
              fullScreen: atDialogWidths
                  ? PdfFullScreen(
                      exit: fullScreen,
                      onPressed:
                          fullScreen ? _leaveFullScreen : _enterFullScreen,
                    )
                  : null,
              onQuoteAdded: () => ScaffoldMessenger.of(viewerContext)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  SnackBar(
                    content: const Text('Added to your message'),
                    action: SnackBarAction(
                      label: 'Back to chat',
                      onPressed: fullScreen ? _backToChat : close,
                    ),
                  ),
                ),
            ),
          );
          if (!fullScreen || !atDialogWidths) return viewer;
          // Back and Escape leave full screen and keep the PDF open. Close
          // and the dismiss that leaving uses pop the route directly, which
          // PopScope does not block. The autofocused FocusScope keeps focus
          // under the action: a field that a click unfocuses hands focus to
          // this scope rather than to the route's.
          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _leaveFullScreen();
            },
            child: Actions(
              actions: {
                DismissIntent: CallbackAction<DismissIntent>(
                  onInvoke: (_) => _leaveFullScreen(),
                ),
              },
              child: FocusScope(autofocus: true, child: viewer),
            ),
          );
        },
      );
      _pdfPresented = false;
      _presentedPdfRoute = null;
      if (!mounted) return;
      if (dismissedForLayout ?? false) {
        setState(() {});
      } else {
        _closePdf();
      }
    });
  }

  /// Closes the viewer presented over the conversation without closing the
  /// PDF. Layout then puts the same viewer beside the chat or presents it
  /// again, where the reader left it.
  ///
  /// It closes the viewer only while the viewer is the top screen. A menu,
  /// a password prompt or a screen the viewer did not open, such as a
  /// sign-out warning, keeps it in place until that screen closes. A viewer
  /// already closing is not the top screen either.
  ///
  /// Pops with true, which tells [_presentPdfAfterFrame] the close was not
  /// the reader's.
  void _dismissPresentedPdfAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final route = _presentedPdfRoute;
      if (route == null || !route.isCurrent) return;
      route.navigator!.pop(true);
    });
  }

  /// Closes every route above the room's page after this frame.
  void _closeScreensOverRoomAfterFrame() {
    final page = ModalRoute.of(context)!;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !page.isActive) return;
      page.navigator!.popUntil((route) => route == page);
    });
  }

  /// Centers [child] within [_maxContentWidth] so the conversation column does
  /// not stretch across ultrawide displays. A no-op on narrower viewports,
  /// where the child already fits inside the cap.
  Widget _capWidth(Widget child) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _maxContentWidth),
          child: child,
        ),
      );

  Widget _buildRoomHeader(
    Room? room,
    UploadsStatus roomStatus,
    UploadsStatus threadStatus,
    WorkdirFilesStatus workspaceStatus, {
    required bool sidebarHidden,
  }) {
    final theme = Theme.of(context);
    final roomName = room?.name ?? widget.roomId;

    // Measures the pane, not the row inside its padding, so the header goes
    // compact at the same width as the composer. The sidebars can leave the
    // pane narrower than a phone even in a wide window.
    return LayoutBuilder(
      builder: (context, constraints) => Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: SoliplexSpacing.s4, vertical: SoliplexSpacing.s2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            IconButton(
              icon: Icon(sidebarHidden ? Icons.menu : Icons.menu_open),
              tooltip: sidebarHidden ? 'Show threads' : 'Hide threads',
              // A failed save is logged by the flag, and the choice still
              // holds for the session. Choosing here also ends an expanded
              // viewer at the default split: the stored choice takes over
              // from the sidebar expanding hid.
              onPressed: () {
                unawaited(widget.threadSidebarHidden.set(!sidebarHidden));
                setState(_leaveExpanded);
              },
              visualDensity: VisualDensity.compact,
            ),
            // Expanded (not Flexible + Spacer): the title takes all the free
            // space and pins the trailing buttons to the right edge. A
            // Flexible beside a Spacer would split the free space and leave
            // the buttons stranded mid-row.
            Expanded(child: _roomTitle(roomName)),
            ..._buildRoomHeaderActions(
              roomStatus,
              threadStatus,
              workspaceStatus,
              theme,
              compact: constraints.maxWidth < SoliplexBreakpoints.tablet,
            ),
          ],
        ),
      ),
    );
  }

  /// The header's trailing controls: the files toggle (hidden when none of its
  /// three sections has anything to show) and the room-info button.
  List<Widget> _buildRoomHeaderActions(
    UploadsStatus roomStatus,
    UploadsStatus threadStatus,
    WorkdirFilesStatus workspaceStatus,
    ThemeData theme, {
    required bool compact,
  }) {
    final documentsButton = _buildDocumentsButton(
      roomStatus,
      threadStatus,
      workspaceStatus,
      theme,
      compact: compact,
    );
    return [
      if (documentsButton != null) documentsButton,
      IconButton(
        icon: const Icon(Icons.info_outline),
        tooltip: 'Room info',
        onPressed: _onRoomInfo,
        visualDensity: VisualDensity.compact,
      ),
    ];
  }

  /// The header title: the room name over the server it lives on, so a user
  /// with several servers connected can see which one this room belongs to.
  Widget _roomTitle(String roomName) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    // Either line can ellipsize, most often in a narrow header, so the tooltip
    // carries both in full. Aligned so the tooltip anchors to the text, not
    // the width the title stretches across; excluded from semantics because
    // screen readers already read the text.
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Tooltip(
        message: '$roomName\n$_serverLabel',
        excludeFromSemantics: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              roomName,
              style: theme.textTheme.titleMedium,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // A link glyph replaces the noisy `https://` scheme as the
                // "this is the server address" cue (issue #485). Sized from the
                // OS text scale rather than fixed, so it does not shrink to a
                // dot beside enlarged text.
                Icon(
                  Icons.link,
                  size: MediaQuery.textScalerOf(context).scale(14),
                  color: muted,
                ),
                const SizedBox(width: SoliplexSpacing.s1),
                Flexible(
                  child: Text(
                    _serverLabel,
                    style: theme.textTheme.labelSmall?.copyWith(color: muted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// The server's display label: a name when the server publishes one, else
  /// its address with the `http(s)://` scheme stripped — the scheme is visual
  /// noise in the header and the leading link glyph already signals "server
  /// address" (issue #485). [ServerEntry.listLabel] composes from the name and
  /// the URL, so the scheme regex never sees a name.
  String get _serverLabel => widget.serverEntry.listLabel;

  /// Toolbar height that fits the two lines of [_roomTitle] at the current text
  /// scale. A toolbar is a fixed [kToolbarHeight] box that clips an oversized
  /// title and reports nothing, so the height is measured from the same styles
  /// [_roomTitle] renders — keep the two in step.
  double _titleBarHeight(BuildContext context) {
    final theme = Theme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    double lineHeight(TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: 'Ag', style: style),
        textDirection: Directionality.of(context),
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final height = painter.height;
      painter.dispose();
      return height;
    }

    final content = lineHeight(theme.textTheme.titleMedium) +
        lineHeight(theme.textTheme.labelSmall);
    // s2 of breathing room above and below the two lines.
    final needed = content + SoliplexSpacing.s2 * 2;
    return needed > kToolbarHeight ? needed : kToolbarHeight;
  }

  /// The top-right documents button: the toggle for the files panel. Returns
  /// null to hide it when none of the panel's three sections has anything to
  /// show. The icon reflects state: a spinner while an upload list loads or an
  /// upload is in flight, an error glyph on a failed list or upload, else a
  /// folder that opens with the panel.
  ///
  /// The total count, every file the panel's three sections list (failed and
  /// in-flight uploads included), is what makes the files noticeable: spelled
  /// out beside the icon, or as a badge on it when [compact]. Neither the
  /// count nor the tooltip's per-section breakdown shows until every section
  /// has loaded, so a partial total never reads as complete.
  Widget? _buildDocumentsButton(
    UploadsStatus roomStatus,
    UploadsStatus threadStatus,
    WorkdirFilesStatus workspaceStatus,
    ThemeData theme, {
    required bool compact,
  }) {
    final roomFiles = _uploadsOrNull(roomStatus);
    final threadFiles = _uploadsOrNull(threadStatus);

    final anyLoading =
        roomStatus is UploadsLoading || threadStatus is UploadsLoading;
    final anyFailed =
        roomStatus is UploadsFailed || threadStatus is UploadsFailed;

    if (!_panelHasContent(roomStatus, threadStatus, workspaceStatus)) {
      return null;
    }

    final all = [...?roomFiles, ...?threadFiles];
    final anyPending = all.any((e) => e is PendingUpload);
    final anyUploadFailed = all.any((e) => e is FailedUpload);
    final isError =
        anyFailed || anyUploadFailed || workspaceStatus is WorkdirFilesFailed;

    final Widget icon;
    if (anyLoading || anyPending) {
      // Without ExcludeSemantics the spinner's loading-spinner role merges
      // into the button, and the web announces it in place of the button's.
      icon = const ExcludeSemantics(
        child: SizedBox.square(
          dimension: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    } else if (isError) {
      icon = Icon(Icons.error_outline, color: theme.colorScheme.error);
    } else {
      icon = Icon(_filesExpanded ? Icons.folder_open : Icons.folder);
    }

    final (label, count) = switch ((roomFiles, threadFiles, workspaceStatus)) {
      (final room?, final thread?, WorkdirFilesLoaded(:final files)) => (
          filesButtonLabel(
            roomCount: room.length,
            threadCount: thread.length,
            workspaceCount: files.length,
          ),
          room.length + thread.length + files.length,
        ),
      _ => ('Files', null),
    };

    final scheme = theme.colorScheme;
    // One IconButton for both forms, so either keeps its tooltip and selected
    // state inside the button's semantics node.
    return IconButton(
      style: IconButton.styleFrom(
        foregroundColor: scheme.primary,
        backgroundColor: _filesExpanded ? scheme.surfaceContainerHighest : null,
      ),
      // Matches the room-info button beside it.
      visualDensity: VisualDensity.compact,
      isSelected: _filesExpanded,
      tooltip: label,
      onPressed: () {
        _logger.debug(
          _filesExpanded ? 'files panel closed' : 'files panel opened',
        );
        setState(() => _filesExpanded = !_filesExpanded);
      },
      icon: compact
          ? Badge.count(
              count: count ?? 0,
              isLabelVisible: count != null,
              // Primary, not Badge's default colorScheme.error: that colour
              // marks this button's error glyph, which the badge can sit on.
              backgroundColor: scheme.primary,
              textColor: scheme.onPrimary,
              child: icon,
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                const SizedBox(width: SoliplexSpacing.s2),
                Text(
                  filesButtonText(count),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
    );
  }

  List<DisplayUpload>? _uploadsOrNull(UploadsStatus s) =>
      s is UploadsLoaded ? s.uploads : null;

  /// Whether the files panel has anything to show in any of its three
  /// sections.
  ///
  /// Withholds the control that toggles the panel, and retires the ask that
  /// opens it, so the panel cannot outlive either. That control is the only way
  /// to close the panel, so a panel surviving it would hold the viewport for
  /// the rest of the visit with nothing able to collapse it; and an ask
  /// surviving it would reopen the panel unbidden the next time any section
  /// had something to say. Dismissing the last row reaches both.
  bool _panelHasContent(
    UploadsStatus roomStatus,
    UploadsStatus threadStatus,
    WorkdirFilesStatus workspaceStatus,
  ) =>
      _scopeRendersContent(roomStatus) ||
      _scopeRendersContent(threadStatus) ||
      _workspaceRendersContent(workspaceStatus);

  bool _scopeRendersContent(UploadsStatus s) => switch (s) {
        UploadsLoading() => true,
        UploadsLoaded(uploads: final u) => u.isNotEmpty,
        UploadsFailed() => true,
      };

  /// Loading is not content: every thread open fetches the list, and a thread
  /// with no files (or a server with no workspaces) answers empty, so counting
  /// the fetch would flash the button on every switch.
  bool _workspaceRendersContent(WorkdirFilesStatus s) => switch (s) {
        WorkdirFilesLoading() => false,
        WorkdirFilesLoaded(:final files) => files.isNotEmpty,
        WorkdirFilesFailed() => true,
      };

  /// Whether the room scope's list is watched — the files control and
  /// the panel it opens.
  ///
  /// Wider than the room's own upload capability, because the room scope is
  /// also where a pick made before a thread exists is recorded — the welcome
  /// composer's attach runs on the *thread* capability and has no thread to
  /// route a failure to, so [_pickWithErrorSurfacing] files it here. Reading
  /// the room capability alone would leave that failure with nowhere to
  /// render, which is silence rather than a refusal.
  ///
  /// Not the welcome view's event banner, which watches this scope alone and
  /// reports only transitions of uploads it saw start, so it has nothing to say
  /// about a record that arrives already failed. The thread view's banner does
  /// read this predicate — see the call site for why the two differ.
  bool _roomScopeRenders(Room? room) =>
      (room?.acceptsRoomUploads ?? false) ||
      (room?.acceptsThreadUploads ?? false);

  Widget _buildFilePanel(
    Room? room,
    UploadsStatus roomStatus,
    UploadsStatus threadStatus,
    WorkdirFilesStatus workspaceStatus,
    String? threadId,
  ) {
    // Only the panel reads the choice, so a tap on the bar rebuilds it alone.
    return Watch(
      (context) => _buildFilePanelContent(
        context,
        room,
        roomStatus,
        threadStatus,
        workspaceStatus,
        threadId,
      ),
    );
  }

  Widget _buildFilePanelContent(
    BuildContext context,
    Room? room,
    UploadsStatus roomStatus,
    UploadsStatus threadStatus,
    WorkdirFilesStatus workspaceStatus,
    String? threadId,
  ) {
    final theme = Theme.of(context);
    // Read now, not when a delete is confirmed: the screen can move to
    // another room while the confirmation is open.
    final roomId = widget.roomId;
    final tracker = _state.uploadTracker;
    final persisted = [
      for (final status in [roomStatus, threadStatus])
        if (status is UploadsLoaded)
          ...status.uploads.whereType<PersistedUpload>(),
    ];
    final workspace = workspaceStatus is WorkdirFilesLoaded
        ? workspaceStatus.files
        : const <WorkdirFile>[];
    final hasTimes = persisted.any((u) => u.file.modifiedAt != null) ||
        workspace.any((f) => f.modifiedAt != null);
    final hasSizes = persisted.any((u) => u.file.sizeBytes != null) ||
        workspace.any((f) => f.sizeBytes != null);
    final sort = effectiveSort(
      widget.fileSort.sort.watch(context),
      hasTimes: hasTimes,
      hasSizes: hasSizes,
    );
    // A section is visible when its status renders a row: an upload scope
    // while Loading or Failed or with at least one file, the workspace list
    // when Failed or with at least one file.
    final sections = <Widget>[
      if (_scopeRendersContent(roomStatus))
        _buildScopeSection(
          'Room',
          roomStatus,
          theme,
          sort,
          source: RoomUploadSource(roomId: roomId),
          onDelete: (room?.acceptsRoomUploads ?? false) &&
                  _state.mayWriteRoom.watch(context)
              ? (filename) => unawaited(
                  tracker.deleteRoomUpload(roomId: roomId, filename: filename))
              : null,
        ),
      // The thread scope lists nothing without a thread, so this check hides
      // nothing; it gives ThreadUploadSource a non-null thread id.
      if (threadId != null && _scopeRendersContent(threadStatus))
        _buildScopeSection(
          'Thread',
          threadStatus,
          theme,
          sort,
          source: ThreadUploadSource(roomId: roomId, threadId: threadId),
          // SoliplexApi has no delete for a thread's uploads.
          onDelete: null,
        ),
      if (threadId != null && _workspaceRendersContent(workspaceStatus))
        // The section and the collapse button read the toggles in scopes of
        // their own, so a folder tap rebuilds them rather than the whole room.
        Watch((context) {
          final source =
              WorkspaceFileSource(roomId: widget.roomId, threadId: threadId);
          return WorkspaceFilesSection(
            status: workspaceStatus,
            sort: sort,
            downloads: widget.downloadRegistry.downloadsFor(
              entry: widget.serverEntry,
              source: source,
            ),
            onFetchBytes: (file) => fetchFileBytes(
              widget.serverEntry.connection.api,
              source,
              file,
            ),
            onOpenPdf: (file) => _openPdf(pdfTargetFor(source, file)),
            onRetry: () {
              _logger.debug('workspace refresh: retry threadId=$threadId');
              unawaited(_workdirs.refresh(threadId));
            },
            folderToggles: _workdirs.folderToggles(threadId).value,
            onFolderToggled: (folder, {required expanded}) => _workdirs
                .setFolderExpanded(threadId, folder, expanded: expanded),
          );
        }),
    ];

    return Padding(
      key: filePanelKey,
      padding: const EdgeInsets.symmetric(horizontal: SoliplexSpacing.s2),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(SoliplexSpacing.s2),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(context.radii.md),
        ),
        // Cap the popover height so a large file list scrolls inside
        // the panel instead of pushing the chat input off-screen.
        // 40% of the viewport leaves room for the message timeline
        // and the input bar.
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.4,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Above the scrolling lists, so it stays in view as they
              // scroll: it orders all of them. The collapse button is pinned
              // at its right; on a narrow screen the bar scrolls beside it.
              // The row takes the bar's height, which the button fills.
              IntrinsicHeight(
                child: Row(
                  children: [
                    Expanded(
                      child: FileSortBar(
                        sort: sort,
                        hasTimes: hasTimes,
                        hasSizes: hasSizes,
                        // A failed save is logged by the preference, and the
                        // choice still applies for the session.
                        onTap: (key) =>
                            unawaited(widget.fileSort.setSort(sort.tap(key))),
                      ),
                    ),
                    if (threadId != null)
                      // Reads the toggles in its own scope, as the workspace
                      // section does.
                      Watch(
                        (context) => CollapseFoldersButton(
                          listing: workspace,
                          sort: sort,
                          folderToggles:
                              _workdirs.folderToggles(threadId).value,
                          onCollapse: (folders) =>
                              _workdirs.closeFolders(threadId, folders),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: SoliplexSpacing.s2),
              Flexible(
                // Right padding reserves space for the overlay scrollbar so
                // it doesn't sit on top of the file rows' trailing actions.
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(right: SoliplexSpacing.s3),
                  // The rows draw their tints and their actions' highlights
                  // on the nearest Material. This one sits above the panel's
                  // background, and scrolls and clips with the rows.
                  child: Material(
                    type: MaterialType.transparency,
                    // One area over the lists lets a reader select a failed
                    // upload's reason or a section's load error; file names
                    // opt out of it (see FullNameTooltip). Sitting above the
                    // rows' own handlers leaves their taps intact.
                    child: SelectableContent(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // A divider sits between each pair of visible
                          // sections.
                          for (var i = 0; i < sections.length; i++) ...[
                            if (i > 0) const Divider(height: 12),
                            sections[i],
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildScopeSection(
    String label,
    UploadsStatus status,
    ThemeData theme,
    FileSort sort, {
    required FileSource source,
    required void Function(String filename)? onDelete,
  }) {
    final downloads = widget.downloadRegistry.downloadsFor(
      entry: widget.serverEntry,
      source: source,
    );
    return switch (status) {
      UploadsLoading() => Row(
          children: [
            FilePanelSectionLabel(label),
            const SizedBox(width: SoliplexSpacing.s2),
            const SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ),
      UploadsLoaded(uploads: final list) when list.isEmpty => const SizedBox(),
      UploadsLoaded(uploads: final list) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            FilePanelSectionLabel(label),
            for (final entry in orderUploads(list, sort))
              UploadEntryRow(
                entry: entry,
                onCancel: _state.uploadTracker.cancelUpload,
                onDismiss: _state.uploadTracker.dismissFailed,
                onDelete: onDelete,
                downloads: downloads,
                onOpenPreview: (opened) => unawaited(showUploadPreview(
                  context: context,
                  rows: orderUploads(list, sort),
                  opened: opened,
                  api: widget.serverEntry.connection.api,
                  source: source,
                  downloads: downloads,
                  onOpenPdf: (file) => _openPdf(pdfTargetFor(source, file)),
                )),
              ),
          ],
        ),
      UploadsFailed(error: final error) => Row(
          children: [
            FilePanelSectionLabel(label),
            const SizedBox(width: SoliplexSpacing.s2),
            Expanded(
              child: Text(
                'Failed to load: ${uploadErrorMessage(error)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
    };
  }

  Widget _buildNoThreadBody(Room? room) {
    final roomError = _state.lastError.watch(context);
    final sessionState = _state.sessionState.watch(context);
    _restoreUnsentText(roomError?.unsentText);

    return Column(
      children: [
        Expanded(
          child: RoomWelcome(
            room: room,
            onSuggestionTapped: sessionState != null
                ? null
                : (suggestion) => _state.sendToNewThread(
                      [TextPart(suggestion)],
                      stateOverlay: _buildStateOverlay(),
                    ),
            onQuizTapped: _onQuizTapped,
            fallback: const Center(child: Text('Select a thread')),
          ),
        ),
        if (roomError != null)
          SendErrorBanner(
            error: roomError,
            onDismiss: _state.clearError,
          ),
        // Its own capability, not [_roomScopeRenders]: this banner reports
        // transitions of uploads it saw start, so a scope with no upload path
        // can never give it anything to say.
        if (room?.acceptsRoomUploads ?? false)
          UploadEventBanner(
            tracker: _state.uploadTracker,
            roomId: widget.roomId,
            threadId: null,
          ),
      ],
    );
  }

  Widget _buildThreadBody(
    ThreadViewState threadView,
    Room? room,
    ThreadViewStatus status,
  ) {
    final streaming = threadView.streamingState.watch(context);
    final activeRunId = threadView.activeRunId.watch(context);
    final sendError = threadView.lastSendError.watch(context);
    final reconnectStatus = threadView.reconnectStatus.watch(context);
    final stateWarnings = threadView.stateWarnings.watch(context);
    final urlNotOpened = threadView.a2uiUrlNotOpened.watch(context);
    final missingLatest = threadView.missingLatest.watch(context);
    final takesMessages = threadView.takesMessages.watch(context);
    final canSend = threadView.canSend.watch(context);
    _restoreUnsentText(sendError?.unsentText);

    return Stack(
      children: [
        ApprovalHandler(
          pendingApproval: threadView.pendingApproval,
          onRespond: threadView.respondToApproval,
        ),
        Column(
          children: [
            if (reconnectStatus is Reconnecting ||
                reconnectStatus is Reconnected)
              _ReconnectBanner(
                status: reconnectStatus!,
                onDismiss: threadView.dismissReconnectStatus,
              ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  switch (status) {
                    MessagesLoading() => const Center(
                        child: CircularProgressIndicator(),
                      ),
                    MessagesFailed(:final error) => ErrorRetryPanel(
                        title: error is MalformedResponseException
                            ? "Couldn't display thread history"
                            : 'Failed to load messages',
                        error: error,
                        onRetry:
                            retryCanLoad(error) ? threadView.refresh : null,
                        onReauthenticate: _onReauthenticate,
                      ),
                    MessagesLoaded(
                      :final messages,
                      :final messageStates,
                      :final runOutcomes,
                    ) =>
                      // A thread with nothing to show is a thread with no
                      // tiles, which is not the same as a thread with no
                      // messages: a run may have left only a record of how it
                      // ended.
                      layOutTimeline(
                        messages: messages,
                        bands: const {},
                        outcomes: runOutcomes,
                        streaming: streaming,
                        activeRunId: null,
                      ).tiles.isEmpty
                          ? RoomWelcome(
                              room: room,
                              onSuggestionTapped: canSend
                                  ? (suggestion) => threadView.sendMessage(
                                        [TextPart(suggestion)],
                                        _state.runtime,
                                        stateOverlay: _buildStateOverlay(),
                                      )
                                  : null,
                              onQuizTapped: _onQuizTapped,
                              fallback: _threadEmptyFallback(context),
                            )
                          : A2uiScope(
                              store: threadView.a2uiSurfaces,
                              enabled: threadView.canSend,
                              bands: threadView.executionTrackers,
                              onAction: (action) => threadView.sendA2uiAction(
                                action.userAction,
                                _state.runtime,
                                stateOverlay: _buildStateOverlay(),
                              ),
                              urlsToOpen: threadView.a2uiUrlsToOpen,
                              openUrl: threadView.openA2uiUrl,
                              child: MessageTimeline(
                                key: ValueKey(threadView.threadId),
                                roomId: widget.roomId,
                                messages: messages,
                                messageStates: messageStates,
                                streamingState: streaming,
                                unreadBoundary: threadView.hasSent
                                    ? const BoundaryResolved(null)
                                    : _anchorTracker.boundary,
                                mayLackLatest: !takesMessages ||
                                    (missingLatest?.canRetry ?? false),
                                executionTrackers: threadView.executionTrackers,
                                runOutcomes: runOutcomes,
                                activeRunId: activeRunId,
                                onFeedbackSubmit: threadView.submitFeedback,
                                onReportRun: (runId) =>
                                    _reportRun(threadView, runId),
                                onInspect: (runId) => context.push(
                                  AppRoutes.diagnosticsForRun(runId),
                                ),
                                onShowChunkVisualization: (ref) =>
                                    _openCitation(ref, messageStates),
                              ),
                            ),
                  },
                  // Painted over the timeline rather than above it: the
                  // timeline reads a shorter viewport as the keyboard opening
                  // and moves a pinned question to the end of its reply.
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    // Keyed so another thread's view gets a tracked
                    // subscription: the screen does not rebuild while someone
                    // types, and `Watch` re-runs a changed builder without
                    // tracking what it reads.
                    child:
                        Watch(key: ObjectKey(threadView.contextUsage.warning),
                            (context) {
                      final warning = threadView.contextUsage.warning.value;
                      if (warning == null) return const SizedBox.shrink();
                      return _ContextWarningBanner(
                        usage: warning,
                        onDismiss: threadView.contextUsage.dismissWarning,
                      );
                    }),
                  ),
                ],
              ),
            ),
            if (missingLatest
                case MissingLatest(
                  :final reason,
                  :final canRetry,
                  :final connectionLost,
                ))
              LatestRunMissingBanner(
                key: ObjectKey(threadView),
                reason: reason,
                shutsThread: connectionLost,
                onRetry: canRetry ? threadView.refresh : null,
              ),
            if (sendError != null)
              SendErrorBanner(
                error: sendError,
                onDismiss: () => threadView.clearSendError(),
              ),
            if (urlNotOpened)
              UrlNotOpenedBanner(
                onDismiss: threadView.dismissA2uiUrlNotOpened,
              ),
            if (stateWarnings.isNotEmpty)
              ThreadStateWarningBanner(
                warnings: stateWarnings,
                onDismiss: threadView.dismissStateWarnings,
              ),
            // Both scopes, unlike the welcome view's banner: every banner
            // watches the room scope, and this one carries a thread id, which
            // adds the thread scope. So it has something to say whenever
            // either can produce a transition.
            if (_roomScopeRenders(room))
              UploadEventBanner(
                tracker: _state.uploadTracker,
                roomId: widget.roomId,
                threadId: threadView.threadId,
              ),
            WorkspaceEventBanner(
              status: _workdirs.files(threadView.threadId),
              threadId: threadView.threadId,
              onShow: (added) {
                _logger.debug('files panel opened from workspace pill');
                _workdirs.openFoldersOf(threadView.threadId, added);
                setState(() => _filesExpanded = true);
              },
            ),
          ],
        ),
      ],
    );
  }

  /// Forwards the composer's draft to the active thread's reading.
  ///
  /// The draft is the one term of the reading that moves while someone
  /// types. A reading starts with no draft. The composer is empty at mount (a
  /// persisted draft restored afterwards is forwarded) and is cleared on a
  /// room switch and on a route change to another thread, both in
  /// [didUpdateWidget]. A thread [RoomState] activates itself (a new thread,
  /// a spawned send, the successor of a deleted one) is selected before its
  /// route change arrives, so it starts at no draft and the clear that
  /// follows keeps it there.
  void _onDraftChanged() {
    _state.activeThreadView?.contextUsage.draftChanged(
      _chatController.text,
      images: _chatController.draftImageCount,
    );
  }

  /// Renders the single ChatInput at the bottom of the room layout. Dispatches
  /// callbacks based on whether a [threadView] is active. Using one widget for
  /// both states keeps the [EditableText] element stable across the
  /// welcome → thread transition; see issue #212.
  ///
  /// Nothing at or above the text field may carry a per-thread [Key]: that
  /// stability is the point, and a key that changes with the thread throws
  /// the field's element away. State that has to be dropped on a thread
  /// change travels as a value instead. The gauge beside the field is keyed
  /// per thread inside [ChatInput], below an unkeyed slot that keeps the
  /// field matched.
  Widget _buildChatInput(
    ThreadViewState? threadView,
    Room? room,
    ThreadViewStatus? status,
  ) {
    final attachEnabled = room?.acceptsThreadUploads ?? false;
    VoidCallback? attachCallback(Future<PickFilesResult?> Function() pick) {
      if (!attachEnabled) return null;
      return threadView != null
          ? () => _pickAndUploadToThread(threadView.threadId, pick)
          : () => _pickAndUploadToNewThread(pick);
    }

    // From the room this build has, not [_databaseScope]: that peeks the
    // signal, and the composer should follow the manifest reactively.
    final databaseScope =
        room == null ? RagDatabaseScope.none : RagDatabaseScope.of(room);
    final selectedDatabases =
        selectedDatabasesIn(_storedDatabases, databaseScope);
    // The set is the conversation's, not the turn's: it is chosen before the
    // first message and frozen by it. The chips stay, disabled, so the thread
    // still says what it searches.
    final databasesOpen = databaseSelectionIsOpen(
      threadExists: threadView != null,
      threadIsEmpty: switch (status) {
        MessagesLoaded(:final messages) => messages.isEmpty,
        _ => null,
      },
    );

    return ChatInput(
      // Only a thread that exists has a request to measure. The welcome
      // composer has nothing to count, and the gauge stays hidden there
      // rather than showing a confident zero.
      contextUsage: threadView?.contextUsage.usage,
      quotes: _quotes.all.watch(context)[widget.threadId] ?? const [],
      onQuoteRemoved: (quote) => _quotes.remove(widget.threadId, quote),
      onQuoteTap: _openQuote,
      // The composer's transient state belongs to the thread it is composing
      // for, and what the composer is saying about that state is held in widget
      // state, so a notice about a pick made into one thread would otherwise
      // sit above another. The controller is cleared when a thread is entered
      // but not when one is left for the welcome composer, so in that direction
      // the draft and its images outlive the notice explaining them. Passed as
      // a value rather than as a `key` so the composer is not re-inflated — see
      // [ChatInput.composerScope] for what that would cost.
      composerScope: (_serverId, widget.roomId, threadView?.threadId),
      onSend: (typed) {
        // Quotes waiting for this thread go first, as markdown quote blocks:
        // the backend passes no other channel to the model.
        final quoted = _quotes.take(widget.threadId);
        final parts = quoted.isEmpty
            ? typed
            : [TextPart(formatQuotedContext(quoted)), ...typed];
        if (threadView != null) {
          threadView.sendMessage(
            parts,
            _state.runtime,
            stateOverlay: _buildStateOverlay(),
          );
        } else {
          _state.sendToNewThread(parts, stateOverlay: _buildStateOverlay());
        }
      },
      onCancel: threadView != null ? threadView.cancelRun : _state.cancelSpawn,
      sessionState: _composerSessionState,
      cancelEnabled: threadView?.isCancellable,
      controller: _chatController,
      focusNode: _chatFocusNode,
      // Without a thread the composer writes a first message.
      enabled: threadView?.takesMessages.watch(context) ?? true,
      selectedDocuments: _selectedDocuments,
      onFilterTap: _showDocumentFilter ? _openDocumentPicker : null,
      databaseNames: databaseScope.names,
      selectedDatabases: selectedDatabases,
      onDatabaseToggled: databasesOpen
          ? (name, {required selected}) =>
              _toggleDatabase(databaseScope, name, selected: selected)
          : null,
      onDocumentRemoved: _filterEnabled
          ? (doc) => _updateSelection(Set.of(_selectedDocuments)..remove(doc))
          : null,
      onAttachFile: attachCallback(pickFiles),
      onAttachFolder: attachCallback(pickFolder),
    );
  }

  static Widget _threadEmptyFallback(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.chat_bubble_outline,
              size: 48,
              color: theme.colorScheme.outline.withValues(alpha: 0.3)),
          const SizedBox(height: SoliplexSpacing.s3),
          Text(
            'Type a message to get started',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
      ),
    );
  }
}

/// Says the context window is filling up, while there is still room to
/// act on it.
///
/// Shares its shape with the send-error and reconnect banners:
/// same padding, same 16px leading icon, same 'bodySmall' on a container
/// surface, same flush dismiss button. A warning that looked like a
/// different kind of object would read as a different kind of problem.
class _ContextWarningBanner extends StatelessWidget {
  const _ContextWarningBanner({required this.usage, required this.onDismiss});

  final ContextUsage usage;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // The conversation alone at the reading's level is the thread's problem;
    // a draft carrying it to a worse level is the message's, and shortening
    // it is enough.
    final conversation = usage.withoutDraft;
    final approximate = conversation.isExact ? '' : '~';
    final text = switch (conversation.level) {
      _ when conversation.level != usage.level =>
        usage.level == ContextLevel.nearlyFull
            // The draft is an estimate, so the total always carries a "~".
            ? 'This message brings the conversation to '
                '~${math.min((usage.fractionUsed! * 100).round(), 99)}% of the '
                'model\'s context.'
            : 'This message may not fit in the remaining context.',
      ContextLevel.full => 'This conversation exceeds the model\'s context. '
          'Starting a new thread keeps answers complete.',
      ContextLevel.nearlyFull ||
      ContextLevel.room =>
        'This conversation is using $approximate'
            // 100% is the full level's, which says "exceeds".
            '${math.min((conversation.fractionUsed! * 100).round(), 99)}% of the '
            'model\'s context. Starting a new thread keeps answers complete.',
    };

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: SoliplexSpacing.s3,
        vertical: SoliplexSpacing.s2,
      ),
      color: context.warningContainer,
      child: Row(
        children: [
          // The symbolic warning colour, not the error one: the thread
          // still works, it is just running out of room.
          Icon(Icons.warning_amber_rounded, size: 16, color: context.warning),
          const SizedBox(width: SoliplexSpacing.s2),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: context.onWarningContainer,
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 16),
            tooltip: 'Dismiss',
            onPressed: onDismiss,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
          ),
        ],
      ),
    );
  }
}

/// Banner for in-flight SSE reconnect lifecycle states.
///
/// Renders [Reconnecting] and [Reconnected] only. Callers must filter
/// out [ReconnectFailed] (which surfaces through the send-error
/// banner) before passing a status to this widget.
class _ReconnectBanner extends StatefulWidget {
  const _ReconnectBanner({required this.status, required this.onDismiss});

  final ReconnectStatus status;
  final VoidCallback onDismiss;

  @override
  State<_ReconnectBanner> createState() => _ReconnectBannerState();
}

class _ReconnectBannerState extends State<_ReconnectBanner> {
  Timer? _autoDismiss;

  @override
  void didUpdateWidget(covariant _ReconnectBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.status.runtimeType != widget.status.runtimeType) {
      _autoDismiss?.cancel();
      _autoDismiss = null;
      _scheduleAutoDismissIfNeeded();
    }
  }

  @override
  void initState() {
    super.initState();
    _scheduleAutoDismissIfNeeded();
  }

  void _scheduleAutoDismissIfNeeded() {
    if (widget.status is Reconnected) {
      _autoDismiss = Timer(
        const Duration(seconds: 4),
        () {
          if (!mounted) return;
          widget.onDismiss();
        },
      );
    }
  }

  @override
  void dispose() {
    _autoDismiss?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (icon, label) = switch (widget.status) {
      Reconnecting(:final attempt) => (
          const _SpinnerIcon(),
          'Reconnecting… (attempt $attempt)',
        ),
      Reconnected() => (
          Icon(Icons.check_circle_outline, size: 16, color: scheme.primary),
          'Reconnected.',
        ),
      // Filtered at call site, but exhaustive here so a future
      // ReconnectStatus subclass forces a build break instead of
      // silently rendering an empty banner.
      ReconnectFailed() => (const SizedBox.shrink(), ''),
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
          horizontal: SoliplexSpacing.s3, vertical: SoliplexSpacing.s2),
      color: scheme.secondaryContainer,
      child: Row(
        children: [
          icon,
          const SizedBox(width: SoliplexSpacing.s2),
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSecondaryContainer,
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 16),
            tooltip: 'Dismiss',
            onPressed: widget.onDismiss,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
          ),
        ],
      ),
    );
  }
}

class _SpinnerIcon extends StatelessWidget {
  const _SpinnerIcon();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 14,
      width: 14,
      child: CircularProgressIndicator(
        strokeWidth: 2,
        valueColor: AlwaysStoppedAnimation<Color>(scheme.primary),
      ),
    );
  }
}

/// The handle between the conversation and the PDF viewer beside it.
/// Dragging it, or the arrow keys while it has focus, moves the split.
class _PdfPaneDivider extends StatelessWidget {
  const _PdfPaneDivider({required this.onDrag});

  /// Called with how far the split moved, in logical pixels; positive is
  /// toward the viewer.
  final void Function(double dx) onDrag;

  /// How much of the row the divider takes between the chat and the pane.
  static const width = SoliplexSpacing.s2;

  /// How far one arrow key press moves the split.
  static const _step = SoliplexSpacing.s6;

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Resize the PDF viewer',
        hint: 'Use the left and right arrow keys',
        child: Focus(
          onKeyEvent: (node, event) {
            if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
              return KeyEventResult.ignored;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
              onDrag(-_step);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
              onDrag(_step);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: MouseRegion(
            cursor: SystemMouseCursors.resizeColumn,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (details) => onDrag(details.delta.dx),
              child: const SizedBox(
                width: width,
                child: VerticalDivider(width: width),
              ),
            ),
          ),
        ),
      );
}

/// An upload known only by its name, taken as one path segment like any
/// upload's (unchecked: a link can decode to a name with `/`, which the
/// client then refuses to fetch): its own basename, in no directory, of no
/// reported size. Not a `FileUpload`, which needs a URL this target does not
/// carry.
final class _UnlistedUpload implements ServedFile {
  const _UnlistedUpload(this.filename);

  @override
  final String filename;

  @override
  String get basename => filename;

  @override
  String? get directory => null;

  @override
  int? get sizeBytes => null;
}
