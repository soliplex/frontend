import 'dart:typed_data';

import 'package:meta/meta.dart';

/// One element of a user message's ordered content.
///
/// Carried by [TextMessage.parts] on a user message whose ordered payload
/// carries an attachment. One list serves both the optimistic echo and the
/// AG-UI wire mapping, so what the sender sees and what the model receives
/// cannot drift.
@immutable
sealed class MessagePart {
  /// Creates a message part.
  const MessagePart();
}

/// A run of text within a message's ordered content.
@immutable
final class TextPart extends MessagePart {
  /// Creates a text part carrying [text].
  const TextPart(this.text);

  /// The text payload.
  final String text;
}

/// A part that occupies an attachment's place in a message, whether or not its
/// content can still be produced.
///
/// Carries [number] because an attachment is the only kind of part a reader
/// refers to by name — "what does the sign in image 7 say" — and text is not.
@immutable
sealed class AttachmentPart extends MessagePart {
  /// Creates an attachment part numbered [number].
  const AttachmentPart({required this.number});

  /// What this attachment is called, for as long as the thread lasts.
  ///
  /// Assigned once, when the message carrying it is first sent, and carried
  /// from then on rather than derived — a number worked out afresh from a
  /// message's present shape changes when that shape does, and an answer given
  /// three turns ago still names the number it was told.
  ///
  /// Null for an attachment that was never numbered: one from a payload that
  /// carries no number, or one written by another client. It is shown without a
  /// number and sent without a name, because it has none the model would
  /// recognise.
  final int? number;

  /// This attachment under a different name.
  ///
  /// Declared here so that every attachment can be named: a subtype that could
  /// not would be passed over by [MessagePartsText.numberedFrom] and reach the
  /// model unnamed. Requiring it makes that a compile error instead.
  AttachmentPart withNumber(int number);
}

/// An image within a message's ordered content.
@immutable
final class ImagePart extends AttachmentPart {
  /// Creates an image part from raw [bytes] of type [mimeType].
  const ImagePart({
    required this.bytes,
    required this.mimeType,
    super.number,
  });

  /// The encoded image file bytes — not decoded pixels.
  final Uint8List bytes;

  /// The MIME type of [bytes], e.g. `image/png`.
  final String mimeType;

  @override
  ImagePart withNumber(int number) =>
      ImagePart(bytes: bytes, mimeType: mimeType, number: number);
}

/// Why an attachment a message was sent with cannot be shown again.
enum MissingAttachmentReason {
  /// The payload could not be read — an element this protocol version cannot
  /// describe, invalid base64, or a valid encoding of nothing.
  undecodable,

  /// A kind of content this domain has no part for: audio, video, or a
  /// document.
  unsupportedType,

  /// Held somewhere else rather than sent inline: a URL this client does not
  /// fetch, or a file stored with the model provider.
  remoteSource,
}

/// An attachment that was part of a message but whose content cannot be
/// reconstructed, holding its place in the ordered content.
///
/// Kept as a part rather than dropped so a message reports what it was sent
/// with. Silently removing it would leave a bubble that reads as complete
/// while the model was given something else — the stronger false claim of the
/// two. [mimeType] is the type the sender declared, when the payload named one
/// at all.
@immutable
final class MissingAttachmentPart extends AttachmentPart {
  /// Creates a placeholder for an attachment that cannot be reconstructed.
  const MissingAttachmentPart({
    required this.reason,
    this.mimeType,
    super.number,
  });

  /// Why the attachment cannot be shown.
  final MissingAttachmentReason reason;

  /// The MIME type the sender declared, or null when the payload named none.
  final String? mimeType;

  @override
  MissingAttachmentPart withNumber(int number) =>
      MissingAttachmentPart(reason: reason, mimeType: mimeType, number: number);
}

/// What an ordered part list carries: its text, and whether it holds anything
/// beyond text.
extension MessagePartsText on List<MessagePart> {
  /// Every [TextPart]'s text, concatenated in order, with no separator.
  ///
  /// Lossy by nature: an image carries no text and is dropped, so anything
  /// that stores or displays this alone keeps the words and loses the images.
  String get plainText => whereType<TextPart>().map((part) => part.text).join();

  /// Whether any part carries something other than text — an image, or an
  /// attachment that could not be reconstructed.
  ///
  /// This is what makes an ordered list worth keeping: a list of text alone
  /// says no more than [plainText] does, and travels the wire as a bare
  /// string.
  bool get hasAttachment => any((part) => part is AttachmentPart);

  /// The highest number any attachment here has been given, or null when none
  /// carries one.
  int? get highestAttachmentNumber {
    int? highest;
    for (final part in whereType<AttachmentPart>()) {
      final number = part.number;
      if (number != null && (highest == null || number > highest)) {
        highest = number;
      }
    }
    return highest;
  }

  /// These parts with every unnamed attachment named, counting up from
  /// [firstNumber].
  ///
  /// Numbers are handed out here, once, and travel with the parts from then on.
  /// Anything already numbered keeps the number it has: it is what the model
  /// was told, and a reply may already refer to it.
  List<MessagePart> numberedFrom(int firstNumber) {
    var next = firstNumber;
    return [
      for (final part in this)
        if (part is AttachmentPart && part.number == null)
          part.withNumber(next++)
        else
          part,
    ];
  }
}

/// User type for messages.
enum ChatUser {
  /// Human user.
  user,

  /// AI assistant.
  assistant,

  /// System-generated message.
  system,
}

/// A chat message in a conversation.
@immutable
sealed class ChatMessage {
  /// Creates a chat message with the given properties.
  const ChatMessage({
    required this.id,
    required this.user,
    required this.createdAt,
    this.runId,
  });

  /// Unique identifier for this message.
  final String id;

  /// The user who sent this message.
  final ChatUser user;

  /// When this message was created. Backend-driven messages carry the backend's
  /// time: replayed or terminal text, run finished/errored and drop tiles use
  /// `event.timestamp`, falling back, when it carries none or one no date can
  /// hold, to the time of the run's last event that carried a usable one (on
  /// replay, to the run's `created` before any did), and a reply cut off by a
  /// cancel keeps its last received backend event time.
  /// Locally executed tool results take the same fallback time of the run that
  /// waited on them. Client-only artifacts carry the client clock at creation,
  /// since they have no backend counterpart — the user-cancelled tile (the
  /// cancel instant), the loading placeholder, and the in-flight streaming
  /// tile. Null when no authoritative time is known yet — e.g. the optimistic
  /// user echo before its run starts, which takes the run's `RUN_STARTED`
  /// time, or on replay the run's `created` when there is none.
  final DateTime? createdAt;

  /// The run this message belongs to, or null when no run does.
  ///
  /// Null for a message minted outside a run — the optimistic user echo until
  /// `RUN_STARTED` names the run it starts, and a dropped event caught before
  /// any run is in flight — and for one restored from a thread stored before
  /// this field existed.
  final String? runId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatMessage &&
          runtimeType == other.runtimeType &&
          id == other.id;

  @override
  int get hashCode => Object.hash(runtimeType, id);
}

/// How a run ended, or what became of its reply, as its [NoResponseTile] says.
enum TerminalReason {
  /// Run completed normally (`RunFinishedEvent`).
  finished,

  /// Run failed (`RunErrorEvent`).
  failed,

  /// Run was cancelled (`cancelRun`).
  cancelled,

  /// Run finished, and a newer message was sent without its reply.
  leftOut,
}

/// A text message.
@immutable
class TextMessage extends ChatMessage {
  /// Creates a text message with all properties.
  const TextMessage({
    required super.id,
    required super.user,
    required super.createdAt,
    required this.text,
    super.runId,
    this.thinkingText = '',
    this.parts,
    this.namedByToolCall = false,
    this.name,
  });

  /// Creates a text message with the given ID. [createdAt] is the
  /// backend-sourced time, or null when none is known yet (e.g. the live
  /// optimistic echo). The model never substitutes a client `now()`.
  factory TextMessage.create({
    required String id,
    required ChatUser user,
    required String text,
    DateTime? createdAt,
    String thinkingText = '',
    String? runId,
    String? name,
  }) {
    return TextMessage(
      id: id,
      user: user,
      text: text,
      thinkingText: thinkingText,
      createdAt: createdAt,
      runId: runId,
      name: name,
    );
  }

  /// Creates a user message for an ordered [parts] payload, deriving [text]
  /// from the parts so a caller of this factory cannot let the two disagree.
  /// When it keeps [parts], it holds an unmodifiable copy, so a caller that
  /// kept its own list cannot mutate it afterwards and leave [text] describing
  /// different content.
  ///
  /// Keeps [parts] only when they carry an attachment. Text alone travels the
  /// wire as a bare string, which a reload reads back without parts, so a
  /// message built from text alone keeps none either and reads the same
  /// before and after one.
  ///
  /// Parts are honoured only for a user message, so the role is fixed.
  ///
  /// Throws [ArgumentError] when [parts] carries neither an attachment nor any
  /// text. Such a payload reaches the wire as empty content, which makes the
  /// backend discard the turn without reporting an error — a throw here is
  /// the only way the caller learns the message went nowhere.
  ///
  /// A [MissingAttachmentPart] satisfies the requirement even though it has no
  /// wire form: it is the whole reason a message rebuilt from history still has
  /// something to render. Such a message is still re-sent on the next run, and
  /// a parts list of placeholders alone contributes nothing — so it reaches the
  /// backend as empty content, and that turn is discarded there.
  factory TextMessage.fromParts({
    required String id,
    required List<MessagePart> parts,
    DateTime? createdAt,
    String? runId,
    String? name,
  }) {
    if (parts.plainText.isEmpty && !parts.hasAttachment) {
      throw ArgumentError.value(
        parts,
        'parts',
        'must carry an attachment or some text',
      );
    }
    return TextMessage(
      id: id,
      user: ChatUser.user,
      text: parts.plainText,
      createdAt: createdAt,
      runId: runId,
      parts: parts.hasAttachment ? List.unmodifiable(parts) : null,
      name: name,
    );
  }

  /// The message text content.
  final String text;

  /// Ordered content parts of a user message. [TextMessage.fromParts] sets
  /// them only when they carry an attachment, and [TextMessage.create] never
  /// does. An attachment may be a placeholder for one that could not be
  /// rebuilt, so test for an image with
  /// `parts?.whereType<ImagePart>().isNotEmpty`. Only honoured for user
  /// messages, ignored elsewhere.
  ///
  /// When set, [text] must hold the flattened text of these parts. The mapper
  /// falls back to [text] for any parts list it cannot send as multimodal, and
  /// the timeline and copy button read [text] directly, so a [text] that
  /// disagrees silently changes what the user copies or the model receives.
  final List<MessagePart>? parts;

  /// The thinking/reasoning text if available.
  final String thinkingText;

  /// Whether a tool call named this message as its parent.
  ///
  /// Set by `processEvent` when a `ToolCallStartEvent` carrying this id in
  /// `parentMessageId` arrives after the message commits, as pydantic-ai emits
  /// it; one arriving before is reported and not applied. A response that
  /// begins with a tool call has no text message of its own, so the stream
  /// opens and immediately closes an empty one purely to make that id real;
  /// this is what tells such a message from a reply that genuinely carried no
  /// text, which is an anomaly worth showing.
  final bool namedByToolCall;

  /// The AG-UI `name` of a user message: which participant wrote it, when
  /// that is not the person typing. Sent with the message and read back on
  /// replay, so a message a client recognises by name, such as an A2UI action
  /// (see `isA2uiActionMessage`), is recognised on both paths. Null for an
  /// ordinary message, and ignored for any but a user message.
  final String? name;

  /// Whether this message has thinking text.
  bool get hasThinkingText => thinkingText.isNotEmpty;

  /// Creates a copy with modified properties.
  TextMessage copyWith({
    String? id,
    ChatUser? user,
    DateTime? createdAt,
    String? text,
    String? thinkingText,
    String? runId,
    bool? namedByToolCall,
  }) {
    return TextMessage(
      id: id ?? this.id,
      user: user ?? this.user,
      createdAt: createdAt ?? this.createdAt,
      text: text ?? this.text,
      thinkingText: thinkingText ?? this.thinkingText,
      runId: runId ?? this.runId,
      parts: parts,
      namedByToolCall: namedByToolCall ?? this.namedByToolCall,
      name: name,
    );
  }

  @override
  String toString() => 'TextMessage(id: $id, user: $user)';
}

/// Single source of truth for the id of a run's parked outcome. It doubles as
/// the key of a band that collected while no message had spoken, so parking,
/// band keying on both paths, and placement all have to derive it here for the
/// three to agree about the same run.
String noResponseMessageId(String runId) => '$_noResponseIdPrefix$runId';

const _noResponseIdPrefix = 'no-response-';

/// Synthesized assistant tile shown when a run reached a terminal state
/// without producing a `TextMessageStart`/`Content`/`End` reply, or with work
/// no reply spoke for, and, for a run that failed, was cancelled or was left
/// out of the conversation, beside the reply it did produce.
///
/// Carries the run's buffered thinking (if any) and the [reason] the run
/// ended so the UI can render the matching muted notice. Frontend-only —
/// never sent: a run sends `Conversation.transcript`, which holds no display
/// tiles.
///
/// Construct via the named factories ([NoResponseTile.failed],
/// [NoResponseTile.cancelled], [NoResponseTile.finished],
/// [NoResponseTile.leftOut]); the link between
/// `reason` and `errorDetail` is enforced at the type level, and so is the
/// link between the run and the tile's [id], which is derived from it.
@immutable
class NoResponseTile extends ChatMessage {
  /// Run failed (`RunErrorEvent`). [errorDetail] is the backend message so
  /// the tile renders "Run failed: <detail>" rather than the generic copy.
  factory NoResponseTile.failed({
    required String runId,
    required String thinkingText,
    required String errorDetail,
    DateTime? createdAt,
  }) =>
      NoResponseTile._(
        id: noResponseMessageId(runId),
        createdAt: createdAt,
        runId: runId,
        thinkingText: thinkingText,
        reason: TerminalReason.failed,
        errorDetail: errorDetail,
      );

  /// Run was cancelled (`cancelRun`).
  factory NoResponseTile.cancelled({
    required String runId,
    required String thinkingText,
    DateTime? createdAt,
  }) =>
      NoResponseTile._(
        id: noResponseMessageId(runId),
        createdAt: createdAt,
        runId: runId,
        thinkingText: thinkingText,
        reason: TerminalReason.cancelled,
        errorDetail: null,
      );

  /// Run completed normally (`RunFinishedEvent`).
  factory NoResponseTile.finished({
    required String runId,
    required String thinkingText,
    DateTime? createdAt,
  }) =>
      NoResponseTile._(
        id: noResponseMessageId(runId),
        createdAt: createdAt,
        runId: runId,
        thinkingText: thinkingText,
        reason: TerminalReason.finished,
        errorDetail: null,
      );

  /// Run finished, and a newer message was sent without its reply, so the
  /// model does not have it.
  factory NoResponseTile.leftOut({
    required String runId,
    required String thinkingText,
    DateTime? createdAt,
  }) =>
      NoResponseTile._(
        id: noResponseMessageId(runId),
        createdAt: createdAt,
        runId: runId,
        thinkingText: thinkingText,
        reason: TerminalReason.leftOut,
        errorDetail: null,
      );

  const NoResponseTile._({
    required super.id,
    required super.createdAt,
    required String super.runId,
    required this.thinkingText,
    required this.reason,
    required this.errorDetail,
  }) : super(user: ChatUser.assistant);

  /// The run whose ending this tile records.
  @override
  String get runId => super.runId!;

  /// Buffered thinking captured before the run terminated. May be empty.
  final String thinkingText;

  /// The terminal disposition of the run.
  final TerminalReason reason;

  /// Backend error message for `TerminalReason.failed`. Always null for every
  /// other reason — the named factories enforce this.
  final String? errorDetail;

  /// Whether this tile has thinking text to display.
  bool get hasThinkingText => thinkingText.isNotEmpty;

  @override
  String toString() => 'NoResponseTile(id: $id, reason: $reason)';
}

/// An error message.
@immutable
class ErrorMessage extends ChatMessage {
  /// Creates an error message with all properties.
  const ErrorMessage({
    required super.id,
    required super.createdAt,
    required this.errorText,
    super.runId,
  }) : super(user: ChatUser.system);

  /// Creates an error message with the given ID. [createdAt] is the
  /// backend-sourced time (the error event's timestamp or the run's
  /// `created`), or null when none is known yet.
  factory ErrorMessage.create({
    required String id,
    required String message,
    DateTime? createdAt,
    String? runId,
  }) {
    return ErrorMessage(
      id: id,
      errorText: message,
      createdAt: createdAt,
      runId: runId,
    );
  }

  /// The error message text.
  final String errorText;

  @override
  String toString() => 'ErrorMessage(id: $id, error: $errorText)';
}

/// A tool call message.
@immutable
class ToolCallMessage extends ChatMessage {
  /// Creates a tool call message with all properties.
  const ToolCallMessage({
    required super.id,
    required super.createdAt,
    required this.toolCalls,
    super.runId,
  }) : super(user: ChatUser.assistant);

  /// Creates a tool call message with the given ID, stamped with the client
  /// clock at creation (created client-side; no backend time).
  factory ToolCallMessage.create({
    required String id,
    required List<ToolCallInfo> toolCalls,
    String? runId,
  }) {
    return ToolCallMessage(
      id: id,
      toolCalls: toolCalls,
      createdAt: DateTime.timestamp(),
      runId: runId,
    );
  }

  /// Creates a [ToolCallMessage] from a list of executed tool calls.
  ///
  /// Shows client-side tool results in the timeline; the results sent with
  /// the continuation run go to `Conversation.transcript`. The [toolCalls]
  /// should have `status: completed` or `status: failed` with results
  /// populated.
  ///
  /// [runId] is the run that waited on the tools, and names the message, so
  /// live and reload give it the same id. One per run: a run waits once, on
  /// every call it made.
  /// [createdAt] is that run's `RunFold.undatedRowTime`: a locally executed
  /// result has no backend time of its own, so it takes the time of the run
  /// that waited on it, which reload can rebuild.
  factory ToolCallMessage.fromExecuted({
    required String runId,
    required List<ToolCallInfo> toolCalls,
    required DateTime? createdAt,
  }) {
    assert(
      toolCalls.every(
        (tc) =>
            tc.status == ToolCallStatus.completed ||
            tc.status == ToolCallStatus.failed,
      ),
      'All tool calls must have terminal status (completed or failed)',
    );
    return ToolCallMessage(
      id: 'tool-result-$runId',
      toolCalls: toolCalls,
      createdAt: createdAt,
      runId: runId,
    );
  }

  /// List of tool calls in this message.
  final List<ToolCallInfo> toolCalls;

  @override
  String toString() => 'ToolCallMessage(id: $id, calls: ${toolCalls.length})';
}

/// A generated UI message.
@immutable
class GenUiMessage extends ChatMessage {
  /// Creates a genUI message with all properties.
  const GenUiMessage({
    required super.id,
    required super.createdAt,
    required this.widgetName,
    required this.data,
    super.runId,
  }) : super(user: ChatUser.assistant);

  /// Creates a genUI message with the given ID, stamped with the client clock
  /// at creation (created client-side; no backend time).
  factory GenUiMessage.create({
    required String id,
    required String widgetName,
    required Map<String, dynamic> data,
    String? runId,
  }) {
    return GenUiMessage(
      id: id,
      widgetName: widgetName,
      data: data,
      createdAt: DateTime.timestamp(),
      runId: runId,
    );
  }

  /// Name of the widget to render.
  final String widgetName;

  /// Data for the widget.
  final Map<String, dynamic> data;

  @override
  String toString() => 'GenUiMessage(id: $id, widget: $widgetName)';
}

/// A loading indicator message.
@immutable
class LoadingMessage extends ChatMessage {
  /// Creates a loading message with all properties.
  const LoadingMessage({
    required super.id,
    required super.createdAt,
    super.runId,
  }) : super(user: ChatUser.assistant);

  /// Creates a loading message with the given ID, stamped with the client clock
  /// at creation (a transient client-side placeholder with no backend time).
  factory LoadingMessage.create({required String id, String? runId}) {
    return LoadingMessage(
      id: id,
      createdAt: DateTime.timestamp(),
      runId: runId,
    );
  }

  @override
  String toString() => 'LoadingMessage(id: $id)';
}

/// Where a dropped event was caught.
enum DropSource {
  /// The decoder rejected the payload — malformed JSON, a non-object
  /// scalar, an unknown event type, or a schema mismatch on a known type.
  decode,

  /// The per-event-loop wrapper caught a throw from `processEvent` itself.
  eventProcessing,
}

/// An event the client received but couldn't decode or process, surfaced as
/// a tile in the timeline so the user sees something happened and devs can
/// inspect the raw payload.
///
/// Minted by `RunFold.apply`, which both the live and the replay path fold
/// events through, for an event `decodeMapSafely` could not decode or
/// `processEvent` threw on, and by replay for a run that could not be
/// fetched. Citation extraction and tracker projection log only without
/// minting a tile — failures there don't lose user-facing content. Never
/// sent: a run sends `Conversation.transcript`, which holds no display tiles.
@immutable
class DroppedEventMessage extends ChatMessage {
  /// Creates a dropped-event message with all properties.
  const DroppedEventMessage({
    required super.id,
    required super.createdAt,
    required this.source,
    required this.reason,
    super.runId,
    this.rawPayload,
  }) : super(user: ChatUser.system);

  /// Creates a dropped-event message with the given id. [createdAt] is the
  /// run's `RunFold.undatedRowTime` — the latest event that carried a time,
  /// the dropped one included when it could be decoded, or on replay the
  /// run's `created` before any did — or
  /// the run's `created` for a run that could not be fetched; the model never
  /// substitutes a client `now()`.
  factory DroppedEventMessage.create({
    required String id,
    required DropSource source,
    required String reason,
    String? runId,
    Object? rawPayload,
    DateTime? createdAt,
  }) {
    return DroppedEventMessage(
      id: id,
      source: source,
      reason: reason,
      runId: runId,
      rawPayload: rawPayload,
      createdAt: createdAt,
    );
  }

  /// Where the drop was caught.
  final DropSource source;

  /// Short human-readable reason. Shown as the collapsed-state subtitle.
  final String reason;

  /// Original payload for inspection. Shape mirrors `DecodeFailed.rawData`:
  /// `Map` for per-event decoder failures, `String` for top-level JSON
  /// parse failures, or any non-Map JSON value (list/scalar). Null when
  /// the surrounding boundary couldn't carry the payload at all; the
  /// tile renders "(payload unavailable)" in that case.
  final Object? rawPayload;

  @override
  String toString() =>
      'DroppedEventMessage(id: $id, source: $source, reason: $reason)';
}

/// Status of a tool call.
enum ToolCallStatus {
  /// Tool call is still receiving argument chunks via ToolCallArgs deltas.
  streaming,

  /// Tool call arguments are complete, ready to execute.
  pending,

  /// Tool call is currently executing.
  executing,

  /// Tool call completed successfully.
  completed,

  /// Tool call failed.
  failed,
}

/// Information about a tool call.
@immutable
class ToolCallInfo {
  /// Creates tool call info with the given properties.
  const ToolCallInfo({
    required this.id,
    required this.name,
    this.arguments = '',
    this.status = ToolCallStatus.pending,
    this.result = '',
  });

  /// Unique identifier for this tool call.
  final String id;

  /// Name of the tool being called.
  final String name;

  /// JSON-encoded arguments for the tool.
  final String arguments;

  /// Current status of the tool call.
  final ToolCallStatus status;

  /// Result from the tool execution.
  final String result;

  /// Whether this tool call has arguments.
  bool get hasArguments => arguments.isNotEmpty;

  /// Whether this tool call has a result.
  bool get hasResult => result.isNotEmpty;

  /// Creates a copy with modified properties.
  ToolCallInfo copyWith({
    String? id,
    String? name,
    String? arguments,
    ToolCallStatus? status,
    String? result,
  }) {
    return ToolCallInfo(
      id: id ?? this.id,
      name: name ?? this.name,
      arguments: arguments ?? this.arguments,
      status: status ?? this.status,
      result: result ?? this.result,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is ToolCallInfo && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'ToolCallInfo(id: $id, name: $name, status: $status)';
}

/// Whether [message] was opened only to give a tool call's parent id something
/// to refer to, rather than to say anything.
///
/// A model response that begins with a tool call has no text message of its
/// own, so the stream opens and immediately closes an empty one to make the id
/// `ToolCallStartEvent.parentMessageId` names real. There is nothing in it to
/// read, so the timeline leaves it out; its events and reasoning belong to the
/// next message that speaks.
///
/// An empty assistant message no tool call named is a reply that genuinely
/// carried no text. That is an anomaly worth surfacing rather than hiding, so
/// it keeps its notice — which is why this asks whether a tool call named it
/// and not only about the text.
///
/// Whitespace is not text: the producer drops an empty text part on a plain
/// truthiness check, which a space or a newline passes, so a model that opens
/// with one before calling a tool leaves a bubble holding nothing.
///
/// Reasoning is not text either. `TEXT_MESSAGE_START` moves whatever reasoning
/// was buffered onto the message being opened, so such a message carries it —
/// and that reasoning renders from the band (`ExecutionThinkingBlock` reads
/// `tracker.thinkingBlocks`), not from the message, so leaving it out loses
/// nothing.
bool existsOnlyForToolCall(ChatMessage message) =>
    message is TextMessage &&
    message.user == ChatUser.assistant &&
    message.namedByToolCall &&
    message.text.trim().isEmpty;
