# ychrome

ychrome is a small web browser that opens pages from whichever machine you are working on,
including from a terminal connected to a remote server.

If you run a web app on a remote server, the page usually lives at `localhost` on that server,
and you cannot open it from your own desk without setting up a tunnel first. I built ychrome so
that typing `ychrome http://localhost:8000` in a [yggterm](https://github.com/yggdrasilhq/yggterm)
terminal connected to that server just shows the page, inside the terminal window. The place
you type the command decides which machine the address points to. It also keeps separate
named profiles, so you can stay signed in to two accounts on the same site at once.

## Try it

ychrome is distributed through `ynpm`, the package manager that ships with yggterm. Install
yggterm, make sure `~/.local/bin` is on your PATH (the installer warns when it is not), then
install ychrome:

```sh
curl -fsSL https://raw.githubusercontent.com/yggdrasilhq/yggterm/main/scripts/install.sh | sh
export PATH="$HOME/.local/bin:$PATH"
ynpm install @ygghq/ychrome
```

That puts a `ychrome` command in `~/.local/bin`. To try it once without installing, run
`ynpx @ygghq/ychrome` followed by the same arguments as the examples below.

Inside a yggterm terminal, on any machine:

```sh
ychrome http://localhost:8000     # show that machine's page in the terminal's viewport
ychrome                           # pick a profile, then type an address
```

Outside yggterm, ychrome opens its own window instead:

```sh
ychrome https://chat.example.com --profile work
ychrome https://chat.example.com --profile personal
```

Press Ctrl+C, or close the page, to get your terminal back. More examples are in
[docs/usage.md](docs/usage.md).

## What works today

- Opening a remote machine's local pages inside yggterm, and a standalone window elsewhere.
- Named profiles, each with its own cookies and logins.
- Ad and cookie-banner blocking compiled from public filter lists.
- A built-in client for Bitwarden and Vaultwarden password vaults, with form autofill and
  one-time codes.
- A headless mode that scripts and AI agents can drive.
- Prebuilt packages for Linux on x86-64 and ARM64. The page engine is the system's WebKitGTK.

Not built yet:

- Signing in with passkeys from the browser. The vault can read and sign with them, but the
  page side is not wired up.
- Promoting a headless session into a visible window.

## More

- [docs/usage.md](docs/usage.md): usage guide, profiles, the `--via` option and status notes.
- [docs/product.md](docs/product.md): why ychrome exists and what it will not try to be.
- [docs/architecture.md](docs/architecture.md) and [docs/protocol.md](docs/protocol.md): how
  it talks to yggterm.
- [docs/adblock.md](docs/adblock.md), [docs/vault.md](docs/vault.md),
  [docs/agent-engine.md](docs/agent-engine.md): ad blocking, the password vault, headless use.
- [CONTRIBUTING.md](CONTRIBUTING.md)

## License

- source code: `GPL-3.0-or-later` — the browser ships a compiled derivative of
  nine GPL/CC-BY-SA filter lists
- `crates/ychrome-vault` and `crates/ychrome-vault-proto`: `Apache-2.0` — they
  are reusable infrastructure, not browser code
- repository documentation (`*.md`) and skills: `CC BY-SA 4.0`

See `LICENSE` (the full GPL-3.0 text), `LICENSE-CC-BY-SA-4.0`, and `NOTICE`.

Contributions need a signed CLA, because this project is also licensed
commercially. See `CONTRIBUTING.md` and `CLA.md` — it is a page, you keep your
copyright, and it takes one line to sign.
