# The ychrome host daemon and the routing verb

Status: **BUILT 2026-07-18** (the daemon, the routing verb, the `/ping` command
envelope, and `ychrome status` ship in `src/daemon.rs`; the GUI half shipped in
yggterm a7534bca). Design agreed 2026-07-18 (four open calls settled with the
owner: route-on-profile-match, vault agent stays a peer process, the command
envelope is a generic libyggterm primitive, the agent engine mounts inside this
daemon). The vault agent PEER hop is now BUILT too (2026-07-18): the crate
`ychrome-vault-proto` carries the crypto-free agent socket wire, and the daemon's
vault pane speaks it directly — the `ychrome-vault` CLI shell-out is gone (§3).
One thing stays spec-only, marked below: the agent engine (§7).

**One implementation call the spec did not foresee (built as such):** the daemon
serves ONE control listener PER registered session (a plain
`http://127.0.0.1:<port>`), not a single host-wide port demuxed by session. A
single port would need the declared control url to carry a per-session
discriminator (a path prefix), and the GUI's vendored `yggterm-appctl://` proxy
(`forward_to_control`) parses a control base as `http://host:port` with no path —
a prefix breaks the passkey signer and would force a coordinated GUI change. Per-
session listeners keep the contribution protocol and the appctl bridge byte-for-
byte unchanged (zero GUI change, passkeys untouched) at the cost of the "one
ssh -L per host" reduction, which is deferred to when the appctl proxy learns to
preserve a base path. State, lifecycle, registry, queue and routing are still
fully consolidated in one daemon process — the routing mechanism the spec is
about.

## 1. Why these are one design, not two

The campaign carried two remaining items: "daemon consolidation" and "the
routing verb `ychrome [--profile P] <url>`". They are the same item, because
of a transport fact:

A remote app host has exactly two channels to the GUI. The PTY byte stream
(OSC 7717) is identity-bound to the emitting session, so an OSC from a
routing invocation would open the tab in the wrong session. The control
endpoint is fetched BY the GUI (ssh -L, GUI-initiated); the app can never
call the GUI. App-control ingress (`yggterm server app ...`) reaches the
daemon of the host it runs on, never the GUI host, so it cannot route from
an ssh session at all.

The only fleet-correct transport is therefore: the routed open sits in a
host-resident queue, and the GUI's existing endpoint ping (Phase 2 liveness)
carries it back on its reply. A queue needs something durable on the app
host to hold it. That thing is the daemon. Consolidation is not a
prerequisite of routing; it is the routing mechanism.

## 2. Architecture

```
ychrome <url> ──────────┐ (thin view client: anchors the session, blocks,
ychrome --profile P url │  emits OSC open/heartbeat/declare, registers)
ychrome status          │
     │ unix socket      ▼
~/.yggterm/ychrome/daemon.sock          (0600, host-local API)
     │
ychrome daemon        (one per host per user; auto-spawned; supervised
     │                 by its clients, yedit pattern)
     ├── control endpoint (TCP loopback) ← GUI GETs schemas/policy/zoom/
     │                                     appearance/ping over ssh -L
     ├── session registry {env_id, profile, pid}
     ├── pending command queue (open_tab, ...)
     ├── pane state (vault/settings drafts)
     ├── journal  ~/.yggterm/ychrome/journal.jsonl
     ├── (future) /engine/*  ← the agent engine mounts HERE, not on a
     │                          second socket (agent-engine.md, "How it fits together")
     └── vault client (ychrome-vault-proto) ──► vault agent socket
                                                (separate process, holds keys)
```

- **One daemon per host per user.** Auto-spawned by the first ychrome
  invocation (setsid, cwd=home). `~/.yggterm/ychrome/control-url` records
  the TCP loopback endpoint and is trusted only when it answers /ping (the
  yedit lesson). Singleton via lockfile.
- **Two listeners, one server, one state**: TCP loopback for the GUI
  (unchanged contribution protocol; the declare simply carries the daemon's
  URL now), unix socket for host-local clients (the CLI, agents, later the
  engine ctl). A remote host needs ONE ssh -L forward per host instead of
  one per invocation.
- **Clients supervise the daemon.** Each view client probes the daemon on
  its heartbeat cadence and respawns it if dead; the registry is soft state
  and rebuilds from the clients' 30s re-register heartbeats. Daemon death
  is self-healing, not an incident.
- **The view client stays a blocking foreground anchor.** Zzz/Ctrl+Z/fg,
  close-sends-Ctrl+C, the picker, standalone-window mode: all unchanged.
  Surface open/close still ride the PTY OSC (session identity binding and
  the degradation story); contribution liveness rides daemon pings.

### What moves into the daemon (today it is per-invocation)

| Concern | Today | After |
|---|---|---|
| Control endpoint (schemas, actions, /policy /zoom /appearance /ping) | one server per `ychrome` process | the daemon, one per host |
| Pane drafts (Add tab, search) | die with the invocation | survive client exit, die with daemon (journaled) |
| Vault access from the pane | shell out to `ychrome-vault` CLI → agent socket | daemon speaks the agent socket directly via `ychrome-vault-proto` |
| Routing ingress | none (the campaign's open problem) | registry + queue + ping-reply envelope |

## 3. The vault agent stays a peer process (BUILT 2026-07-18)

The daemon is a **client** of the vault agent's unix socket through the
crate `ychrome-vault-proto`: the newline-JSON socket wire (connect / send one
`{"op":…}` / read one `{"ok":…}`), autostart, stop and the lock/staleness
`status` — the socket client only, no crypto, no API dependencies. The
`ychrome-vault` agent (server) and CLI reuse the same wire from this crate, so
it has one owner; `passkey.rs`'s fido2 client and the vault pane both go through
it, and the sidebar's per-op `Command::new("ychrome-vault")` shell-out is gone.
Consequences:

- The lean-build decision is not reopened; the browser still links no
  crypto (campaign blocker a resolved).
- Keys never live in the web-facing daemon. **Browser deploys never
  re-lock the vault.** `stop-agent` is needed only when the vault binary
  itself changes (campaign blocker b shrinks from "every consolidation
  deploy" to "rare, schedule with the user").
- The process boundary keeps bulk secret reads journal-visible at the
  agent socket, and Debian's yama ptrace default keeps the daemon from
  reading the agent's memory even same-uid.
- The CLI shell-out chain (pane → CLI → agent) collapses to one hop.

## 4. The routing verb

```
ychrome [--profile P] [--here] <url>
```

- **Route on profile match** (settled): a live registered session with the
  REQUESTED profile (the default profile when no flag) exists on this host
  → POST /route on the daemon socket → enqueue `open_tab {session, url,
  raise:true}` → print "opened <url> as a new tab in the running
  [<profile>] session" → exit 0. `open_tab` is the GUI verb that MINTS a
  new tab; routing never navigates an existing one, and the message says
  which of the two happened (the second-invocation hijack, pending-bugs
  "AGENT CO-BROWSE" A4, is dead by contract and locked by test).
- **No match → anchor here, LOUDLY**: today's fallback (thin client in a
  yggterm terminal, standalone window outside one), but every unrouted
  shape — no match, a pre-routing GUI, an unreachable daemon — names the
  act on stderr before anchoring. Never silent.
- **Never onto an occupied stream**: before anchoring, the CLI asks the
  registry whether ANOTHER live client already anchors THIS terminal's
  stream (`daemon::live_anchor`: another pid's row, heartbeat within the
  expiry window). If so it REFUSES with a named error and a nonzero exit —
  the GUI keys web surfaces by PTY stream, so a second anchor on one
  stream would retarget the live surface's page, not open beside it.
- `--here` forces anchoring even when a match exists ELSEWHERE (the "I
  want a second surface in THIS terminal" case). It carries the same
  occupied-stream refusal: one stream holds one surface.
- **Deterministic pick** when several sessions share the profile: most
  recently registered wins; `--session <env_id>` disambiguates explicitly;
  the choice is journaled.
- **Raise semantics**: the GUI opens the tab in that session's surface AND
  activates the session, Chrome-like. Multiple queued opens apply in
  order; the last is foreground.
- **Honesty under version skew**: the daemon marks a GUI as
  routing-capable when it has seen a `?session=` ping recently. If none,
  /route refuses and the CLI warns and anchors instead of printing a
  success it cannot deliver (subject to the occupied-stream refusal
  above). (One GUI exists; deploying it first makes this transient.)
- **Routing to another machine uses plain ssh** (settled non-feature):
  `ssh buildbox ychrome <url>` runs the command through buildbox, so the
  open is routed on buildbox with buildbox's identity and egress. It is a
  documented recipe and needs no code.

Latency: ≤2.5s when any ychrome session is foreground, ≤10s otherwise (see
§5). A lost queue on daemon crash is a retyped command, journaled; the
queue is in-memory by design.

## 5. The command envelope (generic libyggterm primitive, settled)

The GUI-ingress mechanism is part of the platform contract, not a ychrome
hack. Normative copy lives in yggterm's `libyggterm-surfaces` SKILL; the
wire shape:

- The GUI's contribution ping becomes
  `GET <control>/ping?session=<env_id>&ack=<batch_id>`. The `session` is
  the env id the declare carried (the GUI stores it on the contribution);
  its presence is also the routing-capability marker.
- A ping reply MAY carry
  `commands: {batch_id, entries:[{id, kind, session, args...}]}`.
  v1 kinds: `open_tab {session, url, raise}` and
  `toast {title, body, tone}`.
- **At-least-once with idempotent ids**: the daemon retains a batch until
  a ping acks it; the GUI dedups by entry id and executes commands only
  for sessions whose contribution it holds (env id → session path via the
  stored declare id). Unknown targets are dropped and journaled; the
  daemon expires undeliverable entries after 60s.
- **Commands are explicit user-initiated operations queued by a CLI verb,
  never synthesized by heartbeat logic.** The "heartbeats must not
  navigate" lesson stands: a heartbeat/ping can only ever REFRESH; a
  command enters the queue solely from an explicit act.
- yggterm-side cadence change: the active-visible contribution is pinged
  every WorkingFlags tick (2.5s, unchanged); every OTHER live contribution
  every 4th tick (~10s). A background ping refreshes liveness identically
  (bonus: background stamp propagation, which today waits for
  foregrounding).
- Second consumer, already real: `yedit file.md` routes an open to its
  daemon today but nothing can focus the GUI session it landed in;
  `open_tab`'s sibling `focus_session` is yedit's when it wants it.

## 6. `ychrome status` (host-side truth for agents)

```
ychrome status [--json]
```

Sessions + profiles + queue depth + vault-agent reachability + policy/zoom
stamp versions + daemon version + a **self-staleness stamp** (running exe
vs on-disk binary, the vault agent's `exe_stamp` precedent) so the
stale-daemon class ("2.10.3 running for 19h while the fix sat on disk")
cannot silently recur in ychrome. The same staleness rides the /ping reply
so the GUI settings pane can show "daemon outdated, restart".

**Per-session `control_token_declared` (BUILT 2026-07-31).** `register` carries
`declares_control_token: true` from every client that can courier the GUI's
control token in its `sidebar ; declare`; a client older than the gate cannot
send the field, so its absence defaults to `false` and is trustworthy. The
daemon re-records it on the heartbeat arm as well as the fresh-bind arm — one
lucky first registration must not make a session look drivable for its whole
life — and reports it per row. `false` means that session's vault and settings
panes answer 403 and **can never open**, no matter what the daemon or the GUI
do, while its ad blocking and userscripts are unaffected. The human `status`
prints a `[NO PANES]` block naming each such session and the one remedy: cycle
that session's CLI. See `docs/protocol.md` §"The third mixed case".

### 6.1 The staleness handover (BUILT 2026-07-27)

A stamp nothing acts on is a stamp that watches the bug happen. `status` has
reported `stale: true` since the daemon shipped, and buildbox's daemon still served
6.7 days of old code behind it, because `ensure()` compared only the REPORTED
VERSION and ychrome's version is the constant `0.1.0`. Two failure modes bound
the fix, and neither may be traded for the other:

- **No silent old-code serving.** "Different version" and "the binary on disk
  changed after it started" are ONE condition to a client: outdated.
- **No silent kills.** The daemon holds every attached surface's control
  endpoint, its sidebar pane draft, its command queue and its passkey signer.
  None of that survives its exit and the surface cannot ask for it back, so an
  outdated daemon with a surface attached is not retired for the user's
  convenience.

Who owns which fact:

| Fact | Owner |
|---|---|
| "is this daemon outdated" | the client (`daemon_is_outdated`: version, plus the daemon's own `stale`) |
| "is anything attached to me" | the DAEMON (`live_session_ids`: sessions inside `SESSION_EXPIRE`) |
| "may I retire, now" | the daemon, in ONE round trip (`retire_if_idle`) |

`retire_if_idle` reaps first, counts under its own lock, and either exits
(`retiring: true`) or names what holds it (`held_by`). A client that asked "are
you idle?" and then said "stop" would be acting on a fact that could change
between the two round trips; this cannot. A retiring daemon unlinks its socket
BEFORE it answers, so a successor's bind cannot race the predecessor's cleanup:
unlinking afterwards let an outgoing daemon delete the SUCCESSOR's socket and
strand it, listening and unreachable.

Every reply on the socket carries `pid`, `stale` and `live_sessions`, so no verb
can answer without saying whether it is old code and no client has to remember
to ask. An outdated daemon with surfaces attached is announced on stderr once
per daemon (a client heartbeating every 4s would otherwise repeat it forever),
naming the pid and the remedy. `ychrome daemon restart` is the ONLY path that
retires a busy daemon; it reports which sessions re-register (~4s) and does not
pretend the pane drafts and queued opens came back.

**The one-deploy cost.** A daemon older than `retire_if_idle` cannot answer it,
and so cannot be asked what it is holding. It is treated as busy: loud, never
killed. Installing this change therefore leaves each host's running daemon in
place until someone runs `ychrome daemon restart` there, once.

**A SURFACE IS NOT THE ONLY THING ATTACHED.** The engine (§7) keeps its pages in
this process, so a daemon with an empty session registry can still be the sole
owner of an agent's `pg_000001`. `retire_if_idle` counts both, and reports both
(`held_by`, `engine_pages`) on every reply — including the retiring one, so a
caller can say why it was safe. Judging idleness on the registry alone retired
daemons out from under running `ctl` scripts.

### 6.2 The census — `daemon list` / `daemon reap`

`daemon restart` retires the daemon on the socket IT resolves and nothing else.
A daemon bound under another `HOME` — a fixture root, an under-glass sandbox, an
old `$YGGTERM_HOME` — is invisible to it and therefore immortal. Measured on buildbox
2026-08-08: three daemons, two on binaries deleted from disk, the oldest up
153 h, each holding an Xvfb and a network process.

The census reads three facts from the kernel, never from a guess:

| axis | read from | why it decides |
|---|---|---|
| ownership | is a `daemon.lock` FD open in `/proc/<pid>/fd`? | `DaemonLock` opens that file only while it holds the flock, and closes it in `release()` — so the FD *is* "I am serving". No FD ⇒ it retired and never exited, and its socket belongs to whoever holds the lock now, so nothing can reach it. |
| socket path | the lock's directory | tells a foreign root from ours without trusting `$HOME` |
| binary liveness | `/proc/<pid>/exe`, `(deleted)` marker kept | ⚠ reported, never a kill gate — a test using that daemon does not care that we rebuilt underneath it |

⛔ **Identify, then retire.** The retire is never ours to decide for a root we do
not serve: `daemon reap` sends `retire_if_idle` to ITS socket and the daemon
answers under its own lock. And `restart` sweeps only the **unreachable** —
lockless past a 60 s grace (the window in which a daemon that was told to `stop`
is legitimately lockless while it takes its engine down), or holding a lock with
nothing answering on its socket. Widening `restart` to ask foreign roots broke
this repo's own daemon fixtures at once: one BETWEEN CALLS holds no surface and
no page, so it is idle by every signal available from outside and still in use.
"Idle" justifies a retire a person asked for; never one that happens to them.

⚠ A socket that **accepts** the connection and answers late is a busy daemon, not
a dead one. Only a refused connect means unreachable — collapsing the two is how
a busy daemon gets killed.

### 6.3 The census is scheduled, not remembered (BUILT 2026-09-07)

The 2026-08-08 finding was cleaned by hand, and the leak regrew anyway — a
manual-only cleanup of a recurring leak is a leak. Measured again on
2026-09-07: an under-glass sandbox daemon (`uglass-1`, spawned with the
sandbox's remapped `HOME`) serving a binary deleted from disk for 16 days,
holding its singleton lock with nothing answering on its socket — invisible
to `daemon restart` (which resolves only this shell's root) and harmless to
nobody. The same morning: a workbox default-root daemon serving deleted code for
8 days, healed by `daemon restart` (no surfaces attached, nothing lost).

The standing answer is the census on a timer: `scripts/install-reap-timer.sh`
installs a systemd user timer running `daemon reap` hourly on every host
ychrome runs on. `reap` is safe by construction (§6.2): it retires only
zombies — lock held, socket refused — and asks `retire_if_idle` of everything
else, which a busy daemon refuses by naming what holds it. A glass sandbox
whose compositor died leaves its namespace daemon unreachable by definition,
so the timer is also the teardown the sandbox's own `stop` cannot guarantee.
Run `install-reap-timer.sh` after provisioning a host; `daemon list`
remains the on-demand census.

## 7. The agent engine mounts here (settled)

`docs/agent-engine.md` §3 is amended: no separate `engine.sock`/token/
lifecycle. When that campaign runs (its Phase A gate is unchanged), the
engine is a subsystem of THIS daemon: `/engine/*` on the daemon socket,
one journal shared with routing and governor actions, and the session
registry doubles as Phase F's promote-to-visible target list. The engine
campaign inherits a home instead of building one.

## 8. Failure modes

- **Daemon dies**: GUI pings fail → contributions expire on the Phase 0
  zombie pipeline (rail torn down); the SURFACE lives on, carried by the
  client's PTY heartbeats. The client's supervision respawns the daemon;
  its next re-declare re-earns the contribution. Self-healing, no zombie.
- **Vault agent dies/locked**: pane renders its locked state exactly as
  today; routing and policy serving are unaffected (peer isolation).
- **Mixed fleet mid-deploy**: old per-invocation ychrome processes keep
  declaring their own URLs; the GUI follows whatever a declare carries.
  No flag day.
- **A client too old to carry the control token** (measured live 2026-07-31):
  its declare has no `control_token`, so the GUI holds none and every GUI-only
  route 403s **for the life of that process** — while `/policy`, `/zoom` and
  `/ping` keep answering, so ad blocking looks fine and the panes are dead.
  A daemon handover neither causes nor cures it. `status` marks the session
  (`control_token_declared: false`), the 403 names the cause
  (`cause: client_predates_control_token`) and the remedy, and the remedy is:
  cycle that CLI.
- **Daemon outdated after a rebuild**: idle ⇒ the next invocation hands it
  over and nobody notices; attached ⇒ it keeps serving, every invocation
  says so on stderr, and `ychrome daemon restart` ends it (§6.1). A client
  whose own binary was replaced can still spawn the successor: the
  `<path> (deleted)` that `/proc/self/exe` reports is stripped back to the
  real path, or the spawn would fail with ENOENT exactly when it matters.

## 9. Security

- daemon.sock 0600, same-user trust shape as the vault bridge; the TCP
  loopback control endpoint is unchanged from today's exposure.
- Every routed open, command batch, delivery, drop, and staleness event is
  a journal line: attribution over prevention, per the engine spec's
  audit stance.
- No secret ever enters the queue, a schema, or a ping reply (standing
  contract).

## 10. Non-goals (what this spec deliberately does not cover)

- Profile-jar sync across machines (campaign 3.0.0 slice; jars stay
  GUI-host-resident for remote sessions, wrinkle unchanged).
- Any engine implementation (own campaign, own Phase-A gate).
- Phase F compositing.
- Picker changes; bare no-arg `ychrome` keeps the picker exactly as is.
- Tab ownership: tabs, history, jars stay GUI-side, always. The daemon
  holds an OPEN REQUEST queue, never tab state.
- Detached view clients (`--detach`): the anchor model stays foreground;
  revisit only if real use demands it.

## 11. Deploy plan (fleet rule honored)

1. yggterm GUI-only deploy on the GUI host (ping widening + `?session=`/ack +
   command drain + tests). No version bump, no daemon touch.
2. ychrome fleet deploy (buildbox + the GUI host + a headless host, `./scripts/deploy-fleet.sh`,
   same artifact everywhere). First invocation per host spawns the daemon.
3. Vault agent untouched: **no re-unlock anywhere**.
4. Live proofs (acceptance):
   - the GUI host-local: `ychrome <url>` in a plain terminal routes into a running
     default-profile surface, session raised, tab foreground, journal line
     on both ends.
   - Cross-host: `ychrome --profile work <url>` in a buildbox ssh session
     routes into the buildbox-anchored work surface rendered in the GUI host's GUI.
   - Skew honesty: with the old GUI (pre-deploy), /route refuses and the
     CLI anchors with a warning.
   - `ychrome status --json` from an agent shows the registry and a clean
     staleness stamp; after replacing the binary on disk it shows stale.

## 12. Later (named so they don't sneak in)

- Watchtower surfacing: weak/reused counts as a vault-pane badge via a
  daemon chore + `toast`; breach checks (HIBP k-anonymity) strictly
  opt-in and journaled. Not v1.
- `focus_session` command kind for yedit routing.
- BiDi/CDP shims, accessibility trees: engine campaign's non-goals list
  governs.
