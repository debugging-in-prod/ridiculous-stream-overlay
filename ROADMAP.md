# Roadmap

Open work, parked decisions and standing rules only. Milestones are in
priority order; each one should be done before the next starts, unless Kevin
decides otherwise. Finished work lives in git history and the merged PRs: when
a PR finishes an item here, remove the item. Checked against `main` @ 5eb1f90.

## 1. Decisions

- **Engine and language: stay on our Godot 4.6 GDScript fork.** We won't bring
  in the upstream Godot 4.7 C# version
  (`iRadEntertainment/ridiculous-stream-overlay`). Upstream is a reference
  only. Port individual ideas or fixes from it as GDScript where they help.
- **User-uploaded content stays on the user's PC.** Sounds and videos that
  streamers add are stored and played locally. Nothing is uploaded or hosted,
  so there is no hosting cost and no content moderation on our side.
- **Automatic ffmpeg conversion (mp4 → `.ogv`) is low priority** and comes late
  in M5. Whether to bundle ffmpeg is **still undecided** (licensing and
  download size).
- Goals are one-and-done: no re-arming after an unlock; nivek starts the next
  goal under a new id. Chaos mode has no sound of its own and no frame-rate
  guard.

## 2. Current state

- `main` runs on Godot 4.6 with GDScript only. A stock (non-.NET) Godot works.
- Windows click-through is a GDExtension in `addons/rs_clickthrough`. It loads
  on the Windows 10 test laptop and a headless run there is clean.
- Linux/Wayland overlay behaviour needs the patched engine (`godot-patches/`).
  On a stock Godot it falls back to an ordinary window. On the patched Wayland
  engine the main window can't be unmapped before Start from a script (it
  stays mapped, draws nothing, takes no input); unmapping it needs an engine
  change.
- Startup, config window and overlay behaviour: see CLAUDE.md (startup rule,
  five-tab fixed-size config window, "Save & Start Overlay").
- The OBS module (`NoOBSWS`) and the first-run welcome flow are disabled in
  code (`RSMain.start_everything`, `RSMain.welcome_panel_check`). Exception:
  the opt-in Turn Stream Off Power-up uses `NoOBSWS` only to send
  `StopStream`. Not yet tried against a real OBS; the smoke test uses a fake
  OBS v5 server.
- Twitch Extension and nivek backend (tracked outside this repo): a Panel
  extension in `nivek/twitch-extension/`, in draft mode. A test product
  (`test_beans`) is "In Development"; it has not gone through Hosted Test,
  Review or Release. The other catalog products (M4) still have to be created
  in the developer console.
- Many recent config-window and widget changes (tabs, tab gaps, dark theme,
  Interactions toggles, Twitch connect result, Discord field, custom media
  drawer, slots/roulette/goal bar, Effects volume) pass headless checks but
  have not been looked at by eye on a real stream; that is covered by the
  manual checklist in `docs/FEATURES.md`.

Known issues:

- Open GitHub issues kept here: **#48** (stale or missing class cache;
  `RSBoot` repairs it and the upgrade test covers it, see `docs/TESTING.md`),
  **#80** (zero-click setup vs local Twitcher auth: no longer undecided,
  decided in favour of nivek and now near-term work, see "Near-term: replace
  Twitcher with nivek" in section 4) and **#82** (see the issues on GitHub
  for details).
- **Oversized startup window: not confirmed fixed.** The fit helper
  (`RSUtl.fit_and_center_window_to_display()`) runs at boot, but
  `project.godot` still sets a 1920x1080 viewport, so the window is created at
  that size and only shrunk afterwards. Checked on Linux/X11 only. Keep this
  open until the manual checklist passes on the small Windows laptop where
  the problem was reported.
- Transparency, always-on-top and click-through have not passed the manual
  checklist on Windows.
- X11 click-through: the Linux `rs_clickthrough` build is a no-op stub, so it
  is unknown and likely broken.
- Rapier prints warnings on Godot 4.6.3. Not investigated.
- The hardcoded OBS scene/source names in `NoOBSWS` and `RSCustom` are gated
  behind `kevin_channel_extras`, not configurable (see M2).
- A few features are Windows-only (Brave history reward, the floating-menu
  "test" button, which shells out to PowerShell).
- Custom media is stored in `user://custom_media/` and does **not** follow a
  custom data folder set in `settings.ini` (`RSSettings.data_dir`), unlike
  `settings.tres`. Decide whether to move it under `RSSettings.data_dir`
  (needs a migration that moves existing files).
- Custom media: a large video is copied synchronously (the window freezes
  for the copy). On Linux the native file picker needs the XDG desktop
  portal; without it Godot shows its own file dialog (works, looks different).
- `rs_main.tscn` still contains the original author's Twitch application
  credentials. They are not used (credentials come from `RSSettings`), but
  they are exposed in the repo (see section 8).
- Paid-effect delivery gaps (P0.4): a crash after an effect ran but before
  its relay seq was persisted re-delivers that one event; jumpscare purchases
  beyond the queue cap (5) are dropped and only a nivek resend can replay
  them; queued scares live only in memory and are lost on quit or crash.
  `RSSummaryMng._on_cheered` is not deduped and would double count the bits
  of a duplicate relay cheer.
- Signing in with a different Twitch account keeps the saved broadcaster, and
  there is no field to change `broadcaster_id` (edit `settings.tres`).
- Upgrading past #87 (`feat/interactions-toggles`), until Kevin's stable tag
  includes it: new keys with defaults, no migration. An old `settings.tres`
  (even with `kevin_channel_extras = true`) loads the two Power-ups off
  (`mullion_beanz_power_up_enabled`, `jumpscare_enabled`), so Kevin turns
  "A mullion beanz" and Jumpscare on once in the Interactions tab after
  updating, and the `jumpscare_woman` Extension Bits SKU, which was on for
  everyone, is now off until the streamer turns Jumpscare on.

## 3. How it fits together

```
viewer clicks a redeem in the Twitch Extension (panel under the stream)
  -> peanutbudder API (nivek)
  -> websocket (nivek relay, classes/RSNivekRelay.gd)
  -> streamer's overlay: runs the effect locally in a transparent,
     click-through window over the main monitor
```

- Effects run on the streamer's PC. Only trigger events go over the network,
  which keeps hosting cheap.
- Current extension redeems: the generic Bits catalog (`beans` /
  `test_beans`, `grenades`, `jumpscare_woman`), not behind
  `kevin_channel_extras`; each behind its Interactions toggle (Beans and
  Grenades on by default, Jumpscare off). See M4.
- Slots, roulette and group goals: nivek decides and pays/counts, then pushes
  a `slots` / `roulette` / `goal` event through the relay; the overlay only
  shows the result.

## 4. Milestones

### Near-term: replace Twitcher with nivek (Twitch auth and events)

Kevin's call: start soon, ahead of the milestone order. This is the M3 work
that removes the need for users to bring their own Twitch client ID/secret.

- Goal: rotate Twitcher (`addons/twitcher`, `classes/RSTwitcher.gd`) out of
  the overlay entirely. nivek does the Twitch API auth and delivers the
  overlay's Twitch events over the relay.
- Why: Twitcher runs Twitch's Authorization Code flow on the desktop, which
  needs a `client_id` and `client_secret`, so everyone who downloads the
  overlay has to supply both. That is a bad first-run experience. Kevin
  doesn't love the swap but thinks it is necessary.
- Prior design: GitHub issue
  [#80](https://github.com/debugging-in-prod/ridiculous-stream-overlay/issues/80)
  ("Design: Zero-click setup vs local Twitcher auth tradeoff"). Decided in
  favour of its first alternative, server-side token exchange via nivek,
  since nivek already holds the Twitch app credentials on the server.
- This is not the old chat-through-nivek design: its dead relay command code
  was removed in 18ebabc ("Remove dead relay command code (old
  chat-through-nivek design)") and is not to be restored.
- Deferred concern: overlay traffic plus peanutbudderbot command traffic
  could be heavy on nivek. Kevin will deal with load when we get there.
- Requirement: an existing `settings.tres` loads with every other setting
  unchanged and passes `tests/run_upgrade.sh` plus a new upgrade fixture;
  renamed keys go in `RSSettings.LEGACY_RENAMED_KEYS`; credential values are
  never printed or logged.
- Open questions: the relay event shape and ordering for each Twitch event
  and for chat, and which events (if any) stay local; how the streamer signs
  in through nivek (browser consent stays with the streamer); what replaces
  "Connect with Twitcher" in the config window; what `RS.cheer_source()`
  falls back to without a relay token.
- Open question for Kevin (his call): after the switch, are the saved client
  ID and secret, `broadcaster_id` and the Twitcher OAuth files kept, ignored
  or deleted?

### M1: Stable everywhere

Goal: the overlay runs reliably on Linux and Windows, with full click-through
over a transparent scene.

Done when:
- Every effect runs on both OSes without errors, crashes or hangs (smoke test).
- The manual checklist passes on both OSes: transparent, on top,
  click-through, window fit.
- The window fits the screen at boot on the Windows laptop, confirmed by eye.

Remaining work items:
- Run the smoke test, laser stress test and isolation check on the Windows
  laptop, and do the manual checklist there, including window fit. If the
  window still overflows, fix the boot size itself (for example a smaller
  default viewport, or sizing before the window is shown) rather than relying
  only on shrinking after creation.
- Run `tests/verify_isolation.sh <godot>` once on a Linux machine other than
  co1n.
- Look into the Rapier warnings on 4.6.3.

### M1.5: Consistency cleanup (small, before M2)

Goal: remove leftovers that make the code harder to change. Each item is a
small, separate PR, covered by the smoke test, with no behaviour change unless
stated.

Candidates (pick what is cheap; skip anything that grows):
- Commented-out code left on purpose until its feature is decided
  (re-enabled, replaced or dropped): the disabled welcome flow
  (`instances/welcome/*`, `instances/settings/pnl_twitch_auth_irc.gd`, the
  `RSMain.welcome_panel_check` show path), the OBS panel (`pnl_obs_ws.gd`),
  the wheel of random's raid call, `param_inspector.gd`'s shard
  sub-inspector, the `!tts_*` locale map next to `RSCustom.tts()`. `lib/` is
  third-party code; leave it.
- Reward titles such as `Granades!` must match the Twitch reward, so leave
  those unless the reward is renamed too.

### M2: Streamer basics

Goal: give new users a reason to install it. Raid, follow and chat
notifications work out of the box.

Done when:
- A fresh install shows raid, follow and chat notifications with no
  per-event configuration.
- Each notification is covered by the smoke test and the feature checklist.

Remaining work items:
- Decide whether the chat panel (`instances/pnl_chat.gd`) should be visible by
  default, and check how it looks on a real stream.
- Check the banners on a real stream (font size, colours, stacking). The smoke
  test checks nodes only.
- Make the hardcoded OBS scene/source names configurable (scene/source
  fields; they are gated behind `kevin_channel_extras` now) before the OBS
  module is re-enabled for other streamers.

### M3: Near-zero setup

Goal: the only required setup is the first Twitch sign-in (through nivek once
Twitcher is replaced) and the peanutbudder token for the extension.

Done when:
- A new user gets to a working overlay with just those two steps.
- Everything else has a working default or is optional.

Work items:
- New config menus and changed first-run flows are allowed; the current flows
  can change. The disabled welcome flow can be dropped or replaced (its last
  unique job, entering Twitch app credentials, is in the config window now).
- Remove the need for users to bring their own Twitch client ID/secret: being
  done by "Near-term: replace Twitcher with nivek" at the top of this
  section.
- Self-check (`tests/self_check.*`): add an opt-in authenticated relay check
  (hello with the device token) and a real Twitch token validation.
  `tests/self_check.ps1` has not been run on PowerShell yet.
- Later: an MCP server or small API on the peanutbudder side to create the
  device token, list redeems and trigger a test effect (also useful for test
  automation).
- Limits: the streamer does the first Twitch sign-in and any consent screen
  in a browser. The device token lives in an env var or the OS keychain,
  never in a repo file or an agent chat.

### M4: Premium interactions (monetization)

Goal: viewers pay Bits through the Twitch Extension for interactions.

Done when:
- Bits products exist for the premium interactions, at about 30-50 Bits each
  (roughly $0.30-$0.50).
- The extension has passed Twitch review and been released.
- A paid interaction runs exactly once per purchase (no double execution).

Notes:
- Twitch splits Bits revenue 80% to the broadcaster and 20% to the extension
  developer. Twitch sets the split.
- The overlay's catalog is `RSCustom.GENERIC_EXTENSION_SKUS`:

  | SKU | Effect | Banner label | Suggested Bits |
  |---|---|---|---|
  | `beans` | 69 fake beans | `beans` | 30 |
  | `test_beans` | same as `beans` (existing "In Development" product) | `beans` | 30 |
  | `grenades` | 5 grenades (live total capped at 69) | `grenades` | 40 |
  | `jumpscare_woman` | scary face + scream via the paid jumpscare queue | `a jumpscare` | 50 |

  Left out on purpose: snow (names another channel, ignores re-triggers),
  nuke (10 s busy lockout), zero-G and laser (a re-trigger cuts the running
  one short).

Work items:
- Create `beans`, `grenades` and `jumpscare_woman` as Bits products in the
  Twitch developer console at those prices (Kevin's call), and decide whether
  `test_beans` is retired before Release.
- Take the extension through Hosted Test, Review and Release.
- Complete the pre-launch items in section 8.
- Paid effects run exactly once: close or accept the gaps listed under Known
  issues (P0.4).
- Viewer credit (`RSThanks`), later: credit slots spins and channel-point
  redemptions; art-direct the pop (particles).
- Slots follow-ups: an optional slots sound toggle/volume, other jackpot
  tiers (e.g. a bigger effect for 7-7-7), a settings/dashboard page for the
  slots options (bet, payout, unit name live in nivek), and an optional
  channel-point reward that buys currency.
- Chaos mode: not yet measured on Windows or a real GPU
  (`tests/run_chaos_bench.sh`, `--chaos-capture`).

### M5: Copyright-safe content

Goal: built-in interactions contain no copyrighted material. Users add their
own sounds and visual effects.

Done when:
- Every built-in asset is original or licensed for redistribution.
- Users can add their own sounds and videos, and they play in effects.
- Users agree not to breach copyright when adding content (as Tangia does).

Formats (Godot 4.6): video is Ogg Theora (`.ogv`) only; audio is WAV, Ogg
Vorbis and MP3. Users convert other video themselves, for example
`ffmpeg -i input.mp4 -q:v 6 -q:a 6 -g:v 64 output.ogv`.

Work items, in order:
1. Replace copyrighted built-in assets. The audit is in
   [`docs/ASSET_AUDIT.md`](docs/ASSET_AUDIT.md); replacement waits for Kevin
   (section 8). Replace first, all used by live effects: the fart sounds
   (tagged `copyright=Epidemic Sound`), the Cheer! cheerleader cut-outs, the
   paid jumpscare image and scream, the Beer Nye clip, and the freesound.org
   can / notification sounds with no recorded licence. Unused `local_res/`
   files and reward icons can go without code changes; two licence notices
   (Bootstrap Icons, JetBrains Mono) are missing.
2. Custom media follow-ups: maybe a per-item trigger field or chat command
   (needs a decision on viewer spam); the data-folder and synchronous-copy
   issues under Known issues.
3. Late, low priority: automatic mp4 → `.ogv` conversion with ffmpeg. Decide
   on bundling first (section 8).

## 5. Testing and quality

- Feature inventory and manual by-eye checklist: `docs/FEATURES.md`.
- Headless smoke test, laser stress test and upgrade test:
  `docs/TESTING.md`. Run them on Linux and the Windows test laptop.
- Failures are filed as GitHub issues in this repo with an OS label.
- One fix branch and one PR per issue.

## 6. Stable releases

- Kevin streams from a stable tag.
- `main` can move ahead of the tag.
- To stream, go back to the stable tag.
- Move the tag only after a release passes the checklist on both OSes.

## 7. Next five steps

1. Start replacing Twitcher with nivek for Twitch auth and events (Near-term,
   section 4; issue #80).
2. M1: run the tests and the manual checklist on the Windows laptop,
   including window fit at boot; look into the Rapier warnings on 4.6.3.
3. M2: decide the chat panel default; make the OBS scene/source names
   configurable.
4. M4: create the Bits products in the developer console and start Hosted
   Test.
5. M5: replace the flagged built-in assets once Kevin decides (section 8).

## 8. Needs Kevin's decision

- Pre-launch: rotate the Twitch client credentials exposed in `rs_main.tscn`
  before monetization, and remove them from the scene.
- Twitch Extension review and Bits requirements: still to research.
- Whether to bundle ffmpeg (only needed once automatic conversion is built).
- M5 asset replacement: which built-in assets flagged in
  [`docs/ASSET_AUDIT.md`](docs/ASSET_AUDIT.md) to replace, keep (with a licence
  found) or drop, and where replacements come from.
- **Headless CLI control (parked, needs Kevin's go-ahead).** Not started.
  Idea: the live overlay listens on a local socket or port, so terminal
  commands can trigger effects, change settings and query state. Kevin's
  requirements: (a) it applies uniformly across the whole system, overlay and
  nivek alike; (b) it preserves connection reliability, so it never drops
  mid-stream. Kevin isn't sure about opening it up yet. Current state: no CLI
  exists; the test scripts fire effects only in headless runs, and nivek
  reaches the overlay only through Twitch events, the Extension and chat
  commands. Open questions: localhost-only binding and auth, how it relates
  to the nivek relay, and a command set shared with the chat commands.
- **ESPN football tracker — scoreboard overlay element polling ESPN API for
  live scores (parked behind the Twitcher-to-nivek swap, section 4; needs
  Kevin's go-ahead).** Not started. Idea: a scoreboard element in the overlay
  shows live scores for one college football team picked by the streamer or
  mods (e.g. Alabama); nivek polls ESPN's public scoreboard JSON (example:
  `https://site.api.espn.com/apis/site/v2/sports/football/college-football/scoreboard?week=9&seasontype=2`),
  and the overlay also plays effects on key events like a touchdown,
  including something silly. Kevin's requirements: (a) selective team following;
  (b) live updates from ESPN; (c) overlay effects for key events; (d) the
  streamer and mods control which team is followed. Novel feature: Kevin
  knows of no other Twitch bot or overlay with football integration. Open
  questions: the ESPN endpoint is unofficial, with no documented terms or
  rate limits; the poll interval; how to detect touchdowns (score deltas or
  play data); how it reaches the overlay (likely a new relay kind); and the
  chat command shape for setting the team.
- **Opt-in diagnostics upload (parked, needs Kevin's go-ahead).** Not
  started. Idea: a "Share diagnostics" toggle in the overlay settings,
  **default off**, that uploads error logs to a server endpoint
  (peanutbudderbot.com or similar), so Kevin can pull logs from streamers who
  opted in instead of asking non-technical users to find and send log files.
  Privacy requirements: (a) explicit opt-in consent through the default-off
  toggle; nothing is sent while it is off; (b) a one-sentence explanation in
  the UI, next to the toggle, of what is sent; (c) channel names, usernames
  and tokens/secrets (device token, Twitch client secret and OAuth tokens,
  OBS password) are sanitized out before upload; (d) a manual "Send
  diagnostics" button as the alternative, for a deliberate one-off report
  after a crash or error. This is separate from the decision that user-added
  content stays local (section 1): only sanitized logs are sent, never
  sounds, videos or `settings.tres`. Current state: no upload path exists;
  logs stay in the user data dir. Open questions: the endpoint, its auth and
  retention; which log files and how much of them; how the toggle and button
  fit in the config window's Advanced tab without resizing it once shown
  (CLAUDE.md startup rule; the tab has room below Toggle Debug View); whether
  the toggle uploads only after Start (`_start_sources`, as it opens a
  connection) or the button may also send from config mode; and the settings
  key (a new key with a default that is never written, so old
  `settings.tres` files load unchanged).
