# Testing

There are four automated headless tests and one manual checklist:

| Test | What it covers | Pass marker | Typical time |
|---|---|---|---|
| `tests/smoke_all.tscn` | Every headless-testable feature in [FEATURES.md](FEATURES.md): one `SMOKE <name> OK\|FAIL <detail>` line per feature | `SMOKE_ALL_OK` | ~30 s |
| `tests/laser_stress.tscn` | Regression test for the beans + laser physics hang (issue #9 / PR #10) | `STRESS_OK` | ~30 s |
| `tests/isolation_check.tscn` | Regression check for the network stubs `laser_stress` uses (`tests/test_isolation.gd`), with dummy relay config and a local listener | `ISOLATION_OK` | not yet measured |
| `tests/run_upgrade.sh` + `tests/upgrade_check.tscn` | User settings survive an update; an unreadable `settings.tres` is never overwritten; a stale or missing class cache is repaired by `RSBoot` instead of half-starting (issue #48). See [Upgrade and stale import cache tests](#upgrade-and-stale-import-cache-tests). | `run_upgrade: PASS (<case>)` | not yet measured |
| `tests/run_capture.sh` + `tests/config_capture.tscn` | Not headless: the startup window state and an image of the config window on a real display (Xvfb with X11, or Wayland with `CAPTURE_DRIVER=wayland`), optionally in a Twitch state (`fresh`, `saved`, `connected`, `error`, `settled`); fails if any captured pixel is not opaque, or if the window size or the Twitch button's rect differ from the plain fresh layout. See [Config window capture on a real display](#config-window-capture-on-a-real-display). | `CAPTURE_OK` | not yet measured |
| `tests/self_check.sh` / `tests/self_check.ps1` | Not a Godot test scene: the one-command setup self-check (Godot version, class cache, device token, Twitch settings and sign-in; `--online` / `-Online` adds reachability, `--auth` / `-Auth` a real relay login and Twitch token validation through the headless helper `tests/self_check_auth.gd`). Offline by default. Its own test is step 13 of `tests/verify_isolation.sh`: the offline cases plus the `--auth` cases against the loopback fake server `tests/self_check_fake_server.gd`. See [Setup self-check](#setup-self-check). | `self_check: PASS` | a few seconds |
| [FEATURES.md → Manual by-eye checklist](FEATURES.md#manual-by-eye-checklist) | Transparency, always-on-top, click-through, window fit, config round-trip. These can't be checked headless. | you | ~5 min |

All automated tests boot the real `RS` autoload (`rs_main.tscn`). The
isolation comes from two places:

- **The wrapper** (`tests/run_smoke.sh`, `tests/run_smoke.ps1`) gives each run
  a throwaway user data dir and unsets `NIVEK_DEVICE_TOKEN` and
  `NIVEK_RELAY_URL`.
- **The test script** blanks the relay and Twitch settings in memory, pins the
  relay's `nivek_relay.env` cache empty so a file in the checkout is never
  read, and refuses to run outside the throwaway data dir.
  - `smoke_all.gd` does this itself.
  - `laser_stress.gd` and `isolation_check.gd` use `tests/test_isolation.gd`.

The wrapper alone is not enough. Without the test-side stubs, a run reads
`res://nivek_relay.env` and can reach the production relay. Without the
wrapper, a run uses your real `settings.tres`, Twitch tokens and relay cursor.

**Scope:** these stubs cover the nivek relay and Twitch startup
(`RSTwitcher.start()` aborts). They do not make the app fully offline. Nodes
in the Twitcher add-on run their `_ready` before any test script, and they
only stay quiet because the throwaway data dir has no Twitch tokens. Other
code paths that may use the network have not been audited for these tests.

## `test/` and `tests/`

The two directories stay separate on purpose:

- `tests/` holds the automated headless tests above and their wrappers
  (`run_smoke.sh`, `run_smoke.ps1`), which isolate the user data dir and
  check for a pass marker under a watchdog.
- `test/` holds manual developer scripts. No scene, script, wrapper or
  setting references them, and nothing runs them automatically.

| File | What it is | How to run it | Notes |
|---|---|---|---|
| `test/twitcher/pagination_test.gd` | Offline repro for the Twitcher paginated-response hang, using a fake transport | `--script`, see below | Prints `PASS`/`FAIL` but always exits 0. Matches the current add-on (`TwitchGetStreams.Response` has `_next_page` and `all()`). |
| `test/user_update_test.gd` | `EditorScript` that prints a before/after table for `RSUser.update_with_user` | Script editor → File → Run | Prints only, no assertions. |
| `test/steam_api_test.tscn` + `.gd` | `@tool` scene for trying `SteamService` / `ItchIOService` (`lib/games_info/`) from the inspector | Open the scene and pick a game in the inspector | Makes live requests to Steam and itch.io. The scene stores data from an earlier fetch. |
| `test/test_browser_history_tab.gd` | `EditorScript` experiment that opens Brave's history page | Script editor → File → Run | Hardcoded Windows Brave path, not used by the app. Kept as is; whether it is still wanted is undecided. |

### Running `test/` scripts with `--script`

**Do not use the command in `pagination_test.gd`'s header comment.** It
runs against your real user data dir and your checkout's relay config.

**Do not run Godot on co1n** (the streaming PC) for any of this: its
Flatpak build can touch the real overlay data.

A `--script` run is not the smoke harness. Godot 4.6 loads the project's
autoloads for a `--script` run just as it does for a scene (`main/main.cpp`).
So the full `RS` autoload boots. `RSMain.start_everything()` no longer starts
the nivek relay or Twitch at launch (only "Save & Start Overlay" does, see the
startup rule), but RS still reads and may write the user data dir, and any
script that starts the overlay connects. The smoke harness adds protections
that a plain `--script` run does not get:

| Protection | `tests/run_smoke.*` + the test scene | Plain `--script` run |
|---|---|---|
| Throwaway user data dir | the wrapper sets one, and the test fails and stops if it isn't in use | only if you set it yourself |
| `NIVEK_DEVICE_TOKEN` / `NIVEK_RELAY_URL` env vars cleared | the wrapper clears them | only if you clear them yourself |
| `res://nivek_relay.env` ignored | the test empties the relay's env-file cache | **no**: `RSNivekRelay` reads the file from the checkout |
| Relay and Twitch settings blanked | the test blanks them | only if the data dir is fresh |

This applies to `smoke_all`, `laser_stress` and `isolation_check`.

The relay reads its settings from three places, in this order: env vars,
then `res://nivek_relay.env` in the checkout, then `settings.tres` in the
user data dir. Its URL falls back to the production URL. A fresh data dir
and cleared env vars therefore do **not** stop it: if the checkout has a
`nivek_relay.env` with a device token, the run connects to production
nivek with that token and a fresh cursor.

A `--script` run is only offline when all three of these hold:

1. **A clean test checkout with no `nivek_relay.env`.** Use a separate
   clone, not your working checkout, and don't copy the file into it.
   Moving the file aside in a dev checkout also works, but it's easy to
   forget to move it back, or to have it restored mid-run. A fresh clone
   needs the one-time `--import` (see Requirements).
2. **A throwaway user data dir.** It holds `settings.tres` (Twitch and
   relay credentials), `auth.conf` (Twitch token) and the relay cursor.
   With an empty data dir, `RSTwitcher.start()` stops at
   `RSTwitcher.start_skip_reason` (no client ID/secret: relay-only) and the
   relay has no token from settings.
3. **`NIVEK_DEVICE_TOKEN` and `NIVEK_RELAY_URL` unset** in the environment
   that Godot actually runs in.

Other config sources, checked by reading the code. None needs a precaution
beyond the three above:
- `twitch_oauth_*.tres` are gitignored, and `rs_main.tscn` doesn't reference
  them.
- The Twitch values baked into `rs_main.tscn` are never used for a sign-in:
  `RSTwitcher.apply_credentials` replaces (or, with blank settings, clears)
  the client ID and secret first, and `RSTwitcher.start()` stops at
  `start_skip_reason` without a client ID/secret in the user data dir.
- `project.godot` has no `ridiculous_stream/*` credential settings.
- The OBS module is disabled.

Not checked: whether Twitcher add-on nodes make network calls on their own
before that gate.

These commands have **not been run**. Check the log for
`nivek relay disabled` before trusting a run.

Linux, native binary, from the clean test checkout:

```bash
if [ -e nivek_relay.env ]; then
  echo "nivek_relay.env present: use a clean checkout" >&2
else
  D=$(mktemp -d)
  env -u NIVEK_DEVICE_TOKEN -u NIVEK_RELAY_URL XDG_DATA_HOME=$D \
    /path/to/godot --headless --path . --script res://test/twitcher/pagination_test.gd
fi
```

Windows: the same three conditions apply. Use a clean test checkout with no
`nivek_relay.env`. In that PowerShell session, set `APPDATA` to a throwaway
folder and remove `Env:NIVEK_DEVICE_TOKEN` and `Env:NIVEK_RELAY_URL`, as
`tests/run_smoke.ps1` does. Use a new PowerShell window so the changed
`APPDATA` doesn't leak into other work.

Flatpak: the same three conditions apply. The clean checkout must be the
directory passed to `--path`. Export `XDG_DATA_HOME` *inside* the sandbox,
because Flatpak overrides the host value (see Requirements). Host variables
such as `NIVEK_DEVICE_TOKEN` can pass into the sandbox, so unset the relay
variables inside it too, as `tests/run_smoke.sh` does.

## Requirements

- Godot **4.6** (4.5+ is needed for the `Logger` API the smoke test uses).
  Stock or patched both work, since the tests are headless. On Windows, use
  `godot_*_console.exe` so output is captured.
- A one-time asset import. A fresh clone has no `.godot/` folder, and
  `rs_main.tscn` then fails to load ("referenced non-existent resource"). The
  wrappers run `--headless --import` automatically when `.godot/imported` is
  missing. To do it by hand: `<godot> --headless --path <repo> --import`.
  The `.import` sidecars (including `local_res/cheer/` and `local_res/slots/`)
  and the test scripts' `.gd.uid` files are committed, so an import or a test
  run should leave `git status` clean; if it adds new sidecars, commit them
  as generated (they hold `res://` paths only).

## Running on Linux

```bash
# native binary (arg 1, or $GODOT, or godot4/godot on PATH)
tests/run_smoke.sh /path/to/godot
GODOT=/path/to/godot tests/run_smoke.sh

# Flathub build (org.godotengine.Godot), or flatpak:<app-id> for another one
tests/run_smoke.sh flatpak

# laser stress through the same wrapper (isolation + watchdog)
SMOKE_SCENE=res://tests/laser_stress.tscn SMOKE_MARKER=STRESS_OK tests/run_smoke.sh flatpak

# isolation regression check (from a checkout without nivek_relay.env)
SMOKE_SCENE=res://tests/isolation_check.tscn SMOKE_MARKER=ISOLATION_OK tests/run_smoke.sh flatpak
```

Prerequisites for the laser stress run:
- Use the wrapper. It supplies the throwaway data dir and `RSO_SMOKE_DATA_DIR`.
  Without it, `laser_stress` prints `STRESS_FAIL` and exits 1. But by then the
  Twitcher add-on has already read your real tokens.
- The test itself ignores `nivek_relay.env` and blanks Twitch, and it prints
  `STRESS_FAIL` if the relay or Twitch came up anyway.
- Run `isolation_check` once on a new machine or engine build, from a checkout
  **without** `nivek_relay.env`. It reports `clean_checkout FAIL` if the file
  is present. It proves the stubs land before the relay starts.
- Not on co1n: see the warning above about its Flatpak build.

Options (environment variables):
- `SMOKE_TIMEOUT`: watchdog in seconds, default 300 in `run_smoke.sh` and
  `run_smoke.ps1` (`run_upgrade.sh` still defaults to 90; CI sets 300 too,
  after the suite reached 146 s on the runner against the old 150). Keep the suite well under the
  watchdog: shorten a new check's timings or end its waits on a condition
  instead of raising the watchdog.
- `SMOKE_LOG`: log path. By default a temp file, whose path is printed.
- `SMOKE_KEEP_DATA=1`: keep the throwaway data dir.

Exit codes:
- `0`: the marker was printed and Godot exited 0.
- `124`: the watchdog killed it (a hang; the last `SMOKE`/`STRESS:` line shows
  where).
- anything else: failure.

How the isolation works:
- The data dir is `mktemp -d ~/.cache/rso-smoke.XXXXXX`, exported as
  `XDG_DATA_HOME`.
- **Flatpak:** the Flathub Godot forces its own `XDG_DATA_HOME` and ignores
  `flatpak run --env=...`. The wrapper therefore exports it *inside* the
  sandbox (`flatpak run --command=sh … -c 'export XDG_DATA_HOME=…; exec godot …'`).
  The dir sits under `$HOME` because the sandbox's `/tmp` is private. If you
  run a test by hand with `XDG_DATA_HOME=$(mktemp -d) flatpak run …`, **it uses
  your real data dir**. The test then refuses to continue (`RSO_SMOKE_DATA_DIR`
  doesn't match), but Twitcher add-on nodes have already read your real tokens.
- The Flatpak needs filesystem access to the repo. The Flathub build ships
  with `filesystems=host`.

Manual run without the wrapper (native binary only):

```bash
D=$(mktemp -d)
RSO_SMOKE_DATA_DIR=$D XDG_DATA_HOME=$D /path/to/godot --headless --path . res://tests/smoke_all.tscn
RSO_SMOKE_DATA_DIR=$D XDG_DATA_HOME=$D /path/to/godot --headless --path . res://tests/laser_stress.tscn
```

These don't unset `NIVEK_DEVICE_TOKEN` / `NIVEK_RELAY_URL` the way the wrapper
does. The test scripts unset them in-process before the relay starts, but
prefer the wrapper.

### Verification sequence on a Linux test machine

`tests/verify_isolation.sh` runs `isolation_check`, `laser_stress` and the
smoke suite in that order, each through `tests/run_smoke.sh`, then the nine
upgrade and stale-cache cases through `tests/run_upgrade.sh` (steps 04-12, see
[below](#upgrade-and-stale-import-cache-tests)), then the offline setup
self-check test (step 13, see [Setup self-check](#setup-self-check)), and
stops at the first failure. Use it on a machine other than co1n, from a fresh clone:

```bash
git clone https://github.com/debugging-in-prod/ridiculous-stream-overlay.git rso-verify
cd rso-verify
tests/verify_isolation.sh /path/to/godot
```

CI (`.github/workflows/ci.yml`, job `overlay-tests`) runs it on pull
requests targeting `main` (when opened, updated with new commits or
reopened; not on pushes) with the official Godot 4.6.1 Linux build
(sha256-checked, cached), a throwaway `HOME`/`XDG_*`, no secrets, after a
headless import. On failure it prints the end of each step log.

What it adds on top of the wrapper:
- Refuses (exit 2) on co1n (by hostname), in a checkout with `nivek_relay.env`, and unless
  the binary is given as an explicit path (no PATH lookup, no Flatpak) and
  reports Godot 4.6. The version check runs from a throwaway data dir.
- Unsets `NIVEK_DEVICE_TOKEN` and `NIVEK_RELAY_URL` before any Godot
  invocation. The first wrapper run does the one-time `--import` in its own
  throwaway data dir.
- Requires each `ISOLATION … OK` line, including the positive control
  `control_connects`, the `STRESS: relay and Twitch inert` line, and no
  `SMOKE … FAIL` line, on top of the pass markers.
- Requires the M5 / #76 / #77 / #78 smoke lines (`custom_media_agreement_gate`,
  `custom_media_formats_load`, `custom_media_unsupported_ffmpeg_hint`,
  `custom_media_path_guard`, `custom_media_persist_remove`,
  `config_custom_media_drawer`, `custom_media_persist_failure`,
  `custom_media_root_follows_data_dir`, `custom_media_migration_move`,
  `custom_media_migration_collision`, `custom_media_migration_interrupted`,
  `custom_media_migration_rerun`, `custom_media_migration_fallback`,
  `custom_media_migration_background`, `custom_media_async_import`,
  `custom_media_playback`, `custom_media_no_frame_fallback`,
  `custom_media_pick_ignored_hidden`, `sign_in_reset_marker_retry`), the M2
  gate lines (`kevin_chat_commands_gated`, `kevin_extras_generic_commands`),
  the chat command lines (`relay_commands_dispatch`, `relay_commands_ignored`,
  `relay_commands_cursor`, `relay_commands_no_double_fire`),
  the OBS names lines (`obs_names_configurable`, `config_obs_names_drawer`,
  `obs_custom_names_fake_obs`),
  the Interactions toggle lines (`config_interactions_sections`,
  `settings_interactions_defaults`, `interactions_toggle_mullion_beanz`,
  `_jumpscare`, `_beans`, `_grenades`, `_fart`, `_cheer`), the diagnostics
  lines (`config_diagnostics`, `diagnostics_off_sends_nothing`,
  `diagnostics_manual_sanitized`, `diagnostics_startup_off`,
  `diagnostics_startup_on`, `diagnostics_no_token`, `diagnostics_endpoint`,
  `diagnostics_sanitize`, `diagnostics_name_boundaries`, `diagnostics_word_names`,
  `diagnostics_no_logs`, `diagnostics_http_status`,
  `settings_share_diagnostics_default`),
  the tabbed config window (`config_tabs`, `config_tab_spacing`,
  `config_twitch_channel_tooltip`, `config_height_lock`),
  `config_shown_once OK resized_while_shown=[]` and the paid ledger's
  unreadable-file rename (`paid_ledger_bad_preserved`) and the settings file
  checks (`settings_cut_off_detection`, `settings_recovery_backup`,
  `settings_unknown_keys_kept`) next to
  the earlier required ones.
- Requires `UPGRADE_OK` in the `upgrade_*` logs (plus `custom_media_defaults`,
  `custom_media_not_written`, `effects_volume_release_preview`,
  `slots_sound_default`, `slots_sound_saved`,
  `interactions_toggles_default`, `interactions_toggles_saved`,
  `share_diagnostics_default`, `share_diagnostics_saved_off`,
  `obs_names_default`, `obs_names_not_written`, `obs_name_save_preserves`,
  `not_cut_off` and `saved_end_markers` in `upgrade_preserve`,
  `upgrade_turn_stream_off` and `upgrade_newer_keys`;
  `restart_effects_volume`, `restart_obs_names`, `restart_slots_sound` and
  `no_migration_backup` in
  `upgrade_preserve`; `migration_backup` and `restart_no_migration` in
  `upgrade_turn_stream_off`; `newer_keys_loaded` and `newer_keys_saved` in
  `upgrade_newer_keys`; `cut_off_detected` and `mid_line_cuts` in
  `upgrade_truncated`) and the
  `RSBOOT missing=` decision line in the `stale_cache_*` logs, on top of
  `run_upgrade.sh`'s own checks.
- Writes one log per step (`00-godot-version.log`, `01-isolation_check.log`,
  `02-laser_stress.log`, `03-smoke_all.log`, `04-upgrade_preserve.log` ...
  `12-stale_cache_no_godot.log`, `13-self_check.log`) to a new temp dir, or to
  `VERIFY_LOG_DIR` if set (must be empty). It ends with a summary: commit,
  Godot version, platform and each step's result. Exit code is 0 only if all
  thirteen steps pass;
  otherwise nonzero, and later steps are not run.

Like the tests themselves, it covers the nivek relay and Twitch startup only.
A pass does not show the app is fully offline (see **Scope** above). Linux
only; on Windows run the `run_smoke.ps1` commands below in the same order
(isolation check, laser stress, smoke test), stop at the first failure, and
report the results separately from Linux.

## Running on Windows (PowerShell)

```powershell
powershell -ExecutionPolicy Bypass -File tests\run_smoke.ps1 C:\Godot\Godot_v4.6.1-stable_win64_console.exe
$env:GODOT = 'C:\Godot\Godot_v4.6.1-stable_win64_console.exe'; .\tests\run_smoke.ps1

# laser stress
$env:SMOKE_SCENE = 'res://tests/laser_stress.tscn'; $env:SMOKE_MARKER = 'STRESS_OK'
.\tests\run_smoke.ps1 C:\Godot\Godot_v4.6.1-stable_win64_console.exe
Remove-Item Env:SMOKE_SCENE, Env:SMOKE_MARKER

# isolation regression check (from a checkout without nivek_relay.env)
$env:SMOKE_SCENE = 'res://tests/isolation_check.tscn'; $env:SMOKE_MARKER = 'ISOLATION_OK'
.\tests\run_smoke.ps1 C:\Godot\Godot_v4.6.1-stable_win64_console.exe
Remove-Item Env:SMOKE_SCENE, Env:SMOKE_MARKER
```

The laser stress prerequisites are the same as on Linux: use the wrapper, and
run `isolation_check` once from a checkout without `nivek_relay.env`. The
isolation check listens on `127.0.0.1` only. Windows Firewall normally doesn't
prompt for loopback, but this hasn't been tried on Windows.

The wrapper takes the same options and exit codes as on Linux. It isolates the
data dir by pointing `APPDATA` at a temp folder. Godot stores user data in
`%APPDATA%\Godot\app_userdata\Ridiculous Stream`. On timeout it kills the whole
process tree (`taskkill /T /F`).

> `run_smoke.ps1` hasn't been run yet. It was written on Linux without
> PowerShell available. Please report the first Windows run, pass or fail.

## Setup self-check

`tests/self_check.sh` (Linux, macOS) and `tests/self_check.ps1` (Windows) are
the one-command install check from [SETUP.md](../SETUP.md#5-self-check). They
print `PASS|FAIL|SKIP <check> <detail>` lines and
`self_check: PASS|FAIL (...)`; exit 0 when nothing failed, 1 otherwise (2 for
a usage error in the bash version).

```bash
tests/self_check.sh --godot /path/to/Godot_v4.6.1-stable_linux.x86_64
tests/self_check.sh --online            # also relay / Twitch reachability
tests/self_check.sh --auth              # also relay login + Twitch token validation
```

```powershell
powershell -ExecutionPolicy Bypass -File tests\self_check.ps1 -Godot C:\Godot\Godot_v4.6.1-stable_win64_console.exe
powershell -ExecutionPolicy Bypass -File tests\self_check.ps1 -Online
powershell -ExecutionPolicy Bypass -File tests\self_check.ps1 -Auth
```

Options: `--godot PATH` / `-Godot` (else `$GODOT`, then `godot4` / `godot` on
PATH; the ps1 also tries `godot_console`), `--online` / `-Online`,
`--auth` / `-Auth`,
`--no-godot` / `-NoGodot`, `--user-dir DIR` / `-UserDir` (default: Godot's
`app_userdata/Ridiculous Stream` for the OS), `--env-file FILE` / `-EnvFile`
(default `<repo>/nivek_relay.env`).

| Check | PASS when | Otherwise |
|---|---|---|
| `godot_binary`, `godot_version` | the binary runs and reports 4.6 (4.6.1 is what CI pins; another 4.6.x passes with a note) | FAIL |
| `class_cache` | `.godot/global_script_class_cache.cfg` exists and RSBoot's dry run (`RSO_BOOT_REPAIR_DRY_RUN=1`: no import, no restart, RS loads nothing) prints `RSBOOT missing=[]` | FAIL with the import command; SKIP (file exists, freshness unchecked) without a usable Godot |
| `data_dir` | `settings.tres` found (the folder `settings.ini`'s `data_dir` names, else user://) | SKIP when there is no user data yet; FAIL when `settings.ini` names a missing folder |
| `settings_file` | (only printed on failure) | FAIL when `settings.tres` is not an RSSettings text resource |
| `device_token` | set in `NIVEK_DEVICE_TOKEN`, `nivek_relay.env` or `settings.tres` (`RSNivekRelay` order; the source is named, never the value) | SKIP when a Twitch application is set (relay off); else FAIL |
| `twitch_app` | `RSSettings.is_twitch_app_setup()`: client ID, secret, redirect URL (blank = `http://localhost:18297`), redirect port | SKIP for a relay-only install (device token, no credentials); else FAIL naming what is missing |
| `twitch_ready` | `RSSettings.is_twitcher_setup()`: also a `broadcaster_id` | FAIL (press Connect with Twitcher once); SKIP without an application |
| `twitch_sign_in` | `user://auth.conf` holds a sign-in (a section with an access token and a non-zero expiry, as `RSTwitcher.cache_has_sign_in` checks) and no `twitch_sign_in_reset.pending` marker | FAIL; SKIP without an application |
| `relay_reachable`, `twitch_reachable` | `--online` only: the relay host (from the URL `RSNivekRelay` would use, `wss` probed as `https`) and `id.twitch.tv` / `api.twitch.tv` answer any HTTP status. No token is sent, so this is reachability, not a login. | SKIP offline; FAIL when nothing answers |
| `relay_auth` | `--auth` only: the relay WebSocket (URL as `RSNivekRelay._url()` resolves it) accepts the hello frame `RSNivekRelay._on_open()` sends (`{"type":"hello","token":<device token>,"since":<cursor>}`, `JSON.stringify`; the cursor is the overlay's saved `user://nivek_relay_cursor.txt`, read as `RSNivekRelay.read_cursor_file` does (else a complete `.tmp`; 0 without one), never written): a `ready` frame, or replayed `event` frames (nivek sends nothing before the token is authenticated, so event frames then a close / the 15 s timeout also pass; other frames alone don't). Events are counted and dropped; the socket is closed. | SKIP without `--auth`; FAIL with no device token, without Godot, on close 1008 "handshake failed" (token rejected), another close, no connection, frames without `ready` or an event, or no answer |
| `twitch_token` | `--auth` only: `GET https://id.twitch.tv/oauth2/validate` with the saved user token (`Authorization: OAuth`) answers 200; prints the login, the time left and the scope count (never the token, client ID or user ID). Never refreshes; no chat or Helix call. | SKIP without `--auth`, with no saved sign-in or a pending sign-in reset, or on 401 when the saved expiry has passed and the section's refresh token decrypts (in process, like the access token) to a non-empty value (normal; the overlay refreshes it when it connects; the refresh token is never printed, logged or sent, and cleared after the check). Twitcher always writes the `refresh_token` key, as an encrypted empty string when there is no refresh token (implicit flow, the default when `ridiculous_stream/twitch/publish` is on), so the key alone doesn't count; FAIL on any other 401 (revoked or invalid, or expired with an empty or undecryptable refresh token), another status, no answer, a token that can't be decrypted, a client ID that differs from `settings.tres` (compared in process), or without Godot |

Safety: values are only tested for presence (in awk / PowerShell helpers;
the bash version never holds a token in a shell variable), so no token,
secret, client ID or broadcaster ID is printed. It reads `settings.ini`,
`settings.tres`, `auth.conf` and `nivek_relay.env` and writes nothing there.
Godot runs with a throwaway `HOME` / `XDG_*` (bash) or `APPDATA` /
`LOCALAPPDATA` (ps1) and the relay env vars unset, so its user:// is empty.
The settings checks read the text of `settings.tres` (a key that is absent has
its default) instead of running the app, so they must be kept in step with
`RSSettings.is_twitch_app_setup()` / `is_twitcher_setup()`.

The `--auth` checks run in `tests/self_check_auth.gd`, a `SceneTree` script
the self-check copies into a throwaway project (a minimal `project.godot`, no
autoloads, file logging off) under the same throwaway `HOME` / `APPDATA`, run
with `--headless --path <throwaway> --script res://self_check_auth.gd`.
Twitcher stores the tokens in `auth.conf` AES-ECB-encrypted with the key in
`encryption_key.cfg` (`CryptoKeyProvider`), so a shell can't read them; the
helper decrypts in process (section `Auth-4293`, the `OAuthToken._identifier`
in `rs_main.tscn`, else the newest `User Access Token` section) without
`CryptoKeyProvider`, which would create a missing key file. It reads
`auth.conf`, `encryption_key.cfg`, `settings.tres`, `nivek_relay.env` and the
relay cursor read-only and prints only `RSO_SC <status> <check> <detail>`
lines, which the script forwards (the rest of Godot's output is dropped;
`RSO_SELF_CHECK_AUTH_LOG_COPY=<file>`, tests only, keeps a copy of it for the
leak scan below). Its input is env
vars only (`RSO_SC_CHECKS`, `RSO_SC_USER_DIR`, `RSO_SC_SETTINGS`,
`RSO_SC_ENV_FILE`, and your own `NIVEK_DEVICE_TOKEN` / `NIVEK_RELAY_URL`,
kept for this run only), so no value is on a command line.
`RSO_SELF_CHECK_TWITCH_VALIDATE_URL` (tests only) replaces the validate URL
with a loopback `http://127.0.0.1:<port>/...` or `http://localhost:<port>/...`
one and is ignored otherwise. nivek keeps one relay connection per streamer
(`overlayrelay.Registry.Add` closes the previous one), so running `--auth`
while the overlay is running disconnects it; it reconnects and replays, but a
live channel-point redeem or Turn Stream Off Power-up made in that gap is
replayed and runs no effect (redemptions and Turn Stream Off are live-only).
The gap is the time the helper is connected (it sends the overlay's saved
cursor, so only the unhandled backlog is replayed before `ready`; at most
`TIMEOUT_S`, 15 s) plus the overlay's reconnect delay.

Step 13 of `tests/verify_isolation.sh` (`run_self_check_step`, so CI runs it)
tests the bash version offline on throwaway user dirs holding fake sentinel
values: `ready` (every step done, split `settings.ini` layout with a space in
the path: exit 0, PASS for every offline check including the real
`godot_version` and `class_cache` on the checkout), `fresh` (nothing set: exit
1), `relay` (token in an env file only: exit 0, `twitch_app` SKIP),
`no_bc` (credentials, no broadcaster or sign-in: exit 1), `bad_godot` (exit 1,
`godot_binary` FAIL), `online` (`--online` against a fake `curl`: both
reachability checks PASS, no real request), and the `--auth` cases against
`tests/self_check_fake_server.gd` on 127.0.0.1 (a fake relay: the good token
gets an event and `ready`, the no-ready token two other frames and close 1000,
anything else close 1008; a fake
`/oauth2/validate`: the good token 200, anything else 401), with `auth.conf` /
`encryption_key.cfg` fixtures that script encrypts like Twitcher: `auth_ok`
(exit 0, both PASS, saved relay cursor 42), `auth_bad` (exit 1, relay
rejected, Twitch 401 for a revoked token that hasn't expired: FAIL),
`auth_expired` (exit 0, relay PASS from a cursor `.tmp` of 7, Twitch 401 for
an expired token with a refresh token: SKIP), `auth_expired_norefresh` (exit
1, Twitch 401 for an expired token with no refresh token: FAIL; the fixture
still has the `refresh_token` key, holding an encrypted empty string as
Twitcher writes it),
`auth_envfile` (token from an env file, relay PASS, `twitch_token` SKIP),
`auth_noready` (exit 1, the fake relay answers with frames that are neither
`ready` nor an event, then closes normally: `relay_auth` FAIL),
`auth_none` and `auth_no_godot` (FAIL without a token or Godot, nothing
sent). The fake server must have seen exactly those hello frames (`since` a
plain int, the fixture's cursor or 0, keys `since` / `token` / `type`) and
validate requests; it logs only whether a token matched. Each case that runs
the helper must have kept its raw Godot log (`RSO_SELF_CHECK_AUTH_LOG_COPY`). Without `--auth` both checks
SKIP (`ready`, `fresh`). Offline proof: fake `curl` /
`wget` / `nc` first on PATH must not be called outside `online`, the proxy
variables point at a closed port, and where unprivileged network namespaces
work (`unshare -rn`) the `fresh` case also runs with no network. Every line
must be in the PASS/FAIL/SKIP format, no sentinel may appear in any output,
in the helper's raw Godot logs or in what the fake tools and the fake server
were given, and the user dirs and env files (relay cursors included) must be
unchanged. `self_check.ps1` has no automated run (no Windows CI) and was
written without PowerShell available; please report its first Windows run.
On a Godot run past its watchdog it kills the process tree with `taskkill.exe`
under a local `Continue` preference (try/catch, exit code checked,
`Process.Kill()` fallback), so it can't throw under
`$ErrorActionPreference = "Stop"`; `-Godot godot` (a bare name, also in
`$env:GODOT`) is resolved on PATH with `Get-Command`.

## Upgrade and stale import cache tests

Every change must keep existing user settings across an update: no reset to
defaults, and a migration when the format or the location changes. These
cases prove it for the previous release's data and cover issue #48 (a stale
`.godot/` class cache after a pull).

`tests/run_upgrade.sh /path/to/godot CASE` (Linux, explicit binary path,
refuses on co1n and with `nivek_relay.env`). Same watchdog, log
(`SMOKE_LOG`), `SMOKE_KEEP_DATA` and exit codes as `run_smoke.sh`. Each run
gets a throwaway `XDG_DATA_HOME` (= `RSO_SMOKE_DATA_DIR`) under
`${XDG_CACHE_HOME:-~/.cache}`.

The fixture `tests/fixtures/upgrade_v1/` is the user data the previous release
wrote (44d70fa format, fake dummy values only; see its README): `settings.ini`
pointing at a separate data folder whose path has a space (the split layout),
`settings.tres` with the credentials and a set of non-default values,
`auth.conf`, `encryption_key.cfg` and `nivek_relay_cursor.txt`. The wrapper
copies it in before Godot starts. Nothing is blanked in memory: the overlay is
never started (so `RSTwitcher.start()` never runs; the fixture's blank
`redirect_url` now means `RSSettings.TWITCH_REDIRECT_URL_DEFAULT`, so its
Twitch setup is complete, `twitch_zero_setup_*`), `auto_connect` is off, and
its empty `nivek_relay_url` keeps the relay disabled; the scene pins the relay's
`nivek_relay.env` cache empty. `tests/fixtures/upgrade_v2/` holds only a
`settings.tres` (the `upgrade_v1` one plus the pre-rename Turn Stream Off keys,
see its README) for `upgrade_turn_stream_off`; its other user files come from
`upgrade_v1`. `tests/fixtures/upgrade_v3/` holds the `upgrade_v1` settings in
the format saved since the end markers (`settings_file_begin` first,
`settings_file_end` last, see `RSSettings.is_cut_off`) plus four keys from a
"newer version" and a comment line, for `upgrade_newer_keys`, and the same file
cut off between two properties for `upgrade_truncated` (see its README); its
other user files come from `upgrade_v1` too.

Cut-off detection: Godot's text loader accepts a `settings.tres` cut off
between properties, or inside a key name, and loads the missing keys as
defaults. Every save therefore writes `settings_file_begin = true` as the first
property and `settings_file_end = true` as the last (after every field and
every kept unknown key). A file with the begin marker and without the end
marker is cut off and handled like an unreadable one (kept, backed up, saves
refused, warning). Files without the begin marker (older releases, or a file
an older release re-saved) are never called cut off, and the check reads the
keys the loader set, so CRLF, a missing final newline and `;` comments don't
matter (smoke `settings_cut_off_detection`; cuts in the middle of a value,
which make Godot log a parse error, in `upgrade_truncated`'s `mid_line_cuts`).

| Step | CASE | What it does | Passes when |
|---|---|---|---|
| 04 | `upgrade_preserve` | Imports, stages the fixture, boots `tests/upgrade_check.tscn`, which waits for `RS.all_started`, changes a newer setting through the config window handler (real debounced save), then again and sends `NOTIFICATION_WM_CLOSE_REQUEST` to RS (close-request save), then sets the Discord invite field and presses Enter (`apply_discord_url`, direct save), re-reading `settings.tres` from disk (`CACHE_MODE_IGNORE`) after each. | Every fixture key has its fixture value in memory and on disk after all three saves (new fields may be added), except retired keys (`RETIRED_KEYS` in `upgrade_check.gd`, now `max_messages_in_chat` and `shut_down_stream_reward_enabled`): each must still be in the fixture (the old-format proof, logged as `UPGRADE retired_key <name> ...`; keys in `RETIRED_KEYS_FROM_V2`, i.e. `shut_down_stream_reward_enabled`, only in the `upgrade_v2` one) and gone from `RSSettings`, the file must load as `RSSettings` without being quarantined (`not_quarantined`), and all three saves drop the key (`retired_keys_dropped_debounced`, `retired_keys_dropped_close`, `retired_keys_dropped_discord`); `discord_url`, not in the fixture, loads as the default link and the field shows it, and the Enter save writes the new link; `thanks_position`, not in the fixture, loads as `bottom_center` with "Bottom center" selected and reads back as `bottom_center` after the saves (`thanks_position_default`, `thanks_position_save_preserves`); the Turn Stream Off Power-up toggle, not in the fixture, loads as false although the fixture has `kevin_channel_extras = true` and nothing is migrated, the fixture's OBS values show in the config window's (collapsed, secret) drawer fields and OBS is not connected (`turn_stream_off_defaults`), and the toggle is still false on disk after the saves (`turn_stream_off_saved_off`); the Interactions toggles, not in the fixture, load with the Effects ones (`beans_effect_enabled`, `grenades_effect_enabled`, `fart_effect_enabled`, `cheer_effect_enabled`) true and the Power-up ones (`mullion_beanz_power_up_enabled`, `jumpscare_enabled`) false although the fixture has `kevin_channel_extras = true`, the config toggles show it (`interactions_toggles_default`, also in `upgrade_turn_stream_off`), and the same holds on disk after the saves (`interactions_toggles_saved`); the Twitch app credentials drawer shows the fixture client ID, its secret field is secret and blank and says a secret is saved (`twitch_credentials_loaded`), Enter with blank fields keeps both credentials and every fixture value (`twitch_credentials_blank_keeps`), new dummy credentials (`PRESERVE_TWITCH_*`) are saved next to every other fixture value unchanged (`twitch_credentials_save_preserves`), the fixture's are entered back so the file ends as the wrapper expects (`twitch_credentials_restored`), and no line logged in the whole run (a `Logger` added at start) contains the fixture or test credentials (`twitch_credentials_not_logged`); zero hand-editing (M3 Task 2): the fixture's missing `redirect_url` loads blank, means `RSSettings.TWITCH_REDIRECT_URL_DEFAULT`, is never written to disk and the drawer shows it (`twitch_zero_setup_redirect_default`), the fixture's Twitch setup is complete with it (`twitch_zero_setup_complete`), a stubbed sign-in neither looks up the account nor replaces the fixture's `broadcaster_id` / `broadcaster_name` (`twitch_zero_setup_broadcaster_kept`), nivek's ready-frame identity (`RS.apply_relay_identity`, another account or the same one) fills, changes and saves nothing (`relay_identity_keeps_saved`), the credentials check's two client ID changes each cleared the saved sign-in and reached Twitcher's OAuthSetting at once (`twitch_zero_setup_client_switch`; the fixture's `auth.conf` has no section the token uses, so the byte check below proves nothing in it was touched), "Forget saved" clears the application in memory at once and the fixture's credentials are entered back (`twitch_zero_setup_forget_in_memory`), nothing logged contains them (`twitch_zero_setup_not_logged`); the custom media fields (M5), not in the fixture, load as `custom_media_copyright_agreed = false` and no entries, no `user://custom_media/` folder and no `custom_media/` folder in the fixture's data folder exists, and `RS.custom_media` uses `custom_media/` in the data folder from `settings.ini` with no legacy folder and no background move (`custom_media_defaults`), and after the three saves `settings.tres` holds no `custom_media` key (`custom_media_not_written`); the OBS scene / source names (`RSSettings.OBS_NAME_DEFAULTS`), not in the fixture, load as their defaults and the config drawer shows them (`obs_names_default`), the three saves write none of them (`obs_names_not_written`), and the overlay scene name saved through the drawer (Enter) is on disk next to every fixture value unchanged (`obs_name_save_preserves`); the config window's device token field shows the fixture token and the Twitch line the fixture login; no warning; `RSSettings.data_dir` is the folder from `settings.ini`. The wrapper then requires `settings.ini`, `auth.conf`, `encryption_key.cfg` byte-identical, the cursor unchanged or higher, no file deleted, no `settings.tmp.tres`, `settings.tres` rewritten (bytes differ from the fixture, and `UPGRADE saves_ok=N` with N >= 2 successful tmp + rename saves counted by `RSLoader.settings_saves_ok`; not an inode check, since ext4 can hand the second save's tmp file the inode the first save freed) and holding the fixture credentials and `discord_url = "https://discord.gg/fixtureUpgrade"`, no `SCRIPT ERROR`. `UPGRADE_OK` + `run_upgrade: PASS (upgrade_preserve)`. |
| 05 | `upgrade_turn_stream_off` | As 04 with `tests/fixtures/upgrade_v2/data/settings.tres` (check case `turn_stream_off_migrate`): the `upgrade_v1` settings plus the Turn Stream Off toggles as PR #66 saved them before the rename, i.e. the Power-up toggle under its old key (in `RSSettings.LEGACY_RENAMED_KEYS`) = true and the since-removed reward toggle `shut_down_stream_reward_enabled = true` (now a retired key); the other user files come from `upgrade_v1`. | Everything 04 checks, with the old key compared under its new name; `turn_stream_off_power_up_enabled` loads true and its config toggle is on, the old key is in `RSSettings.migrated_keys`, the retired reward key loads without error, is not migrated and has no config toggle, the OBS values show in the drawer and OBS is not connected (`turn_stream_off_migrated`); the retired-key checks (`retired_key_in_fixture`, `retired_key_gone`, `retired_keys_dropped_*`) cover `shut_down_stream_reward_enabled` here; after the saves the file holds `turn_stream_off_power_up_enabled = true` and not the old key (`turn_stream_off_saved_migrated`). The `twitch_credentials_*` checks run here too. Before the first save one verified copy of the staged file is kept as `settings.tres.pre-migration-<UTC time>` (`migration_backup`: the fixture's bytes, next to `settings.tres`, saving not blocked; 04 and 06 check that no such copy is made, `no_migration_backup`). The wrapper also greps the saved file for the new key and the three OBS lines, and that the old key and the retired reward key are gone, requires exactly one pre-migration copy byte-identical to the staged file, then runs the restart boot of 04 (`restart_no_migration`: nothing migrated again) and requires that there is still exactly that one copy. `run_upgrade: PASS (upgrade_turn_stream_off)`. |
| 06 | `upgrade_newer_keys` | As 04 with `tests/fixtures/upgrade_v3/data/settings.tres` (check case `newer_keys`), staged with CRLF line endings and without the final newline (the repo copy stays LF, `.gitattributes`). | Everything 04 checks, with the fixture's end markers and newer keys in `expected` (so each save is compared on them too); the file is not taken for a cut-off one (`not_cut_off`, every preserve-like case); the four newer keys load in file order with their values and the retired and renamed keys are not kept as unknown keys (`newer_keys_loaded`; 04 and 05 check `no_unknown_keys`); after all saves the reloaded file still holds them (`newer_keys_saved`), and the saved file has `settings_file_begin` right after the script line and `settings_file_end` as the last line (`saved_end_markers`, all preserve-like cases). The wrapper greps the saved file for the newer keys and that the retired key is gone, checks the markers, then runs the restart boot of 04 and checks a newer key is still there; no pre-migration copy. `run_upgrade: PASS (upgrade_newer_keys)`. |
| 07 | `upgrade_corrupt` | Same, with `settings.tres` = garbage text. | Save block on, one `settings.tres.unreadable-<UTC time>` next to it with identical bytes, the config window warning names the file and the backup, the debounced, close-request and direct saves are each refused (`settings_saves_refused` +1 each, `UPGRADE saves_refused=3`), `settings.tres` byte-identical, no defaults written anywhere, not reported as cut off (`not_cut_off`), no pre-migration copy, other files as in 04. |
| 08 | `upgrade_wrong_type` | Same, with a valid Gradient resource as `settings.tres`. | As 07. |
| 09 | `upgrade_truncated` | Same, with `tests/fixtures/upgrade_v3/truncated/settings_truncated.tres`: the `upgrade_v3` file cut off right after `nivek_device_token` (the wrapper checks it is a byte prefix of the full file, holds the begin marker and not the end marker). Godot's loader still loads it. | As 07, but reported as cut off (`cut_off_detected`: `RSLoader.last_load_cut_off` and `settings_cut_off`) and the warning says the file is "incomplete (cut off)". Then `mid_line_cuts`: an `RSSettings` with a few dummy non-default values is saved to a temp file in `user://`, and each line from the one after `settings_file_begin` to `settings_file_end` is cut inside its key, right after the `=`, right after `= `, in the middle of its value and before its last character, and the end marker's line also after each of its characters. Every cut fails to load or loads as cut off, never as a complete file, and both outcomes occur; the temp files are removed. Godot logs a parse error for each cut that fails to load. That is expected and allowed here: the wrapper fails a boot only on `SCRIPT ERROR` lines, as for 07. The wrapper and `verify_isolation.sh` also require the `UPGRADE mid_line_cuts OK` line. |
| 10 | `stale_cache_dry_run` | Copies the checkout (no `.git`, path with a space) after the normal import, removes `RSGoalUnlock` and `RSThanks` from `.godot/global_script_class_cache.cfg` and runs it with `RSO_BOOT_REPAIR_DRY_RUN=1`. | Exit 42 and `RSBOOT missing=[RSGoalUnlock, RSThanks] action=import+restart` (`action=error` if the binary reports `editor=false`); the cache file and RS untouched. |
| 11 | `stale_cache_repair` | Same scratch copy plus the fixture, real run (watchdog `UPGRADE_REPAIR_TIMEOUT`, default 300 s). RSBoot imports and restarts; the restarted process runs in its own session but keeps the stdout pipe, so the wrapper sees both. | In order: the decision line, `RSBOOT import exit=`, `RSBOOT repaired: restarting`, `RSBOOT ok ... after_repair=1`, `UPGRADE_OK`; first process exit 0; no `SCRIPT ERROR` from the `RSBOOT ok ... after_repair=1` line on; the classes are back in the cache; the 04 file checks. Non-editor build: exit 3, the error text, RS never started. |
| 12 | `stale_cache_no_godot` | Like 11 with `.godot/` removed from the copy, so the repair is a full import (watchdog `UPGRADE_NO_GODOT_TIMEOUT`, default 900 s). | As 11; the decision line lists the stripped classes and `RSMain` among many. |

In 11 and 12 the log shows `Parse Error: Identifier "RSThanks" not declared`
and similar `SCRIPT ERROR` lines (e.g. `Invalid access to property or key ...`
in `entry_beans.gd`, `pnl_user_stats.gd`) between
`RSBOOT repaired: restarting` and `RSBOOT ok ... after_repair=1`. They come
from the pre-restart process, which still loads the autoloads and finishes its
frame with the stale cache after RSBoot calls `quit()`. That is expected and
not checked; the restarted process (same stdout, new pid) must be clean.

The wrapper kills any Godot it started that is still alive at the end (pids
from the `RSBOOT` lines, checked against the binary).

Run one case, or all of `verify_isolation.sh`:

```bash
tests/run_upgrade.sh /path/to/godot upgrade_preserve
SMOKE_KEEP_DATA=1 tests/run_upgrade.sh /path/to/godot stale_cache_repair   # keep the temp dir
tests/verify_isolation.sh /path/to/godot
```

Windows: `tests\run_upgrade.ps1 GODOT CASE` runs `upgrade_preserve`,
`upgrade_turn_stream_off`, `upgrade_newer_keys`, `upgrade_corrupt`,
`upgrade_wrong_type`, `upgrade_truncated` and `stale_cache_dry_run` the same way
(`APPDATA` isolation, not run yet). The repair cases are Linux only: on
Windows the restarted process doesn't share the console output. By hand, in a
scratch copy of the checkout with a stripped cache and a throwaway `APPDATA`,
run the editor binary with `--path <copy>` and check that a second Godot
window opens after the import and the app starts normally.

`RSBoot` details: `classes/RSBoot.gd` header. Settings block details:
`RSLoader.quarantine_unreadable_settings` and README → Settings and local
data.

## How the smoke test works

- `tests/smoke_all.gd` runs as the main scene. Its `_ready` runs before
  `RSMain.start_everything()` resumes (that function awaits one frame first).
  `_ready` does two things:
  1. **Refuses to run** unless `OS.get_user_data_dir()` is inside
     `RSO_SMOKE_DATA_DIR`. You get `SMOKE isolation FAIL` and exit 1.
  2. **Stubs the network** in memory:
     - Clears the Twitch `client_id`/`client_secret` and `auto_connect`, so
       `RSTwitcher.start()` aborts.
     - Clears the relay token and url, and unsets the `NIVEK_*` env vars.
     - Pins the relay's `nivek_relay.env` cache empty, so the relay stays
       disabled.
- Features are triggered through their real entry points:
  - floating-menu handlers;
  - `RSCustom` command and reward functions;
  - `RSTwitcher.on_event(...)` with EventSub-shaped payloads;
  - `RSNivekRelay._on_message(...)` with relay JSON frames.
- Each check then waits on frames or timers and verifies state: body counts,
  gravity, visibility, playing audio, cursor file, settings file.
- A feature also FAILs if it raised a GDScript error, or an engine error with a
  GDScript backtrace, while running (via `OS.add_logger`).
- Users are resolved through an injected fake known user (`rso_smoke_user`), so
  no Twitch API lookups happen.
- `event_alerts` feeds EventSub `channel.follow`, `channel.raid` and
  `channel.subscribe` payloads into `RSTwitcher.on_event` with "Names on
  screen" off. For each one it asserts that exactly one new `CanvasLayer` in
  group `rs_event_alert` (`RSCustom.EVENT_ALERT_GROUP`) appears, with meta
  `event_kind` = `follow`/`raid`/`sub` and a child Label `lb_event_alert` whose
  text contains the user's name. It then waits for the alerts to free
  themselves, sets `RS.settings.event_alerts_enabled = false`, replays the three
  events and asserts that no alert spawns. Only nodes are checked, no pixels.
- `event_alerts_gift_bomb` fires 15 gifted `channel.subscribe` events in one
  frame. It asserts that at most `RSCustom.EVENT_ALERT_MAX_SLOTS` (4) alerts are
  live, that every `lb_event_alert` sits in a valid slot whose bottom fits the
  configured window height (`display/window/size/viewport_height`, not the
  64x64 headless viewport), and that the
  sfx was requested exactly once (`RS.custom.event_alert_sfx_plays`). Then it
  waits for the alerts to free themselves.
- `follow_alert_logging` feeds one EventSub `channel.follow` (names off) and
  captures the info lines printed meanwhile (the smoke logger's
  `capture_prints`). It asserts the follow-to-alert trace appears in order:
  `RSTwitcher` "Follow received", `RSCustom` "on_followed", `RSEventAlerts`
  "show_event_alert(follow) called", "banner added in slot 0", "sfx 'event_alert'
  play called: playing=…", then `RSCustom` "destructibles_names(…) called".
  With `event_alerts_enabled = false` a second follow must log "skipped:
  event_alerts_enabled is off" and no banner. None of these lines may contain
  the user id. It relies on `twitcher/logs/RSTwitcher`, `RSCustom` and
  `RSEventAlerts` being on in `project.godot`.
- `reward_cheer` fires EventSub `channel.channel_points_custom_reward_redemption.add`
  bodies titled `Cheer!` into `RSTwitcher.on_event`, with Kevin channel extras
  off (it is a generic reward). It checks the default title
  (`RSCustom.CHEER_REWARD_TITLE` / `RS.settings.cheer_reward_title`) and that the
  applause is ~5.04 s long (that length drives a real run). Runs are then
  shortened to 1 s with `RS.custom.cheer_seconds_override`. The first redemption
  must start one run (`RS.custom.cheer_plays`): a `CanvasLayer` in group
  `rs_cheer` (`RSCustom.CHEER_GROUP`) on `RSCustom.CHEER_LAYER`, below the
  jumpscare (128), not in the `UI` group, with five textured `Sprite2D`s and its
  `sfx_cheer` player playing. A second redemption during the run must be queued,
  a third dropped (`RS.custom.cheer_dropped`). The queued run must start after
  the first, never with two layers live at once, and both must free their layer.
  Only nodes are checked, no pixels.
- `reward_hydration` fires four EventSub redemptions titled `Hydration Check`
  (extras off, runs shortened to a fifth with `RS.hydration.seconds_scale`).
  The first shows one `CanvasLayer` (group `rs_hydration`, layer 97, below the
  speed lines, goal bar and alerts) with a full-viewport rect using
  `shaders/water_fill.gdshader`, ignoring the mouse and with nothing for
  `RSMain.get_all_control_nodes` to add to the `UI` group. Two redemptions wait
  and the fourth is dropped. The shader's `level`, sampled every frame, only
  rises to 1, holds, then only falls. The three runs never overlap and leave no
  layer behind. `hydration_stop`: `RSHydration.stop_now` mid-run removes the
  water at once, the stopped run doesn't count as finished, and the next
  redemption plays. Headless compiles no shader, so shader errors and the look
  need a run with a display (manual checklist in `docs/FEATURES.md`).
- `paid_dedupe` (extras on) feeds relay `power_up` and `extension` frames with
  an envelope `id`. Runs are counted with a probe entry added to
  `RS.custom.power_up_effects` / `extension_effects` for the check and removed
  afterwards. The same id twice runs once per kind
  (`RS.custom.paid_duplicates` + 1 each), and the same id string under the
  other kind is not a duplicate. Frames without an id are never deduped (both
  run). The handler's data carries `relay_event_id` and `relay_seq`. The real
  `test_beans` SKU sent twice with one id counts one duplicate, its beans flow,
  and the cursor still advances to the second frame's seq.
  `RS.custom.paid_seen` stays within `RSEffects.PAID_SEEN_CAP`.
- `relay_cursor_skip`: after a delivered frame, a frame with the same seq and
  one with a lower seq are skipped (no `power_up_redeemed` emit, `_last_seq`
  and the cursor file unchanged, `RS.nivek_relay.events_skipped` + 2). A higher
  seq is delivered and advances the cursor, and a frame with no seq is
  delivered without touching it. A fresh `RSNivekRelay` (cursor 0, like a
  first connect) delivers a seq-3 frame. That relay shares the cursor file, so
  the check rewrites it from `RS.nivek_relay` and checks it.
- `relay_cursor_ahead`: the saved cursor is ahead of the server's seq (DB
  restore, other nivek). The relay is offline, so a reconnect is simulated with
  `RS.nivek_relay._reset_connection_state()` (what `_on_open` does before the
  hello). With the cursor at 500 and `ready` received, live frames seq 6
  (power-up with a new id), 7 (cheer) and 8 (extension) are all delivered,
  `cursor_resets` goes up by 1 (the warning is logged in the same branch; the
  smoke logger doesn't capture info/warn prints) and the cursor and its file
  become 8. Re-sending 8 and 7 on the same connection is skipped
  (`events_skipped`). After a reconnect, replayed frames 7 and 8 before `ready`
  (at or below the cursor) are still skipped with no reset, and a live 9 after
  `ready` is delivered. After another reconnect the per-connection high-water
  is cleared, so a live 4 after `ready` is treated as a server behind us (reset,
  delivered), not as a re-sent frame. Last, with the cursor at 500 again, a
  reconnect, `ready` and a live seq exactly equal to the cursor (500): it is
  delivered, `cursor_resets` goes up by 1 more and the cursor and file stay
  500 (field `live_equal_cursor_delivered`, appended; the earlier fields
  report the cases before it). Cursor, file and connection state are restored
  afterwards.
- `relay_cursor_tmp`: `RSNivekRelay.read_cursor_file` / `write_cursor_file`
  with temp paths in the throwaway data dir. Reads: main valid + partial tmp
  (no trailing newline) gives main; main missing, empty or garbage + complete
  tmp gives tmp; a complete larger tmp beats main, a smaller one doesn't; both
  missing (or only a partial tmp) gives 0. Writes leave `"<seq>\n"` in the file
  and no tmp behind, including a second write over the existing file (the path
  that needs remove-then-rename on Windows; Linux renames over it directly) and
  a write over a leftover partial tmp. Then, on the real cursor file:
  `_persist_cursor` leaves no tmp, and a fresh relay's `_load_cursor` next to a
  leftover complete tmp (same value) resumes from it and folds the tmp away.
- `settings_tmp_fallback_only`: `RSLoader.load_settings` with `settings.tres`
  and `settings.tmp.tres` in the throwaway data dir: a main file that loads
  always wins over the tmp, whether the tmp has the same mtime, a newer one
  (1.2 s wait, since modified times have 1 s resolution) or is truncated but
  still loadable (it loads as cut off, `RSSettings.is_cut_off`); the tmp is
  used only when the main file is unreadable (garbage text) or missing, and
  never when it is cut off itself (main unusable next to the cut-off tmp:
  nothing is loaded). `RS.settings` is untouched and `save_settings`
  restores the file. The save-side rename retry
  is not covered: forcing the move to fail behaves differently per OS.
- `settings_retired_max_messages`: an old-format `settings.tres` written to a
  temp file in the throwaway data dir, holding the retired
  `max_messages_in_chat = 100` between other non-default values, is loaded
  with `ResourceLoader.load(..., CACHE_MODE_IGNORE)`. It must load as
  `RSSettings` with no error or warning logged on the main thread during the
  load (the smoke logger's `capture_all`, which also sees warnings and engine
  messages without a script backtrace), keep every other value, have no
  `max_messages_in_chat` property (script or instance), and a save of it must
  drop the key and reload with the same values. `RS.settings` and
  `settings.tres` are not touched; the boot path on such a file is
  `upgrade_preserve`.
- `settings_retired_shut_down_stream_reward`: the same check for the retired
  `shut_down_stream_reward_enabled = true` (the removed `Shut down stream`
  Channel Points reward toggle); the boot path on such a file is
  `upgrade_turn_stream_off` (the `upgrade_v2` fixture holds the key).
- `settings_turn_stream_off_migration`: a temp `settings.tres` with the
  Turn Stream Off Power-up toggle under its pre-rename key (=
  true, see `RSSettings.LEGACY_RENAMED_KEYS`), the OBS fields and the
  retired `shut_down_stream_reward_enabled = true` loads with
  `turn_stream_off_power_up_enabled` true, only the old key in
  `migrated_keys`, the OBS fields unchanged and no reward property; a save
  writes only the new key (reloaded: still true) and drops the retired one. A file holding both keys keeps the new key's
  value in either order; a file with neither loads false with nothing
  migrated. `RS.settings` and `settings.tres` are not touched; the boot path
  is `upgrade_turn_stream_off`.
- `settings_recovery_backup`: `RSLoader.backup_unusable_settings_before_recovery`
  (run by `RSMain.load_settings` when `settings.tres` is unusable but a
  complete `settings.tmp.tres` was loaded) on a fresh `RSLoader` and a temp
  `settings.tres` in a folder of the throwaway data dir: a verified
  `settings.tres.unreadable-<UTC time>` copy, saves not blocked, the file
  unchanged, a second call reuses the copy; a copy cut short halfway
  (`backup_copy_fail_for_test`) leaves no backup and no
  `settings.tres.partial-*` file and blocks saving; a partial file left by an
  earlier crash is removed by the next backup; no file: nothing to keep.
  Backups are written as `<file>.partial-<tag>-<UTC time>`, verified, then
  renamed (`RSLoader._backup_settings_copy`). `RS.loader` and `RS.settings`
  are not touched.
- `settings_cut_off_detection`: `RSSettings.is_cut_off` on temp files in the
  throwaway data dir, made from one `ResourceSaver` save of an `RSSettings`
  with a few non-default values (it must hold `settings_file_begin` right
  after the script line, `settings_file_end` last and a final newline). The
  file loads as complete with those values as saved, with CRLF line endings,
  without the final newline, with both, with `;` comment lines (one after the
  end marker, unterminated) and with a key hand-added after the end marker. The
  same file without the two markers (older releases, or a file an older release
  re-saved) loads as not cut off, complete or cut at any line boundary. Cut at
  every line boundary between the markers (LF and CRLF) it loads as cut off.
  Cut inside the key of each line from the one after the begin marker to the
  end marker's own line (half the key, the whole key, the key and its space;
  every line there must be a one-line `key = value`) it loads as cut off too,
  with no error: Godot reads end of file before the `=` as the end of the
  section. Only cuts that load without an error are made here, because this
  runner fails a feature on any error with a GDScript backtrace and Godot logs
  a parse error for a cut after the `=` (inside a value, a string, the end
  marker's `true`). Those cuts are checked by `upgrade_truncated`
  (`mid_line_cuts`, step 09). `RS.settings` and `settings.tres` are not
  touched; the boot paths are `upgrade_truncated` and `upgrade_newer_keys`.
- `settings_unknown_keys_kept`: a temp old-style `settings.tres` with nine
  keys `RSSettings` doesn't declare (a string with quotes, a backslash, a
  newline and non-ASCII letters, a typed array, a nested dictionary, int,
  float, bool, `Vector2`, `PackedStringArray`, `StringName`), the retired
  `max_messages_in_chat` and the pre-rename Turn Stream Off key loads with
  nothing logged on the main thread, `unknown_keys()` lists exactly the nine
  in file order (the retired key is ignored, the renamed one migrated), and a
  save writes each back before `settings_file_end` (the last line) with the
  same value on reload, drops the retired and the old key (the new key holds
  its value); saving the reloaded file again gives the same property lines.
  `RS.settings` and `settings.tres` are not touched; the boot path is
  `upgrade_newer_keys`.
- `thanks_position_spelling`: the project uses the US spelling "center". The
  thanks position option reads "Bottom center" / "Lower right"; no text the
  config window shows (titles, labels, buttons, placeholders, tooltips, option
  items, internal children included) and no project file (`.gd`, `.tscn`,
  `.tres`, `.md`, `.sh`, `.ps1`, `.cfg`, `project.godot`; `addons/` and `lib/`
  skipped as third-party) has the British spelling. The test builds that
  word at run time so it doesn't match itself. The label text was never
  stored: `thanks_position` holds the preset key (`bottom_center` /
  `lower_right`), so nothing is migrated. Old-format probe files (key absent,
  each preset key, and a hand-typed British-spelled key no release wrote)
  load to the same preset, option index and label, and screen region, and
  keep their other value. Temp file in the throwaway data dir; `RS.settings`
  is not touched. The boot path on the old fixture is `upgrade_preserve`
  (`thanks_position_default`, `thanks_position_save_preserves`).
- `user_list_no_summary`: re-runs the launch populate of the settings user
  list (`pnl_rs_user_list.populate_user_button_list`, which sorts with
  `sort_by_points`) with three in-memory users and `RS.summary_mng.summary`
  set to null, as it is before "Save & Start Overlay". No error may be logged
  (no "Invalid access to property or key 'user_interactions' on a base object
  of type 'Nil'"), `get_user_current_interactions` returns null, and
  `sort_by_points`/`sort_by_messages` fall back to the all-time
  `global_interactions` (higher first, reversed with the order toggled; the
  populated list comes out in that order). Then, with a test summary,
  `get_user_current_interactions` returns
  `summary.user_interactions.get(user_id, null)` as before and the sorts use
  the points and messages as before. Restores the summary, the known users
  and the list. No saved user files are read or written.
- `user_list_sort_fallback`: five in-memory users (two tied on all-time
  points and messages, one without `global_interactions`, one with all-zero
  `global_interactions`, so two ties at zero). With `RS.summary_mng.summary`
  null, `sort_by_points` sorts by all-time `global_points` and
  `sort_by_messages` by all-time `messages_count`, higher first with
  `ascendent` true and lower first with false, ties always by username
  ascending (then `user_id`) in both directions. Checked on the comparators
  (full expected order for both sorts and both directions, every pair a
  strict order, a null entry and an entry with no user compare as 0 with an
  empty name and log nothing) and on the real list (populate, the right-click
  `order_ascendant` toggle, switching to the messages sort). Then, with a
  test summary whose per-stream order differs from the all-time one, both
  sorts use the per-stream values exactly as before (equal values compare
  false both ways, no username tiebreak). Restores the summary, known users,
  list, `sort_func` and `order_ascendant`.
- `chat_panel_removed` (after `menu_panel_toggles`): the removed on-screen
  chat panel left nothing behind: no `pnl_chat` / `split_chat` node, no
  `RS.pnl_chat`, no floating menu button, none of its files. The panels
  sub-menu lists only settings and summary, and the settings panel is a
  full-rect child of `RS`. `upgrade_check.gd` has a check of the same name in
  the preserve-like cases: a `settings.tres` from a version with the panel
  boots without it and keeps `chat_notifications_enabled`.
- `paid_dedupe_cheer`: binds `RS.custom.on_cheered` to `RS.nivek_relay.cheered`
  for the check only (in smoke the cheer source is twitcher) and feeds anonymous
  relay `cheer` frames. The same id twice runs once (`paid_duplicates` + 1, the
  data carries `relay_event_id`/`relay_seq`), two cheers without an id both run,
  and a cheer reusing a power-up's id string is not a duplicate. Then cheers
  have their own seen-set: a power-up id is recorded in `paid_seen`, 300
  distinct cheer ids are fed to `on_cheered` directly, and the power-up id is
  still in `paid_seen` (which didn't grow, and holds no `cheer:` keys) and a
  re-send of it is still a duplicate, while `RS.custom.cheer_seen` holds
  exactly `RSEffects.PAID_SEEN_CAP` (256) with its oldest ids evicted (fields
  appended after the original ones).
- `relay_redemption`: channel-point redemptions through the nivek relay.
  `RS.redemption_source()` is twitcher with no device token (RSCustom and
  RSSummaryMng bound to it only); with a dummy token and relay URL (no socket
  opened) it is the relay and `RS.rebind_redemption_source()` (run twice)
  moves both consumers there. A `redemption` frame in nivek's exact payload
  shape gives the same `RSTwitchEventData` fields as RSTwitcher builds from
  the equivalent Twitch body, runs a probe reward entry once and counts once
  in the smoke user's summary; a Twitch EventSub redemption meanwhile runs and
  counts nothing (no double firing). Frames with missing, null or wrongly
  typed fields emit `""` / 0 defaults without errors, a non-object payload is
  dropped, and the cursor passes every frame. With the token cleared it is
  back on twitcher and the Twitch redemption runs. Replay and dedupe (while
  the relay is the source): a redemption replayed before `ready`, one flagged
  `replay` and a live one whose `ts` is 600 s older than the newest relay
  event run nothing (`redemptions_skipped` + 3; `redemption_stale_reason`
  also checked directly, a direct-Twitch event is never refused), are each
  counted once in the summary, and the cursor (memory and file) passes each.
  The id from the first frame and the replayed id resent live run nothing
  and aren't counted again (`RSCustom.redemption_duplicates` and
  `RSSummaryMng.redemption_duplicates` + 2), the cursor still advances; both
  ids are in the paid ledger file (`"seen"` → `"redemption"`), and a fresh
  RSCustom loading a copy of it skips the id (restart after a crash). An
  empty id runs every time; a ledger file without `"redemption"` and a
  summary without `counted_redemption_ids` load with none. Last, a relay redemption
  from an unseen viewer adds no names to `RSDiagnostics.collect_names()`
  (the relay registers none). `startup_before_start` / `startup_after_start`
  also check the redemption consumers are unbound before Start and on
  twitcher after it, and that the follow consumer and RSMain's follow router
  are unbound before Start and wired after it, with subs and raids bound to
  RSMain's sub / raid router (`_follow_router_wired`, `_sub_raid_router_wired`),
  and the relay's identity hook is wired only at Start.
- `relay_follow`: follows through the nivek relay, the same way as
  `relay_redemption` (alerts and "Names on screen" off for the check, so
  nothing renders; `RSCustom.follow_alerted` counts follows that went on to
  their alert). `RS.follow_source()` is twitcher with no device token,
  `RSCustom.on_followed` is bound only to `RS.followed`, the router to both
  sources, and subs and raids to RSMain's sub / raid router; with a dummy
  token and relay URL
  and a ready frame confirming every type it is the relay, with no rebind. A
  `follow` frame in nivek's exact payload shape gives the same
  `RSTwitchEventData` fields as RSTwitcher builds from the Twitch body (relay
  ids set) and is alerted once; Twitcher's copy meanwhile pairs with it and
  is dropped (`RS.follow_cross_dupes`). Relay `subscribe` and `raid` frames
  are counted once, `sub_gift` and `resub` count nothing and emit no follow,
  the cursor passes them, and Twitcher's copies of the sub and raid are
  dropped (`RS.sub_raid_cross_dupes` + 2). A follow replayed before `ready` is dropped by the
  router; a follow flagged `backfill` and one 600 s older than the newest
  relay event show nothing (`follow_skipped` + 2; `follow_stale_reason` also
  checked directly), and the cursor (memory and file) passes each. The ids
  again show nothing (`follow_duplicates` + 3; the dropped replay's id is not
  in the ledger); they are in the paid ledger (`"seen"` → `"follow"`), a
  fresh RSCustom on a copy skips them, a ledger without `"follow"` loads with
  none, and an empty id is never a duplicate. Malformed frames (non-object
  payload, no viewer name) are dropped (`follow_invalid`, no signal),
  wrongly typed fields next to a name read safe defaults, and the cursor
  passes every frame. With the token cleared it is back on twitcher and a
  Twitch follow is alerted again; a relay follow is then dropped by the
  router.
- `relay_follow_gating`: ownership of follows from the ready frame's
  `enabled_subscription_types` (nivek PR #315), dummy token and relay URL, no
  socket. Each scenario is an offline reconnect plus a ready frame
  (`_relay_ready`), then the follow is sent from both sources (a live relay
  frame with a fresh id and the same Twitch EventSub event); it is alerted
  once, from the expected owner (`RS.follow_source`, `RS.follow_routed`).
  Every type listed: relay (a sub and a raid from both sources counted once,
  from the relay). Only `channel.follow`: relay. Every type but
  `channel.follow` (a 403 on it), no field (older nivek, dbbad0e), an empty
  list, a string or junk entries: Twitcher
  (`parse_enabled_subscription_types` also checked directly). Lifecycle:
  `enabled_subscription_types()` reports the list sorted; after
  `_on_closed`, after a reconnect before `ready`, and with the relay
  unconfigured, follows are Twitcher's and the list is empty.
- `relay_subscriptions_frame`: live
  `{"type":"subscriptions","enabled_subscription_types":[...]}` frames, dummy
  token, no socket, relay ready with every type. Revoking `channel.follow`
  puts follows on Twitcher at once (the next follow from both sources is
  alerted once from Twitcher), `enabled_subscription_types_changed` fires
  once; every type again puts them back on the relay. Neither frame moves the
  seq, the cursor (memory and file), `_conn_seq`, `_newest_ts`, ready or the
  held replay. The same set again is applied without a change signal; no
  field or a string is ignored (`subscriptions_invalid`). Before `ready` a
  frame is stored but Twitcher keeps follows; a ready frame without the field
  keeps that set, one with the field replaces it.
- `relay_follow_handover`: cross-source pairing and handover of follows
  (`RSMain._route_follow`, `_sync_follow_owner`, `_hand_over_follows`); every
  scenario shows the follow exactly once (captured from `RS.followed`) and,
  except in the `relay_first_*` cases below, no relay copy is refused by
  `RSCustom`. Twitcher's copy before `ready`, the
  relay's after: relay copy dropped (`follow_cross_dupes`). The relay's copy,
  a revocation, Twitcher's copy: Twitcher's dropped. Two different follows
  from the relay as owner (Twitcher's copies dropped) and two follows by one
  user from Twitcher as owner all fire. The relay's pre-ready backlog copy,
  `ready`, then Twitcher's copy: shown as Twitcher's (`follow_rescued`).
  Twitcher's copy before `ready` and the relay's backlog copy, either order:
  once. Twitcher's copy dropped while the relay owned follows, then the relay
  closes (shown at once, `follow_handed_over`; its replayed copy after the
  reconnect dropped), or a revocation with the relay never sending its copy
  (shown at once; enabling and revoking again shows nothing more; the late
  relay copy dropped), or a reset without a signal (the replayed copy's
  arrival hands over first), or the handover skipped on purpose (the
  replayed copy rescues Twitcher's stored copy). The relay's live copy
  dropped while `channel.follow` was missing, then a `subscriptions` frame
  adds it: the relay's copy shown, Twitcher's later copy dropped. The relay
  owns follows, Twitcher's copy waits (dropped), then the relay's copy is
  stale (> 60 s behind the newest relay event) or flagged `backfill`:
  Twitcher's copy is alerted instead (`follow_swapped`), carrying the relay
  envelope id; another live relay copy of the follow is dropped against it,
  and the same envelope after the window is refused as a duplicate
  (`follow_seen`), so one alert in all. The reverse order
  (`relay_first_stale` / `relay_first_flagged`): the relay's stale or
  flagged copy first is passed on and refused by `RSCustom` (its id
  recorded, no alert), Twitcher's later copy pairs with it and is alerted
  (`follow_rescued`), a further relay copy is dropped and the same envelope
  again refused, so again exactly one alert. With a live relay copy instead,
  the relay's copy is passed on (no swap). `_begin()`
  clears the dedupe memory (`RS.clear_follow_dedupe`) so no check pairs with
  an earlier one's events.
- `relay_identity`: the streamer's identity from nivek's ready frame, with
  only a dummy device token (Twitcher not running).
  `parse_broadcaster_identity` keeps a digits id (string or number) and a
  valid login (lowercased), junk reads `""`; `RSMain.fill_blank_broadcaster`
  fills only blanks, the name only with the id or next to the same saved id.
  A ready frame fills blank `broadcaster_id` / `broadcaster_name` in memory
  and on disk with every other stored setting unchanged; a later ready frame
  naming another account changes nothing; missing, empty or junk fields fill
  nothing, emit nothing and leave the relay ready; a login without an id
  fills nothing.
- `relay_sub_raid`: all seven kinds through the relay and RSMain's sub / raid
  router, dummy token, no socket, Twitcher not running. With every type
  confirmed, a cheer, redemption, follow, subscribe, sub_gift, resub and
  raid in nivek's payload shapes are each delivered once from the relay
  (fields as the Twitch bodies; sub and raid alerted and counted). The same
  sub, raid, gift batch and resub from both sources (either order), and a
  cheer, redemption and follow from both: once each. Two gifted subs to one
  viewer and one raider twice (distinct envelope ids), alone and with
  Twitcher's copies interleaved, before or after: each shown; two identical
  gift batches both pass; a re-sent envelope is dropped
  (`sub_raid_id_dupes`); Twitcher alone shows its repeats. Transitions:
  Twitcher's copy before `ready` plus the relay's backlog copy: once; a
  revocation after the relay's copy drops Twitcher's; Twitcher's copy dropped
  while the relay owned raids is handed over when the relay closes and its
  replay is dropped; a stale relay copy gives way to Twitcher's waiting copy;
  a stale or flagged relay copy alone is not shown (`sub_raid_refused`). With
  alerts on, a relay gift batch and resub spawn no alert layer, a subscribe
  one. Malformed payloads are dropped (`sub_raid_invalid`), an anonymous gift
  is kept, string numbers are read, and the cursor passes every frame.
- `relay_follow_key`: follows keyed by Twitch's `followed_at`
  (`RSMain.follow_dedupe_key`). Two follows by one user (different
  `followed_at`): the relay's first one in the backlog, `ready`, the relay's
  live second one, then Twitcher's copies of both: passed on second, first.
  One follow from both sources: shown once, nothing left remembered. Keys are
  the same for both payload shapes; empty, blank or missing `followed_at`
  gives `follow:<user>`; login / name fallback; `""` when nobody is named.
- `summary_cheer_dedupe`: `RSSummaryMng._on_cheered` counts a relay cheer's
  bits once per envelope id (`cheer_duplicates` + 1 for the repeat); cheers
  without an id always count. The counted ids are saved with the summary
  (`counted_cheer_ids`) and come back on load; an older summary without the
  key loads with none.
- `relay_power_up_jumpscare` / `relay_extension_jumpscare_woman` (extras on;
  the SKU doesn't need them)
  each send one frame and wait for the face to show (1 s) and hide (2.5 s).
  Both go through `RS.custom.jumpscare_queue`, so the second shows ~0.35 s
  after it is sent (the 0.3 s gap after the first one's hide, plus the 0.05 s
  audio lead), well inside its 1 s wait.
- `paid_jumpscare_queue` (extras on): shows are shortened to 0.2 s with
  `RS.custom.jumpscare_seconds_override` (the gap stays real). Both paid
  entries use `jumpscare_queue`, are paid and have no `max_age_s`. A power-up
  then a SKU jumpscare (different ids) sent back to back: the second waits
  (`waiting_count()` 1), there are exactly two shows, show/hide alternate
  (never overlapping), the scream is stopped at each hide, and each hide ->
  next show is at least `RSCustom.JUMPSCARE_GAP_S` (the real gap is that plus
  the 0.05 s audio lead, which absorbs the one-frame polling slack). A burst of
  `JUMPSCARE_QUEUE_CAP` + 2 alternating kinds drops nothing (paid): one runs,
  cap + 1 wait (`jumpscare_queue.over_cap` + 1, `dropped` unchanged), and all
  cap + 2 play with the same gap and alternation rules.
- `effect_cooldown` (extras on): every shipped entry (and Cheer!) has
  `cooldown_s` 0. A probe entry with `cooldown_s` 1 on a fresh non-paid
  `RSEffects` table (paid entries refuse a cooldown), called through
  `RSEffects.run`: runs, an immediate trigger and one at 0.4 s are skipped
  (`cooldown_skips` 1, 2, `RunResult.ON_COOLDOWN`), one at >= 1.1 s runs
  (skips don't extend the window), and one right after that is skipped again.
- `effect_fifo_policy`: probe tables not wired to any handler, called through
  `RSEffects.run`. Cosmetic entry, cap 2, `max_age_s` 0.5: four triggers ->
  one runs, two wait, the fourth is dropped (`dropped` 1); they run in order
  `[1, 2, 3]`, one at a time. With 0.8 s runs, a second trigger goes stale and
  is skipped (`stale` 1). A paid entry: `max_age_s` 0.5 is refused (through
  `use_queue` and set directly; it stays 0 and the expected "max_age_s
  refused" errors are consumed by the check, any other error fails it), and a
  trigger that waited 0.8 s still runs (`stale` 0).
- `paid_over_cap_kept` (extras on): shows shortened to 0.2 s. A burst of
  `JUMPSCARE_QUEUE_CAP` + 2 power-up jumpscares with distinct ids: one runs and
  cap + 1 wait; nothing is dropped (`jumpscare_queue.dropped` and
  `RS.custom.paid_released` unchanged, `jumpscare_queue.over_cap` + 1), every
  id stays in `RS.custom.paid_seen` and every scare plays. Re-sending the last
  one afterwards is a duplicate (`paid_duplicates` + 1) and plays nothing.
- `paid_ledger_file`: `RSPaidLedger.read_file` / `write_file` on temp paths in
  the throwaway data dir. Missing, garbage, truncated or non-object main ->
  empty (warning, no error); a valid main -> its content; a complete tmp next
  to it wins (newest write), a truncated tmp is ignored; malformed parts are
  dropped. A write parses back the same and leaves no tmp, also over an
  existing file (the Windows remove-then-rename path). An event survives the
  JSON round trip (`RSTwitchEventData.to_persist_dict` / `from_persist_dict`,
  ints stay ints, `relay_replay` set on the way back).
- `paid_ledger_bad_preserved` (required by `tests/verify_isolation.sh` step
  03): an unreadable main ledger is renamed, never overwritten. Corrupt main
  with no tmp: reads empty, the main is renamed to `<main>.bad` with its bytes
  unchanged, and a following `write_file` makes a new valid main without
  touching the `.bad`. A second corrupt main goes to `<main>.bad.1` (the
  `.bad` is kept); a corrupt main next to a truncated tmp is still renamed
  (`.bad.2`). A corrupt main next to a complete tmp (the tmp is used), a
  missing main and a valid main rename nothing. Linux/macOS only: a main with
  permissions 0 (can't be opened) is moved to the next free name with its bytes
  intact; skipped on Windows or when the open still works (e.g. as root).
- `paid_ledger_save_blocked`: an unreadable ledger that can't be moved aside
  (every free name, `.bad` and `.bad.1` .. `.bad.99`, taken) reads empty with
  `"save_blocked"`, and a fresh `RSCustom` loading it writes no ledger all
  session (`paid_ledger_saves` stays 0, `paid_ledger_saves_blocked` counts the
  load's write and the one after a new id), so the file keeps its bytes; the
  id is still deduped in memory. With a free `.bad` name, and for a readable
  file, there is no `"save_blocked"`.
- `paid_ledger_restart`: `RS.custom` pointed at temp ledger paths. A
  power-up's id is in the ledger file when its effect starts (a probe entry
  reads the file from inside its run) and a cheer's id right after
  `on_cheered`; a fresh `RSCustom` loading that file skips both re-deliveries
  as duplicates and runs nothing. With one scare showing and two waiting, the
  file lists exactly the two waiting ones in order; once the queue drains it
  lists none. A fresh `RSCustom` loading the saved list restores both into its
  `jumpscare_queue` in their old order with `relay_replay` set
  (`paid_restored` 2); the first starts at once and the file then lists only
  the second, then none; a re-send of a restored id is a duplicate. A corrupt
  ledger loads empty and is rewritten valid.
- `effect_queue_watchdog`: probe queue (watchdog 0.5 s, gap 0.1 s) not wired
  to any handler. An effect that awaits a signal that never fires is abandoned
  after ~0.5 s (the next entry starts 0.5-1.5 s after it, `timeouts` 1, one
  "did not return" error consumed by the check). Emitting that signal while
  the next run plays (late return) doesn't release it: the third entry still
  waits. Two more entries then run in order, one at a time, and their watchdog
  timers firing after they finished change nothing (`timeouts` stays 1,
  queue idle). Also checks the default `watchdog_s` is
  `RSEffects.QUEUE_WATCHDOG_S`.
- `watchdog_abort_jumpscare` (extras on): the real `jumpscare_queue` with
  `watchdog_s` shortened to 1.5 s; both paid jumpscare entries have an abort
  hook (`Entry.abort`). A power-up scare shown for 2.3 s
  (`jumpscare_seconds_override`, then set to 1.0 s for the next one) hangs
  past the watchdog while visible, and a SKU scare (different id) waits behind
  it. When the watchdog fires (`timeouts` + 1, one "did not return" error
  consumed by the check), the abort hook (`RSCustom.abort_jumpscare`) hides the
  face and stops the scream (`jumpscare_queue.aborts` and
  `RS.custom.jumpscare_aborts` + 1). The waiting scare then shows, at least
  `JUMPSCARE_GAP_S` after the abort. The abandoned scare's own timer fires
  (~2.35 s) while the newer one is showing (~1.85-2.85 s): the face stays up
  every frame until 0.2 s after that (generation check). The newer scare then
  hides normally and is not aborted (2 runs, 1 timeout, 1 abort). The
  watchdog and the override are restored.
- `paid_cooldown_refused`: every shipped power-up / SKU entry is paid with
  `cooldown_s` 0. On a probe paid entry `cooldown_s = 1.0` is refused (stays
  0, exactly one "cooldown_s refused" error, consumed); setting 0 raises
  nothing; a non-paid entry accepts 1.0; two back-to-back triggers on the paid
  entry both run (`RunResult.STARTED`).
- The slots checks feed nivek relay `slots` frames (the nivek PR #287 payload,
  with a fresh `created_at`) into `RSNivekRelay._on_message`, like
  `relay_ready_and_cursor`, so there is no network and the cursor file is the
  one in the throwaway data dir. Runs are shortened with
  `RS.custom.slots_seconds_scale = 0.2` (a win ~1 s, a loss ~0.7 s), and every
  check waits until no `rs_slots` layer is left before it reports.
  - `slots_win` / `slots_lose`: one spin starts one run (`RS.custom.slots_runs`):
    a `CanvasLayer` in group `rs_slots` (`RSCustom.SLOTS_GROUP`) on
    `RSCustom.SLOTS_LAYER` (102, below the jumpscare), metas `slots_result`,
    `slots_symbols` (the 3 symbols sent) and `slots_spin_id`, every Control
    ignoring the mouse and none in `UI`. After the reels stop the panel is
    inside the viewport, anchored top-right at `RSCustom.slots_inset()` (the
    57.6 px margin or the win glow's overflow, whichever is larger: (144, 64.8)
    at fit 1), and shows `RsoSmokeUser won!` / `+200 coins` (gross payout 200
    on a bet of 10, as in nivek's chat) or `RsoSmokeUser` / `-10 coins`. Size:
    `RSCustom.SLOTS_SCALE_UP` is 2.4, the panel is 480x216 (200x90 x 2.4),
    times the fit-to-viewport scale (tiny in the headless window). Sound, by counters only (no audio driver needed):
    `slots_spin_sfx_plays` + 1 on both, `slots_win_sfx_plays` + 1 on a win and
    unchanged on a loss, and the `sfx_slots_spin` player has a stream (i.e.
    `local_res/slots/spin.ogg` loaded; on a win `sfx_slots_win` too). Both
    players have `volume_db` = `RSCustom.SLOTS_SFX_VOLUME_DB`, which must be
    `linear_to_db(0.4)` (40% amplitude, about -8 dB). A win
    has `slots_glow` (behind the panel, larger than it, visible, and wholly
    inside the viewport; `RSCustom.slots_layout` is also checked at 1920x1080
    where fit is 1, the panel is 480x216 and the glow touches the top and right edges exactly, at
    1440p/4K and at sizes that shrink the widget) and an
    emitting CPUParticles2D `slots_sparkles` just after the reveal; a loss has
    neither and no win player. The layer frees itself, and one frame later no
    `rs_slots` node, glow, sparkles or slots player is left anywhere in the
    tree. The cursor equals the frame's seq.
  - `slots_jackpot_tiers`: `RSSlots.slots_tier` for every symbol and for mixed
    rows, then one run each of star (ordinary win), BAR (big win) and 7
    (jackpot): `slots_tier` meta, banner text and place, sparkles, coins, coin
    rain and rainbow tint only where the tier has them, one win jingle plus the
    tier's encores, click-through, nothing left. Each tier is longer and bigger
    than the one below and its encores end before the fade-out.
  - `slots_sound_settings`: defaults (on, 100 %), the controls share the slot
    machine row without making it taller; 50 % and off reach a running spin at
    once (Effects bus unchanged), both are saved, a jackpot with the sound off
    or at 0 % runs without a sound; restored at the end.
  - `slots_spin_duration`: the spin is 1 s longer than the first version. Reel
    stops 2.0/2.4/2.8 s and reveal 2.85 s (each the old 1.0/1.4/1.8/1.85 + 1),
    run length win 6.0 s / loss 4.45 s (old + 1). spin.ogg alignment: its
    baked clunks (1.0/1.4/1.8 s of the file) plus `SLOTS_SFX_SPIN_AT` (1.0)
    equal the reel stops, the lead-in ends before the first clunk, and a win
    still cuts the file at 1.85 s. Then one win at `slots_seconds_scale` 0.4
    (`SLOTS_DURATION_SCALE`), timed from the run start through
    `RSSlots.slots_marks` and divided by the scale: lead-in 0, lead-in cut 0.9,
    spin.ogg 1.0, reels 2.0/2.4/2.8, reveal and win effects 2.85 (reels and
    reveal against the hard-coded old + 1 s), each within 0.15 s of real time
    (0.375 s unscaled, so the old times still fail), with the jingle requested
    and the sparkles emitting at the reveal. The run is ended right after the
    reveal (players stopped, layer freed, no slots node left), so the check
    takes ~1.2 s; the flash, hold and fade are covered by `slots_win`.
  - `slots_dedupe`: the same `spin_id` twice plays once
    (`slots_duplicates` + 1); a third copy after the run is still ignored; the
    remembered set stays within `RSCustom.SLOTS_SEEN_CAP`.
  - `slots_stale`: live vs replayed spins (`RSCustom.slots_stale_reason`).
    Live (relay `ready`): a spin whose `created_at` and event `ts` are 120 s
    behind the local clock (a PC clock running fast) still plays, as do one
    20 s in the future and one without `created_at`; a spin whose event `ts`
    is 120 s after its `created_at` is dropped. Replay (the test sets
    `RS.nivek_relay._ready_seen = false`, then sends `ready`): replayed spins
    are held until `ready`; a spin 120 s older than a later backlog event is
    dropped although it lies in the local future (server time only), a 120 s
    old spin and one without any timestamp are dropped, and a fresh one plays.
    Dropped spins spawn nothing and the persisted cursor still advances. Also
    checks `slots_stale_reason`, `RSCustom.slots_parse_time` and
    `RSNivekRelay.frame_ts` on fixed values (fractional seconds, `+01:00`,
    seconds vs milliseconds, an invalid date, junk).
  - `slots_queue`: a second spin during a run is queued, a third replaces it
    (`slots_dropped` + 1); the third then plays after the first, never two
    layers at once, two runs in total. Sound: two spin plays, one win play
    (the first run wins), and never more than one slots `AudioStreamPlayer`
    playing at a time (the finished run's players are stopped).
  - `slots_disabled`: default on (setting and checkbox); with
    `_on_ck_slots_widget_toggled(false)` a spin spawns nothing
    (`slots_suppressed`): no sound counter moves, no glow or sparkles. It still
    advances the cursor, and after turning it back on the same `spin_id` is
    still deduped.
  - `slots_malformed`: 11 payloads that break the contract (2 or 4 symbols, bad
    `result`, unknown or non-string symbol, win without three of a kind, loss
    with three of a kind, no `spin_id`, no or string `symbols`, `{}`) plus a
    non-object `data` spawn nothing, raise no error, count in `slots_invalid`
    and advance the cursor.
  - `slots_cursor`: the persisted cursor follows a played `slots` event and then
    an unknown event kind.
- Roulette wheel widget (relay kind `roulette`, `RSRoulette`), right after the
  slots checks, at `roulette_seconds_scale = 0.1` (a win ~0.75 s, a loss
  ~0.63 s; about 5 s for all of them):
  - `roulette_lands`: `RSRoulette.target_angle` puts every one of the 37
    pockets under the pointer from four start angles (5 to 6 turns); the
    order holds 0..36 once with 0 first; 18 red, 18 black, 0 green. Then
    pockets 0 and 26 (losses) and 17 (a win) through relay frames: one layer
    with the spin's metas, the pocket under the pointer when the wheel stops
    is the one sent (`roulette_marks.landed` and the wheel's own angle), labels
    show the name, bet, "<pocket> <COLOR>" and `+360 coins` / `-10 coins`,
    spin/win sound counters, layer freed after the run, sounds loaded.
  - `roulette_dedupe`, `roulette_queue`, `roulette_stale` (live: relayed
    120 s after `created_at` dropped; replay: held until `ready`, a 120 s old
    spin dropped and a fresh one played), `roulette_disabled` (default on, the
    toggle sits right under the slots row; off hides a running wheel at once
    and skips new spins, still deduped once back on; cursor advances),
    `roulette_malformed` (13 payloads without `spin_id`, with a bad pocket or
    result, plus four non-object `data` values: nothing spawns, no error,
    cursor advances; the clamping in `roulette_parse` and `bet_text` on fixed
    values).
  - `relay_unknown_kinds`: unknown kinds (`roulette_v2`, `ROULETTE`, empty,
    numeric, null, ...) with all kinds of `data`, one frame without kind or
    data, and an unknown frame replayed before `ready`: no relay signal fires
    (`channel_points_redeemed` included),
    no widget, no error, and the cursor moves past every one.

Not covered, and why: see the "Headless" column in [FEATURES.md](FEATURES.md).
In short: anything that needs OBS, Twitch chat/API, a browser or external
program, a human decision, real rendering (the names text is read back from a
SubViewport, which the dummy renderer can't do), or a real window manager.

Kevin channel extras (`RSSettings.kevin_channel_extras`, see
[FEATURES.md](FEATURES.md#kevin-channel-extras-kevin_channel_extras-off-by-default)):
- The clean data dir starts with the extras **off**. `config_window` checks
  that default and the checkbox.
- `kevin_extras_off` then fires the gated triggers with the extras off: the
  `theyagich` `wb!` chat trigger, the rewards `Beer Nye!`, `smoke chirp` and
  `Shut down stream` (a retired title that does nothing now, see Turn Stream
  Off below) and the `jumpscare` power-up (no longer a Kevin extra: silent
  because its own Jumpscare toggle is off by default too). It checks that nothing spawns, shows,
  plays or queues an alert. It also checks that the generic `fart` reward
  still plays. The `kiwi` trigger is deliberately not fired (it would open a
  browser). The Extension SKUs are no longer fired here: they are the generic
  Bits catalog now (next checks).
- M4 Task 1, right after `kevin_extras_off`, extras still off (one function,
  `_test_extension_catalog_extras_off`, three lines; all three are also
  required lines of step 3 in `tests/verify_isolation.sh`):
  - `extension_catalog_generic`: every SKU in
    `RSCustom.GENERIC_EXTENSION_SKUS` has a paid entry in `extension_effects`
    gated by its Interactions toggle (`GENERIC_EXTENSION_SKU_GATES`, never
    `GATE_KEVIN`; the Jumpscare toggle is turned on for this function and its
    default, off, checked), no cooldown / age limit, its catalog label (label and
    banner text without buy / spend / purchase / donate) and a suggested price
    of 30-50 Bits; `jumpscare_woman` is on `jumpscare_queue` with its abort
    hook; the table's default gate is none; any SKU outside the catalog must
    be gated `GATE_KEVIN`.
  - `extension_sku_extras_off`: relay frames with ids: `beans` spawns beans
    and one banner, the same id again counts a duplicate and adds no banner or
    beans; `test_beans` spawns beans; `grenades` spawns 5 grenades (or up to
    the 69 cap); `jumpscare_woman` twice (two ids) plus a duplicate of the
    first: exactly two scares, alternating, through `jumpscare_queue`, one
    duplicate. Banners (shortened to 0.1 s) read exactly `A viewer unleashed
    beans!` x2, `... grenades!`, `... a jumpscare!` x2, with no paying verb,
    no "bits" and no price.
  - `kevin_extras_gated_skus`: Kevin's reward titles keep gate `GATE_KEVIN`;
    the `jumpscare` and `A mullion beanz` power-ups are on their own toggles
    (`jumpscare_enabled`, `mullion_beanz_power_up_enabled`, not KEVIN), and with
    those off the two sent as relay frames neither scare nor credit; no extension key
    mentions Turn Stream Off / Shut down stream, and SKU frames
    `turn_stream_off`, `Turn Stream Off` and `Shut down stream` start no
    countdown and credit nothing.
- M2, right after those, extras still off (both required lines of step 3 in
  `tests/verify_isolation.sh`). Chat lines go to `RSCustom.chat_hook` and the
  actions on Kevin's OBS names to `RSCustom.obs_hook`, so nothing
  reaches Twitch or OBS (the names are the `RSSettings.OBS_NAME_DEFAULTS`
  defaults on the clean data dir):
  - `kevin_chat_commands_gated`: with the extras off, `!c_source`, `!mika`,
    `!scawy`, `!irad`, `!toggle_music`, `!pandano`, `!b vex` and the
    `toggle_cig_overlay` / `suggest_no_ads` / `_toggle_mic_mute` /
    `change_streamer_colour` / `play_doit` actions (direct calls, plus the
    rewards `Do it!`, `Change streamer colour`, `remove the cig break
    overlay`, `Toggle mute mic on stream` over EventSub) send no chat line, no
    OBS action, no sound and no body, and the 12 direct calls are counted in
    `kevin_extras_refused`; the floating-menu mic / browser sound / pixelate
    buttons leave the OBS state alone; `!snow` still snows, without the
    Manadono line; `sync_kevin_commands` (with `_commands_added` forced, no
    Twitch connection) lists none of `KEVIN_CHAT_COMMANDS`. With the extras
    on: exactly `KEVIN_CHAT_COMMANDS` are listed (idempotent), a local
    `command_received` on `!irad` posts nothing, `!irad`,
    `!toggle_music` (gingerc4t line + `Mozilla`), `!pandano` (`Panda_no`),
    `play_doit` and the `Do it!` reward (`do_it_N.mp4`), the colour, cig,
    suggest and mic (trickylady line) actions all reach the hooks, `!b vex` is
    no longer refused and `!snow` posts the Manadono line. Turning the extras
    off removes the commands again. Not run with the extras on: `!c_source`,
    `!mika`, `!scawy` (their sounds come from the user's sfx folder, absent in
    the clean data dir) and the `!b` presets other than the refusal check (their
    images aren't in `local_res`).
  - `obs_names_configurable` (right after it): with custom OBS names set in
    `RS.settings` (`obs_overlay_scene`, `obs_brb_source`, `obs_music_input`,
    `obs_panda_no_media`, `obs_cam_*`, `obs_colour_filter`, `obs_do_it_media`
    as a one-item list with stray commas), the cig / suggest / `!toggle_music`
    / `!pandano` / `play_doit` / colour actions are refused and silent with the
    extras off and reach `RSCustom.obs_hook` with the custom names (none of the
    defaults) with them on; a blank `obs_pixelate_filter` means its default
    (`NoOBSWS.obs_name`), and `obs_name_list` splits the default `Do it!`
    list into its three names. The names and the extras are put back.
  - `obs_custom_names_fake_obs` (right after the Turn Stream Off checks):
    `NoOBSWS` itself against the fake OBS v5 server (`FakeObsServer`, which
    answers `GetInputMute` from its own input table and records each
    request's data), extras on, custom names: `start_connection` reads the
    mute state of the custom mic input (a name containing a comma) and
    browser input and none of the defaults, and the muted mic shows the
    custom mute icon in the custom scene; `InputMuteStateChanged` for the
    custom browser input updates it, one for the default mic name doesn't;
    `toggle_mic_mute` / `toggle_brave_mute` send `SetInputMute` to the custom
    names; renaming the mic and browser inputs in the OBS names drawer
    (Enter) while connected reads the new inputs' mute state
    (`NoOBSWS.refresh_input_mute`), renaming another name or doing it with
    the extras off reads nothing; `obs_do_it_media` `Clip\, One.mp4` makes
    "Do it!" restart `Clip, One.mp4`, and `RSSettings.split_obs_name_list`
    splits the old comma-separated format and the default list as before
    and keeps other backslashes. Settings put back and saved, socket closed.
  - `kevin_extras_generic_commands`: with the extras off, `!discord` with a
    configured invite posts it, `!knock` and `!d` play, `!b 2` spawns beans,
    `!snow` snows with no chat line, every `GENERIC_EXTENSION_SKUS` entry is
    gated only by its Interactions toggle (never `GATE_KEVIN`), and none of it
    counts as a Kevin refusal.
- Chat commands from nivek (issue #108), right after those (all required lines
  of step 3 in `tests/verify_isolation.sh`). Frames go through
  `RSNivekRelay._on_message`, no socket:
  - `relay_commands_dispatch`: `RSCustom.relay_commands` holds exactly nivek's
    24 canonical commands. With the handlers swapped for recorders each one
    runs once with the chatter and arguments; `!whostream`, `!add_me` and `!n`
    by an unknown viewer don't run while Twitch is not connected. For real:
    `b 2` (2 beans; none with the Beans toggle off), `g 2` and `g 6` (2 and 0
    grenades), `zerog 0.2` (clamped to 1 s), `d`, `quack`, `discord` (invite
    line), `irad` (refused with the extras off, two lines with them on).
    `laser` and `nuke` are checked for routing only.
  - `relay_commands_ignored`: unknown names (also `B`, `!b`, `slots`,
    `roulette`, `goal`) and malformed frames (missing, null, blank or wrongly
    typed fields) run nothing, raise nothing and are counted.
  - `relay_commands_cursor`: good, unknown and malformed frames, before and
    after `ready` and with stray `seq` / `id` fields, leave the cursor (memory
    and file), connection seq, held replay and paid ids alone; the next event
    still moves the cursor.
  - `relay_commands_no_double_fire`: with the commands listed as after a Twitch
    connect, a chat message with each of the 24 through Twitcher's EventSub
    signal reaches its listed command and has no effect; the only listener
    bound is the no-op. `!b 3` as a relay frame then spawns exactly 3. The
    summary still counts real commands.
- Interactions toggles, right after those (all required lines of step 3 in
  `tests/verify_isolation.sh`; thanks banners off, settings restored after).
  Rewards, Power-ups and SKUs are sent through the real handlers with their
  entry's `run` swapped for a counter (restored after), so the gate checks run
  without the heavy effects; `!b 2` / `!fart` and the jumpscares run for real:
  - `interactions_toggle_mullion_beanz`: the `A mullion beanz` Power-up is on
    gate `mullion_beanz_power_up_enabled` (not KEVIN); refused with the toggle
    off and the extras ON, runs with the toggle on and the extras OFF.
  - `interactions_toggle_jumpscare`: the `jumpscare` Power-up **and** the
    `jumpscare_woman` SKU are both on gate `jumpscare_enabled` (not KEVIN);
    with it off (extras ON) neither shows the scare nor adds a
    `jumpscare_queue` run; with it on (extras OFF) each shows the real scare
    (0.2 s), one queue run each.
  - `interactions_toggle_beans`: the `beans` reward and the `beans` /
    `test_beans` SKUs on gate `beans_effect_enabled`: none runs while off, each
    once while on; `!b 2` (`RSCustom.chat_beans`) spawns nothing and counts one
    `effect_toggle_refused` while off, spawns 2 while on.
  - `interactions_toggle_grenades`: the `Granades!` reward and the `grenades`
    SKU on gate `grenades_effect_enabled`, off / on.
  - `interactions_toggle_fart`: the `fart` reward on gate
    `fart_effect_enabled`, off / on; `!fart` (`chat_fart`) silent and counted
    while off, plays while on.
  - `interactions_toggle_cheer`: the Cheer! reward (`cheer_reward_title()`) on
    gate `cheer_effect_enabled`, off / on.
- Config and settings side (before `config_shown_once`, so a resize would
  fail it): `config_interactions_sections` checks the three captions
  (Power-ups, Effects, Channel Extras; `RSConfigHeader`), their order, the two
  two-column grids, every toggle showing its default (Power-ups off, Effects
  on) and writing its key, the Interactions tab fitting its page, and no
  window resize; `settings_interactions_defaults` loads a `settings.tres`
  without the keys (with `kevin_channel_extras = true`): Power-ups off,
  Effects on, nothing migrated, the same after a re-save.
- `menu_beans`, `reward_beans`, `cmd_fake_beans`, `reward_cheer` and
  `relay_extension_test_beans` also run with the extras off. `_run` then sets
  `RS.settings.kevin_channel_extras = true`, `jumpscare_enabled = true` and
  `mullion_beanz_power_up_enabled = true` (in memory only; the two Power-ups
  are not Kevin extras any more). Every later
  check, including the
  jumpscare, `reward_smoke_chirp`, `reward_beer_nye` and
  `turn_stream_off_alert` (which turns on the Power-up toggle,
  `turn_stream_off_power_up_enabled`, sends a fresh live `Turn Stream Off`
  Power-up and checks the bar has no visible cancel button and a 10 s
  countdown), runs with the extras on.

Turn Stream Off (`RSCustom` `Turn Stream Off` Power-up, the only trigger,
`NoOBSWS.sync_turn_stream_off_connection` / `stop_stream`, see
[FEATURES.md](FEATURES.md#turn-stream-off-obs)). `_test_turn_stream_off` runs
right after `turn_stream_off_alert` against `FakeObsServer`, a fake OBS
WebSocket v5 server written in GDScript inside `smoke_all.gd` (TCPServer on
127.0.0.1, port chosen by the OS, `WebSocketPeer.accept_stream`; Hello with an
authentication challenge + salt, Identify checked against the password, then
Identified; requests recorded by `requestType` and answered). It never
touches a real OBS and needs no Python. The countdown is shortened to 0.25 s
(`RSAlertOverlay.stop_streaming_duration_override`; production 10 s) and
NoOBSWS polls every frame during the block (`tick_freq` 0). Relay frames use
nivek's real envelope: the time is the envelope `ts`, the payload has no
`created_at`. The OBS
fields go through the config window's drawer (`apply_obs_fields`) and are
cleared again at the end; the NoOBSWS / RSCustom loggers are switched on
(debug) for the block and restored.
- `turn_stream_off_off_no_obs`: the toggle defaults off; nothing connected at
  Start; setting the OBS fields connects nothing; a live `Turn Stream Off`
  Power-up (with `kevin_channel_extras` on) is refused by its gate
  (`turn_stream_off_ignored` +1) and a `Shut down stream` reward (retired)
  starts nothing.
- `turn_stream_off_replay_stale_skipped`: Power-up toggle on (a click on the
  checkbox: connects and authenticates). `Turn Stream Off` Power-ups replayed
  after a simulated reconnect (fresh `ts` and 10 min old `ts`), one flagged
  `backfill`, an old `ts`, no `ts` and an unparseable `ts` are all refused
  (`turn_stream_off_refused` +6): no countdown, no `StopStream`.
- `turn_stream_off_no_extension_sku`: Power-up toggle on, extras on: there is
  no Extension entry for the feature (only the Power-up entry), live
  Extension events with SKUs `turn_stream_off` / `Turn Stream Off` and
  Power-ups titled `turn stream off`, `TURN STREAM OFF`, ` Turn Stream Off`,
  `Turn Stream Off ` start nothing (exact, case-sensitive title).
- `turn_stream_off_power_up_stop_stream`: a fresh live Power-up (envelope `ts`
  only) shows the bar naming the redeemer and "they redeemed the Turn Stream
  Off Power-up" (no buy/spend/purchase/donate wording), no visible (and
  disabled) cancel button, Dario's sound, and `StopStream` reaches the fake
  OBS; the same message id again is a `paid_seen` duplicate.
- `turn_stream_off_overlap_one_countdown`: countdown 1.5 s for this check; a
  second and a third Power-up (new ids) while the first bar is up start
  nothing (`turn_stream_off_overlapping` +2, `turn_stream_off_started` +1):
  one bar and exactly one `StopStream`.
- `turn_stream_off_reward_retired`: Power-up toggle on, `kevin_channel_extras`
  off: the connection stays; a live `Shut down stream` Channel Points reward
  starts no countdown and sends no `StopStream`; there is no reward toggle,
  setting or effect entry.
- `turn_stream_off_power_up_extras_off`: `kevin_channel_extras` off: a fresh
  live Power-up still shows the bar without cancel and `StopStream` reaches
  the fake OBS (not a Kevin extra).
- `turn_stream_off_obs_disconnect`: the toggle off again closes the socket.
- `turn_stream_off_no_secret_logged`: no printed or logged line holds the
  password, the base64 secret or the Identify authentication string, the
  capture did see the OBS lines, and no Identify was rejected.
- `startup_before_start` also checks that no OBS socket exists and nothing
  tried to connect before Start. The slots checks
  also run with the extras on; the widget doesn't depend on them.

Viewer thanks banner (`RSThanks`, `RS.thanks`, see
[FEATURES.md](FEATURES.md#viewer-thanks-rsthanks)). `_run` turns
`thanks_enabled` off (in memory) right after boot, so every older check runs
exactly as before; the seven `thanks_*` checks run last (after `menu_nuke`), turn
it on themselves, shorten banners with `RS.thanks.seconds_override` and restore
every `thanks_*` setting (and `kevin_channel_extras`) they change:
- `thanks_banner`: `preview()` shows `viewer123 unleashed Beans!` with the
  `Thank you!` line, on layer 103, click-through (`MOUSE_FILTER_IGNORE`, not in
  "UI"), placed at `current_region()`, gone after the duration. A name with bidi,
  zero-width and control characters is cleaned and cut to 23 chars + an
  ellipsis (through the queue). `banner_text` gives `Anonymous cheered!`, and
  `A viewer unleashed ...` for an extension (with or without a name) and for an
  empty name. Both presets at 1920x1080 and 1280x720 sit inside the viewport and
  don't intersect the event-alert band (`EVENT_ALERT_TOP` + 4 x
  `EVENT_ALERT_SPACING`) or the slots glow (`RSSlots.slots_layout`).
- `thanks_queue`: 3 credits show in order, never more than one banner at a
  time. A burst of `QUEUE_CAP + 2` (10): 9 accepted (1 showing + 8 waiting), the
  10th dropped (`dropped` + 1, named in `queue.last_dropped_desc`); all 9 show,
  then the queue is idle.
- `thanks_paid_hooks` (real relay frames, extras on, a probe power-up / SKU with
  label `Smoke Probe`, `on_cheered` bound to the relay for this check only): a
  power-up id sent twice -> one credit `RsoSmokeUser unleashed Smoke Probe!`;
  the SKU -> `A viewer unleashed Smoke Probe!`; an anonymous cheer id sent
  twice -> one `Anonymous cheered!`; an anonymous cheer -> `Anonymous cheered!`;
  extras off -> the power-up is not credited (and doesn't run); `thanks_enabled`
  off -> the power-up still runs, no banner (`suppressed` + 1); `thanks_min_bits`
  500 filters a 100-Bit cheer and credits a 600-Bit one; a named cheer (name
  text off via `names_on_screen_enabled`) -> `RsoSmokeUser cheered!`; the real
  power-up `jumpscare` -> `RsoSmokeUser unleashed a jumpscare!` at once, and the
  real SKU `jumpscare_woman` queued behind it -> `A viewer unleashed a
  jumpscare!` only once its scare starts (never the raw key). No banner
  contains a Bits amount.
- `thanks_slots`: a spin id sent twice -> one `RsoSmokeUser spun the slots!`; a
  nameless spin -> `A viewer spun the slots!`; `thanks_slots_enabled` off -> the
  spin runs without a banner; slots widget off -> no spin, no banner.
- `thanks_redemptions`: a relay id sent twice -> one `RsoSmokeUser redeemed
  <reward>!`; unmapped, gated and declined (vetted) rewards -> none; an accepted
  vetted one -> one; `thanks_redemptions_enabled` off -> the effect runs without a
  banner; a title ending in `!` or `?` gets no extra mark.
- `thanks_free_throttle`: a repeat by the same viewer is skipped; with 2 banners
  waiting free credits are skipped and paid ones still queue.
- `thanks_settings`: the config-window handlers (toggle, Slots / Rewards, duration spin, clamped
  to 8, min Bits spin, position option) each set their `RSSettings` field and
  leave settings dirty with the debounce timer running (marked, not saved
  directly); the settings file is inside `RSO_SMOKE_DATA_DIR`. The Preview
  button shows a banner, and switching to `lower_right` moves the banner on
  screen to `region(lower_right)`. Layout: the config panel's minimum width is
  no wider than the window and its x is >= 0 (no left-clipped rows), and the
  window's fixed height (`natural_height`, set by `fit_to_content()` before
  the window was first shown) is at least `content_height()` (the tallest tab)
  as laid out now. The outer scroll container scrolls horizontally on AUTO
  (wider content from display or font scaling stays reachable), and the
  content's minimum width fits the scroll viewport width, so the normal size
  shows no horizontal scrollbar (and the horizontal scrollbar is not visible).
- `goal_bar_frames` (group goal bar, `RSGoalBar`; the bar is off for every
  check above): no goal frame before it, so the bar was never built. Live
  `goal` frames: active 250/1000 shows the title, `250 / 1000` and ratio 0.25;
  600 updates; 400 for the same goal is ignored (`ignored`); the same envelope
  id again on a new seq is applied (not deduped like a paid event); goal 902
  replaces it; every Control ignores the mouse and none is in `UI`;
  `cancelled` hides the bar at once.
- `goal_bar_unlock`: an unlocked frame plus a fresh live `goal_unlocked` with
  an unknown `effect_key` play one unlock moment (`unlock_moment` emitted with
  the key, text `UNLOCKED!`, ratio 1); a duplicate `goal_unlocked` plays
  nothing; the bar hides after the shortened hold (`hold_override` 0.2 s); a
  later seq-0 state frame for the finished goal does not bring it back.
- `goal_bar_replay_seq0`: a simulated reconnect replays goal 904 (10, 50) and
  goal 905 unlocked + its `goal_unlocked` before `ready`: nothing is drawn
  until `ready`, the cursor and its file advance as usual, and at `ready` only
  905 (complete) applies, with no unlock moment. This run never saw 905 on a
  live or seq-0 frame, so it is stored and unlocked but not drawn (one update,
  the `goal_unlocked` after it is ignored; `replay_unlocked_skipped` +1). Then
  seq-0 state frames for
  goal 906 (always below the cursor): each applies, also twice in a row with
  the same envelope id, while the cursor, the cursor file, `_conn_seq`,
  `events_skipped` and `cursor_resets` stay unchanged. Malformed payloads (no
  target, target 0, `current` as a string) raise `goal_frames_invalid` and
  change nothing.
- `goal_bar_settings`: the toggle and position handlers set their field and
  leave settings dirty with the debounce running; off hides the bar and frames
  only update the stored goal (`suppressed`), on again shows the latest goal;
  `mid_left` moves the bar to `region(mid_left)`. Each preset at 1920x1080 and
  1280x720 is on screen and clear of the event alert band (y 80..440), the
  slots glow and both thanks regions. The new rows are under 400 px wide and
  the content fits the scroll width; the settings file is in the smoke data
  dir.
- `goal_bar_stale_replay`: replayed frames with a server ts an hour old (past
  `REPLAY_STALE_S`, 600 s), each after a simulated reconnect. Goal 908 active
  replayed before `ready`: at `ready` its state is stored (id, `current`) but
  not drawn, no unlock moment, counted in `stale_replays` (not `suppressed`);
  the bar off and on again does not show it; a seq-0 state frame for 908 then
  draws it, with the cursor and cursor file untouched. Goal 909 unlocked + its
  `goal_unlocked` replayed: stored, the bar showing 908 is hidden, no moment,
  no hold. Goal 910 replayed 120 s ago still draws as before.
- `goal_unlock_chaos` (goal unlock, `RSGoalUnlock`; its two settings are off
  for every check above, so those run as before): bundle scaled to 2.4 s
  (`seconds_scale` 0.15) and 27 beans (`beans_override`, 3 per wave); the
  shipped constants are checked too (`CHAOS_BEANS` 840 under the cap, full
  waves <= `WAVE_MAX`, `SHAKE_IMPULSE` > 100). A live unlock with
  `effect_key` `chaos` runs the `chaos` registry entry once (accepted, queue
  busy); the speed lines and the boosted snow (`SNOW_BOOST` rows) show, and
  the speed lines material is a ShaderMaterial with a `noise` Texture2D and a
  `line_color` alpha in (0, 0.75] (`speed_mat_ok`, so a black vignette can't
  ship); zero-G starts; at 85 % of the bundle the speed lines, boosted snow and
  the bundle's bottom fire are still on (`late_on`); the 23 steps of
  `CHAOS_PLAN` run in order (9 bean waves, 9 shakes, 2 zero-G, fire) with none
  skipped; the waves add up to 27 beans, each <= `WAVE_MAX`; the shakes apply
  at least 60 impulses; the bundle ends within its length + 1 s
  (`effect_finished`); speed lines, snow, snow boost (rows restored) and fire
  are cleared; the body count peaks above the start within `SHARD_BODIES_CAP`
  and the end cleanup frees every chaos bean (count back to the start). The same
  unlock again (relay frame, then the handler directly) runs nothing, and with
  the setting off an unlock runs nothing. Nuke lockout (bundle scaled to
  0.8 s): with `is_nuking` set, all 21 physics steps (beans, zero-G, shakes,
  fire) are skipped, no body spawns, no shake impulse, no fire. Gravity is back
  to default before it ends. The wave, bean and impulse counts are recorded at
  the end of the first bundle (the lockout run resets them), and the report
  prints those recorded values.
- `goal_unlock_chaos_stop`: a 2.4 s bundle (`seconds_scale` 0.15) with 216
  beans (24 per wave, 0.72 s each) is stopped with `stop_now()` as soon as its
  fire shows (45 %), while the later waves are still spawning. Speed lines,
  snow, snow boost and fire are gone at once, no bean or shake impulse follows
  (checked once the queue is free, at least 0.3 s after the stop),
  `effect_finished` is not emitted, the queue frees up, and gravity comes back.
  The beans it spawned are removed afterwards, so the later checks don't carry
  the extra bodies.
- The four chaos checks shorten the goal unlock queue's gap to 0.1 s
  (`queue.gap_s`) and zero-G's gravity ramp back to 0.3 s
  (`RSPhysicsScene.gravity_ramp_s`, `GRAVITY_RAMP_S` 5 s otherwise); both are
  restored after each check. Neither is what they test, and the unscaled 5 s
  ramp made the suite overrun the 90 s watchdog.
- `goal_unlock_chaos_cap`: `obj_count` is raised by a fake offset to leave room
  for 10 bodies; a 27-bean bundle (scaled to 1.6 s) gives out exactly 10
  beans over its waves and `obj_count` never passes `SHARD_BODIES_CAP`; the
  offset is removed again.
- `goal_unlock_chaos_cleanup`: with one plain fake bean (not chaos's) on
  screen, two 27-bean bundles (scaled to 1.6 s) run back to back. After
  each end, every bean it spawned is freed (`last_beans_cleared` ==
  `last_beans_spawned`), `obj_count` is back to the pre-chaos baseline (no pile
  up), no body is left in `CHAOS_BODY_GROUP`, the plain bean survives, no nuke
  lockout is left (`is_nuking` off, the next run skips no step), speed lines
  and fire are gone, and gravity comes back. The plain bean is removed after.
- `goal_unlock_generic`: an unknown `effect_key` and an empty one each play
  the celebration (snow, scaled to 0.5 s), are counted as unknown, run no chaos,
  and the snow is off again after each. `resolve_key` is checked. It starts
  only once the goal unlock queue's gap after the previous check's bundle is
  over (`RSEffects.Queue.gap_left_s()`; the queue is idle, not `is_busy()`,
  during that gap), since its first unlock is read right after the push.
- `goal_unlock_thanks` (effects off, banners 0.1 s): `top_contributor`
  named, anonymous, empty name, absent, malformed, and below
  `thanks_min_bits` show the expected main and second lines in order. A stale
  live unlock (ts 600 s old), a replayed unlock and an unlock with
  `goal_unlock_thanks_enabled` off show nothing.
  `RSNivekRelay.top_contributor_parse` accepts and refuses shapes, and
  `goal_parse` without the field keeps its six keys.
- `goal_unlock_settings`: both toggles sit right below the goal bar rows, set
  their field, leave settings dirty with the debounce running, default on,
  are under 400 px wide, and the content fits the scroll width.
- `goal_bar_clear_on_unlock` (issue #59, runs last): goal 931 created at
  0 / 500 and unlocked live with the generic celebration (0.6 s) and a 0.15 s
  minimum hold (`timing_ok` checks the celebration outlasts the sample point):
  the bar shows `UNLOCKED!`, is still up 0.15 s after the minimum hold while
  the celebration plays, and is gone (no goal layer) once it finished.
  A simulated reconnect re-sending 931's frames, then its seq-0 state frame,
  keep the bar hidden with no second unlock moment; a seq-0 state frame for an
  unlocked goal never seen (932, an overlay restart) is stored, not drawn.
  New goal 933 shows a fresh bar (`0 / 300`, empty blue fill), then
  `120 / 300` with the fill at 40 % once the fill tween is over. New goal 935
  arriving while unlocked goal 934's bar fades out (alpha <= 0.75, i.e. at
  least a third into the 2 s sine fade) gets a rebuilt bar, fully visible 0.1 s
  after the old fade would have ended; 934's state frame and a replay of its
  frames leave 935 on screen. Its waits end as soon as their condition holds
  (about 4 s for the whole check).
- `goal_bar_hold_cap` (runs after `goal_bar_clear_on_unlock`): with no
  `hold_override`, `max_hold_s()` equals `UNLOCKED_MAX_HOLD_S` and is at least
  RSGoalUnlock's worst queue, computed from its constants:
  `(QUEUE_CAP + 1) * (CHAOS_S + WATCHDOG_MARGIN_S) + QUEUE_CAP * QUEUE_GAP_S`
  (64 s).
- `goal_bar_queued_unlock`: effects on, generic celebration (unknown
  `effect_key`, scaled to 0.6 s), 0.15 s minimum hold. Goal 940 unlocks live,
  then goal 941 right after: two unlock moments, one bundle waiting in the goal
  unlock queue, the bar shows 941 `UNLOCKED!` and 940 is finished. The bar is
  still up when the first celebration finishes (queue busy) and hides only
  after both finished; a seq-0 state frame for 940 is then ignored. About 2.2 s.
- `goal_bar_replay_unseen_unlocked` (effects off, 0.15 s minimum hold): after
  a simulated reconnect, goal 942's `goal` / `goal_unlocked` are replayed
  ~60 s old (not stale) for a goal this run never saw: at `ready` it is stored
  and unlocked but not drawn (no layer, no moment, no hold),
  `replay_unlocked_skipped` +1 (`state_unlocked_skipped` unchanged), and a
  later seq-0 frame for 942 is ignored. Goal 944, active and never seen,
  replayed the same way is drawn. Control: goal 943 shown live, then a
  reconnect replays its unlock: drawn and held (`100 / 100`, no moment), then
  hidden after the hold. Restart: a fresh `RSGoalBar` (nothing seen or
  finished) draws the active goal of a seq-0 state frame, both with no
  replayed frames and right after it skipped a replayed unlock.
- `goal_bar_fade_out` (runs last; effects off, 0.15 s minimum hold): goal 950
  unlocks live; after the hold the bar fades out over `FADE_OUT_S` (checked to
  be 1.5..2.5 s): halfway through it is still shown with 0 < alpha < 1, and it
  is hidden (no goal layer, no fade tween) about `FADE_OUT_S` after the fade
  began. One-and-done: a lower `goal` frame and a second `goal_unlocked` for
  950 during the fade, and a `goal` and seq-0 state frame after it, are all
  ignored (no second moment, nothing redrawn). New goal 951 then shows at full
  opacity (`10 / 100`) with no fade tween left. About 3 s.

The config window has two more rows since the goal bar, and two more since the
goal unlock toggles, so the measured heights printed by `thanks_settings` are
larger than before; its checks and line format are unchanged.

### Startup rule and warning band

These run right after `settings_obs_port_invalid`, before anything starts the
overlay, because they need it still not started (startup rule, see the
STARTUP RULE notes in `RSMain.gd`). They end with the overlay started. The
checks before them (`config_window`, `settings_*`) also run before Start, so
the event consumers are not bound there yet.
- `config_tabs` (before `config_shown_once`, on the shown window before
  Start): the config window is five tabs titled `RSWinConfig.TAB_TITLES`
  ("Start", "Widgets & Banners", "Media & Chat", "Interactions", "Advanced"),
  Start selected at launch, every title uncut (`clip_tabs` off, the tab bar
  fits the window, no horizontal scrollbar). Every control is on its tab
  (`RSWinConfig.tab_index_of`) and the primary button is outside the tabs.
  `natural_height` is between `CONFIG_WINDOW_HEIGHT` (560) and
  `CONFIG_WINDOW_MAX_HEIGHT` (640). Each tab is shown in turn (as a click
  does): the page is visible with no vertical scrollbar and its rows fit
  (`tab_page_needed_height` <= page height), the primary button is visible,
  and nothing outside the pages moves; on the Start, Media & Chat and
  Advanced tabs the drawer is opened and closed with nothing outside the page
  moving. The window size and `natural_height` never change and no shown
  resize is recorded. One setting per tab changed through its own control
  (names on screen, slot machine widget, Discord invite, Turn Stream Off
  Power-up, OBS host) is in `RS.settings` and in `settings.tres` re-read from
  disk with every other stored setting unchanged; the Power-up turned on
  before Start opens no OBS connection; all restored (the file matches the
  starting snapshot again). A keyboard change of the Effects volume starts
  the 0.35 s preview timer; hiding the window cancels it
  (`is_effects_volume_preview_pending`) and no preview plays after the settle
  time. The detail prints the window size, `natural_height`, the tallest tab
  and every tab's needed height.
- `config_tab_spacing` (right after `config_tabs`, before
  `config_shown_once`, on the shown window): the gap left of "Start" (from
  the tab bar background's left edge, i.e. the TabContainer's), every gap
  between adjacent tabs and the gap right of "Advanced", measured from the
  TabBar's laid-out tab rects (`RSWinConfig.tab_gaps`), are equal within
  2 px, the inner gaps exactly, none below `RSWinConfig.TAB_GAP` (8), tabs
  plus gaps span the TabContainer exactly, the TabContainer is as wide as the
  window width predicts and no horizontal scrollbar shows; measured with
  Start, Advanced and Widgets & Banners selected. The gaps come from the
  TabContainer's own overrides (`tabbar_background` copy with no left margin,
  `side_margin` = left gap, `tab_separation` = inner gap, the style's right
  margin = right gap). The detail prints every gap list and the window size.
- `config_twitch_channel_tooltip` (before `config_shown_once`): with
  `RS.settings.broadcaster_name` set, `refresh_twitch_identity` puts
  "Channel: <login>" in the Connect with Twitcher tooltip; with none there is
  no channel line; the saved name is put back (memory only) and the window
  size is unchanged.
- `config_height_lock` (right after `config_shown_once`, which has already
  found `resized_while_shown=[]`; re-checked here): `min_size.y == max_size.y
  == size.y`, `max_size.x` more than twice the width, `min_size.x` the
  fitted width (at most the width, above the scene's 420). Set 120 px wider
  (as a drag does) the window takes that width at the same height and the tab
  gaps follow (still even, wider); a taller and a shorter size are clamped to
  the locked height; a size 80 px narrower than `min_size.x` is clamped back
  to it with the tab gaps still even (tab bar uncut); set back, size and gaps
  are as before.
- `config_shown_once` (runs right after `config_twitch_button`): regression
  check for the see-through strip under the config window's title bar on
  Wayland. From launch on (the smoke scene connects `win_config.size_changed`
  before `RS.start_everything()` resumes) until this check, the config window
  never changed size while it was shown, with no exceptions: any shown resize
  fails, including during the Twitch connect results `config_twitch_button`
  shows (the under-button note of PR #54 and its sanctioned grow/shrink are
  gone). The size is recorded when the
  window is shown (`visibility_changed`) and a later `size_changed` counts only
  if it reports a different size: showing a window emits one `size_changed`
  with an unchanged size (Godot's `Viewport::_set_size` fires when the viewport
  gets allocated), which is not a resize. The window is created hidden
  (`RSWinConfig._init`), sized by `fit_to_content()`, then shown
  once. It is visible and its height is `natural_height` (capped to the usable
  screen when there is one). It runs after `config_tabs`, so switching across
  all five tabs and opening / closing every drawer is covered too (and
  `config_tab_spacing`, whose gap changes are theme changes, not resizes).
  `config_height_lock` runs right after it and is the only check that resizes
  the shown window, on purpose, as a user's drag would. On 4dc6453 (before the fix) it fails: the shown
  window grew by the per-row estimates in `start()` and was resized again by
  the late height fit. Headless the window is embedded, so this proves what
  the scripts do; what a compositor draws next to a native title bar needs a
  look on Wayland.
- `config_twitch_button` (runs right after `config_window`, before Start): the
  Twitch button and the connect result shown inside it, with no network
  (RSTwitcher test seams `authorize_hook` / `saved_sign_in_hook`; no
  `auth.conf` is read or written). Every fade is driven deterministically: the
  result's tween is paused and stepped with `custom_step`.
  The button reads "Connect with Twitcher" with no saved sign-in and
  "Reconnect with Twitcher" with a saved one at launch (`refresh_twitch_button`,
  as `start()` runs it). `RSTwitcher.cache_has_sign_in` finds a fake section in
  a fake cache file in the throwaway dir (and not a missing section or file).
  Fixed size: `clip_text` on, `text_overrun_behavior` ellipsis, no autowrap,
  and a minimum width (`twitch_button_min_width`) at least as wide as the
  longest of "Connect with Twitcher", "Reconnect with Twitcher" and
  "Connected!". No under-button note or spacer: no `lb_twitch_note` /
  `sp_twitch_note` node or property, no `twitch_note_grow` /
  `twitch_note_resizes`, and `hs_twitch` is the row right under the button.
  A stubbed success: the button reads "Connected!" in green
  (`TWITCH_RESULT_OK_COLOR` on `font_color` and the hover / pressed /
  hover-pressed / focus colours; the disabled colour is never overridden), half
  way through `TWITCH_RESULT_FADE_S` (3 s) its font colour is half way to the
  theme's, and at the end it reads "Reconnect with Twitcher" with no colour
  override left (theme colours) and no tween. A stubbed failure: red
  "Connect failed: <reason>" (full text also in the tooltip), same fade, then
  "Connect with Twitcher"; the same failure with a saved sign-in settles to
  "Reconnect with Twitcher". A long error (wider than the button) is cut with
  an ellipsis and moves nothing. Pressing the button while a result shows
  drops it: while the (stubbed, one-frame) sign-in runs the button is
  disabled, reads its normal label and uses the theme's colours. Hiding the
  window drops a showing result (tween killed, normal label), none shows while
  it is hidden. Throughout, the window keeps exactly its size (sampled after
  every step and on every `size_changed`), the button keeps its minimum size,
  and every visible Control under the panel (the button and its neighbouring
  rows) keeps its rect. The old status labels are gone: no `lb_twitch_status` /
  `lb_relay_status` node or property, and no Label or Button shows "Not
  connected.", "Signed in. Chat and events connect when the overlay starts.",
  "Connects when the overlay starts.", "Connected." or "Connecting...".
  `config_window` now reads the relay status from the device token field's
  tooltip and expects the button text "Connect with Twitcher".
- `discord_url_config` (runs right after `config_twitch_button`, before
  `config_shown_once`, on the shown window): the "Discord invite" field
  (`ln_discord_url`, `RSSettings.discord_url`) shows the default link on a clean
  data dir and sits in the two-column `gc_media_fields` grid on the Media &
  Chat tab (the device token keeps its `gc_fields` grid on the Start tab);
  Enter trims and saves it (`settings.tres` re-read from disk: the new value,
  the other values unchanged); blank is saved as blank; `discard_unsaved` drops
  an unsaved edit and `_take_discord_url` (the primary button's save) takes
  one; then the default is put back. The window keeps its size and
  `natural_height` throughout and no shown resize is recorded (and
  `config_shown_once` checks the whole run after it); the grid's minimum width
  fits the window. The detail prints `grid_h`.
- `config_obs_drawer` (runs right after `discord_url_config`, before Start):
  the Turn Stream Off Power-up toggle exists and is off (also the `RSSettings`
  default), the removed `Shut down stream` reward toggle does not, the toggle
  is on the Interactions tab and the "OBS WebSocket v5 connection" drawer on
  the Advanced tab, the drawer is collapsed by default, the password field is
  `secret`, and showing the Advanced tab and opening then closing the drawer
  (`btn_obs_drawer` toggled, as a click does; Start tab shown again after) leaves the window size and `natural_height` unchanged with no
  shown resize recorded (`config_shown_once` checks the whole run after it);
  open, the content still fits the width.
- `config_obs_names_drawer` (right after `config_obs_drawer`, before Start):
  the "OBS scene & source names" drawer sits right under the OBS WebSocket
  drawer on the Advanced tab with one field per `RSSettings.OBS_NAME_DEFAULTS`
  key, each showing its default (also `RSSettings.new()`'s), collapsed by
  default; Enter saves a trimmed name (re-read from disk) and turns a blank
  field back into its default; `discard_unsaved` drops an unsaved edit;
  opening then closing it leaves the window size and `natural_height`
  unchanged with no shown resize recorded, and open, the content fits the
  width. The names are put back and saved.
- `config_twitch_credentials_drawer` (right after `config_obs_names_drawer`, before
  Start, on the shown window): the "Twitch app credentials & channel" drawer
  sits right above "Connect with Twitcher" on the Start tab (`hs_twitch` is still the row under that
  button), is collapsed by default, the secret field is `secret` and blank;
  opening then closing it (`btn_twitch_credentials_drawer` toggled, as a
  click does) leaves the window size and `natural_height` unchanged with no
  shown resize recorded, and open the content fits the width. With dummy
  values only (`SMOKE_TWITCH_*`, never real credentials): Enter
  (`apply_twitch_credentials`) saves the trimmed ID and the secret, and
  `settings.tres` re-read from disk holds them with every other stored
  `RSSettings` field unchanged; blank fields keep both; a new ID alone
  replaces only the ID; `discard_unsaved` drops an unsaved edit; "Forget
  saved" clears both on the next save, again with every other field unchanged
  (this also leaves `client_id`/`client_secret` empty, as the harness set
  them, so Twitch stays off at Start). Everything logged or printed meanwhile
  (`SmokeLogger` `capture_all` + `capture_prints`) must not contain any of the
  dummy values. The detail prints booleans and key names, never values.
- `twitch_zero_setup` (right after `config_twitch_credentials_drawer`, before
  Start, on the shown window, drawer open; M3 Task 2, zero hand-editing). No
  network: the sign-in and the account lookup are stubbed (RSTwitcher seams
  `authorize_hook` / `current_user_hook`). Dummy values only
  (`SMOKE_ZERO_*`). One flag per part:
  `redirect_default` (a fresh `RSSettings` has a blank `redirect_url` whose
  `effective_redirect_url()` is `RSSettings.TWITCH_REDIRECT_URL_DEFAULT`, the
  redirect URL of `rs_main.tscn`'s OAuthSetting; a saved value is kept;
  `is_twitcher_setup()` is true with it blank; the drawer's read-only
  `ln_twitch_redirect_url` shows it), `broadcaster` (a sign-in with a blank
  `broadcaster_id` fills id + login and saves them, re-read from disk; a saved
  id is never replaced and no lookup is made; a saved name is kept when only
  the id was blank; a failed lookup fails the sign-in with a reason; a stubbed
  sign-in without `current_user_hook` makes no lookup), `forget_in_memory`
  (drawer credentials reach Twitcher's OAuthSetting at once; "Forget saved" +
  save clears them there at once, no restart; `apply_credentials` with blank
  settings clears them too), `client_switch` (a fake saved sign-in, a fake
  section under the real token's identifier in the throwaway
  `user://auth.conf`, is cleared when the saved client ID changes, also
  before "Connect with Twitcher" signs in; a secret-only change and the same
  ID again keep it; the file is restored afterwards), `skip_reasons`
  (`RSTwitcher.start_skip_reason`: relay-only for a device-token-only
  install, waits for a sign-in with no broadcaster and no connect coming,
  starts otherwise), `same_size` (window size, `natural_height` and shown
  resizes unchanged through all of it, drawer opened and closed), and
  `not_logged` (no dummy value in anything logged or printed). Settings,
  seams, chat identity and sign-in state are restored and saved.
- `twitch_user_lookup_timeout` (right after `twitch_zero_setup`, before Start,
  on the shown window; PR #74 low): the signed-in user lookup
  (`RSTwitcher.fetch_signed_in_user`) races a timeout
  (`signed_in_user_timeout_s`, 15 s in the app, cut to 0.2 s here). Stubbed
  sign-in and a lookup that answers after 0.8 s: `fails_cleanly` (the Connect
  press returns before the answer, `_twitch_connecting` is false and the
  button enabled again, its result is "Connect failed: signed in, but could
  not read your Twitch account", `broadcaster_id` stays blank, one timeout
  counted), `late_ignored` (the late answer fills, resolves and emits nothing and
  leaves the error as it was), `fast_ok` (an answer in time still fills the
  dummy id, no timeout counted), `same_size` (no shown resize). Restored and
  saved after.
- `discord_url_old_settings`: a probe `settings.tres` in the smoke data dir
  written without `discord_url` (older format) loads with every value it holds
  and the default link; saved and re-read it keeps them all plus the new
  value. The real boot path is `upgrade_preserve` (`discord_url_default`,
  `discord_url_save_preserves`).
- `effects_volume_config` (after `discord_url_old_settings`, before
  `config_shown_once`, on the shown window): the row "Effects volume" (caption,
  `sl_effects_volume` 0..100 step 1, readout `lb_effects_volume_value`) is in
  the window at 100 % on a clean data dir; the buses Effects and Notifications
  exist and send to Master, and the old runtime "SFX" bus is gone. The slider
  goes to 50 % (Effects bus about -6.02 dB), 0 % (Effects muted at
  `RSSfx.SILENT_DB`, never -inf) and 100 % (0 dB); at each step the setting and
  the readout follow, the Notifications bus and Master are unchanged, the window
  keeps its size and every visible Control keeps its rect. The 50 % value is
  saved by the debounced autosave (flushed by the test) next to the other
  values; 100 % is saved again at the end.
- `effects_volume_preview` (right after `effects_volume_config`, before Start)
  and `effects_volume_preview_mid_stream` (after `relay_only_start`, config
  reopened from the floating menu, X back to the overlay): the slider's release
  preview (`RSWinConfig.play_effects_volume_preview`, sound
  `EFFECTS_VOLUME_PREVIEW_SFX`, an existing < 1 s file on the Effects bus),
  driven through the slider's own `drag_started` / `drag_ended` signals and
  value changes, counted with `RSWinConfig.effects_volume_previewed`: no
  preview while dragging (even past the keyboard settle time); exactly one on
  release, at the last value, with the Effects bus already at
  `RSSfx.effects_db_for` it; keyboard-style steps give one preview once they
  settle (`EFFECTS_VOLUME_PREVIEW_SETTLE_S`); a click on the track (value set
  just before `drag_started`, release reported unchanged) gives one on
  release; press and release without a change gives none. The slider and
  setting are restored afterwards and the window keeps its size. Both lines
  are required by `tests/verify_isolation.sh` step 03.
- `effects_volume_tts`: `RSCustom.speak_tts` passes the Effects volume as the
  `DisplayServer.tts_speak` volume (100/50/37/1 % -> 100/50/37/1) through
  `RSCustom.tts_hook` (nothing spoken), and skips the call at 0 %;
  `RSSfx.tts_volume` clamps to 0..100.
- `audio_buses` (after the event alert checks): every AudioStreamPlayer(2D/3D)
  and VideoStreamPlayer is on its bus. Notifications:
  `pnl_notifications.tscn` `sfx_notif`, `msg_notification.tscn` `sfx`,
  `rs_main.tscn` `sfx/event_alert` (the follow / raid / sub alert sound; `!d`
  keeps `sfx/discord` on Effects). Everything else: Effects. Checked in every
  `.tscn` that names a player type (SceneState: `bus` must be set explicitly),
  in the whole live tree right after a chat notification is spawned, for
  `RSSfx.make_player` / `spawn` and raw players added to the tree (moved to
  Effects by RSMain's `node_added` hook, also from Master and the old "SFX"
  name; one set to Notifications is kept), and in instances of the scenes the
  overlay creates at runtime (grenade, wheel, alert overlay, chat
  notification, beans-editor sfx entry, users panel).
- `audio_buses_runtime` (the last check of the run): `smoke_all.gd` connects
  to `SceneTree.node_added` in `_ready` (after RSMain's own hook) and records
  every AudioStreamPlayer(2D/3D) / VideoStreamPlayer that enters the tree
  during the whole run, checking its bus one frame later (deferred, so a bus
  set after `add_child` is caught too). Every one must be on its expected bus
  (the three notification players above on Notifications, everything else on
  Effects); the runtime spawn paths `sfx_slots_spin`, `sfx_slots_win`,
  `sfx_roulette_spin`, `sfx_cheer`, the grenade's `sfx_boom` and the chat
  notification's `sfx` must all have been seen (so the watch provably reached
  players created by effects, not just the ones in `rs_main.tscn`); a final
  sweep of the live tree finds no player on the wrong bus. The detail lists
  every player key seen with its count. Test doubles under `_test_audio_buses`'s
  probe node are left out.
- Upgrade (`upgrade_preserve`): `effects_volume_default` (no key in the
  fixture: 100 %, slider and buses applied), `effects_volume_saved` /
  `effects_volume_kept` (slider dragged to 37 % with the debounced save, still on
  disk after the later saves), `effects_volume_release_preview` (that drag
  plays no preview while dragging and exactly one on release, at 37 % on the
  Effects bus), then a second boot on the same data (case
  `restart`, nothing restaged) checks `restart_fixture_values`,
  `restart_preserve_values` and `restart_effects_volume` (37 % loaded, Effects
  bus applied at boot, Notifications at 0 dB) and `restart_obs_names` (the OBS
  overlay scene name `upgrade_preserve` saved through the drawer,
  `obs_name_save_preserves`, is loaded; the other OBS names are defaults).
  `tests/verify_isolation.sh` requires `effects_volume_release_preview` (steps
  04, 05 and 06) and `restart_effects_volume` / `restart_obs_names` (step 04).
- Upgrade, slots sound: `slots_sound_default` (no keys in the fixture: on,
  100 %, controls show it), `slots_sound_saved` (off / 45 % with the debounced
  save, every fixture value kept) and `restart_slots_sound` (loaded by the
  second boot).
- `config_warning_band`: with no settings warning, `lb_settings_warning` is
  hidden, empty and **not** inside the outer content VBox (above the tabs),
  the tabs are that box's first visible row, and the Start tab's first row
  (the Twitch app credentials drawer button) sits at the top of its page
  (+-2 px of the page padding), so nothing reserves an empty band under the
  title bar. The window height set before it was shown also matches the
  content as laid out now: `natural_height` equals the larger of
  `CONFIG_WINDOW_HEIGHT` and `content_height()` (the tallest tab, drawers
  collapsed; skipped only while the outer vertical scrollbar shows, when rows
  may re-wrap) and `size.y` equals it capped to the usable screen (all +-2
  px), so no empty strip sits at the top or bottom of the window. The
  warning case (shown, first row) is `ui_warning` in the `upgrade_corrupt` /
  `upgrade_wrong_type` steps.
- `config_top_edge`: the band under the config window's title bar is drawn
  as at 44d70fa. The config panel and its scroll container have no
  "panel" style override, so they draw the theme's own `PanelContainer` /
  `ScrollContainer` "panel" styles: the config window's own
  `instances/settings/win_config_theme.tres` where it has one (the panel),
  else the binary `ui/ridiculous_stream_main.theme` (no flat-top copies, as
  before PR #51). The panel
  starts at y 0 and spans the window, the scroll container sits at the panel
  style's top margin and the margin container keeps its 16 px top margin. The
  detail prints the theme's top edges. Headless (embedded window) it can't see
  what the compositor shows next to a native title bar; that needs
  `tests/config_capture` on a real display and a look on Wayland/Windows.
- `config_opaque`: the config window is opaque (`transparent`,
  `transparent_bg` and `FLAG_TRANSPARENT` off) while the root stays
  transparent, and `pnl_config` has full-rect anchors, zero offsets and the
  window's (= viewport's) size.
- `main_window_hold_policy`: `RSMain.main_window_hold_for()` gives the right
  hold for every platform (Windows/X11/macOS minimized, Wayland layer shell
  no input, stock Wayland, headless and an embedded config none), and this run
  used the hold the policy gives for it (headless: `none`).
- `startup_before_start`: right after boot (`RS.overlay_active` false, config
  shown, floating menu hidden, primary button "Save & Start Overlay") nothing
  is started: `RSTwitcher.started` / `is_ready` / `is_connected_to_twitch`
  false, `RSNivekRelay.started` false and no relay socket. No event consumer is
  bound (cheer, chat, extension, slots, goal) and `RSSummaryMng.summary` is not
  loaded. No slots / alert / thanks / goal element exists, the thanks Preview
  button is disabled, and the root viewport is render-gated unless the config
  window is embedded (headless: embedded, so that part only checks
  consistency). The main window is held (`RS.main_window_held`; with the
  `minimized` hold the window mode is minimized, with `no_input`
  `RSMousePass.hold_no_input` is on). Headless the hold is `none`, so only the
  state is checked: whether a real window is minimized or mapped can't be seen
  headless (use `tests/config_capture.tscn` below on a real display).
- `startup_x_quits`: `win_config.close_requested.emit()` (the first window's
  X) calls the quit once (intercepted with `RS.quit_hook`) and starts nothing.
- `startup_after_start`: a slots spin and a paid extension SKU (a generic probe
  entry) wait in a stubbed relay backlog (`_stub_relay_connect`: what nivek
  sends on connect, events after the cursor, then "ready"; no network).
  `btn_primary.pressed` saves the settings once, closes the config, releases
  the main window (not held, not minimized), lifts the render gate, starts Twitch and the relay, and binds the consumers (summary
  loaded, Preview enabled). The backlog then plays: one slots run, one probe
  run, cursor at the last backlog seq. A reconnect that re-sends the same
  backlog plays nothing again (`events_skipped` + 2). A Twitch connect result
  showing in the button just before the press is dropped (tween stopped,
  normal label, no colour override) and the config window kept its size
  (`twitch_result_cleared`).
- `startup_reopen`: floating menu "settings" reopens the config with "Save &
  Return" while the overlay keeps running (a follow still shows an alert). X
  returns to the overlay without saving (an edited token field is reverted,
  `settings_saves_ok` unchanged) and without quitting. Reopened again, Save &
  Return saves once and returns to the running overlay. The main window stays
  released (shown) through the reopen, X and Save & Return.
- `relay_only_start` (right after `startup_reopen`): after the real "Save &
  Start Overlay" with no Twitch application in the settings, Twitch was told
  to start (`started`) but stayed off with no error: not ready, not connected,
  no connect error, EventSub and chat not bound (nothing to reconnect, so no
  reconnect loop). Then with the settings of a device-token-only install
  (dummy token, relay URL set; `RSNivekRelay.start` is not called again, no
  socket): the relay is the cheer source, `RSTwitcher.start()` again stays
  off for the relay-only reason, nothing raises an error. Restored after.
- `twitch_client_id_mid_stream` (right after `relay_only_start`, overlay
  running, config reopened mid-stream; PR #74 low): application A is "signed
  in" (a dummy refresh token and expiry in memory, a fake section under the
  token's identifier in the throwaway `user://auth.conf`; the access token is
  not faked because assigning it emits `authorized`, which TwitchIRC answers by
  connecting). `deferred` (client ID B + Enter is saved, also on disk, but the
  in-memory token, the in-memory application A and its secret and the saved
  sign-in are all kept; `RSTwitcher.sign_in_reset_pending` and the marker
  `user://twitch_sign_in_reset.pending` are set; the Connect button tooltip
  and the drawer tooltips say what happens), `secret_deferred` (a secret change
  while pending applies nothing), `cancelled` (A again cancels it, marker
  gone), `save_failed_no_marker` (#75 low: B + Enter while saves are refused,
  set on `RS.loader.settings_save_block_reason` directly so no warning band
  enters the shown window: the reset is pending in memory, no marker, the disk
  still holds A; the next good `RS.save_settings()` returns OK and writes the
  marker; A again removes it; the refused save's expected error is dropped,
  errors raised before it still fail the check), `save_return` ("Save &
  Return" with B defers the same way),
  `reconnect` ("Reconnect with Twitcher", stubbed sign-in that fails, no
  network: the old sign-in is cleared and B applied before the sign-in runs,
  nothing pending afterwards, the button is free), `restart` (a marker left by
  a previous run clears the saved sign-in in `RSTwitcher._ready`),
  `same_size` (shown resizes +0), `not_logged`. Token, `auth.conf`, settings
  and window state are restored.
- `sign_in_reset_marker_retry` (right after `twitch_client_id_mid_stream`;
  #76 low): with a reset pending and the marker path pointed at a folder that
  doesn't exist (`RSTwitcher.sign_in_reset_marker_path`),
  `sync_sign_in_reset_marker()` returns false, keeps
  `sign_in_reset_pending`, sets `sign_in_reset_marker_failed` and counts the
  failure; `RS.save_settings()` still returns OK (settings.tres is saved) but
  stays dirty with the debounce timer stopped (a close request or quit
  retries; no retry loop), and the Connect button tooltip says the note is
  retried at the next save. With the path writable again the next
  `RS.save_settings()` writes the marker, clears the failure, the dirty flag
  and the tooltip line, and the reset is still pending; a cancelled reset
  then removes the marker. The real marker path and state are restored.

### Custom media store (M5 Task 1)

`classes/RSCustomMedia.gd` (no `class_name`; `RS.custom_media` is the
instance bound to `RS.settings`). These run right after
`settings_obs_port_invalid` on a scratch `RSSettings` and scratch folders in
the smoke data dir (`user://smoke_custom_media`, `user://smoke_custom_media_src`,
removed afterwards); the config window is not touched. Sources are the
procedural fixtures in `tests/fixtures/custom_media/` (sine tones and a test
pattern made with ffmpeg, see its README; no downloads), copied to the scratch
source folder and imported by absolute path.

- `custom_media_agreement_gate`: `RS.settings` starts with
  `custom_media_copyright_agreed = false` and no entries, `RS.custom_media`
  saves through `RS.save_settings` and uses `user://custom_media/` (the smoke
  run has no custom data folder), that folder does not exist after
  launch, and `RS.custom_media.import_file` refuses (`not_agreed`, folder still
  absent). A scratch store refuses until the agreement is true (message names
  the copyright agreement, nothing copied, registry empty), then accepts.
- `custom_media_formats_load`: `.wav`, `.ogg`, `.mp3` and `.ogv` import and
  `load_stream` returns `AudioStreamWAV` / `AudioStreamOggVorbis` /
  `AudioStreamMP3` (length > 0, a playback instance, an `AudioStreamPlayer`
  starts it) and `VideoStreamTheora` (file = the copy in the media folder; a
  `VideoStreamPlayer` plays it and has a video texture). Kind and extension
  are stored per entry.
- `custom_media_unsupported_ffmpeg_hint`: `.mp4 .mov .webm .mkv .avi .flac
  .m4a .opus`, upper-case `.MP4` and no extension are refused
  (`unsupported_extension`) with the exact
  `ffmpeg -i input.mp4 -q:v 6 -q:a 6 -g:v 64 output.ogv` in the error (audio
  formats also get an `.ogg` command); a WAV named `.ogv`, a Theora video named
  `.ogg` (the error says rename to `.ogv`) and junk named `.mp3` / `.wav` are
  refused by the header check (`bad_header`). Nothing copied.
- `custom_media_path_guard`: relative sources (`../evil.wav`, `..\evil.wav`,
  `evil.wav`), an absolute source with a `..` segment, a missing and an empty
  file are refused, nothing copied. Names are sanitized and unique
  (`Loud Tone!!.WAV` -> `loud_tone.wav`, then `loud_tone_2.wav`, a stray
  `loud_tone_3.wav` in the folder is skipped -> `loud_tone_4.wav`; `CON.wav`
  -> `media_con.wav`). `is_safe_file_name` refuses traversal, separators,
  drive letters, absolute paths, upper case and Windows device names.
  Hand-edited entries (`../evil.wav`, an absolute path, a kind that doesn't
  match, a missing or empty file, no `file` key) fail `validate_entry`, load
  nothing, and `remove_entry` drops them without touching the decoy
  `user://evil.wav` outside the media folder.
- `custom_media_persist_remove`: two imports on a scratch `RSSettings` saved
  after each change (temp `.tres`); reloaded from disk the agreement, an
  unrelated value and both entries match and a store on the reloaded settings
  plays them; removing one deletes its file and entry (on disk too), the other
  stays; an unknown id is refused. A fresh `RSSettings` saves no
  `custom_media` key, so untouched installs and the upgrade fixtures gain no
  lines (also checked on the real boot path by `custom_media_defaults` and
  `custom_media_not_written` in `upgrade_preserve` / `upgrade_turn_stream_off`).

### Custom media UI and playback (M5 Task 2)

- `config_custom_media_drawer` (before `config_shown_once`, so that check
  covers it too): on the shown window before Start, with `RS.custom_media`
  pointed at the scratch folder (restored after; `user://custom_media/` is
  never created): the drawer sits on the Media & Chat tab below the Discord
  invite, collapsed (the check shows that tab and the Start tab again after); with the
  agreement off (default) "Add sound" / "Add video" are disabled, the status
  line shows the gate hint, `open_custom_media_picker` refuses (no dialog) and
  an import through the drawer is refused (`not_agreed`). Opened and the
  agreement ticked (clicks): both buttons enabled, the picker opens with the
  audio filter (`*.wav, *.ogg, *.mp3`) or the video filter (`*.ogv`) (test
  hook instead of the dialog), the dialog is an open-file dialog with
  `ACCESS_FILESYSTEM`, the ffmpeg command is shown verbatim. Adding the `.ogg`
  and `.ogv` fixtures (as `file_selected` would; awaited, since the drawer
  copies in the background) adds two rows with Preview /
  Remove (name field used, then cleared; green status); an `.mp4` is refused
  with a red status holding the ffmpeg command. Removing both deletes the
  copies and shows "No sounds or videos added yet." Through all of it the
  window size and `natural_height` never change and no shown resize is
  recorded (`shown_resizes +0`).
- `custom_media_persist_failure` (#77 low, after `custom_media_persist_remove`):
  a scratch store whose `persist` returns `ERR_FILE_CANT_WRITE`: the import
  fails with `save_failed` ("could not be saved"), registry unchanged, copy
  deleted; with a good persist it imports; a failing remove returns
  `save_failed`, the entry is back and its file still plays; then the remove
  works. Real wiring: `RS.custom_media` with `RS.save_settings` refused
  (`RSLoader.settings_save_block_reason`, the expected `push_error` dropped)
  imports nothing, `RS.settings` is unchanged and the drawer shows the error
  in red.

### Custom media data folder, migration and background copy

Right after `custom_media_persist_failure`, on scratch `RSSettings` and scratch
folders in the smoke data dir: `user://smoke_cm_legacy` stands in for an older
version's `user://custom_media/`, `user://smoke_cm_data` for a custom data
folder (its media folder `user://smoke_cm_data/custom_media`). All removed
afterwards; the real `user://custom_media/` and `RS.settings` are not touched.

- `custom_media_root_follows_data_dir`: `RSCustomMedia.root_for_data_dir`
  gives `user://custom_media/` for the user data dir (with or without a
  trailing `/`) or a blank one, and `<data_dir>/custom_media` for a custom
  data folder; `RS.custom_media` uses the folder for `RSSettings.data_dir`
  with no legacy folder and nothing running. No custom data folder
  (`use_data_dir(<user data dir>)`): no legacy folder, `start_migration` /
  `migrate_now` do nothing. A custom one: root inside it, the old folder as
  `legacy_root`, nothing created; with no old media `start_migration` starts
  no thread, clears `legacy_root` and creates no folder.
- `custom_media_migration_move`: a `.wav` and an `.ogv` in the registry and an
  unrelated `notes.txt` in the old folder; the entries play from the old folder
  before. `migrate_now`: state `done`, both in the new folder byte-identical,
  gone from the old one, `notes.txt` untouched, no `.part`, registry and other
  settings unchanged and not saved, entries resolve into the new folder and
  play, and a new import lands in the new folder.
- `custom_media_migration_collision`: same name, other bytes. A registry file
  (`a.wav`): with a failing save the entry is rolled back, the old `a.wav`
  stays and plays from the old folder, the verified `a_2.wav` copy is kept
  but unused (a recovered `settings.tmp.tres` may point at it), state
  `partial`; with a working save that copy is reused (no `a_3.wav`) and the
  entry is renamed to `a_2.wav` (saved),
  the new folder's `a.wav` keeps its bytes and the old `a.wav` is deleted. An
  unregistered file (`b.mp3`) is kept as `b_2.mp3`. Same bytes in both
  (`c.ogg`, an earlier interrupted run): the old copy is dropped. The empty old
  folder is removed.
- `custom_media_migration_interrupted`: a stale `x.wav.part` in the new folder
  is removed first; a copy that fails part-way (`copy_fault_after_bytes`, as a
  full disk) leaves the original byte-identical, no `x.wav` / `.part` in the
  new folder, the entry still plays from the old folder (state `partial`)
  while a smaller file moves; the next run moves it (state `done`).
- `custom_media_migration_rerun`: a second run, and a fresh store as at the
  next start, change nothing (same files, no save, no thread); the old file
  showing up again with the same bytes is dropped, not copied as `z_2.wav`.
- `custom_media_migration_fallback`: a media folder that can't be created
  (its parent is a file): state `fallback`, the old folder stays the media
  folder, the file untouched and playing, an import goes into the old folder;
  a store with nothing to move falls back the same way at its first import.
  No engine error is raised (the path is checked before anything is created,
  `RSCustomMedia._make_dir_quiet`) and the blocking file is untouched. The
  same folder spelled differently is a no-op. The same folder through a
  symlink (only where `DirAccess.create_link` works, so usually skipped on
  Windows) is detected by the probe file and nothing is deleted.
- `custom_media_migration_background`: the launch path (`start_migration`)
  with two registered files and slowed chunks: while the first copy runs the
  store is busy (job `migrate`) and `import_file_async` and `remove_entry`
  are refused (`busy`, nothing changed); `shutdown()` mid-copy (as on quit):
  state `partial`, no `migration_finished`, both originals byte-identical in
  the old folder, nothing and no `.part` in the new folder; a later
  `start_migration` in the same frame (the cancelled worker's queued finish
  still pending, and ignored by its job serial) finishes the move: one
  `migration_finished` with the new run's result (`done`, both moved), files
  byte-identical in the new folder, entries play from there, nothing saved.
- `custom_media_async_import`: `import_file_async` with small slowed chunks:
  busy while copying (`busy_changed` true, frames keep coming), a second
  import refused (`busy`), nothing listed yet; when done the entry is added
  and saved once, the copy is byte-identical, no `.part`. `shutdown()`
  mid-copy (as on quit): the `.part` existed during the copy; afterwards no
  `.part` and no copy, registry unchanged, nothing saved, the awaiting call
  gets `copy_failed`, and the worker's late finish adds nothing.

### Custom media UI and playback (M5 Task 2, continued)

- `custom_media_playback` (after `reward_beer_nye`, overlay started), with a
  scratch store set as `RS.custom_media_player.store`: a `.wav` plays on one
  `AudioStreamPlayer` on the Effects bus, freed when it finishes; the `.ogv`
  shows layer 100 with a full-viewport `AspectRatioContainer` (fit) and an
  expanding `VideoStreamPlayer` on the Effects bus, playing, mouse ignored;
  when it finishes the layer hides, the stream is dropped and `video_ended`
  says `finished`. An EventSub channel-point reward titled like the entry
  plays it; an unknown title plays nothing; an entry named `Hydration Check`
  plays together with that built-in reward's water. Fallback without errors: an
  unknown id, a deleted copy, a copy overwritten with junk (corrupt video) and
  an emptied copy are all refused (`last_error` says why), nothing is added or
  shown, four refusals counted.
- `custom_media_no_frame_fallback` (#78 low, right after
  `custom_media_playback`): `requires_video_frame` is false for `headless`
  only (true for Windows, X11, Wayland, macOS) and the live player follows its
  display server; `is_video_frame` needs a sized texture. With a shortened poll
  (`video_frame_poll_frames = 5`, so the 1 s clip can't finish first) and
  `video_texture_probe` faking the frame: frame required + no frame drops the
  video as `failed` (`videos_failed` + 1, `last_error` "showed no picture",
  layer hidden, stream dropped); frame required + a 64x48 frame plays on with
  a 4:3 box; frame not required (the headless policy) + no frame plays on.
- `custom_media_pick_ignored_hidden` (#78 low, next): with the config window
  hidden (after Start), the agreement on and `RS.custom_media` on a scratch
  folder, `_on_custom_media_file_selected` imports nothing (no entry, no copy,
  no row), saves nothing (`settings_saves_ok` / `_refused` and the dirty flag
  unchanged), leaves the status line alone and counts
  `custom_media_picks_ignored`.
- Not covered headless: a real `.ogv` whose header is fine but whose frames
  don't decode (the dummy renderer makes no frame textures, so the no-frame
  path is driven through `video_texture_probe` above). Check by hand on a real
  display (docs/FEATURES.md manual checklist).

`config_warning_band` fails on 4441eec on `warning_outside_container` (the
label was child 0 of the VBox). Its top-row and height parts pass on 4441eec
too, because hidden children take no space.

All 78 checks are expected to pass (78 `SMOKE` lines including `isolation`; the
summary reads `SMOKE summary: 78 features OK`). That is the 69 from before,
less `config_late_fit` (removed with the late height fit), plus
`config_shown_once`, `config_warning_band`, `config_top_edge`,
`config_opaque`, `main_window_hold_policy`, the four `startup_*` checks and
`config_twitch_button` (which replaced `config_twitch_note`, so the count is
unchanged).

The config window lost the Twitch status label and the relay status label
(one to two lines each) and has no spacer or note under the Twitch button.
It is now five tabs, fitted to 728 x 573 at runtime (width fitted to the tab
titles with 8 px gaps; height 573 because the tallest tab needs it,
`CONFIG_WINDOW_HEIGHT` 560 is the minimum target; locked by `lock_height`; the old
single page was about 1094 px tall), checked by `config_tabs`,
`config_tab_spacing` and `config_height_lock`. Its
height never changes after it is shown: the connect result is the button's
own text, and drawers scroll inside their tab.

### Diagnostics upload (opt-in)

`RSDiagnostics` never reaches the real endpoint in the smoke test: when the
node is created, `_on_rs_child_entered` points its `endpoint_override` at a
closed loopback port (`DIAG_DEAD_ENDPOINT`), and the checks below point it at
their own `FakeHttpServer` (TCPServer on 127.0.0.1, records method, path,
headers and body, answers 200 or the `status_code` / `extra_headers` a check
sets). The logs come from a scratch folder in the
smoke data dir (`log_dirs_override`): `godot.log` and `older.log` full of
secrets and names (configured values written bare, short enough that only
collecting the real values removes them; generic JSON / header / IRC / URL /
JWT / e-mail / long-token forms; chatter names in this app's and Twitcher's
own log lines and in follow / sub / raid alert lines; a cached viewer whose
display name differs from the login; `#channel` names; IRC tags
(`display-name=`, `user-id=`, `room-id=`, `msg-param-*`); Windows, Linux and
macOS home folders), plus a `settings.tres`, a `.ogg` and a
`.cfg` that must never be read.

- `config_diagnostics` (config mode, before `config_shown_once`): caption,
  toggle, note, button + status sit below Toggle Debug View in that order;
  default off, button disabled, status "Turn on Share diagnostics first"; the
  Advanced tab fits its page; no window resize.
- `diagnostics_off_sends_nothing`: toggle off, the button handler, the
  disabled button's `pressed` signal and `send_report` all refuse; the stub
  gets nothing, no attempt is counted.
- `diagnostics_manual_sanitized`: toggle on through the control (setting
  follows, button enabled), the button sends one `manual` report: POST to
  `/api/overlay/diagnostics`, JSON content type, `Authorization: Bearer
  <device token>` (never in the body or URL), schema 1 with the expected
  fields only, log names exactly `godot.log` and `older.log`, the kept lines
  present, and no test secret, name, settings / media / cfg marker anywhere in
  the body (case-insensitive; problems print an index, never the value).
  Status "Sent". Everything restored, folder removed.
- `diagnostics_startup_off` (right after `startup_after_start`): Start ran the
  startup hook once with the toggle off; nothing sent.
- `diagnostics_startup_on`: toggle on, the startup report is sent once
  (trigger `startup`, same body checks); a second call sends nothing more.
- `diagnostics_no_token` (after `diagnostics_startup_on`): toggle on but no
  device token (settings field blank, env unset, `nivek_relay.env` pinned
  empty): button disabled, status "Pair this overlay with a device token to
  send diagnostics" on the clipped status line; the button handler, its
  `pressed` signal, `send_report` and the startup report all refuse, the stub
  gets nothing, no attempt is counted. Toggled off, "Turn on Share
  diagnostics first" wins; a token in settings re-enables the button. No
  window resize.
- `diagnostics_endpoint`: `endpoint_from_relay_url` cases (wss/ws/https/http,
  port, query and user info dropped, no scheme, blank → default, other scheme
  or no host → none) and `endpoint_url()` from `RS.settings.nivek_relay_url`,
  overridden by `NIVEK_DIAGNOSTICS_URL`. Nothing is sent.
- `diagnostics_sanitize`: `RSDiagnostics.sanitize` on fixed text; every
  secret / name form is gone (including a display name differing from the
  login, a localized display name in a "from" line, `#channel`, follow / raid
  alert lines and IRC tags), ordinary text (error codes, numbers, hosts,
  `user://` paths, colour codes) stays. Known names that are pattern words
  (`home`, `secret`, `Users`, `media`, `token`) still leave the home-folder
  user names and `client_secret` values removed and go as whole words only;
  `<user>` / `<redacted>` survive names `user` / `redacted`; an
  `<id>_<login>` word goes; a name with punctuation is bounded;
  `account_names` drops a `HOME` folder name that is not the account name
  (CI's `.../home`).
- `diagnostics_name_boundaries`: a known pure-ASCII name next to an emoji, a
  curly apostrophe, "…" or CJK text (before or after, any case) is replaced
  (non-ASCII characters are word boundaries for ASCII names); inside a longer
  ASCII word (`kevins`, `xkevin`, `kevin_x`) it stays; a non-ASCII display name
  and a punctuated name next to an emoji still go.
- `diagnostics_word_names` (after `diagnostics_no_token`): the CI leak end
  to end: `extra_names` adds `home`, `secret`, `users`, `media`, `token`, and
  a manual report to the stub still passes the body checks (no
  `smokelinuxuser` from `/home/smokelinuxuser/...`).
- `diagnostics_no_logs`: toggle on and paired, the log folder empty, then
  holding only a blank `godot.log`: `send_report` refuses with "No log files
  to send" (config status too), the stub gets nothing, no attempt counted.
- `diagnostics_http_status`: the stub answers 401, 413, 429 with
  `Retry-After: 90`, 429 without it and 500; the status (and the config
  label) reads "Device token rejected, pair again", "Report too large", "Try
  again in 2 min", the generic retry message and "Failed: HTTP 500";
  `http_failure_text` on fixed headers (any case, rounded up, at least 1 min,
  an HTTP date → generic).
- `settings_share_diagnostics_default`: default off; a `settings.tres`
  without the key loads it off with its other values kept, nothing migrated,
  and a re-save does not write the key.
- Upgrade (`upgrade_preserve`, `upgrade_turn_stream_off`):
  `share_diagnostics_default` (loads off, toggle off, button disabled, no
  report attempted at boot) and `share_diagnostics_saved_off` (still off and
  not written after the saves).

### Config window capture on a real display

`tests/config_capture.tscn` boots the main scene with the same isolation as
the smoke test, but on a real display driver (not `--headless`), so the config
window is a native window and the main window hold really runs. It prints
`CAPTURE` lines: the main window's hold, mode and size, the config window's
position, size and whether it is native, the theme's "panel" top edges, the
config window's opacity flags, its panel rect vs the window and viewport size,
the minimum alpha of the top 16 rows Godot rendered, and for every run (with
or without a state) one line
`CAPTURE state=<state|none> height=<h> window=<size> button_rect=<rect> button_size=<size> min_alpha_all=<a> ...`
with the config window's height and size, the Twitch button's rect and size,
the minimum alpha over the whole captured viewport, the button's text, font
colour and fade, and the plain fresh height, window and button rect it is
compared with. The image is the
config window's own viewport, so a strip the compositor shows outside it
(CLAUDE.md startup rule, see-through strip under the title bar; a stale
surface region after a resize) is not in it.
It saves the config window's image to the `--capture=<path>` user argument and
ends with `CAPTURE_OK` (`CAPTURE_FAIL`, exit 1, otherwise, also when the
minimum alpha of the top rows or of the whole viewport is below 1, the image
height differs from the window height, or the window height/size or the
button rect differ from the plain fresh layout). Wrapper (throwaway data dir,
relay env vars unset; X11 driver by default, which needs `DISPLAY`, e.g. from
`xvfb-run`; `CAPTURE_DRIVER=wayland` uses the Wayland driver and needs
`WAYLAND_DISPLAY`, i.e. a Wayland session or a nested/headless compositor):

```sh
xvfb-run -a bash tests/run_capture.sh <godot> /tmp/config.png
CAPTURE_DRIVER=wayland bash tests/run_capture.sh <godot> /tmp/config.png
```

An optional third argument (or `CAPTURE_STATE`) renders the config window in
one Twitch state, for screenshots, through the same RSTwitcher test seams as
`config_twitch_button` (no network, no `auth.conf` read or written): `fresh`
(no saved sign-in, "Connect with Twitcher"), `saved` (a saved sign-in at
launch, "Reconnect with Twitcher"), `connected` (stubbed success: the button
reads "Connected!" in green, held mid-fade), `error` (stubbed failure: red
"Connect failed: ..." in the button, held mid-fade) or `settled` (stubbed
success, fade stepped to the end: "Reconnect with Twitcher" in the theme's
colours). The mid-fade captures are deterministic: the result's tween is
paused at once and stepped with `custom_step` to `CAPTURE_FADE_AT` (0.3) of
the way to the normal font colour, and stays paused through the settle frames
and any hold. Before applying the state the run records the plain fresh
layout (no saved sign-in, "Connect with Twitcher"; for `saved` it checks the
launch label first, then shows the fresh one for the measurement) and
prints it as `CAPTURE fresh base ...`. It fails if the button's text or colour
is not as expected for the state, or if the window height/size or the button
rect differ from that fresh layout (the config window never resizes after it
is shown, and the button's size does not depend on its text).

```sh
for s in fresh saved connected error settled; do
  xvfb-run -a bash tests/run_capture.sh <godot> /tmp/config-$s.png $s
done
```

To capture the real window with its compositor frame (title bar, decorations,
anything outside Godot's viewport), set `CAPTURE_HOLD` to a number of seconds
(default 0, which keeps the CI behaviour). Once the state is reached and drawn
the run prints `CAPTURE_READY state=<state|none> height=<h>` (flushed; on a
release build also on stderr) and keeps the window unchanged for that long (the
result's fade stays paused in `connected` / `error`; the run fails if the
window changes size or hides, or the button's text or fade changes, during the
hold). Take the screenshot with the
compositor's own tool after that line (e.g. `grim` on Wayland, `import` on
X11); the run then saves the viewport PNG, checks the alpha as above and
prints `CAPTURE_OK`. The hold is added to `CAPTURE_TIMEOUT`.

```sh
CAPTURE_DRIVER=wayland CAPTURE_HOLD=6 bash tests/run_capture.sh <godot> /tmp/config-connected.png connected
```

Under a bare Xvfb there is no window manager, so a minimize request changes
nothing on screen and the X11 driver may still report the main window as
windowed; run a window manager inside Xvfb to see the minimize take effect.
Wayland (layer shell) and Windows still need a by-eye check (manual
checklist).

### Chaos mode frame-time benchmark

`tests/chaos_bench.tscn` (wrapper `tests/run_chaos_bench.sh`, same isolation as
`run_capture.sh`) measures frame time with many beans on a real display. It
starts the overlay through Save & Start, prints a `BENCH baseline ...` line (no
beans, no effects), then for each bean count spawns fake beans (same
`RSBeansParam` as `RSCustom.spawn_fake_beans`, in waves of <= 100 straight into
`RSPhysicsScene.add_image_bodies`, so the `!b` clamp of counts above 100 does
not apply), turns on speed lines, snow and zero-G, settles and records:
`BENCH beans=<n> bodies=<obj_count> frames=<k> avg_ms=.. p95_ms=.. max_ms=.. fps=.. phys_avg_ms=.. phys_max_ms=..`.
The count runs use chaos mode's boosted snow (no fire, no waves timing).
Frame rate is uncapped unless `--capped`. `--chaos-capture=<png>` runs only the
real chaos bundle as shipped (840 beans in waves, shakes, zero-G, fire),
saves the viewport at 40 % of it and prints its steps, wave sizes, peak and
end body counts, then `BENCH chaos_bundle beans=840 bodies=<at 40 %> ...` with
avg/p95/max over the whole bundle. Under Xvfb GL is
software (see the adapter in `BENCH_INFO`); run it in a real session for real
numbers.

```sh
bash tests/run_chaos_bench.sh <godot>
bash tests/run_chaos_bench.sh <godot> --counts=69,500,1200 --capture=/tmp/bench --capture-at=1200
bash tests/run_chaos_bench.sh <godot> --chaos-capture=/tmp/chaos-before.png
```

## Turning failures into GitHub issues

Repo: **debugging-in-prod/ridiculous-stream-overlay**.

Rules:
- **One issue per failing feature line** (`SMOKE <name> FAIL …`), per timeout,
  or per failed manual-checklist item. Don't bundle them.
- **Search first** so you don't file duplicates. If an issue exists, add your
  platform and log as a comment:
  `gh issue list -R debugging-in-prod/ridiculous-stream-overlay --search "<name> in:title" --state all`
- **Labels:** `bug`, plus the platform you saw it on: `linux` and/or
  `windows`. If both show it, use both labels on one issue.
  - The `windows` label exists. **`linux` doesn't exist yet**; create it once:
    `gh label create linux -R debugging-in-prod/ridiculous-stream-overlay --color FCC624 --description "Linux-specific"`
- **Title:** `smoke: <feature name> fails – <short symptom>`. For a hang use
  `smoke: timeout after <last SMOKE line>`. For a manual item use
  `manual: <checklist item>`.

Body template:

````markdown
## What failed
`SMOKE <name> FAIL <detail>`  (or: timeout / manual checklist item "<item>")

## Environment
- OS / session: e.g. Pop!_OS 24.04, Wayland (COSMIC) | Windows 11 23H2
- Godot: 4.6.1-stable, native / Flatpak / patched (godot-patches)
- Commit: `git rev-parse --short HEAD`

## Repro steps
1. `git checkout <commit>`
2. `tests/run_smoke.sh <godot>`  (or `tests\run_smoke.ps1 <godot>`)
3. Observe the line above. (Manual items: the exact clicks and what you saw.)

## Expected
<the "Correct run" column for this feature in docs/FEATURES.md>

## Log excerpt
```
<the FAIL line, the 10-20 lines before it, any SCRIPT ERROR / backtrace lines,
 and the final "SMOKE summary" line>
```

## Notes
<entry point from docs/FEATURES.md, suspected cause if known>
````

Filing from the command line (after checking that the log excerpt contains no
tokens or other secrets):

```bash
gh issue create -R debugging-in-prod/ridiculous-stream-overlay \
  --title "smoke: <feature name> fails – <short symptom>" \
  --label bug --label linux \
  --body-file /tmp/issue.md
```

Log hygiene: the throwaway data dir means logs shouldn't contain your
credentials. Still, skim the excerpt before posting. Never attach
`settings.tres`, `nivek_relay.env`, `twitch_oauth_*.tres`, or a log from a run
that used your real data dir.
