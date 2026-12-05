# Using ychrome: opening pages, profiles and the command line

This page is for anyone who has installed ychrome and wants to use it day to day. It explains
how the place you type the command decides which machine an address points to, how ychrome
behaves inside and outside yggterm, how profiles keep separate logins apart, and which other
commands the `ychrome` binary carries. The reasoning behind the design is in
[Why ychrome exists](product.md), and the moving parts are in [How ychrome is put
together](architecture.md).

## The idea: the address resolves where you typed it

ychrome is a small web viewer, and the first app built on libyggterm, the library that lets a
program started in a yggterm terminal take over yggterm's window areas. Its main idea is that you
never tell it which machine you mean. Suppose your yggterm terminal is connected to a machine
called `buildbox`:

```sh
# in a yggterm terminal connected to buildbox
ychrome http://localhost:8000
```

The terminal's viewport becomes a browser showing **buildbox's** `localhost:8000`. There are no
flags, no tunnels to set up, and no bookkeeping about which machine you are on: where you typed
the command is where the address resolves. Press Ctrl+C, or close the page, and the viewport goes
back to being a terminal.

Underneath, the `ychrome` command is a thin client. It finds the yggterm host daemon on the
machine it runs on, asks it to open a web surface for the calling terminal session, and stays in
the foreground for as long as the surface is open. The daemon passes the request to the yggterm
window you are looking at; the window swaps that session's viewport for a web view and sends the
page's network traffic back to the session's machine over the ssh connection yggterm already has.
While ychrome runs, the right-hand sidebar belongs to it: profiles, navigation, page information,
the password vault and settings.

An address without a scheme gets `http://` added, so `ychrome localhost:8000` works. A single bare
word such as `ctl` is refused instead of being opened as `https://ctl`, because it is far more
likely to be a subcommand this build does not know than a web address; the error lists the
subcommands the build does know. `localhost` on its own is the one bare word allowed through.

## Outside yggterm: a window of its own

On a plain desktop or in a terminal that is not yggterm, ychrome opens its own window instead:

```sh
ychrome https://chat.example.com --profile work
ychrome https://chat.example.com --profile personal
```

`--title` sets the window title; by default it is derived from the address. Running `ychrome`
with no address in this mode opens a blank window.

## Profiles: several accounts on one site

`--profile` gives each name its own persistent storage, with its own cookies and logins, so two
accounts on the same site can be open at the same time. The default profile is called `default`.
Each profile is a storage directory on the machine that runs ychrome, under
`~/.yggterm/web-profiles/<name>`. The same directory serves the standalone window, the yggterm
viewport and the headless engine, so a profile is one identity however it is shown.

## Picking a profile with no address

Run `ychrome` with no address inside a yggterm session and it shows a profile picker rather than a
blank page:

```sh
# in a yggterm session
ychrome
```

The picker is a small page served on a local port and shown in the viewport: one card for each
existing profile, plus a field for an address or a search. Choose a profile and type an address,
or leave it blank to start on a search page, and ychrome opens it under that profile. It is the
natural way in when you have several accounts and want to choose which one to browse as. The
picker exists only inside yggterm.

## Running ychrome twice: new tabs and `--here`

If a ychrome session with the profile you asked for (the default profile when you give none) is
already open on the same machine, running `ychrome <url>` again does not start a second browser.
It sends the address to the running session, which opens it as a new tab and comes to the front,
and the command prints a line saying so before it exits. Routing never navigates an existing tab
away from its page. When several sessions share the profile, the most recently started one wins.

If there is no matching session, or the yggterm window is too old to accept routed tabs, or the
daemon does not answer, ychrome says which of these happened and opens the page in the current
terminal instead. It never does either silently.

`--here` asks for a new surface in this terminal even when a matching session exists elsewhere.
Either way, one terminal holds at most one surface: if another live ychrome already occupies this
terminal, the command refuses with an error rather than replacing that surface's page.

To open a page on another machine from where you are, run ychrome there over ssh, for example
`ssh buildbox ychrome http://localhost:8000`. It then uses that machine's identity and network.

## Reaching another machine without yggterm: `--via`

`--via <ssh-host>` exists for standalone mode only. It browses with that machine's network
identity (its localhost, its internal DNS names, its routes) when yggterm is not involved:

```sh
ychrome --via buildbox http://localhost:8000
```

It uses your ssh configuration and opens a dynamic SOCKS forward to that host for the life of the
window. Inside yggterm the flag is unnecessary by design, because running `ychrome` in a session
already reaches the network from that session's machine (see the network rule in [How ychrome is
put together](architecture.md)).

## Other commands in the binary

Besides opening pages, `ychrome` carries a few subcommands for maintenance and automation:

| Command | What it does | More |
|---|---|---|
| `ychrome status [--json]` | Sessions, profiles, the host daemon's version and whether it is out of date, and any session whose sidebar panes cannot open | [Host daemon](host-daemon.md) |
| `ychrome daemon list\|reap\|restart` | Inspect, clean up or restart the per-machine daemon | [Host daemon](host-daemon.md) |
| `ychrome provision [--json]` | Bring this machine's copies of the bundled filter lists and scripts up to date, and report what changed | [Ad blocking](adblock.md) |
| `ychrome adblock status\|lists\|update` | Inspect or regenerate the ad-blocking ruleset | [Ad blocking](adblock.md) |
| `ychrome identity [host] [--set ...] [--reset] [--json]` | Read or set the browser identity (user agent) sent, globally or for one site | |
| `ychrome tls list\|pin\|unpin` | Manage the per-site list of servers whose certificate chain is valid but sent in an order the TLS library will not search | |
| `ychrome ctl <verb>` and `ychrome engine <verb>` | Drive the headless browser engine from scripts and agents | [Headless browsing](agent-engine.md) |

The password vault has its own binary, `ychrome-vault`, described in [The password
vault](vault.md).

## Status

Opening pages end to end works as of yggterm 2.9.53. It was checked live by running
`ychrome http://localhost:8377` in a yggterm session on a remote machine: the viewport showed
that machine's development server, which listened only on its loopback address, the traffic
left from that machine, and Ctrl+C gave the terminal back. Standalone window mode works too. The
contract between ychrome and yggterm is described in [The surface protocol](protocol.md); the
authoritative copy is yggterm's `docs/web-surfaces.md`.

## See also

- [Why ychrome exists](product.md)
- [How ychrome is put together](architecture.md)
- [The surface protocol](protocol.md)
- [Documentation index](README.md)
