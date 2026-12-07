import 'package:a2ui_core/a2ui_core.dart';
import 'package:a2ui_flutter/a2ui_flutter.dart';
import 'package:a2ui_flutter/basic_catalog.dart';
import 'package:flutter/widgets.dart';

/// The catalog Soliplex renders surfaces with: the A2UI 1.0 basic catalog,
/// which the backend's generating agent writes against.
///
/// Its components are `a2ui_flutter`'s own. They draw Material widgets styled
/// from `Theme.of(context)`, so under the brand `ThemeData` they take its
/// colors, text styles and shapes, as any raw Material widget does. A
/// component gets a builder of our own here only when the theme cannot give
/// it what it needs: re-implementing one means owning its binding, write-back
/// and validation, which `a2ui_flutter` keeps in step with the protocol.
///
/// Two components change. The inputs each keep their failing checks to
/// themselves until the user has touched them ([gatedInputComponents]), so a
/// new form does not open with every required field already in error. The
/// button reports a press that sent no action ([actionNotSentCode]), which
/// otherwise looks to the user like a press that did nothing.
///
/// [openUrl] receives the address an `openUrl` action names, once
/// `a2ui_core` has checked it is an absolute `http`, `https`, `mailto` or
/// `tel` URL. Without it, an action naming an address fails as an expression
/// error.
CatalogImplementation soliplexA2uiCatalog({
  String locale = 'en-US',
  OpenUrlCallback? openUrl,
}) {
  final basic = basicCatalog(locale: locale, openUrl: openUrl);
  final api = BasicComponents.api;
  return CatalogImplementation(
    id: basic.id,
    components: [
      for (final component in basic.components.values)
        if (gatedInputComponents.contains(component.name))
          _gateErrors(component)
        else if (component.name == 'Button')
          _reportUnsentPress(component)
        else
          component,
    ],
    functions: basic.functions.values.toList(),
    schemaId: api.schemaId,
    title: api.title,
    description: api.description,
    protocolVersion: api.protocolVersion,
    instructions: api.instructions,
    definitions: api.definitions,
  );
}

/// The basic components that take input and show their failing checks as
/// errors.
@visibleForTesting
const gatedInputComponents = {
  'CheckBox',
  'ChoicePicker',
  'DateTimeInput',
  'Slider',
  'TextField',
};

/// [component], showing its check errors only once the user has touched it.
///
/// Touched means its value has been filled in, or it has had focus and lost
/// it; a field emptied again stays touched.
/// Errors stay hidden from the drawing only: the checks still run, so a button
/// they guard stays disabled while they fail.
ComponentImplementation _gateErrors(ComponentImplementation component) =>
    ComponentImplementation(
      name: component.name,
      schema: component.schema,
      allowedParents: component.allowedParents,
      allowedChildren: component.allowedChildren,
      builder: (context, node, props, buildChild) => _ErrorGate(
        filled: _isFilled(props.value('value')),
        builder: (context, {required showErrors}) => component.builder(
          context,
          node,
          showErrors ? props : _withoutErrors(props),
          buildChild,
        ),
      ),
    );

bool _isFilled(Object? value) => switch (value) {
      null => false,
      final String text => text.isNotEmpty,
      final List<Object?> items => items.isNotEmpty,
      final bool checked => checked,
      _ => true,
    };

ComponentProps _withoutErrors(ComponentProps props) =>
    ComponentProps({...props}..remove('validationErrors'));

class _ErrorGate extends StatefulWidget {
  const _ErrorGate({required this.filled, required this.builder});

  final bool filled;
  final Widget Function(BuildContext context, {required bool showErrors})
      builder;

  @override
  State<_ErrorGate> createState() => _ErrorGateState();
}

class _ErrorGateState extends State<_ErrorGate> {
  late bool _touched = widget.filled;

  @override
  void didUpdateWidget(_ErrorGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.filled) _touched = true;
  }

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (focused) {
          if (!focused && !_touched) setState(() => _touched = true);
        },
        child: Builder(
          builder: (context) => widget.builder(context, showErrors: _touched),
        ),
      );
}

/// The code of the renderer error a button reports when a press sends no
/// action, as when the action has no name or a function call in its context
/// fails.
const actionNotSentCode = 'ACTION_NOT_SENT';

/// [component], reporting a press that sent no action as a renderer error
/// coded [actionNotSentCode].
///
/// A button whose action is a function call runs it on the device and sends
/// nothing by design, so its presses are left unreported. The call is one the
/// catalog implements: strict validation refuses any other.
ComponentImplementation _reportUnsentPress(ComponentImplementation component) =>
    ComponentImplementation(
      name: component.name,
      schema: component.schema,
      allowedParents: component.allowedParents,
      allowedChildren: component.allowedChildren,
      builder: (context, node, props, buildChild) {
        final press = props.action('action');
        // Null only for a placeholder, which is never built.
        final componentContext = node.context;
        if (press == null ||
            componentContext == null ||
            _runsOnDevice(
              componentContext,
              componentContext.componentModel.properties['action'],
            )) {
          return component.builder(context, node, props, buildChild);
        }
        return component.builder(
          context,
          node,
          ComponentProps({
            ...props,
            'action': _reportingUnsent(componentContext, press),
          }),
          buildChild,
        );
      },
    );

/// Whether [action], as the agent wrote it, calls a function rather than
/// sending an event, by the same check `a2ui_core` uses to choose between
/// running a call and dispatching an event.
bool _runsOnDevice(ComponentContext context, Object? action) {
  if (action is! Map) return false;
  final call = action['functionCall'] is Map ? action['functionCall'] : action;
  return context.dataContext.isFunctionCall(call);
}

/// [press], followed by an [actionNotSentCode] error when it sent no action.
///
/// The surface emits a sent action before the press it answers completes.
NodeAction _reportingUnsent(ComponentContext context, NodeAction press) =>
    ([options]) async {
      final surface = context.surface;
      final componentId = context.componentModel.id;
      var sent = false;
      final subscription = surface.onAction.subscribe((action) {
        if (action.sourceComponentId == componentId) sent = true;
      });
      try {
        await press(options);
      } finally {
        subscription.unsubscribe();
      }
      if (!sent) {
        await surface.dispatchError(
          A2uiRendererError(
            code: actionNotSentCode,
            surfaceId: surface.id,
            message: "Button '$componentId' sent no action",
          ),
        );
      }
    };
