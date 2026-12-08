# Mini-Apps Delivery Plan

- **Status:** Draft, for discussion
- **Date:** 2026-12-08
- **Owner:** William Karol Di Cioccio
- **Design:** ADR-008 (package), ADR-009 (sandbox), ADR-010 (information
  control), ADR-011 (registry), ADR-012 (format versions), ADR-013 (side
  panel), ADR-014 (outside a room)

This plan orders the work the seven ADRs describe into milestones that each
end in something that runs and can be shown. It says what each milestone
delivers, who it needs, what it depends on, and when it is done. It gives
no dates: each owner estimates their own part once the ADRs have been read.

## 1. Principles

- **Risk first.** The first milestone answers the questions that could
  change the design: whether the tools reach the model with no adapter, how
  Monty behaves on each platform, and whether SQLite can hold a transaction
  open across a dialog. Nothing is built on an unverified assumption.
- **Every milestone runs.** Each ends in a demo on a real client against a
  real backend, not in a pile of unconnected parts.
- **Safety is not a later milestone.** The confirmation floor, the
  client-drawn dialog and default deny (ADR-010 §3.1–§3.3) arrive with the
  first app that can change anything. What arrives later is only what
  depends on backend work: sensitivity levels and the paths out of the
  instance.
- **Format minors follow capabilities.** Each capability that changes what
  an app can do ships as a format minor (ADR-012 §3.8), so apps built early
  keep running as later ones arrive.
- **One branch first, repositories later.** All work starts on an
  experimental branch of the frontend repository. Backend pieces move to
  the backend repository when their milestone needs a running server, and
  the contract (ADR-008 §3.10) moves under the backend's standards once
  accepted.

## 2. Scope of format 1, by minor

| Format | Adds | Needs from the backend |
| ------ | ---- | ---------------------- |
| **1.0** | Pages and `navigate`; JSON `state` that persists; files; app tools and the three general tools; the confirmation floor; Chart, FileUpload, FileDownload | Instance ids, the pre-run tool check, the builder, a minimal registry |
| **1.1** | SQLite: migrations, `db_query` / `db_execute`, changeset confirmations, undo log, migration preview | None beyond 1.0 |
| **1.2** | Data leaving the instance: `fetch`, `complete`, media through the proxy, Map | Sensitivity levels, the proxies, the tile proxy, audit |

The cut between 1.0 and 1.1 removes SQLite from the first release. That
cut is cheap to reverse and buys the most: most of the open technical
questions (an isolate and a web worker for SQLite, OPFS, the commit filter,
sessions, interrupting long queries) belong to it. Without a database:

- **`state` is the app's data, so it persists.** This settles the open
  question in ADR-008 §5, for every 1.x minor: an app with a database (1.1
  and later) uses its `start` hook to refresh the persisted `state`.
- **Confirmations come from comparing `state` before and after a call.** A
  removed list item or key is a delete and asks first; the preview shows
  the difference, and undo keeps the previous `state`.
- **haiku.love's conformance apps apply almost unchanged**, since its
  contract has no database either.

The cut between 1.1 and 1.2 keeps every path out of the instance behind the
backend work that makes it safe. A 1.0 or 1.1 app cannot send data
anywhere except to the model, through its tools.

**Further cut, only if needed: a single page.** If 1.0 must ship sooner
still, it can allow only the `main` page, and 1.1 then adds pages, moving
SQLite to 1.2 and egress to 1.3. The package keeps the `pages` map from
the start, holding one page, so lifting the limit is a relaxed validation
rule and nothing more. This buys little, since pages are among the
cheapest parts; it is a fallback, not the plan.

## 3. Milestones

### M0. De-risking, and the ADRs out for review

Runs in parallel tracks. Nothing here ships.

| Track | Work | Answers |
| ----- | ---- | ------- |
| Review | Send ADR-008 to ADR-012 to their reviewers (§5) | Whether the design holds for the people who must build it |
| Tool round trip | One hard-coded client tool with an instance-style name, through a `SessionExtension`, against backend `main`; an unprefixed name colliding with a backend tool; a call outliving the 60 s tool timeout | That app tools reach the model with no adapter (ADR-008 §3.6), what a collision does, how timeouts behave |
| Monty | A handler calling a flat host function that awaits a long `Future`, on Android, iOS and Chrome; a fresh interpreter per call; the web worker under the deployed content security policy; the WASM download size | The engines' time-limit behaviour (ADR-009 §5), `sandbox: true` cost, `worker-src blob:` |
| Contract | Map haiku.love's `pydantic-monty` 1.6 to dart_monty's `monty` v0.0.18; confirm the A2UI binding form `soliplex_a2ui` accepts | ADR-008 §5's version and binding questions |
| Mockup | The side panel, the confirmation dialog, the behaviour summary, the app list, in the mockup harness | What the user sees, before code fixes it |

**Done when** each track has a written answer, and every answer that
contradicts an ADR has become an edit to that ADR.

### P. The side panel as a stack (ADR-013)

Frontend only. Starts during M0, after the open PDF viewer pull requests
(#790 and #791) land or are rebased onto it; useful on its own, before any
mini-app.

- `SidePanelLayout` from `feat/side-panel`, with the per-thread stack, its
  rules (ADR-013 §3.2) and in-memory view state, in a store under
  `lib/src/stores/`.
- The catalog: the room's documents (today only on the info page), cited
  documents.
- Every PDF opener (citations, workspace files, the info page) pushes onto
  the stack.
- The entry-type contract, with the PDF as its first type.

**Done when** opening a citation over a document and pressing back returns
to the document at its page; switching threads and back restores each
stack; the phone back gesture pops before it closes.

### M1. A running app, without the model (format 1.0 runtime)

Frontend only.

- `packages/soliplex_miniapp`: the format reader, the 1.0 package model and
  schema, the validator (ADR-008 §3.9, without the database rules), the
  mini-app host: a fresh interpreter per call, host functions present only
  when granted, files staged until commit, `state` compared before and
  after each call, `state` saved per instance.
- The confirmation service and the client-drawn dialog (ADR-010 §3.3), with
  the floor for format 1.0: deletes in `state`, file overwrites, downloads,
  opening an address.
- `lib/src/modules/miniapps`: the mini-app entry type in the side panel
  (P), rendering pages through `soliplex_a2ui`, with actions going to the
  mini-app host; `navigate`. The inspector's App and Source tabs (ADR-013
  §3.5).
- Packages loaded from a file or hard-coded, in development builds only
  (ADR-014 §3.3); no builder, no registry yet.
- The conformance suite: haiku.love's apps ported to format 1.0, plus our
  own for pages and for every refusal; on the VM and in Chrome, in CI.

**Done when** a hand-written CRUD-style app on JSON state runs in the side
panel on Android, iOS and the web, and its Source tab shows the exact
package with its hash; a delete asks first and Deny leaves
everything as it was; the conformance suite passes on both engines.

### M2. The model uses the app

Frontend, with a small backend part.

- `soliplex_agent`: extension factories receive the thread; an extension
  supplies its tools for that thread; a tool's timeout pauses while a person
  is being asked (ADR-008 §3.6, ADR-009 §3.2).
- The app's tools and `<instance>_on_screen`, `<instance>_use`, advertised
  per instance, with the wire rules checked by the client's validator.
- Calls started by the model carry the model's origin, including handlers
  their steps fire, and every write or request out they start asks.
- **Backend:** short instance ids; a run-input fixup (`RUN_INPUT_FIXUPS`)
  that checks client tool names and schemas before a run.

**Done when** in a conversation the model reads an open app, fills and
presses through it, and calls its tools; a write the model starts asks the
user; a malformed or colliding tool is refused before the run instead of
failing it.

### M3. Apps built from a conversation (format 1.0 complete)

Backend-led.

- **Backend:** the builder agent, generating format 1.0 packages with their
  tests and asking about sensitive behaviour while it builds; the Python
  validator, running the tests against fixtures (ADR-008 §3.10), starting
  from haiku.love's Python side; a minimal registry: store a version by
  hash, fetch it, private visibility only; instance records.
- **Frontend:** `<instance>_change`; the client receives a built package
  and installs it; the behaviour summary at install (ADR-010 §3.4); the
  app's card in the conversation.
- **Decision needed:** how a built package travels to the client, and how
  `<instance>_change` reaches the builder, in their own ADR.

**Done when** a user asks for an app in a conversation, approves its
behaviour summary, uses it, and asks for a change that arrives as a new
version with a "code changed" consent.

**Format 1.0 can be released to users here, under one condition.** Without
sensitivity levels (M5), app data reaching the model is not tracked into
the conversation's level, so a thread other people can see could show it.
Until M5, mini-apps should be enabled only where that is acceptable: a
deployment with a single sensitivity level, or one whose administrators
accept it in writing.

### M4. A database (format 1.1)

Frontend, with the backend validator following.

- Spike first: SQLite in a native isolate and in a separately compiled web
  worker on OPFS, holding a transaction open across an awaited dialog;
  interrupting it; a second tab; a hand-written `COMMIT` refused.
- Migrations and the migration count; `db_query` / `db_execute`, prepared,
  one statement each; the connection locked down (ADR-009 §3.2); tables
  checked through `PRAGMA table_info`.
- Confirmations from the changeset; the undo log; the threshold per
  instance over a time window.
- Updates: the migration preview and the kept copy (ADR-011 §3.5).
- The backend validator gains SQLite and database expectations in tests.

**Done when** a CRUD app with a database survives a restart and an update
that adds a migration; every row of the ADR-010 §3.2 table has a passing
test.

### M5. Sensitivity levels and audit

Backend-led. Gates M6 and M7.

- **Backend:** a level on conversations, databases, definitions and
  archives (ADR-010 §3.5); the pre-run fixup raising a conversation's level
  from the instance tool calls in its messages; the deployment's default
  level, ceilings and import minimum; the durable audit record (ADR-010
  §3.8).
- **Frontend:** levels shown on the app, the side panel and the
  conversation; `state` taint from the model's steps; writing down refused.
- **Depends on** the decision to make sensitivity enforced rather than
  displayed (ADR-010 §1.2, §5), and a model of who may see which level.

**Done when** reading a higher-level app raises the conversation, a write
down is refused, and every confirmation and level change appears in the
audit record.

### M6. Data leaving the instance (format 1.2)

Backend and frontend.

- **Backend:** the `fetch` and `complete` proxies with haiku.love's
  protections, address-prefix grants and level ceilings; the media proxy;
  the tile proxy.
- **Frontend:** `fetch`, `complete`, media components through the proxy,
  the Map component; requests the model started ask first.

**Done when** a GIS app shows its sites on the Map through the tile proxy,
and a weather lookup goes through `fetch`; a request above its destination's
ceiling is refused and audited.

### A. Apps outside a room (ADR-014)

Frontend, with a small backend part. Follows M3, since it needs instances
and a registry.

- The lobby's Apps tab: the user's instances and installable apps; each
  instance opens full-screen in the inspector, without the agent; a route
  per instance.
- Offline use of installed instances: the deployment's offline policy
  cached per instance, the offline window, the audit queue and its limit,
  the checks on reconnection, offering instances at launch when no server
  answers.
- **Backend:** the offline policy per deployment and app; accepting late
  audit records.

**Done when** a user opens an installed app from the lobby; with the
network off, opens it at launch and uses it; and on reconnection the
queued audit arrives and a version withdrawn meanwhile is closed.

### M7. Sharing, review and export

Backend-led, with registry UI in the frontend.

- Visibility (shared, deployment), review by hash with the code diff,
  withdrawal for cause, offline windows, disabling a format (ADR-011).
- Export and import with signed levels; imports rebuilt from migrations.
- Forks.
- Data sharing only if the team decides for it (ADR-011 §3.6), which also
  needs the server-side copy of ADR-009 §5.

**Done when** an app built by one user is reviewed, published to the
deployment, installed by another, updated, and withdrawn, with each step
audited.

## 4. Dependencies at a glance

```text
M0 ─► M1 ─► M2 ─► M3 ══► release format 1.0 (with the M3 condition)
 P ──┘        │      ├─► A
              │      └─► M4 ══► format 1.1
              └────────► M5 ─► M6 ══► format 1.2
                          └──► M7
```

P runs beside M0 and gates M1. A runs beside M4. M4 and M5 can run in
parallel: one is client work on the database, the
other backend work on levels. M7 can start its registry UI during M5, but
cannot open sharing beyond the owner before M5 is done, since a definition
can carry data (ADR-011 §3.2).

## 5. People and reviews

| Who | Part | Reviews |
| --- | ---- | ------- |
| Frontend | `soliplex_miniapp`, the module, `soliplex_agent` changes, conformance | ADR-008, ADR-009, ADR-012 |
| Backend | Instance ids, fixup, builder, validator, registry, levels, proxies, audit | ADR-008, ADR-010, ADR-011, ADR-012 |
| Yiorgis | haiku.love's contract and conformance apps, the builder's prompts and evals | ADR-008, ADR-009, ADR-010 §3.4 |
| Design | The mockup in M0, the dialogs, the summary, the registry list | ADR-010 §3.3–§3.4 |
| Security / compliance | The threat model and the floor | ADR-010 |
| Product | Scope cuts, the M3 release condition, data sharing | §2, §3 |

Each ADR is accepted, and moves to `Accepted`, in the pull request that
implements it, per `docs/adr/README.md`.

## 6. Decisions this plan needs

| Decision | Needed by | Owner |
| -------- | --------- | ----- |
| Format 1.0 without SQLite, as §2 proposes | Before M1 | Product, frontend |
| Single-page fallback, if the first release must come sooner | Before M1 | Product |
| `state` persists in format 1 | Before M1 | Frontend (follows from the first decision) |
| How built packages reach the client and how `<instance>_change` reaches the builder | Before M3 | Backend, frontend |
| Where mini-apps may be enabled before levels exist | Before releasing 1.0 | Product, security |
| Sensitivity enforced, and who may see which level | Before M5 | Product, security, backend |
| Free SQL or named queries (ADR-010 §3.7) | Before M4 | Team |
| Data sharing, and a server-side copy of app data | Before M7 | Product, backend |
| Headless mode: the three-way split of ADR-014 | Before A | Product (Alan) |
| How the client confirms the user offline | Before A | Security, product |

## 7. Risks

| Risk | Effect | Mitigation |
| ---- | ------ | ---------- |
| Small self-hosted models build worse apps under the stricter contract | Fewer working first builds | haiku.love's eval harness, run on each contract change; the builder's retry loop |
| The two Monty engines disagree, or their versions drift from the backend's | An app passes on one platform and fails on another | Conformance on both engines in CI; one pinned mapping between the Python and Dart Monty versions |
| WASM size and start-up on the web | Slow first open | Measured in M0; lazy loading of the mini-app code |
| Backend levels arrive late | 1.2 and sharing wait | M3's release condition lets 1.0 and 1.1 ship meanwhile |
| Confirmation fatigue | Users allow without reading | The floor targets what cannot be cheaply undone; the time-window threshold; undo for the rest |
| `soliplex_agent` changes ripple into the room | Regressions in ordinary chat | Changes behind the extension API, with the existing suite as the guard |
| Data held only on devices | Lost with the device or the browser's storage | The server-side copy question (ADR-009 §5) settled before M7 |

## 8. What can be shown early

- **After M0:** the mockup, and a short written result for each spike.
- **After P:** the side panel as a stack, with the room's documents one
  tap away; useful before any mini-app exists.
- **After M1:** a working app in the side panel on all three platforms,
  with a real confirmation.
- **After M2:** the model operating that app in a conversation.
- **After M3:** the whole loop, from a request in a conversation to an app
  in use.
