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
}
