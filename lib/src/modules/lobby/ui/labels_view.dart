import 'package:flutter/material.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:soliplex_client/soliplex_client.dart' show ThreadLabel;
import 'package:soliplex_design/soliplex_design.dart';

import 'load_failure.dart';

import '../../../shared/close_own_route.dart';
import '../../../shared/label_chip.dart';
import '../../../stores/labels_state.dart';
import '../thread_query.dart';

/// The swatches offered by the colour editor.
///
/// Evenly spaced around the hue wheel rather than hand-picked, so they
/// stay distinguishable from one another and consistent with the tint a
/// room avatar gets. Twelve is enough to tell labels apart at a glance
/// without turning the picker into a colour-matching exercise.
const int _swatchCount = 12;

/// The palette, neutral grey first.
///
/// The grey is offered rather than merely defaulted to: a label created
/// without a colour carries [neutralSwatch], so the editor has to be
/// able to show that as the current choice — and to let somebody who
/// coloured a label go back to uncoloured. A default nothing in the
/// picker can express is a one-way door.
///
/// Stored at one fixed brightness, whatever the author's theme: a swatch
/// built for the theme in use was saved as two different colours by
/// people in light and dark mode, and a label made in one showed no swatch
/// selected in the other. Painting re-derives the lightness per theme
/// anyway (see [_paintable]).
final List<Color> _swatches = [
  neutralSwatch,
  for (var i = 0; i < _swatchCount; i++)
    hueColor(i * (360 / _swatchCount), Brightness.light),
];

/// What a screen reader calls each of [_swatches], in the same order. A
/// hex code reads as noise; a person picks a colour by its name.
const List<String> _swatchNames = [
  'Grey',
  'Red',
  'Orange',
  'Yellow',
  'Lime',
  'Green',
  'Mint',
  'Cyan',
  'Sky blue',
  'Blue',
  'Violet',
  'Magenta',
  'Pink',
];

/// [swatch] as it should look in [brightness].
Color _paintable(Color swatch, Brightness brightness) {
  final hsl = HSLColor.fromColor(swatch);
  if (hsl.saturation < 0.1) return swatch;
  return hueColor(hsl.hue, brightness);
}

/// Whether a stored [color] is [swatch]: the same hue, at whichever
/// lightness it was saved, so labels saved before the palette was fixed
/// still show their swatch selected.
bool _isSwatch(Color color, Color swatch) {
  if (_toHex(color) == _toHex(swatch)) return true;
  final a = HSLColor.fromColor(color);
  final b = HSLColor.fromColor(swatch);
  if (a.saturation < 0.1 || b.saturation < 0.1) return false;
  final apart = (a.hue - b.hue).abs() % 360;
  return (apart < 180 ? apart : 360 - apart) < 1;
}

/// Renders [color] as the `#RRGGBB` the server stores.
String _toHex(Color color) {
  final value = color.toARGB32() & 0xFFFFFF;
  return '#${value.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

/// The lobby's label catalogue.
///
/// Only reachable by an administrator: the tab itself is absent for
/// everyone else (see `visibleLobbyTabs`), because every control here is
/// an administrator action and a read-only version would be a tab of
/// things you cannot do.
///
/// That is presentation, not authorization. An administrator can be
/// demoted while this page is open, so every write still handles the
/// server's refusal rather than assuming it will be honoured.
class LabelsView extends StatelessWidget {
  const LabelsView({
    super.key,
    required this.state,
    this.selectedLabelId,
  });

  final LabelsState state;

  /// A label to highlight, after a thread's properties jumped here to edit
  /// it, so the user can find its row once the editor closes.
  ///
  /// Set when the properties dialog jumps here to edit a specific label,
  /// so the user lands on the row they asked for rather than hunting for
  /// it in a long list.
  final int? selectedLabelId;

  @override
  Widget build(BuildContext context) {
    return Watch((context) {
      final labels = state.labels.value;
      return switch (labels) {
        LabelsLoading() => const Center(child: CircularProgressIndicator()),
        LabelsUnsupported() => const _LabelsMessage(
            icon: Icons.update,
            title: 'Labels need a newer server',
            detail: 'This server cannot store thread labels yet.',
          ),
        LabelsFailed(:final error) => () {
            final failure = describeLoadFailure(error, what: 'labels');
            return _LabelsMessage(
              icon: Icons.error_outline,
              title: 'Could not load labels',
              detail: failure.detail,
              onRetry: failure.retryable ? state.refresh : null,
            );
          }(),
        LabelsLoaded() => _buildList(context, labels),
      };
    });
  }

  Widget _buildList(BuildContext context, LabelsLoaded loaded) {
    if (loaded.labels.isEmpty) {
      return _LabelsMessage(
        icon: Icons.label_outline,
        title: 'No labels yet',
        detail: 'Create one to start sorting threads by category.',
        onCreate: () => _create(context),
      );
    }

    return RefreshIndicator(
      onRefresh: state.refresh,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: SoliplexSpacing.s2),
        // One extra row for the create tile — the same button-as-tile
        // shape the server sidebar uses, so the two read as one idiom.
        //
        // At the head of the list rather than the tail, unlike that
        // sidebar: a server list is a handful of entries, but a label
        // catalogue can run to hundreds, and burying "new" under all of
        // them would mean scrolling the whole thing to add one.
        itemCount: loaded.labels.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return _NewLabelTile(onTap: () => _create(context));
          }
          final label = loaded.labels[index - 1];
          return _LabelRow(
            label: label,
            highlighted: label.id == selectedLabelId,
            onEdit: () => _edit(context, label),
            onDelete: () => _delete(context, label),
          );
        },
      ),
    );
  }

  Future<void> _create(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (_) => LabelEditorDialog(state: state),
    );
  }

  Future<void> _edit(BuildContext context, ThreadLabel label) async {
    await showDialog<void>(
      context: context,
      builder: (_) => LabelEditorDialog(state: state, existing: label),
    );
  }

  Future<void> _delete(BuildContext context, ThreadLabel label) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _DeleteLabelDialog(state: state, label: label),
    );
  }
}

/// The create affordance, shaped as the list's first row.
///
/// Deliberately a tile rather than a button in a bar above the list: it
/// shares the rows' padding and scrolls with them, so it reads as part
/// of the catalogue rather than as chrome bolted above it.
class _NewLabelTile extends StatelessWidget {
  const _NewLabelTile({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SoliplexSpacing.s4,
        vertical: SoliplexSpacing.s2,
      ),
      child: SoliplexButton.text(
        onPressed: onTap,
        icon: const Icon(Icons.add),
        alignment: Alignment.centerLeft,
        child: const Text('New label'),
      ),
    );
  }
}

/// One catalogue row: the chip, its usage, and its controls.
class _LabelRow extends StatelessWidget {
  const _LabelRow({
    required this.label,
    required this.highlighted,
    required this.onEdit,
    required this.onDelete,
  });

  final ThreadLabel label;
  final bool highlighted;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = label.usageCount;

    return Container(
      color: highlighted ? theme.colorScheme.primaryContainer : null,
      padding: const EdgeInsets.symmetric(
        horizontal: SoliplexSpacing.s4,
        vertical: SoliplexSpacing.s2,
      ),
      child: Row(
        children: [
          Expanded(
              child: Align(
            alignment: Alignment.centerLeft,
            child: LabelChip(label: label),
          )),
          // Absent for non-administrators, and absent is not zero: the
          // server withholds the number rather than reporting none.
          if (count != null)
            Padding(
              padding: const EdgeInsets.only(right: SoliplexSpacing.s2),
              child: Text(
                count == 1 ? '1 thread' : '$count threads',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Edit',
            onPressed: onEdit,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete',
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}

/// Create or rename-and-recolour a label.
/// Shown above a label's name while it is created or renamed.
///
/// Label names are the one part of the labels feature every user on the
/// server can read — threads stay private to their owner — and the
/// assistant may attach them to threads by itself. Nothing restricts
/// which names a user is shown (ADR-007), so the name itself must not
/// give anything away.
const labelNameNotice =
    'Everyone on this server can see label names, and the assistant may '
    "apply labels automatically. Don't use names that reveal sensitive "
    'information.';

class LabelEditorDialog extends StatefulWidget {
  const LabelEditorDialog({super.key, required this.state, this.existing});

  final LabelsState state;

  /// The label being edited, or null when creating a new one.
  final ThreadLabel? existing;

  @override
  State<LabelEditorDialog> createState() => _LabelEditorDialogState();
}

class _LabelEditorDialogState extends State<LabelEditorDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late Color _color;
  bool _busy = false;
  String? _error;

  bool get _isEditing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    // A new label starts neutral rather than with a hue: colour on a
    // label is an annotation somebody opts into, and a hue assigned on
    // its behalf is one it can never be seen not to have.
    _color = existing == null
        ? neutralSwatch
        : colorFromHex(existing.color) ?? neutralSwatch;
    _name.addListener(_onNameChanged);
  }

  @override
  void dispose() {
    _name
      ..removeListener(_onNameChanged)
      ..dispose();
    super.dispose();
  }

  void _onNameChanged() => setState(() {});

  bool get _canSubmit => _name.text.trim().isNotEmpty && !_reserved && !_busy;

  /// Whether the name is the one `@no-label` searches by, which a label
  /// cannot take or it could never be searched for.
  bool get _reserved => isReservedLabelName(_name.text);

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });

    final name = _name.text.trim();
    final color = _toHex(_color);
    final existing = widget.existing;

    final reason = existing == null
        ? await widget.state.create(name: name, color: color)
        : await widget.state.update(existing.id, name: name, color: color);

    if (!mounted) return;
    if (reason == null) {
      closeOwnRoute(context);
      return;
    }
    setState(() {
      _busy = false;
      _error = reason;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selected = _color;

    return AlertDialog(
      title: Text(_isEditing ? 'Edit label' : 'New label'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _LabelNameNotice(),
            const SizedBox(height: SoliplexSpacing.s4),
            SoliplexInput(
              label: 'Name',
              controller: _name,
              autofocus: true,
              errorText: _reserved
                  ? '"$noLabelToken" is reserved for threads with no label'
                  : null,
              onSubmitted: _canSubmit ? (_) => _submit() : null,
            ),
            const SizedBox(height: SoliplexSpacing.s4),
            Text('Colour', style: theme.textTheme.labelMedium),
            const SizedBox(height: SoliplexSpacing.s2),
            Wrap(
              spacing: SoliplexSpacing.s2,
              runSpacing: SoliplexSpacing.s2,
              children: [
                for (var i = 0; i < _swatches.length; i++)
                  _Swatch(
                    name: _swatchNames[i],
                    color: _paintable(_swatches[i], theme.brightness),
                    selected: _isSwatch(selected, _swatches[i]),
                    onTap: () => setState(() => _color = _swatches[i]),
                  ),
              ],
            ),
            const SizedBox(height: SoliplexSpacing.s4),
            Align(
              alignment: Alignment.centerLeft,
              child: SoliplexChip.colored(
                label: Text(
                  _name.text.trim().isEmpty ? 'Preview' : _name.text.trim(),
                ),
                color: selected,
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: SoliplexSpacing.s2),
                child: Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        SoliplexButton.text(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        SoliplexButton.text(
          onPressed: _canSubmit ? _submit : null,
          isLoading: _busy,
          child: Text(_isEditing ? 'Save' : 'Create'),
        ),
      ],
    );
  }
}

/// One tappable colour in the editor's palette.
class _LabelNameNotice extends StatelessWidget {
  const _LabelNameNotice();

  @override
  Widget build(BuildContext context) {
    final colors = SoliplexTheme.of(context).colors;
    return Container(
      padding: const EdgeInsets.all(SoliplexSpacing.s3),
      decoration: BoxDecoration(
        color: colors.infoContainer,
        borderRadius: BorderRadius.circular(context.radii.md),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 16, color: colors.onInfoContainer),
          const SizedBox(width: SoliplexSpacing.s2),
          Expanded(
            child: Text(
              labelNameNotice,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: colors.onInfoContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.color,
    required this.name,
    required this.selected,
    required this.onTap,
  });

  /// What a screen reader calls it.
  final String name;

  /// The colour painted, for the current theme.
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final radius = BorderRadius.circular(context.radii.sm);
    // One choice of several, so a radio button: it reports whether it is
    // the chosen one, which a plain button can't.
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      label: name,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: color,
            borderRadius: radius,
            border: Border.all(
              color: selected
                  ? theme.colorScheme.onSurface
                  : theme.colorScheme.outlineVariant,
              width: selected ? 2 : 1,
            ),
          ),
        ),
      ),
    );
  }
}

/// Confirms deleting a label, warning when threads still carry it.
class _DeleteLabelDialog extends StatefulWidget {
  const _DeleteLabelDialog({required this.state, required this.label});

  final LabelsState state;
  final ThreadLabel label;

  @override
  State<_DeleteLabelDialog> createState() => _DeleteLabelDialogState();
}

class _DeleteLabelDialogState extends State<_DeleteLabelDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });

    final reason = await widget.state.delete(widget.label.id);

    if (!mounted) return;
    if (reason == null) {
      closeOwnRoute(context);
      return;
    }
    setState(() {
      _busy = false;
      _error = reason;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = widget.label.usageCount;

    return AlertDialog(
      title: const Text('Delete label'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            count == null || count == 0
                ? 'Delete "${widget.label.name}"?'
                : 'Delete "${widget.label.name}"? It is still on '
                    '${count == 1 ? '1 thread' : '$count threads'}.',
          ),
          const SizedBox(height: SoliplexSpacing.s2),
          Text(
            'The threads themselves are not deleted.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: SoliplexSpacing.s2),
              child: Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
        ],
      ),
      actions: [
        SoliplexButton.text(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        SoliplexButton.text(
          onPressed: _busy ? null : _submit,
          isLoading: _busy,
          intent: ButtonIntent.danger,
          child: const Text('Delete'),
        ),
      ],
    );
  }
}

/// A centered icon/title/detail block for the empty, error and
/// unsupported-server states.
class _LabelsMessage extends StatelessWidget {
  const _LabelsMessage({
    required this.icon,
    required this.title,
    required this.detail,
    this.onRetry,
    this.onCreate,
  });

  final IconData icon;
  final String title;
  final String detail;
  final Future<void> Function()? onRetry;
  final VoidCallback? onCreate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(SoliplexSpacing.s6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: SoliplexSpacing.s3),
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: SoliplexSpacing.s2),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: SoliplexSpacing.s4),
              SoliplexButton.outlined(
                onPressed: () => onRetry!(),
                child: const Text('Retry'),
              ),
            ],
            if (onCreate != null) ...[
              const SizedBox(height: SoliplexSpacing.s4),
              SoliplexButton.filled(
                onPressed: onCreate,
                icon: const Icon(Icons.add),
                child: const Text('New label'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
