/// Renders A2UI generative-UI surfaces that a Soliplex room's agent sends
/// over AG-UI.
///
/// The only library in the app that imports `a2ui_flutter` and `a2ui_core`:
/// both are pinned and change often, so their types stay behind this one.
library;

export 'src/catalog.dart' show soliplexA2uiCatalog;
export 'src/surface_store.dart' show A2uiSurfaceAction, A2uiSurfaceStore;
export 'src/surface_view.dart' show A2uiSurfaceView;
export 'src/wire.dart'
    show
        a2uiFenceLanguage,
        a2uiOperationsField,
        a2uiPlacedSurfaceIds,
        a2uiSurfaceActivityType,
        markA2uiPlacements,
        operationsOf,
        toolCallIdOf;
