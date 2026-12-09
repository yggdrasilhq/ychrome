# ychrome

You are SSH'd into a build server. You start a dev server on `localhost:8000`. Now comes the
tax: open another terminal, remember the port-forward flags, hope 8000 is free on your laptop,
or bind to `0.0.0.0` and feel bad about it.

With ychrome you type the address where you already are:

```sh
pi@build-server:~/app$ ychrome http://localhost:8000
# the terminal viewport becomes a browser on build-server's network
# Ctrl+C, and you are back at the shell
```

<!-- TODO: screenshot of a remote localhost page open in a yggterm viewport -->

## The two ideas

**Where you type is where the address resolves.** Inside a
[yggterm](https://github.com/yggdrasilhq/yggterm) terminal, `localhost` means the machine that
terminal is on: your laptop, a server, a container three hops away. No tunnels, no forwarded
ports, no second window to keep in sync with the first. Outside yggterm, ychrome simply opens a
window of its own.

**Profiles are cheap.** `--profile work` and `--profile personal` each get their own cookies and
logins, so two accounts on the same site sit side by side instead of fighting over one cookie jar.

Around those two ideas sit the things you would otherwise bolt on: ad and cookie-banner blocking
compiled from public filter lists, a built-in Bitwarden/Vaultwarden client with autofill and
one-time codes, and a headless mode that scripts and AI agents can drive.

## Start using it

ychrome ships through `ynpm`, the package manager that comes with yggterm. Install yggterm, make
sure `~/.local/bin` is on your PATH (the installer warns when it is not), then:

```sh
curl -fsSL https://raw.githubusercontent.com/yggdrasilhq/yggterm/main/scripts/install.sh | sh
export PATH="$HOME/.local/bin:$PATH"
ynpm install @ygghq/ychrome
```

To try it once without installing, use `ynpx @ygghq/ychrome` with the same arguments.

```sh
ychrome http://localhost:8000                       # inside yggterm: that machine's page
ychrome                                             # pick a profile, then type an address
ychrome https://chat.example.com --profile work     # outside yggterm: a standalone window
ychrome https://chat.example.com --profile personal
```

Press Ctrl+C, or close the page, to get your terminal back. More in [docs/usage.md](docs/usage.md).

## What works, and what does not yet

Works today: remote-local pages inside yggterm and standalone windows elsewhere; named profiles;
ad and cookie-banner blocking; the password vault with autofill and one-time codes; headless agent
control; prebuilt packages for Linux on x86-64 and ARM64, on the system's WebKitGTK engine.

Not built yet:

- Signing in with passkeys from a page. The vault can read and sign with them; the page side is
  not wired up.
- Promoting a headless session into a visible window.

## Where to go next

- **Using it:** [docs/usage.md](docs/usage.md): profiles, the `--via` option, status notes.
- **Why it exists:** [docs/product.md](docs/product.md), and what it will not try to be.
- **Features:** [docs/adblock.md](docs/adblock.md), [docs/vault.md](docs/vault.md),
  [docs/agent-engine.md](docs/agent-engine.md).
- **How it works:** [docs/architecture.md](docs/architecture.md),
  [docs/protocol.md](docs/protocol.md). Everything else is indexed in
  [docs/README.md](docs/README.md).

## License

GPL-3.0-or-later (the browser ships a compiled derivative of GPL and CC BY-SA filter lists).
`crates/ychrome-vault` and `crates/ychrome-vault-proto` are Apache-2.0. Docs and skills are
CC BY-SA 4.0. Details in `NOTICE`; read `CONTRIBUTING.md` before sending a change.
