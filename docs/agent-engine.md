# Headless browsing for scripts and agents: the ychrome engine

An agent that needs a web page usually gets a fresh headless Chromium, no logins and a memory bill per tab. The ychrome engine is a windowless browser run by the ychrome daemon on each machine, driven through a small JSON API, sharing the same profiles you browse with, and keeping hundreds of pages inside a memory budget. Below: what it runs on, driving it from the command line, the full API, the budget, the security model, how each part was proven, and the decisions behind it.

Phases A to E of the plan are built and proven (approved 2026-07-13, delivered 2026-07-31). You can
rerun every proof yourself; see [Checking it yourself](#checking-it-yourself). Showing an engine
page inside a yggterm viewport (Phase F) is separate work and has not started. The known gaps are
listed throughout and gathered under [Known gaps](#known-gaps).

## What it is for

Before the engine, an agent drove the web through ychrome's visible surfaces: native web views laid
over the yggterm viewport, reachable only when their session was in front, screenshotted only by
taking window focus, and clicked only through synthetic DOM events that WebKit only half honours.
Those limits came from a design built for people, with agents added later.

The engine reverses that. It is a browser host with no window at all: pages render offscreen,
screenshots come back as PNG images, input goes in as real, trusted events, and hundreds of logical
pages can be open at once within an explicit memory and processor budget. Agents are its first
users; a person's viewport may later use the same machinery.

What sets it apart from Playwright or Puppeteer is that the engine runs **inside your real
browsing identity**. Profiles, cookie storage, the network route, content blocking, userscripts,
the user agent, vault autofill and the passkey ceremony are the same machinery ychrome's visible
surfaces use, with one owner for each. An agent researching, filling forms, buying, posting or
triaging does it as you, on your machines, with your network. A laboratory browser cannot.

What it deliberately does not do in this version:

- **No drawing into the yggterm viewport.** That is Phase F, and the agent work must not wait for
  it.
- **No Chrome DevTools Protocol or WebDriver compatibility.** The control plane is ychrome's own
  JSON API. A WebDriver BiDi adapter could be added later if an outside tool needs one.
- **No accessibility-tree extraction.** The structured read is a DOM snapshot taken by an injected
  script; ATK support is future work.
- **No new identity machinery.** Profiles, storage, network routes and the vault are reused, never
  reimplemented. If the engine needs something the surface path has, move it into a shared module;
  do not copy it.

## What it runs on: WebKitGTK on a private headless display

The engine runs WebKitGTK, the same engine as the visible surfaces, on an X display (Xvfb) that the
engine starts and owns, behind a seam (`src/engine/substrate.rs`) that lets the backend be swapped.
That gives the two properties that mattered most, trusted input and faithful screenshots.

The plan originally named WPE WebKit and its headless display. WPE is not what it runs on, because
Debian's WPE WebKit 2.52.5 is built with WPEPlatform turned off, an upstream build option. This was
verified independently twice: no `wpe-platform-1.0` or `-2.0` pkg-config file, no header declaring
`wpe_display_headless_new`, and no `wpe_display_*` symbols exported by `libWPEWebKit-2.0.so.1`.
The version number was persuasive and decided nothing; this is a packaging decision, not a version
to wait out.

WebKitGTK stays, as long as it serves the agents and yggterm well. Do not reopen this by vendoring
WebKit. The objection is not build cost (real: hours and about 20 GB) but that vendoring a browser
engine would make this project permanently responsible for shipping its security fixes, for a
browser holding your real cookies, passwords and vault. Distribution and Flatpak runtimes carry that
work.

WPE would not have bought speed either. The roughly 650 ms start-up is WebKit's own web process,
identical in both ports. WPE would have removed the X server and used somewhat less memory, a modest
gain. If removing Xvfb ever becomes worth trying, the cheap route is libwpe with
`libwpebackend-fdo` (Debian packages both, and ships `cog`, a working WPE browser on that path);
`webkit_web_view_backend_new` is exported by the installed library. That is the older backend API,
and far less work than building WebKit. It is not scheduled.

`ychrome engine probe` reports both backends live. Believe it over this page.

## How it fits together

The engine has no socket, token or lifecycle of its own. It is part of the per-machine ychrome
daemon (see [The host daemon](host-daemon.md)): its API is mounted under `/engine/*` on
`~/.yggterm/ychrome/daemon.sock`, it shares the daemon's journal (so engine actions and routing
commands interleave in time order), and the daemon's session registry will double as Phase F's list
of places to show a page. The engine starts inside the daemon on the first `/engine/*` call.

```
script or agent
     │  ychrome ctl <verb> …          (the command is a thin client)
     ▼
~/.yggterm/ychrome/daemon.sock        (Unix socket, 0600; the engine API is under /engine/*)
ychrome daemon, engine part           (one daemon per machine per user)
     │  headless display              (WebKitGTK on an engine-owned Xvfb, behind the backend seam)
     ├── page pool ────────────────── logical pages (hundreds)
     │     ├── live views (about 12) ─ one web view and WebKitWebProcess each
     │     └── parked pages ───────── saved state, no engine resources
     ├── governor ─────────────────── memory and processor probes, budgets, least-recently-used parking
     └── journal ──────────────────── ~/.yggterm/ychrome/journal.jsonl (shared with the daemon)
```

- **The engine is not a surface.** It never sends OSC 7717 and is not tied to a terminal session.
  It sits beside the surface path and shares the identity modules underneath.
- **The command line**, `ychrome ctl <verb> [key=value ...] [--json]`, is a thin HTTP client over
  the socket. Every verb can also be called directly with curl.
- **Bindings** are the generated GObject crates that `wry` already links (see [Design
  decisions](#design-decisions)).

What the engine reuses rather than rebuilds:

| Concept | Owner | How the engine uses it |
|---|---|---|
| Profiles and cookie storage | `~/.yggterm/web-profiles/<p>/` | same directories, same files |
| Network route (SOCKS per profile) | surface and web-context plumbing | same rule for reusing a tunnel (never churn one during a login) |
| Ad blocking (WebKit content filters) | `webpolicy.rs` and `~/.yggterm/web-adblock/` | same compiled-filter cache |
| Userscripts | `webpolicy.rs`, at document start | same, per profile |
| User agent and browser identity | `useragent.rs` | same |
| Zoom and appearance | `webzoom.rs` and `webappearance.rs` | zoom applies; appearance is window chrome and does not apply |
| Vault autofill, TOTP, passkeys | the vault and `passkey.rs` | same bridge; the passkey presence rule is unchanged |

## Driving it from the command line

`ychrome ctl <verb> key=value ...` sends one request. A value that parses as JSON is sent as JSON
and anything else as a string, so a new engine verb needs no change to the command. `--out FILE` (or
`out=FILE`) catches binary output such as a screenshot and prints the reply as one JSON object.
`ychrome ctl --help` lists the verbs.

```sh
ychrome ctl open url=https://example.com profile=default
ychrome ctl wait page_id=pg_000001 until='{"load":"finished"}'
ychrome ctl eval page_id=pg_000001 js='document.title'
ychrome ctl shot page_id=pg_000001 --out shot.png
ychrome ctl close page_id=pg_000001
```

The verbs are `open`, `close`, `pages`, `goto`, `nav`, `wait`, `eval`, `frame`, `dom`, `shot`,
`input`, `fill`, `fill-card`, `console`, `cookie-import`, `park`, `resume`, `pool`, `metrics`,
`budget`, `batch`, `egress`, `identity` and `status`.

**Wait for the state you expect after every input.** WebKitGTK queues key events in the UI process
and sends the next only after the previous is acknowledged, while `evaluate_javascript` is sent at
once, so a read issued straight after `input type` can overtake the last keystroke and see
`"ada lovelac"`. This happened in about two runs out of three. `/engine/input` now runs the event
loop and flushes before returning, which brought it to five in six; the real fix is that a caller
must `/engine/wait` for the state it expects, and with the wait it was eight out of eight. The flush
is documented as a heuristic in `INPUT_FLUSH`, not as a solution.

Three example scripts in `assets/engine-recipes/` (`crawl-and-extract.sh`, `form-fill.sh` and
`watch-page-until.sh`, run together by `run-all.sh`) follow that rule after every input, and
`form-fill.sh` explains why in a comment. A recipe that races is worse than none.

## The API

The transport is HTTP/1.1 over the daemon's Unix socket, with every route below mounted under
`/engine/` (so `/open` means `POST /engine/open`). All responses are JSON unless stated, and verbs
are idempotent where that makes sense.

There is no engine token, and there must not be one. An earlier draft required
`Authorization: Bearer <token>` minted into `~/.yggterm/web-engine/token`, and an
`ychrome engine serve` command with a socket of its own; both were dropped when the engine moved
into the daemon. The socket's permissions (directory `0700`, socket `0600`) already
carry the authority, and a token adds nothing against an attacker running as the same user, so a
token would only be a second, divergent statement of the same authority.

### Opening and moving between pages

```
POST /open      {url?, profile, tags?, viewport?: {w,h,scale}}      -> {page}
POST /close     {page_id}                                           -> {closed}
GET  /pages     [?tag=…&profile=…&state=live|parked]                -> {pages:[…]}
POST /goto      {page_id, url}                                      -> {page}
POST /nav       {page_id, action: back|forward|reload|stop}         -> {page}
```

`goto` returning means the load has **finished**, not merely that a request was posted. In
`/pages`, `url` is read from the live view, not from what a caller last asked for. (It was the
latter until 2026-08-06, which made the one verb an agent can poll during a navigation unable to see
one.)

Every verb reports a page in one shape:

```json
{
  "page_id": "pg_01hxyz…",
  "profile": "research",
  "url": "https://…", "title": "…",
  "state": "live" | "parked" | "crashed",
  "loading": false,
  "viewport": {"w": 1280, "h": 900, "scale": 1.0},
  "rss_mb": null, "cpu_pct_1m": null,
  "opened_at_ms": 0, "last_used_ms": 0,
  "tags": ["crawl-batch-3"]
}
```

`rss_mb` and `cpu_pct_1m` are always `null`, permanently on this backend. webkit2gtk 2.0.2 exposes
no web-process identifier, so there is no honest way to say which `WebKitWebProcess` belongs to
which view. They are `null` rather than `0` because a zero would read as a measurement. Total memory
is measured and enforced; see [Keeping hundreds of pages within budget](#keeping-hundreds-of-pages-within-budget).

### Waiting

Waiting is what keeps scripts honest.

```
POST /wait {page_id, until, timeout_ms=15000}
  until: {"load": "committed"|"finished"}
       | {"idle_ms": 500}                       # network and layout quiet
       | {"selector": "css", "state": "attached"|"visible"}
       | {"js": "expr"}                          # polled for a truthy value every 100 ms
-> {met: true, elapsed_ms} | {met: false, reason}
```

### Reading a page

```
POST /shot {page_id,
            region: "viewport" | "full" | "element" | "rect",   # default viewport
            selector: "css", nth?: k, require_unique?: bool, padding?: px,  # element
            rect: {x, y, w, h},                  # rect, in DOCUMENT-space CSS pixels
            prescroll?: bool}                    # walk the page first so lazy content loads
  -> PNG bytes (Content-Type: image/png)
  + X-Ychrome-Shot: {region, mode, width, height, scale, document:{…},
                     crop?:{css,device}, selector?:{matches,hittable,nth,…},
                     prescroll?:{steps,capped,…}}
POST /dom  {page_id, mode: "html"|"text"|"snapshot"}
  -> snapshot: the tree of things you can act on, [{role,text,selector,rect,value?}…],
     built by an injected script (buttons, links, inputs, selects, textareas,
     [role] and [contenteditable] elements)
POST /console {page_id, clear?: bool = true}
  -> {installed, entries: [{kind, level, text, at, source?, line?, col?, stack?}…]}
     kind: "console" | "error" | "rejection" | "resource"
POST /eval {page_id, js, await_promise: bool, timeout_ms}
  -> {value} | {error}
POST /frame {page_id,
             frame: "css" | index,      # the frame element, in the top document
             frame_nth?: k,
             selector: "css", nth?: k,  # resolved inside that frame
             timeout_ms?: 4000}
  -> {ok, frame:{selector,nth,tag,box,target_origin,frames},
      exists, count, nth, tag, text, text_length, text_truncated,
      value, value_length, value_withheld, rect, viewport, visible,
      in_viewport, on_target, hit_tag, hit_id,
      point:{x,y}}                       # the viewport point a click must land on
```

With `await_promise=true`, `/eval` wraps the script so the engine waits for the promise itself;
scripts never need to hand-roll the polling. `/eval` refuses a `frame=` argument; see below.

`/dom snapshot` comes with a guarantee: every selector it emits is checked in the page to resolve to
exactly the element it describes, and one that does not is returned as `null` and counted. Password
inputs are redacted (`value: null, redacted: true`). Both properties are tested by deliberately
breaking them.

#### Screenshots: four regions and two traps

Full-page capture is native. WebKitGTK's `webkit_web_view_snapshot` takes
`WEBKIT_SNAPSHOT_REGION_FULL_DOCUMENT`, which renders the whole laid-out document in one call. The
obvious alternative, scrolling and stitching viewport captures, is strictly worse and is not used: it
leaves seams, repeats every `position: fixed` header once per tile, and leaves the page scrolled
somewhere the caller did not put it. Measured on a 1280x2910 test page: one snapshot, one fixed
header at the top, no seam.

`element` and `rect` are that same full-document snapshot **cropped from the pixels already
captured**, never a second snapshot. Two snapshots taken a scroll or an animation frame apart could
show different content for "the element" and "the page it is part of".

- **The crop scale is measured, never assumed.** You give CSS pixels; the snapshot is in device
  pixels. The engine divides the snapshot's real width by the document width the page reports and
  crops with that, so nothing depends on `devicePixelRatio` (which is reported alongside, so a
  disagreement shows). Rounding is outward, so a one-pixel border is never cut off.
- **`full` does not load content that was never near the viewport.** A full-document snapshot
  renders what is laid out. A page that loads lazily has never run its `IntersectionObserver`
  callbacks below the fold, so it captures as a full-height page of empty boxes, and the snapshot is
  not wrong: the images really are not there. `prescroll: true` walks the document one viewport at a
  time with a 120 ms pause between steps, then restores the scroll position. This cannot be one
  `eval`, because a synchronous scroll loop never gives the observers and fetches the event-loop
  turns they need, so the loop runs in Rust with the pause between steps. On a test page, three of
  five bands stayed unloaded without it; with it, all five loaded.

A `rect` is in **document** coordinates, not viewport coordinates. That is the one mistake callers
make, so a crop that misses the capture is refused with a message saying so, rather than answered
with a blank PNG.

```sh
ychrome ctl shot page_id=pg_000001                        --out shot.png
ychrome ctl shot page_id=pg_000001 region=full            --out page.png
ychrome ctl shot page_id=pg_000001 region=full prescroll=true --out page.png
ychrome ctl shot page_id=pg_000001 region=element selector='#main' padding=8 --out el.png
ychrome ctl shot page_id=pg_000001 region=rect \
    rect='{"x":0,"y":1100,"w":700,"h":400}'               --out area.png
```

`region=element` resolves its selector through the same pool of clickable elements that
`/engine/input` clicks through (same filter, same `nth` default, same
`{matches, hittable, hidden, zero_size}` report), so "screenshot the button I am about to click"
cannot pick a different element from the click.

#### Reading inside a cross-origin frame: `/frame`

A payment form rendered inside a bank's `<iframe>` used to be unreachable: `eval` runs in the top
document, `window.frames[0].document` throws `SecurityError` by design, and no verb took a frame.
That stopped a live fee payment. `/frame` closes the gap, and its shape follows from
four measurements (`ychrome engine frames` and `ychrome engine worlds`):

| Measured | Why the verb looks like this |
|---|---|
| an `@all-frames` userscript does run inside a cross-origin child | that is how our code gets in, with no web-process extension |
| `postMessage` delivery is not limited to one script world | the command can be seen and forged by the page, so the bridge only reads |
| `window.webkit.messageHandlers` is limited to one world | the answer goes to the UI process, where a forger cannot hear it |
| `script-message-received` returns the content manager, not the frame | a payload's `frame` or `origin` is a claim, so frames are addressed by the caller's selector |

A command goes out by `postMessage` addressed to the frame's own origin and carries a selector, so
whatever occupies that frame learns a selector, not a capability. The reply comes back on a channel
registered in the engine's own world. A forged read gains the forger nothing, because it cannot see
the answer, and since there is no write operation at all, there is no forged write to worry about. A
page cannot use the engine to set a value in a document from another origin, which would otherwise
be a same-origin-policy breach the engine provided.

`/eval` refuses `frame=` and always will. Honouring it would need a bridge that runs a page-supplied
string inside another origin's document, and a hostile top page can forge the command carrying one.
No token defends against that, because whichever document receives the message reads the token
straight out of it. The refusal points at `/frame` instead.

**Writing is not a bridge operation.** It is a real `GdkEvent`, aimed using the rectangle the bridge
measured. `point` is the frame's own box plus the element's rectangle inside it, and
`/engine/input`'s `frame=` computes it with the same function, so a caller clicking by hand and one
passing `frame=` aim at the same pixel.

Two refusals are specific to frames and both are honest rather than best effort:
`outside_frame_viewport` (the engine does not scroll a cross-origin child, because scrolling changes
state and every operation here can be forged) and `point_outside_frame` (the element's rectangle
resolved to a point outside the iframe's box, where a click would land on the embedding page, not in
the frame). `target_moved` and `zero-size element` use the same words as the top-document resolver,
so one vocabulary covers both.

A password field answers with `value_length` and `value_withheld: "password"`, never the secret,
the same boundary `/fill` keeps. The limit is stated plainly: a card number is an ordinary text
input, so it is **not** covered.

```sh
ychrome ctl frame page_id=pg_000001 frame='#pay' selector='#otp'
ychrome ctl input page_id=pg_000001 \
    events='[{"type":"click","frame":"#pay","selector":"#otp"},
             {"type":"type","text":"424242"}]'
```

`ychrome engine frame-verb` proves this end to end on a two-origin test page whose child is inert
HTML, with no script and no listener, because a child that helped would prove nothing about a real
payment gateway. Its `#decoy` band sits exactly where an untranslated point would land, so the click
cannot pass by arithmetic accident.

#### Why a page that "does nothing" may be failing: `/console`

A script that throws looks exactly like one that does nothing, and until 2026-08-06 the engine could
not tell which. A payment SDK builds its `<iframe>` and navigates it a few statements later; if
anything in between throws, the element is in the document, visible and sized, and its `src` is empty
forever. Every DOM probe reports "built, never navigated", a symptom rather than a cause. A live
investigation of a payment gateway stopped at exactly that wall, because the reason was in a console
message nobody could read.

The page instrument is injected when the load is committed (`LoadEvent::Committed`), the earliest
point the engine can reach, with the document created and its scripts not yet run, and
`/engine/console` drains what it recorded. Reading clears the buffer by default, because an undrained
buffer fills with the same error a hundred times and buries the next one. Every read is logged as
`engine.page.console`, so a page's errors land in the daemon's journal even if no agent asks.

Errors and rejections cost the page nothing. They are captured with `addEventListener` on `error`
(in the capture phase, so failed subresources are caught too) and on `unhandledrejection`. These only
add listeners, so no handler the page owns is replaced and `window.onerror` is left for the page. A
rejection reports its message with the stack beside it, because WebKit's `Error.stack` is bare frames
with no message line; preferring the stack once reported `@sdk.js:79:32` for a rejection whose whole
content was its sentence.

`console` is the one thing patched, and the cost is stated. There is no listener for it, so the five
methods are wrapped; each calls the original and reports the native source from `toString`, which
defeats a casual check but not a determined fingerprinting script. It is deliberately not installed
in the profile's content manager: that manager is the identity `/policy` declares, and putting a
debugging aid there would make the engine a different browser from the visible surface on every
site, for good.

`ychrome engine embed` is a separate check that reports rather than gates, because which mechanisms a
backend supports is a measurement, and failing on a mechanism nobody uses would teach agents to
ignore it. It runs thirteen cases: one real ES module defining one real custom element that builds a
dynamic iframe against a second origin. All eleven ways of filling a frame work on the headless
WebKitGTK backend: `src` set before and after appending, `srcdoc`, `document.write` into the initial
`about:blank` child, assigning and replacing `contentWindow.location`, a form whose `target` names
the frame, a `postMessage` handshake, an iframe inside a shadow root, and a module that builds at top
level instead of in a ready handler. So an SDK that builds its iframe and never navigates it is **not**
hitting an engine gap. The other two cases show what it is: a start-up that builds the frame and
then throws, and one whose asynchronous start-up rejects. Both reproduce the live symptom exactly
(frame present, `src` empty), and both pass only when `/engine/console` names the reason. One case is
an expected refusal, and is the control: a form whose `target` names no existing frame asks for a new
window, and WebKit blocks a window nobody clicked for. An `id` is not a `name`, and an SDK that
confuses them gets silence.

### Acting on a page

```
POST /input {page_id, events: [
  {"type":"click",  "selector":"css", "nth"?: k, "require_unique"?: bool}
| {"type":"click",  "frame":"css"|index, "frame_nth"?: k, "selector":"css", "nth"?: k}
| {"type":"click",  "x":…, "y":…, "button":"left"|"right"|"middle", "count":1|2}
| {"type":"move",   "x":…, "y":…}                # real hover: menus and tooltips work
| {"type":"type",   "text":"…"}                  # key events to the focused element
| {"type":"key",    "key":"Enter", "mods":["ctrl"]}
| {"type":"scroll", "dx":0, "dy":…, "x"?, "y"?}
| {"type":"mousedown"|"mouseup", "x":…, "y":…, "button"?}
| {"type":"drag",   "from_x":…, "from_y":…, …}
]} -> 200 {ok, dispatched: n, resolved: [{selector, matches, hittable, hidden,
                                          zero_size, nth, ambiguous, x, y, tag}…]}
    | 400 {ok:false, error}                         # the batch is malformed
    | 409 {ok:false, error, dispatched, failed_at, resolved}   # the page refused
```

Every event is a real `GdkEvent`, never a `dispatchEvent`, so WebKit treats it like input from a
person: focus moves, `:hover` applies, default actions run, and `isTrusted` is true. That ends the
whole class of problems where synthetic clicks over-report success and synthetic Enter keys under-
deliver. The test page records `isTrusted` for every kind of event, and the flow test checks none is
`false`.

#### Clicking by selector: which element, and is it really clickable

An earlier version clicked the first element matching the selector, at its centre, and that was the
bug. `document.querySelector` returns the first match, and real pages carry hidden duplicates: one
brokerage login page has six or more `button[type=submit]`, five of them dead and the live one third
in document order. The engine clicked the first, answered `{"dispatched":3,"ok":true}` for a click
that reached nothing, and that false success led an agent to three wrong conclusions in one session,
including blaming a vault for a two-factor rejection that had never been submitted.

The rule now: **the candidates are the clickable matches, in document order, and the default is the
first of them.** Hidden duplicates are noise, not ambiguity; a page with five dead submit buttons and
one live one has exactly one answer, and refusing would be refusing to answer. This is also what the
visible surface's matcher does, and two parts of one browser answering the same question differently
is a divergence the project does not allow.

Both alternatives are available on the request, before the click: `"nth": k` takes the k-th
clickable match, and `"require_unique": true` refuses with `ambiguous_selector` when more than one
match is clickable. Every selector click returns its `resolved` report, so a caller that took the
default still learns it was one of nine.

Resolution has two phases, the same shape the surface matcher arrived at: classify every match and
fix the live candidates; pick one, `scrollIntoView`, **let the scroll settle (120 ms)**, then measure
the chosen node again. A rectangle read in the same tick as the scroll is the pre-scroll rectangle,
which is how a click lands where an element used to be. The second phase stamps `post_scroll` as a
contract token, and a result without it is refused.

Clickability is the browser's own answer: `document.elementFromPoint` at the centre must return the
element **or something inside it**. Not something containing it: a click on a container reaches the
container, and since `<body>` contains every element, accepting a container would accept every
candidate unconditionally. That one clause was what made the earlier check do nothing.

Refusals use the surface matcher's words: `no element matches`, `no_hittable_match` (with counts of
`zero_size_element` and `hidden`), `detached_node`, `target_moved`, `handle_lost`,
`rect_not_reresolved`, plus `ambiguous_selector` for the opt-in above.

**A batch resolves each event against the page as it is when that event is sent.** Resolving all of
them up front measured event 2 before event 1 had changed anything, so
`[{click "#open"},{click "#item"}]` could not work, and a click that merely moved its target landed
where the target used to be. The shape of the whole batch is still checked up front, so a malformed
batch sends nothing; a refusal in the middle is a fact about the page, answered with the number of
events actually sent and the index that stopped it.

#### Filling a login from the vault: `/fill`

```
POST /fill  {page_id, entry, user?}
  -> {ok, entry, filled: "filled"|"user-only"|"no-fields"|"unverified",
      fields: [{field, target, present, ok, want, got}…], confirm, secret_field_count}
   | 502 {error: "vault: …"}                       # the vault refused (locked, no item)
```

`user` chooses between several logins stored under one item name. The reply names fields, never a
value: the secret comes from the machine's vault agent, goes straight into the injected script, and
is dropped. `unverified` (added 2026-08-07) is the answer to watch. The other three describe what
the script set out to do, and only the read-back in `fields`, a length and never a value, separates
a fill that landed from one the page truncated, reformatted or re-rendered away. All four used to
answer `filled`.

This verb was documented for months before it existed, and the gap was found only when a run needed
it and had to pass the payload through a private file instead. A documented verb with no
implementation is worse than an undocumented one, because it is read as a capability and planned
around.

#### Filling a card from the vault: `/fill-card`

```
POST /fill-card {page_id, item, user?}
  -> {ok, item, host, kept, filled: [label…], mismatched: [label…],
      absent: [label…], no_value: [label…]}
   | 502 {error: "vault: …"}
```

This types a stored card into the page's payment form: `cc-number`, `cc-csc`, `cc-exp-month`,
`cc-exp-year` and `cc-name`. `kept` is the vault pane's one-line summary, so both report a card fill
in the same words.

The reply carries field labels only, not even a length, which is stricter than `/fill`: for a card
the length itself says something, since 15 and 16 digits name different card networks. The number is
read by the machine's vault agent, put into the injected script and dropped. No ychrome verb prints
one, by design, because a number in scrollback or an agent's transcript lasts and, unlike a password,
cannot be changed on demand.

The four lists are four different outcomes, and the middle two used to be one silence:

- **filled**: written, and read back holding exactly what was written;
- **mismatched**: the box is there and holds something else (an input mask regrouped the digits),
  so the fill is not done;
- **absent**: the vault had the value and the form has no such box (common: one MM/YY control
  instead of two);
- **no_value**: the form asked and the vault item does not carry it. That card is about to be
  declined, and the fix is in the vault, not on the page.

Test it on `tests/fixtures/fill-readback-harness.html` (case 3, and `?card=hostile` for the
mismatched and absent cases), never on a real payment gateway. A real card payment is the card
holder's decision, every time.

The verb exists because yggterm's `server app web fill-card` needs a registered yggterm window, and a
headless server has none, so the one kind of task with the strongest reason to stay off a personal
laptop was the only kind that had to run on one.

#### Putting cookies into a page's profile: `/cookie-import`

The network process reads the cookie file once, at start-up, so editing the file on disk (for
example from curl) never reaches a running page. `/cookie-import` puts cookies into a page's profile
store directly. It takes an inline `cookies` array or a Netscape-format `jar` path, filtered to the
host of an `origin` URL, and refuses an import with nothing in it. The reply's `visible_for_origin` is
the store's own read-back, not a report that the additions succeeded, and values never appear in it.
An acknowledged import does not by itself prove that the whole of a website's state was synced.

#### What the page asks for: new windows and script dialogs

Two things a page does on its own, neither of them a verb, were both silently dropped until
2026-08-06. `ychrome engine gateway` proves the fixes: seven steps against two real local origins,
and removing the two handlers makes exactly four of them fail.

**A new window becomes a page.** `window.open`, a `target="_blank"` link and a form targeting a new
window all reach WebKit's `create` signal. With no handler, `window.open` returns `null` and the
navigation is discarded: on a two-origin test page, not one byte left the machine, while
`/engine/input` answered `{"dispatched":3,"ok":true}` and the page sat still. That is how a bank
payment gateway behaves (the merchant's payment form targets a popup), so an agent saw a successful
click and a page that never moved.

The handler creates a real child view (built with `related_view`, which WebKit requires, and with the
profile's own content manager so the popup keeps the ruleset and userscripts), registers it as a
logical page tagged `opened-by-page`, and logs `engine.window.create`. Folding the popup into its
opener would be a second lie: the page asked for two documents and would get one. A popup is listed
at its provisional address as soon as its navigation commits, before the document is parsed;
`/engine/wait` tells you when it is a document. Its load has no caller waiting on it, so
`engine.window.load` and `engine.window.load_failed` in the journal are the only record of how it went.

A popup must not be shown before `create` returns. Showing the view runs WebKit's page setup, and
doing that while WebKit is still inside `createNewPage` loses the navigation being handed over: the
view is listed at the right address with `location.href === "about:blank"` and a load that never
finishes.

**A script dialog is answered, never shown.** `alert` is dismissed, `confirm` and the before-unload
confirmation are accepted, `prompt` is answered with the page's own default text, and each is logged
as `engine.script.dialog` with the answer given. Left unanswered, WebKitGTK puts up a modal dialog on
a display nobody sees, the page's script stays stuck inside `alert()`, the navigation it was about to
make never happens, and every later verb on that page times out with
`engine call did not answer within 30s`, which is word for word what a live run against a payment
page recorded before the cause was known. The hang affects only that page; the rest of the pool keeps
answering. There is no person at this display, so the alternative to answering is not letting a
person decide but a page hanging until the daemon dies. The journal makes each decision attributable.

### Pools, budgets and batches

```
GET  /pool                     -> {live, parked, budgets, pressure}   (also /metrics)
POST /park   {page_id}         -> {page}        # save the place, drop the view
POST /resume {page_id}         -> {page}        # recreate the view, restore the place
POST /budget {max_live?, max_rss_mb?}           # change the budgets; logged
POST /batch  {open: [{url, profile, tags}…], concurrency?: 8}
  -> NDJSON, one line per page as it finishes loading, then a "summary": true line
POST /egress {profile, socks?}                  # the network route for a profile
POST /identity {profile}                         # the identity applied to a profile
GET  /status
```

`/batch` is a convenience loop over `/open` and `/wait` with the governor in charge, and it must not
get around the budgets. Each line is flushed as it completes, and the final summary line lets a
reader tell a finished stream from a dropped connection; `ychrome ctl batch` prints each line as it
arrives. The network route is chosen by the caller and applied per profile rather than per page,
the same rule as for surfaces, because changing a proxy in the middle of a session is what breaks a
login.

## Keeping hundreds of pages within budget

A real page's `WebKitWebProcess` costs 80 to 300 MB of proportional memory (PSS), so a hundred live
views would be 10 to 30 GB. So:

- **A logical page is not a live view.** A logical page is an entry in the pool with an identity
  (profile, address, tags, scroll position, history position, a snapshot of form state). A live view
  is engine resources. The pool holds hundreds of logical pages and keeps only the working set live.
- **The working set** is `max_live` views (default 12). Beyond that, the least recently used page is
  **parked**: the engine saves `{url, scroll, history_index, form_state}` (form state through the
  injected extractor, best effort), destroys the view and keeps the logical page. Cookies and local
  storage already live in the profile on disk, so parking loses nothing lasting. `resume` recreates
  the view and restores the place, not just the address.
- **Budgets are enforced.** A governor checks every 2 seconds, reading PSS from
  `/proc/<webproc>/smaps_rollup` and process CPU time. Over `max_rss_mb` (default 4096) in total, it parks
  least-recently-used pages until under. A per-page limit (`per_page_rss_mb`, default 1500, which
  would call `webkit_web_view_terminate_web_process` on a single leaking page and mark it `crashed`) is **not implemented and
  cannot be scheduled**, because it needs the per-page attribution this backend cannot give. The total
  budget is what keeps the machine within limits.
- **WebKit's own settings**: memory-pressure settings are conservative, and each view gets its own
  process by default (for isolation). A `views_per_process` setting to share processes between views
  can be added if measurement ever justifies it.
- **Back-pressure**: `/open` and `/batch` return `429 pool_saturated` with the current pressure
  figures rather than queueing forever, so scripts see the limit.

## Logging and measurement

- **The journal** is the daemon's `~/.yggterm/ychrome/journal.jsonl`, not a second file. It records
  every verb with its latency, every governor action (park, resume or kill, with the numbers that
  caused it), every page state change and every input batch.
- **Per-page measurements** (in `page` and `/metrics`): navigation timing (time to first byte,
  DOMContentLoaded and load, read from `performance` when loading finishes), screenshot latency and
  eval latency at the 50th and 95th percentile.
- **Totals**: pool occupancy, park rate, kill count, budget headroom, and the engine's own memory.
- **`ychrome engine bench`** opens pages concurrently through the real router, waits, screenshots and
  closes them, and reports latency and memory. Run it after every engine change; its numbers go in the
  journal so drift shows across versions.

## Security

- The socket is `0600` and that is all: only the same user, never exposed to the network, and no
  bearer token (see [The API](#the-api)).
- **The journal is the audit trail.** Every action an agent takes through the engine is attributable
  and can be replayed in time order. There is no silent driving.
- **Passkeys keep the presence rule unchanged.** The engine routes `navigator.credentials` through the
  same shim and presence dialog, so an agent can never approve a passkey for itself. Password and code
  autofill follow the vault's existing rules (exact origin, one journal line per fill).
- Engine pages are real, signed-in browsing. The protections are identity (Unix permissions),
  attribution (the journal) and the ability to stop everything (stopping the daemon), not a
  deliberately limited browser.
- A per-profile setting to refuse agent driving (`"agent_drive": "allow" | "deny"` in
  `web-profiles/<p>/profile.json`, enforced at `/open`, with `allow` as the default) was planned so that a sensitive profile could opt out. It is not
  implemented.

## Checking it yourself

Each proof is a subcommand that runs against a private headless display and journals its results:

| Command | What it proves |
|---|---|
| `ychrome engine probe` | which backends are available on this machine, checked live |
| `ychrome engine gate` | Phase A: display and view, loading a page, faithful PNG pixels, `eval`, and trusted versus synthetic input |
| `ychrome engine flow` | Phase B: `/nav`, all four `/wait` forms, `/dom` and the whole `/input` set (11 steps) |
| `ychrome engine hit` | clicking by selector: hidden duplicates, covered and `pointer-events:none` buttons, unreachable ones, twins, a node that detaches itself (15 steps) |
| `ychrome engine parity` | Phase C: the engine and the visible surface are the same browser to a website (5 checks) |
| `ychrome engine govern 300` | Phase D: 300 pages within the budget (6 checks) |
| `ychrome engine bench` | concurrent opens, listing and screenshots through the real router |
| `ychrome engine gateway` | new windows and script dialogs (7 steps) |
| `ychrome engine embed` | which ways of filling an iframe work (13 cases; reports rather than gates) |
| `ychrome engine frames`, `ychrome engine worlds` | the measurements behind `/frame` |
| `ychrome engine frame-verb` | `/frame` and frame clicks against an inert cross-origin child |
| `assets/engine-recipes/run-all.sh` | Phase E: the three example scripts |

Several of these are checked by mutation: the test is shown to fail when the property it guards is
removed. For `hit`, restoring the old "accept a container" check (`hit.contains(el)`) fails the container step, removing
the liveness filter fails two steps, and both together (the old resolver) fail the original case with
`dispatched:3` and an unchanged `document.title`.

The gate (`src/engine/gate.rs`) journals `engine.gate.proof` lines to the daemon journal and writes
its PNGs to `~/.yggterm/ychrome/engine-gate/`. Its results, on a headless container with no display server and no GPU:

| Proof | Evidence |
|---|---|
| 1. display and view | backend `webkitgtk-headless`, display `:90`, 227 ms |
| 2. example.com | committed `https://example.com/`, `readyState: complete`, 856 ms |
| 3. PNG pixels | `<h1>` rectangle `(205,115) 614x33` read from the DOM; 1,338 dark pixels inside it, 0 in a blank control region; 1024x768, 16,968-byte PNG, 118 ms |
| 4. eval | `document.title` returns `"Example Domain"` |
| 5. isTrusted | synthetic `dispatchEvent`: guarded state `untouched`, seen `[false]`. Trusted `GdkEvent`: `mutated-by-trusted-input`, seen `[false, true]`. 2 events sent, 2 live pages at once |

Proofs 3 and 5 are comparisons, not file-size checks. A blank image scores no dark pixels in the
heading, and a uniformly dark one scores them in the control region. The test page changes its
guarded state only when `event.isTrusted`, so a backend without trusted input fails instead of quietly
recording `false` twice; a unit test locks that property of the test page. Counting dark pixels inside
the heading's own rectangle, rather than comparing against a reference image, matters because the
same page renders with different fonts on different machines, and a golden-image check would fail for
reasons unrelated to the engine.

The gate and the flow test also pass on a desktop machine with a running yggterm, and can be run
there without disturbing anything: put the binary at a private temporary path rather than installing
it, point `HOME` at a private directory so nothing touches `~/.yggterm`, and let the engine start its
own Xvfb on a free display (it skips displays already in use). Afterwards, check that no Xvfb of ours
is left running and that the X lock files are as they were.

Other measurements, all from 2026-07-31:

- **Phase B**: 10 pages opened concurrently in 1.3 to 2.2 seconds of wall time (the median within
  1 ms of the wall time, so genuinely overlapped), 10 listed live, 10 PNG captures at about 47 ms each.
  The routes were first unit-tested over a `UnixStream` pair through `handle_unix_conn`, the daemon's
  connection handler, before Phase E proved them over the real socket.
- **Phase C**: the identity module is an adapter that owns nothing. The profile directory comes from
  `crate::profile_dir`, ad blocking, userscripts and the user agent from `webpolicy::policy`, zoom
  from `webzoom`, and the ruleset stamp from `adblock::rules_stamp`; a unit test locks this, because a
  forked profile path would still work and would silently make the engine a different browser. The
  content filter compiled in 17,855 ms into a cold store, loaded in 0 ms for a second profile and in
  1 ms in the next process. The ad-blocking comparison used EasyList's `##.Adsense`, emitted as one of
  971 generic cosmetic rules covering 36,028 selectors: `.Adsense` was `display:none` with blocking on
  and `block` with it off, and a control element was visible in both. A userscript reported
  `window.__ychromeParity.world === "main"` through `/eval`.
- **Phase D**: 300 of 300 pages opened in 133 seconds; never more than 12 live (the budget); 289 parks
  with 288 parked at the end; peak PSS 438 MB against 4,505 MB allowed; all 300 logical pages still
  accounted for; and `resume` restored the place, reading back `["RESTORE-MARKER", 1234]`. That last
  check matters: the test page's markup says `state-N` and its script scrolls elsewhere on load, so a
  resume that merely reloaded the address would come back with `state-N`, and does exactly that when
  the restore code is broken on purpose.
- **Phase E**: the three example scripts pass on three machines, including a headless one, over the
  real `daemon.sock`, which also proved the socket transport live for the first time.

The content filter is compiled once and then loaded, keyed by `adblock::rules_stamp` over the
ruleset's own bytes, and saved only on a miss (`save` always recompiles: 17.9 seconds here). A
hand-edited `rules.json` therefore gets a new key and a fresh compile instead of stale bytecode. This
happens per profile per store, not per page and not per launch.

### A profile's cookies were not being saved, and the test could not see it

Found on 2026-07-31. A WebKit `WebsiteDataManager` built with base directories still gets a
memory-only cookie store; WebKitGTK saves cookies only when someone calls `set_persistent_storage`.
wry does that for the visible surface and the standalone window (`<profile>/cookies`, in Netscape
text format), but `identity.rs` built its manager by hand and never did. So every engine page started
with no cookies and threw its cookies away on exit, while the profile directory filled with `cache/`,
`storage/` and `mediakeys/` and looked healthy.

The Phase C check passed anyway, because it set a cookie on one page and read it on another in the
same process, where a memory store is shared. A round trip inside one process was never evidence of
saved cookies. With identical steps under two private `HOME`s:

| | `cookies` file after setting one | survives `daemon restart` |
|---|---|---|
| binary before the fix | absent | not applicable |
| binary after | present, Netscape text | yes |

This sat under an investigation of a Cloudflare loop for a reason: a bot-check clearance cookie
(`cf_clearance`) could never be kept, so a site that issues one challenged every navigation and the
loop never ended.

Two limits on what Phase C proves. The visible yggterm window was not driven, so "no
re-authentication" is proven as "the engine reads and writes the very directory `profile_dir` gives
the surface, and a cookie survives across pages", not as a login in the window replayed headlessly.
And the SponsorBlock check did not pass: installed into a private `HOME` and pointed at
`https://www.youtube.com/`, the page loaded but `window.__ysb` was `undefined` after 15 seconds. The
script's `@match https://*.youtube.com/*` matches, so its state is probably created only on watch
pages, which were not tested; and as [Ad blocking](adblock.md#checking-it-is-working) explains, a
global in the script's isolated world is invisible to a page-world `eval` anyway, so the DOM
attribute it publishes is the thing to read. The userscript mechanism itself is proven, including
which world a script runs in; SponsorBlock's own state in the engine remains unproven.

## Known gaps

- `rss_mb` and `cpu_pct_1m` are always `null`, and the per-page memory limit is not implemented, for
  lack of a web-process identifier on this backend.
- SponsorBlock's state in the engine is unproven (above).
- The per-profile `agent_drive` opt-out is not implemented.
- Showing an engine page in a yggterm viewport (Phase F) has not started. It needs DMA-BUF export, GL
  compositing in the shell and full input forwarding (input methods, cursor, momentum scrolling). It is
  deliberately separate; the engine's existence makes it less risky.

## Risks

| Risk | Handling |
|---|---|
| Form state lost when a page is parked and resumed | documented as best effort; tags let scripts work it out again; never claim more than was captured |
| The engine and a visible surface open the same profile at once | WebKit's network process handles shared access to the cookie store per session; verify with a live comparison, and log a warning if two writers are seen |
| Sites flag headless views as bots | the engine presents the same user agent and identity as the visible browser and real input events, and adds no evasion beyond that |
| Machines without a GPU render slowly | software rendering is fine for agent work; record the numbers rather than guess |

## Design decisions

### Backend: WebKitGTK on an engine-owned headless display

These checks, made with `libwpewebkit-2.0-dev` 2.52.5-1 and `libwpe-1.0-dev` 1.16.3-1+b1 installed
fresh, settled the backend:

| Check | Result |
|---|---|
| `pkg-config --modversion wpe-webkit-2.0` | `2.52.5` |
| `pkg-config --modversion wpe-platform-1.0` or `-2.0` | not found (only `wpe-webkit-2.0`, `wpe-1.0` and `wpe-web-process-extension-2.0` exist) |
| `grep -rl 'WPEDisplayHeadless\|wpe_display_headless' /usr/include/` | no matches |
| `nm -D libWPEWebKit-2.0.so.1 \| grep -c wpe_display` | 0 |
| any `libWPEPlatform*.so` | absent |
| compiling `wpe_display_headless_new()` against `wpe-webkit-2.0` | `error: unknown type name 'WPEDisplay'` |
| the view constructor actually shipped | `webkit_web_view_new(WebKitWebViewBackend*)`, the older libwpe API |
| GIR or typelib files for WPE | none |

Neither the pkg-config files (`wpe-platform-*.pc`) nor the GIR data in `/usr/share/gir-1.0` and
`girepository-1.0` exist. `ychrome engine probe` runs the first four checks at run time, so this stays a live fact. The API
that is shipped needs a libwpe backend implementation to produce a `wpe_view_backend`, and Debian
packages exactly one (`libwpebackend-fdo`, not installed here), which needs a Wayland display and EGL.
There is no display-free path through the WPE packages at all, so the planned fallback applies:
WebKitGTK behind the same verbs.

Xvfb was chosen over `cage` or `weston --backend=headless`. It is the same kind of thing (a display
server nobody can see), it was already installed, `webkit2gtk-4.1` is GTK3 and therefore native to
X11 so it needs no extra package, and the engine starts and kills its own instance so nothing leaks
into your session. The Wayland compositors remain available if a Wayland-only behaviour ever matters;
the seam makes that a local change. `engine::substrate` is the single owner of the choice, and
`engine::host` speaks page verbs without naming a backend. When a WPEPlatform build appears,
`probe_wpe` reports it as `available, no driver yet` (JSON `"implemented": false`), and
`select()` continues to pick `webkitgtk-headless` until a driver branch is added in `Engine::start`
and `Substrate::implemented()` is updated to match.

What the fallback costs:

- one display-server process per engine (about 4 MB, one `Xvfb`), where WPEPlatform would need none;
- software rendering (`libEGL warning: DRI3 error` on every run), which is fine for agent work: the
  whole gate takes 1.8 to 2.2 seconds and a 1024x768 snapshot 118 ms;
- a window that must be mapped for WebKit to paint. "Headless" means nobody views the display, not
  that the view is unmapped; a snapshot of an unmapped view is blank, the very kind of false result
  the engine exists to end.

It does not cost trusted input (proof 5) or faithful snapshots (proof 3), the two things the
original risk list feared the fallback might lose.

### Bindings: the generated GObject crates, with no shim and no build script

The open question was generated crates against a `bindgen` shim over the C API, and the WPEPlatform
finding answered it with neither of the two imagined options:

- **Generated crates for WPE** are impossible and pointless: there is no `.gir` file to generate
  from, and the API they would bind does not exist here.
- **A `bindgen` shim over `libwpewebkit-2.0`** would build and be useless: it would bind
  `webkit_web_view_new(WebKitWebViewBackend*)`, which cannot make a headless view without a libwpe
  backend nobody packages. The problem is a missing engine feature, which no amount of binding work
  reaches.
- **The generated crates for the backend actually used**: `webkit2gtk 2.0.2`, `gtk 0.18`,
  `gdk 0.18`, `glib 0.18`, `cairo-rs 0.18` and `javascriptcore-rs 1.1`. These were already in
  `Cargo.lock` as dependencies of `wry 0.55`, so the engine made them direct dependencies at the
  versions already resolved: no new crates downloaded, no version churn, no `build.rs`, no `-sys`
  crate of our own, no bindgen.

The feature changes are `webkit2gtk/v2_40` (for `webkit_web_view_evaluate_javascript`; wry already
enables `v2_38`, so this is one additive step on a shared dependency) and `cairo-rs/png`, plus `libc`
for `_exit` alone (see below).

Raw FFI is needed in exactly one place. `gdk-rs` 0.18 has getters for `GdkEventButton` but no
setters, so creating a pointer event fills `gdk::ffi::GdkEventButton` through a raw pointer
(`engine::host::dispatch_click`). That is about fifteen lines, the same shape as the existing
ad-blocking FFI in the vendored wry, not a binding layer.

### The event loop

WebKitGTK needs a running `GMainContext` on its own thread, and the only loop elsewhere in this
repository is `tao`'s, which is tied to GTK and owns the browser process's main thread. They are never
shared, because they never meet: the engine lives in the daemon process, which has no `tao` loop and
no windows. There it takes one dedicated thread that calls `gtk::init()` and then `gtk::main()`,
taking the global default `GMainContext`. Page objects live in a `thread_local` on that thread and are
never sent anywhere. Callers on other threads post a closure with `glib::idle_add_once` (thread-safe,
and aimed at exactly that context) and wait on an `mpsc` reply.

The closure receives a `Responder` it can fire immediately or move into one of WebKit's callbacks to
fire later. That turns a callback API into verbs a request handler can call synchronously.

The browser process must never host the engine, because `gtk::init` and `tao` would fight over the
same process-wide context, and `DISPLAY`, which the engine sets for its private display, is
process-wide too.

### Two bugs the first run found

1. **Exit code 134 with every proof passing.** The gate printed five passes and then aborted. A
   debugger traced it to `exit`, `__run_exit_handlers`, `g_object_unref`, WebKit, `abort` on the main
   thread: WebKit registers an exit handler that releases its process-wide context, and that needs a
   run loop that is gone once `main` has returned. The engine now ends its own process
   (`engine::exit_now`, which calls `_exit`) after flushing, and every lasting output is a closed file
   well before then. Otherwise a passing gate and a crashing one would both have exited 134, and the
   exit code would have meant nothing.
2. **A display number leaked on every run.** `Child::kill` sends SIGKILL, so `Xvfb` never removed
   `/tmp/.X<n>-lock`, and start-up treats a surviving lock as "taken". Seven runs left seven orphaned
   locks, the display climbing from `:90` to `:96`. The engine now sends SIGTERM, waits up to 2
   seconds, then removes the lock; three runs in a row reuse `:91`.

Neither showed up in code review. Both showed up the moment the code ran.

### How long it took

Phase A took far less than the extra night budgeted, because the bindings came for free. The plan
estimated a night each for Phases B, C and D and half a night for Phase E, four to five overnight
runs in all. Phase F is separate, multi-week work and must not be started as a side effect.

## See also

- [The host daemon and routing](host-daemon.md), which the engine runs inside
- [The password vault](vault.md), behind `/fill` and `/fill-card`
- [Ad blocking](adblock.md), whose ruleset and scripts the engine loads
- [Documentation index](README.md)
