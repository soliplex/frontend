# ADR-008: A Mini-App Is a Declared Package — Pages, Python, a Database and Tools, Owned as a Resource of Its Own

- **Status:** Proposed
- **Date:** 2026-12-08
- **Authors:** William Karol Di Cioccio
- **Supersedes:** —
- **Superseded by:** —
- **Related:** ADR-009 (sandbox), ADR-010 (information control), ADR-011
  (registry and sharing), ADR-012 (format versions)

---

## 1. Context and Problem Statement

Our users work under regulations that make new software slow to approve.
A capability they need this week reaches production months later, if ever.
Mini-apps are the answer we are exploring: a user describes a small tool in a
conversation, a model builds it, and it runs inside the Soliplex client. The
tools people ask for first are CRUD over their own records and GIS work on a
map.

The case for running generated software in a regulated setting rests on one
argument, and every decision in this ADR and the four after it protects it:

> **The client is approved once; apps are data.** An app can do only what
> the client gives it, and its package declares all of it. Reviewing an app
> means reading a declaration, not auditing a program.

Three terms used throughout:

- **Package**: one app version's JSON document (§2).
- **Instance**: one user's running copy of an app: its database, files and
  granted permissions (§3.8). The backend already uses *installation* for a
  deployment's configuration, so these ADRs avoid that word.
- **Mini-app host**: the object in the client that runs one open instance
  (ADR-009). "Client" means the Soliplex app as a whole.

### 1.1 Prior art: haiku.love

Yiorgis's experiment, `haiku.love` (his own repository, TypeScript and
Python), has already worked out most of a single-screen version and
specified it in `docs/app-contract.md`. An app there is:

- `data`, one JSON object holding the app's state;
- `components`, one A2UI 1.0 surface whose inputs bind to that state;
- `handlers`, Monty Python source per event, `handle(state, event)` returning
  the new state;
- `grants` (files, fetch to listed origins, `complete`), where a function
  the app is not granted does not exist in its handlers, and file calls
  without the grant raise `PermissionError`;
- starting `files` and a `start` hook.

Four components extend the A2UI basic catalog: Chart, Map (OpenStreetMap),
FileUpload, FileDownload. The chat agent reads the app's layout and data and
drives it with scripted steps (`fill`, `press`, `upload`, `pick`). A
conformance suite (`tests/apps/`, `evals/reference/`) holds apps with
scripts and expected results. Its Python backend validates each app in
Monty and can play scripts against it.

What it does not have, and we need: more than one screen, Python split
across modules, a relational store, tools the model can call by name, and a
notion of who owns an app and its data.

### 1.2 Where this meets the existing A2UI integration

`soliplex_a2ui` (#766, and #769 still in review) draws surfaces the agent
sends inside a conversation. Their actions go back to the model as the next
run's `forwardedProps`, and #769 will freeze the surfaces of past turns. A
mini-app is the opposite on both counts: its actions run local handlers
without a model round trip, and it stays live for as long as it is open.
The renderer is shared; the action route and the lifecycle are not.

## 2. Decision

A mini-app is a **package**: one JSON document, written against a declared
format (`soliplex.miniapp/1.0`, ADR-012), that declares everything the app is
and may do. The mini-app host (ADR-009) runs it. The package is immutable
once built; each change makes a new version with a new content hash.

```jsonc
{
  "format": "soliplex.miniapp/1.0",
  "name": "Site survey",
  "description": "Record survey sites on a map, with notes and photos.",
  "pages": {
    "main":   { "title": "Sites",  "components": [ /* A2UI, rooted at root */ ] },
    "detail": { "title": "Site",   "components": [ /* ... */ ] }
  },
  "start": "main",
  "state": { "sites": [], "picked": null },
  "modules": {
    "lib":   "def row_to_place(r): ...",
    "sites": "def add(state, event): ...\ndef delete(state, event): ..."
  },
  "handlers": { "add_site": "sites.add", "delete_site": "sites.delete" },
  "hooks": { "start": "sites.load" },
  "database": {
    "migrations": [
      "CREATE TABLE sites (id INTEGER PRIMARY KEY, lat REAL, lng REAL, note TEXT)"
    ]
  },
  "tools": [
    {
      "name": "list_sites_near",
      "description": "Sites within a radius of a point.",
      "parameters": { /* JSON Schema */ },
      "function": "sites.near",
      "effect": "read"
    }
  ],
  "permissions": { "files": true, "network": ["https://api.example.org/v1/forecast/"] },
  "confirm": { "delete_site": "always" },
  "files": { "README.txt": "..." },
  "tests": [ { "name": "add a site", "steps": [ /* ... */ ], "expect": { /* ... */ } } ]
}
```

The app's **identity, version, level and provenance** are not in the
package. The registry (ADR-011) holds them, so an author cannot claim them.

## 3. The Decisions, by Axis

### 3.1 One JSON document, not a directory

The builder is a model, and models produce and edit one structured document
more reliably than a tree of files; haiku.love's evals were run on that
shape. One document also has one obvious content hash: SHA-256 over its
canonical form (RFC 8785, JSON Canonicalization Scheme). The export archive
(ADR-011) wraps the document; it does not replace it.

### 3.2 Pages: several A2UI surfaces, one shared state

Each page is one A2UI 1.0 surface rooted at `root`, its inputs bound into
`state` with A2UI 1.0's data binding. haiku.love writes bindings as
`{"@path": ...}`; whether `soliplex_a2ui`'s strict validation accepts that
form, or the package must use the spec's own form, is to be checked before
the schema is fixed.

A page is a surface the mini-app host feeds, not one that arrives as a
conversation activity: after each committed call, the host sends the new
`state` to every page's surface. A handler moves between pages by calling
the host function `navigate(page, params)`; the host applies it after the
handler commits, and `params` appear at `/page/params` in `state`. A handler
that raises navigates nowhere.

`navigate` is always present: moving between the app's own pages sends no
data out of the instance and needs no permission.

### 3.3 Python: modules composed by the host, handlers named by reference

`modules` maps a module name to Monty source. `handlers`, `hooks` and `tools`
name a function as `module.function`. A handler's signature stays
haiku.love's, `def f(state, event)`, returning the new `state`.

We have not confirmed that Monty imports one user module from another. The
contract does not depend on it: the mini-app host runs each function with
the `lib` module's source prefixed to its own module's, and validation
refuses a name defined in both. If Monty gains module imports, the host
switches to them and no package changes.

Every call starts from a fresh interpreter (ADR-009 §3.2), so a module-level
variable never carries anything from one call to the next.

### 3.4 Three stores, with different lifetimes

| Store | Holds | Lifetime | Bound by A2UI |
| ----- | ----- | -------- | ------------- |
| `state` | What the pages show: drafts, the current selection, a list loaded for display | One open session of the app; rebuilt by the `start` hook | Yes |
| Database | The app's records | The instance's lifetime | No; handlers read it into `state` |
| Files | Uploaded or generated documents | The instance's lifetime | No |

`state` is a view model and the database is the truth. This keeps
haiku.love's pure-function shape for the screen while giving CRUD apps a
store that survives a restart and can be queried.

A handler call is **atomic across all three**: it runs in one database
transaction, and if it raises or is denied, the transaction rolls back, file
writes are discarded and `state` is left as it was (ADR-009 §3.2).

`state` also carries a sensitivity level (ADR-010 §3.5): what the model
types into it raises it, so data cannot be laundered through the screen.

### 3.5 The database is declared as ordered migrations

`database.migrations` is a list of SQL scripts. The instance's **migration
count** is the number applied; the mini-app host keeps it outside the
database file, where no SQL can change it. A new version of the app may
only append migrations; editing or removing one already published is
refused. This is what lets an app be updated without losing the data its
users have entered (ADR-011 §3.5).

Handlers query the database with free SQL through host functions (ADR-009
§3.1). ADR-010 §3.7 sets out a stricter alternative, named queries, for
discussion.

### 3.6 Tools: functions the model can call by name

Each entry in `tools` exposes one Python function to the model, with a
description, a JSON Schema for its arguments and an `effect` of `read` or
`write`. The function is `def f(state, args)`: it sees `state` but cannot
change it, and returns JSON to the model. It runs exactly like a handler
(same transaction, same confirmation rules), and its declared `effect` is
checked against what it does (ADR-009 §3.2).

The model also gets three general tools for each open instance, named per
instance like the app's own:

- `<instance>_on_screen`: the current page's outline and `state`, with
  `state` cut to a size limit. haiku.love cuts its data at 4000 characters
  and puts the outline in the agent's instructions; here the model reads an
  app only through this tool, so every read is a tool result the backend
  can attribute (ADR-010 §3.5).
- `<instance>_use`: haiku.love's scripted steps, extended with `navigate`.
- `<instance>_change`: asks the builder for a new version.

The client never gives the model a tool that runs arbitrary Python or SQL.
A generated tool can still pass its arguments into a query; under free SQL
only a reviewer can catch that (ADR-010 §3.7).

**On the wire, a tool is plain AG-UI, with no adapter anywhere.** The client
advertises each tool as an AG-UI `Tool`: `name`, `description` and
`parameters`, with `metadata` left empty; `function` and `effect` stay on
the client. The backend's AG-UI endpoint passes client tools to pydantic-ai
unchanged; pydantic-ai's adapter (2.71, as the backend pins it) copies those
three fields into a `ToolDefinition`, and an OpenAI-compatible server
receives them as a function tool. That holds only if every tool meets these
rules:

- **The name** matches `[a-zA-Z0-9_-]{1,64}`, OpenAI's rule. pydantic-ai
  does not check it on client tools; a bad name reaches the model's server,
  which rejects the whole request. The client's validator is therefore the
  guard, and a backend check before the run (ADR-009 §4) the second one.
  The client advertises `<instance>_<tool>`, where `<instance>` is a short
  id the backend assigns, unique in the deployment; ADR-010 §3.5 relies on
  it. The validator limits a tool's own name so the result fits.
- **No collisions.** pydantic-ai fails the whole run when two tools share a
  name. The instance prefix keeps app tools apart from each other and from
  the backend's.
- **The schema** is present and its root is `"type": "object"`, with no
  `anyOf` at the root.
- **The schema is strict-compatible** under OpenAI's rules: every property
  required (an optional one is a nullable required one),
  `additionalProperties: false`, no `default`, within OpenAI's nesting and
  size limits. pydantic-ai leaves strictness to each provider: OpenAI turns
  it on when a schema allows it, Gemini validates by default, Anthropic
  leaves it off, and the backend switches it off for vLLM. A schema that is
  strict-compatible means the same thing to every model, whichever applies.

**Reaching the agent needs two changes to `soliplex_agent`.** A
`SessionExtensionFactory` takes no arguments today, so an extension cannot
know which thread it serves or which instance is open there; and the session
reads extension tools before the extension attaches. The factory must
receive the thread, and an extension must be able to supply its tools for
that thread. A session is built for every message sent, so an app opened
during a conversation contributes its tools from the next message on.

### 3.7 Components come from the catalog, never from the app

Flutter cannot load code at run time, and it should not: app-supplied
rendering code would end the "apps are data" argument. The package's format
(ADR-012) names the catalog, and the app uses only its components. Format
1.0's catalog is the A2UI basic catalog plus ports of haiku.love's Chart,
Map, FileUpload and FileDownload. A data table bound to a list in `state` is
the obvious next addition for CRUD.

A component that needs a capability (a file picker, location) declares it
in the catalog, and validation refuses the component in an app without the
matching permission. A component that loads anything from the network
(Image, Video, AudioPlayer, Map tiles) sends data out like `fetch`, and
loads only through the backend's proxies (ADR-009 §3.5).

### 3.8 An app is a resource of its own; the thread is where it came from

An app is not owned by the thread that built it, nor by a room.

- **Definition and instance are separate.** A definition is a package
  version. An instance is one user's running copy: its database, its files
  and the permissions that user granted. Installing creates an instance
  with an empty database; whether data can ever be shared is open (ADR-011
  §3.6).
- **The thread is provenance.** The registry records the thread, the user
  and the builder's model that produced each version. Deleting the thread
  does not delete the app.
- **Rooms group apps; they do not own them.** This follows the direction in
  which rooms become groupings and databases become resources of their own,
  with no isolation enforced at room level. An app's database is one of
  those resources, which is what lets the sensitivity of data (ADR-010) and
  the sharing of data (ADR-011) attach to the database rather than to a
  room.
- **An instance belongs to one server.** The client can connect to several
  Soliplex servers. An instance belongs to the deployment whose registry its
  app came from, and that deployment's formats, policy and levels govern it.

A thread-owned app was rejected because the tools people build outlive the
conversation that built them: users return to the app, not to the chat. A
room-owned app was rejected because it reinstates per-room ownership.

### 3.9 Validation is deterministic and runs before anything else

The client refuses to run, and the registry refuses to store, a package
that:

- names a format the client does not support or the deployment has not
  enabled (ADR-012 §3.4);
- does not match its format's schema, has unknown fields, or uses a feature
  newer than the minor it declares (ADR-012 §3.8);
- fails strict A2UI validation on any page, places a component twice, or
  uses a component outside its format's catalog;
- has an action, hook or tool naming a function that does not exist;
- has a module that does not load in Monty, or that fails `Monty.typeCheck`
  against the host functions its permissions define;
- uses a component or a host function its permissions do not grant;
- has a tool whose name or schema breaks §3.6;
- changes or removes a published migration;
- leaves, after its migrations, a table whose primary key can hold NULL, a
  table without a primary key, or a virtual table. This is checked on the
  resulting database through `PRAGMA table_info`, not by reading the SQL; an
  `INTEGER PRIMARY KEY` qualifies, since it is the rowid and cannot be NULL.
  ADR-009 §3.3 explains why;
- fails any of its own `tests`.

The tests use haiku.love's script format, extended with `navigate` and with
expectations on database rows. Host functions that reach outside the
instance (`fetch`, `complete`) answer from fixtures the test declares, as
haiku.love's do; running tests never sends anything anywhere. A generated
app ships with its tests; the builder writes them alongside the app, and an
app without tests cannot be shared or published (ADR-011 §3.1).

### 3.10 The contract's home

This ADR describes the contract as the frontend needs it. The backend owns
the builder, so once the contract is accepted, its canonical form (JSON
Schema and the conformance suite) moves under the backend's standards, and
this ADR points to it. haiku.love's conformance apps are the starting
suite.

There will be two validators: the backend's, in Python, which decides what
the registry stores, and the client's, in Dart, which decides what runs.
Because validation includes running the tests, the backend's validator is a
second runtime for packages, with Monty, SQLite and a script player per
format major; haiku.love's Python side is its starting point. The backend's
is the reference. The client's must agree with it on every case in a shared
suite of valid and invalid packages, which CI runs on both sides; a
disagreement is a bug in the client's.

## 4. Consequences

- **Easier.** A reviewer reads one document to know everything an app can
  do. Two runtimes (the client, and the backend's validator) are tested
  against the same suite.
- **Harder.** The builder must produce more than haiku.love's builder does:
  pages, migrations, tools, tests. First-build success with small models
  will drop, and haiku.love's eval harness is how we measure by how much.
- **Bound.** The backend team (builder, registry, validator), and
  `soliplex_agent` (§3.6).
- **Enforced by** the validator in §3.9, run by the client before it runs a
  package and by the backend before it stores one.

## 5. Known Limitations and Open Questions

- Whether Monty supports imports between user modules (§3.3).
- Whether the WASM and native Monty engines agree closely enough. dart_monty
  lists known differences (`int % float`); the conformance suite must run on
  both.
- haiku.love pins `pydantic-monty` 1.6 and dart_monty 0.18 tracks `monty`
  v0.0.18. The backend validates in one and the client runs the other, so
  the two must be mapped and kept in step.
- Whether `state` survives closing the app (haiku.love's exported page keeps
  it in `localStorage`) or is always rebuilt by `start`. This ADR assumes
  rebuilt. It is a rule a format major fixes (ADR-012 §3.1), so it must be
  settled before format 1.0 ships.
- The binding syntax (§3.2) and the data table component's shape.

## 6. Migration

None: no mini-app code exists in this repository yet.

## 7. Alternatives Considered

| Alternative | Why rejected |
| ----------- | ------------ |
| Keep haiku.love's contract unchanged | One screen and one JSON object of state do not cover CRUD or GIS at the size our users mean. |
| Run haiku.love's TypeScript apps in a WebView | A second runtime to approve and confine, outside the design system, and a web view inside the web build. |
| A directory of files as the canonical form | Harder for a model to produce and edit, and no single obvious hash. |
| Apps that bring their own components | Flutter cannot load code at run time, and if it could, the client could no longer be approved once. |
| App owned by its thread | Apps outlive their conversations. |
| App owned by its room | Reinstates per-room ownership, which the resource model is moving away from. |
| Navigation as a field in the handler's return value | Collides with any app whose state has a field of that name; a host function does not. |
| Unprefixed general tools (`app_on_screen`) | Collide with any backend tool of that name, which fails the run, and cannot be attributed to an instance's level. |
| The app outline in the agent's instructions | Puts app data in front of the model without a tool result the backend can attribute. |
