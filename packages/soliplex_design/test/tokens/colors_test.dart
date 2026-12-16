import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:soliplex_design/soliplex_design.dart';
import 'package:soliplex_design/src/brand/contrast.dart';

void main() {
  group('SoliplexColors', () {
    test('lightSoliplexColors has expected primary', () {
      expect(lightSoliplexColors.primary, const Color(0xFF030213));
    });

    test('darkSoliplexColors has expected primary', () {
      expect(darkSoliplexColors.primary, const Color(0xFFFAFAFA));
    });

    test('all light color roles are non-null via constructor', () {
      const colors = SoliplexColors(
        background: Colors.white,
        foreground: Colors.black,
        primary: Colors.blue,
        onPrimary: Colors.white,
        primaryContainer: Colors.grey,
        onPrimaryContainer: Colors.black,
        secondary: Colors.grey,
        onSecondary: Colors.black,
        tertiary: Colors.grey,
        onTertiary: Colors.white,
        tertiaryContainer: Colors.grey,
        onTertiaryContainer: Colors.black,
        accent: Colors.orange,
        onAccent: Colors.white,
        muted: Colors.grey,
        mutedForeground: Colors.grey,
        destructive: Colors.red,
        onDestructive: Colors.white,
        errorContainer: Colors.grey,
        onErrorContainer: Colors.red,
        successContainer: Colors.grey,
        onSuccessContainer: Colors.green,
        warningContainer: Colors.grey,
        onWarningContainer: Colors.orange,
        infoContainer: Colors.grey,
        onInfoContainer: Colors.blue,
        danger: Colors.red,
        success: Colors.green,
        warning: Colors.orange,
        info: Colors.blue,
        border: Colors.grey,
        outline: Colors.grey,
        outlineVariant: Colors.grey,
        inputBackground: Colors.grey,
        hintText: Colors.grey,
        surfaceContainerLowest: Colors.white,
        surfaceContainerLow: Colors.grey,
        surfaceContainerHigh: Colors.grey,
        surfaceContainerHighest: Colors.grey,
        inversePrimary: Colors.grey,
        link: Colors.blue,
      );
      expect(colors.background, Colors.white);
      expect(colors.foreground, Colors.black);
      expect(colors.primary, Colors.blue);
    });

    group("status slots default to today's symbolic colors", () {
      test('light palette', () {
        expect(lightSoliplexColors.danger, Colors.red);
        expect(lightSoliplexColors.success, Colors.green);
        expect(lightSoliplexColors.warning, Colors.orange);
        expect(lightSoliplexColors.info, Colors.blue);
      });

      test('dark palette', () {
        expect(darkSoliplexColors.danger, Colors.red.shade300);
        expect(darkSoliplexColors.success, Colors.green.shade300);
        expect(darkSoliplexColors.warning, Colors.orange.shade300);
        expect(darkSoliplexColors.info, Colors.blue.shade300);
      });
    });

    group(
        'destructive clears AA on the background, every surface container '
        'and errorContainer', () {
      for (final (name, colors) in [
        ('light', lightSoliplexColors),
        ('dark', darkSoliplexColors),
      ]) {
        test(name, () {
          final surfaces = {
            'background': colors.background,
            'surfaceContainerLowest': colors.surfaceContainerLowest,
            'surfaceContainerLow': colors.surfaceContainerLow,
            'inputBackground': colors.inputBackground,
            'surfaceContainerHigh': colors.surfaceContainerHigh,
            'surfaceContainerHighest': colors.surfaceContainerHighest,
            'errorContainer': colors.errorContainer,
          };
          for (final MapEntry(key: surface, value: color) in surfaces.entries) {
            expect(
              contrastRatio(colors.destructive, color),
              greaterThanOrEqualTo(minContrast),
              reason: 'destructive on $surface',
            );
          }
        });
      }
    });

    group('fromAccent', () {
      test('light: drives primary only, leaves every other slot untouched', () {
        const accent = Color(0xFF6750A4);
        final derived = SoliplexColors.fromAccent(
          accent,
          brightness: Brightness.light,
        );
        expect(derived.primary, accent);
        // onPrimary picks the soft near-white because the accent is dark.
        expect(derived.onPrimary, const Color(0xFFFAFAFA));
        // Container surfaces stay brand-independent.
        expect(
          derived.primaryContainer,
          lightSoliplexColors.primaryContainer,
        );
        expect(
          derived.onPrimaryContainer,
          lightSoliplexColors.onPrimaryContainer,
        );
        // Neutral / status / accent slots are inherited verbatim.
        expect(derived.background, lightSoliplexColors.background);
        expect(derived.destructive, lightSoliplexColors.destructive);
        expect(derived.accent, lightSoliplexColors.accent);
      });

      test('light: picks a dark onPrimary for a light accent', () {
        final derived = SoliplexColors.fromAccent(
          const Color(0xFFFFD54F),
          brightness: Brightness.light,
        );
        // readableOn picks the soft near-black for a light accent.
        expect(derived.onPrimary, const Color(0xFF212427));
      });

      test('dark: drives primary only, leaves every other slot untouched', () {
        const accent = Color(0xFFE91E63);
        final derived = SoliplexColors.fromAccent(
          accent,
          brightness: Brightness.dark,
        );
        expect(derived.primary, accent);
        expect(
          derived.primaryContainer,
          darkSoliplexColors.primaryContainer,
        );
        expect(derived.background, darkSoliplexColors.background);
        expect(derived.accent, darkSoliplexColors.accent);
      });
    });
  });
}
