import 'package:flutter/material.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_design/soliplex_design.dart';

/// What the user did on an A2UI surface, shown where their message would
/// be: the action, and the values it sent.
///
/// The message itself is JSON for the agent to read, so it is not shown.
class A2uiActionChip extends StatelessWidget {
  const A2uiActionChip({required this.message, super.key});

  /// A message [isA2uiActionMessage] recognises.
  final TextMessage message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final action = a2uiUserActionOf(message);
    final values = _values(action?['context']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        SoliplexChip(
          icon: const Icon(Icons.touch_app_outlined),
          label: Text(_label(action)),
        ),
        if (values.isNotEmpty) ...[
          const SizedBox(height: SoliplexSpacing.s1),
          for (final (name, value) in values)
            Text(
              '$name: $value',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
            ),
        ],
      ],
    );
  }

  /// The surface's own words for the action when it gave some, else the
  /// action's name.
  static String _label(Map<String, dynamic>? action) {
    final userMessage = action?['userMessage'];
    if (userMessage is String && userMessage.trim().isNotEmpty) {
      return userMessage.trim();
    }
    final name = action?['name'];
    if (name is String && name.isNotEmpty) {
      return 'Sent: ${name.replaceAll('_', ' ')}';
    }
    return 'Sent from a form';
  }

  /// The submitted values worth a line each: those with a short form.
  static List<(String, String)> _values(Object? context) {
    if (context is! Map) return const [];
    return [
      for (final MapEntry(:key, :value) in context.entries)
        if (value is String || value is num || value is bool)
          ('$key', '$value'),
    ];
  }
}
