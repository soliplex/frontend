import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';

void main() {
  group('toolCallIdOf', () {
    test('reads the tool call id after the surface prefix', () {
      expect(toolCallIdOf('a2ui-surface-call_1'), 'call_1');
    });

    test('is null for an id without the prefix', () {
      expect(toolCallIdOf('activity-1'), isNull);
    });

    test('is null for the bare prefix', () {
      expect(toolCallIdOf('a2ui-surface-'), isNull);
    });
  });

  group('operationsOf', () {
    test('reads the list under a2ui_operations', () {
      final operations = [
        {'version': '1.0'},
      ];

      expect(operationsOf({a2uiOperationsField: operations}), same(operations));
    });

    test('is null when the key is missing', () {
      expect(operationsOf({}), isNull);
    });

    test('is null when the value is not a list', () {
      expect(operationsOf({a2uiOperationsField: 'nope'}), isNull);
    });
  });

  group('a2uiPlacedSurfaceIds', () {
    test('lists the surfaces a text places, in its order', () {
      const text = 'Intro\n\n```a2ui\nui-1\n```\n\nMiddle\n\n'
          '````a2ui\n  ui-2  \n````\n\nEnd';

      expect(a2uiPlacedSurfaceIds(text), ['ui-1', 'ui-2']);
    });

    test('reads tildes and any case of the language', () {
      expect(a2uiPlacedSurfaceIds('~~~A2UI\nui-3\n~~~'), ['ui-3']);
    });

    test('ignores a fence still open and fences in other languages', () {
      const text = '```json\nui-1\n```\n\n```a2ui\nui-2\n';

      expect(a2uiPlacedSurfaceIds(text), isEmpty);
    });

    test('ignores a fence holding more than one line', () {
      expect(a2uiPlacedSurfaceIds('```a2ui\nui-1\nui-2\n```'), isEmpty);
    });
  });

  group('replaceA2uiFences', () {
    test('replaces each fence with what it gives for the id', () {
      const text = 'Before\n\n```a2ui\nui-1\n```\n\nAfter';

      expect(
        replaceA2uiFences(text, (id) => '[$id]'),
        'Before\n\n[ui-1]\n\nAfter',
      );
    });

    test('closes up the lines a fence replaced by nothing leaves', () {
      const text = 'Before\n\n```a2ui\nui-1\n```\n\nAfter';

      expect(replaceA2uiFences(text, (_) => ''), 'Before\n\nAfter');
    });

    test('keeps a text without fences as it is', () {
      const text = 'Just text\n\n```dart\nx\n```';

      expect(replaceA2uiFences(text, (_) => 'x'), text);
    });
  });
}
