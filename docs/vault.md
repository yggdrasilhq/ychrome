# The password vault: ychrome's native Bitwarden and Vaultwarden client

ychrome carries its own client for Bitwarden-compatible vaults, including self-hosted Vaultwarden, so autofill and one-time codes come from the same vault on every machine without a browser extension. Below: setup, the background agent that holds the unlocked vault, how a page host is matched to a login, the command line, cards, reading values in the sidebar, writing and deleting items, passkeys, how it compares with other clients, and exactly what has and has not been proven against a real server.

The vault is not a wrapper around `rbw` (which it replaced) and not a feature of the terminal
that hosts ychrome. A libyggterm app owns its capabilities, its crate and its state. Everything
here lives on the machine ychrome **runs** on, which over ssh is not the machine showing the
yggterm window.

- Crate: `crates/ychrome-vault` (a library and the `ychrome-vault` binary).
- State: `~/.yggterm/vault/`, holding `config.json` (no secrets), `agent.sock`, and `audit.log`
  (one line per release of a card secret, with field names and never values).

## Getting started

Point the client at your server and account once, then unlock. The master password is read from
standard input only: never from a flag and never from an environment variable. It is dropped as
soon as the keys are derived, and a terminal on standard input is refused rather than echoed into
your scrollback, which is why the example reads it into a variable first.

```sh
ychrome-vault configure --server https://vault.example.com --email you@example.com
read -rs PW; echo "$PW" | ychrome-vault unlock
ychrome-vault get github.com        # the password, on standard output
ychrome-vault status                # configuration and lock state
ychrome-vault check                 # unlock in-process and print a summary, to test the whole client
```

## The pieces

| Module | What it owns |
| --- | --- |
| `crypto` | KDF, then master key, stretched key and user key; EncString type 2 (AES-256-CBC with HMAC-SHA256), with the MAC checked in constant time before decrypting; types 3 and 4 (RSA-OAEP) for organisation keys |
| `api` | `prelogin`, the identity token endpoint, and `sync`. Responses are read case-insensitively, because Vaultwarden drifts between PascalCase and camelCase |
| `model` | The unlocked `Vault`: the user key and the still-encrypted ciphers. Metadata holds no secrets; passwords and TOTP secrets are decrypted on demand |
| `totp` | RFC 6238 and `otpauth://` URIs. A code minted from the wall clock goes through `clock` first |
| `clock` | Whether this machine's clock is fit to mint a one-time code. It reads the kernel's NTP state (`adjtimex`), never a time daemon's opinion of itself |
| `matching` | The rules from a page host to an item (below) |
| `generator` | Local password generation: no server and no subprocess |
| `watchtower` | Reused and weak passwords. It groups by SHA-256 digest, so no plaintext password sits in a collection, and only entry labels leave the module |
| `session` | `VaultManager`: configuration, unlock and lock, `add_login`, and the bearer token kept for `resync` |
| `agent` | The unlock cache: a daemon on a Unix socket holding the decrypted vault |
| `fido2` | Passkey assertion and creation (below) |

## The agent that holds the unlocked vault

A vault that ran PBKDF2 with 600,000 iterations and re-synced about 1,100 ciphers on every `get`
would be unusable for automation. Avoiding that, not the cryptography, is what `rbw-agent`
provided. So one long-lived process holds the unlocked vault in memory: you `unlock` once, and
`list`, `get` and `totp` need no key and answer at once.

By default the unlock lasts until `ychrome-vault lock`, a reboot or `stop-agent`. An hourly
re-lock used to break long unattended runs, because an agent in the middle of a task found the
vault locked with nobody there to type the password. On a machine where that trade is wrong, set
an idle timeout:

```sh
ychrome-vault lock-timeout          # show the current value
ychrome-vault lock-timeout 3600     # re-lock after an hour idle; 0 means never
```

The value is stored as `lock_timeout_secs` in `config.json` (default `0`, never). Setting it takes
effect on the running agent immediately and does not lock the vault.

**The socket is the authentication.** `~/.yggterm/vault/` is mode `0700` and `agent.sock` is
`0600`, so reaching the socket already requires being this user. There is no TCP port another
local user could connect to and no token to leak into a command line or environment. A process
running as the same user could read any token we invented, so a token would buy nothing; the
filesystem does the work.

Requests and responses are one JSON object per line:

```text
{"op":"get","name":"github.com","user":null}
{"ok":true,"entry":{"name":"github.com","username":"octocat","password":"…"}}
```

The operations are `ping`, `status`, `unlock`, `lock`, `stop`, `handover`, `sync`, `list`
(`trashed:true` for the trash), `get`, `notes`, `fields`, `card`, `card-secret`, `totp`,
`totp-secret`, `passkeys`, `passkey-hosts`, `match`, `suggest`, `add`, `edit`, `rm`, `restore` and
`generate`. The agent starts automatically on `unlock` and on `ping`, and detaches into its own
process group so the shell that started it can go away. A socket left behind by an agent killed
with SIGKILL is detected (nobody answers) and reclaimed.

Read operations deliberately do not start an agent. A fresh agent holds no keys, so `get` would
fail anyway and leave a useless daemon behind; instead they say "no agent, run
`ychrome-vault unlock`".

### The agent outlives the binary

Rebuild `ychrome-vault` and the old process keeps answering. `get` still works, a newly added
operation comes back as `unknown op`, and the result is confusing. The agent is built to make
this visible:

- `status` reports `version` and `exe_stamp` (path and modification time), and the client sets
  `agent_stale: true` when they differ from its own. This compares binaries only: a running agent
  can report `agent_stale: false` and still not know an operation, so trust an `unknown op` reply
  over the flag.
- Any `unknown op` error is rewritten to name the cause and the remedy.
- `ychrome-vault stop-agent` retires the agent. Because `stop` is itself an operation an old
  enough agent does not know, the client falls back to signalling the process in `agent.pid`
  (SIGTERM, then SIGKILL), since an agent holding decrypted keys must never survive a stop. An
  agent older than the pid file says so plainly rather than pretending to have stopped.

After rebuilding, hand the agent over, or failing that, stop it. Install the new binary before
unlocking, because stopping the agent re-locks the vault.

### `handover`: rebuilding without unlocking again

`stop-agent` drops the keys, so every rebuild used to cost a master password typed by hand on
every machine. `ychrome-vault handover` is the cheaper route: the running agent `execve`s the newly
installed binary in place, keeping its process id and its bound listening socket. Same process,
same socket, new code, and the vault stays unlocked.

The important point is that **`execve` does not keep memory.** It keeps the process id and the
open file descriptors and discards the whole address space, so the keys must cross on some channel.
The choice of channel is the design:

| Channel | Verdict |
| --- | --- |
| command-line arguments | refused: readable by anyone in `/proc/<pid>/cmdline` |
| environment variable | refused: same |
| a file | refused: it outlives the process that wrote it |
| a socket | refused: another process could connect to it |
| **an anonymous pipe** | used: its buffer lives in the kernel, is reachable only through its two descriptors, and disappears with the process if the exec never happens |

What crosses is small: the 64-byte user key, the two bearer tokens, and the idle clock. Ciphers,
organisation keys and folder names are all re-derived by `resync`, which needs only the user key
and the bearer token. The listening socket crosses too, with `FD_CLOEXEC` cleared, so there is no
moment when the socket is unbound: a client that connects mid-swap waits in the socket's backlog
and is answered by the successor rather than told there is no agent.

Both descriptors are prepared in exactly one place, `agent::arm_handover`, and the test that
crosses an exec uses it rather than clearing the flags itself. While the test did its own
preparation, the line clearing the listener's close-on-exec flag (the guarantee that there is no
unbound moment) could be deleted with every test still passing.

**On the far side, an inherited descriptor number is checked before it is used.**
`UnixListener::from_raw_fd` validates nothing. On a number that is no longer open, the Rust runtime
aborts the process (SIGABRT, "IO Safety violation") before any of our code runs; on a number the
successor's own start-up has reused, it succeeds on the wrong object, which then fails every
`accept` forever. So the listener must be a live, listening `AF_UNIX` stream socket and the payload
must be a pipe. Neither refusal is fatal, and each costs only what it must. The socket and the
session are separate, so a bad listener binds a fresh socket and keeps the unlock (losing only the
seamless swap, which the successor reports), while a bad payload keeps the inherited socket and
serves locked, as for a payload that will not decode. The accept loop is bounded for the same
reason: repeated failures back off and then exit with a reason, because a listener nobody can reach
has already lost the unlock and spinning on it only burns a processor core in silence.

The exec cannot be undone: if the successor fails to come up, the unlock is gone and you type the
password again. So every check runs before the agent replies:

1. The agent must be serving a socket and the vault must be **unlocked**. A locked vault has
   nothing to carry, and `stop-agent` costs nothing then.
2. The successor is chosen **by the agent** (`installed_vault_exe`), never named by the client. An
   exec target taken from a request would be privilege escalation on request.
3. It must not be the binary already running, or the agent would exec into itself forever.
4. It must answer `--version` cleanly. That cheaply catches a truncated copy, a wrong architecture
   or a C library that is too new, while the unlock can still be saved.
5. The **session** must still work. The agent runs `resync` first, renewing the bearer token if it
   has expired, because the successor pulls the ciphers again with that token and nothing else.

If the exec still fails, the old process keeps serving and says so on standard error, so a failed
handover costs nothing. If the successor comes up but cannot reach the server, it keeps the keys,
serves an empty vault, and prints the remedy (`ychrome-vault sync`) rather than throwing the unlock
away.

**The cost, honestly.** This is the first path by which the user key can leave `SymmetricKey` at
all (`to_bytes`, `pub(crate)`, one caller). The bytes exist unsealed in a `Zeroizing` buffer for the
length of one write to a private descriptor, read by a process that is about to be this same
process. That is a real widening of the attack surface. It is far cheaper than what it replaces,
and strictly narrower than a keyring or a second live process, either of which would create a
lasting second holder of the key where today there is none.

**The first upgrade still needs a stop.** `handover` is itself an operation an older agent does
not know, so installing it costs one last `stop-agent` on each machine; it pays off from the next
upgrade. That is also why the unknown-operation hint points a `handover` request at `stop-agent`.

Proven so far: the payload framing (encoder checked against an independently written decoder, and
every truncation of it); descriptor handling through a real pipe, including clearing the listener's
close-on-exec flag; refusing an inherited descriptor that is not what its flag promises; the accept
loop giving up instead of spinning; the checks above; and, in `tests/handover_adopt.rs`, a separate
`ychrome-vault agent` process adopting an inherited listener and session, coming up **unlocked**
with no master password, and locking on the inherited idle clock rather than a fresh one. Each of
these has been shown to fail when the guard it covers is removed. Not yet proven: the `execve`
itself, whose signature (same process id, new image) only a live agent can show. The live recipe is
in `.claude/skills/ychrome/SKILL.md`.

## Organisation ciphers

A cipher that belongs to an organisation has its fields sealed under that organisation's symmetric
key, not the user key. The organisation key arrives from `sync` as
`profile.organizations[].key`, a type 4 EncString (RSA-OAEP-SHA1) sealed to the user's public key.
Unwrapping it needs the user's RSA private key, which arrives as `profile.privateKey`: a type 2
EncString under the user key, containing PKCS#8 DER. So the chain is: unlock, user key, private
key, organisation keys, organisation ciphers.

This was missed at first, and the failure was silent. `Vault::items()` skips any cipher it cannot
decrypt, so 59 items of a 1,107-item vault were simply missing while `status` reported 1,107.
`ychrome-vault diagnose` now accounts for every cipher (how many decrypt and why the rest do not),
and `item_count` counts only what can actually be read. An account in no organisation never
touches RSA.

Failing to unwrap one organisation's key is not fatal. That organisation's ciphers stay unreadable
and `diagnose` counts them, which is better than refusing to open the whole vault.

## Matching a page to a login: two deliberately different rules

Both rules look at the item's **name** and its stored **URIs**. (`rbw list` had no URI field, so the
sidebar's old rules could read only names, which is why an entry called "Amazon" never matched
`amazon.com`.)

- **Loose, `suggest`.** The exact host, its `www.` twin, or a base-domain suffix. It floats rows to
  the top of the sidebar, and a person then clicks one. An entry for `example.com` is offered on
  `chat.example.com`.
- **Strict, `match`.** The exact host or its `www.` twin only. It is used by the automatic paths
  (password fill and TOTP), which put a secret into a page with nobody confirming the choice. A
  base-domain entry must never fill a subdomain automatically.

When several accounts exist for one site, the tie is broken by sorting on `(name, username)` and
taking the first, so the choice is deterministic. Both rules live in `matching.rs` and nowhere else.

## The command line

```sh
ychrome-vault configure --server https://vault.example.com --email you@example.com
read -rs PW; echo "$PW" | ychrome-vault unlock   # once
ychrome-vault get github.com                     # password on stdout
ychrome-vault get github.com --field username    # or totp, totp-secret, notes
ychrome-vault fields github.com                  # custom fields, name<TAB>value
ychrome-vault get --id ID                        # one item of several with the same name
ychrome-vault totp github.com                    # 6-digit code (refuses on a bad clock)
ychrome-vault clock                              # what the kernel says about this machine's clock
ychrome-vault passkeys github.com                # rpId<TAB>user<TAB>credId<TAB>created
ychrome-vault card "Example Visa"                 # brand<TAB>holder<TAB>month<TAB>year<TAB>last4
ychrome-vault list                               # name<TAB>user<TAB>folder
ychrome-vault match chat.example.com             # what an automatic fill may use
ychrome-vault suggest chat.example.com           # what the sidebar would float to the top
ychrome-vault watchtower                         # reused and weak passwords, labels only
ychrome-vault generate 24                        # local randomness, no vault touched
ychrome-vault add example.com alice --generate --uri https://example.com
ychrome-vault edit example.com alice --generate   # rotate the password
ychrome-vault edit example.com --rename "Example (work)" --set-user new@example.com
ychrome-vault edit example.com --uri https://example.com --uri https://login.example.com
ychrome-vault edit example.com --set-field "API Key=sk-123"   # custom field
ychrome-vault edit example.com --set-hidden-field "Recovery"  # value from stdin
ychrome-vault edit example.com --remove-field "Old Token"
ychrome-vault edit example.com --clear notes --clear totp     # remove, not blank
ychrome-vault rm example.com alice                # to the trash, restorable
ychrome-vault list --trashed                      # show the trash
ychrome-vault restore example.com alice           # bring it back from the trash
ychrome-vault sync                                # pull the ciphers again, no password needed
ychrome-vault diagnose                            # account for every cipher
ychrome-vault lock
ychrome-vault handover                            # after a rebuild, keeps the unlock
ychrome-vault stop-agent                          # the fallback, which re-locks
```

`generate` defaults to 20 characters; `--no-symbols` leaves symbols out, and `add --generate`
takes the same `--length` and `--no-symbols`. `add` also accepts `--totp` (a base32 secret or a
full `otpauth://` URI), `--notes` and `--folder` (an existing folder). `watchtower` reports
passwords reused across items and weak ones (under 10 characters, or fewer than two character
classes), and returns entry names only. `totp` also answers to `code`.

`totp` refuses to mint on a machine whose kernel says its clock is not disciplined. A 30-second
window tolerates only one window of skew, and a machine 72 seconds out was once minting confident,
always-wrong codes. `--ignore-clock` overrides the refusal once you have read what is wrong, which
`ychrome-vault clock` shows. When diagnosing, do not trust `chronyc tracking`'s `Last offset` or
`RMS offset`, which reported perfect tracking on that machine; `timedatectl`'s
`System clock synchronized:` line and `chronyc tracking`'s `System time :` line told the truth, and
`clock` reads the same kernel state they do.

### Two items with the same name

A vault can hold several items with the same name and username, and then no
name selects any of them. `get` and `fields` take `--id ID` instead, which
names exactly one item and may not be combined with a name or username. It
works with every `--field`.

The refusal for an ambiguous name lists each candidate's id, name, username,
folder, and the record's modified and created dates, newest first and never a
value. Those dates are plaintext in the sync record, so building the list
decrypts no secret. It shows 20 candidates and points at `list NAME --json`,
which carries every id, when there are more.

An agent that predates ids refuses a request by id, because the request carries
no name, and the command line says to run `ychrome-vault handover`. `edit`,
`rm` and the other verbs still select by name and username only.

### A missing field is not an empty one

`get --field FIELD` fails (non-zero exit, reason on standard error, nothing on standard output)
when the item does not carry that field, and succeeds when the item stores it as an empty string.
Those are different facts, and a script must be able to tell them apart: `USER=$(ychrome-vault get
ITEM --field username)` used to capture `""` and exit 0 for both, because the printer used `as_str().unwrap_or_default()`. The same rule covers
`fields --field-name` on a custom field with no readable value.

A custom field can have no value for two reasons, and the refusal names the one the vault actually
found rather than guessing. A **linked** field stores no value of its own; it points at the item's
username or password. An **unreadable** field has a stored value this vault could not decrypt,
which is the organisation-cipher case where one key failing to unwrap leaves exactly that shape.
`Vault::fields` owns the distinction (`FieldValue::Linked` and `FieldValue::Unreadable`) and the
agent sends it as `absent`; nothing downstream works it out again from a null. Telling someone with
a key problem to look for a link that does not exist would be a wrong answer, and a credential
reader must never give one.

The accepted `--field` values have one owner, the `GetField` enum. The flag's help text, its
accepted values and its "invalid value" error are all derived from it, and the match over it is
exhaustive. The list used to be written in four places that disagreed, which is how `totp-secret`
came to work while being undocumented. `totp-secret` prints the text in the TOTP slot verbatim,
even when it is not a valid authenticator secret (a key pasted there by mistake), so it can be
recovered.

### Compatibility with `rbw`

Existing scripts keep working:

| rbw | ychrome-vault |
| --- | --- |
| `rbw list --fields name,user,folder` | `ychrome-vault list` (same tab-separated output) |
| `rbw get NAME [USER]` | `ychrome-vault get NAME [USER]` |
| `rbw code NAME [USER]` | `ychrome-vault totp NAME [USER]` (refuses on an undisciplined clock; `--ignore-clock` overrides) |
| (none; rbw guesses) | `ychrome-vault clock` |
| `rbw unlock` | `read -rs PW; echo "$PW" \| ychrome-vault unlock` |
| `rbw lock` | `ychrome-vault lock` |
| `rbw add NAME [USER]` | `ychrome-vault add NAME [USER]` |
| `rbw generate` | `ychrome-vault generate` |
| (none) | `ychrome-vault watchtower` (reused and weak passwords, labels only) |
| `rbw remove NAME [USER]` | `ychrome-vault rm NAME [USER]` (to the trash, not destroyed) |
| (none) | `ychrome-vault edit NAME [USER]` |
| (none) | `ychrome-vault restore NAME [USER]` (undo a soft `rm`) |
| (none) | `ychrome-vault list --trashed` (show the trash) |

## Cards: details on the command line, the number only into a form

A card cipher (`type` 3) has no login block and therefore no password. The `get` operation resolves
the password first, which is why every card used to answer "has no password" whatever `--field`
asked for. In one real vault, 130 of 1,113 items were in that state and could be reached only
through `notes`.

Like notes and custom fields, a card is read from the raw record. `sync` never parses one into
`RawCipher`; adding a parsed `card` field there would create a second encoding that the raw
patching in `edit_body` could silently diverge from. The record's own `type` is what makes an item
a card, so a stray `card` object on a login is not read as one; otherwise `VaultItem::item_type`
(which the sidebar uses to decide on its fill button) and this reader could disagree about what an
item is.

The reader is split in two, and the type system enforces the split:

| | Carries | Shape |
| --- | --- | --- |
| `Vault::card` returns `CardInfo` | brand, cardholder, expiry, **last four digits** | `Serialize`; a test proves the full number and CVV cannot appear |
| `Vault::card_secret` returns `CardSecret` | the full number and the CVV | **not** `Serialize`, **not** `Debug`, `Zeroizing` |

`ychrome-vault card NAME` prints the metadata row, and there is deliberately **no command for the
number**. The threat is not the socket, since any process running as you can already pull every
password one `get` at a time. It is the **transcript**: a card number printed to a terminal stays
in scrollback, shell history and any agent tool's log, and unlike a password it cannot be changed
on demand. So the number reaches a page the way a password does, as a script the window injects
(the sidebar's `card-fill` action, or yggterm's `web fill-card` command, which use the
`card-secret` operation), and that script returns the names of the fields it filled, never a value.
Every release writes an audit line.

`VaultItem` carries `item_type` for the same reason the passkey badge exists: it holds no secret,
and it is the only thing that can explain in a listing why an item refuses `get`.

### The unlock is the boundary for cards

Every Bitwarden client (the official apps, the browser extension and every third-party client) can
read a card cipher and fill it into a form, and `ychrome-vault` does the same. This was decided on
2026-07-26: the unlock is the security boundary and the only hurdle this path adds. There is no
grant, no per-use consent and no per-caller check. An unlocked vault serves `card-secret` to
whoever can reach the socket, and a locked one refuses with the remedy in the message.

That is not a widening. The socket already hands out every password one `get` at a time, and it is
`0600` inside a `0700` directory, so a process running as you that wanted a card could always have
taken one. A check here and nowhere else would cost you a step at the worst moment, in the middle
of a checkout, while protecting nothing a `get` does not already give away. A grant layer was
designed for exactly this spot and rejected; this paragraph records that.

What is still defended is the transcript:

- There is no command that prints a card number. `ychrome-vault card` prints metadata only.
- The number reaches a page as an injection: socket, fill script, form field. The script returns
  the list of field names it filled.
- yggterm's `web fill-card` answers `{item, field, chars, matched}`: a name, a length and a
  page-side yes or no. The value appears nowhere in `data`, in `error` or in the trace event.

### The audit line

Every release of a card secret appends one JSON line to `~/.yggterm/vault/audit.log` (`0600`,
inside the `0700` vault directory). It is the only lasting record of a card fill anywhere, precisely
because the transcript deliberately keeps none:

```text
{"at":"2026-07-26T13:46:36.000Z","client":"ychrome sidebar",
 "fields":["number","code","cardholder","exp_month","exp_year"],
 "host":"checkout.example.com","item":"Example Visa","op":"card-secret"}
```

The line has two halves. `item` and `fields` are what the vault determined: the resolved item, not
the abbreviation the caller typed, so the line can still answer which card was used, and the
sub-fields actually released. `host` and `client` are what the caller said about itself; on a
machine with one user the socket cannot verify either, just as it cannot verify who is asking for
a password.

It records fields **by name, never by value**. A card number in a log file is the lasting artefact
this whole design exists to avoid, so the test checks that property on the raw file text before
any structural expectation; a leak must fail as a leak, not as a shape mismatch.

The write is best effort and loud on failure. Refusing to fill a payment form because a log file
could not be written would be a second hurdle arriving exactly when you can least afford it.
Nothing reads this file and nothing is refused because of it. It is a trail, not a gate.

The two callers:

| Caller | Reaches the operation through | `client` label |
| --- | --- | --- |
| the sidebar's `card-fill` action | in-process, `ychrome-vault-proto` | `ychrome sidebar` |
| yggterm's `server app web fill-card` | the socket, re-encoded | `yggterm web fill-card` |

yggterm cannot link `ychrome-vault-proto`, so it re-encodes both the messages and the socket path,
the usual seam of a protocol shared between repositories. `ychrome-vault status` reports `socket`,
so the binary that owns the layout answers where the socket is, instead of yggterm working out
`~/.yggterm/vault` from a home directory that a `--dir` option may have moved.

### Still to do for cards

1. **A one-time-code watcher for card 3-D Secure checks**, reading SMS from a phone: one shared
   implementation that returns a code once and never logs it. Its message store must prove it is
   live with a triggered test message before concluding that no message arrived, and that test
   message must come from the same sender family as the code being awaited. Staleness has been seen
   per conversation thread (new messages arriving in one thread while another sat frozen for six
   hours), so a store-wide test passes while the thread that matters is dead.
2. **A live run.** The path is built and unit-tested, but no card number has yet crossed it into a
   real payment form and no `audit.log` exists on a real machine. Until one does, this section
   describes a mechanism, not a receipt.

### How the card gap was found

On 2026-07-26 a live run met the problem the hard way. `web fill-card` advertised
`--field number|expiry|code|holder`, yet every call returned `vault_cli_no_card_op`: yggterm
reached the vault through the command line, which deliberately has no card operation, while
`card-secret` existed as an agent-socket operation the sidebar had used all along. One tool promised
what the other forbade, and it was discovered at a real payment gateway's card form, after a
prepared submission and a one-time code had been used up. The error's own name said where to look:
`vault_cli_no_card_op`.

The same run corrected another assumption: net banking is not a fallback free of one-time codes.
The login needed none, but the transaction asked for a code valid for five minutes. The code never
arrived, the bank session timed out, and a later login with a verified-correct credential was
refused. Nothing was paid by any route.

## Reading a stored value in the sidebar: reveal and copy

Until 2026-08-02 the vault pane could only put a credential into a page. Every control (fill,
card fill, the authenticator code) was an injector, and the Edit form's boxes were empty by design,
with a sentence explaining that the pane never carries a stored secret. Users comparing it with the
Bitwarden extension found they could neither edit existing fields nor see them to copy by hand.
Reading what is stored is the fallback every other client offers when autofill misses, and this one
had none.

The rule that produced the empty boxes is real and has not changed. A schema is fetched again
whenever the panel opens and re-sent with every action, so a value placed in one is broadcast for
as long as it stays there, and pre-filling the form would break that on every render. Stated
precisely:

> A secret is never in a schema at rest and never in a listing.

That leaves room for what is actually needed: an explicit read of one field, for one render.

- **Reveal (the eye)**, on the Edit tab, on the field itself. Pressing it fetches that one field
  from the agent and puts it in that box, readable, for that one render. The value is a parameter
  passed from the action into the schema the action returns. `PaneState` has no field for it, the
  `GET /pane/vault` route can only build without a reveal, and the next render (a refetch, another
  click, reopening the panel) is built without it. There is nothing to expire and nothing to forget.
- **Copy**, the same read, handed to the window as a script that calls
  `navigator.clipboard.writeText`. The clipboard belongs to the machine the window runs on, which
  over ssh is not this one, so the value takes the same road as a filled password: the app computes,
  the window injects. There is deliberately no OSC 52 version, which would put the secret in the
  terminal byte stream and so in the scrollback.
- **On a row** (the Fill tab), the copy actions are in the right-click menu: Copy username, Copy
  password and Copy verification code, offered only for what the listing (which holds no secrets)
  says exists (`has_password`, `has_totp`).
- **The copy script never writes the value into the page.** `totp_script` does, which is right for
  six digits that expire in half a minute; a stored password is neither. A page can read anything in
  its own DOM, and someone copying a password while on an unrelated site has not agreed to give it to
  that site. When the clipboard is unavailable (`navigator.clipboard` exists only in a secure
  context, so a plain http page has none), the page notice gives the reason and points at the eye. A
  hidden-textarea `execCommand('copy')` fallback is refused, because it is the same leak with a
  shorter life.
- **A card has no reveal and no copy.** Its number and CVV reach a page only through the
  `card-fill` injector, for the same reason there is no command for them: a card number in a
  transcript lasts and cannot be changed. Decided 2026-07-26.
- **Which field an action targets has one encoding**, `sidebar::StoredField`. The row menu, the eye,
  copy and custom-field removal all parse the same spec (`password`, `totp`, `totp-secret`, `notes`,
  `field:<NAME>`), and it is the one place that knows which agent operation reads which field. On
  the Edit tab the spec travels in the action name (`edit-reveal:password`, the same grammar as
  `copy-row:`), because a press on an inline field carries the widget's id, and a widget slot is not
  the identity of a stored field.

### The form, shaped like Bitwarden's

The first answer was a separate "Stored values" section, a list of rows with eyes under the form.
Next to Bitwarden's Edit Login it still did not let people see passwords in edit mode, and it
looked lifeless, because a list of rows under a column of blank boxes is not what edit mode looks
like in any client. So the form took Bitwarden's shape:

- **Item details, Login credentials, Autofill options, Additional options**, each a card, in that
  order.
- The mask, the eye and copy are **on the field**. A password box shows mask dots at rest, an eye
  and a copy button at its trailing edge, and a regenerate button that sets up a new random
  password for the next save. (That replaced a "Roll a new password instead" toggle; there is one
  owner for the flag, and Bitwarden has no toggle either.)
- **Save is pinned** in the pane's footer, in the accent colour.

Two mechanisms in yggterm make this safe, and they are why it is not a pre-filled form in disguise:

1. **The dots are a placeholder** (`stored: true` on the widget), never a value. A placeholder
   cannot be submitted, cannot be read back by an action, and disappears on the first keystroke.
   The form still declares every secret box empty, and the test
   `the_edit_form_declares_every_secret_box_empty` passes unchanged.
2. **A revealed value is for display only.** yggterm writes a `stored` field's declared value to the
   page and keeps it out of the form draft, so pressing the eye and then Save does not re-send a
   password nobody touched. Typing does reach the draft, so a replacement is sent and a reveal never
   is. That is what lets one box mean both "here is your password" and "an empty box means leave
   this alone".

Custom fields stay as rows. Their values have no in-place write path (a field is set through the
name and value pair), and a box you can type into that does nothing on save would misrepresent what
it does.

## Creating, editing and deleting items

`add` encrypts every field locally under the user key and sends the EncStrings to `/api/ciphers`;
the server never sees plaintext. `--generate` creates the password here, so it never appears in a
shell's command line.

**It creates three kinds of item.** The agent's `add` operation takes an `item_type`, Bitwarden's
discriminant: `1` login, `2` secure note, `3` card. If it is absent the item is a login, so callers
written before types existed are unchanged. The vault pane's Add tab picks the type and then shows
that type's form: a note has no password box and a card has no URI. Until 2026-08-08 the pane could
only make logins, which is how someone came to try saving a note and find no way to.

**A type belongs in the create path only once this client can read it back.** Identity items (type
`4`) are therefore refused rather than half-supported. Nothing here decrypts an identity, so
creating one would store fields you could never see again, which is worse than not offering it,
because the save would succeed. `generate` applies only to logins and is ignored for other types:
a note has nowhere to keep a password, and creating one would promise a secret with no reader.

### `edit` patches the stored record instead of rebuilding it

A Bitwarden `PUT /api/ciphers/{id}` replaces the **whole** cipher. The server assigns fields
unconditionally (`cipher.notes = data.notes`), so a field missing from the request is not left
alone, it is destroyed. `sync` parses only the fields this client models, so a body rebuilt from
`RawCipher` would silently drop every item's notes, custom fields, favourite flag and password
history.

So `RawCipher` keeps the untouched `raw` JSON from `sync`, and `Vault::edit_body` patches that:

- Server-managed keys (`id`, `revisionDate`, `collectionIds` and so on) are removed by a
  **denylist**, not an allowlist, so a field Bitwarden adds in a future version is sent back
  untouched instead of being dropped by a client written before it existed.
- Patched fields are encrypted under **the cipher's** key (its own item key or its organisation's),
  never blindly under the user key. Getting this wrong is invisible: the MAC check fails and
  `items()` silently skips the item.
- The stored `revisionDate` is sent back as `lastKnownRevisionDate`, so a server whose copy has
  changed since our last sync **refuses** the write ("The client copy of this cipher is out of
  date") instead of overwriting another client's edit.
- Replacing a password adds the old ciphertext to the front of `passwordHistory`, reusing it as it
  is rather than encrypting it again.
- Clearing a field is a separate request, `--clear <field>` (`notes`, `totp`, `username`, `uri` or
  `folder`; repeatable). Setting a field to `""` is still refused rather than quietly encrypting an
  empty string, because a stored empty string and an absent value are different facts and an edit
  must not guess which was meant. `--clear-totp` is the same as `--clear totp`, kept because it
  shipped first; `ClearField` is the one owner of the spelling. There is deliberately no
  `--clear password`: that would destroy a secret with nothing to recover it from (the password
  history records only replacements), and removing an item is what `rm`, which trashes, is for.

A missing value is not an empty one on the write side either. The agent's argument decoder used to
drop an empty value, so `--notes ""` arrived as "you named no fields" and the refusal above could
not be reached from the command line; you were told to name a field you had named. `edit_value` now
keeps the empty string across the socket, so `edit_body` alone answers for it. The live round trip
found this, not code review.

### Custom fields

`--set-field NAME=VALUE` replaces a field's value, adding the field if it is missing.
`--set-hidden-field NAME` does the same for a hidden field and reads the value from **standard
input**, as a password does; it takes one per edit, because standard input carries one value.
`--remove-field NAME` deletes a field.

The rules that are not obvious, each locked by a test:

- **The field is changed in place, never rebuilt.** A custom field carries more than name, value and
  type (`linkedId`, and whatever Bitwarden adds next), so rebuilding it from what this client models
  would lose data in the same way as rebuilding a cipher, one level down.
- **Setting a value on a hidden field keeps it hidden.** `--set-field` means "do not change the
  visibility"; a secret that silently became a plain text field on its next edit would be shown in
  the clear by every Bitwarden client. `--set-hidden-field` is the only thing that changes the type,
  and it only ever hides.
- **A linked field is refused.** It points at the item's own username or password and stores no
  value, so writing one would break what it links to.
- **A duplicated name is refused, not guessed.** Bitwarden allows two fields with the same name;
  picking one could overwrite the wrong secret, and there is no undo.
- **Removing a field that is not there is an error.** "There was nothing to remove" and "removed
  it" are different facts.

### URIs are a list, and an unchanged one keeps what it carries

`--uri` is repeatable and replaces the whole list, in the order given. A URI the item already stores
is carried over as its stored object rather than created afresh, because a URI is not just a
string: it carries the per-URI `match` type chosen in another client, `uriChecksum` on newer
servers, and anything added later. Creating `{uri, match: null}` anew would discard all of it.

### An edit is read back before it is reported

**A 200 from `PUT` is not proof.** It says the server accepted a body; whether the item now holds
what you asked for is a different question. `edit_item` therefore syncs again and runs
`Vault::verify_edit`, which decrypts the fresh cipher and checks each named change. The reply
carries a `verified` list of field labels (`name`, `password`, `field:API Key`, `clear:notes`),
never a value, and a change the re-read cannot find makes the whole edit a failure however cleanly
the write returned.

That receipt also guards against an out-of-date agent. An agent outlives its binary and silently
ignores arguments it does not know, so a newer client's `uris`, `clear` and `fields` would have gone
nowhere and reported success. An old agent cannot fake `verified`, so its absence gives it away, and
the command refuses with the `handover` remedy rather than lying.

Two agents that stay running on two machines will drift apart: run `sync` before a write.

### `rm` trashes by default

The two delete routes are different operations, and the difference cannot be undone. This was
checked against the Vaultwarden source in use (commit `f21a3ada`, release 2025.12.0) rather than
from memory; an earlier note had them the wrong way round, which would have destroyed items while
reporting them recoverable.

| Command | Route | Effect |
| --- | --- | --- |
| `ychrome-vault rm` | `PUT /api/ciphers/{id}/delete` | `SoftSingle` on the server: to the trash, restorable from any client |
| `ychrome-vault rm --permanent` | `DELETE /api/ciphers/{id}` | `HardSingle` on the server: gone, no copy in the trash, no undo |

Soft delete is the default at every layer, and the command reports which one happened
(`"trashed": true` or `"permanent": true`). `rbw remove` deletes permanently, so this is
deliberately safer than `rbw`. `rm` has no sidebar button: a destructive command needs its contract
confirmed before it gets one. Before running any write against a vault that holds real data, say
what you are about to do.

### `restore` undoes a soft `rm`

A soft-deleted item is kept, not dropped. `sync` sorts every cipher with a `deletedDate` into a
separate **trash** list instead of discarding it, so the client can both show the trash
(`list --trashed`) and reverse the delete (`restore NAME [USER]`, which calls
`PUT /api/ciphers/{id}/restore`). The two lists never overlap, and `restore` looks the name up in
the trash only, so it can never touch a live item that happens to share a name. A `--permanent`
removal leaves nothing in the trash and cannot be restored.

## Passkeys

WebKitGTK, the engine ychrome uses, has no WebAuthn implementation (tracked upstream; GNOME Web has
the same gap), so `navigator.credentials` does not exist natively and there is no
browser-extension route either. Chrome's Bitwarden extension handles passkeys without the
platform's FIDO2 interfaces: it replaces `navigator.credentials.create` and `get` in the page's
JavaScript and answers the ceremony from FIDO2 credentials stored in the vault. ychrome does the
same through its userscript mechanism. The Linux-wide fix, credentialsd and an XDG credentials
portal (presented at FOSDEM 2026), is arriving, but WebKitGTK would still need to use it, so it is
not something to act on now.

What exists:

- **Reading.** `sync` parses `login.fido2Credentials[]` into `RawCipher::fido2`, `list` marks items
  with `has_passkey`, and `passkeys NAME` returns metadata with no secrets (`Vault::passkeys`). A
  test proves the private key (`keyValue`) never reaches the listing. Checked against a real vault,
  where 23 items carry a passkey and one decrypted with no leak.
- **Signing an assertion** (`crates/ychrome-vault/src/fido2.rs`, `Vault::fido2_assert`). This is
  the cryptography of the `get()` ceremony: it builds `authenticatorData`
  (SHA-256(rpId), flags, signCount) and signs `authenticatorData` followed by `clientDataHash` with
  ES256 (P-256) using the decrypted `keyValue`, DER-encoded. A known-answer test proves the signature
  verifies against the credential's public key.
- **An agent can never approve on its own.** The signer takes a `fido2::UserPresence` by value, and
  its only constructor is `granted()`, which the window's presence dialog calls. A headless agent has
  no path to a signature, and there is deliberately no agent or command-line operation for signing,
  because exposing one over the socket would create such a path.
- **The browser side.** The `navigator.credentials` userscript shim, the `/fido2/*` signer routes
  protected by a token, the window's presence dialog that creates `UserPresence`, and credential
  creation: `/fido2/create` calls the signer, which calls the agent's `fido2-create` operation and
  `VaultManager::add_passkey_login`, which seals a fresh P-256 key under the user key.

Still to prove: acceptance by a real website, and incrementing `signCount`.

**The shim is installed only where a passkey already exists, which makes enrolment impossible.**
`passkey_shim_scripts` builds its match patterns from the relying-party ids the vault already holds
credentials for, so a site you have no passkey for sees an untouched `navigator`. That is right for
the fingerprinting problem it fixes, but it also means `create()` can never be called there, and
every credential in a vault was therefore enrolled in some other browser. The fix needs an explicit
opt-in per site (asking to enrol on the site you are looking at), not a return to installing the
shim everywhere. It is tracked in [pending-bugs.md](pending-bugs.md).

The security rules for the passkey path:

- Key material never enters page JavaScript; the shim only carries CBOR and JSON blobs.
- A page reaches the signer only through `/fido2/get` and `/fido2/create`, the two control routes
  a page may call. They require the signer token the shim carries (`X-Ychrome-Fido2`), and an
  approval is accepted only through `/fido2/grant`, which is authenticated by a request id that
  travels on the terminal stream, where a page cannot read it (see [The surface
  protocol](protocol.md#who-may-drive-the-control-address-control_token)).
- A person confirms presence in a dialog before every creation and assertion. An agent may drive
  everything except that consent.
- The temporary profile can use autofill, but nothing is stored on the page side.
- Vaultwarden is the state, so there is nothing to sync between machines; each machine runs its own
  signer.

### How the design got here

The first autofill, in yggterm 2.9.66, used `rbw`. The window read the surface's real page address
from the engine, refused pages that were neither https nor loopback, and asked `rbw` for an entry
whose **name** matched the host exactly or without `www.` (rbw's listing had no URI field, so the
name was the matching contract). It injected the credential through the engine's script path, using
the prototype value setters and `input` and `change` events so that React-style forms noticed, and
showed a notice in the page naming the entry. The first vault pane followed on 2026-07-09 with Fill,
Add and Tools tabs, the last holding the reused and weak password scan, working through the
vault in batches of 25. Setting it up meant `rbw config set base_url <vaultwarden>`, `rbw register`,
`rbw login` and `rbw unlock` on the window's machine. The page address came from
`web_surface_page_state`, the command-line form was `yggterm server app web fill [--session <path>]`
(with `--entry <name> [--user <u>]` to pick a specific login), the Add tab pre-filled the URI as
`https://<host>` so real Bitwarden clients would match it, and `rbw add` read the new password
through a one-shot `0700` helper that printed a `0600` staging file under `~/.yggterm/tmp`, so the
secret never appeared in a command line or the environment. The passkey plan was then to bridge to goldwarden, a Bitwarden-compatible
Linux daemon with FIDO2 signing, with `rbw` as the fallback for passwords and codes, behind a
loopback bridge offering `/fill?origin=`, `/fido2/create` and `/fido2/get`.

All of that was superseded by the native client described on this page, which replaced `rbw`
entirely. The rules carried over: key material never rides an HTTP bridge to a page, the
component state of the pane never holds a fetched password (the Add form's typed or generated draft
is the one deliberate exception), and automatic filling never reaches into frames. Upstream
references: GNOME Web's WebAuthn work item 1007 on gitlab.gnome.org, the credentialsd talk at FOSDEM
2026, goldwarden at github.com/quexten/goldwarden, and bitwarden.com/help/storing-passkeys.

## How it compares with the official clients and Keyguard

Asked to reach full parity with the official Bitwarden clients or Keyguard, the useful answer is a
list of the real gaps, and the first thing to know about it is that **most of what is missing is
missing on purpose.** `ychrome-vault` is a client for one person's own Vaultwarden, on machines they
own. It is not a reimplementation of the Bitwarden product. Anything whose value is account
administration, team sharing or moving a vault between vendors is out of scope by design. Verdicts:
have, partial, gap, or not by design.

### Items and editing

| Capability | Bitwarden | Keyguard | ychrome-vault | Verdict |
| --- | --- | --- | --- | --- |
| Login items | full | full | full | have |
| Card items | full | full | create, read and fill; edit name, notes, folder and fields | partial: no editor for card fields |
| Identity items | full | full | not modelled | gap |
| Secure notes | full | full | read, edit and create (command and pane) | have |
| SSH keys | yes | yes | no | not by design: an ssh agent is not this tool's job |
| Create item | yes | yes | `add`: logins, secure notes, cards | partial: no identities, which cannot be read either |
| Edit item | yes | yes | full for logins, from the command line and the pane | have |
| See a stored value | eye per field | eye per field | eye per field, one render at a time, never pre-filled | have |
| Copy a value from a row | username, password, code | same | same, in the row's right-click menu | have |
| Copy a card number | yes | yes | no, injector only | not by design: a card number in a transcript cannot be changed |
| Trash and restore | yes | yes | `rm` (soft by default), `restore`, `list --trashed` | have |
| Clone an item | yes | yes | no | gap: cheap and useful |
| Password history | view | view | kept on every write, not readable | partial |
| Attachments | yes | yes | no | gap: needs its own key handling |
| Move to an organisation | yes | yes | no | not by design: single-account vault |

### Fields

| Capability | Bitwarden | Keyguard | ychrome-vault | Verdict |
| --- | --- | --- | --- | --- |
| Custom fields: text and hidden | yes | yes | read, write, remove | have |
| Custom fields: boolean and linked | yes | yes | read; refuses to write a linked one | partial, deliberately: a linked field has no value |
| Reorder custom fields | yes | yes | no | gap, low value |
| Multiple URIs | yes | yes | yes (repeatable `--uri`, one per line in the pane) | have |
| Per-URI match type | 6 modes | 6 modes | kept on edit, not chosen | partial |
| Favourite flag | yes | yes | kept, not settable | gap, trivial |
| TOTP secret | yes | yes | store, generate, read raw, clear | have |
| TOTP: `otpauth` URIs, custom digits, period, algorithm | yes | yes | yes | have |
| TOTP: Steam | yes | yes | prefix accepted, but not Steam's alphabet | partial: produces wrong Steam codes |
| Passkeys | yes | yes | read, assert, create, but only where one already exists | partial, see above |

### Sync, search and reports

| Capability | Bitwarden | Keyguard | ychrome-vault | Verdict |
| --- | --- | --- | --- | --- |
| Manual sync | yes | yes | `sync`, and a button on the Fill tab | have |
| Last sync time on screen | extension only, not desktop or web | yes | yes, with a staleness warning | have, ahead of the desktop client |
| Automatic sync | yes | yes | when the pane opens and the copy is over 30 minutes old | have |
| Offline writes with merging | no (writes fail) | three-way merge per field | no (writes fail) | not by design: nothing is held locally |
| Search by name and username | yes | yes | yes | have |
| Search notes, URIs, custom fields | yes (indexed) | yes, with qualifiers | no | gap, the most valuable search gap |
| Filter by type, folder, favourite | yes | yes, plus tags | no | gap |
| Filter by has-TOTP | no | no | no | nobody has it |
| Reused and weak passwords | web app only | 13 checks, free, in the app | `watchtower`: reused and weak | partial: ahead of the extension, behind Keyguard |
| Breached-password check (HIBP) | premium, web app | free | no | gap, worth doing |
| Duplicate detection and merge | no | yes | no | gap |
| Tags | no | yes | no | not by design: folders cover it |

### Generation, organisation and account

| Capability | Bitwarden | Keyguard | ychrome-vault | Verdict |
| --- | --- | --- | --- | --- |
| Password generator | yes | yes | length and symbols | partial |
| Passphrase generator | yes | yes | no | gap, cheap and often wanted |
| Username and email-alias generator | yes | yes | no | not by design |
| Use an existing folder | yes | yes | yes (`--folder`, `--clear folder`) | have |
| Create, rename, delete folders | yes | yes | no | gap, small |
| Import (71 formats) | yes | none | no | not by design: this vault is the source of truth |
| Export | yes | yes | no | not by design: high risk, no demand |
| Sends and secure sharing | yes | yes | no | not by design |
| Emergency access | yes | no | no | not by design |
| Change master password or KDF | web app (both clients redirect) | web app | no | not by design: the web vault owns this |
| Two-factor management | web app | web app | no | not by design |
| Browser autofill | its strongest feature | no browser extension at all | login, TOTP and card, per origin | have |
| Biometric unlock | needs the desktop app running | native, plus YubiKey HMAC | no | not by design: the unlock is the boundary here |

### What to build next, by value for effort

1. **Search over notes, URIs and custom-field names.** The gap you meet every day: `list` filters on
   name and username only, while every other client indexes far more. Self-contained, no new
   cryptography.
2. **A passphrase generator.** Cheap, and what people want when a site rejects symbols.
3. **Creating, renaming and deleting folders**, so `--folder` stops meaning "pick from what exists".
4. **A settable favourite flag** and a favourites filter. The flag already survives every write;
   only the toggle is missing.
5. **Cloning an item.** It falls straight out of `add` and a read.
6. **A breached-password check.** HIBP's k-anonymity range API sends five hash characters and no
   account identifier, so it fits this code base's rules. It is the one Keyguard feature with real
   safety value that could be matched.
7. **Identity items**, only if there is a need for them.
8. **Steam's TOTP alphabet.** Today it produces a silently wrong code rather than a refusal, which
   is the worse failure. Small.
9. **A password-history reader.** The data is already kept on every edit.
10. **Attachments.** Real work (keys per attachment, file handling), and nothing is asking for it.

## What is proven, and what is not

- **The TOTP clock check.** Reading the kernel is proven live: `ychrome-vault clock` answers
  `{"sync":"synchronized","source":"adjtimex","max_error_secs":0.03}` and agrees with
  `timedatectl`'s `System clock synchronized: yes`, the only line that told the truth during the
  72-second incident. The refusal is proven by unit test and by mutation (seven production call
  sites, each made to fail and then restored), but cannot be reproduced live without breaking a
  working clock. A full mint through the check against a real vault has not been run either; it
  needs an unlocked agent handed over to this binary, and the unlock is the vault owner's to type.
- **Reading.** Proven end to end against a real vault (1,107 ciphers, 35 with TOTP, 936 with URIs),
  and in `cargo test` against a synthetic vault sealed with the real primitives, so `list`, `get`,
  `totp`, `match` and `suggest` are covered with no network and no master password.
- **Reading by id.** Covered by `cargo test` against a sealed synthetic vault
  with three items of one name, and by running the real binary against a fake
  agent. Not yet exercised against a running agent or a real vault.
- **Organisation keys.** The RSA unwrap is checked in `cargo test` against fixtures produced by
  openssl (`testdata/`), and choosing the cipher key is tested with and without the organisation
  key. Reading a real vault's 59 organisation ciphers was verified separately.
- **Encryption.** A pinned known-answer vector, checked against an independently written sealer,
  plus IV coverage and rejection of a wrong key. A round-trip test alone would pass even if
  encryption and decryption drifted together.
- **`add` against a real server.** An item was created, `cipher_count` went from 1,107 to 1,108,
  `get` returned the exact generated password, and `match` found the item by its stored URI.
- **Reveal and copy in the pane.** Proven live on 2026-08-02 against a throwaway vault
  (`provision_a_scratch_vault_for_a_live_proof`, a Vaultwarden container, and a scratch `HOME` with
  its own ychrome daemon and agent), driven through a separate yggterm client so no one's working
  screen moved. Seen on screen: the Edit tab's "Stored values" rows, the eye showing one value with
  "Shown once", the next refetch showing that row bare again, and the row menu offering Copy
  username, password and verification code. Seen through the page: `navigator.clipboard.writeText`
  resolves from a window-injected script on an https surface, and `readText()` reads back a value of
  the right length (20 for the generated password, 18 for the notes), with the value itself never
  printed. Not yet exercised: the plain-http branch with no clipboard.
- **The whole edit surface against a real server.** Proven against a scratch Vaultwarden
  (`2026.6.0`, git hash `2629bcbe`) in `crates/ychrome-vault/tests/live_edit.rs`, which registers
  its own throwaway account and creates its own items, so it can never touch a real vault. It drives
  the actual `ychrome-vault` binary as a person would type it: title, username, notes, a password
  from standard input (with the old one landing in `passwordHistory`), two URIs at once, the
  authenticator secret, custom fields created, updated, hidden from standard input and removed, and
  `--clear`. Every change is read back through the command line. It also checks that `favorite` and
  `reprompt`, written by a different client and modelled nowhere here, are still on the cipher
  afterwards, which is the property raw patching exists to protect. Run it with:

  ```sh
  YCHROME_VAULT_TEST_SERVER=https://scratch-vault.example.com \
    cargo test -p ychrome-vault --test live_edit -- --ignored
  ```

- **`edit` against a real server, across machines.** Notes were written to an item from one
  machine, then a password-only edit was made from another machine's client; the notes read back
  intact, along with name, username and URI. That is exactly the silent data loss keeping the raw
  record prevents. Custom fields, favourite and password history are covered by `cargo test` only.
- **The `lastKnownRevisionDate` guard.** It fired for real, unplanned: the second machine's agent
  had cached the cipher before the first machine's edit, and the server refused the write ("The
  client copy of this cipher is out of date").
- **`rm` against a real server.** The item was trashed (`"trashed": true`) and left the item list
  (1,108 to 1,107).
- **`restore` and `list --trashed`.** Built and covered by `cargo test`: `sync` keeps ciphers with
  a `deletedDate` in the trash list, the live list and the trash never overlap, and `restore` looks
  names up in the trash only. Not yet exercised against a real server: the full loop of create, soft
  `rm`, `list --trashed`, `restore` and verify needs one live unlock with this binary (installing a
  new binary re-locks the agent).
- **Cards.** Built and covered by `cargo test` against a sealed synthetic card: decryption under the
  cipher key, PascalCase drift, a plaintext `brand`, a sub-field that cannot be decrypted being
  dropped rather than shown as ciphertext, and the absence of the number and CVV from `CardInfo`
  checked on its serialised form. The agent path adds two checks, each shown to fail by changing the
  production code: `card-secret` is gated by the unlock alone and its refusal names
  `ychrome-vault unlock` (shown failing by removing the remedy from the message, and by resolving
  the item before checking the lock), and every release writes one audit line carrying field names
  only (shown failing by deleting the `append_audit` call, and by passing the number where the field
  names go: the test card number, `4111…4242`, appeared in the log and the test failed on it). Not yet exercised
  against a real vault: reading a real card needs a live unlock with this binary, and neither
  injector (the sidebar's `card-fill` or yggterm's `web fill-card`) has been seen working on screen.
  What is proven is the cryptography, the shape and the policy; what is still owed is one
  `ychrome-vault card` on a real card, one screenshot of a card row, and one real `audit.log`.
- **Passkeys.** See the Passkeys section above for what is built and what is still owed.

## See also

- [The surface protocol](protocol.md), for how pane schemas, `eval` replies and the control token
  work
- [Headless browsing for scripts and agents](agent-engine.md), whose `/fill` and `/fill-card` verbs
  use this vault
- [Documentation index](README.md)
