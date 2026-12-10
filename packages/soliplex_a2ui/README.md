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
- **One surface per activity.** Each activity's surface is built apart from
  every other's. Content that names any surface other than the one it
  creates is refused and logged.
- **One activity per surface id.** A surface id belongs to the first
  activity given to the store that creates it, as A2UI refuses a second
  `createSurface` for a surface that exists. A later activity creating the
  same id is refused: it shows no surface, `isIncomplete` is true, and a
  warning names both activities.
- **Whole surfaces.** An activity carries its surface whole, so each
  `updateComponents` in it must leave the surface whole under A2UI's strict
  validation: for example known components with valid properties, a `root`,
  references that resolve, every component reachable from the root. Only
  `createSurface`, `updateComponents` and `updateDataModel` are allowed, so a
  snapshot built again, as when history loads, never runs a
  `callRendererFunction` again.
- **Incomplete surfaces.** When an activity's content is refused or a
  message in it fails, `isIncomplete(messageId)` is true. Content holding a
  message that is not a well-formed A2UI envelope is refused whole and shows
  no surface; a message that fails as it is applied leaves what the messages
  before it built. Either way the content replaces the surface the activity
  showed before. A view shows an incomplete surface but takes no input,
  since the form it would send is not the one the agent defined; tell the
  user. The same A2UI messages fed again leave the surface as it is and are
  not logged again.
- **Unsent actions.** When a press of a button sends no action, as when
  the agent gave the action no name or a function call in its context
  fails, `isActionUnsent(messageId)` is true until that surface sends an
  action or its content is replaced; tell the user. The surface still takes
  input. Only a button of `soliplexA2uiCatalog` reports such a press. A
  button whose action is a function call, such as `openUrl`, runs it on the
  device and sends nothing by design; a failure there is only logged.
  Strict validation refuses a call to any function the catalog lacks, so
  no press calls the agent.

## Placement

Placement relies on a contract with the backend (soliplex-a2ui), not on the
A2UI spec: each surface id is created once in a thread (`ui-1`, `ui-2`, ...,
numbered from the full history AG-UI sends), and any later reply may place
it again. The agent places a surface in its reply with a fenced block in the
`a2ui` language whose only line is that id:

````markdown
Here are the options:

```a2ui
ui-2
```

Pick the ones that apply.
````

- `a2uiPlacedSurfaceIds(text)` lists the ids a reply places. A fence still
  streaming in places nothing yet, and nor does any other fence: one whose
  info string says more than `a2ui`, one holding more than the id, one
  quoted inside a longer fenced block or in a quote, or one indented four
  spaces or more, as under a nested list item or a list item numbered 10 or
  higher. Those stay code.
- `markA2uiPlacements(text, placed:, open:)` rewrites each fence that places
  a surface into what `placed` gives for its index in that list, and an
  `a2ui` fence still open at the end into `open`, so a renderer tells each
  placement apart from every other fence. Each line of a replacement takes
  the indent of its fence, so a placement in a list item stays in it.
- `store.messageIdOfSurface(id)` finds the activity that created a surface,
  and `store.surfaceIdOf(messageId)` goes the other way. Read in a `Watch`,
  both update when a surface arrives, so a fence drawn first fills in.
- `store.copyableText(text)` is the reply as a reader copies it: each fence
  placing a surface an activity created becomes a JSON code block of that
  activity's A2UI messages, which another A2UI renderer can draw. A fence
  naming a surface id no activity created stays as it is written.

The room draws each surface once: at the first fence of the last run whose
reply places it, or under the reply of the run that showed it when no reply
does.
Every other fence placing it says the surface is shown elsewhere, and so
does the slot of the run that showed it when a later run's reply draws it. A
reply placing an id before a later run creates it breaks the contract above:
when no reply of the creating run or a later one places it too, the surface
is drawn in both places.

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
