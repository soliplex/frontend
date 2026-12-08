# ADR-013: The Side Panel Is a Per-Thread Stack of Typed Entries Over a Catalog

- **Status:** Proposed
- **Date:** 2026-12-08
- **Authors:** William Karol Di Cioccio
- **Supersedes:** —
- **Superseded by:** —
- **Related:** ADR-005 (layering), ADR-008 (package), ADR-009 (sandbox),
  ADR-010 (information control)

---

## 1. Context and Problem Statement

The room has one side panel, and it holds one thing: a PDF. `RoomScreen`
keeps a single `PdfOpenTarget` and shows `PdfViewerPane` beside the
conversation where both fit, or over it where they do not. On
`feat/side-panel`, `SidePanelLayout` (`lib/src/shared/side_panel/`) already
takes that layout out of `RoomScreen`, as groundwork for showing more than
PDFs.

Three problems follow from one slot holding one PDF:

- **Opening something loses what was open.** A citation's eye button
  replaces the document the user was reading, and there is no way back to
  it.
- **The room's documents are hard to find.** They are listed only on the
  room's info page, behind a navigation most users never take.
- **New kinds of content have nowhere to go.** Mini-apps open in the side
  panel (ADR-009 §3.6), and their source must be inspectable: inspection is
  what makes "apps are data" (ADR-008 §1) something a user can check rather
  than take on trust. A2UI surfaces may later move out of the conversation
  into the same panel.

## 2. Decision

The side panel becomes a **stack of typed entries over a catalog**, one
stack per thread.

- **Catalog mode.** With the stack empty, the panel shows the catalog: the
  room's documents, the documents this thread cited, and the apps this
  thread built or used. Choosing one pushes it.
- **Viewer mode.** With the stack non-empty, the panel shows the entry on
  top, with a back button that pops it and names what lies beneath.
- **Shortcuts push directly.** A citation's eye button, a workspace file, an
  app's card in the conversation: each opens the panel if closed and
  pushes its entry, straight into viewer mode.

```text
 ┌─ side panel (thread T) ────────────┐
 │ ← Back to "Survey report.pdf"   ✕  │   viewer mode: top of the stack
 │ ┌ Site survey ─────────────────┐   │
 │ │ App │ Source │ Behaviour │ … │   │   an entry's own tabs
 │ └──────────────────────────────┘   │
 └────────────────────────────────────┘
   stack: [catalog] ▸ Survey report.pdf (p. 12) ▸ Site survey
```

## 3. The Decisions, by Axis

### 3.1 One stack per thread

Citations, the apps a conversation drives, and what the user was reading
while talking all belong to a conversation, so the stack does too. Leaving
a thread and coming back restores its stack exactly. Two threads never
share one.

The catalog is per thread as well, but draws on both scopes: the room's
documents are the same in every thread of the room, while cited documents
and apps are the thread's own.

### 3.2 Stack rules

- **Push on open.** Opening anything puts its entry on top.
- **No duplicates.** An entry has a key (a document's id, an instance's id).
  Opening an entry already in the stack moves it to the top instead of
  adding a second copy, and applies what the opener asked for (a citation
  moves an open PDF to the cited page).
- **Bounded.** The stack has a maximum depth; pushing past it drops the
  oldest entry.
- **Back pops; close hides.** Back removes the top entry. Closing the panel
  keeps the stack; reopening shows the top entry, or the catalog when the
  stack is empty.
- **Back on phones.** Where the panel is shown over the conversation, the
  platform's back gesture pops the stack first and closes the panel only
  when the stack is empty.
- **Focus follows.** A push or a pop moves focus to the entry now on top,
  and screen readers announce it.

### 3.3 What is kept, and for how long

For each thread, the client keeps the stack and each entry's **view
state**: a PDF's page, zoom and scroll; an entry's selected tab; the file
open in a source tree; scroll positions. It keeps them in memory for as
long as the client runs. A restart starts every stack empty.

A covered entry keeps only its view state and releases what is costly to
hold (an open PDF document, an app's rendered surfaces), rebuilding it when
it returns to the top. An app's own data is not view state: its `state`,
database and files persist by the format's rules (ADR-008 §3.4), so an app
reopened after a restart has its data.

### 3.4 Entries are typed, and types are contributed

An entry type supplies its key, title and icon, how to build its viewer,
its view state, and how to release and rebuild its heavy resources. A type
may also contribute a section to the catalog.

The first two types:

| Type | Contributed by | Viewer |
| ---- | -------------- | ------ |
| Document (PDF) | The room module | The existing PDF viewer, with its contents sidebar |
| Mini-app instance | The mini-app module | Tabs: App, Source, Behaviour, Versions (§3.5) |

Later types fit without changing the panel: an A2UI surface moved out of
the conversation, a served file, a chunk or a JSON view.

### 3.5 The mini-app inspector

A mini-app entry has four tabs:

- **App.** The running app (ADR-009 §3.6).
- **Source.** The package, read-only: a file tree in a sidebar on the left,
  as the PDF viewer shows its contents, holding the manifest, pages,
  modules, migrations, tests and starting files; the selected file on the
  right, in `context.monospace` with syntax highlighting. It shows the
  exact package that runs, and its hash (ADR-008 §3.1), never a summary or
  a description written by the model.
- **Behaviour.** The behaviour summary, the permissions granted, and the
  database's level (ADR-010 §3.4, §3.5).
- **Versions.** The version history with provenance, and the difference
  between any two versions, code included.

Two rules elsewhere point into this inspector: an update's "code changed"
consent (ADR-010 §3.4) opens the Versions tab on the difference it asks
about, and a reviewer (ADR-011 §3.3) reads code in the same view. One place
to read code means one place to get right.

Where the panel is narrow, the file tree becomes a menu above the file, as
the PDF viewer's contents do.

### 3.6 The model and the stack

ADR-009 §3.7 lets the model act only on an app the user can see. With a
stack, an app can be covered. So:

- every mini-app instance in the thread's stack contributes its tools;
- a model call on an instance that is not on top first brings it to the top
  (opening the panel if closed), so the user always watches the app the
  model is driving;
- the banner and input lock of `<instance>_use` apply to the entry on top;
- an instance the user pops, or the cap drops, stops contributing tools
  from the next message on. A call already running when its entry is
  popped is cancelled, and a confirmation it was waiting on counts as a
  Deny (ADR-010 §3.3).

### 3.7 Layering

- `lib/src/shared/side_panel/` holds `SidePanelLayout`, the stack, the
  catalog frame and the entry-type contract. It knows no entry type.
- The per-thread stacks live in a store in `lib/src/stores/`, keyed by
  thread, which both the room and the mini-app module read (ADR-005).
- Each feature module registers its entry types and catalog sections in
  that store; the flavor composes them. No feature module imports another.

## 4. Consequences

- **Easier.** Nothing opened is lost; the room's documents are one tap
  away; every new kind of content gets back, close, focus and phone layout
  for free; code is read in one place.
- **Harder.** The panel holds more state, and its rules (no duplicates,
  bringing an app to the top for the model) need tests of their own.
- **Bound.** The room module, which gives up its PDF slot; the mini-app
  module; the open PDF viewer work (#790, #791), which touches the same
  pane and should land before this, or be rebased onto it.
- **Enforced by** widget tests for each rule in §3.2 and §3.6, and the
  import-boundary test for §3.7.

## 5. Known Limitations and Open Questions

- **Keeping stacks across restarts.** Not in v1; cheap to add later, since
  view state is small.
- **The stack's depth.** A starting value to tune with use.
- **Moving A2UI surfaces into the panel**, and whether the agent or the user
  decides that (the deferred artifact-panel question).
- **Popping the panel out** into its own window on desktop and web.
- **A Data tab** for reading an app's database, read-only, in the
  inspector.

## 6. Migration

`RoomScreen`'s single `PdfOpenTarget` becomes a push onto the thread's
stack. Every place that opens a PDF today (citations, workspace files, the
room info page) pushes instead; the info page keeps its document list and
gains a link to the catalog.

## 7. Alternatives Considered

| Alternative | Why rejected |
| ----------- | ------------ |
| Keep one slot | Every new opener throws away what was open. |
| Browser-style tabs across the top of the panel | Tab management to learn, crowded on a phone, and no natural "back"; a stack matches how phones already navigate. |
| One stack per room | Citations and the apps a conversation drives belong to a thread. |
| One stack for the whole client | Mixes conversations, so the model could reach another thread's apps. |
| Duplicates allowed in the stack | Back would walk through copies of the same document. |
| Let the model act on covered apps in place | The user would not see what the model does to their data. |
| Show a model-written description of an app's code | The description could differ from what runs; only the package itself can be trusted. |
