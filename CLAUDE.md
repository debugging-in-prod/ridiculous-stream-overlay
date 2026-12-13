# CLAUDE.md

Ridiculous Stream: a transparent, click-through Godot overlay for Twitch streams. It has to work on **Windows and Linux** alike.

## Engine and language
- Godot **4.6** (`config/features` in `project.godot`), Compatibility renderer (`gl_compatibility`). Physics `Rapier2D` (`addons/godot-rapier2d`).
- **GDScript only.** There is no C# on main, so a stock (non-.NET) Godot works. The upstream project, https://github.com/iRadEntertainment/ridiculous-stream-overlay, has moved to Godot 4.7 + C#. **Decided: we stay on our Godot 4.6 GDScript fork.** Treat upstream as a reference only; port ideas as GDScript, never bring C# back.
- Native C++ only in `addons/rs_clickthrough/` (GDExtension for Windows click-through; the Linux build is a no-op stub). Rebuild steps are in its README.
- Autoloads, in order: `RSBoot` (`classes/RSBoot.gd`: stale/missing `.godot` class cache check; imports + restarts once on editor builds, else errors out; must stay first, engine API only, no `class_name` use) then `RS` = `rs_main.tscn` (script `RSMain.gd`, returns early while `RSBoot.boot_ok` is false). Core classes are in `classes/`, scenes and panels in `instances/`, OBS WebSocket code in `lib/no-obs-ws/`.

## Running
- Open `project.godot` in the Godot editor, run `<godot-binary> --path <repo>`, or use an exported build.
- `start.sh` is a gitignored local Linux helper for an experimental engine build. It is not in the repo, so don't reference it or rely on it.
- For setup (Twitch, nivek relay, OBS, user data) see `README.md`. Plans, decisions and known issues are in `ROADMAP.md`.
- Enabled editor plugins: `kanban_tasks`, `script-ide`, `twitcher` (all bundled). `editorscriptmanager` and `ridiculous_coding` are gitignored upstream tools and are no longer enabled; don't re-add them to `project.godot`.
- The app boots into config mode; the config window's primary button enters overlay mode (`RSMain.enter_config_mode` / `enter_overlay_mode`). The first-run welcome flow and the OBS module are disabled in code.
- **Startup rule: on launch only the config window is visible and nothing that receives events or opens a connection is started** (no nivek relay, no Twitch EventSub/chat, no event consumers: `RSCustom`, `RSSlots`, `RSGoalBar`, `RSGoalUnlock`, `RSSummaryMng`, `RSShoutoutMng`). "Connect with Twitch" only signs in (`RSTwitcher.authorize`). The main window draws no 2D until Start (render gate) and is kept off screen until Start (`RSMain._hold_main_window`, policy `main_window_hold_for`): Godot 4.6 can't hide or unmap the main window, so it is minimized on Windows/X11/macOS, takes no input on a Wayland layer surface (`RSMousePass.hold_no_input`; still mapped), and is left alone on stock Wayland and headless. The config is its own native window (`embed_subwindows=false`, keep it), kept opaque (`RSWinConfig._init`/`_cover_client_area`; don't make it inherit the overlay's transparency). Nothing may show, resize or re-assert the main window before Start (`RSDisplay` only acts from `start()`); reopening the config mid-stream must not hide it. The primary button "Save & Start Overlay" (`RSWinConfig.save_and_start`) saves settings, closes the config and starts them all once (`RSMain._activate_overlay` → `_start_sources`; `RS.overlay_active`, signal `RS.overlay_activated`; notes at the top of `RSMain.gd`). nivek replays events after the cursor when the relay connects, so nothing paid is lost before Start. Once started nothing is gated: there is no per-event gate, don't add one. X on that first window quits (`RSMain.quit_from_config`). Reopened mid-stream the overlay keeps running, the button reads "Save & Return", and X returns to the overlay without saving. Anything new that receives events or opens a connection must be started from `_start_sources`, not at launch. Tests start the overlay through `RS.win_config.btn_primary` as `tests/smoke_all.gd` does.
- Startup window size: `project.godot` still sets 1920x1080 and `RSUtl.fit_and_center_window_to_display()` shrinks it at boot. That fix is not confirmed on the small Windows laptop where it overflowed, so don't treat the oversized-window issue as resolved.
- **Rule: every change must preserve existing user settings across an update** (never reset them to defaults; migrate when the settings format or location changes) **and pass the upgrade test** (`tests/run_upgrade.sh`, steps 04-09 of `tests/verify_isolation.sh`; add a new `tests/fixtures/upgrade_vN` for a format change).
- Tests: `docs/TESTING.md` (headless smoke test `tests/smoke_all.tscn`, laser stress test, isolation check `tests/isolation_check.tscn`; always use the `tests/run_smoke.*` wrappers so the real data dir isn't touched). Feature inventory and manual checklist: `docs/FEATURES.md`. `test/` holds manual developer scripts (listed in `docs/TESTING.md`; `--script` runs still load the `RS` autoload (the relay and Twitch only start once the overlay is started, but RS still touches the data dir), so they need a clean checkout without `nivek_relay.env`, a throwaway data dir and the relay env vars unset).
- Linux/Wayland details, including the patched-engine overlay, are in `LINUX.md` and `godot-patches/README.md`.

## nivek relay (`classes/RSNivekRelay.gd`)
- Websocket client created by `RSMain.start_everything()` and started (connects) only on "Save & Start Overlay" (`RSMain._start_sources`). It replays events after the cursor in `user://nivek_relay_cursor.txt`.
- Config: `cp nivek_relay.env.example nivek_relay.env` (gitignored, never commit). Token lookup order: OS env, `res://nivek_relay.env`, then `RS.settings`. With no token the relay is disabled and `RS.cheer_source()` falls back to Twitch.

## Twitch (`classes/RSTwitcher.gd`, `addons/twitcher`)
- Credentials come from `RSSettings` (user data dir), not the scene. The secret baked into `rs_main.tscn` is encrypted per install and can't be decrypted elsewhere. That failure is silent: EventSub reconnects in a loop with code 4003 (see comments in `RSTwitcher.gd`).
- OAuth files `twitch_oauth_setting.tres` and `twitch_oauth_token.tres` are gitignored.

## Effects
- Dispatch is in `classes/RSCustom.gd`: `on_channel_points_redeemed`, `on_power_up`, `on_extension_interaction`. They look keys up in `RSEffects` tables (`classes/RSEffects.gd`) built in `RSCustom._build_effects()`: `reward_effects`, `_cheer_effect`, `kevin_reward_effects`, `power_up_effects`, `extension_effects`. Effects are fire-and-forget (never awaited), except entries opted into an `RSEffects.Queue` (only the paid jumpscares, sharing `RSCustom.jumpscare_queue`). `Entry.cooldown_s` is enforced in `RSEffects.run` (0 everywhere); paid tables refuse `max_age_s` and `cooldown_s`.
- Kevin's channel-specific triggers (chat words, first-session-message handler, channel-specific reward titles in `kevin_reward_effects`, power-up titles, extension SKUs) are gated by `RSSettings.kevin_channel_extras`, **default off**. Kevin turns it on with the "Kevin channel extras" checkbox in the config window, or `kevin_channel_extras = true` in `settings.tres`. Put new channel-specific triggers behind this gate (in `kevin_reward_effects`, or gate `RSEffects.GATE_KEVIN`). Details: `docs/FEATURES.md`.
- Example: `RSCustom.jumpscare_woman()` (extension SKU `jumpscare_woman`) uses `local_res/scary-face-scaled.jpg` and `local_res/scream-clipped.ogg`. Media lives in `local_res/`.
- Physics objects are in `instances/objects/` and `instances/physics_scene.gd`. Shaders are in `shaders/`.
- User-added content (sounds, videos, custom beans) **stays on the user's PC**; never design an upload or hosting path for it. Godot plays WAV/Ogg/MP3 audio and only Ogg Theora (`.ogv`) video. Automatic ffmpeg conversion is a low-priority late addition, and bundling ffmpeg is undecided.

## Windows gotchas
- `addons/rs_clickthrough/bin/*.dll` / `*.so` **must be committed**, or exports won't include them. Without the DLL, `RSMousePass` falls back to `FLAG_MOUSE_PASSTHROUGH`, which doesn't pass clicks through on Windows.
- Never reference Wayland-only `DisplayServer` methods directly (e.g. `window_set_mouse_passthrough_regions`). Stock templates lack them, and GDScript rejects the reference at parse time, which breaks the Windows build. Guard them with `has_method` + `call`, as `classes/RSMousePass.gd` does.
- DWM can drop the overlay's per-pixel alpha after a fullscreen app, a resolution change or sleep/wake, and it also leaves a black bar at startup. `classes/RSDisplay.gd` works around this by re-asserting `FLAG_TRANSPARENT` on resize, on focus, and after startup. Keep that in place.
- Keep `RSDisplay.supports_desktop_overlay()` detecting the patched engine via `ClassDB.class_has_integer_constant(...)`, so stock Godot (Windows included) still runs.

## Other gotchas
- `lib/no-obs-ws/NoOBSWS.gd` and `RSCustom.gd` hardcode OBS source and scene names. Missing names only log a warning. The OBS module is currently disabled (`RSMain.start_everything`).
- `settings.tres` in the user data dir can hold credentials. Never commit or print it.
