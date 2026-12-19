// Soliplex design tokens — Flutter.
//
// This file mirrors packages/soliplex_design/lib/src/tokens/* in the
// production frontend.
// Drop it into a new app under lib/src/design/ if you are bootstrapping a
// sister project. In the main repo, reference the existing tokens directly.

import 'dart:ui' show lerpDouble;
import 'package:flutter/material.dart';

// ---------- Colors ----------

@immutable
class SoliplexColors {
  const SoliplexColors({
    required this.background,
    required this.foreground,
    required this.primary,
    required this.onPrimary,
    required this.primaryContainer,
    required this.onPrimaryContainer,
    required this.secondary,
    required this.onSecondary,
    required this.tertiary,
    required this.onTertiary,
    required this.tertiaryContainer,
    required this.onTertiaryContainer,
    required this.accent,
    required this.onAccent,
    required this.muted,
    required this.mutedForeground,
    required this.destructive,
    required this.onDestructive,
    required this.errorContainer,
    required this.onErrorContainer,
    required this.successContainer,
    required this.onSuccessContainer,
    required this.warningContainer,
    required this.onWarningContainer,
    required this.infoContainer,
    required this.onInfoContainer,
    required this.danger,
    required this.success,
    required this.warning,
    required this.info,
    required this.border,
    required this.outline,
    required this.outlineVariant,
    required this.inputBackground,
    required this.hintText,
    required this.surfaceContainerLowest,
    required this.surfaceContainerLow,
    required this.surfaceContainerHigh,
    required this.surfaceContainerHighest,
    required this.inversePrimary,
    required this.link,
  });

  final Color background;
  final Color foreground;
  final Color primary;
  final Color onPrimary;
  final Color primaryContainer;
  final Color onPrimaryContainer;
  final Color secondary;
  final Color onSecondary;
  final Color tertiary;
  final Color onTertiary;
  final Color tertiaryContainer;
  final Color onTertiaryContainer;
  final Color accent;
  final Color onAccent;
  final Color muted;
  final Color mutedForeground;
  final Color destructive;
  final Color onDestructive;
  final Color errorContainer;
  final Color onErrorContainer;
  final Color successContainer;
  final Color onSuccessContainer;
  final Color warningContainer;
  final Color onWarningContainer;
  final Color infoContainer;
  final Color onInfoContainer;
  final Color danger;
  final Color success;
  final Color warning;
  final Color info;
  final Color border;
  final Color outline;
  final Color outlineVariant;
  final Color inputBackground;
  final Color hintText;
  final Color surfaceContainerLowest;
  final Color surfaceContainerLow;
  final Color surfaceContainerHigh;
  final Color surfaceContainerHighest;
  final Color inversePrimary;
  final Color link;
}

const lightSoliplexColors = SoliplexColors(
  background: Color(0xFFFFFFFF),
  foreground: Color(0xFF0A0A0A),
  primary: Color(0xFF030213),
  onPrimary: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFE0DDDA),
  onPrimaryContainer: Color(0xFF0A0A0A),
  secondary: Color(0xFFF3F3FA),
  onSecondary: Color(0xFF030213),
  tertiary: Color(0xFF6B7280),
  onTertiary: Color(0xFFFFFFFF),
  tertiaryContainer: Color(0xFFF3F4F6),
  onTertiaryContainer: Color(0xFF374151),
  accent: Color(0xFFE9EBEF),
  onAccent: Color(0xFF030213),
  muted: Color(0xFFECECF0),
  mutedForeground: Color(0xFF595968),
  destructive: Color(0xFFBE123C),
  onDestructive: Color(0xFFFFFFFF),
  errorContainer: Color(0xFFFEE2E2),
  onErrorContainer: Color(0xFF991B1B),
  successContainer: Color(0xFFDCFCE7),
  onSuccessContainer: Color(0xFF166534),
  warningContainer: Color(0xFFFEF3C7),
  onWarningContainer: Color(0xFF92400E),
  infoContainer: Color(0xFFDBEAFE),
  onInfoContainer: Color(0xFF1E40AF),
  danger: Color(0xFFF44336),
  success: Color(0xFF4CAF50),
  warning: Color(0xFFFF9800),
  info: Color(0xFF2196F3),
  border: Color(0x1A000000), // rgba(0,0,0,0.10)
  outline: Color(0xFFC0C0C4),
  outlineVariant: Color(0xFFE0E0E2),
  inputBackground: Color(0xFFF3F3F5),
  hintText: Color(0xFF666666),
  surfaceContainerLowest: Color(0xFFFFFFFF),
  surfaceContainerLow: Color(0xFFEFEFEF),
  surfaceContainerHigh: Color(0xFFECECEC),
  surfaceContainerHighest: Color(0xFFE4E4E4),
  inversePrimary: Color(0xFFB0B0B0),
  link: Color(0xFF2563EB),
);

const darkSoliplexColors = SoliplexColors(
  background: Color(0xFF111111),
  foreground: Color(0xFFFAFAFA),
  primary: Color(0xFFFAFAFA),
  onPrimary: Color(0xFF222222),
  primaryContainer: Color(0xFF2A2A2A),
  onPrimaryContainer: Color(0xFFFAFAFA),
  secondary: Color(0xFF2A2A2A),
  onSecondary: Color(0xFFFFFFFF),
  tertiary: Color(0xFF9CA3AF),
  onTertiary: Color(0xFF1F1F1F),
  tertiaryContainer: Color(0xFF2A2A2A),
  onTertiaryContainer: Color(0xFFD1D5DB),
  accent: Color(0xFF2A2A2A),
  onAccent: Color(0xFFFFFFFF),
  muted: Color(0xFF444444),
  mutedForeground: Color(0xFFAAAAAA),
  destructive: Color(0xFFF87171),
  onDestructive: Color(0xFF1F1F1F),
  errorContainer: Color(0xFF3D1A1A),
  onErrorContainer: Color(0xFFFCA5A5),
  successContainer: Color(0xFF1A3D1A),
  onSuccessContainer: Color(0xFF86EFAC),
  warningContainer: Color(0xFF3D2E12),
  onWarningContainer: Color(0xFFFCD34D),
  infoContainer: Color(0xFF1A1A3D),
  onInfoContainer: Color(0xFF93C5FD),
  danger: Color(0xFFE57373),
  success: Color(0xFF81C784),
  warning: Color(0xFFFFB74D),
  info: Color(0xFF64B5F6),
  border: Color(0xFF2A2A2A),
  outline: Color(0xFF555555),
  outlineVariant: Color(0xFF3A3A3A),
  inputBackground: Color(0xFF333333),
  hintText: Color(0xFFA3A3A3),
  surfaceContainerLowest: Color(0xFF0E0E0E),
  surfaceContainerLow: Color(0xFF1A1A1A),
  surfaceContainerHigh: Color(0xFF2A2A2A),
  surfaceContainerHighest: Color(0xFF333333),
  inversePrimary: Color(0xFF555555),
  link: Color(0xFF60A5FA),
);

// ---------- Spacing ----------

class SoliplexSpacing {
  static const double s1 = 4;
  static const double s2 = 8;
  static const double s3 = 12;
  static const double s4 = 16;
  static const double s6 = 24;
}

// ---------- Radii ----------

@immutable
class SoliplexRadii {
  const SoliplexRadii({
    required this.sm,
    required this.md,
    required this.lg,
    required this.xl,
  });

  final double sm;
  final double md;
  final double lg;
  final double xl;

  factory SoliplexRadii.lerp(SoliplexRadii a, SoliplexRadii b, double t) =>
      SoliplexRadii(
        sm: lerpDouble(a.sm, b.sm, t)!,
        md: lerpDouble(a.md, b.md, t)!,
        lg: lerpDouble(a.lg, b.lg, t)!,
        xl: lerpDouble(a.xl, b.xl, t)!,
      );
}

const soliplexRadii = SoliplexRadii(sm: 6, md: 12, lg: 16, xl: 24);

// ---------- Paper highlights ----------
//
// Marks drawn on a document page (selection, search match, cited passage,
// block of indexed text).
// Fixed across themes: a page is white paper in light and dark mode alike.
// Each value assumes the blend mode noted; see README "Paper highlights".

class PaperHighlights {
  /// Normal blending, outside a citation.
  static const selection = Color(0x4D0947AB);

  /// Difference blending, inside a citation.
  static const selectionInCitation = Color(0xFFFFFFFF);

  /// Multiply. The context around a cited passage.
  static const citationContext = Color(0xFFF0F9F1);

  /// Multiply. A cited passage's anchor.
  static const citationAnchor = Color(0xFFC6DAFB);

  /// 4 px bar left of each column of a cited passage, normal blending.
  static const citationBar = Color(0xFF15803D);

  /// 4 px bar beside the anchor's boxes, normal blending.
  static const citationAnchorBar = Color(0xFF1A4E9C);

  /// 1.1 px outline round each search match but the current one.
  static const searchMatchOutline = Color(0xFF6B21A8);

  /// Multiply. The current search match.
  static const searchCurrentMatch = Color(0xFFF6C453);

  /// 2.4 px outline round the current search match, and its margin marker.
  static const searchCurrentMatchOutline = Color(0xFF3B0764);

  /// 2 px bracket right of each block of indexed text, 4 px beside the
  /// chosen block, normal blending. Also the indexed badge's text and
  /// border.
  static const textBlockBracket = Color(0xFF92400E);
}

// ---------- Breakpoints ----------

class SoliplexBreakpoints {
  static const double mobile = 320;
  static const double tablet = 600;
  static const double desktop = 840;
}
