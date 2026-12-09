import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:soliplex_a2ui/soliplex_a2ui.dart' show a2uiFenceLanguage;
import 'package:soliplex_design/soliplex_design.dart' show SoliplexSpacing;

import '../a2ui/a2ui_inline_surface.dart';
import '../a2ui/a2ui_scope.dart';

import '../content_viewer/content_kind.dart';
import '../content_viewer/content_viewer.dart';

/// Whether the message the markdown below renders is still streaming in.
///
/// An inherited widget rather than a [CodeBlockBuilder] argument because
/// `MarkdownBody` caches the blocks it built and rebuilds them only when its
/// text or style sheet changes, and a message can stop streaming with its
/// text unchanged.
class FenceStreaming extends InheritedWidget {
  const FenceStreaming({
    super.key,
    required this.isStreaming,
    required super.child,
  });

  final bool isStreaming;

  /// The nearest [isStreaming], or false when no [FenceStreaming] is above:
  /// markdown without one is complete.
  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<FenceStreaming>()
          ?.isStreaming ??
      false;

  @override
  bool updateShouldNotify(FenceStreaming oldWidget) =>
      isStreaming != oldWidget.isStreaming;
}

class CodeBlockBuilder extends MarkdownElementBuilder {
  CodeBlockBuilder({required this.selectable});

  /// Whether each block manages its own selection; `false` inside a
  /// `SelectionArea`.
  final bool selectable;

  @override
  Widget? visitElementAfter(
    md.Element element,
    TextStyle? preferredStyle,
  ) {
    return _Fence(
      language: _languageFrom(element),
      content: element.textContent,
      selectable: selectable,
    );
  }

  static String _languageFrom(md.Element pre) {
    final children = pre.children;
    if (children != null) {
      for (final child in children) {
        if (child is md.Element && child.tag == 'code') {
          final className = child.attributes['class'];
          if (className != null && className.startsWith('language-')) {
            return fenceLanguage(className.replaceFirst('language-', ''));
          }
        }
      }
    }
    return 'plaintext';
  }
}

class _Fence extends StatelessWidget {
  const _Fence({
    required this.language,
    required this.content,
    required this.selectable,
  });

  final String language;
  final String content;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    if (language == a2uiFenceLanguage) {
      final reply = A2uiInlineSurfaces.maybeOf(context);
      final placements = A2uiPlacedSurfaces.maybeOf(context);
      final scope = A2uiScope.maybeOf(context);
      final surfaceId = content.trim();
      final isStreaming = FenceStreaming.of(context);
      if (reply != null && placements != null && scope != null) {
        final placed = placements.placedBy(reply.messageId).contains(surfaceId);
        // A fence still open places nothing yet, so while the reply streams
        // it only holds its place: the id it holds so far may be partial,
        // and the band's slot still draws the surface.
        if (placed || isStreaming) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: SoliplexSpacing.s2),
            child: placed
                ? A2uiInlineSurface(
                    scope: scope,
                    replyId: reply.messageId,
                    surfaceId: surfaceId,
                    isStreaming: isStreaming,
                  )
                : const A2uiPendingSurface(),
          );
        }
      }
    }
    return ContentViewer(
      language: language,
      content: content,
      fill: false,
      isStreaming: FenceStreaming.of(context),
      selectable: selectable,
    );
  }
}
