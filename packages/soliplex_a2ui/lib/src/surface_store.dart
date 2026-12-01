import 'dart:async';
import 'dart:convert';

// `a2ui_core` re-exports `preact_signals`, whose `Signal` and `signal` would
// clash with the app's `signals_flutter`.
import 'package:a2ui_core/a2ui_core.dart'
    show A2uiRendererAction, A2uiRendererError, MessageProcessor, SurfaceModel;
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
  }

  final Logger _logger;
  late final MessageProcessor<ComponentImplementation> _processor;

  /// The surface id each activity created. Read with `peek` inside the
  /// store: [apply] runs inside its callers' effects, which must not come to
  /// depend on what they write.
  final Signal<Map<String, String>> _surfaceIds = signal(const {});

  /// The A2UI messages each surface was last built from.
  final Map<String, List<Object?>> _applied = {};

  final Map<String, Signal<SurfaceModel<ComponentImplementation>?>> _surfaces =
      {};

  final StreamController<A2uiSurfaceAction> _actions =
      StreamController.broadcast();

  bool _disposed = false;

  /// The actions users take on this store's surfaces.
  Stream<A2uiSurfaceAction> get actions => _actions.stream;

  /// The surface the activity [messageId] showed, or null while it has none.
  ReadonlySignal<SurfaceModel<ComponentImplementation>?> surface(
    String messageId,
  ) =>
      _signalFor(messageId);

  /// The id of the activity that showed the surface whose A2UI id is
  /// [surfaceId], or null while none has. Read inside a signal effect or a
  /// `Watch`, it updates when that changes.
  String? messageIdOfSurface(String surfaceId) => _surfaceIds.value.entries
      .firstWhereOrNull((entry) => entry.value == surfaceId)
      ?.key;

  /// The A2UI id of the surface the activity [messageId] showed, or null
  /// while it has none. Read inside a signal effect or a `Watch`, it updates
  /// when that changes.
  String? surfaceIdOf(String messageId) => _surfaceIds.value[messageId];

  /// [markdown], a reply, as a reader copies it: each surface it places
  /// becomes a JSON code block of the A2UI messages that built it, so a
  /// copy keeps the surface in a form another A2UI renderer can draw. A
  /// fence naming a surface the store does not hold is left out. Read
  /// inside a signal effect or a `Watch`, it updates as surfaces arrive.
  String copyableText(String markdown) => replaceA2uiFences(markdown, (id) {
        final messageId = messageIdOfSurface(id);
        final operations = messageId == null ? null : _applied[messageId];
        if (operations == null) return '';
        final json = const JsonEncoder.withIndent('  ').convert(operations);
        return '```json\n$json\n```';
      });

  /// Builds the surface of the activity [messageId] from its [content].
  ///
  /// An activity snapshot carries a surface whole, so content that differs
  /// from what the surface was built from replaces it, and the same content
  /// again leaves it as it is: a surface fed the same activity on every
  /// update keeps what the user typed.
  void apply(String messageId, Map<String, dynamic> content) {
    if (_disposed) return;
    final operations = operationsOf(content);
    if (operations == null) {
      _logger.warning(
        'A2UI surface activity has no $a2uiOperationsField list',
        attributes: {'messageId': messageId},
      );
      return;
    }
    if (const DeepCollectionEquality().equals(
      _applied[messageId],
      operations,
    )) {
      return;
    }
    final surfaceId = _createdSurfaceId(operations);
    if (surfaceId == null) {
      _logger.warning(
        'A2UI surface activity creates no surface',
        attributes: {'messageId': messageId},
      );
      return;
    }
    final owner = _messageIdOf(surfaceId);
    if (owner != null && owner != messageId) {
      _logger.warning(
        'A2UI surface activity reuses a surface another activity created',
        attributes: {
          'messageId': messageId,
          'surfaceId': surfaceId,
          'ownerMessageId': owner,
        },
      );
      return;
    }
    _remove(messageId);
    // Errors in the messages reach [_onError]; this catches what escapes it.
    try {
      _processor.processMessages(operations);
    } on Object catch (error, stackTrace) {
      // The messages hold what the agent put on the surface, so the failure
      // is reduced to its type rather than carrying its text.
      _logger.warning(
        'A2UI surface activity could not be processed',
        attributes: {
          'messageId': messageId,
          'surfaceId': surfaceId,
          'failure': describeFailure(error),
        },
        stackTrace: stackTrace,
      );
    }
    final model = _processor.model.getSurface(surfaceId);
    if (model == null) return;
    _surfaceIds.value = {..._surfaceIds.peek(), messageId: surfaceId};
    _applied[messageId] = operations;
    _signalFor(messageId).value = model;
  }

  /// Disposes of every surface. The store does nothing after.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final surface in _surfaces.values) {
      surface.value = null;
    }
    _processor.model.dispose();
    unawaited(_actions.close());
  }

  Signal<SurfaceModel<ComponentImplementation>?> _signalFor(
    String messageId,
  ) =>
      _surfaces.putIfAbsent(messageId, () => signal(null));

  void _remove(String messageId) {
    _applied.remove(messageId);
    final surfaceId = _surfaceIds.peek()[messageId];
    if (surfaceId == null) return;
    _surfaceIds.value = {..._surfaceIds.peek()}..remove(messageId);
    _surfaces[messageId]?.value = null;
    _processor.model.deleteSurface(surfaceId);
  }

  String? _messageIdOf(String surfaceId) => _surfaceIds
      .peek()
      .entries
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

  void _onAction(A2uiRendererAction action) {
    final messageId = _messageIdOf(action.surfaceId);
    if (messageId == null || _actions.isClosed) return;
    _actions.add(
      A2uiSurfaceAction(messageId: messageId, userAction: action.toJson()),
    );
  }

  void _onError(A2uiRendererError error) {
    // An error's message can quote a value bound to an input, which may be
    // one the user typed into an obscured field, so only its code and the
    // path it names are kept.
    _logger.warning(
      'A2UI renderer reported an error',
      attributes: {
        'code': error.code,
        'surfaceId': error.surfaceId,
        if (error.path != null) 'path': error.path,
      },
    );
  }
}
