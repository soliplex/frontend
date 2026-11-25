import 'dart:convert';

import 'package:soliplex_agent/src/metering/draft_estimator.dart';
import 'package:soliplex_client/soliplex_client.dart'
    show
        ActivityMessage,
        AguiTextPart,
        AssistantMessage,
        DeveloperMessage,
        Message,
        MessageContent,
        MultimodalContent,
        ReasoningMessage,
        SystemMessage,
        TextContent,
        ToolCall,
        ToolMessage,
        UserMessage;

/// Estimates the tokens [messages] occupy in a request, biased high like
/// [estimateDraftTokens], which each message is estimated with.
int estimateTranscriptTokens(Iterable<Message> messages) {
  var total = 0;
  for (final message in messages) {
    total += estimateMessageTokens(message);
  }
  return total;
}

/// Estimates the tokens one transcript [message] occupies in a request.
///
/// Everything the request carries for it is counted: a tool call's name and
/// arguments, a tool result's content and error, a pydantic-ai activity as
/// the JSON it travels as, and each part of a user message or tool result
/// that is not text (image, audio, video or document, all of which
/// pydantic-ai sends to the model) at a flat per-image cost.
int estimateMessageTokens(Message message) => switch (message) {
      UserMessage(:final messageContent) => _estimateContent(messageContent),
      AssistantMessage(:final content, :final toolCalls) => estimateDraftTokens(
          [
            if (content != null && content.isNotEmpty) content,
            for (final call in toolCalls ?? const <ToolCall>[])
              '${call.function.name} ${call.function.arguments}',
          ].join('\n'),
        ),
      ToolMessage(:final messageContent, :final error) =>
        _estimateContent(messageContent, error: error),
      // pydantic-ai's AG-UI adapter turns only its own reserved activity
      // types into model input; every other activity is dropped before the
      // model sees it, so it costs the request nothing.
      ActivityMessage(:final activityType, :final activityContent) =>
        activityType.startsWith('pydantic_ai_')
            ? estimateDraftTokens(jsonEncode(activityContent))
            : 0,
      ReasoningMessage(:final content) => estimateDraftTokens(content ?? ''),
      SystemMessage(:final content) => estimateDraftTokens(content),
      DeveloperMessage(:final content) => estimateDraftTokens(content),
    };

int _estimateContent(MessageContent content, {String? error}) {
  final (text, images) = switch (content) {
    TextContent(:final text) => (text, 0),
    MultimodalContent(:final parts) => (
        [
          for (final part in parts)
            if (part is AguiTextPart) part.text,
        ].join('\n'),
        parts.where((part) => part is! AguiTextPart).length,
      ),
  };
  return estimateDraftTokens(
    error == null ? text : '$text\n$error',
    images: images,
  );
}
