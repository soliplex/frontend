# soliplex_a2ui

Renders the [A2UI](https://a2ui.org/) surfaces a Soliplex room's agent shows
the user — a card, a table, a form — and reports what the user does with
them.

## How a surface arrives

The backend (`soliplex-a2ui`, following `@ag-ui/a2ui-middleware`) sends a
surface as an AG-UI `ACTIVITY_SNAPSHOT`:

- `activityType` is `a2ui-surface` (`a2uiSurfaceActivityType`).
- `messageId` is `a2ui-surface-<tool call id>`; `toolCallIdOf` reads the id
  back.
- `content` holds the surface's A2UI 1.0 messages under `a2ui_operations`
  (`a2uiOperationsField`, `operationsOf`).
- `replace` is true: each snapshot carries the whole surface.

A user action goes back as the next run's
`forwardedProps.a2uiAction.userAction`. Building that run is the caller's job;
this package only reports the action.

## Use

```dart
final store = A2uiSurfaceStore();

// Feed every a2ui-surface activity, live or replayed. The same content
// again is a no-op, so what the user typed survives repeated feeds.
store.apply(record.messageId, record.content);

// Draw it anywhere; several views can draw the same surface.
A2uiSurfaceView(store: store, messageId: record.messageId, enabled: !running);

// Send each action back as the next run.
store.actions.listen((action) => send(action.userAction));

store.dispose();
```

- **One store per conversation.** Keep it outside the widgets that draw its
  surfaces, so a surface keeps its state when its view scrolls away.
- **Disabled views.** A view with `enabled: false` shows the surface but takes
  no input, for example while a run is in progress.

## Placement

The backend names each surface with a short id that is unique in its thread
(`ui-1`, `ui-2`, ...). The agent places a surface in its reply with a fenced
block in the `a2ui` language (`a2uiFenceLanguage`) whose only line is that
id:

````markdown
Here are the options:

```a2ui
ui-2
```

Pick the ones that apply.
````

- `a2uiPlacedSurfaceIds(text)` lists the ids a reply places. A fence still
  streaming in places nothing yet.
- `store.messageIdOfSurface(id)` finds the activity that showed a surface,
  and `store.surfaceIdOf(messageId)` goes the other way. Read in a `Watch`,
  both update when a surface arrives, so a fence drawn first fills in.
- `store.copyableText(text)` is the reply as a reader copies it: each placed
  surface becomes a JSON code block of the A2UI messages that built it, which
  another A2UI renderer can draw. `replaceA2uiFences` is the general form.

The room draws a placed surface where its fence is, and every other surface
under the reply of the run that showed it.

## Rendering

`soliplexA2uiCatalog` is the A2UI 1.0 basic catalog with `a2ui_flutter`'s own
components. They draw Material widgets styled from `Theme.of(context)`, so
under the brand `ThemeData` they take its colors, type and shapes. Replace a
component's builder only when the theme cannot style it. A replacement takes
over that component's binding, write-back and validation, which
`a2ui_flutter` keeps in step with the protocol.

The one change wraps the inputs (text field, choice picker, date input,
checkbox, slider): each hides its failing checks until the user has touched
it, by filling it in or by leaving it, so a new form does not open with every
required field in error. The checks still run, so a button they guard stays
disabled.

## Dependencies

`a2ui_flutter` and `a2ui_core` are pinned exactly, and only this package
imports them. Both ship breaking releases often, so bump them here, in one
deliberate change.

`a2ui_core` re-exports `preact_signals`, which clashes with
`signals_flutter`. Import it with `show`.

## Goldens

`test/src/goldens/` holds a Linux baseline, as `soliplex_design`'s does.
Refresh it with the `update-goldens` workflow, never off Linux.
