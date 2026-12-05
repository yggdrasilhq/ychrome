# The surface protocol: how ychrome talks to yggterm

This page describes, from the app's side, the contract between ychrome and the yggterm window
that displays it: how a program announces a web surface, keeps it alive and closes it, how it adds
panes to the sidebar, how the window talks back to it, and the security rules on that channel. It
is written for contributors to ychrome and for authors of other libyggterm apps. The
authoritative copy of the contract lives in the yggterm repository at `docs/web-surfaces.md`;
this page is version 0, as shipped in yggterm 2.9.53 and extended since.

An earlier draft proposed a remote-procedure-call channel over the daemon's socket. It was
replaced: the terminal's own byte stream is the transport.

## How a program knows it is inside yggterm

The yggterm host daemon exports two variables into every terminal it owns:

```
YGGTERM_SESSION_ID=<the daemon's session key>
YGGTERM_BIN=<path to the yggterm binary that owns the terminal>
```

If `YGGTERM_SESSION_ID` is present, ychrome runs as a thin client; if it is absent, ychrome opens
its own window. This is the same pattern as detecting `$TMUX`, and it survives ssh because the
daemon on the remote machine owns the remote terminal.

## The control channel: OSC 7717 on standard output

```
ESC ] 7717 ; web-surface ; <action> ; <base64 json> BEL
```

- Actions: `open`, `heartbeat` (about every 4 seconds, carrying the full payload) and `close`.
- Payload: `{"session": $YGGTERM_SESSION_ID, "url": "...", "title": "..."}`.

An escape sequence was chosen over a socket call because the terminal relay already reaches the
window from every machine (remote daemon, ssh bridge, local daemon, the terminal renderer). The
control channel therefore needs no discovery, no version negotiation and no new transport, and an
unknown OSC is invisible in an ordinary terminal, which gives the fallback for free. The window
keys surface state by the stream the OSC arrived on; the `session` field in the payload is for
diagnosis only.

## Rules an app must follow

- **Send `open` once, then `heartbeat` about every 4 seconds while alive.** The window expires a
  surface after 15 seconds without a heartbeat, so an app killed with SIGKILL never leaves a stale
  overlay, and heartbeats restore the surface if the window remounts the terminal.
- **Send `close` on exit (Ctrl+C).** The close button on the overlay sends a real Ctrl+C to the
  terminal, so handling SIGINT is the whole close protocol.
- **Stay in the foreground while the surface is open.** A web surface is a foreground program, not
  a background session.

## Which machine the traffic leaves from

When a remote session opens a loopback address, the window opens `ssh -N -L` to the session's
machine, and the remote sshd makes the connection to the target there, as the network rule in
[How ychrome is put together](architecture.md#the-network-rule) requires. Addresses that are not
loopback currently load directly from the window's machine. That is a known gap in version 0; the
general fix, a SOCKS exit for each surface carried over the existing connection, is still open.

## Contributing sidebar panes: the `sidebar` verb

ychrome contributes its vault and settings panes itself; yggterm does not hard-code them. (The
yggterm modes that used to, `RightPanelMode::Vault` and `RightPanelMode::AppSidebar`, have been
deleted.)

```
ESC ] 7717 ; sidebar ; declare ; <base64 {"session","control","control_token","app_name","panes":[{id,icon,title}],"policy_version","zoom_version"}> BEL
ESC ] 7717 ; sidebar ; close   ; <base64 {"session"}> BEL
```

`declare` can be repeated safely and is re-sent on the same 4-second cadence as the surface
heartbeat. That repetition is how the window knows the contribution is alive: it expires a
contribution whose declarations stop, so a killed ychrome leaves no phantom buttons. A declaration
carries no schema and only one secret. It has a local control address, the pane buttons, stamps
describing this machine's web policy and zoom settings, and `control_token`, explained below.

The window then talks to that control address itself, over an ordinary socket (through an
`ssh -L` forward when ychrome runs on another machine):

```
GET  <control>/pane/vault?host=<page host>            -> the schema          [window only]
GET  <control>/pane/settings?host=<host>&zoom=<pct>   -> the schema          [window only]
GET  <control>/policy                                 -> {adblock_rules, userscripts}
GET  <control>/zoom                                   -> {sites:{host:percent}}
GET  <control>/ping                                   -> stamps (+ commands  [window only])
POST <control>/action  {pane, action, values}         -> {schema?, toast?, eval?, reload_surface?, refetch_zoom?}  [window only]
```

An action is routed by the pane it came from, not by its name, because the two panes return
different schemas. On every action the window adds the active surface's page host as
`values.host` and its live effective zoom as `values.zoom`, so a pane control can act on what is
on screen.

### Who may drive the control address: `control_token`

The control address can be reached from web pages. yggterm registers a `yggterm-appctl://` scheme
in every surface's web context and forwards it to this same server, so a page's JavaScript can
address any route on it. Until 2026-07-27 only `/fido2/get` and `/fido2/create` were protected.
Any page in a ychrome surface could therefore send
`fetch('yggterm-appctl://x/action', {method:'POST', ...})` and drive the settings pane: turn off
ad blocking, delete a userscript, change the user agent, or run a vault `fill`, whose reply is a
script the window injects into the requesting page, handing that page a plaintext credential.

The fix is a second bearer token that travels by a route a page cannot touch:

- The daemon mints one per registered session (32 bytes from a cryptographic random source, as
  hex) and returns it in the reply to registration.
- The client puts it in the `sidebar ; declare` OSC. That is the terminal stream, which a page
  cannot read; it is the same route as the passkey `request_id` that authenticates
  `/fido2/grant`.
- The window sends it as the `X-Ychrome-Control` header on every request to the app's control
  address.
- The `yggterm-appctl://` bridge forwards only a fixed list of page headers (`X-Ychrome-Fido2` and
  `Content-Type`) and refuses any request target containing a control character, so a page can
  neither send the header nor smuggle it in.

Routes are classified in one table, `sidebar::route_access`, which both the access check and the
CORS headers read. The default is window-only, so a route added later is protected until someone
deliberately opens it. A refused request gets a `403` naming itself and is logged in the daemon's
journal as `control_refused`, never with a token in the line.

The token that authenticates the passkey signer cannot stand in for it. That token is built into
the shim userscript, so every page in the profile holds it by construction.

Some reads stay open on purpose. `/policy` returns the ruleset and userscripts the window is about
to inject into the page, which the page can already see, and `/zoom` is a table of hosts and
percentages. `/ping`'s liveness stamps are open too, so an older window keeps its sidebar buttons
and its ad blocking through an upgrade where versions are mixed. Draining the command queue on
`/ping` is protected, because draining changes state and a page could otherwise swallow a routed
`open_tab`.

CORS returns `Access-Control-Allow-Origin: *` only on `/fido2/get` and `/fido2/create`, the two
routes a page is meant to call. Every other route sends no such header, and a preflight request for
a window-only route is refused with the same named 403.

The threat model, plainly: this closes the boundary against web pages. A process running as the
same user on the app's machine can read the daemon's memory and the vault socket anyway, as
`crate::passkey` already documents, and this endpoint was never able to defend against that.

### Mixed versions of the window and ychrome

An old window with a new ychrome keeps its sidebar buttons, its policy and its zoom, but its pane
fetches and actions are refused (it has no token to send) and its ping stops draining commands.
The journal shows this; it is not silent. A new window with an old ychrome is unaffected, because
a server with no check ignores the header. ychrome and yggterm are normally upgraded together, so
a matched pair is the usual case.

### The third mixed case: a new daemon and an old client

This case was measured live on 2026-07-31. It is worse than the two above because nothing about
it looks broken: the vault and settings panes show one line, `control endpoint returned 403`,
while ad blocking and SponsorBlock keep working perfectly.

A `ychrome` command built before 2026-07-28 sends a declaration with no `control_token` field at
all. It still re-declares the control address on every heartbeat (true since 2026-07-18), so
`/policy`, `/zoom` and `/ping` follow a daemon that has been replaced and the content side stays
healthy, while every window-only route is refused for the life of that process. Restarting the
daemon does not help, and neither does restarting the window. Only restarting that command does,
because the command is the token's only carrier.

Three things now deal with it:

1. **The client states its own capability.** Registration carries
   `declares_control_token: true`. A binary older than the field cannot send it, which is exactly
   what makes its absence trustworthy. The daemon records it per session, refreshed on every
   4-second heartbeat so it always describes the client attached now, and reports it as
   `control_token_declared` in `status`.
2. **The refusal names the cause and the remedy.** A window-only 403 carries a machine-readable
   `cause` (`client_predates_control_token`, `token_mismatch` or `token_absent`) and text saying
   which one it is and what ends it. The client's process id appears only in the journal line,
   because the 403 body can be read by pages and so carries no facts about the machine.
3. **`ychrome status` marks the affected sessions**, so the problem can be found without
   provoking a 403:

   ```
   [NO PANES] 1 session(s) run a ychrome CLI that predates the control-token gate…
   [NO PANES] ad blocking and userscripts are unaffected. A daemon restart does
              NOT fix this — press Ctrl+C in each session's terminal and run
              ychrome again.
   ```

   The field is reported as explicitly `false`, never merely missing. A daemon too old to report
   it has no check either, so its panes work, and a warning there would be a false alarm.

The client also cannot declare an out-of-date address. `declare_current` is the only function
that sends a declaration; it registers first and takes no address argument, so there is nothing a
caller could pass it. The previous design kept the last known address in a variable and
re-declared it whenever re-registration failed, which is exactly what happens while a daemon is
being replaced. It published an address and token belonging to a daemon that had already exited,
and if the successor bound the same port, the window held a live address with a dead token. A
missed declaration costs one 4-second tick against the window's 15-second expiry; a wrong one costs
the sidebar.

When you deploy, replace the daemon and restart the clients together. `ychrome status` tells you
which clients still need a restart.

### `app_name`

The name yggterm shows on the main zoom control, for example "Ychrome Global Zoom". The app names
itself and yggterm hard-codes nothing. If it is absent, the control is labelled with the generic
"Web View Zoom".

### `policy_version` and `/policy`

Ad blocking and userscripts are ychrome's configuration, kept on ychrome's machine, but they act on
the window's web view, so the window has to apply them. ychrome serves the effective policy, with
every enable and disable decision already made, and yggterm stores nothing except the compiled
filter cache WebKit requires.

`policy_version` is a stamp built only from file metadata (paths, lengths and modification times)
plus the ad-blocking decision. The window fetches `/policy` again only when the stamp changes, so a
10 KB `rules.json` never rides on the 4-second heartbeat.

`declare` is sent **before** `web-surface ; open`, both in `run_thin_client` and when re-sending
after a suspend. Userscripts inject at document start, so the window holds back creating the
surface until the policy has arrived. Open first, and the surface is created with no userscripts
and no ad blocking, silently, for its whole life.

### `zoom_version` and `/zoom`: zoom per site

yggterm has one global zoom setting, "Ychrome Global Zoom" (`web_surface_zoom_percent`). A browser
you use every day also needs a number per site, since some sites read better at 130% and some at
80%, and it must persist. That is browsing configuration, so it lives on ychrome's machine in
`~/.yggterm/web-zoom.json` as `{ "sites": { host: percent } }`. It is shared by all profiles on
the machine, because zoom is about readability, not identity.

`zoom_version` is a stamp over that file in the same style as `policy_version`, so an unchanged
map never rides on the heartbeat. `/zoom` returns `{ "sites": { host: percent } }`.

yggterm matches the live page against the map by longest suffix, so an entry for `youtube.com`
also covers `music.youtube.com` (Chrome's zoom does not reach subdomains); a bare top-level domain
is never consulted. It applies the override on navigation and falls back to the global setting for
sites with no entry. Unlike `/policy`, `/zoom` does not hold anything back: a slow fetch just
leaves a surface at the global zoom until the map arrives. The old map stays applied while a new
one is being fetched, so the zoom never flickers to the global value and back.

The settings pane's "This site" row steps the current host's zoom down or up with `−` and `+`
(starting from the live `values.zoom` the window sends) and clears it with `Reset`. The reply sets
`refetch_zoom: true`, so the window reads `/zoom` again and applies the change to the live page
at once, without waiting for the next declaration.

### Scripts, field values and secrets in pane replies

`eval` in an action reply is a script the window runs in the surface. It is the only way a
credential held on ychrome's machine reaches a page the window renders: ychrome builds the script
and the window injects it. The vault never crosses the OSC, and a schema never carries a secret.

The app owns every field's value. A schema declares what each field holds; the window's copy is
only the user's edits since that schema arrived, and applying a new schema replaces it. So a schema
must echo the draft back or the fields go blank; ychrome keeps the Add tab's draft in its own
`PaneState`. Conversely, a value the schema stops declaring is dropped by the window, which is what
stops a typed password riding along on the next, unrelated action.

Secrets travel one way. A `secret` text input carries what the user typed up to ychrome on an
action, and ychrome declares it back empty. A generated password is never echoed down: an empty
password field means `ychrome-vault add --generate`, so the password is created on this machine
and stored encrypted without ever entering yggterm.

An agent can open a contributed pane without clicking: `yggterm server app right-panel
pane:vault`.

The implementation is `src/sidebar.rs`. The widget vocabulary and the window side are described in
yggterm's `.agents/skills/libyggterm-surfaces/SKILL.md`.

## Commands from the app to the window, on ping replies

This is how an app asks the window to do something, for example open a tab (built 2026-07-18,
`src/daemon.rs`; design in [The host daemon and routing](host-daemon.md), platform version in
yggterm's `libyggterm-surfaces` skill). The host daemon serves it. Each session's control address
answers `GET /ping` (before the daemon existed, ychrome did not serve `/ping` at all and liveness
rode on the repeated declaration), and the daemon drains that session's queue of commands into the
reply. From the app's side:

- The window pings `GET <control>/ping?session=<env_id>&ack=<batch_id>`. `session` names the
  session the ping is about (the id our declaration carried), and its presence marks a window that
  can accept routed commands. `ack` names the last command batch the window carried out.
- A `/ping` reply may carry `commands: {batch_id, entries:[{id, kind, session, ...args}]}`. Version
  1 has two kinds: `open_tab {session, url, raise}` and `toast {title, body, tone}`.
- Delivery is at least once: a batch is kept until acknowledged, and the window removes duplicates
  by entry id. Entries that cannot be delivered expire after 60 seconds, with a journal line.
- Commands enter the queue only from an explicit command (routing `ychrome <url>`). Heartbeat and
  ping logic never create one; a ping only refreshes.

## Not built yet: a surface nobody is looking at

Today the protocol has two shapes, and neither is what an automated agent wants:

| Shape | How it is chosen | Who sees it |
|---|---|---|
| Standalone window | `YGGTERM_SESSION_ID` absent | the person, in a desktop window |
| Takes over the session viewport | `YGGTERM_SESSION_ID` present, then `open` | the person, in their own yggterm |

The missing third shape should be the default for an agent: a surface that is alive and can be
driven but that nobody is watching, which a person can be shown on request and stop watching
again without stopping it. Background agent sessions do not need to appear in the person's
yggterm window, and for most work doing so just clutters the sessions they are actually using.
Sometimes they do want to browse alongside the agent, and for that an explicit attach is needed.
yRDP already behaves this way, and the requirement is that every libyggterm app, ychrome
included, should too.

This is not a small change on ychrome's side, because `open` both creates the surface and shows
it. Nothing in the protocol means "exist, but stay out of the viewport", so the detached shape
needs an addition to the protocol on yggterm's side, not a flag in ychrome:

- an action that creates a surface without showing it (the daemon can already hold surfaces that
  are stashed or have never been shown, and everything built on running scripts in the page
  already works on one; see "Which verbs need a MAPPED surface" in yggterm's
  `docs/web-surfaces.md`);
- `attach` and `detach` as explicit actions that can be repeated safely and only add, never
  replace;
- the surface's state reported in machine-readable output when it is created, so an agent never
  has to guess whether it just took over the person's screen.

The addition must keep these properties, whose normative statement is yggterm's
`docs/agent-surface-attachment.md`: `detach` never stops anything; `attach` adds a viewer rather
than handing the surface over; neither ever happens implicitly; and if a viewer is ever allowed to
resize the surface rather than scale it, that change must carry a geometry epoch, so that
coordinates learned before it are refused instead of being silently misapplied. yRDP has this
working today (`yrdp repin`, the `epoch` in `screenshot`, and `geometry_stale` in `state`) and is
the reference implementation. The detailed design is in
[dream-detached-agent-surfaces.md](dream-detached-agent-surfaces.md).

## Open questions for the next libyggterm apps

1. The per-surface SOCKS exit (borrowing the whole network identity), and checking that WebKit
   sends host names to the proxy (socks5h) so DNS is resolved on the session's side.
2. Where the Alt key-tip command registry hooks in, so app surfaces can be driven from the
   keyboard and by agents like native ones.
3. Live pane updates, for an app such as a system monitor that pushes a new schema without the
   user doing anything. Today a schema changes only when a pane opens or in an action's reply.

## See also

- [How ychrome is put together](architecture.md)
- [The host daemon and routing](host-daemon.md)
- [The password vault](vault.md)
- [Documentation index](README.md)
