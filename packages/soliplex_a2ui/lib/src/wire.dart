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

/// A line that opens or closes a fenced block: up to three spaces of
/// indent, a run of three or more backticks or tildes, and the rest.
final RegExp _fenceLine = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');

/// A surface id: one word, with no backtick or tilde to end a fence.
final RegExp _surfaceId = RegExp(r'^[^\s`~]+$');

/// A fence in a text that places a surface: where it starts and ends, and the
/// id of the surface.
typedef _Placement = ({int start, int end, String surfaceId});

/// The fences in [markdown] that place a surface, in its order.
///
/// Fenced blocks are read as CommonMark reads them outside a list or a
/// quote: a block runs to the first line that closes it with a run of its
/// own character at least as long, or else to the end of the text, so an
/// `a2ui` fence quoted inside a longer block places nothing. A fence places
/// a surface when it is closed, its info string is `a2ui` in any case, and
/// its only line is the surface id.
Iterable<_Placement> _placements(String markdown) sync* {
  ({int start, String run, String info, List<String> lines})? open;
  var offset = 0;
  for (final rawLine in markdown.split('\n')) {
    final start = offset;
    offset += rawLine.length + 1;
    final line = rawLine.endsWith('\r')
        ? rawLine.substring(0, rawLine.length - 1)
        : rawLine;
    final fence = _fenceLine.firstMatch(line);
    if (open == null) {
      if (fence == null) continue;
      final run = fence[1]!;
      final info = fence[2]!;
      // A backtick run followed by a backtick is inline code, not a fence.
      if (run.startsWith('`') && info.contains('`')) continue;
      open = (start: start, run: run, info: info.trim(), lines: []);
    } else if (fence != null &&
        fence[1]![0] == open.run[0] &&
        fence[1]!.length >= open.run.length &&
        fence[2]!.trim().isEmpty) {
      final id = open.lines.length == 1 ? open.lines.single.trim() : '';
      if (open.info.toLowerCase() == a2uiFenceLanguage &&
          _surfaceId.hasMatch(id)) {
        yield (start: open.start, end: start + line.length, surfaceId: id);
      }
      open = null;
    } else {
      open.lines.add(line);
    }
  }
}

/// The ids of the surfaces [markdown] places, in its order. A fence still
/// open, as one streaming in is, places nothing yet.
List<String> a2uiPlacedSurfaceIds(String markdown) => [
      for (final placement in _placements(markdown)) placement.surfaceId,
    ];

/// [markdown] with each fence that places a surface replaced by what
/// [replace] gives for the surface's id. A fence it gives null for stays as
/// it is written.
String replaceA2uiFences(
  String markdown,
  String? Function(String surfaceId) replace,
) {
  final text = StringBuffer();
  var copied = 0;
  for (final placement in _placements(markdown)) {
    final replacement = replace(placement.surfaceId);
    if (replacement == null) continue;
    text
      ..write(markdown.substring(copied, placement.start))
      ..write(replacement);
    copied = placement.end;
  }
  return (text..write(markdown.substring(copied))).toString();
}
