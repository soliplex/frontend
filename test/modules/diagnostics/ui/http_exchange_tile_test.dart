import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_agent/soliplex_agent.dart';
import 'package:soliplex_frontend/src/modules/diagnostics/models/http_event_group.dart';
import 'package:soliplex_frontend/src/modules/diagnostics/ui/http_exchange_tile.dart';
import 'package:soliplex_frontend/src/shared/content/json_viewer.dart';
import 'package:soliplex_frontend/src/shared/json_tree_view.dart';

import '../../../helpers/http_event_factories.dart';

Widget _wrap(Widget child) => MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

void main() {
  group('HttpExchangeTile', () {
    testWidgets('collapsed by default; expands on tap', (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        request: createRequestEvent(method: 'GET'),
        response: createResponseEvent(),
      );

      await tester.pumpWidget(_wrap(HttpExchangeTile(group: group)));

      expect(find.text('Summary'), findsNothing);
      await tester.tap(find.text('GET'));
      await tester.pumpAndSettle();

      expect(find.text('Summary'), findsOneWidget);
      expect(find.text('Request'), findsOneWidget);
      expect(find.text('Response'), findsOneWidget);
    });

    testWidgets('initiallyExpanded shows detail without a tap', (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        request: createRequestEvent(),
        response: createResponseEvent(),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.text('Summary'), findsOneWidget);
    });

    testWidgets('a JSON body shows Tree / Source and one Copy Body',
        (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        request: createRequestEvent(),
        response: createResponseEvent(body: '{"hello":"world"}'),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.byType(JsonViewer), findsOneWidget);
      expect(find.text('Tree'), findsOneWidget);
      expect(find.text('Source'), findsOneWidget);
      expect(find.byTooltip('Copy Body'), findsOneWidget);
      expect(find.byType(JsonTreeView), findsOneWidget);
    });

    testWidgets('an already-decoded request body shows Tree / Source',
        (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        request: createRequestEvent(
          method: 'POST',
          body: const {'hello': 'world'},
        ),
        response: createResponseEvent(),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.byType(JsonViewer), findsOneWidget);
      expect(find.text('Tree'), findsOneWidget);
      expect(find.byTooltip('Copy Body'), findsOneWidget);
    });

    testWidgets('shows a Copy as curl action', (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        request: createRequestEvent(method: 'POST'),
        response: createResponseEvent(),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.text('Copy as curl'), findsOneWidget);
    });

    testWidgets('renders an error response distinctly', (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        request: createRequestEvent(method: 'POST'),
        error: createErrorEvent(),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.text('Connection failed'), findsOneWidget);
    });

    testWidgets('a non-JSON body keeps its Body heading and plain text',
        (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        request: createRequestEvent(),
        response: createResponseEvent(body: 'not json at all'),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.text('Body'), findsOneWidget);
      expect(find.byTooltip('Copy Body'), findsOneWidget);
      expect(find.text('not json at all'), findsOneWidget);
      expect(find.byType(JsonViewer), findsNothing);
      expect(find.text('Tree'), findsNothing);
    });

    testWidgets('stream response offers Conversation/Events/Raw views',
        (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        streamStart: createStreamStartEvent(),
        streamEnd: createStreamEndEvent(
          body: 'event: message\ndata: {"role":"assistant"}\n\n',
        ),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      // Summary records the stream flag, and the response hosts the toggle.
      expect(find.text('Conversation'), findsOneWidget);
      expect(find.text('Events'), findsOneWidget);
    });

    testWidgets('a stream that is not SSE shows its headers and body',
        (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        streamStart: createStreamStartEvent(method: 'GET', headers: const {}),
        streamEnd: createStreamEndEvent(
          bytesReceived: 2048,
          statusCode: 200,
          headers: const {'content-type': 'application/pdf'},
          body: '<binary body: 2048 bytes>',
        ),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.text('application/pdf'), findsOneWidget);
      expect(find.textContaining('<binary body: 2048 bytes>'), findsWidgets);
      expect(find.text('Conversation'), findsNothing);
    });

    testWidgets('a stream that is not SSE wears a request badge',
        (tester) async {
      Future<Color?> badgeColor(HttpEventGroup group, String label) async {
        await tester.pumpWidget(
          _wrap(HttpExchangeTile(group: group, tabular: true)),
        );
        final box = tester.widget<Container>(
          find
              .ancestor(of: find.text(label), matching: find.byType(Container))
              .first,
        );
        return (box.decoration! as BoxDecoration).color;
      }

      final request = await badgeColor(
        HttpEventGroup(requestId: 'req-1', request: createRequestEvent()),
        'GET',
      );
      final stream = await badgeColor(
        HttpEventGroup(
          requestId: 'req-2',
          streamStart: createStreamStartEvent(method: 'GET', headers: const {}),
        ),
        'GET',
      );
      final sse = await badgeColor(
        HttpEventGroup(
            requestId: 'req-3', streamStart: createStreamStartEvent()),
        'SSE',
      );

      expect(stream, request);
      expect(sse, isNot(request));
    });

    testWidgets('refused stream shows its status, headers and error body',
        (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        streamStart: createStreamStartEvent(),
        streamEnd: createStreamEndEvent(
          bytesReceived: 27,
          statusCode: 403,
          reasonPhrase: 'Forbidden',
          headers: const {'content-type': 'application/json'},
          body: '{"detail": "Not permitted"}',
        ),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.text('403 Forbidden'), findsOneWidget);
      expect(find.text('application/json'), findsOneWidget);
      expect(find.textContaining('Not permitted'), findsWidgets);
      expect(find.text('Conversation'), findsNothing);
    });

    testWidgets('refused stream whose body failed shows that failure',
        (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        streamStart: createStreamStartEvent(),
        streamEnd: createStreamEndEvent(
          bytesReceived: 12,
          statusCode: 403,
          body: '<html><body>',
          error: const NetworkException(message: 'Connection reset'),
        ),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.text('Connection reset'), findsOneWidget);
      expect(find.textContaining('<html><body>'), findsWidgets);
    });

    testWidgets('a cancelled SSE stream shows its events and the reason',
        (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        streamStart: createStreamStartEvent(),
        streamEnd: createStreamEndEvent(
          body: 'event: message\ndata: {"role":"assistant"}\n\n',
          error: const CancelledException(reason: 'Run stopped'),
        ),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.text('Conversation'), findsOneWidget);
      expect(find.textContaining('Run stopped'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsNothing);
    });

    testWidgets('a run cancelled before any event says nothing arrived',
        (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        streamStart: createStreamStartEvent(),
        streamEnd: createStreamEndEvent(
          bytesReceived: 0,
          error: const CancelledException(reason: 'Run stopped'),
        ),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.text('Cancelled before any content arrived'), findsOneWidget);
      expect(find.textContaining('completed'), findsNothing);
    });

    testWidgets('a cancelled request shows the reason, not an error',
        (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        request: createRequestEvent(),
        error: createErrorEvent(
          exception: const CancelledException(reason: 'Viewer closed'),
        ),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.textContaining('Viewer closed'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsNothing);
    });

    testWidgets('a download that passed its deadline shows as an error',
        (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        streamStart: createStreamStartEvent(method: 'GET', headers: const {}),
        streamEnd: createStreamEndEvent(
          statusCode: 200,
          error: const CancelledException(reason: downloadDeadlineReason),
        ),
      );

      await tester.pumpWidget(
        _wrap(HttpExchangeTile(group: group, initiallyExpanded: true)),
      );

      expect(find.text(downloadDeadlineReason), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
    });

    testWidgets('tabular header renders the endpoint path', (tester) async {
      final group = HttpEventGroup(
        requestId: 'req-1',
        request: createRequestEvent(
          uri: Uri.parse('http://localhost/api/v1/rooms'),
        ),
        response: createResponseEvent(),
      );

      await tester
          .pumpWidget(_wrap(HttpExchangeTile(group: group, tabular: true)));

      expect(find.text('/api/v1/rooms'), findsOneWidget);
    });
  });
}
