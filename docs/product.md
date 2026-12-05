# Why ychrome exists and what it will not try to be

This page explains the two problems ychrome was built to solve, why it is deliberately the
smallest possible app on libyggterm, and what it leaves out on purpose. Read it before proposing
a feature, because most of the obvious features are on the list of things it will not do.

## Two problems, one design

**A page served on a remote machine's localhost is invisible from your desk.** A development
server running on another machine (`python -m http.server` on a build server, say) cannot be
seen from where you sit without setting up a tunnel by hand, binding the server to `0.0.0.0`, or
opening a remote desktop to run a browser there. In yggterm you are already in a terminal on that
machine, so typing `ychrome http://localhost:8000` there should simply show the page in the
viewport. The place you run the command carries the network location, and that is the whole
product.

**Web apps with several accounts are painful.** Two accounts on one self-hosted service, such as
an Open WebUI instance, fight over a single browser session. ychrome profiles are cheap, named,
persistent storage areas: one command per account, and no switching accounts back and forth.

## Why it was the first app on libyggterm

ychrome is intentionally the smallest app the platform can have: one surface (a web view in the
viewport), a small contribution to the sidebar, and a clean open and close. That is enough to
force the platform's real questions, such as how an app claims the viewport, how it supplies
sidebar panels, how it lets go on exit, and what happens in a plain terminal, without also taking
on documents, spreadsheet grids or network graphs. What ychrome's integration teaches becomes
libyggterm's first interface.

## What it will not do (version 0)

- **It is not a general browser.** No bookmarks and no browser extension system (the bundled
  userscripts aside). Navigation inside a page works, and the chrome around the page stays
  minimal. The first version also had no tabs; tabs have since arrived, so that a second
  `ychrome <url>` can open beside the first instead of replacing it.
- **No rendering tricks.** The web view is the platform's WebKit, unmodified.
- **No sign-in of its own.** A profile is isolated storage, not an identity system.

## See also

- [Using ychrome](usage.md)
- [How ychrome is put together](architecture.md)
- [Documentation index](README.md)
