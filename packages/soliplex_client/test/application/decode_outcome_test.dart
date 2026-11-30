import 'package:soliplex_client/soliplex_client.dart';
import 'package:test/test.dart';

void main() {
  group('decodeMapSafely', () {
    test('returns DecodedEvent with the decoded event and original Map', () {
      final raw = <String, dynamic>{
        'type': 'TEXT_MESSAGE_START',
        'messageId': 'msg-1',
        'role': 'user',
      };

      final outcome = decodeMapSafely(raw);

      expect(outcome, isA<DecodedEvent>());
      final decoded = outcome as DecodedEvent;
      expect(decoded.event, isA<TextMessageStartEvent>());
      expect(
        identical(decoded.rawJson, raw),
        isTrue,
        reason: 'rawJson should be the same Map passed in',
      );
    });

    test('returns DecodeFailed when the decoder throws', () {
      // Unknown event type — the decoder throws on EventType.fromString.
      final raw = <String, dynamic>{'type': 'NOT_A_REAL_EVENT_TYPE'};

      final outcome = decodeMapSafely(raw);

      expect(outcome, isA<DecodeFailed>());
      final failed = outcome as DecodeFailed;
      expect(failed.error, isNotNull);
      expect(failed.rawData, equals(raw));
      // The stack trace is the source of every drop-tile breadcrumb
      // downstream: orchestrator, replay, and the logger calls all
      // forward `failed.stackTrace`. If `decodeMapSafely` stops
      // capturing it, every Sentry breadcrumb on this path loses its
      // throw site.
      expect(failed.stackTrace, isNotNull);
    });

    // The five pydantic-ai sent to a client below AG-UI 0.1.11, and a backend
    // stored.
    test('sets aside an event type AG-UI 1.0 retired, without a drop tile', () {
      for (final type in [
        'THINKING_START',
        'THINKING_END',
        'THINKING_TEXT_MESSAGE_START',
        'THINKING_TEXT_MESSAGE_CONTENT',
        'THINKING_TEXT_MESSAGE_END',
      ]) {
        final outcome = decodeMapSafely(<String, dynamic>{
          'type': type,
          'messageId': 'm1',
          'delta': 'x',
        });

        expect(outcome, isA<RetiredEvent>(), reason: type);
      }
    });

    // No AG-UI protocol version defines it, so no backend stored it.
    test('fails THINKING_CONTENT, which AG-UI never defined', () {
      expect(
        decodeMapSafely(<String, dynamic>{'type': 'THINKING_CONTENT'}),
        isA<DecodeFailed>(),
      );
    });

    // A snapshot whose content is not an object has nowhere to go in an
    // activity record. AG-UI 1.0 requires an object, so it fails here and
    // becomes a drop tile, the one trace that the event arrived.
    test('fails an activity snapshot whose content is not an object', () {
      final raw = <String, dynamic>{
        'type': 'ACTIVITY_SNAPSHOT',
        'messageId': 'rag:call_1',
        'activityType': 'skill_tool_call',
        'content': 'not-a-map',
      };

      expect(decodeMapSafely(raw), isA<DecodeFailed>());
    });

    // The AG-UI schema allows an empty `message`, and the backend sends one
    // for an error whose text is empty (`str(TimeoutError())`).
    test('decodes a RUN_ERROR whose message is empty', () {
      final raw = <String, dynamic>{
        'type': 'RUN_ERROR',
        'message': '',
        'timestamp': 1767747600000,
      };

      final outcome = decodeMapSafely(raw);

      expect(
        outcome,
        isA<DecodedEvent>()
            .having((d) => d.rawJson, 'rawJson', same(raw))
            .having(
              (d) => d.event,
              'event',
              isA<RunErrorEvent>()
                  .having((e) => e.message, 'message', '')
                  .having((e) => e.timestamp, 'timestamp', 1767747600000),
            ),
      );
    });
  });

  test('EventDecoder rejects unknown event types', () {
    // Build-time guard against a future ag_ui release that introduces a
    // fallback variant (e.g., decoding unknown types into `RawEvent` /
    // `CustomEvent`). The drop-tile carrier relies on the throw — if
    // ag_ui starts succeeding on unknown types instead, our boundary
    // silently flips from "drop tile" to "pass-through unknown event"
    // and `decodeMapSafely` stops emitting `DecodeFailed` for them.
    expect(
      () => const EventDecoder().decodeJson({'type': 'NOT_A_REAL_EVENT_TYPE'}),
      throwsA(isNotNull),
    );
  });
}
