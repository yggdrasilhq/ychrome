# How ychrome is put together

This page is for contributors and for anyone who needs to know where ychrome's work actually
happens: which process renders a page, which machine a page's network traffic leaves from, and
which component owns each piece of state. After reading it you should be able to tell, for any
change, which side it belongs on and which machine it affects.

## Two modes in one binary

```
ychrome <url>
   │
   ├── a yggterm session is detected (YGGTERM_SESSION_ID and the daemon socket in the environment)
   │      → thin-client mode: declare a web surface over OSC 7717 and
   │        block until it closes. The yggterm window does the rendering.
   │
   └── no yggterm
          → standalone mode: open its own tao/wry (WebKitGTK) window.
```

## Thin-client mode: the yggterm path

Three processes take part.

- **The `ychrome` command** runs on whichever machine your terminal session is on. It learns the
  session's identity from environment variables that the yggterm daemon exports into every
  terminal it owns, the same pattern tmux uses with `$TMUX`. It sends `web-surface open` over the
  terminal's OSC 7717 escape stream and stays in the foreground. Ctrl+C, or word from the daemon
  that the surface closed, ends it.
- **The yggterm host daemon** relays the request, tagged with the session id, to the yggterm
  windows attached to it. It is the authority on lifecycle: if the command dies, the surface
  closes, and if the surface is closed in the window, the command is told.
- **The yggterm window** swaps that session's viewport from the terminal to a web view. While the
  surface is in front, the right-hand sidebar shows ychrome's panels.

## The network rule

**A surface's network traffic leaves from the machine where you ran the command, for every
address, always.** The connection to the target service is made on the session's machine, by the
session's side (the command or the daemon). The window only renders.

The mechanism is a SOCKS proxy for each surface, carried over the connection yggterm already has
to that machine. The session side is where the proxy's traffic exits; the window configures the
surface's web context (each surface already has its own, to keep profiles apart) to send every
request through it, including DNS lookups. Loopback services, internal DNS names, Docker networks,
VPN-only routes and services that check the source address then behave exactly as they would in a
browser running on that machine.

A port forward from the window's side (`ssh -L`) was considered and rejected. It makes the
connection from the window's machine and only special-cases loopback, which silently breaks every
other case where a service is reachable only from the remote machine. The protocol page records
how far the current yggterm release has got with this rule: [The surface
protocol](protocol.md#which-machine-the-traffic-leaves-from).

The point is that the network plumbing is yggterm's job, not yours. You never name a machine;
where you typed the command is where the address resolves.

## Standalone mode

`src/main.rs` runs a tao event loop and a wry `WebViewBuilder` on a `WebContext` whose data
directory comes from `profile_dir`, currently `~/.yggterm/web-profiles/<profile>`. `--via <host>`
applies the same network rule with plain ssh as the carrier: the window borrows that host's whole
network identity through a dynamic SOCKS forward (`ssh -N -D`), and the web context's proxy points
at the local end. This is a real dynamic SOCKS route implemented in `main.rs`, not the earlier
rewrite of a single port in the URL. The forward ends when the window closes.

Standalone mode is also the fallback every libyggterm app must have: in a bare xterm, the command
still does something sensible.

## Who owns which state, and where it lives

ychrome is a libyggterm app, not Chromium, and several things that a desktop browser keeps in one
place are separate here: the logical identity of a profile, where its storage physically sits,
where pages render, where network traffic leaves, and who may control a surface. Automatic syncing
of profiles between machines does not exist today.

| Concern | Current owner and location |
|---|---|
| Profile storage for standalone windows and the headless engine | `main.rs::profile_dir` on the machine running the app; the temporary profile is thrown away |
| The web context of a thin-client surface | Created by the window that renders it; its storage can be local to the window's machine even while policy and network traffic are remote |
| Profile metadata and its normalisation | The shared profile contract in yggterm's core; metadata keys it does not know must survive updates |
| Policy, user-agent settings, zoom and bundled assets | ychrome, on the machine where the command runs |
| Headless engine data and cache | `engine/identity.rs`, with both WebKit base directories inside the profile's storage |
| The password vault | A separate native vault process; its unlocked state and passkey approvals are not profile files |
| The daemon socket, lock and live registry | Runtime state local to one machine, not something a profile carries |

A surface's web context is keyed by three things together: its storage, its network exit (the
SOCKS endpoint) and its control and signing endpoint. Two surfaces with the same profile name
cannot be merged unless all three match, or one would change the other's network or control
authority. The engine has a cookie-import verb because editing a profile's storage on disk does
not update the cookie store of a network process that is already running. An acknowledged import
by itself does not prove the whole of a website's state was synced.

Shared logical profiles across machines, if they come, will need a common catalogue,
app-owned exports of typed data, and explicit rules for consistency and activation. Any such design
must keep `localhost` resolving on the machine where the command ran, and must treat WebKit's
cache, HSTS state, CacheStorage, IndexedDB, cookies and private settings as separate kinds of
data. Do not mirror a directory that mixes profile and runtime state, and do not assume that
everything named "cache" is safe to throw away.

## What lands where

The daemon calls, the window's surface swap and the automatic forward are built in yggterm first.
Only when a second app, such as an embedded document or spreadsheet view, needs the same
machinery does the shared part move into libyggterm. ychrome must not grow a private protocol that
the move would then have to undo, which is why the protocol was written against yggterm's daemon
from the start.

## See also

- [Using ychrome](usage.md)
- [The surface protocol](protocol.md)
- [The host daemon and routing](host-daemon.md)
- [Documentation index](README.md)
