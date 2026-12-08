# ADR-014: Mini-Apps Outside a Room — an Apps Tab After Signing In, Offline Use of Installed Apps, No Loading Without a Server

- **Status:** Proposed
- **Date:** 2026-12-08
- **Authors:** William Karol Di Cioccio
- **Supersedes:** —
- **Superseded by:** —
- **Related:** ADR-003 (flavor), ADR-008 (package), ADR-010 (information
  control), ADR-011 (registry), ADR-013 (side panel)

---

## 1. Context and Problem Statement

ADR-008 §3.8 makes an app a resource of its own, owned by neither a thread
nor a room. Yet the only way ADR-009 offers to reach one is the side panel
of a conversation. A request has come to go further, as a **headless mode**:
open mini-apps on their own, at launch, even without a server.

Read closely, the request holds three different features with very
different costs:

1. **Using apps after signing in, without entering a room.** A user wants
   the tool, not a conversation about it.
2. **Using an installed app without a connection.** Someone in the field
   with a survey app and no signal.
3. **Loading an exported app with no server at all.** Opening an archive
   file on a client that has never reached a deployment.

The third is where the design's guarantees run out. The client enforces
ADR-010's rules that need nothing but the client: a fresh interpreter per
call, default deny, the confirmation floor. Everything else that makes
generated software acceptable in a regulated setting lives on the server:
review, withdrawal, audit, levels, the proxies, and the signature that
proves an archive's level (ADR-011 §3.9). ADR-011 already rejected
haiku.love's standalone page for the same reason.

## 2. Decision

- **Yes: an Apps tab in the lobby.** After signing in, a user finds,
  installs and opens apps without entering a room.
- **Yes: offline use of apps installed while signed in**, within limits the
  deployment sets, including at launch.
- **No: loading an app without a server, in format 1.** The client opens a
  package only through a deployment's registry. A possible later exception,
  controlled by the build's flavor, is recorded in §3.3 and not built.

## 3. The Decisions, by Axis

### 3.1 The Apps tab

The lobby gains a tab beside Rooms, Threads and Labels (`LobbyTab`), per
server:

- **Contents.** The user's instances, and the apps in the registry the user
  may install (ADR-011 §3.2), with apps the client cannot run marked
  "needs a newer Soliplex" (ADR-011 §3.4).
- **Opening.** An instance opens full-screen, in the same viewer the side
  panel uses for it (ADR-013 §3.5): App, Source, Behaviour, Versions.
- **No assistant.** Outside a conversation there is no agent: no app tools,
  no `<instance>_use`, no `<instance>_change`. A "Change this app" action
  asks which room to start a conversation in, and opens the app there.
- **Levels.** With no conversation, nothing is raised by reading the app.
  Its requests out of the instance still obey the ceilings by its
  database's level (ADR-010 §3.5).

Each instance has a route of its own under its server, so it can be
bookmarked and reopened.

### 3.2 Offline use of installed apps

An instance installed while signed in can be opened when its server cannot
be reached, if the deployment allows it.

- **Deployment policy decides.** Whether offline use is allowed, for which
  apps, and for how long without a check, comes from the deployment and is
  cached with the instance at its last check. The window is ADR-011 §3.7's
  offline window; past it, the client refuses to open the instance until it
  can check again.
- **What works.** Everything that needs only the client: pages, `state`,
  files, the database, confirmations.
- **What does not.** Anything that goes through the backend: `fetch`,
  `complete`, media and Map tiles fail as unreachable, and the app shows
  that it is offline. No updates, no installs.
- **Audit is queued.** Records the backend would have received are kept on
  the device, at the instance's level, and sent when the connection
  returns. When the queue reaches its limit, the instance stops accepting
  writes until it can send them.
- **Reconnecting.** On reconnection the client sends the queue, checks for
  withdrawals and disabled formats, and closes the instance if either
  applies (ADR-011 §3.7).
- **At launch.** When the client starts with no reachable server and holds
  instances that may be opened offline, it offers them before the server
  list.
- **The device's lock is the gate.** Offline, the client cannot confirm the
  user with the server. A deployment that allows offline use relies on the
  device's own lock, or requires the client's app lock where one is
  configured.

### 3.3 No loading without a server, in format 1

The client refuses to open a package or an archive except through a
deployment's registry, where import validates it, gives it a level and
records it (ADR-011 §3.9).

If a real need appears, a later exception could come from the build
rather than from a deployment, since offline there is no deployment to
ask: a flavor knob (ADR-003), off by default, letting a distributor that
takes on the governance role allow loading archives locally. Such apps
would have no access out of the instance at all, keep their audit on the
device, and carry a permanent "not reviewed" banner. This ADR records the
option; it does not build it.

## 4. Consequences

- **Easier.** Apps become tools in their own right, reachable from the
  lobby. Field use works without signal, inside limits a deployment
  controls.
- **Harder.** The client holds a queue of audit records and instance
  policies to honour offline. The lobby gains a tab and routes.
- **Bound.** The backend: the offline policy per deployment and app,
  accepting late audit records. The lobby module. Product: the answer to
  the headless request is these three decisions.
- **Enforced by** the client refusing packages that do not come from a
  registry, refusing offline opens past the window, and tests for the
  queue's limit.

## 5. Known Limitations and Open Questions

- **How the client confirms the user offline**, beyond the device's lock;
  whether a deployment can require more.
- **The size of the audit queue**, and what the user sees when it is full.
- **Conflicts on reconnection**, if data sharing (ADR-011 §3.6) is ever
  adopted: an offline write to a shared database needs a merge rule.
- **Whether the Apps tab also lists apps across servers**, for a user
  signed in to several.

## 6. Migration

None.

## 7. Alternatives Considered

| Alternative | Why rejected |
| ----------- | ------------ |
| Apps only inside conversations | Users would open a conversation just to reach a tool. |
| Load exported archives with no server | Unreviewed code on local data, with no audit, no withdrawal and no verified level; nothing governs it. |
| Offline use with no time limit | A version withdrawn for cause would keep running on a device that never reconnects. |
| Drop audit records made offline | Offline use would become a way around the record. |
| The agent outside a conversation | A model's reads would raise nothing, since there is no conversation to raise. |
