import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_agent/soliplex_agent.dart' hide State;
import 'package:soliplex_logging/soliplex_logging.dart';

import '../../execution_step.dart';
import '../../execution_tracker.dart';
import '../../message_expansions.dart';
import '../../room_providers.dart';
import '../../../../shared/content/code_view.dart';
import '../../../../shared/content/content_frame.dart';
import '../../../../shared/content/json_text.dart';
import '../../../../shared/content/json_viewer.dart';
import '../copy_button.dart';
import 'timeline_entry.dart';
import 'package:soliplex_design/soliplex_design.dart';

final Logger _logger =
    LogManager.instance.getLogger('soliplex_frontend.execution_timeline');

/// Argument names whose value is the point of the call, in the order they are
/// preferred — a sandbox script, executed code, a search query, a shell
/// command. When an args object carries one, showing it beats showing the whole
/// object.
const List<String> _sourceKeys = ['script', 'code', 'query', 'command'];

/// Left inset of a row nested under a step, clearing the step's own disclosure
/// chevron and status icon so the nesting stays legible. Written as the sum it
/// clears so it cannot drift from the row it is measured against.
const double _nestedIndent = _disclosureWidth +
    SoliplexSpacing.s1 +
    _statusIconSize +
    SoliplexSpacing.s2;

/// Width reserved for a row's disclosure chevron, kept even when the row has
/// nothing to disclose, so a row's contents do not shift between its
/// disclosing and non-disclosing states.
const double _disclosureWidth = 14;

/// Size of a step row's status icon. The disclosure chevron beside it is
/// [_disclosureWidth], which is wider.
const double _statusIconSize = 12;

/// Lines of a source body shown before the reader asks for the rest. A
/// retrieval result runs to tens of thousands of characters, which would bury
/// every row after it. Clamped by line count rather than pixels so the clamp
/// holds the same shape at every text scale.
const int _collapsedSourceLines = 8;

/// Suffixes distinguishing the things a row can disclose, so each keys its own
/// entry in the expansion store. An activity row needs one even though it
/// discloses a single body: its own open/closed state is already keyed by the
/// bare `messageId`, and reusing that would make opening the row also unclamp
/// the body.
const String _argsClampSuffix = '#args';
const String _resultClampSuffix = '#result';
const String _contentClampSuffix = '#content';

/// The braces bounding a JSON object, so an empty one is recognised by scan
/// rather than by decoding it.
const int _leftBrace = 0x7B;
const int _rightBrace = 0x7D;

/// Execution timeline — a single collapsible listing a run's steps, nesting
/// any activity rows under their owning step. A step row carrying a server tool
/// call expands to its result, and to the string its arguments carry under a
/// `script`, `code`, `query` or `command` key, as a monospace preview with a
/// copy button, and to any other arguments in a JSON viewer, or as that
/// preview while the call is still running and they do not parse yet. An
/// activity row carrying content expands to that content in a JSON viewer.
class ExecutionTimeline extends ConsumerStatefulWidget {
  /// Keyed by [tracker]: a band moves between the tiles that show it (loading,
  /// reply, no-response), and the state its viewers hold, such as a JSON
  /// viewer's Tree, must move with it rather than be rebuilt.
  ExecutionTimeline({
    required this.roomId,
    required this.messageId,
    required this.tracker,
  }) : super(key: GlobalObjectKey<_ExecutionTimelineState>(tracker));

  final String roomId;
  final String messageId;
  final ExecutionTracker tracker;

  @override
  ConsumerState<ExecutionTimeline> createState() => _ExecutionTimelineState();
}

class _ExecutionTimelineState extends ConsumerState<ExecutionTimeline> {
  // Throttle: log each dangling-id at most once per widget lifetime so a
  // sustained mismatch doesn't flood the logging backend on every frame.
  final Set<String> _loggedDanglingIds = <String>{};

  late MessageExpansion _expansion;

  @override
  void initState() {
    super.initState();
    _expansion = _bindExpansion();
  }

  @override
  void didUpdateWidget(ExecutionTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tracker != oldWidget.tracker ||
        widget.messageId != oldWidget.messageId) {
      _expansion = _bindExpansion();
    }
  }

  MessageExpansion _bindExpansion() => ref
      .read(messageExpansionsProvider)
      .forBand(widget.roomId, widget.messageId, widget.tracker);

  bool get _expanded => _expansion.timelineExpanded;

  void _toggleExpanded() {
    setState(() => _expansion.timelineExpanded = !_expanded);
  }

  void _toggleSource(String sourceKey) {
    setState(() => _expansion.toggleSource(sourceKey));
  }

  bool _isSourceExpanded(String sourceKey) =>
      _expansion.isSourceExpanded(sourceKey);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entries = widget.tracker.timeline.watch(context);
    final activities = widget.tracker.activities.watch(context);
    if (entries.isEmpty) return const SizedBox.shrink();

    final total = entries.fold<int>(
      0,
      (sum, e) => sum + (e is TimelineStep ? 1 + e.activityIds.length : 1),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: SoliplexSpacing.s2),
      child: Container(
        padding: const EdgeInsets.symmetric(
            horizontal: SoliplexSpacing.s3, vertical: SoliplexSpacing.s2),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          // Match the message bubble's base corner (md); the events card keeps
          // uniform rounding on every corner (no speech-bubble tail).
          borderRadius: BorderRadius.circular(context.radii.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            GestureDetector(
              onTap: _toggleExpanded,
              behavior: HitTestBehavior.opaque,
              child: Row(
                children: [
                  Icon(
                    _expanded ? Icons.expand_more : Icons.chevron_right,
                    size: 16,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: SoliplexSpacing.s1),
                  Text(
                    '$total event${total == 1 ? '' : 's'}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (_expanded) ...[
              const SizedBox(height: SoliplexSpacing.s1),
              for (final entry in entries)
                _buildEntry(entry, theme, activities),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEntry(
    TimelineEntry entry,
    ThemeData theme,
    List<ActivityRecord> activities,
  ) {
    switch (entry) {
      case TimelineStep(:final activityIds):
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _stepRow(entry, theme),
            for (final id in activityIds)
              if (_resolveActivity(id, activities) case final activity?)
                _activityRow(activity, theme, indent: _nestedIndent),
          ],
        );
      case TimelineStandaloneActivity(:final activityId):
        final activity = _resolveActivity(activityId, activities);
        if (activity == null) return const SizedBox.shrink();
        return _activityRow(activity, theme, indent: 0);
    }
  }

  /// Looks up the record for [id] among the tracker's [activities].
  /// Returns `null` for a dangling id so the renderer falls through to
  /// an empty row instead of throwing.
  ///
  /// A timeline id and its record arrive by two independent routes from
  /// one wire event: the tracker places the id when it observes an
  /// `ActivitySnapshot`, while the record arrives through the folded
  /// activity list the tracker mirrors. The routes cannot disagree over a
  /// malformed payload: the AG-UI decoder rejects a non-object `content`, so
  /// such an event reaches neither and yields neither an id nor a record.
  /// What is left is a frontend logic bug: a historical tracker handed a
  /// timeline and a record list built from different event streams. Logged at
  /// warning the first time each id fails so the dropped row is observable
  /// instead of silent.
  ActivityRecord? _resolveActivity(
    String id,
    List<ActivityRecord> activities,
  ) {
    for (final activity in activities) {
      if (activity.messageId == id) return activity;
    }
    if (_loggedDanglingIds.add(id)) {
      _logger.warning(
        'ExecutionTimeline: timeline references an activity id with no '
        'matching record; row hidden',
        attributes: {
          'activityId': id,
          'roomId': widget.roomId,
          'messageId': widget.messageId,
          'resolvableIdCount': activities.length,
        },
      );
    }
    return null;
  }

  Widget _stepRow(TimelineStep entry, ThemeData theme) {
    final step = entry.step;
    final id = entry.toolCallId;
    // Whether there is detail is decided without formatting it: this runs for
    // every row on every rebuild, and an args delta rebuilds the timeline.
    final hasArgs = entry.args.isNotEmpty && !_isEmptyArgsObject(entry.args);
    final result = (entry.result?.isEmpty ?? true) ? null : entry.result;
    // A server tool call's args and result are the call's own detail, so the
    // step expands in place. A step with no id carries no detail of its own and
    // keeps the slot only so icons stay column-aligned.
    final hasDetail = id != null && (hasArgs || result != null);
    final isExpanded = hasDetail && _isSourceExpanded(id);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SoliplexSpacing.s1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: hasDetail ? () => _toggleSource(id) : null,
            behavior: HitTestBehavior.opaque,
            child: Row(
              children: [
                SizedBox(
                  width: _disclosureWidth,
                  child: hasDetail
                      ? Icon(
                          isExpanded ? Icons.expand_more : Icons.chevron_right,
                          size: _disclosureWidth,
                          color: theme.colorScheme.onSurfaceVariant,
                        )
                      : const SizedBox.shrink(),
                ),
                const SizedBox(width: SoliplexSpacing.s1),
                _stepIcon(step, theme),
                const SizedBox(width: SoliplexSpacing.s2),
                Expanded(
                  child: _rowLabel(
                    step.label,
                    theme,
                    running: step.status == StepStatus.active,
                  ),
                ),
                // Deliberately renders nothing when the step has no known
                // offset, rather than a zero the stored events cannot support.
                if (step.timestamp case final elapsed?)
                  Text(
                    _formatDuration(elapsed),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
              ],
            ),
          ),
          if (isExpanded) ...[
            if (hasArgs)
              _argsBlock(
                entry.args,
                theme,
                clampId: '$id$_argsClampSuffix',
                isStreaming: step.status == StepStatus.active,
              ),
            // AG-UI carries no field for a failed outcome, so a tool that hit a
            // limit or raised delivers its message through the ordinary result
            // string. Rendering it is the only way that text reaches the user
            // in the chat UI.
            if (result != null)
              _sourceBlock(
                result,
                theme,
                label: 'Result',
                clampId: '$id$_resultClampSuffix',
              ),
          ],
        ],
      ),
    );
  }

  Widget _activityRow(
    ActivityRecord activity,
    ThemeData theme, {
    required double indent,
  }) {
    final hasSource = activity.content.isNotEmpty;
    final isExpanded = _isSourceExpanded(activity.messageId);

    return Padding(
      padding: EdgeInsets.only(
        left: indent,
        top: SoliplexSpacing.s1,
        bottom: SoliplexSpacing.s1,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: hasSource ? () => _toggleSource(activity.messageId) : null,
            behavior: HitTestBehavior.opaque,
            child: Row(
              children: [
                SizedBox(
                  width: _disclosureWidth,
                  child: hasSource
                      ? Icon(
                          isExpanded ? Icons.expand_more : Icons.chevron_right,
                          size: _disclosureWidth,
                          color: theme.colorScheme.onSurfaceVariant,
                        )
                      : const SizedBox.shrink(),
                ),
                // A nested row's `indent` already lands this chevron on the
                // step row's label, so no width is reserved for a status icon
                // here; reserving it would only gap the label out.
                const SizedBox(width: SoliplexSpacing.s2),
                Expanded(
                  child: _rowLabel(
                    _activityLabel(activity),
                    theme,
                    running: false,
                  ),
                ),
              ],
            ),
          ),
          // What an expanded row discloses: the whole content, which is all an
          // opaque payload affords and loses nothing the record carried.
          if (hasSource && isExpanded)
            _jsonBlock(
              _layOutContent(activity.content),
              theme,
              clampId: '${activity.messageId}$_contentClampSuffix',
              viewer: (maxBodyHeight) => JsonViewer.decoded(
                activity.content,
                initialView: ContentView.source,
                fill: false,
                selectable: false,
                maxBodyHeight: maxBodyHeight,
              ),
            ),
        ],
      ),
    );
  }

  /// A tool call's accumulated `TOOL_CALL_ARGS`: the one field carrying the
  /// call's intent as plain text when the args hold one ([_sourceArg]), and
  /// otherwise the args as JSON. While the call is still streaming the
  /// accumulation is a JSON prefix, which shows as plain text until it parses:
  /// a partial payload is more useful shown than hidden, and the JSON viewer
  /// would re-highlight the whole prefix on every delta.
  ///
  /// Called only for a row the reader has expanded, and only once
  /// [_isEmptyArgsObject] has ruled out the payload of a tool that takes no
  /// arguments — which is why every path here yields something to show.
  Widget _argsBlock(
    String args,
    ThemeData theme, {
    required String clampId,
    required bool isStreaming,
  }) {
    final decoded = _tryDecode(args);
    if (_sourceArg(decoded) case final source?) {
      return _sourceBlock(
        source,
        theme,
        label: 'Arguments',
        clampId: clampId,
      );
    }
    if (decoded == null && isStreaming) {
      return _sourceBlock(
        args,
        theme,
        label: 'Arguments',
        clampId: clampId,
      );
    }
    return _jsonBlock(
      decoded == null ? args : formatJson(args),
      theme,
      clampId: clampId,
      viewer: (maxBodyHeight) => JsonViewer.source(
        args,
        initialView: ContentView.source,
        label: 'Arguments',
        fill: false,
        formatSource: true,
        selectable: false,
        maxBodyHeight: maxBodyHeight,
      ),
    );
  }

  /// A plain-text block whose body clamps to [_collapsedSourceLines] until the
  /// reader asks for the rest.
  Widget _sourceBlock(
    String source,
    ThemeData theme, {
    required String clampId,
    String? label,
  }) {
    final style =
        context.monospaceOn(theme.textTheme.labelSmall).copyWith(height: 1.3);
    return _block(
      theme,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (label != null)
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              const Spacer(),
              // Copies the whole body regardless of what is on screen.
              CopyButton(text: source, iconSize: 14),
            ],
          ),
          _clampedBody(
            source,
            style,
            clampId: clampId,
            body: (maxBodyHeight) {
              final clamped = maxBodyHeight != null;
              return Text(
                source,
                style: style,
                maxLines: clamped ? _collapsedSourceLines : null,
                overflow: clamped ? TextOverflow.ellipsis : TextOverflow.clip,
              );
            },
          ),
        ],
      ),
    );
  }

  /// A JSON block: the [viewer] built with the body height cap, whose header
  /// carries the block's label and copy button.
  ///
  /// [laidOut] is the text the viewer's Source view shows: laid out when it
  /// parses, as written when it does not. Measured in the code text style, it
  /// decides the clamp for the Tree view too, since a laid-out JSON text has
  /// about one line per tree row. Text past the viewer's size or depth budget
  /// shows as written too, which this does not account for, so the clamp can
  /// misjudge it. The text is also measured at the block's width, a little
  /// wider than the code text inside the viewer's frame, so the clamp can miss
  /// by a line; a body is still clamped only with the control beside it.
  Widget _jsonBlock(
    String laidOut,
    ThemeData theme, {
    required String clampId,
    required Widget Function(double? maxBodyHeight) viewer,
  }) {
    return _block(
      theme,
      _clampedBody(
        laidOut,
        codeTextStyle(context),
        clampId: clampId,
        body: viewer,
      ),
    );
  }

  /// The indented, tinted surface every disclosed block sits on.
  Widget _block(ThemeData theme, Widget child) {
    return Padding(
      padding: const EdgeInsets.only(
        top: SoliplexSpacing.s1,
        bottom: SoliplexSpacing.s2,
        left: SoliplexSpacing.s6,
      ),
      child: Container(
        padding: const EdgeInsets.all(SoliplexSpacing.s2),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(context.radii.sm),
        ),
        child: child,
      ),
    );
  }

  /// [body] above a "Show more" / "Show less" control when [measured] in
  /// [style] overflows [_collapsedSourceLines]. While clamped, [body] is given
  /// the height of that many lines of [style]; otherwise null.
  ///
  /// [clampId] keys the clamp per block, so expanding one call's result leaves
  /// every other row alone. Every body here can run to tens of KB, so there is
  /// no unclamped path — one would bury every row below it. A body is clamped
  /// only when it overflows, so nothing is hidden without the control.
  Widget _clampedBody(
    String measured,
    TextStyle style, {
    required String clampId,
    required Widget Function(double? maxBodyHeight) body,
  }) {
    final expanded = _isSourceExpanded(clampId);
    // Read outside the builder so layout does not take a MediaQuery dependency.
    final textScaler = MediaQuery.textScalerOf(context);
    // Measure before deciding: a body that fits shows no control, for the same
    // reason a step with no detail shows no chevron.
    return LayoutBuilder(
      builder: (context, constraints) {
        final textDirection = Directionality.of(context);
        final overflows = _overflowsClamp(
          measured,
          style,
          textScaler,
          textDirection,
          constraints.maxWidth,
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            body(
              overflows && !expanded
                  ? _collapsedBodyHeight(style, textScaler, textDirection)
                  : null,
            ),
            // A labelled control rather than a bare tap target, so it carries
            // button semantics and the design system's minimum tap target.
            if (overflows)
              SoliplexButton.text(
                onPressed: () => _toggleSource(clampId),
                isCompact: true,
                // The row disclosures elsewhere encode state (right when
                // closed, down when open) because they carry no words. This
                // one is labelled with a verb, so the arrow points at what the
                // tap does: down to reveal, up to collapse.
                icon: Icon(
                  expanded ? Icons.expand_less : Icons.expand_more,
                  size: _disclosureWidth,
                ),
                child: Text(expanded ? 'Show less' : 'Show more'),
              ),
          ],
        );
      },
    );
  }

  /// The primary label of a timeline row. While the row is [running] the text
  /// shimmers (a calmer signal than a per-row spinner) and settles back to
  /// the plain muted label — same resting color — once the step settles, on
  /// success or failure alike.
  Widget _rowLabel(String label, ThemeData theme, {required bool running}) {
    final text = Text(
      label,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    if (!running) return text;
    return SoliplexShimmerText(child: text);
  }

  Widget _stepIcon(ExecutionStep step, ThemeData theme) {
    switch (step.status) {
      case StepStatus.active:
        // No spinner: the shimmering label carries the "in progress" signal.
        // Keep the slot so completed rows' check icons stay column-aligned.
        return const SizedBox(
          width: _statusIconSize,
          height: _statusIconSize,
        );
      case StepStatus.failed:
        return Icon(
          Icons.error,
          size: _statusIconSize,
          color: theme.colorScheme.error,
        );
      case StepStatus.completed:
        return Icon(
          Icons.check_circle,
          size: _statusIconSize,
          // A completed action reports a success result, so it takes
          // SymbolicColors.success. A completed thinking step reports no
          // result, so it stays as muted as the label beside it — not
          // `tertiary`, which is the brand's accent slot, where a warm brand
          // puts a color that reads as a failure next to the success green.
          color: step.type == StepType.thinking
              ? theme.colorScheme.onSurfaceVariant
              : context.success,
        );
    }
  }

  /// Whether [source] needs more than [_collapsedSourceLines] to render at
  /// [maxWidth], and so warrants a disclosure control.
  ///
  /// Counts explicit line breaks first, which settles a raw retrieval result
  /// without measuring it: laying one out is a full line-break pass on the UI
  /// thread, repeated for every expanded block each time an args delta rebuilds
  /// the timeline. An encoded activity content does not always benefit —
  /// encoding escapes the newlines inside a string value, so a few-keyed
  /// payload wrapping tens of KB of chunk text arrives as a handful of physical
  /// lines and falls through to the wrap measurement below.
  ///
  /// [textScaler] must be the one the rendered [Text] will use; measuring
  /// unscaled would report a body as fitting that the reader sees overflow.
  static bool _overflowsClamp(
    String source,
    TextStyle style,
    TextScaler textScaler,
    TextDirection textDirection,
    double maxWidth,
  ) {
    var breaks = 0;
    for (var i = 0; i < source.length; i++) {
      if (source.codeUnitAt(i) != 0x0A) continue;
      if (++breaks >= _collapsedSourceLines) return true;
    }
    final painter = TextPainter(
      text: TextSpan(text: source, style: style),
      maxLines: _collapsedSourceLines,
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout(maxWidth: maxWidth);
    final overflows = painter.didExceedMaxLines;
    painter.dispose();
    return overflows;
  }

  /// The height of [_collapsedSourceLines] lines of [style] at [textScaler].
  static double _collapsedBodyHeight(
    TextStyle style,
    TextScaler textScaler,
    TextDirection textDirection,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: ' ', style: style),
      textDirection: textDirection,
      textScaler: textScaler,
    );
    final height = painter.preferredLineHeight * _collapsedSourceLines;
    painter.dispose();
    return height;
  }

  /// The first non-empty string among [decoded]'s [_sourceKeys] members when
  /// [decoded] is an object. Null when no such member holds a non-empty
  /// string, and when [decoded] is not an object, including while the args are
  /// still a partial prefix and so decode to nothing.
  static String? _sourceArg(Object? decoded) {
    if (decoded is! Map<String, dynamic>) return null;
    for (final key in _sourceKeys) {
      final value = decoded[key];
      if (value is String && value.isNotEmpty) return value;
    }
    return null;
  }

  /// Whether [args] is a JSON object with no members — what a tool that takes
  /// no arguments sends, and which yields no block rather than an empty one.
  ///
  /// Decided by scanning rather than by decoding because every step row asks
  /// this on every rebuild, expanded or not, and an args delta rebuilds the
  /// timeline. Bails at the first member, so a real payload costs a few
  /// character reads rather than a parse.
  static bool _isEmptyArgsObject(String args) {
    var index = _skipJsonSpace(args, 0);
    if (index == args.length || args.codeUnitAt(index) != _leftBrace) {
      return false;
    }
    index = _skipJsonSpace(args, index + 1);
    if (index == args.length || args.codeUnitAt(index) != _rightBrace) {
      return false;
    }
    return _skipJsonSpace(args, index + 1) == args.length;
  }

  static int _skipJsonSpace(String source, int from) {
    var index = from;
    while (index < source.length) {
      final unit = source.codeUnitAt(index);
      // The four code points JSON counts as insignificant whitespace.
      if (unit != 0x20 && unit != 0x09 && unit != 0x0A && unit != 0x0D) break;
      index++;
    }
    return index;
  }

  /// [raw] decoded, or null when it does not parse. Text that decodes to JSON
  /// `null` reads the same as a failure, which no caller needs to tell apart:
  /// it shows as `null` either way.
  static Object? _tryDecode(String raw) {
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  /// The row's label: any content carrying a non-empty `tool_name` string is
  /// labelled with it, an A2UI surface is labelled 'Interface', and otherwise
  /// the activity type is the label. AG-UI names no vocabulary for what is
  /// inside an activity's content, so this is a legibility preference rather
  /// than a schema — a payload without the key renders under its type instead
  /// of losing its row.
  static String _activityLabel(ActivityRecord activity) {
    final toolName = activity.content['tool_name'];
    if (toolName is String && toolName.isNotEmpty) return toolName;
    // The surface itself is drawn in its run's tile; this row only names it.
    if (activity.activityType == a2uiSurfaceActivityType) return 'Interface';
    return activity.activityType;
  }

  /// The text a [JsonViewer.decoded] Source view lays out for [content]. A
  /// value JSON cannot encode, such as `double.infinity`, is measured by its
  /// `toString()`, which is what the viewer copies in its place. Within
  /// [maxHighlightedLength] the viewer shows such a value only as its Tree,
  /// which has a row per value where this text may have a single line, so the
  /// clamp can miss it; past it, the viewer shows this text under the size
  /// notice.
  ///
  /// Called only for a row the reader has expanded — `content` reaches tens of
  /// KB, so encoding it to decide whether to draw a chevron would cost that on
  /// every rebuild.
  static String _layOutContent(Map<String, dynamic> content) {
    try {
      return formatJson(jsonEncode(content));
    } on JsonUnsupportedObjectError {
      return content.toString();
    }
  }

  static String _formatDuration(Duration d) {
    final seconds = d.inMilliseconds / 1000;
    return '${seconds.toStringAsFixed(1)}s';
  }
}
