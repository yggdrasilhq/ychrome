# ychrome documentation

These pages cover using ychrome, the small browser that opens pages from whichever machine your
yggterm terminal is on, and its password vault and headless engine; how it works with yggterm
underneath; and the design notes contributors need. If you have not used ychrome before, start with
the project [README](../README.md) and then [Using ychrome](usage.md).

## Using it

- [Using ychrome](usage.md): opening pages, profiles, the profile picker, new tabs and `--here`,
  `--via`, and the other subcommands. For everyone.
- [The password vault](vault.md): setting up `ychrome-vault` against a Bitwarden or Vaultwarden
  server, the command line, cards, passkeys, revealing and copying values, and what is proven. For
  vault users and contributors.
- [Ad blocking, cosmetic filtering and the annoyance scripts](adblock.md): what is blocked and why,
  the YouTube, cookie-banner and SponsorBlock scripts, and regenerating the ruleset. For users
  curious about blocking and anyone changing it.
- [Headless browsing for scripts and agents](agent-engine.md): driving the windowless engine with
  `ychrome ctl`, the full API, memory budgets, and the proofs you can rerun. For script and agent
  authors.

## How it works

- [Why ychrome exists and what it will not try to be](product.md): the two problems it solves and
  its deliberate limits. For anyone proposing a feature.
- [How ychrome is put together](architecture.md): the two modes, the network rule, and who owns
  which state on which machine. For contributors.
- [The surface protocol](protocol.md): how ychrome declares surfaces and sidebar panes to yggterm,
  the control token, zoom and policy, and commands back to the window. For contributors and authors
  of other libyggterm apps.
- [The host daemon and routing](host-daemon.md): the per-machine daemon, routing a second
  `ychrome <url>` into a running session, `ychrome status`, and replacing a daemon after an upgrade.
  For contributors and operators.
- [Collections](collections.md): the design for organising browsing history into saved collections.
  A specification, partly built. For contributors.

## Working on it

- [Dependency licences](DEPENDENCY-LICENCES.md): the licence of every crate ychrome depends on,
  generated with `cargo license`. For packagers and contributors.
- [CONTRIBUTING.md](../CONTRIBUTING.md): how to send a change.
- [THIRD-PARTY-NOTICES.md](../THIRD-PARTY-NOTICES.md): attribution for the filter lists and other
  third-party material.

## Project notes (internal)

These are working notes kept by the people and agents building ychrome. They are dated, written
for whoever picks up the work next, and not polished for readers; treat them as records, not
guides.

- [pending-bugs.md](pending-bugs.md): the one list of open bugs (`docs/pending-bugs.md`).
- [pending-decisions.md](pending-decisions.md): design questions waiting for a decision.
- [agent-cobrowse-gaps-2026-08-10.md](agent-cobrowse-gaps-2026-08-10.md): problems found while
  driving two bank logins with the headless engine.
- [dream-control-surfaces.md](dream-control-surfaces.md): ideas for letting an agent finish
  browsing tasks without a person stepping in.
- [dream-cross-origin-card-fill.md](dream-cross-origin-card-fill.md): an idea for filling a card
  into a payment frame on another origin.
- [dream-detached-agent-surfaces.md](dream-detached-agent-surfaces.md): an investigation into agent
  surfaces nobody is watching.
