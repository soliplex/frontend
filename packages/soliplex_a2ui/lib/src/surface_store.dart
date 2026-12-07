import 'dart:async';

// `a2ui_core` re-exports `preact_signals`, whose `Signal` and `signal` would
// clash with the app's `signals_flutter`.
import 'package:a2ui_core/a2ui_core.dart'
    show
        A2uiError,
        A2uiRendererAction,
        A2uiRendererError,
        A2uiWarning,
        MessageProcessor,
        SurfaceModel;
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
      : _logger = logger ?? _defaultLogger {
    _processor = MessageProcessor<ComponentImplementation>(
      catalogs: [catalog ?? soliplexA2uiCatalog()],
      onAction: _onAction,
      onError: _onError,
    );
    _processor.model.onSurfaceCreated.subscribe(
      (surface) => surface.onWarning.subscribe(_onWarning),
    );
  }

  final Logger _logger;
  late final MessageProcessor<ComponentImplementation> _processor;

  /// The surface id each activity created.
  final Map<String, String> _surfaceIds = {};

  /// The A2UI messages each activity last gave, null when its content had no
  /// list of them.
  final Map<String, List<Object?>?> _applied = {};

  final Map<String, Signal<SurfaceModel<ComponentImplementation>?>> _surfaces =
      {};

  final Map<String, Signal<bool>> _incomplete = {};

  final StreamController<A2uiSurfaceAction> _actions =
      StreamController.broadcast();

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
  /// shown in full: it was refused, or failed before or part-way through
  /// building its surface.
  ///
  /// [surface] then holds what was built, if anything. Such a surface should
  /// take no input: a check on a component that never arrived cannot stop
  /// its form being sent.
  ReadonlySignal<bool> isIncomplete(String messageId) =>
      _incompleteFor(messageId);

  /// Builds the surface of the activity [messageId] from its [content].
  ///
  /// An activity snapshot carries a surface whole, so content that differs
  /// from the last content given replaces the surface, and the same content
  /// again leaves it as it is: a surface fed the same activity on every
  /// update keeps what the user typed, and content that cannot be shown is
  /// logged once.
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
    final previousSurfaceId = _surfaceIds.remove(messageId);
    if (previousSurfaceId != null) {
      _processor.model.deleteSurface(previousSurfaceId);
    }
    final complete = _build(messageId, content, operations);
    final surfaceId = _surfaceIds[messageId];
    batch(() {
      _incompleteFor(messageId).value = !complete;
      _signalFor(messageId).value =
          surfaceId == null ? null : _processor.model.getSurface(surfaceId);
    });
  }

  /// Builds the surface [operations] create for the activity [messageId],
  /// mapping it to that activity when any of it was built, and returns
  /// whether all of it was.
  bool _build(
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
      return false;
    }
    final surfaceId = _createdSurfaceId(operations);
    if (surfaceId == null) {
      _logger.warning(
        'A2UI surface activity creates no surface',
        attributes: {'messageId': messageId},
      );
      return false;
    }
    final owner = _messageIdOf(surfaceId);
    if (owner != null) {
      _logger.warning(
        'A2UI surface activity reuses a surface another activity created',
        attributes: {
          'messageId': messageId,
          'surfaceId': surfaceId,
          'ownerMessageId': owner,
        },
      );
      return false;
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
      return false;
    }
    var complete = true;
    // A malformed message throws before any message is applied; one that
    // fails to apply throws after the ones before it were. An [A2uiError]
    // also reaches [_onError]; this record names the activity even when
    // that one cannot.
    try {
      _processor.processMessages(operations);
    } on A2uiError catch (error, stackTrace) {
      complete = false;
      // An error's message can quote what the agent put on the surface, so
      // the failure is reduced to its type and code.
      _logger.warning(
        'A2UI surface activity could not be applied',
        attributes: {
          'messageId': messageId,
          'surfaceId': surfaceId,
          'code': error.code,
          'failure': describeFailure(error),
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
    // No surface is left when the content failed before creating it, or
    // deleted it.
    if (_processor.model.getSurface(surfaceId) != null) {
      _surfaceIds[messageId] = surfaceId;
    }
    return complete;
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
    _processor.model.dispose();
    unawaited(_actions.close());
  }

  Signal<SurfaceModel<ComponentImplementation>?> _signalFor(
    String messageId,
  ) =>
      _surfaces.putIfAbsent(messageId, () => signal(null));

  Signal<bool> _incompleteFor(String messageId) =>
      _incomplete.putIfAbsent(messageId, () => signal(false));

  String? _messageIdOf(String surfaceId) => _surfaceIds.entries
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

  void _onAction(A2uiRendererAction action) {
    final messageId = _messageIdOf(action.surfaceId);
    // Never null: a surface's actions reach the processor only while it is
    // in the processor's group, and [apply] maps every surface it leaves
    // there.
    if (messageId == null || _actions.isClosed) return;
    _actions.add(
      A2uiSurfaceAction(messageId: messageId, userAction: action.toJson()),
    );
  }

  void _onError(A2uiRendererError error) {
    final surfaceId = error.surfaceId;
    final messageId = surfaceId == null ? null : _messageIdOf(surfaceId);
    // An error's message and details can quote a value bound to an input,
    // or an `openUrl` address built from one, either of which may hold what
    // the user typed into an obscured field, so only its code and the ids
    // and path it names are kept.
    _logger.warning(
      'A2UI renderer reported an error',
      attributes: {
        if (messageId != null) 'messageId': messageId,
        'code': error.code,
        'surfaceId': surfaceId,
        if (error.functionCallId != null)
          'functionCallId': error.functionCallId,
        if (error.path != null) 'path': error.path,
      },
    );
  }

  void _onWarning(A2uiWarning warning) {
    final surfaceId = warning.surfaceId;
    final messageId = surfaceId == null ? null : _messageIdOf(surfaceId);
    // A warning's message is free text that may quote values, as an error's
    // can; its code and path say what it is about without them.
    _logger.warning(
      'A2UI surface reported a warning',
      attributes: {
        if (messageId != null) 'messageId': messageId,
        'code': warning.code,
        'surfaceId': surfaceId,
        if (warning.path != null) 'path': warning.path,
      },
    );
  }
}
