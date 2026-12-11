import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_design/soliplex_design.dart';

import 'pdf_document_view.dart';
import 'pdf_toc.dart';

/// A document's table of contents as a collapsible tree: tapping a heading
/// goes to it, and the heading the reader is in is marked.
///
/// Shown beside the document where the pane is wide, and in a sheet where
/// it is not; the pane decides which.
class PdfTocPanel extends StatefulWidget {
  const PdfTocPanel({
    super.key,
    required this.toc,
    required this.status,
    required this.onSelect,
    this.onClose,
  });

  final PdfToc toc;

  /// The open document's status, for where the reader is.
  final ReadonlySignal<PdfViewStatus> status;
  final void Function(PdfTocEntry entry) onSelect;

  /// Closes the panel; null shows no close button, as in a sheet, which
  /// closes on its own.
  final VoidCallback? onClose;

  @override
  State<PdfTocPanel> createState() => _PdfTocPanelState();
}

class _PdfTocPanelState extends State<PdfTocPanel> {
  /// The entries showing their children. Held by identity: two headings
  /// may share a title and a page.
  final _expanded = Set<PdfTocEntry>.identity();

  /// The row the contents marked when they opened, scrolled to then.
  /// The key stays on it as the mark moves: a row the key moves onto or off
  /// is built anew.
  PdfTocEntry? _openedAt;
  final _openedAtKey = GlobalKey(debugLabel: 'ToC entry opened at');

  @override
  void initState() {
    super.initState();
    _expandInitially();
  }

  @override
  void didUpdateWidget(PdfTocPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.toc != widget.toc) {
      _expanded.clear();
      _expandInitially();
    }
  }

  /// Top-level headings open, and every heading above the one the contents
  /// mark, which is then scrolled to.
  void _expandInitially() {
    _expanded.addAll(widget.toc.entries.where((e) => e.children.isNotEmpty));
    final path = _markedPath();
    if (path.isNotEmpty) _expanded.addAll(path.sublist(0, path.length - 1));
    _openedAt = path.lastOrNull;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final current = _openedAtKey.currentContext;
      if (mounted && current != null && current.mounted) {
        Scrollable.ensureVisible(current, alignment: 0.3);
      }
    });
  }

  List<PdfTocEntry> _markedPath() {
    final status = widget.status.value;
    return markedTocPath(
      widget.toc.entries,
      jumpedTo: status.jumpedTo,
      at: status.readingPosition,
    );
  }

  void _toggle(PdfTocEntry entry) => setState(() {
        if (!_expanded.remove(entry)) _expanded.add(entry);
      });

  /// The rows showing: every entry whose parents are all open.
  List<({PdfTocEntry entry, int depth})> _rows() {
    final rows = <({PdfTocEntry entry, int depth})>[];
    void visit(List<PdfTocEntry> entries, int depth) {
      for (final entry in entries) {
        rows.add((entry: entry, depth: depth));
        if (_expanded.contains(entry)) visit(entry.children, depth + 1);
      }
    }

    visit(widget.toc.entries, 0);
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final onClose = widget.onClose;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            SoliplexSpacing.s4,
            onClose == null ? 0 : SoliplexSpacing.s2,
            SoliplexSpacing.s1,
            SoliplexSpacing.s2,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Contents', style: theme.textTheme.titleSmall),
                    if (widget.toc.source == PdfTocSource.inferred)
                      Text('Headings detected automatically', style: muted),
                  ],
                ),
              ),
              if (onClose != null)
                IconButton(
                  tooltip: 'Close contents',
                  icon: const Icon(Icons.close),
                  onPressed: onClose,
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: Watch((context) {
            final current = currentTocRow(_markedPath(), _expanded);
            return SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: SoliplexSpacing.s2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (:entry, :depth) in _rows())
                    _EntryRow(
                      key: identical(entry, _openedAt) ? _openedAtKey : null,
                      entry: entry,
                      depth: depth,
                      current: identical(entry, current),
                      expanded: _expanded.contains(entry),
                      onToggle: () => _toggle(entry),
                      onTap: () => widget.onSelect(entry),
                    ),
                ],
              ),
            );
          }),
        ),
      ],
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    super.key,
    required this.entry,
    required this.depth,
    required this.current,
    required this.expanded,
    required this.onToggle,
    required this.onTap,
  });

  final PdfTocEntry entry;
  final int depth;
  final bool current;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = current ? scheme.onSecondaryContainer : scheme.onSurface;
    final radius = BorderRadius.circular(context.radii.md);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: SoliplexSpacing.s2),
      // Only the current row is selectable, so no other reads as "not
      // selected"; on the web this is aria-current.
      child: Semantics(
        selected: current ? true : null,
        child: Material(
          color: current ? scheme.secondaryContainer : Colors.transparent,
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: SoliplexSpacing.s4 * depth,
                end: SoliplexSpacing.s2,
                top: SoliplexSpacing.s1,
                bottom: SoliplexSpacing.s1,
              ),
              child: Row(
                children: [
                  if (entry.children.isEmpty)
                    const SizedBox(width: SoliplexSpacing.s6)
                  else
                    InkResponse(
                      onTap: onToggle,
                      radius: SoliplexSpacing.s4,
                      child: Semantics(
                        button: true,
                        label: expanded ? 'Collapse' : 'Expand',
                        child: Padding(
                          padding: const EdgeInsets.all(SoliplexSpacing.s1),
                          child: Icon(
                            expanded ? Icons.expand_more : Icons.chevron_right,
                            size: SoliplexSpacing.s4,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(width: SoliplexSpacing.s1),
                  Expanded(
                    child: Text(
                      entry.title,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: foreground),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: SoliplexSpacing.s2),
                  Text(
                    '${entry.page}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: current ? foreground : scheme.onSurfaceVariant,
                    ),
                    semanticsLabel: 'page ${entry.page}',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The headings, outermost first, that the Contents marks: the entry
/// [jumpedTo] and its parents, while it is in [entries]. When its place is
/// unknown, the last entry before it whose place is known stands in for
/// it. With no jump standing, or none to stand in, [currentTocPath] at
/// [at]. Empty with none of these.
@visibleForTesting
List<PdfTocEntry> markedTocPath(
  List<PdfTocEntry> entries, {
  required PdfTocEntry? jumpedTo,
  required PdfReadingPosition? at,
}) {
  if (jumpedTo != null) {
    List<PdfTocEntry>? known;
    for (final path in _paths(entries, const [])) {
      if (identical(path.last, jumpedTo)) {
        if (!jumpedTo.placeUnknown) return path;
        if (known != null) return known;
        break;
      }
      if (!path.last.placeUnknown) known = path;
    }
  }
  return at == null ? const [] : currentTocPath(entries, at);
}

/// Each entry in list order, after the parents it sits under, as the path
/// from [above] down to it.
Iterable<List<PdfTocEntry>> _paths(
  List<PdfTocEntry> entries,
  List<PdfTocEntry> above,
) sync* {
  for (final entry in entries) {
    final here = [...above, entry];
    yield here;
    yield* _paths(entry.children, here);
  }
}

/// How far, in PDF points, the view may stop short of a heading and still
/// have reached it: a jump puts a heading on the reading line or above it,
/// or at the document's end above the view's bottom edge, where the
/// position is then read, give or take rounding.
const _reachedWithin = 0.5;

/// The headings, outermost first, that the reader at [at] is in: of the
/// headings that start at or above it, the one that starts nearest it, and
/// its parents. Of two that start at the same place, the later in the list.
/// Positions decide, not the list's order or nesting: an outline can list
/// its headings out of page order, and a heading can sit higher on its page
/// than the heading it is nested under. A heading with no height starts
/// above every heading with one on its page. A heading whose place is
/// unknown is never one. Empty
/// before the first heading.
@visibleForTesting
List<PdfTocEntry> currentTocPath(
  List<PdfTocEntry> entries,
  PdfReadingPosition at,
) {
  double top(PdfTocEntry entry) => entry.top ?? double.infinity;
  bool reached(PdfTocEntry entry) =>
      entry.page < at.page ||
      entry.page == at.page && top(entry) >= at.top - _reachedWithin;
  bool notAbove(PdfTocEntry entry, PdfTocEntry other) =>
      entry.page > other.page ||
      entry.page == other.page && top(entry) <= top(other);

  var path = const <PdfTocEntry>[];
  for (final here in _paths(entries, const [])) {
    final entry = here.last;
    if (!entry.placeUnknown &&
        reached(entry) &&
        (path.isEmpty || notAbove(entry, path.last))) {
      path = here;
    }
  }
  return path;
}

/// The row that marks where the reader is, given the [path] of headings
/// they are in, outermost first: the deepest heading on it that shows, so a
/// collapsed heading stands for the headings inside it. Null when [path] is
/// empty.
@visibleForTesting
PdfTocEntry? currentTocRow(List<PdfTocEntry> path, Set<PdfTocEntry> expanded) {
  for (final entry in path) {
    if (!expanded.contains(entry)) return entry;
  }
  return path.lastOrNull;
}
