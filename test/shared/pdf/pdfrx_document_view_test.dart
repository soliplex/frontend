import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdfrx_document_view.dart';

void main() {
  group('nextMatchIndex', () {
    test('starts at the first match when none is chosen', () {
      expect(nextMatchIndex(null, 3), 0);
    });

    test('steps to the next match', () {
      expect(nextMatchIndex(0, 3), 1);
    });

    test('wraps from the last match to the first', () {
      expect(nextMatchIndex(2, 3), 0);
    });
  });

  group('previousMatchIndex', () {
    test('starts at the last match when none is chosen', () {
      expect(previousMatchIndex(null, 3), 2);
    });

    test('steps to the previous match', () {
      expect(previousMatchIndex(2, 3), 1);
    });

    test('wraps from the first match to the last', () {
      expect(previousMatchIndex(0, 3), 2);
    });
  });
}
