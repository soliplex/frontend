import 'package:a2ui_core/a2ui_core.dart';
import 'package:a2ui_flutter/a2ui_flutter.dart';
import 'package:a2ui_flutter/basic_catalog.dart';

/// The catalog Soliplex renders surfaces with: the A2UI 1.0 basic catalog,
/// which the backend's generating agent writes against.
///
/// Its components are `a2ui_flutter`'s own. They draw Material widgets styled
/// from `Theme.of(context)`, so under the brand `ThemeData` they take its
/// colors, text styles and shapes, as any raw Material widget does. A
/// component gets a builder of our own here only when the theme cannot give
/// it what it needs: re-implementing one means owning its binding, write-back
/// and validation, which `a2ui_flutter` keeps in step with the protocol.
///
/// [openUrl] opens the address an `openUrl` action names. Without it, such
/// an action does nothing.
CatalogImplementation soliplexA2uiCatalog({
  String locale = 'en-US',
  OpenUrlCallback? openUrl,
}) =>
    basicCatalog(locale: locale, openUrl: openUrl);
