# Token Claude Code Bar

Claude Code and Codex usage limits, live on the MacBook Pro Touch Bar.

![Token Claude Code Bar on the Touch Bar](docs/touchbar.png)

Claude Code tells you how much of your quota is left only when you ask it — you
run `/usage`, read three numbers, and go back to work. TokenBar puts those same
numbers where you already look: below the screen, always on, no keystroke.

## What it shows

One pill per usage window, straight from your accounts. The mark on the left
says which tool it belongs to, and the bar underneath rests in that tool's own
colour — Claude's clay, or Codex's purple-to-blue ramp.

| Mark | Pill | Window |
| --- | --- | --- |
| Claude | `5h` | the rolling session limit |
| Claude | `7d` | the weekly limit across all models |
| Claude | `Fable`, `Opus`, … | per-model weekly limits, when your plan has them |
| Codex | `5h` | the session window, on plans that have one |
| Codex | `7d` | the weekly window |

Each pill carries the percentage used, a bar, and the countdown to that
window's reset. Brand colour holds until 75%, then the bar turns amber, and red
at 90% — a warning that stayed on-brand would not be a warning. When a pill is
too narrow for the full countdown it coarsens (`4h34m` becomes `4h`) rather than
dropping it, so a missing reset time never gets mistaken for missing data.

Windows are discovered from the response, so a limit that Anthropic adds later
appears on its own without a code change.

## Requirements

- A Mac with a **physical Touch Bar** — MacBook Pro 2016–2020, including the
  M1 13" (`MacBookPro17,1`). `install.sh` warns when it cannot find
  `TouchBarServer`.
- **Xcode Command Line Tools** (`xcode-select --install`). Full Xcode is not
  needed.
- Claude Code signed in with a **Claude.ai subscription**. The usage endpoint is
  OAuth-only, so API-key setups have nothing to report.
- Codex is optional, and signed in with `codex login`. Its pills say `no data`
  when it is not.

Built and verified on macOS 26.6.1 (Tahoe), Swift 6.3.

## Install

```sh
git clone https://github.com/danglebz/token-claude-code-bar.git
cd token-claude-code-bar
./scripts/setup-signing.sh   # one-time — see "Signing" below
./install.sh
```

That builds the app into `~/Applications` (as `TokenBar.app` — the short form is
what the bundle, the login agent, and the command-line flags use), registers a
login agent so it comes back after a restart, and installs a statusline fallback
(see [Fallbacks](#fallbacks)). It backs up `~/.claude/settings.json` to
`settings.json.bak-tokenbar` before touching it, and is safe to re-run after any
change.

On first refresh macOS asks for keychain access to read Claude Code's OAuth
token — choose **Always Allow**.

```sh
./uninstall.sh     # removes the app, agent, and shim; restores the old statusline
pkill -x TokenBar  # just stop it for now
```

### Signing

`scripts/setup-signing.sh` creates a self-signed code-signing certificate. No
Apple Developer account is involved, and it only has to run once.

It matters because the fallback is ad-hoc signing, which derives the app's
identity from a hash of the binary. Every rebuild then reads as a different app,
and macOS asks for your login password all over again. Signing with a
certificate pins the designated requirement to the certificate instead:

```
identifier "com.dabz.tokenbar" and certificate leaf = H"…"
```

That is identical across rebuilds, so a single Always Allow keeps working.

## Controls

Left to right: the usage pills, then the system controls TokenBar displaced.

| Control | Action |
| --- | --- |
| usage pill | tap to refresh now |
| `☀-` `☀+` | display brightness |
| `⌨-` `⌨+` | keyboard backlight |
| `🔈-` `🔈+` `🔇` | volume and mute |
| `››` | hand the bar back to the front app for 10 seconds, then it returns on its own |

`››` is the only way to reach an app's own Touch Bar controls, and the timeout
is the only way back — nothing can summon TokenBar on demand, because the
Control Strip button that would do it is what macOS 26 no longer allows.

## How it works

### Where the numbers come from

**Claude** — `GET https://api.anthropic.com/api/oauth/usage`, the endpoint behind
Claude Code's own `/usage` screen, authenticated with the OAuth token from the
`Claude Code-credentials` keychain item and polled once a minute. A failed
request backs off — doubling to a 15-minute ceiling, or waiting out
`Retry-After` when the server sends one — so a rate limit or a dead token is not
hammered.

Its response carries a self-describing `limits` array, which is what the Claude
pills render — so a window Anthropic adds later shows up without a code change:

```json
{ "kind": "weekly_scoped", "percent": 24,
  "resets_at": "2026-08-21T02:00:00+00:00",
  "scope": { "model": { "display_name": "Fable" } } }
```

**Codex** — `GET https://chatgpt.com/backend-api/wham/usage`, the endpoint the
Codex CLI polls for itself, authenticated with the OAuth token Codex already
stored in `~/.codex/auth.json` and the `ChatGPT-Account-Id` header. Same cadence
and backoff as Claude. The response names the account and plan, so the pills can
never quietly report someone else's quota.

Reading the session logs was the first approach and remains the fallback: every
Codex turn writes a `token_count` event carrying the same `rate_limits`, under
`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`. Only the tail is read, and the
day directories are descended by number rather than walked. It is a fallback
rather than the source because those numbers freeze the moment you stop using
Codex — the log says 19% for two days while the live figure climbs to 90%.

The logs carry no account id, so when one is used the recorded `plan_type` is
checked against the signed-in plan and a mismatch is discarded — a log left
behind by a previous login is otherwise indistinguishable from a current one.

Codex holds one account per home directory. `CODEX_HOME` is how you point it at
a second one, and TokenBar honours the same variable — though a login agent does
not inherit your shell, so in practice it reads `~/.codex`.

### Fallbacks

If the keychain prompt is denied or the token has expired, TokenBar falls back to
a snapshot of the `rate_limits` payload that Claude Code hands its `statusLine`
command, and then to the last good API response cached on disk. That is what
`hooks/tokenbar-statusline.sh` is for: it records the payload and then chains to
whatever statusline you already had, so your prompt renders exactly as before.

A pill dims once its data is over 20 minutes old rather than presenting stale
numbers as current.

### Privacy

Each provider's token goes to that provider and nowhere else: Claude's is read
from the keychain and sent to Anthropic, Codex's is read from `~/.codex/auth.json`
and sent to OpenAI. Neither is written to disk or logged. The only files
TokenBar creates are usage percentages under `~/.cache/tokenbar/`.

## Why it owns the whole Touch Bar

The obvious design is a small item in the Control Strip beside the system
buttons, the way Pock and MTMR did it. **That no longer works on macOS 26.** The
private entry point still exists and still returns cleanly, but the item never
appears, and the system disagrees that it was ever registered:

```c
DFRElementSetControlStripPresenceForIdentifier(id, true);
DFRElementGetControlStripPresenceForIdentifier(id);  // false
```

Verified false in both the `fullControlStrip` and `app` presentation modes, so
it is not a Touch Bar settings problem. Presenting a system modal with
`placement: 0` is equally dead — it leaves the system buttons untouched.

What still works is `placement: 1`, a full-width takeover. That is the only
placement macOS 26 grants a third-party app, so TokenBar takes the bar and puts
back the controls it displaced:

| Control | Implemented with | Needs permission |
| --- | --- | --- |
| Volume, mute | CoreAudio `kAudioDevicePropertyVolumeScalar` on the default output device | no |
| Display brightness | synthesised `NX_KEYTYPE_BRIGHTNESS_UP/DOWN` media key | **Accessibility** |
| Keyboard backlight | synthesised `NX_KEYTYPE_ILLUMINATION_UP/DOWN` media key | **Accessibility** |

Brightness goes through the media keys because neither direct API works on
Apple Silicon: `DisplayServicesGetBrightness` returns error 1000 for the
built-in display, and `CoreDisplay_Display_SetUserBrightness` accepts a value
and changes nothing. Synthesising the key is what is left, and it inherits the
system's brightness curve and on-screen HUD for free — at the cost of an
Accessibility grant, since posting into another app's event stream is exactly
what that permission gates. The first tap prompts for it, once per run.

There is no Escape key on the bar, because the 2020 models this was built on
have a hardware one. The 2016–2019 Touch Bar models do not, and on those it is
worth adding back: one entry in `defaultItemIdentifiers` and a `Keyboard` call
posting virtual key 53.

Front apps re-present their own Touch Bar when they activate, so TokenBar
re-asserts on every `didActivateApplication` and again on a 4-second timer.

The three private AppKit selectors are declared in [`Sources/Private.h`](Sources/Private.h)
so Swift can dispatch them normally. The DFRFoundation and DisplayServices
symbols are resolved with `dlsym` at launch, so a macOS release that drops them
degrades instead of crashing.

## Development

```sh
./build.sh                 # Command Line Tools only, no Xcode project
BIN=./build/TokenBar.app/Contents/MacOS/TokenBar
$BIN --dump                # what the strip would show, with data age
$BIN --probe-usage         # just the API call, parsed
$BIN --probe-usage --raw   # the raw response — how to find a newly added window
$BIN --probe-codex         # the Codex API call, parsed
$BIN --probe-codex --raw   # its raw response
$BIN --probe-controls      # which system controls work, and what is blocking them
```

`--probe-controls` is the quickest way to tell a bug from a missing permission:
volume needs no grant, so volume working while brightness does not means
Accessibility is off, not that the code is broken.

Both marks are the original SVG paths, parsed at launch by a small
[path reader](Sources/ClaudeLogo.swift) and filled as `NSBezierPath`s, so they
stay sharp at any size. It covers the subset those two logos use — moves, lines,
horizontal and vertical lines, cubic and quadratic curves, close — in absolute
and relative forms, with implicit repeats. Codex's gradient is reproduced with
`NSGradient`, vertically on the mark and horizontally on the bar, where three
points of height leave no room for the original direction to show.

## Troubleshooting

**Pills say `no data`** — run `$BIN --dump`; it prints the underlying error.
A `keychain item unavailable` message means the access prompt was denied: clear
it with `Keychain Access → Claude Code-credentials → Access Control`, or just
re-run `./install.sh` and choose Always Allow.

**The keychain prompt keeps coming back** — you are on an ad-hoc signed build.
Run `./scripts/setup-signing.sh`, then `./install.sh`, and answer Always Allow
once more. Confirm it took with `codesign -dv ~/Applications/TokenBar.app`:
the Authority line should read `TokenBar Self-Signed`, not `Signature=adhoc`.

**Nothing on the Touch Bar** — check the app is running (`pgrep -x TokenBar`) and
that `TouchBarServer` is too. An app that presents its own Touch Bar can hold it
for up to 4 seconds before TokenBar re-asserts.

**Brightness or keyboard backlight does nothing** — run
`$BIN --probe-controls`. If it reports Accessibility as `NO`, switch TokenBar on
in System Settings → Privacy & Security → Accessibility, then restart the app
with `pkill -x TokenBar`. Volume never needs the grant, so volume working while
brightness does not is the signature of exactly this.

## License

MIT — see [LICENSE](LICENSE).
