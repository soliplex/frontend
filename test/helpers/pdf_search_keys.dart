import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_frontend/src/shared/pdf/pdf_viewer_pane.dart';

/// The text field of the viewer's search.
final pdfSearchField = find.descendant(
  of: find.byType(PdfViewerPane),
  matching: find.byType(EditableText),
);

/// Whether the viewer's search field holds focus.
bool pdfSearchFieldFocused(WidgetTester tester) =>
    tester.widget<EditableText>(pdfSearchField).focusNode.hasFocus;

/// Presses Cmd+F with no click first, and expects the viewer's search open
/// with its field focused.
Future<void> expectCmdFOpensSearch(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pumpAndSettle();

  expect(pdfSearchField, findsOneWidget);
  expect(pdfSearchFieldFocused(tester), isTrue);
}
