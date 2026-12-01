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

/// The language of the fenced block an agent places a surface with: its only
/// line is the id of the surface, as the backend names it in the tool's
/// result.
///
/// ````markdown
/// ```a2ui
/// ui-2
/// ```
/// ````
const String a2uiFenceLanguage = 'a2ui';

/// A closed `a2ui` fence on lines of its own, with the surface id it holds as
/// its `id` group.
final RegExp _placementFence = RegExp(
  r'^ {0,3}(?<fence>`{3,}|~{3,})[ \t]*a2ui[ \t]*\r?\n'
  r'[ \t]*(?<id>[^\s`~]+)[ \t]*\r?\n'
  r' {0,3}\k<fence>[ \t]*$',
  multiLine: true,
  caseSensitive: false,
);

/// The ids of the surfaces [markdown] places, in its order. A fence still
/// open, as one streaming in is, places nothing yet.
List<String> a2uiPlacedSurfaceIds(String markdown) => [
      for (final match in _placementFence.allMatches(markdown))
        match.namedGroup('id')!,
    ];

/// [markdown] with each fence that places a surface replaced by what
/// [replace] gives for the surface's id, and the blank lines a fence replaced
/// by nothing leaves behind closed up.
String replaceA2uiFences(
  String markdown,
  String Function(String surfaceId) replace,
) =>
    markdown
        .replaceAllMapped(
          _placementFence,
          (match) => replace((match as RegExpMatch).namedGroup('id')!),
        )
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
