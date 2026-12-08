# ADR-009: The Mini-App Sandbox Is the Soliplex Client — Monty for Code, SQLite for Data, Every Way Out Through the Mini-App Host

- **Status:** Proposed
- **Date:** 2026-12-08
- **Authors:** William Karol Di Cioccio
- **Supersedes:** —
- **Superseded by:** —
- **Related:** ADR-005 (layering), ADR-008 (package), ADR-010 (information
  control), ADR-011 (registry), ADR-012 (format versions)

---

## 1. Context and Problem Statement

ADR-008 defines what a mini-app is, and the terms *package*, *instance* and
*mini-app host*. Something must run a package: render its pages, execute its
Python, hold its database and files, and mediate every capability it asks
for. ADR-010 sets the rules that runner must enforce: its permissions, its
confirmation floor, and the sensitivity **levels** that limit where data may
flow.

Our client ships on iOS, Android and the web; desktop builds are for local
development only. Whatever runs mini-apps must run on all three shipped
targets, from one Dart codebase, without a server in the loop for ordinary
interaction: a press on a button should not wait for the network.

The ingredients exist:

- **dart_monty** (0.18, MIT) runs Monty, a sandboxed Python subset written
  in Rust, through FFI on native and WebAssembly on the web.
  - `MontyRuntime` registers host functions. Python calls them as ordinary
    functions: the Dart side is awaited before Python resumes. They cannot be
    called from inside `map`, `filter` or a `sorted` key.
  - By default a runtime keeps one interpreter for all calls, so Python
    globals persist between them. With `sandbox: true`, each call gets a
    fresh interpreter, which its documentation also names as the mode that
    is safe for host functions doing long asynchronous work.
  - Limits (memory, time, stack depth) are set as `MontyLimits` on the
    bridge. On the web the time limit is a wall-clock timer per start or
    resume that terminates the worker.
  - It offers OS-call handlers, including a sandboxed file system, and
    `Monty.typeCheck`.
  - Since 0.8.0 its web build needs no `SharedArrayBuffer`, so no
    cross-origin isolation. Its bridge starts a module Worker from a `blob:`
    URL, which the web build's content security policy must allow.
- **`package:sqlite3`** (3.9) runs SQLite natively and in WebAssembly.
  - It exposes `Statement.isReadOnly`, a `commitFilter`, the `autocommit`
    flag, `setIntConfig` for SQLite's `DBCONFIG` options, and SQLite's
    session extension (`Session`, `Changeset`, with inversion), which
    ADR-010 relies on.
  - Its bundled SQLite compiles out the authorizer and the progress callback
    (`SQLITE_OMIT_AUTHORIZATION`, `SQLITE_OMIT_PROGRESS_CALLBACK`) and sets
    no expression-depth limit (`SQLITE_MAX_EXPR_DEPTH=0`). `sqlite3_limit` is
    not exposed, and `interrupt()` exists on native only.
  - `Database.execute` without parameters runs several statements at once.
  - On the web, its synchronous OPFS storage works only inside a dedicated
    worker; its asynchronous OPFS storage needs `SharedArrayBuffer`.
- **`soliplex_a2ui`** renders A2UI 1.0 surfaces with the brand theme.
- **`soliplex_agent`** lets a `SessionExtension` contribute client tools,
  with the two changes ADR-008 §3.6 names.

haiku.love's browser runtime (`frontend/lib/host.ts`, `runtime.ts`,
`play.ts`) is the reference implementation to port.

## 2. Decision

The Soliplex client is the sandbox. It reads the package's format first and
selects the sandbox for that format's major (ADR-012 §3.3); a format it does
not support, or the deployment has not enabled, is refused before anything
else is read. Everything below describes format 1. For each open instance
the client creates a **mini-app host** that owns:

- a Monty runtime that gives every call a fresh interpreter, with only the
  host functions the instance's permissions define;
- one SQLite database and one file area, private to the instance;
- the A2UI surfaces of the app's pages, whose actions go to the mini-app
  host, not to the model;
- the app's tools, contributed to the agent through a `SessionExtension`.

Everything that leaves the instance goes through the mini-app host: host
functions for network, completions and downloads; catalog components for
media and map tiles; and, for network, completions, media and tiles, the
Soliplex backend's proxies. Audit records go to the backend.

```text
          user / agent (<instance>_use, app tools)
                      │
              ┌───────▼────────┐   A2UI actions    ┌──────────────┐
              │ mini-app host  │◄──────────────────│ page surface │
              │                │──── state ───────►│ (catalog 1.x)│
              └─┬────┬────┬────┘                   └──────────────┘
     handler    │    │    │  confirmations (client dialog, ADR-010)
   ┌────────────▼┐ ┌─▼────▼─────────┐
   │ Monty, fresh│ │ SQLite (txn +  │  network, complete, media, tiles, audit
   │ per call    │ │ session), files│ ──────────► Soliplex backend
   │ (limits)    │ └────────────────┘             (policy, levels)
   └─────────────┘
```

## 3. The Decisions, by Axis

### 3.1 Capabilities are host functions that exist or do not

As in haiku.love, a capability the instance was not granted is not defined
in its Python: calling it raises `NameError`. There is no check to get wrong
at call time, because there is nothing to call. Files are the exception,
because `open()` is built into Python: without the grant, every file call
raises `PermissionError`, as haiku.love's contract specifies.

| Host function | Defined when | Notes |
| ------------- | ------------ | ----- |
| `navigate(page, params)` | Always | Applied after commit (ADR-008 §3.2). |
| `db_query(sql, params)`, `db_execute(sql, params)` | The package has migrations | Exactly one statement per call (§3.2); parameters bound, never interpolated. Results capped in size. |
| `/files` through `open()` and `pathlib` | Always; refused without `files` | haiku.love's eight OS calls, through dart_monty's OS-call handler. None deletes a file. |
| `fetch(url)` | `network` granted | GET, through the backend proxy (§3.5). |
| `complete(prompt)` | `complete` granted | Through the backend (§3.5). |
| `download(name)` | `files` granted | Saves an app file to the user's device, as the FileDownload component does. |
| `location()` and other device sensors | Each one granted | Behind the platform's own permission prompt as well. |

The database functions are flat names. Whether dart_monty supports a
`db.query` style object is unconfirmed, and nothing needs it.

### 3.2 One call is one transaction, in a fresh interpreter

For each action, hook or tool call, the mini-app host:

1. creates a fresh interpreter, so nothing a previous call left in Python
   globals survives into this one, including a call that was denied;
2. opens a SQLite transaction and attaches a session to every table;
3. starts staging file writes (§3.4);
4. runs the function under the engine's limits, and under its own wall
   clock for the whole call (haiku.love's values to start: 2 s, 64 MiB, a
   90 s total; implementation constants, not contract);
5. on an exception, rolls everything back and reports the error;
6. otherwise reads the changeset and the staged files, applies ADR-010's
   rules, and shows a confirmation if one is needed;
7. on approval, commits, applies file writes, replaces `state`, and then
   performs any `navigate`.

Deny undoes the database, files and `state`. It cannot undo a request
already sent: a call that sent data out and then needs a confirmation says
so in the dialog, and that request was itself allowed by ADR-010's rules
when it went out.

**One statement per call, always prepared.** Every SQL call goes through
`prepare` with `checkNoTail`, never `Database.execute` without parameters,
which would run several statements.

**Only the mini-app host ends a transaction.** SQLite reports `COMMIT`,
`ROLLBACK`, `BEGIN`, `SAVEPOINT` and `RELEASE` as read-only statements, so
without this rule a handler could delete rows, commit them itself, and leave
nothing for the confirmation to undo. The host:

- installs a `commitFilter` that refuses every commit it did not start;
- checks after every statement that the connection is still inside the
  host's transaction (`autocommit` is false), and rolls the call back
  otherwise.

**The connection is locked down by SQLite's own rules, not by reading
SQL.** Matching keywords in SQL text is defeated by comments, quoting and
case. Instead:

- `SQLITE_DBCONFIG_DEFENSIVE` is on, which blocks `writable_schema` and
  other ways of corrupting the file;
- `ATTACH`, `DETACH` and `VACUUM` cannot run inside a transaction, and every
  call runs inside one;
- extension loading is off (the default);
- after each statement, both `main` and `temp` `schema_version` are compared
  with their values before; a change outside a migration rolls the call
  back. This catches `CREATE TEMP TABLE` and temporary triggers, which
  would otherwise shadow the app's tables;
- after each call, the connection settings a `PRAGMA` can change
  (`foreign_keys`, `query_only`, `secure_delete` and the like) are set back
  to the host's values, and `PRAGMA max_page_count` caps the file's size.

The host may still refuse obvious cases by keyword, to give a clear error
message, but no protection depends on it.

**Runaway SQL can be stopped.** The bundled SQLite has no progress callback
or expression-depth limit, and a statement runs synchronously, outside
Monty's limits. A recursive CTE, a deep expression or a huge `randomblob`
could freeze or crash the client. SQLite therefore runs off the UI thread:

- on native, in a background isolate that owns the connection; the UI
  isolate interrupts it through `sqlite3_interrupt` on the connection's
  handle, through our own small FFI binding, since a `Database` cannot
  cross isolates;
- on the web, in a dedicated worker, which the host terminates and reopens.
  The web needs the worker anyway, for OPFS (§3.3). It is a separately
  compiled Dart entry point, so the web build gains a step.

If the client crashes during an instance's call, the next time the
instance opens its hooks do not run until the user chooses to run them.

Migrations run through the same path, as their own transaction, with schema
changes allowed and a session attached; ADR-011 §3.5 covers what the user
sees.

**Calls to one instance are serialised.** A second action while the first
waits on a confirmation is queued; the page shows it is busy, and the
confirmation offers to deny everything queued.

**Confirmations and the agent's tool timeout.** `soliplex_agent` gives a
client tool 60 s. Time a user spends reading a confirmation must not count:
the session suspends a tool's timeout while it waits on a person, and a
timeout or cancellation closes the dialog as a Deny and rolls the call
back.

**Hooks only read, and send nothing.** The `start` hook runs every time the
app opens, without anyone pressing anything. Hooks therefore run with no
`fetch`, `complete` or `download` defined and with writes refused: they may
read the database and files and build `state`, nothing more.

**Tools.** A tool's function is `def f(state, args)` (ADR-008 §3.6). It may
write to the database under the same rules as a handler. If it does, the
host reruns the `start` hook afterwards so the pages show the new data, and
records that rerun with the tool's origin, not the user's. A tool's declared
`effect` is checked, not trusted: a tool declared `read` whose call writes,
or calls a host function that sends data out, fails.

### 3.3 The database

- **One SQLite database per instance.** On iOS and Android, a file in the
  app's private storage. On the web, `package:sqlite3`'s synchronous OPFS
  storage inside a dedicated worker, with IndexedDB where OPFS is
  unavailable, and a request for persistent storage so the browser does not
  evict it. OPFS gives one tab exclusive access, so a second tab opening the
  same instance shows that it is open elsewhere.
- **Tables the session can see.** SQLite's session extension records only
  tables with a declared primary key, skips rows whose key is NULL, and
  does not record virtual tables. The validator (ADR-008 §3.9) therefore
  checks every table after migrations, through `PRAGMA table_info`, and a
  schema change outside a migration is refused (§3.2), so no other table
  can appear.
- **Free SQL in format 1** (ADR-010 §3.7 sets out named queries as the
  stricter alternative). `db_query` returns rows as a list of objects;
  `db_execute` returns the number of rows changed.
- **Not shared with anything.** No instance can open another's database,
  and no handler can open a file as a database.

### 3.4 Files

Each instance has the flat `/files` directory of haiku.love's contract,
with its name rule and its eight OS calls. Writes during a call are held in
memory and applied on commit, so a call that raises, or a write the user
denies, leaves the files as they were. On native the directory is in the
app's private storage; on the web, the same storage as the database.

### 3.5 Network and completions go through the backend

The client does not open connections on an app's behalf. `fetch` and
`complete` call two backend routes, naming the instance:

- The backend checks the instance's grant, the deployment's policy, the
  level ceilings (ADR-010 §3.5) and the user, and refuses otherwise.
- It applies haiku.love's protections: granted address prefixes only, http
  and https only, public addresses only unless the deployment allows a
  hostname, the name resolved once and each redirect checked; 1 MiB
  replies; 10 s for a fetch, 60 s for a completion.
- It writes the audit record (ADR-010 §3.8).

This costs a round trip per call. In exchange it puts data leaving the
system, the part that matters most in a regulated deployment, under one
check on the server that a modified client cannot skip. It also removes
CORS from the web build's concerns.

**Components send data out too.** A page can leak data without calling any
host function: an `Image`, `Video` or `AudioPlayer` whose URL is built from
the app's data makes the client request that URL, and a Map's markers
decide which tiles load. So, in format 1's catalog:

- media components load only from the app's own files, or through the same
  backend proxy as `fetch`, under the `network` grant and its ceilings;
- the Map's tiles come from a tile proxy the deployment runs, which carries
  a level ceiling like any other destination; a deployment without one has
  no Map;
- an action that opens an address asks the user first, as the room already
  does for A2UI actions (#794), and is audited.

No component in the catalog contacts any other server directly.

### 3.6 Rendering and where an app lives on screen

The mini-app host renders each page with `soliplex_a2ui` and the catalog
the package's format names (ADR-008 §3.7). It feeds each page's surface
itself (ADR-008 §3.2) and subscribes to the surface store's actions, sending
them to its own handlers; the conversational route from #766, which sends
actions to the model, is not used. #769's freezing of past turns does not
apply: an app is live while open.

An app's own `Modal` draws inside the side panel only. Confirmations are
drawn by the client outside the panel, so an app cannot draw a convincing
copy of one.

An app opens in the room's side panel, next to the conversation, as
haiku.love shows it next to its chat. The panel is a per-thread stack of
entries, and an app is one entry type there, with its own App, Source,
Behaviour and Versions tabs (ADR-013). A message that produced or used an
app shows a card that pushes it. Apps are also reachable without a
conversation, from the lobby's Apps tab (ADR-014 §3.1).

### 3.7 When the model drives the app

The model acts only on an app in the thread's side-panel stack, and a
call on a covered app first brings it to the top, so the user sees the app
the model is driving (ADR-013 §3.6), as haiku.love's agent acts only on the
app on screen. It cannot install or
open an app; the user does, and a `start` hook run on opening is recorded as
the user's.

`<instance>_use` plays scripted steps on the rendered app, as haiku.love's
`use_app` does. While the steps run, the page takes no input from the user
and says that the assistant is using it. Every step, and every handler a
step fires (a press, an action triggered by a fill or a map pick), is
recorded as started by the model, and what a step types into `state` raises
`state`'s level (ADR-010 §3.5). Confirmations (ADR-010 §3.3) still go to the
user, and the script waits for the answer.

An app's own tools run through the same transaction path (§3.2) with their
origin recorded as the model.

### 3.8 Code location and layering

- **`packages/soliplex_miniapp`**, a new workspace package: the format
  reader, and per format major its package model and schema, validator
  (ADR-008 §3.9) and mini-app host (Monty, SQLite, files, host functions),
  over a shared layer for ADR-010's rules (ADR-012 §3.3). It has no Flutter
  dependency, so the conformance suites run under `dart test` on the VM and
  on Chrome.
- **`lib/src/modules/miniapps`**, a feature module: pages, the side panel,
  confirmation dialogs, the `SessionExtension` that contributes tools.
- **State both the room and the mini-app module read** (the open instance,
  its mini-app host) lives in `lib/src/stores/`, per ADR-005; the room
  module does not import the mini-app module.
- **The room takes contributions, it does not look for them.** The side
  panel renders whatever the thread's stack holds, through entry types the
  mini-app module registers in the store (ADR-013 §3.7). The tools reach the agent through
  the `SessionExtension` factories the flavor composes, the one layer
  allowed to import both modules, after the `soliplex_agent` changes of
  ADR-008 §3.6.

### 3.9 Conformance

Each format major has its own conformance suite (ADR-012 §3.3), and an
engine upgrade ships only when every supported major's suite passes. For
format 1, the mini-app host must play every haiku.love conformance app
(`tests/apps/`, `evals/reference/`) to its expected result, on the VM and in
Chrome, plus our own apps for pages, the database, tools and every refusal
in ADR-010 §3.2. CI runs both. The two Monty engines differ in known
corners, and their time limits behave differently (§1); a conformance app
that hits a difference is a bug to report, not a case to skip silently.

### 3.10 Logging

App data is user data and may be sensitive. This goes beyond the logging
rule in `CLAUDE.md`, which is about credentials: for mini-apps, logs carry
the instance id, the app version's hash, the function name, durations, row
counts, sizes and error types, and never `state`, SQL text with values,
parameters, rows, file contents or fetched bodies.

A Python exception's message can contain data values (a `KeyError` names
the missing key). The mini-app host reports Monty errors to the user in the
app's error area, and to logs only through `describeFailure`.

## 4. Consequences

- **Easier.** Interaction is local and fast. One Dart implementation serves
  all three platforms, and the same package runs on each.
- **Harder.** Two new native dependencies (Monty and SQLite) on iOS and
  Android, and two WASM payloads on the web (Monty's is about 4.5 MB),
  plus a separately compiled SQLite worker. The client takes on a database
  it must not lose.
- **Bound.** `soliplex_agent` (ADR-008 §3.6, and the timeout in §3.2). The
  backend, which this design needs:
  - short instance ids, unique per deployment;
  - a level on each conversation and each instance's database (ADR-010
    §3.5);
  - the `fetch`, `complete`, media and tile proxies;
  - audit intake (ADR-010 §3.8);
  - a check on each run's client tools before the agent starts, which can
    use the AG-UI endpoint's existing run-input fixup hook
    (`RUN_INPUT_FIXUPS`) without an adapter: names and schemas valid
    (ADR-008 §3.6), and the conversation's level raised for each instance
    whose tool results it carries;
  - the registry and its validator (ADR-011, ADR-008 §3.10);
  - the builder, and how a built package reaches the client, which needs
    its own ADR.
- **Enforced by** the conformance suites, tests for each refusal, and the
  import-boundary test for §3.8.

## 5. Known Limitations and Open Questions

- **Where the authoritative copy of the data lives.** This ADR keeps it on
  the device, as asked. A regulated deployment will want backups and
  survival of a lost device; ADR-011's shared data cannot be served from
  one user's phone; and web storage can be cleared. A server-side copy
  (sync, or a database hosted by the backend and queried through it) is
  likely needed. It is the largest open question here.
- **SQLite's limits.** Value sizes and expression depth stay at the bundled
  build's values (unlimited depth; a large maximum value size) unless we
  build SQLite ourselves. The same build would give us the authorizer
  (ADR-010 §3.5) and the progress callback. Until then, running off the UI
  thread (§3.2) is the protection.
- **Whether the native engine's time limit counts time spent in host
  calls.** If it does, a call waiting on a confirmation would hit it; the
  conformance suite must show the behaviour on each engine.
- **Size and start-up cost** of the WASM payloads and the worker.
- **Sensors**: which, and how each behaves on the web.
- **One runtime per open instance** versus a pool, if users keep many apps
  open.

## 6. Migration

None.

## 7. Alternatives Considered

| Alternative | Why rejected |
| ----------- | ------------ |
| Run handlers on the backend | A network round trip per press, and a server-side Python sandbox to secure. The client already has to render; Monty makes running local cheap. |
| A WebView running haiku.love's TypeScript runtime | A second runtime and rendering stack to approve, outside the design system. |
| Direct network access from the client, origin-checked | A modified client could bypass the check, and the server would see no request to audit. |
| Check permissions inside each host function | A missed check is a hole; an undefined function cannot be called. |
| One interpreter reused across calls (dart_monty's default) | Python globals would carry data past a denied or rolled-back call, and between a model-started call and a user's. |
| One database shared by all a user's apps, with a schema each | One bug in isolation exposes every app's data. |
| Let handlers commit as they go | A failed or denied call would leave half its changes. |
| A custom file system (VFS) confining SQLite to one file | SQLite already refuses `ATTACH` and `VACUUM` inside a transaction; a Dart VFS would route every page read through Dart. |
| Compare `total_changes()` with the changeset's size | The changeset merges several changes to one row, so ordinary calls would be rolled back. |
