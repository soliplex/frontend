import 'dart:async';
import 'dart:convert';

// `a2ui_core` re-exports `preact_signals`, whose `Signal` and `signal` would
// clash with the app's `signals_flutter`.
import 'package:a2ui_core/a2ui_core.dart'
    show
        A2uiDataError,
        A2uiError,
        A2uiRendererAction,
        A2uiRendererError,
        A2uiValidationError,
        A2uiWarning,
        MessageProcessor,
        SurfaceModel,
        ValidationConfig;
import 'package:a2ui_flutter/a2ui_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/src/catalog.dart';
import 'package:soliplex_a2ui/src/wire.dart';
import 'package:soliplex_logging/soliplex_logging.dart';

final Logger _defaultLogger = LogManager.instance.getLogger(
  'soliplex_a2ui.surface_store',
);

/// What an activity snapshot must pass. It carries its surface whole, so
/// each `updateComponents` must leave the surface whole: known components,
/// a root, references that resolve, every component reachable, among the
/// other strict checks. Only the messages that build a surface are allowed:
/// a `callRendererFunction` in a snapshot would run again each time the
/// snapshot is built, as when a conversation's history is loaded.
const ValidationConfig _snapshotValidation = ValidationConfig(
  allowedMessages: ['createSurface', 'updateComponents', 'updateDataModel'],
);

/// What the user did on a surface: the action an A2UI renderer reports.
@immutable
class A2uiSurfaceAction {
  const A2uiSurfaceAction({required this.messageId, required this.userAction});

  /// The id of the activity that showed the surface.
  final String messageId;

  /// The id of the tool call that showed the surface, when [messageId] names
  /// one.
  String? get toolCallId => toolCallIdOf(messageId);

  /// The action as A2UI's renderer-to-agent JSON (`name`, `surfaceId`,
  /// `sourceComponentId`, `timestamp`, `context`, ...), which a run carries
  /// back as `forwardedProps.a2uiAction.userAction`.
  final Map<String, dynamic> userAction;
}

/// The surfaces of one conversation, each kept under the id of the activity
/// that showed it.
///
/// A surface lives here rather than in the widget that draws it, so what the
/// user typed survives the widget scrolling out of a list, and any number of
/// widgets can draw the same surface.
class A2uiSurfaceStore {
  A2uiSurfaceStore({CatalogImplementation? catalog, Logger? logger})
      : _catalog = catalog ?? soliplexA2uiCatalog(),
        _logger = logger ?? _defaultLogger;

  final CatalogImplementation _catalog;
  final Logger _logger;

  /// The processor each activity's last content was built with. Each
  /// activity has its own, so one activity's messages never touch another's
  /// surface.
  final Map<String, MessageProcessor<ComponentImplementation>> _processors = {};

  /// The id of the surface each activity's content creates, whether or not
  /// it could be built, so a fence placing a surface that failed finds the
  /// activity that says why. An activity refused for creating an id another
  /// created first has none here. [apply] reads it with `peek`: it runs inside
  /// its callers' effects, which must not come to depend on what they write.
  final Signal<Map<String, String>> _surfaceIds = signal(const {});

  /// The A2UI messages each activity last gave, null when its content had no
  /// list of them.
  final Map<String, List<Object?>?> _applied = {};

  final Map<String, Signal<SurfaceModel<ComponentImplementation>?>> _surfaces =
      {};

  final Map<String, Signal<bool>> _incomplete = {};

  final Map<String, Signal<bool>> _actionUnsent = {};

  final StreamController<A2uiSurfaceAction> _actions =
      StreamController.broadcast();

  /// The surfaces [reportMissingSurface] logged, by reply and A2UI id.
  final Set<(String, String)> _reportedMissing = {};

  bool _disposed = false;

  /// The actions users take on this store's surfaces.
  ///
  /// A broadcast stream: an action taken while nothing listens is lost.
  Stream<A2uiSurfaceAction> get actions => _actions.stream;

  /// The surface the activity [messageId] showed, or null while it has none.
  ReadonlySignal<SurfaceModel<ComponentImplementation>?> surface(
    String messageId,
  ) =>
      _signalFor(messageId);

  /// Whether the latest content of the activity [messageId] could not be
  /// shown in full: it was refused, or a message in it failed.
  ///
  /// [surface] then holds what was built, if anything. Such a surface should
  /// take no input: the form it would send is not the one the agent defined.
  ReadonlySignal<bool> isIncomplete(String messageId) =>
      _incompleteFor(messageId);

  /// Whether the last press of a button on the surface of the activity
  /// [messageId] sent no action, as when the agent gave the action no name
  /// or a function call in its context failed.
  ///
  /// Only a button of [soliplexA2uiCatalog] reports such a press.
  ///
  /// False again once an action from that surface is sent, or the activity's
  /// content is replaced. The surface still takes input: its other actions
  /// may work.
  ReadonlySignal<bool> isActionUnsent(String messageId) =>
      _actionUnsentFor(messageId);

  /// The id of the activity whose content creates the surface whose A2UI id
  /// is [surfaceId], or null while none does. The first activity [apply] is
  /// given that creates an id keeps it: a later one is refused, as A2UI
  /// refuses a second `createSurface` for a surface that exists. Read inside
  /// a signal effect or a `Watch`, it updates when that changes.
  String? messageIdOfSurface(String surfaceId) =>
      _creatorIn(_surfaceIds.value, surfaceId);

  /// The A2UI id of the surface the activity [messageId] creates, or null
  /// while its content creates none or was refused for creating an id
  /// another activity created first. Read inside a signal effect or a
  /// `Watch`, it updates when that changes.
  String? surfaceIdOf(String messageId) => _surfaceIds.value[messageId];

  /// [markdown], a reply, as a reader copies it: each fence placing a surface
  /// an activity created becomes a JSON code block of that activity's A2UI
  /// messages, so a copy keeps the surface in a form another A2UI renderer
  /// can draw. A fence naming a surface id no activity created stays as it
  /// is written.
  ///
  /// Read inside a signal effect or a `Watch`, it updates as surfaces
  /// arrive.
  String copyableText(String markdown) => replaceA2uiFences(markdown, (id) {
        final messageId = messageIdOfSurface(id);
        final operations = messageId == null ? null : _applied[messageId];
        if (operations == null) return null;
        final json = const JsonEncoder.withIndent('  ').convert(operations);
        return '```json\n$json\n```';
      });

  /// Logs that the reply [replyId], whose run has ended, places the surface
  /// whose A2UI id is [surfaceId], and no activity created it. The record
  /// names each activity that arrived holding no surface id, whose own
  /// warning says why, as one of them may be the one the reply meant. Each
  /// pair is logged once, so a widget rebuilding the note for it can call
  /// this on every build.
  void reportMissingSurface(String replyId, String surfaceId) {
    if (!_reportedMissing.add((replyId, surfaceId))) return;
    final surfaceIds = _surfaceIds.peek();
    _logger.warning(
      'A2UI reply places a surface no activity created',
      attributes: {
        'replyId': replyId,
        'surfaceId': surfaceId,
        'activitiesWithoutSurface': [
          for (final messageId in _applied.keys)
            if (!surfaceIds.containsKey(messageId)) messageId,
        ],
      },
    );
  }

  /// Builds the surface of the activity [messageId] from its [content].
  ///
  /// Content creating a surface id another activity created is refused, as
  /// [messageIdOfSurface] says.
  ///
  /// An activity snapshot carries a surface whole, so content whose A2UI
  /// messages differ from the last ones given replaces the surface, and the
  /// same messages again leave it as it is: a surface fed the same activity
  /// on every update keeps what the user typed, and a failure to apply them
  /// is logged once.
  void apply(String messageId, Map<String, dynamic> content) {
    if (_disposed) return;
    final operations = operationsOf(content);
    if (_applied.containsKey(messageId) &&
        const DeepCollectionEquality().equals(
          _applied[messageId],
          operations,
        )) {
      return;
    }
    _applied[messageId] = operations;
    _processors.remove(messageId)?.dispose();
    final createdId = operations == null ? null : _createdSurfaceId(operations);
    final createdBy =
        createdId == null ? null : _creatorIn(_surfaceIds.peek(), createdId);
    final duplicate = createdBy != null && createdBy != messageId;
    final keptId = duplicate ? null : createdId;
    if (duplicate) {
      _logger.warning(
        'A2UI surface activity creates a surface another activity created',
        attributes: {
          'messageId': messageId,
          'surfaceId': createdId,
          'createdBy': createdBy,
        },
      );
    }
    final (surface, complete) =
        duplicate ? (null, false) : _build(messageId, content, operations);
    batch(() {
      _incompleteFor(messageId).value = !complete;
      _actionUnsentFor(messageId).value = false;
      _signalFor(messageId).value = surface;
      final surfaceIds = _surfaceIds.peek();
      if (keptId != null) {
        _surfaceIds.value = {...surfaceIds, messageId: keptId};
      } else if (surfaceIds.containsKey(messageId)) {
        _surfaceIds.value = {...surfaceIds}..remove(messageId);
      }
    });
  }

  /// Builds the surface [operations] create for the activity [messageId].
  ///
  /// Returns the surface, or null when none is left, and whether the content
  /// was accepted and every message in it applied.
  (SurfaceModel<ComponentImplementation>?, bool) _build(
    String messageId,
    Map<String, dynamic> content,
    List<Object?>? operations,
  ) {
    if (operations == null) {
      // The keys name the content's fields and the type name is the shape
      // that arrived; the values are what the agent sent, so they stay out.
      _logger.warning(
        'A2UI surface activity has no $a2uiOperationsField list',
        attributes: {
          'messageId': messageId,
          'operationsType': content[a2uiOperationsField].runtimeType.toString(),
          'contentKeys': content.keys.toList(),
        },
      );
      return (null, false);
    }
    final surfaceId = _createdSurfaceId(operations);
    if (surfaceId == null) {
      _logger.warning(
        'A2UI surface activity creates no surface',
        attributes: {'messageId': messageId},
      );
      return (null, false);
    }
    final otherSurfaceIds = _namedSurfaceIds(operations)..remove(surfaceId);
    if (otherSurfaceIds.isNotEmpty) {
      _logger.warning(
        'A2UI surface activity names a surface it does not create',
        attributes: {
          'messageId': messageId,
          'surfaceId': surfaceId,
          'otherSurfaceIds': otherSurfaceIds.toList(),
        },
      );
      return (null, false);
    }
    final processor = MessageProcessor<ComponentImplementation>(
      catalogs: [_catalog],
      validationConfig: _snapshotValidation,
      onAction: (action) => _onAction(messageId, action),
      onError: (error) => _onError(messageId, error),
    );
    processor.model.onSurfaceCreated.subscribe(
      (surface) => surface.onWarning.subscribe((warning) {
        // A disposed surface still delivers the warnings it queued, which
        // are about content the activity no longer shows.
        if (identical(_processors[messageId], processor)) {
          _onWarning(messageId, warning);
        }
      }),
    );
    _processors[messageId] = processor;
    var complete = true;
    // A malformed message throws before any message is applied; one that
    // fails to apply throws after the ones before it were, and the rest are
    // not applied. An [A2uiError] also reaches [_onError]: at once when it
    // names no live surface, otherwise in a microtask that is dropped if the
    // surface is replaced or disposed first, so this record is the one
    // always kept.
    try {
      processor.processMessages(operations);
    } on A2uiError catch (error, stackTrace) {
      complete = false;
      // An error's message can quote what the agent put on the surface, so
      // the failure is reduced to its type, its code and the paths it names.
      // A path points into the messages or the data model; its keys are the
      // agent's, kept on trust as a server's written reason for an error is.
      _logger.warning(
        'A2UI surface activity could not be applied',
        attributes: {
          'messageId': messageId,
          'surfaceId': surfaceId,
          'code': error.code,
          'failure': describeFailure(error),
          if (error
              case A2uiValidationError(:final path?) ||
                  A2uiDataError(:final path?))
            'path': path,
          if (error is A2uiValidationError) ...{
            if (error.errors.isNotEmpty)
              'details': [
                for (final detail in error.errors)
                  {'code': detail.code, 'path': detail.path},
              ],
          },
        },
        stackTrace: stackTrace,
      );
    } on Object catch (error, stackTrace) {
      complete = false;
      // `a2ui_core` reports bad messages as an [A2uiError], so anything else
      // is a fault in it or in this store.
      _logger.error(
        'A2UI surface activity could not be applied',
        attributes: {
          'messageId': messageId,
          'surfaceId': surfaceId,
          'failure': describeFailure(error),
        },
        stackTrace: stackTrace,
      );
    }
    return (processor.model.getSurface(surfaceId), complete);
  }

  /// Disposes of every surface. The store does nothing after.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final surface in _surfaces.values) {
      surface.value = null;
    }
    for (final incomplete in _incomplete.values) {
      incomplete.value = false;
    }
    for (final unsent in _actionUnsent.values) {
      unsent.value = false;
    }
    for (final processor in _processors.values) {
      processor.dispose();
    }
    _processors.clear();
    unawaited(_actions.close());
  }

  Signal<SurfaceModel<ComponentImplementation>?> _signalFor(
    String messageId,
  ) =>
      _surfaces.putIfAbsent(messageId, () => signal(null));

  Signal<bool> _incompleteFor(String messageId) =>
      _incomplete.putIfAbsent(messageId, () => signal(false));

  Signal<bool> _actionUnsentFor(String messageId) =>
      _actionUnsent.putIfAbsent(messageId, () => signal(false));

  /// The activity among [surfaceIds] whose content creates [surfaceId].
  static String? _creatorIn(Map<String, String> surfaceIds, String surfaceId) =>
      surfaceIds.entries
          .firstWhereOrNull((entry) => entry.value == surfaceId)
          ?.key;

  static String? _createdSurfaceId(List<Object?> operations) {
    for (final operation in operations) {
      if (operation case {'createSurface': {'surfaceId': final String id}}) {
        return id;
      }
    }
    return null;
  }

  /// Every surface id [operations] name, whatever they do to it.
  static Set<String> _namedSurfaceIds(List<Object?> operations) => {
        for (final operation in operations)
          if (operation is Map)
            for (final body in operation.values)
              if (body case {'surfaceId': final String id}) id,
      };

  void _onAction(String messageId, A2uiRendererAction action) {
    _actionUnsentFor(messageId).value = false;
    _actions.add(
      A2uiSurfaceAction(messageId: messageId, userAction: action.toJson()),
    );
  }

  void _onError(String messageId, A2uiRendererError error) {
    // An error's message and details can quote a value bound to an input,
    // or an `openUrl` address built from one, either of which may hold what
    // the user typed into an obscured field, so only its code and the ids
    // and path it names are kept.
    _logger.warning(
      'A2UI renderer reported an error',
      attributes: {
        'messageId': messageId,
        'code': error.code,
        'surfaceId': error.surfaceId,
        if (error.functionCallId != null)
          'functionCallId': error.functionCallId,
        if (error.path != null) 'path': error.path,
      },
    );
    if (error.code == actionNotSentCode) {
      _actionUnsentFor(messageId).value = true;
    }
  }

  void _onWarning(String messageId, A2uiWarning warning) {
    // A warning's message repeats its path inside free text; its code and
    // path identify the warning without it.
    _logger.warning(
      'A2UI surface reported a warning',
      attributes: {
        'messageId': messageId,
        'code': warning.code,
        'surfaceId': warning.surfaceId,
        if (warning.path != null) 'path': warning.path,
      },
    );
  }
}
