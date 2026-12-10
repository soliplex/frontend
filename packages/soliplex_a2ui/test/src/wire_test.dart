import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_a2ui/soliplex_a2ui.dart';
import 'package:soliplex_a2ui/src/wire.dart' show replaceA2uiFences;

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

    test('reads a text whose lines end in CRLF', () {
      expect(
        a2uiPlacedSurfaceIds('Intro\r\n\r\n```a2ui\r\nui-1\r\n```\r\n'),
        ['ui-1'],
      );
    });

    test('ignores a fence still open and fences in other languages', () {
      const text = '```json\nui-1\n```\n\n```a2ui\nui-2\n';

      expect(a2uiPlacedSurfaceIds(text), isEmpty);
    });

    test('ignores a fence holding more than one line', () {
      expect(a2uiPlacedSurfaceIds('```a2ui\nui-1\nui-2\n```'), isEmpty);
    });

    test('ignores a fence whose info string says more than a2ui', () {
      expect(a2uiPlacedSurfaceIds('```a2ui form\nui-1\n```'), isEmpty);
    });

    test('reads a fence closed by a longer fence', () {
      expect(a2uiPlacedSurfaceIds('```a2ui\nui-1\n`````'), ['ui-1']);
    });

    test('ignores a fence quoted inside a longer one', () {
      const text = '````markdown\n```a2ui\nui-1\n```\n````\n\n'
          '```a2ui\nui-2\n```';

      expect(a2uiPlacedSurfaceIds(text), ['ui-2']);
    });

    test('ignores a fence inside a block left open to the end', () {
      expect(
        a2uiPlacedSurfaceIds('````markdown\n```a2ui\nui-1\n```\n'),
        isEmpty,
      );
    });

    test('reads a backtick run followed by a backtick as text, not a fence',
        () {
      const text = '``` `x` ```\n\n```a2ui\nui-1\n```';

      expect(a2uiPlacedSurfaceIds(text), ['ui-1']);
    });

    test('closes a fence only with a run of its own character', () {
      expect(a2uiPlacedSurfaceIds('~~~a2ui\nui-1\n```\n'), isEmpty);
    });

    test('reads a fence indented up to three spaces, and not four', () {
      expect(a2uiPlacedSurfaceIds('   ```a2ui\nui-1\n   ```'), ['ui-1']);
      expect(a2uiPlacedSurfaceIds('    ```a2ui\nui-1\n    ```'), isEmpty);
    });

    test('does not close a fence on a run followed by text', () {
      expect(a2uiPlacedSurfaceIds('```a2ui\nui-1\n``` x\n```'), isEmpty);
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

    test('keeps a fence it gives nothing for as it is written', () {
      const text = 'Before\n\n```a2ui\nui-1\n```\n\nAfter';

      expect(replaceA2uiFences(text, (_) => null), text);
    });

    test('keeps the rest of the text as it is, blank lines and all', () {
      const text = '\n```python\ndef a():\n    pass\n\n\ndef b():\n'
          '    pass\n```\n\n```a2ui\nui-1\n```\n';

      expect(
        replaceA2uiFences(text, (id) => '[$id]'),
        '\n```python\ndef a():\n    pass\n\n\ndef b():\n    pass\n```\n\n'
        '[ui-1]\n',
      );
    });
  });

  group('markA2uiPlacements', () {
    String placed(int index) => '[placed $index]';

    test('marks each fence that places a surface with its index', () {
      const text = 'A\n\n```a2ui\nui-1\n```\n\nB\n\n~~~A2UI\nui-1\n~~~\n';

      expect(
        markA2uiPlacements(text, placed: placed),
        'A\n\n[placed 0]\n\nB\n\n[placed 1]\n',
      );
    });

    test('leaves fences that place nothing as they are written', () {
      const text = '> ```a2ui\n> ui-1\n> ```\n\n```a2ui foo\nui-1\n```';

      expect(markA2uiPlacements(text, placed: placed), text);
    });

    test('marks an a2ui fence still open at the end when asked', () {
      const text = 'A\n\n```a2ui\nui-1\n```\n\n```a2ui\nui-';

      expect(
        markA2uiPlacements(text, placed: placed, open: '[open]'),
        'A\n\n[placed 0]\n\n[open]',
      );
      expect(
        markA2uiPlacements(text, placed: placed),
        'A\n\n[placed 0]\n\n```a2ui\nui-',
      );
    });

    test('indents each line of a mark as its fence is, to stay in a list', () {
      const text = '1. Pick:\n\n   ```a2ui\n   ui-1\n   ```\n2. Next\n\n'
          '- Fill in:\n\n  ```a2ui\n  ui-';

      expect(
        markA2uiPlacements(
          text,
          placed: (index) => '```m\n$index\n```',
          open: '```m\n```',
        ),
        '1. Pick:\n\n   ```m\n   0\n   ```\n2. Next\n\n'
        '- Fill in:\n\n  ```m\n  ```',
      );
    });

    test('leaves a fence of another language open at the end', () {
      const text = 'A\n\n```dart\nvoid';

      expect(markA2uiPlacements(text, placed: placed, open: '[open]'), text);
    });
  });
}
