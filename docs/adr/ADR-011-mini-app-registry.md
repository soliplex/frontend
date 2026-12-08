# ADR-011: One Mini-App Registry per Deployment — Versions Pinned by Hash, Shared by Visibility, Approved by People

- **Status:** Proposed
- **Date:** 2026-12-08
- **Authors:** William Karol Di Cioccio
- **Supersedes:** —
- **Superseded by:** —
- **Related:** ADR-008 (package), ADR-009 (sandbox), ADR-010 (information
  control), ADR-012 (format versions)

---

## 1. Context and Problem Statement

Mini-apps are meant to be shared. A tool one person builds should reach the
colleagues who need it without each of them building it again, and without
the months an ordinary piece of software takes to approve. The registry is
where that happens, and also where it could go wrong: sharing is how one
person's unreviewed app reaches everyone, and how one person's data could
reach people it should not.

This ADR is the most speculative of the five. Nothing here exists yet, on
either side. It records a starting position so the other ADRs have
something to point at. Terms (*package*, *instance*) are ADR-008's.

Two facts are settled:

- **One registry per deployment, not federated.** A deployment usually
  serves one customer organisation. Apps do not travel between deployments
  except by export and import.
- **Export and import exist.** As in haiku.love, a user can download an app
  as a file; unlike haiku.love, another user or another deployment can
  load it back.

## 2. Decision

The registry is a Soliplex-owned database on the backend, separate from the
rooms' and threads' storage, one per deployment. It stores app definitions
(ADR-008's packages) and a record of each instance: who has it, which
version, what they granted, and its level. It never stores an instance's
data, which lives where ADR-009 puts it.

```text
App (id, owner)
 └─ Version (number, format, content hash, package, level, provenance, review state)
      └─ Instance record (id, user, granted permissions, database level)
```

- A **version** is immutable and named by its content hash.
- **Visibility** decides who can find and install an app.
- **Review** decides whether a version may be visible beyond its owner's
  chosen people. An approval binds to a hash.
- An **instance** pins one version and moves to another only when its user
  accepts the update.

## 3. The Decisions, by Axis

### 3.1 Versions are content-addressed and immutable

Each version stores the package, its format (ADR-012), its SHA-256 over the
canonical form (ADR-008 §3.1), a sequential number within the app, its
level (§3.2), and provenance written by the backend, not the author: the
user, the thread, the builder's model, the version it was built from, and
the time.

A version's number belongs to the app and its format to the contract: an
app's version 7 can be in a different format from its version 6 (ADR-012
§3.7). The registry keeps the two apart everywhere, including in the UI.

The backend validates every version with its format's validator before
storing it, its tests included, run against fixtures and never against the
network (ADR-008 §3.9), and refuses a format the deployment has not
enabled. A version without tests can be kept private, but cannot be shared
or published.

A version is never edited. Withdrawing one (§3.7) marks it; it does not
delete it, so the audit trail can always name what ran.

### 3.2 Visibility

| Visibility | Who can find and install it | Review needed |
| ---------- | --------------------------- | ------------- |
| Private | The owner | No |
| Shared | Named users and groups, through the same access rules rooms use | Deployment's choice; default no |
| Deployment | Everyone in the deployment | **Yes** |

The owner chooses visibility. Widening it never widens an existing
instance's permissions; it only lets more people install.

Sensitivity applies here too. A definition can carry data: initial
`state`, starting files, rows its migrations insert, and its tests'
expected values. Each version therefore has a level (ADR-010 §3.5): the
higher of the conversation that built it and the version it came from. It
can be shared only with people who may receive that level, and exported
only under the export ceiling. Sharing data (§3.6) is limited the same way.

### 3.3 Review binds a person to a hash

A deployment names who may review (an administrator role, or a group the
deployment chooses). A reviewer approves a **version**, by hash, after
reading its behaviour summary (ADR-010 §3.4), its permissions, its
migrations, its tests and its code: modules and pages. The registry shows
the reviewer the difference from the last approved version, code included.

A new version of an approved app starts unreviewed. Until it is approved,
instances outside the owner's circle stay on the approved version.

No model reviews. A model may help a reviewer read, for example by
explaining a handler, but the registry records only a person's decision.

### 3.4 Installing

Installing needs a client that supports the version's format. The list
shows apps the client cannot run, marked "needs a newer Soliplex", rather
than hiding them.

Installing creates an instance from a version: the user reads the behaviour
summary and grants the permissions (ADR-010 §3.1), the backend assigns the
instance's short id (ADR-008 §3.6) and records the grant, and the client
creates an empty database and runs the migrations (ADR-009 §3.2). The
database's level starts at the higher of the version's level and the
deployment's default, or higher if the user picks (ADR-010 §3.5).

### 3.5 Updating

When a newer version the user may install exists, the instance offers it.
The update shows what changed in the behaviour summary, and whether the
code changed (ADR-010 §3.4); any widened permission, and any code change,
needs the user's consent before the update applies. An update that moves
the app to a new format major is an update like any other (ADR-012 §3.7);
its dialog says the app moves to a new format.

Migrations are where data is most easily lost, and they are allowed to
change the schema, so they get their own check. The client copies the
database, then runs the new migrations in one transaction with a session
attached and the row count of every table noted before. The update dialog
then shows what the migrations would do (rows deleted, tables dropped and
how many rows they held) before the user commits.

The copy holds the instance's data, so it is kept with the instance, at its
level, within a storage limit, until the user discards it; it is never
deleted silently.

Going back to an older version is allowed only to a version that could be
installed now (not withdrawn, approved where approval applies, in an
enabled format) and that declares no fewer migrations than have run.

### 3.6 Sharing data (open)

By default, installing an app gives the user an empty database: sharing an
app shares its definition, never its data.

There is a request to let an owner share data too, as a toggle. It is not
decided. If it is adopted, the likely shape is:

- the instance's database becomes a shared database resource, in the same
  model as other databases, with its own access list;
- it needs a copy on the server, which ADR-009 §5 already names as an open
  question for other reasons;
- the database's level limits who may be given access, which needs the
  model of who may see which level (ADR-010 §5);
- concurrent writers need a rule (last writer wins, or the server orders
  transactions).

### 3.7 Withdrawal

Two kinds of withdrawal, with different effects:

- **By the owner.** The version can no longer be installed. Existing
  instances keep running it and are offered the newest version.
- **For cause, by a reviewer or administrator.** The version can no longer
  be installed **or run**. A client checks the registry when it opens an
  instance, and an open instance is closed when the client learns of the
  withdrawal. The user is offered the newest approved version; their data
  stays.

A whole format can be stopped too. A deployment **disables** a format, and
every version in it stops being installable or runnable at once, with the
same checks as a withdrawal for cause. This is the response to a hole found
in a sandbox itself rather than in one app. Retiring a format (ADR-012
§3.6) is the planned, slower path. Before disabling a format, the
deployment sees the per-format report of apps and instances it would stop.

When the registry cannot be reached, a client runs a version only if its
last successful check is within a window the deployment sets, and refuses
after that. In a regulated deployment, being able to stop a version
everywhere matters as much as being able to approve one.

### 3.8 Forks

"Change this app" in a conversation produces a new version when the user
owns the app, and a **fork** otherwise: a new app, owned by the user, whose
provenance names the version it came from. A fork starts private and
unreviewed, whatever its origin's state, and keeps at least its origin's
level (§3.2).

### 3.9 Export and import

Export produces an archive:

```text
site-survey.miniapp.zip
├─ miniapp.json          the package (ADR-008)
├─ provenance.json       informational only
├─ level.json            the level, signed by the backend over the archive's hash
└─ data/                 only if the user chose to include data
   ├─ database.sqlite
   └─ files/...
```

- **Exporting data is data leaving the system.** It is on ADR-010's floor
  (always asks), is refused when the level is above the deployment's
  ceiling for exports, and is audited. The archive's level is the higher of
  the version's and, when data is included, the database's.
- **An import is untrusted.** A package in a format the deployment has not
  enabled is refused, with the format named. Otherwise the backend
  validates the package as if newly built (ADR-008 §3.9), recomputes the
  hash, and stores it as a new private, unreviewed app owned by the
  importer. Its provenance file and any approval it had elsewhere are kept
  for reference and given no weight.
- **An import keeps its level.** An archive signed by this deployment keeps
  its signed level; any other starts at the deployment's import minimum.
  The importer can raise either, never lower it (ADR-010 §3.5).
- **An imported database file is never opened as it is.** It could bring
  triggers, views, tables the session cannot track, or a damaged file. The
  client builds a fresh database from the package's migrations, then copies
  the rows of the declared tables across, through the same checks as any
  write.

haiku.love's static-site export, which runs an app in a browser alone, is
not carried over: it would run the app outside every control in ADR-010.

### 3.10 The backend's surface, in outline

| Route (sketch) | Purpose |
| -------------- | ------- |
| `GET /v1/apps` | Apps the caller can see, with their latest visible version |
| `POST /v1/apps` | Store a new app from a package (validated) |
| `POST /v1/apps/{id}/versions` | Store a new version |
| `PATCH /v1/apps/{id}` | Visibility, name |
| `POST /v1/apps/{id}/versions/{n}/review` | Approve or reject, by a reviewer |
| `POST /v1/apps/{id}/versions/{n}/withdraw` | Withdraw |
| `POST /v1/apps/import`, `GET /v1/apps/{id}/versions/{n}/export` | Archives |
| `POST /v1/instances`, `PATCH /v1/instances/{id}` | Install, grant, update, level |
| `GET /v1/apps/formats` | Enabled formats, each with its lifecycle state (ADR-012 §3.6) |
| `GET /v1/apps/formats/{major}/usage` | Apps, versions and instances on a format, for administrators |
| `POST /v1/apps/revalidate` | Rerun validation and tests over stored versions after a rule tightens, and report which now fail (ADR-012 §3.2) |

The backend team owns the real shape; this table exists to show the
frontend's needs.

## 4. Consequences

- **Easier.** One place to find an app, to know who approved what, and to
  stop a bad version or a whole format.
- **Harder.** Review is a human bottleneck by design, and reviewers read
  code. A deployment that wants speed keeps most sharing at "Shared", where
  review is optional.
- **Bound.** The backend: the registry's storage and routes, validation,
  instance records, archive signing, the reviewer role. Deployers: who
  reviews, and whether "Shared" needs review.
- **Enforced by** the backend refusing unvalidated packages, installs of
  unapproved deployment-wide versions, withdrawn versions and disabled
  formats; and the client refusing to run a withdrawn version or a disabled
  format.

## 5. Known Limitations and Open Questions

- Sharing data (§3.6), pending discussion with the team.
- Where the registry's list lives in the UI (lobby, side panel, both): for
  the mockup.
- Whether a deployment can require review for "Shared" as well.
- Discovery beyond a list: search, tags, the thread labels' catalogue.
- Whether an instance can outlive its app being deleted by the owner
  (likely yes, read-only, as data the user still owns).

## 6. Migration

None.

## 7. Alternatives Considered

| Alternative | Why rejected |
| ----------- | ------------ |
| A registry shared across deployments | Deployments serve separate organisations that cannot reach each other. |
| Mutable versions | An approval could no longer say what it approved. |
| Store apps in the room or thread storage | Contradicts ADR-008 §3.8: apps are resources of their own. |
| Sharing an app shares its data | Turns every share into a data disclosure. |
| Trust approvals carried in an imported file | Anyone can write such a file. |
| Trust a level written in an archive without a signature | Anyone could lower it by editing the file. |
| Review only the behaviour summary | The same permissions can carry new behaviour; only the code shows it. |
| Keep haiku.love's static-site export | Runs the app with none of ADR-010's controls. |
