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
final RegExp _fenceLine = RegExp(r'^( {0,3})(`{3,}|~{3,})(.*)$');

/// A surface id: one word, with no backtick or tilde to end a fence.
final RegExp _surfaceId = RegExp(r'^[^\s`~]+$');

/// A fence in a text that places a surface: where it starts and ends, the
/// indent of its opening line, and the id of the surface.
typedef _Placement = ({int start, int end, String indent, String surfaceId});

/// The fences in [markdown] that place a surface, in its order, and where an
/// `a2ui` fence still open at its end starts and how far it is indented, if
/// one is.
///
/// Fenced blocks are read as CommonMark reads them outside a list or a
/// quote: a block runs to the first line that closes it with a run of its
/// own character at least as long, or else to the end of the text, so an
/// `a2ui` fence quoted inside a longer block places nothing. A fence places
/// a surface when it is closed, its info string is `a2ui` in any case, and
/// its only line is the surface id. A fence indented up to three spaces, as
/// in a list item, is read with its indent; one indented four or more, as
/// under a nested item, or behind a quote marker, is not read.
({List<_Placement> placements, ({int start, String indent})? open}) _scan(
  String markdown,
) {
  final placements = <_Placement>[];
  ({
    int start,
    String indent,
    String run,
    String info,
    List<String> lines
  })? open;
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
      final run = fence[2]!;
      final info = fence[3]!;
      // A backtick run followed by a backtick is inline code, not a fence.
      if (run.startsWith('`') && info.contains('`')) continue;
      open = (
        start: start,
        indent: fence[1]!,
        run: run,
        info: info.trim(),
        lines: [],
      );
    } else if (fence != null &&
        fence[2]![0] == open.run[0] &&
        fence[2]!.length >= open.run.length &&
        fence[3]!.trim().isEmpty) {
      final id = open.lines.length == 1 ? open.lines.single.trim() : '';
      if (_isA2uiInfo(open.info) && _surfaceId.hasMatch(id)) {
        placements.add(
          (
            start: open.start,
            end: start + line.length,
            indent: open.indent,
            surfaceId: id,
          ),
        );
      }
      open = null;
    } else {
      open.lines.add(line);
    }
  }
  return (
    placements: placements,
    open: open != null && _isA2uiInfo(open.info)
        ? (start: open.start, indent: open.indent)
        : null,
  );
}

/// [text] with [indent] before each of its lines, so it stays in the list
/// item a fence indented by [indent] belongs to.
String _indented(String text, String indent) =>
    '$indent${text.replaceAll('\n', '\n$indent')}';

bool _isA2uiInfo(String info) => info.toLowerCase() == a2uiFenceLanguage;

/// The ids of the surfaces [markdown] places, in its order. A fence still
/// open, as one streaming in is, places nothing yet.
List<String> a2uiPlacedSurfaceIds(String markdown) => [
      for (final placement in _scan(markdown).placements) placement.surfaceId,
    ];

/// [markdown] with each fence that places a surface replaced by what
/// [replace] gives for the surface's id, indented as the fence is. A fence
/// it gives null for stays as it is written.
String replaceA2uiFences(
  String markdown,
  String? Function(String surfaceId) replace,
) =>
    _rewrite(
      markdown,
      _scan(markdown).placements,
      (_, surfaceId) => replace(surfaceId),
    );

/// [markdown] with the fence placing the surface at index `n` of
/// [a2uiPlacedSurfaceIds] replaced by what [placed] gives for `n`, so a
/// renderer can tell each placement from every other fence. When [open] is
/// given, an `a2ui` fence still open at the end, as one streaming in is,
/// runs to the end of the text and is replaced by [open]. Each replacement
/// is indented as its fence is.
String markA2uiPlacements(
  String markdown, {
  required String Function(int index) placed,
  String? open,
}) {
  final scan = _scan(markdown);
  final cut = open == null ? null : scan.open;
  final marked = _rewrite(
    markdown.substring(0, cut?.start),
    scan.placements,
    (index, _) => placed(index),
  );
  return cut == null ? marked : '$marked${_indented(open!, cut.indent)}';
}

String _rewrite(
  String markdown,
  List<_Placement> placements,
  String? Function(int index, String surfaceId) replace,
) {
  final text = StringBuffer();
  var copied = 0;
  for (final (index, placement) in placements.indexed) {
    final replacement = replace(index, placement.surfaceId);
    if (replacement == null) continue;
    text
      ..write(markdown.substring(copied, placement.start))
      ..write(_indented(replacement, placement.indent));
    copied = placement.end;
  }
  return (text..write(markdown.substring(copied))).toString();
}
