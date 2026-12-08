# ADR-012: Mini-App Format Versions — One Field Selects the Sandbox; Majors Run Side by Side, Minors Only Add

- **Status:** Proposed
- **Date:** 2026-12-08
- **Authors:** William Karol Di Cioccio
- **Supersedes:** —
- **Superseded by:** —
- **Related:** ADR-008 (package), ADR-009 (sandbox), ADR-010 (information
  control), ADR-011 (registry)

---

## 1. Context and Problem Statement

ADR-008 to ADR-011 describe the first form of a mini-app. It will not be the
last. Use cases will ask for capabilities this form does not have: new
components, new host functions, new sensors, perhaps a different state
model or a different way to call the database. Some of those changes only
add; others change what an existing package means.

Three things must survive that evolution:

- **Apps people rely on.** A CRUD app someone built and has fed data into
  for a year must keep working after a client release.
- **Approvals.** The argument for running generated apps is that the host is
  approved once and apps are data (ADR-008 §1). If a client release can
  change what an approved package does, the approval no longer says
  anything.
- **A design people can reason about.** Anyone reading a package, a
  reviewer or an implementer, should know from one field which rules apply
  to it.

There is a naming clash to settle first. ADR-011 already uses **version**
for an app's own revisions (version 1, 2, 3 of "Site survey"). This ADR
calls the new axis the **format**: which contract a package is written
against. An app's versions can move from one format to another.

## 2. Decision

Every package states its format in one field, the first thing any reader
looks at:

```jsonc
{ "format": "soliplex.miniapp/1.2", ... }
```

- **The major (`1`) selects the sandbox.** Each major is a separate
  implementation in the host: its own schema, validator, runtime semantics,
  host functions, catalog and conformance suite. A client carries every
  major the deployment allows, side by side. A package's major never
  changes under it.
- **The minor (`2`) selects the feature set within a major.** Minors only
  add: a component, a host function, an optional field. A host supporting
  `1.4` runs every `1.0`–`1.4` package exactly as its own minor defines.
- **The format alone decides what a package means.** Deployment policy,
  levels, withdrawals and ADR-010's safety rules can only restrict what a
  package may do, never change what it means. A format names its catalog;
  there is no separate catalog field.

## 3. The Decisions, by Axis

### 3.1 What a format fixes

A format is the whole contract a package is written against:

| Fixed by the format | Example of a change that needs a new major |
| ------------------- | ------------------------------------------ |
| Package schema and field meanings | `state` replaced by a different state model |
| Validation rules | A rule that would refuse packages the old rules accept |
| Handler, hook and tool semantics | Handlers receiving a different `event` shape |
| Host functions and their behaviour | `db.query` returning rows in a different form |
| The component catalog | A component's properties changing meaning |
| Permission names and what they grant | `network` granting by something other than address prefix |
| The Python behaviour the conformance suite pins | A Monty change that alters results |
| The test script format | A step whose meaning changes |

A minor may add any of these but change none of them. If the honest
description of a change is "the same field now means something else", it
is a new major.

### 3.2 What a format does not fix: safety

ADR-010's rules are the host's, not the format's. A confirmation floor that
tightens, a refusal that closes a hole, a new level check: these apply to
every format at once, including ones that are frozen. A security fix may
therefore break a package that relied on the hole. That is accepted: like
a narrowed policy or a withdrawal, it restricts what a package may do
without changing what it means. The registry reruns validation and tests
over stored versions after a tightening and reports which now fail
(ADR-011 §3.10), so their owners can be told.

The tool wire rules of ADR-008 §3.6 (names, root object schemas, strict
compatibility) are also host-wide: they come from the backend's agent
stack, not from any one format.

### 3.3 Majors are separate sandboxes over shared engines

In `packages/soliplex_miniapp`, each major is its own library behind one
interface, chosen by reading the format field:

```text
soliplex_miniapp/
  lib/src/format.dart          reads `format`, selects a sandbox, refuses unknown ones
  lib/src/v1/                  schema, validator, host, catalog for 1.x
  lib/src/v2/                  (later) the same for 2.x
  lib/src/shared/              confirmation service, levels, audit, undo log (ADR-010)
```

The engines underneath are shared. One client cannot load two builds of
Monty or two of SQLite: native symbols would collide, and the web would
download each twice. So a major promises behaviour, not an engine version.
Its conformance suite is the contract: an engine upgrade ships only when
every supported major's suite still passes, and a result that would change
is either fixed in the major's host code or is the reason for a new major.

The catalog is the same: each major names a catalog, and its components'
Flutter code may be shared as long as each major's catalog behaves as its
format says.

### 3.4 Reading the format field is frozen forever

The field's name (`format`), its place at the top level, and its shape
(`soliplex.miniapp/<major>.<minor>`) never change, in any major. A reader
of any age can always find out which rules a package claims, and say
clearly that it does not know them, rather than failing on a schema error
halfway through.

A host meeting a format it does not support refuses the package:

- an unknown major: "This app needs a newer Soliplex";
- a known major with a higher minor than the host has: the same message,
  since a minor's additions may be in use;
- a major the deployment has not enabled (§3.5): "This app's format is not
  enabled in this deployment".

It never runs a package under a format it was not written for.

### 3.5 Deployments enable formats

The unit of approval is a format major, and, for a deployment that wants
it, a minor. A regulated deployment can approve sandbox 1 and run it for a
year before it approves sandbox 2. The deployment's configuration lists the
enabled formats; the backend refuses to store, and the client refuses to
run, a package in any other. A deployment's newest enabled major is its
**current** one (§3.6), and the builder generates only in it.

### 3.6 Lifecycle of a major

| State | Install new | Run existing | Builder targets | Fixes |
| ----- | ----------- | ------------ | --------------- | ----- |
| Current | Yes | Yes | Yes | Features and security |
| Supported | Yes | Yes | No | Security only |
| Deprecated | No | Yes | No | Security only |
| Retired | No | No | No | None |

A major moves along this table by release and by deployment
configuration, never faster than one state per release. Retiring a major
closes, after a notice period the deployment sets, the instances that have
not moved; their data stays, and they can still move through §3.7. The
registry lists, per major, the apps and instances still on it, so a
deployment knows what retiring one costs before it does.

This is the planned path. A hole in a sandbox that cannot wait for it is
handled by disabling the format, which stops it at once (ADR-011 §3.7).

### 3.7 Moving an app to a new major

A move between majors is a new app version (ADR-011 §3.1), with all that
implies: validated, tested, reviewed if the app is shared widely, and
accepted by each user as an update, permissions diff included.

- **Deterministic upgraders first.** Each new major ships a converter from
  the previous major where one is possible: a pure function from package to
  package, with its own tests. Most moves should be mechanical.
- **The builder for the rest.** Where no converter exists, the builder
  regenerates the app from the old package in the new format, and the app's
  own tests, converted, decide whether it still does what it did.
- **Data is not migrated by a format move.** The database belongs to the
  instance (ADR-008 §3.8) and is changed only by the app's migrations.
  A format whose SQL rules differ ships the rules for checking an existing
  database against them.

Editing an app on a deprecated major ("change this app") produces a version
in the current major, through the same path.

### 3.8 Minors

- A package declares the lowest minor that has everything it uses. The
  validator refuses a package that uses a feature newer than its declared
  minor, so `1.2` really means "runs on any host with `1.2` or later".
- The builder declares the minor of the features it actually used, not
  simply the newest, so apps run on as many clients as possible during a
  rollout.
- A minor is still a host change, and a deployment that approves by minor
  sees it as one (§3.5).

## 4. Consequences

- **Easier.** Old apps keep running across releases. A reviewer knows from
  one field which rules apply. Large changes to the app model become new
  majors instead of compromises inside the old one.
- **Harder.** Every supported major is code we keep, test and fix: one
  conformance suite per major, run on both Monty engines (ADR-009 §3.9).
  Engine upgrades are gated on all of them. The number of supported majors
  needs a ceiling, which §3.6's lifecycle provides.
- **Bound.** The backend: a validator per major, enabled formats, the
  lifecycle, per-major reports. Deployers: which formats they enable. The
  builder: generating in the newest enabled format, declaring minors
  honestly, writing converters.
- **Enforced by** the format reader refusing unknown and disabled formats
  on both sides, the validator refusing features above the declared minor,
  and per-major conformance suites in CI.

## 5. Known Limitations and Open Questions

- **How many majors a client carries**, and whether the web build loads
  older majors' code only when an app needs it (deferred imports).
- **Whether security fixes can always be host-wide** (§3.2), or whether
  some will need per-major handling to avoid breaking every app at once.
- **Converters for data**, if a future major changes the database model
  itself (for example, a server-hosted database, ADR-009 §5).
- **A format check in the export archive's metadata**, so an archive can be
  identified without parsing the package.

## 6. Migration

None: no packages exist yet.

## 7. Alternatives Considered

| Alternative | Why rejected |
| ----------- | ------------ |
| No format field; the newest client defines what a package means | Every release could change approved apps, and old apps would break silently. |
| One integer, no minors | Every added component would need a new sandbox, or would be squeezed into the old one unannounced. |
| Separate fields for catalog, runtime and permissions | Several axes to combine and test; "which rules apply" stops having one answer. |
| Semantic version with patch numbers | Patches are host fixes, which ADR-010 applies to every format anyway (§3.2). |
| Bundle a Monty and SQLite build per major | Native symbols collide and the web would download each engine per major. |
| Freeze each major completely, safety included | Would keep known holes open in every old format. |
| Migrate apps to the new major automatically, without review | A format move can change behaviour; it is an app version like any other. |
