# Roadmap

Milestones are in priority order. Each one should be done before the next
starts, unless Kevin decides otherwise. Checked against `main` @ e069f57.

## 1. Decisions

- **Engine and language: stay on our Godot 4.6 GDScript fork.** We won't bring
  in the upstream Godot 4.7 C# version
  (`iRadEntertainment/ridiculous-stream-overlay`). Upstream is a reference
  only. Port individual ideas or fixes from it as GDScript where they help.
- **User-uploaded content stays on the user's PC.** Sounds and videos that
  streamers add are stored and played locally. Nothing is uploaded or hosted,
  so there is no hosting cost and no content moderation on our side.
- **Automatic ffmpeg conversion (mp4 → `.ogv`) is low priority** and comes late
  in M5, after the local upload/import flow works with formats Godot already
  plays. Whether to bundle ffmpeg is **still undecided** (licensing and
  download size).

## 2. Current state

- `main` runs on Godot 4.6 with GDScript only. A stock (non-.NET) Godot works.
- Windows click-through is a GDExtension in `addons/rs_clickthrough`. It loads
  on the Windows 10 test laptop, and a headless run there is clean.
  Transparency and click-through have not been checked visually yet; that check
  is manual.
- Linux/Wayland overlay behaviour needs the patched engine (`godot-patches/`).
  On a stock Godot it falls back to an ordinary window.
- The app boots into config mode (only the native config window on screen). "Save & Start Overlay" switches to the transparent overlay.
- Startup rule (`fix/startup-config-only`, approved by Kevin; replaces the
  earlier drop gate from the PR #50 hold review): on launch the scene tree
  loads and only the config window is visible, but nothing that receives
  events or opens a connection is started (nivek relay, Twitch EventSub/chat,
  event consumers). "Connect with Twitch" only signs in. The config window's
  primary button "Save & Start Overlay" saves, closes the config and starts
  them once (`RSMain._start_sources`); the relay then replays what nivek
  stored after the cursor, so paid events from before Start play once, after
  it. Nothing is gated once started. X on that first window quits. Reopened
  mid-stream the overlay keeps running; the button reads "Save & Return" and
  X returns to the overlay without saving.
  The main window is kept off screen until Start
  (`fix/main-window-hidden-before-start`): minimized on Windows/X11; on the
  patched Wayland engine the layer surface can't be hidden from a script, so
  it stays mapped but draws nothing and takes no input. Unmapping it there
  needs an engine change (not done). Not yet checked by eye on Wayland or
  Windows.
  Band under the config window's title bar: Kevin's crop (Wayland) showed a
  fully see-through ~12-14 px strip between the title bar and the panel, not
  there at 44d70fa (last known good). It was already there before PR #51
  (flat-top panel style) and PR #52 (opaque flags, panel-coloured backing)
  did not remove it, so it is outside the pixels Godot draws. Cause (most
  likely; inferred, not confirmed on Wayland): since e4add4d / bf412cc the
  config window was resized by script while already shown (per-row `size.y`
  estimates in `start()`, then the late height fit two frames later); at
  44d70fa the shown window was never resized. `fix/config-strip-regression`
  creates the config window hidden, sizes it to its content
  (`RSWinConfig.fit_to_content`) and shows it once at that size; it also drops
  #51's flat-top override and #52's backing, so the band draws as at 44d70fa.
  Smoke checks `config_shown_once` (never resized while shown, no exceptions)
  and `config_top_edge`. Not yet confirmed by eye on Wayland or Windows.
  Twitch connect result (`feat/config-twitch-in-button`, Kevin's call,
  replaces PR #54's under-button note): the result is the Connect button's
  own text, "Connected!" in green or "Connect failed: <reason>" in red, whose
  font colour fades into the button's normal font colour over about 3 s; then
  the button reads "Reconnect with Twitcher" (or "Connect with Twitcher" after
  a failure with no saved sign-in). PR #54's note grew the shown config
  window by its line (~31 px) and shrank it back, a resize of the shown window,
  which is what the see-through strip came with; that note and all its
  grow/shrink logic are gone. The config window now never resizes after it is
  shown, with no exceptions, and the button has a fixed minimum width with
  clipped/ellipsized text, so nothing moves. `tests/run_capture.sh` states
  `fresh` / `saved` / `connected` / `error` / `settled` (also with
  `CAPTURE_DRIVER=wayland`; `connected` / `error` held mid-fade) check that
  the window and the button rect equal the fresh ones in what Godot renders;
  with `CAPTURE_HOLD=<s>` a compositor screenshot can show the real frame.
  Still needs a look by eye on Kevin's Wayland/libdecor setup and on Windows.
  Tabbed config window (`feat/win-config-tabs`): the ~27-row single page
  (about 1094 px tall at runtime) is now five tabs above the pinned "Save &
  Start Overlay" / "Save & Return" button, fitted to 728 x 573 at runtime
  (height 573 because the tallest tab with every drawer collapsed needs it;
  `RSWinConfig.CONFIG_WINDOW_HEIGHT` 560 is the minimum target, decided
  before the window is shown; width
  fitted before show so the five titles fit with 8 px gaps, `TAB_GAP`; the
  600 in the scene is only a floor, the old notes' 600 x 560 was never the
  runtime width): Start
  (Twitch app credentials & channel drawer, Connect, device token, chat /
  names / alerts toggles, Effects volume), Widgets & Banners (slots, roulette,
  thanks banner, goal bar, goal unlock), Media & Chat (Discord invite, custom
  sounds & videos drawer), Interactions (Turn Stream Off Power-up, Kevin
  channel extras; split into sections by `feat/interactions-toggles`, below) and
  Advanced (OBS WebSocket v5 drawer, Toggle Debug View; kept short so opt-in
  diagnostics can go there later). Each tab is its own scroll area; only an
  open drawer can make a tab scroll, and switching tabs or opening a drawer
  never resizes the window. Hiding the window also cancels the Effects volume
  slider's pending 0.35 s keyboard preview. Smoke `config_tabs`. Still needs a
  look by eye on Wayland and on Windows (the tab bar width depends on the
  theme's font).
  Tab bar margins and height lock (`fix/config-tab-margins`): "Start" sat
  12 px in (theme `tabbar_background` 4 px margin + engine `side_margin` 8)
  while the tabs touched (no `tab_separation`). Now the gap left of the first
  tab, every gap between tabs and the gap right of the last are equal (the
  TabContainer's own copy of the style with no left margin, `side_margin`,
  `tab_separation` and the style's right margin set by
  `RSWinConfig.update_tab_gaps`, following the width; outer gaps at most 2 px
  off the inner ones, exactly `TAB_GAP` 8 px at the fitted width). The height
  is locked once fitted (`lock_height`: `min_size.y == max_size.y ==
  size.y`, `max_size.x` 16384 because Godot 4.6 ignores a `max_size` whose x
  is below `min_size.x`), so the window can be dragged wider but not
  taller (and, since `fix/tab-top-margin`, not narrower than fitted:
  `min_size.x` is the fitted width); RSMain lifts the lock only for its one
  decorations re-fit. The
  Connect with Twitcher tooltip names the channel ("Channel: <login>") once
  one is known. Smoke `config_tab_spacing`, `config_height_lock`,
  `config_twitch_channel_tooltip`. Width and the look of the gaps still need
  a check by eye on Windows and Wayland.
  Tab bar top margin, minimum width and dark restyle (`fix/tab-top-margin`):
  5 px more space above the tab buttons (`tabbar_background`
  `content_margin_top` 4 -> 9), `lock_height` sets `min_size.x` to the
  fitted width (was the scene's 420) so a drag narrower can't clip the tab
  bar, and the config window has its own theme
  (`instances/settings/win_config_theme.tres`: slate panel, inset cards,
  purple active tab and primary button; content margins kept, so only the
  tab bar's +5 px changes the size; `ui/ridiculous_stream_main.theme` and
  the overlay untouched). Measured at runtime on official Godot 4.6.1:
  728 x 573 (height locked at 573, `min_size.x` the fitted 728). Needs a look
  by eye on Windows and Wayland.
  Interactions toggles (`feat/interactions-toggles`): the Interactions tab is
  three sections under `RSConfigHeader` captions. **Power-ups** (each off by
  default, none a Kevin extra): "Turn Stream Off" (unchanged), "A mullion
  beanz" (`mullion_beanz_power_up_enabled`) and Jumpscare
  (`jumpscare_enabled`: the `jumpscare` Power-up and the `jumpscare_woman`
  Extension SKU together), both pulled out of `kevin_channel_extras`.
  **Effects** (each on by default, so upgraded installs keep them): Beans
  (`beans_effect_enabled`: `beans` reward, `beans` / `test_beans` SKUs,
  `!b`), Grenades (`grenades_effect_enabled`: `Granades!` reward, `grenades`
  SKU), Fart (`fart_effect_enabled`: `fart` reward, `!fart`), Cheer
  (`cheer_effect_enabled`: the Cheer! reward). **Channel Extras**: Kevin
  channel extras, otherwise unchanged. Rewards, Power-ups and SKUs are gated
  through their `RSEffects` entry gate, `!b` / `!fart` at call time
  (`RSCustom.chat_beans` / `chat_fart`). New keys with defaults, no
  migration and no new upgrade fixture: an old `settings.tres` (even with
  `kevin_channel_extras = true`) loads the two Power-ups off, so Kevin turns
  "A mullion beanz" and Jumpscare on once after updating, and the
  `jumpscare_woman` SKU, which was on for everyone, is now off until the
  streamer turns Jumpscare on. The toggles sit in two-column grids so the tab
  fits the fixed 728 x 573 window with no scrolling (estimated from the rows,
  not measured: no Godot run here). Theme review notes: `RSConfigHeader` is
  used for the captions; the disabled button, tab and primary button styles
  are solid colours pre-blended over their surface (no alpha). Smoke
  `config_interactions_sections`, `settings_interactions_defaults`,
  `interactions_toggle_*` (six); upgrade `interactions_toggles_default`,
  `interactions_toggles_saved`. Not run yet; needs a look by eye.
- The OBS module (`NoOBSWS`) and the first-run welcome flow are disabled in
  code (`RSMain.start_everything`, `RSMain.welcome_panel_check`). Exception:
  Turn Stream Off (opt-in `Turn Stream Off` Power-up only, a premium Bits
  effect; no Extension SKU, no Channel Points reward) uses `NoOBSWS` only to
  send `StopStream`, connecting after Start and only while its toggle is on
  (`NoOBSWS.sync_turn_stream_off_connection`). The feature was renamed in PR
  #66; the Power-up toggle's pre-rename settings key is migrated on load
  (`RSSettings.LEGACY_RENAMED_KEYS`, upgrade case `upgrade_turn_stream_off`).
  The `Shut down stream` Channel Points reward toggle was removed; its key
  `shut_down_stream_reward_enabled` is retired (ignored on load, dropped on
  the next save; `RETIRED_KEYS` in `tests/upgrade_check.gd`, smoke
  `settings_retired_shut_down_stream_reward`). Not yet tried against a real OBS; the smoke test
  uses a fake OBS v5 server.
- Twitch Extension and nivek backend (tracked outside this repo): a Panel
  extension in `nivek/twitch-extension/`, in draft mode. The core-api endpoint
  `POST /api/overlay/extension` verifies the signed Bits receipt and pushes an
  `extension` event through the overlay relay. A test product (`test_beans`)
  is "In Development". It has not gone through Hosted Test, Review or Release.
  The overlay's public Bits catalog (`beans`, `test_beans`, `grenades`,
  `jumpscare_woman`; M4 Task 1) works with `kevin_channel_extras` off (each
  SKU behind its Interactions toggle; `jumpscare_woman` is off by default); the
  other catalog products still have to be created in the developer console.

Shipped (merged to `main`):

- Laser + beans hang with threaded Rapier physics: laser queries now run in
  `_physics_process` (issue #9, PR #10). Regression test:
  `tests/laser_stress.tscn`.
- Hardcoded Windows ImageMagick path removed from `rs_main.tscn`, and the two
  missing editor add-ons (`editorscriptmanager`, `ridiculous_coding`) dropped
  from the enabled list in `project.godot` (PR #12).
- `window/stretch/scale=1.6` removed from `project.godot`, and
  `RSUtl.fit_and_center_window_to_display()` is called at boot for the main and
  config windows (PR #11). See the window-size issue below: this is not yet
  confirmed as a fix.
- Feature inventory (`docs/FEATURES.md`), manual by-eye checklist, and
  headless smoke test (`tests/smoke_all.tscn`, wrappers `tests/run_smoke.sh` /
  `tests/run_smoke.ps1`, see `docs/TESTING.md`) (PR #13).
- Dead relay-command code removed (PR #14).
- `!d` / `!discord` sfx fixed (issue #15, PR #16).
- Follow, raid and sub banners with sound, capped at 4 on screen with one sfx
  per burst, behind the "Follow / raid / sub alerts" toggle (default on)
  (PR #17).
- Kevin's channel-specific triggers gated by `RSSettings.kevin_channel_extras`
  (default off) and the "Kevin channel extras" checkbox (PR #18).
- `README.md` rewritten for the GDScript fork (this PR).
- Generic `Cheer!` channel-point reward: applause plus five bouncing
  cheerleaders at the bottom, one queued run at most (smoke check
  `reward_cheer`; feat/cheer-interaction).
- Slot machine widget for nivek relay kind `slots` (nivek PR #287 decides and
  pays the spins; the overlay only animates them): a small top-right panel
  with three procedurally drawn reels, deduped by `spin_id`, spins older than
  30 s dropped, queue of one (newest replaces the waiting spin), "Slot machine
  widget" toggle (default on). Smoke checks `slots_*` (feat/slots-overlay).
- Slots juice (feat/slots-juice): widget 1.2x larger (`SLOTS_SCALE_UP`), spin
  sound on every run and a jackpot jingle on a win only (`local_res/slots/`,
  original synthesized files from Kevin; no sound on a loss), and on a win a
  pulsing gold back-light plus CPUParticles2D sparkles (procedural, no assets).
  Later (feat/slots-bigger-quieter, Kevin's request): twice that size
  (`SLOTS_SCALE_UP` 2.4, 480x216 at 1080p) and 60% quieter (spin and win at
  40% amplitude, `SLOTS_SFX_VOLUME_DB` about -8 dB).
  Later (feat/slots-spin-duration, Kevin's request): the reels spin 1 s longer
  (stops 2.0/2.4/2.8 s, reveal 2.85 s; were 1.0/1.4/1.8 and 1.85). spin.ogg is
  unchanged: its whir-only start plays as a 0.9 s lead-in and the full file
  starts at 1.0 s, so the baked clunks still land on the stops. Smoke check
  `slots_spin_duration`.
  Follow-ups: an optional slots sound toggle/volume in settings, other jackpot
  tiers (e.g. a bigger effect for 7-7-7), a settings/dashboard page for the
  slots options (bet, payout, unit name live in nivek), and an optional
  channel-point reward that buys currency.
- Roulette wheel widget for nivek relay kind `roulette` (feat/roulette-wheel;
  nivek picks the pocket and settles the bet, the overlay only animates it):
  `RSRoulette`, a procedurally drawn European single-zero wheel on the right
  edge below the slots corner that lands the server's pocket under the
  pointer, with name, bet, pocket/colour and payout; deduped by `spin_id`,
  spins older than 30 s dropped, queue of one, slots spin/win sounds reused.
  "Roulette wheel widget" toggle (default on; old `settings.tres` load it
  on), in the scene so the config window is sized with it before it is
  shown. Unknown relay kinds are still ignored, so the nivek and overlay PRs
  can merge in either order. Smoke checks `roulette_*`,
  `relay_unknown_kinds`; upgrade check `roulette_widget_default`. Smoke checks
  pass (CI on #63, Linux headless); not yet seen by eye on Windows or Linux.
- "Effects volume" slider (feat/effects-volume, Kevin's request: some
  effects, e.g. the roulette win, are too loud in headphones; notification
  sounds stay at full volume). Two buses in `default_bus_layout.tres`
  (`RSSfx.ensure_buses` also creates them): **Notifications** (chat message,
  chat notification, notifications panel, follow / raid / sub alert, which now
  has its own `sfx/event_alert` player) is never scaled; **Effects** (the old
  runtime "SFX" bus, renamed; everything else incl. Beer Nye's video) follows
  the slider (0..100 %, `RSSettings.effects_volume_percent`, default 100, old
  files load 100). TTS bypasses the buses: its `tts_speak` volume is the
  slider % and it is skipped at 0 %. Per-sound loudness is unchanged. Smoke
  checks `effects_volume_config`, `effects_volume_tts`, `audio_buses`,
  `audio_buses_runtime`; upgrade checks `effects_volume_*` and a second
  `restart` boot. Not yet run (written without running Godot) or heard on
  Windows or Linux.
- Configurable `!discord` link (feat/discord-url): "Discord invite" field in
  the config window, stored as `RSSettings.discord_url` in `settings.tres`.
  Default `https://discord.gg/4YhKaHkcMb` (the link that was hard-coded), so
  existing installs, including a `settings.tres` without the key, keep
  posting the same link; no migration needed. Blank turns `!discord` off (no
  chat reply, no sound) so another streamer can stop advertising Kevin's
  server. The field shares a two-column grid with the device token, whose
  caption used to take a line of its own, so the window is created only about
  one field-minus-label height taller and is never resized for it while
  shown. Overlay-only: nivek holds `!discord` back on the overlay. Smoke checks
  `discord_url_config`, `discord_url_old_settings`, `discord_command`;
  upgrade checks `discord_url_default`, `discord_url_save_preserves`.
  Follow-up: look at the field on Windows and Wayland by eye.

Known issues:

- **Oversized startup window: not confirmed fixed.** The fit helper exists and
  runs at boot, but `project.godot` still sets a 1920x1080 viewport, so the
  window is created at that size and only shrunk afterwards. PR #11 was checked
  on Linux/X11 only. Nobody has confirmed by eye that the boot and config
  windows fit on the small Windows laptop where the problem was reported, or
  that the config UI is readable at 1x. Keep this open until the manual
  checklist passes there.
- Transparency, always-on-top and click-through have not passed the manual
  checklist on Windows.
- X11 click-through: the Linux `rs_clickthrough` build is a no-op stub, so it is
  unknown and likely broken.
- Rapier prints warnings on Godot 4.6.3. Not investigated.
- Some generic-path behaviour is still channel-specific: hardcoded OBS source
  and scene names in `NoOBSWS` and `RSCustom` (only active once the OBS module
  is re-enabled), and ungated chat commands such as `!mika`,
  `!scawy`, `!irad`, `!pandano`, `!toggle_music`.
- A few features are Windows-only (Brave history reward, the floating-menu
  "test" button, which shells out to PowerShell).
- Custom media (M5) is stored in `user://custom_media/`, i.e. Godot's user
  data dir, and does **not** follow a custom data folder set in
  `settings.ini` (`RSSettings.data_dir`), unlike `settings.tres`. Moving the
  data folder leaves the media (and the registry's files) behind in the
  default location; the entries still play from there. Decide whether to move
  it under `RSSettings.data_dir` (needs a migration that moves existing
  files).
- Custom media file picker on Linux: the native dialog needs the XDG desktop
  portal; without it Godot shows its own file dialog (works, looks different).
- `rs_main.tscn` still contains the original author's Twitch application
  credentials. They are not used (credentials come from `RSSettings`), but they
  are exposed in the repo.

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
- Slots and roulette: a chatter's spin is decided and paid in nivek, which
  pushes a `slots` / `roulette` event through the relay; the overlay only
  shows the result.

## 4. Milestones

### M1: Stable everywhere

Goal: the overlay runs reliably on Linux and Windows, with full click-through
over a transparent scene.

Done when:
- Every effect runs on both OSes without errors, crashes or hangs (smoke test).
- The manual checklist passes on both OSes: transparent, on top,
  click-through, window fit.
- The window fits the screen at boot on the Windows laptop, confirmed by eye.

Done so far: laser hang (PR #10), ImageMagick path and missing add-ons
(PR #12), fit helper wired in and 1.6x scale dropped (PR #11), smoke test
(PR #13), README (this PR). The laser stress test now applies the same
relay and Twitch stubs as the smoke test (`tests/test_isolation.gd`), with a
regression check `tests/isolation_check.tscn` (this PR, not yet run).

Remaining work items:
- Run the smoke test, laser stress test and isolation check on the Windows
  laptop.
- Run `isolation_check` and the laser stress test once on a Linux machine
  other than co1n, to confirm the new isolation at runtime
  (`tests/verify_isolation.sh <godot>` runs both plus the smoke test).
- Do the manual checklist on Windows, including window fit. If the window
  still overflows, fix the boot size itself (for example a smaller default
  viewport, or sizing before the window is shown) rather than relying only on
  shrinking after creation.
- Look into the Rapier warnings on 4.6.3.

### M1.5: Consistency cleanup (small, before M2)

Goal: remove the leftovers that make the code harder to change, before adding
features. This is a tidy-up, not a rewrite: each item is a small, separate PR,
covered by the smoke test, with no behaviour change unless stated.

Done so far: removed the unused chat-format helper (`RSPnlChat.format_msg`,
`commands_string_format`) and the commented-out TTS command registrations
(PR #21). `RSCustom.tts()` is still used by `yag_welcome_back`, and
`parse_tts_command` is kept. `config/features` in `project.godot` now says
"GL Compatibility" instead of "Forward Plus", matching the
`gl_compatibility` renderer (PR #22). `RSMousePass.SetClickThrough` is now
`set_click_through` (PR #23). `test/` (manual developer scripts) and `tests/`
(automated, wrapper-isolated) stay separate, and `docs/TESTING.md` lists what
each `test/` file is and what a `--script` run needs to stay offline (this PR).
Post-thanks cleanup (`fix/post-thanks-cleanup`): the config window scrolls
sideways when scaling makes it too wide, the late height fit no longer moves a
window the user dragged (and is clamped on screen on Wayland too),
`load_settings` uses `settings.tmp.tres` only when `settings.tres` is missing
or unreadable, and smoke covers these (`thanks_settings` width fields and
scrollbar, `config_late_fit`, `settings_tmp_fallback_only`).
M1.5 cleanup (`chore/m15-cleanup`):
- Chat limits resolved: the unused `RSSettings.max_messages_in_chat` (100) is
  removed; `RSPnlChat.max_display_messages` (200) is the only cap. Old
  `settings.tres` files that still hold the key load as before (Godot ignores
  the unknown property, the next save drops it, nothing is reset). Proven by
  `upgrade_preserve` (the `upgrade_v1` fixture keeps `max_messages_in_chat =
  42`; `RETIRED_KEYS` in `tests/upgrade_check.gd`, checks `not_quarantined`,
  `retired_key_in_fixture`, `retired_key_gone`, `retired_keys_dropped_*`,
  every other key still compared) and the smoke check
  `settings_retired_max_messages`.
- Dead code removed: the commented-out
  `RSUserMng.load_user_from_file_by_username` and
  `user_filename_tres_from_user`, the commented-out `_process` in
  `instances/alert_overlay.gd` (its nodes no longer exist), and seven editor
  `*.tmp` scene copies under `instances/`.
- Startup banner typo: already fixed in 8dca0b1 (`RIDICULOUS STREAM
  STARTED`); nothing left to change.
- `RSSummaryMng.get_user_current_interactions` returns null when no summary
  is loaded yet (it raised a Nil access for every `sort_by_points` comparison
  when the user list was populated at launch with saved users);
  until a summary exists, `sort_by_points` and `sort_by_messages` sort by
  the saved all-time `global_interactions` (`global_points` /
  `messages_count`, none = 0; higher first by default, ties by username
  ascending in both directions), unchanged once a summary exists. Smoke
  checks `user_list_no_summary`, `user_list_sort_fallback`.
- Left alone on purpose: commented-out code in the disabled welcome flow
  (`instances/welcome/*`, `instances/settings/pnl_twitch_auth_irc.gd`, the
  `RSMain.welcome_panel_check` show path; M2 may re-enable or replace it), the
  OBS panel (`pnl_obs_ws.gd`, OBS module disabled, not removed), the wheel of
  random's raid call, `param_inspector.gd`'s shard sub-inspector, the
  `!tts_*` locale map next to `RSCustom.tts()` (`parse_tts_command` is kept),
  the field notes in `pnl_reward_inspector.gd`, and `lib/` third-party code.
  `instances/settings/win_config.gd`/`.tscn` were not touched (parallel work).

Candidates (pick what is cheap; skip anything that grows):
- Remaining commented-out blocks listed above: remove each once its feature
  is decided (re-enabled, replaced or dropped).
- Reward titles such as `Granades!` must match the Twitch reward, so leave
  those unless the reward is renamed too.

### M2: Streamer basics

Goal: give new users a reason to install it. Raid, follow and chat
notifications work out of the box.

Done when:
- A fresh install shows raid, follow and chat notifications with no
  per-event configuration.
- Each notification is covered by the smoke test and the feature checklist.

Done so far: follow/raid/sub banners (PR #17), chat notification burst (smoke
check `chat_notification`), Kevin-specific triggers gated off by default
(PR #18), `!discord` link configurable in the config window (blank turns it
off; feat/discord-url).
M2 Task 1 (`feat/m2-gate-channel-commands`): the remaining channel-specific
chat commands and the hardcoded OBS names are behind `kevin_channel_extras`
(default off, unchanged for Kevin with it on). Details: docs/FEATURES.md →
Kevin channel extras.
- Chat commands `!c_source`, `!pandano`, `!toggle_music`, `!mika`, `!scawy`,
  `!irad` (`RSCustom.KEVIN_CHAT_COMMANDS`): registered only while the extras
  are on (`RSCustom.sync_kevin_commands`, at connect and when the config
  checkbox changes, so `!help` doesn't list them elsewhere), and refused at
  call time while off (`_kevin_refused`, counter `kevin_extras_refused`).
- The named `!b` presets (`temptic`, `giganzo`, `jake`, `anihan`, `vex`,
  `mrwho`; `KEVIN_BEANS_VARIANTS`), `!snow`'s Manadono line and description,
  and the `dawdle` small-name special case.
- Every action on Kevin's hardcoded OBS scene/source names, however it is
  triggered: `BRB_text` in `Overlay Stream` (cig overlay, suggest-no-ads),
  `Mic/Aux`, `Brave`, `Blur` on `main_desk` (floating-menu OBS buttons and
  `NoOBSWS.start_connection`'s state reads), `Mozilla`, `Panda_no`,
  `do_it_N.mp4`, `Cam-cutout` / `Cam-composite`. Turn Stream Off's
  `StopStream` and `!discord` are not touched.
- Still on for everyone: `!add_me`, `!discord`, `!knock`, `!whostream`, `!d`,
  `!quack`, `!beginning`, `!yippee`, `!fart`, `!twist_it`, `!b [n]`, `!n`,
  `!shake`, `!snow` (the snow), `!laser`, `!nuke`, `!zeroG`, `!g`, the generic
  rewards and the Extension Bits catalog (since `feat/interactions-toggles`
  `!b`, `!fart`, the `beans` / `Granades!` / `fart` / Cheer! rewards and the
  catalog SKUs are behind Interactions toggles, Effects on by default).
- #78 lows: `RSCustomMediaPlayer` drops a video that plays but shows no
  decoded frame within 30 frames (outside headless; `require_video_frame`) as
  failed, like one that never starts; the config window ignores a custom media
  file picked after it was closed.
- Checks: `kevin_chat_commands_gated`, `kevin_extras_generic_commands`,
  `custom_media_no_frame_fallback`, `custom_media_pick_ignored_hidden` (smoke,
  required in `tests/verify_isolation.sh`). Not run on this machine (no Godot
  run here); no settings key added or renamed, so the upgrade fixtures are
  unchanged.
- Open: the hardcoded OBS names are gated, not configurable. Making them
  settings (scene/source fields) is still to do before the OBS module is
  re-enabled for other streamers.

Remaining work items:
- Decide whether the chat panel (`instances/pnl_chat.gd`) should be visible by
  default, and check how it looks on a real stream.
- Check the banners on a real stream (font size, colours, stacking). The smoke
  test checks nodes only.
- Make the hardcoded OBS scene/source names configurable (they are gated
  behind `kevin_channel_extras` now) before the OBS module is re-enabled.

### M3: Near-zero setup

Goal: the only required setup is the first Twitcher auth and the peanutbudder
token for the extension.

Done when:
- A new user gets to a working overlay with just those two steps.
- Everything else has a working default or is optional.

Work items:
- New config menus and changed first-run flows. This is intentional; the
  current flows can change.
- Re-enable or replace the disabled first-run welcome flow. Task 1
  (`feat/twitch-credentials-drawer`, #73): the Twitch client ID/secret, the
  welcome flow's only remaining unique job, are entered in a collapsed
  "Twitch app credentials" drawer in the config window (right above Connect
  with Twitcher, now on the Start tab and also holding the channel; same pattern as the OBS drawer, built before
  `fit_to_content`, no resize when toggled). Secret field masked and never
  filled with the saved secret; a blank field keeps the saved value, "Forget
  saved" is the explicit clear; neither value is logged. Checks:
  `config_twitch_credentials_drawer` (smoke), `twitch_credentials_*`
  (upgrade). Task 2, this branch (`feat/zero-hand-edit-twitch`), removed the last hand
  edits: a blank `redirect_url` means `RSSettings.TWITCH_REDIRECT_URL_DEFAULT`
  (`http://localhost:18297`, the sign-in's OAuthSetting in `rs_main.tscn`;
  shown read-only in the drawer to register on the Twitch app; the blank is
  never written), and a blank `broadcaster_id` / `broadcaster_name` is filled
  from the signed-in account after the first sign-in and saved
  (`RSTwitcher.ensure_broadcaster_id`; also before EventSub subscribes when
  Start connects with it still blank; a saved value is never replaced).
  `RSTwitcher.start_skip_reason` leaves Twitch off with one warning for a
  relay-only install (device token only) or with no broadcaster and no
  connect coming. #73 lows fixed: `apply_credentials` clears the in-memory
  client ID/secret when the saved ones are blank ("Forget saved" works
  without a restart), and a saved client ID change clears the old
  application's saved sign-in before the next sign-in
  (`RSTwitcher.forget_saved_sign_in`). Checks: `twitch_zero_setup`,
  `relay_only_start` (smoke), `twitch_zero_setup_*` (upgrade). Not verified
  here: a real sign-in + Get Users lookup (network), Windows by eye.
  Open: no field to change `broadcaster_id` to another channel (edit
  `settings.tres`); signing in with a different Twitch account keeps the saved
  broadcaster.
  Task 3, this branch (`feat/setup-self-check`): `SETUP.md` (linked from
  README and CLAUDE.md) and the one-command self-check below, plus #74's two
  lows: `RSTwitcher.fetch_signed_in_user` races the Get Users lookup against
  `signed_in_user_timeout_s` (15 s), so a stalled lookup fails the connect with
  "signed in, but could not read your Twitch account" instead of leaving the
  Connect button busy until restart, and a late answer is dropped; a client ID
  saved while the overlay runs no longer wipes the live sign-in under
  EventSub/chat: `RSTwitcher.defer_sign_in_reset` keeps it until the next
  "Reconnect with Twitcher" (or restart, via the marker
  `user://twitch_sign_in_reset.pending`), changing the ID back cancels it, and
  the drawer tooltips say so. Before Start nothing changed (the old sign-in is
  cleared at once). Checks: `twitch_user_lookup_timeout`,
  `twitch_client_id_mid_stream` (smoke), step 11 `self_check` of
  `tests/verify_isolation.sh`. `tests/self_check.ps1` has no automated run and
  was written without PowerShell available.
  #75 lows (M4 Task 1 branch, `feat/generic-bits-skus`): the restart marker
  `user://twitch_sign_in_reset.pending` is written (or removed after a
  cancel) only once `RS.save_settings()` has saved the new client ID OK
  (`RSTwitcher.sync_sign_in_reset_marker`, called from `RSMain.save_settings`;
  `defer_sign_in_reset` is memory-only now), so a failed save can't wipe the
  sign-in at the next launch while `settings.tres` still holds the old ID
  (smoke: `twitch_client_id_mid_stream` step `save_failed_no_marker`).
  `tests/self_check.ps1`: `taskkill.exe` runs with a local `Continue`
  preference inside try/catch, its exit code is checked and `Process.Kill()`
  is the fallback, so a timeout can't throw under `$ErrorActionPreference =
  "Stop"`; a bare `-Godot godot` (or `$env:GODOT`) name is resolved on PATH
  with `Get-Command`. Still not run on PowerShell.
- Remove the need for users to bring their own Twitch client ID/secret where
  the relay can cover it.
- Agent-friendly setup, so Grok Bot, Claude Code, Gemini and other agents can
  set up the overlay and peanutbudder:
  - Done (Task 3): `SETUP.md`, written for agents and people: install Godot
    4.6.1, the Twitcher first auth, where the peanutbudder device token goes,
    running the self-check and the stress/smoke tests, and what "working"
    looks like.
  - Done (Task 3): `tests/self_check.sh` / `tests/self_check.ps1`: plain
    PASS / FAIL / SKIP lines for Godot version, class cache (RSBoot dry run),
    device token presence, Twitch application / broadcaster / saved sign-in,
    and with `--online` / `-Online` relay and Twitch reachability (hosts
    answer; no token sent, so not a real relay login or Twitch connection).
    Offline by default, values never printed, exit 1 on any FAIL. The
    settings checks read `settings.tres` as text, mirroring
    `RSSettings.is_twitch_app_setup()` / `is_twitcher_setup()`; keep them in
    step. Open: an authenticated relay check (hello with the device token)
    and a real Twitch token validation, both opt-in.
  - Later: an MCP server or small API on the peanutbudder side to create the
    device token, list redeems and trigger a test effect (also useful for
    test automation).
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

Work items:
- Done in the overlay (Task 1, `feat/generic-bits-skus`): the product list and
  SKU-to-effect mapping (`RSCustom.GENERIC_EXTENSION_SKUS`, built in
  `_build_effects()`), with the generic SKUs out from behind
  `kevin_channel_extras` (the extension table's default gate is none). Every
  SKU is paid (`paid_seen` dedupe by Bits transaction id, no cooldown or age
  skip), credited through `RSThanks` ("A viewer unleashed <label>!", no
  buy/spend/purchase/donate wording, no Bits amount), and scares go through
  the paid jumpscare queue. Turn Stream Off stays Power-up only (no SKU).
  Since `feat/interactions-toggles` each SKU is behind its Interactions toggle
  (`jumpscare_woman` with the `jumpscare` Power-up on Jumpscare, default off)
  and the `A mullion beanz` / `jumpscare` Power-ups have their own toggles
  instead of the extras.

  | SKU | Effect | Banner label | Suggested Bits |
  |---|---|---|---|
  | `beans` | 69 fake beans | `beans` | 30 |
  | `test_beans` | same as `beans` (existing "In Development" product) | `beans` | 30 |
  | `grenades` | 5 grenades (live total capped at 69) | `grenades` | 40 |
  | `jumpscare_woman` | scary face + scream via the paid jumpscare queue | `a jumpscare` | 50 |

  Left out on purpose: snow (names another channel, ignores re-triggers),
  nuke (10 s busy lockout), zero-G and laser (a re-trigger cuts the running
  one short). Smoke: `extension_catalog_generic`, `extension_sku_extras_off`,
  `kevin_extras_gated_skus` (required lines in `tests/verify_isolation.sh`
  step 3). Written without running Godot here (co1n); not run yet.
  Still open: create `beans`, `grenades` and `jumpscare_woman` as Bits
  products in the Twitch developer console at those prices (Kevin's call),
  and decide whether `test_beans` is retired before Release.
- Take the extension through Hosted Test, Review and Release.
- Complete the pre-launch items in section 7.
- P0.4, paid effects run exactly once:
  - Part 1, done (#38): `RSEffects` registry. Rewards, power-ups and SKUs
    are dispatched as data.
  - Part 2a, done (#39): the relay event id reaches handlers
    (`relay_event_id`/`relay_seq`), paid power-ups and SKUs are deduped by
    kind + id, and relay events at or below the cursor are skipped.
  - Part 2a follow-up, this branch (`fix/relay-cursor-hardening`, review
    findings on #39):
    - A live event (after `ready`) at or below the saved cursor means the server's
      seq is behind ours (DB restore, dev -> prod switch). It is now
      delivered, the cursor is reset to it with a warning (`cursor_resets`).
      Replays at or below the cursor before `ready` are still skipped, and a
      frame re-sent on one connection is skipped by a per-connection
      high-water seq. Residual: a replay frame arriving after `ready` (nivek
      doesn't send those) would be delivered; id dedupe still catches paid
      ones that carry an id.
    - The cursor file is written atomically (tmp file + rename, with the
      Windows remove-then-rename fallback), and loading falls back to a
      complete tmp. The not-covered crash-before-persist case is narrowed: a
      crash can no longer truncate the cursor to 0 and replay everything; what
      is left is a crash after an effect ran but before its seq was
      persisted, which re-delivers that one event.
    - Relay cheers are deduped by id like power-ups (`cheer:<id>`), in their
      own seen-set (`RSCustom.cheer_seen`, same cap) so a busy cheer stream
      can't evict power-up / SKU ids from `paid_seen`.
      `RSSummaryMng._on_cheered` is not deduped and would still double count
      the bits of a duplicate relay cheer.
    - After merging #40: when the jumpscare queue's watchdog abandons a scare,
      an abort hook (`RSEffects.Entry.abort`, `RSCustom.abort_jumpscare`)
      stops the scream and hides the face, so the next paid scare isn't lost to
      the visible guard. A generation counter stops the abandoned coroutine
      from re-showing the face or hiding a newer scare when it resumes.
  - Part 2b, done (#40, `feat/paid-effect-queue`): paid
    jumpscares (power-up and SKU) share one queue (cap 5 waiting, 0.3 s gap,
    newest dropped and counted beyond the cap) instead of being swallowed by
    the re-trigger guard. The per-effect cooldown (`RSEffects.Entry.cooldown_s`,
    measured from the start, 0 everywhere) is enforced. There is an opt-in
    shared FIFO (`RSEffects.Queue`) with an optional age limit, which paid
    entries refuse. Cheer!, slots, event alerts and nuke keep their own logic.
    Review follow-up: a drop is a warning naming the buyer, event id and seq,
    and the dropped purchase's id leaves `paid_seen` so a resend of it can
    still play. Paid entries refuse a cooldown too. Each queued run has a
    watchdog (`Queue.watchdog_s`, 10 s): an effect that never returns is
    abandoned with an error (`Queue.timeouts`) and the queue moves on.
  - Not covered: a crash between emit and the cursor write can still
    re-deliver (see 2a). Purchases beyond the jumpscare cap are dropped: the
    relay cursor has already moved past them, so a normal reconnect does not
    resend them; only a nivek resend (crash before the cursor write, cursor
    file reset) can play them now, otherwise refund or replay by hand from
    the warning. Queued scares live only in memory: a waiting backlog (up to
    5, ~7 s) is lost for good on quit or crash, because the cursor has
    already advanced past them.
- Feature A, viewer credit on premium effects (`feat/rsthanks`):
  - A1, done: `RSThanks` (`RS.thanks`) shows `<name> cheered!` /
    `<name> unleashed <label>!` + `Thank you!` for cheers, accepted power-ups
    and accepted extension SKUs, hooked after the relay-id dedupe. Names go
    through `RSSlots.slots_clean_text`; anonymous cheers read `Anonymous`,
    extension purchases `A viewer`. Its own queue (`"thanks"`, cap 8, 0.2 s
    gap, no age skip), separate from the paid queue. Bottom band, clear of the
    event alerts and the slots corner. Smoke: `thanks_banner`, `thanks_queue`,
    `thanks_paid_hooks`.
  - A2, done: config window controls (on/off, position `bottom_center` /
    `lower_right`, duration 2-8 s, min Bits for cheers, Preview), saved through
    `RS.mark_settings_dirty()`. Smoke: `thanks_settings`.
  - Later: credit slots spins and channel-point redemptions; art-direct the pop
    (particles); not using `RSSummaryMng` (it still double counts duplicate
    relay cheers, see above).
- Feature B, group goals (nivek decides and counts; the overlay draws):
  - B4, done (`feat/goal-bar`): `RSGoalBar` (`RS.goal_bar`) draws the relay's
    `goal` / `goal_unlocked` frames: title, tweened bar, `current / target`.
    Replayed goal frames are held and only the newest state applies at
    `ready`; nivek's seq-0 state frame never touches the cursor. Unlocked:
    full bar, a visual unlock moment once per goal (live and fresh only),
    hold, fade out. Settings `goal_bar_enabled` (on), `goal_bar_position`
    (`top_left` / `mid_left`). Smoke: `goal_bar_frames`, `goal_bar_unlock`,
    `goal_bar_replay_seq0`, `goal_bar_settings`.
    Issue #59 (`fix/goal-bar-clear-on-unlock`, overlay only, nivek unchanged):
    the completed bar now holds at least 6 s and until the unlock effect is
    over (capped at 45 s, now 64 s, see below), then clears; a new goal always gets a freshly built
    bar and finishes a replaced unlocked goal; nivek's seq-0 state frame for an
    unlocked goal not on screen (sent for 10 minutes after the unlock, e.g.
    after an overlay restart) is no longer drawn. Smoke:
    `goal_bar_clear_on_unlock`. Not yet seen by eye on a real stream.
    Review lows of #63/#64 (`fix/goal-bar-lows`): the hold cap is 64 s, so it
    covers RSGoalUnlock's full queue (one running and two waiting chaos
    bundles at their watchdog, plus the gaps); a replayed unlock (not stale)
    for a goal this run never saw on a live or seq-0 frame (e.g. right after a
    restart) is stored and finished but not drawn (`replay_unlocked_skipped`),
    while a goal seen live before a reconnect still shows its replayed unlock.
    Smoke: `goal_bar_hold_cap`, `goal_bar_queued_unlock`,
    `goal_bar_replay_unseen_unlocked`; `goal_bar_replay_seq0` updated.
    Decided (Kevin): goals are one-and-done, no re-arming after an unlock;
    nivek starts the next goal under a new id. `feat/goal-bar-fadeout`: once
    the unlocked hold is over the completed bar fades out slowly (`FADE_OUT_S`
    2 s, was 0.5 s; sine ease in-out), then hides; an update or unlock that
    reaches the bar cancels the fade and restores full opacity, and a new goal
    always starts at full opacity. Smoke: `goal_bar_fade_out`. Not yet seen by
    eye.
  - B5, done (`feat/goal-unlock-chaos`): `RSGoalUnlock` (`RS.goal_unlock`)
    runs the goal's `effect_key` on `RSGoalBar.unlock_moment` through its own
    registry table (gate `goal_unlock_effects_enabled`, queue `goal_unlock`).
    `chaos` is Chaos mode, 16 s of existing effects: speed lines shader,
    snow, 69 beans within the 2500 body cap, zero-G, shakes, with the physics
    steps skipped during a nuke. Intensity pass (`feat/chaos-mode-intensity`):
    measured with `tests/run_chaos_bench.sh` (Linux, Xvfb, llvmpipe): frame
    time collapses between 1200 beans (57 ms avg) and 1600 (193 ms), so it now
    spawns 840 beans (~70 % of 1200) in 9 waves of <= 100 over the first
    third, shakes every 10 % at 2.5x strength, runs denser speed lines and
    snow, a second zero-G pulse and the nuke's bottom fire. Not measured yet:
    the shipped bundle on Windows or a real GPU (`--chaos-capture`). Any other key or none plays a 5 s snow
    celebration. A thank-you banner goes through `RSThanks.credit_goal` and
    names nivek's optional `top_contributor` with their Bits, or reads "Goal
    unlocked: <title>!". Sound: none of its own (decided). Settings
    `goal_unlock_effects_enabled`, `goal_unlock_thanks_enabled` (both on).
    Smoke: `goal_unlock_chaos`, `goal_unlock_chaos_stop`,
    `goal_unlock_chaos_cap`, `goal_unlock_chaos_cleanup`, `goal_unlock_generic`,
    `goal_unlock_thanks`, `goal_unlock_settings`. End cleanup
    (`feat/chaos-end-cleanup`): a chaos bundle that plays to its end frees its
    own beans (`RSPhysicsScene.clear_bodies`, the nuke's clearing part, silent,
    no `is_nuking` lockout); other bodies stay; no frame-rate guard (decided).

### M5: Copyright-safe content

Goal: built-in interactions contain no copyrighted material. Users add their
own sounds and visual effects.

Done when:
- Every built-in asset is original or licensed for redistribution.
- Users can add their own sounds and videos, and they play in effects.
- Users agree not to breach copyright when adding content (as Tangia does).

Decided: added content stays local on the streamer's PC (section 1).

Formats (checked against the Godot 4.6 docs):
- Video: core Godot only supports Ogg Theora (`.ogv`).
- Audio: Godot 4 imports WAV, Ogg Vorbis and MP3, so mp3 is fine.

Work items, in order:
1. Audit `local_res/` and replace copyrighted assets.
   **Audit done, replacement waiting for Kevin** (`feat/m5-audit-custom-media`,
   M5 Task 1): every built-in audio, image and video file is catalogued in
   [`docs/ASSET_AUDIT.md`](docs/ASSET_AUDIT.md) (path, format, size, where it is
   used, provenance). Nothing was downloaded, deleted or replaced. Of the 85
   media files in `local_res/`, 17 are likely copyrighted, 16 have no recorded
   source, 26 came from upstream with no recorded source and 10 are
   freesound.org sounds with no recorded licence; the ones to replace first, all used by live effects: the
   fart sounds (7 tagged `copyright=Epidemic Sound`), the Cheer! cheerleader
   cut-outs (from a third-party photo), the paid jumpscare image and scream,
   the Beer Nye clip, and the freesound.org can / notification sounds with no
   recorded licence. Only `local_res/slots/` (synthesized) and AnihanShard's
   bean/cheese pixel art are known original. Eight `local_res/` files and 65
   reward icons are unused and can go without code changes; two licence
   notices (Bootstrap Icons, JetBrains Mono) are missing. Kevin decides what
   is replaced (ASSET_AUDIT.md, "Next steps").
2. Build the local add/import flow for WAV, Ogg, MP3 and `.ogv`. Tell the user
   how to convert other video formats themselves, for example:
   `ffmpeg -i input.mp4 -q:v 6 -q:a 6 -g:v 64 output.ogv`
   (the Godot docs recommend ffmpeg with libtheora/libvorbis, at 1080p30 or
   below).
   **Store and loaders done** (M5 Task 1, no UI yet): `classes/RSCustomMedia.gd`
   (no `class_name`; `RS.custom_media` is bound to `RS.settings` and saves after
   each change) copies `.wav` / `.ogg` / `.mp3` / `.ogv` files into
   `user://custom_media/` (created at the first import, never at launch; never
   uploaded) and keeps a registry in `RSSettings.custom_media_entries`
   (`{id, name, kind, file}`). Imports are refused until
   `RSSettings.custom_media_copyright_agreed` is true (default false); other
   extensions are refused with the ffmpeg command above; headers are checked
   and each import is test-decoded; file names are sanitized and
   collision-free, sources must be absolute with no `..`, and stored names can
   never leave the folder. Loaders: `AudioStreamWAV` / `AudioStreamOggVorbis` /
   `AudioStreamMP3` `.load_from_file` and `VideoStreamTheora` (`file` = the copy).
   Both settings fields are new keys with defaults that are never written, so
   old `settings.tres` files load unchanged (no migration; upgrade checks
   `custom_media_defaults`, `custom_media_not_written`). Smoke:
   `custom_media_agreement_gate`, `custom_media_formats_load`,
   `custom_media_unsupported_ffmpeg_hint`, `custom_media_path_guard`,
   `custom_media_persist_remove`.
   **Config UI and playback done** (M5 Task 2, `feat/m5-custom-media-ui`): the
   config window's "Custom sounds & videos" drawer (collapsed, now on the
   Media & Chat tab below the Discord invite, built before `fit_to_content`, so the shown window is never
   resized) has the copyright agreement checkbox, "Add sound" / "Add video"
   (native file dialog, `ACCESS_FILESYSTEM`, format filters; disabled with an
   inline hint until the agreement is ticked), the ffmpeg command, a status
   line (green / red) and the item list with Preview and Remove.
   `classes/RSCustomMediaPlayer.gd` (no `class_name`, `RS.custom_media_player`)
   plays audio on the Effects bus (scaled by the Effects volume slider, players
   freed on finish) and `.ogv` on its own overlay CanvasLayer (aspect-fit to
   the viewport, hidden and freed on finish, a video that doesn't start within
   1.5 s is dropped). A channel-point reward titled exactly like an item plays
   it (after built-in titles; generic, not paid); code can call
   `play_by_name` / `play`. Missing, empty or corrupt files are refused
   without errors. Smoke: `config_custom_media_drawer`,
   `custom_media_persist_failure`, `custom_media_playback`.
   #77 lows: import checks are "audio decoded, video header checked" (Theora
   frames decode only in a playing VideoStreamPlayer; the runtime watchdog
   covers a damaged body); `_persist()` returns the `RS.save_settings()` Error
   and a failed save rolls the import / remove back and returns `save_failed`
   instead of `ok: true`; the custom data folder issue is a known issue below.
   Follow-ups: look at the drawer and a video on Windows and Wayland by eye; a
   large video copies synchronously (the window freezes for the copy); maybe a
   per-item trigger field or chat command later (needs a decision on viewer
   spam).
3. Late, low priority: automatic mp4 → `.ogv` conversion with ffmpeg. Decide
   on bundling first (section 7).

Also in M5 Task 1 (#76 low): if writing the Twitch sign-in reset marker fails
after a good `RS.save_settings()`, `RSTwitcher.sync_sign_in_reset_marker()`
keeps the pending reset (and a failed removal keeps the cancel), sets
`sign_in_reset_marker_failed` (the Connect button tooltip says it is retried),
and `RS.save_settings()` stays dirty so the next save, close request or quit
retries (smoke `sign_in_reset_marker_retry`).

## 5. Testing and quality

- Feature inventory and manual by-eye checklist: `docs/FEATURES.md`.
- Headless smoke test and laser stress test: `docs/TESTING.md`. Run them on
  Linux and the Windows test laptop.
- Failures are filed as GitHub issues in this repo with an OS label.
- One fix branch and one PR per issue.

## 6. Stable releases

- Kevin streams from a stable tag.
- `main` can move ahead of the tag.
- To stream, go back to the stable tag.
- Move the tag only after a release passes the checklist on both OSes.

## 7. Next five steps

1. Run the smoke and laser stress tests on the Windows laptop.
2. Do the manual checklist on the Windows laptop, including window fit at
   boot. Fix the boot size if it still overflows.
3. Look into the Rapier warnings on 4.6.3.
4. Do the M1.5 consistency cleanup as small PRs.
5. Start M2's remaining items (chat panel default, configurable OBS names;
   the channel-specific commands are gated now).

## 8. Needs Kevin's decision

- Pre-launch: rotate the Twitch client credentials exposed in `rs_main.tscn`
  before monetization, and remove them from the scene.
- Twitch Extension review and Bits requirements: still to research.
- Whether to bundle ffmpeg (only needed once automatic conversion is built).
- M5 asset replacement: which built-in assets flagged in
  [`docs/ASSET_AUDIT.md`](docs/ASSET_AUDIT.md) to replace, keep (with a licence
  found) or drop, and where replacements come from.
- **Headless CLI control (parked, needs Kevin's go-ahead).** Not started;
  needs Kevin's go-ahead. Idea: the live overlay listens on a local socket or
  port, so terminal commands can trigger effects, change settings and query
  state. Kevin's requirements: (a) it applies uniformly across the whole
  system, overlay and nivek alike; (b) it preserves connection reliability, so
  it never drops mid-stream. Kevin isn't sure about opening it up yet.
  Current state: no CLI exists; `start.sh` passes its arguments straight to
  Godot, the test scripts fire effects only in headless runs, and nivek
  reaches the overlay only through Twitch events, the Extension and chat
  commands. Open questions: localhost-only binding and auth, how it relates
  to the nivek relay, and a command set shared with the chat commands.
- **ESPN football tracker (parked, needs Kevin's go-ahead).** Not started;
  needs Kevin's go-ahead. Idea: nivek follows one college football team
  picked by the streamer or mods (e.g. Alabama), pulls live game updates from
  ESPN's public scoreboard JSON (example:
  `https://site.api.espn.com/apis/site/v2/sports/football/college-football/scoreboard?week=9&seasontype=2`),
  and the overlay plays effects on key events like a touchdown, including
  something silly. Kevin's requirements: (a) selective team following;
  (b) live updates from ESPN; (c) overlay effects for key events; (d) the
  streamer and mods control which team is followed. Novel feature: Kevin
  knows of no other Twitch bot or overlay with football integration. Open
  questions: the ESPN endpoint is unofficial, with no documented terms or
  rate limits; the poll interval; how to detect touchdowns (score deltas or
  play data); how it reaches the overlay (likely a new relay kind); and the
  chat command shape for setting the team.
- **Opt-in diagnostics upload (parked, needs Kevin's go-ahead).** Not
  started; needs Kevin's go-ahead. Idea: a "Share diagnostics" toggle in the
  overlay settings, **default off**, that uploads error logs to a server
  endpoint (peanutbudderbot.com or similar), so Kevin can pull logs from
  streamers who opted in instead of asking non-technical users to find and
  send log files. Privacy requirements: (a) explicit opt-in consent through
  the default-off toggle; nothing is sent while it is off; (b) a
  one-sentence explanation in the UI, next to the toggle, of what is sent;
  (c) channel names, usernames and tokens/secrets (device token, Twitch
  client secret and OAuth tokens, OBS password) are sanitized out before
  upload; (d) a manual "Send diagnostics" button as the alternative, for a
  deliberate one-off report after a crash or error. This is separate from
  the decision that user-added content stays local (section 1): only
  sanitized logs are sent, never sounds, videos or `settings.tres`. Current
  state: no upload path exists; logs stay in the user data dir. Open
  questions: the endpoint, its auth and retention; which log files and how
  much of them; how the toggle and button fit in the config window's Advanced
  tab without resizing it once shown (CLAUDE.md startup rule; the tab has room
  below Toggle Debug View); whether the toggle uploads
  only after Start (`_start_sources`, as it opens a connection) or the button
  may also send from config mode; and the settings key (a new key with a
  default that is never written, so old `settings.tres` files load
  unchanged).
