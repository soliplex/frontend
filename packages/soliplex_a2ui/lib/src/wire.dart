/// How a Soliplex backend carries A2UI surfaces over AG-UI.
///
/// The conventions follow `@ag-ui/a2ui-middleware`, as the backend's
/// `soliplex-a2ui` package writes them: a surface travels as an
/// `ACTIVITY_SNAPSHOT` whose `messageId` is `a2ui-surface-<tool call id>`
/// and whose content holds the surface's A2UI messages.
library;

/// The `activityType` of an activity that carries a surface.
const String a2uiSurfaceActivityType = 'a2ui-surface';

/// The key, in a surface activity's content, of the surface's A2UI messages.
const String a2uiOperationsField = 'a2ui_operations';

const String _surfaceMessageIdPrefix = 'a2ui-surface-';

/// The id of the tool call that showed the surface activity [messageId], or
/// null when [messageId] does not have the form `a2ui-surface-<tool call id>`.
String? toolCallIdOf(String messageId) {
  if (!messageId.startsWith(_surfaceMessageIdPrefix)) return null;
  final toolCallId = messageId.substring(_surfaceMessageIdPrefix.length);
  return toolCallId.isEmpty ? null : toolCallId;
}

/// The A2UI messages in a surface activity's [content], or null when
/// [content] holds no list under [a2uiOperationsField].
List<Object?>? operationsOf(Map<String, dynamic> content) =>
    switch (content[a2uiOperationsField]) {
      final List<Object?> operations => operations,
      _ => null,
    };
