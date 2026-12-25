# Ridiculous Stream

A transparent, click-through Godot overlay for Twitch streams, with chat-command
and channel-point actions, physics-based effects, follow/raid/sub alerts, user
management and session summaries. It is meant to run on Windows and Linux.

This is a GDScript fork of
[iRadEntertainment/ridiculous-stream-overlay](https://github.com/iRadEntertainment/ridiculous-stream-overlay).
Upstream has moved to Godot 4.7 with C#. This fork stays on Godot 4.6 and
GDScript; see [ROADMAP.md](ROADMAP.md).

**New install? Follow [SETUP.md](SETUP.md)** (Godot 4.6.1, device
token, the one-command self-check `tests/self_check.sh` /
`tests/self_check.ps1`, and what "working" looks like). It is written for
people and for coding agents.

Channel-specific behaviour of the author's channel is off by default (see
[Kevin channel extras](docs/FEATURES.md#kevin-channel-extras-kevin_channel_extras-off-by-default)).

## Development requirements

- Godot **4.6**. A stock (non-.NET) build works; no .NET SDK is needed.
- Linux/Wayland: a true overlay (always-on-top, click-through) needs the
  patched engine. See [LINUX.md](LINUX.md) and
  [godot-patches/README.md](godot-patches/README.md). On a stock Godot it runs
  as an ordinary window.
- The bundled add-ons and native libraries, including Rapier2D and the
  `rs_clickthrough` GDExtension.
- A Twitch account signed in at <https://peanutbudderbot.com> and a device
  token from there. All Twitch events, chat commands and calls to Twitch go
  through it (the nivek relay); without one the overlay starts but nothing
  from Twitch arrives.

## Opening and running the project

1. Clone the repository and open `project.godot` in the Godot 4.6 editor, or
   run `<godot-binary> --path <repo>`. Let the first import finish.
2. Enabled editor plugins (**Project Settings > Plugins**) are `kanban_tasks`
   and `script-ide`, both bundled. The upstream local tools
   `editorscriptmanager` and `ridiculous_coding` are not enabled and not in
   the repo.
3. Press **F5**. The `RS` autoload loads `rs_main.tscn`; the configured main
   scene is `instances/empty.tscn`. The app opens in config mode: only the
   config window, a normal native window, is on screen. The overlay (main)
   window stays off screen until Start: minimized on Windows and X11 (a taskbar
   entry remains); on Wayland with the patched engine it can't be hidden, so it
   draws nothing and lets every click through. At this point nothing is connected
   and nothing of the overlay shows or plays. Press **Save & Start Overlay** to
   save the settings, close the config window and start the transparent
   overlay; the nivek relay connects then. Events that arrived
   before that are not lost: nivek keeps them and replays them once the relay
   connects, so they play once, after Start. Closing the config window with its
   X at this point quits the app.
   The floating menu's settings button brings the config window back while the
   overlay keeps running. Its button then reads **Save & Return**; its X goes
   back to the overlay without saving (toggles still save themselves as you
   click them, as before; an edited device token is discarded).

After a `git pull`, the gitignored `.godot/` import cache can be out of date
(new `class_name` scripts are missing from it). The first autoload,
`classes/RSBoot.gd`, checks this at startup before `RS` does anything. With an
editor build of Godot it runs `<godot> --headless --path <repo> --import`
once and restarts the app with the same command line. If that doesn't fix
it, or the binary is not an editor build, it shows an error with that
command and quits (exit code 3) instead of half-starting. A normal start
logs one `RSBOOT ok ...` line.

## Twitch and the nivek relay

The overlay doesn't sign in to Twitch itself. You sign in once at
<https://peanutbudderbot.com>, create a device token there and give it to the
overlay. nivek, the server behind it, then:

- sends the Twitch events (cheers, channel-point redemptions, follows, subs,
  raids), Power-ups, slot machine spins and chat commands over a websocket, and
  replays the ones the overlay missed;
- makes the overlay's calls to Twitch: chat replies, announcements, shoutouts,
  raids, the stream title, rewards, and user and stream lookups
  (`classes/RSTwitchApi.gd`).

Paste the token in the config window's device token field, or:

```bash
cp nivek_relay.env.example nivek_relay.env   # gitignored; paste the device token
```

The token is looked up in this order: the `NIVEK_DEVICE_TOKEN` environment
variable, `nivek_relay.env`, then the config window field. Without one, no
event arrives and calls to Twitch are skipped with a warning in the log.

Your channel (**Channel** in the config window) is filled in on the first
connection. A saved value is never replaced; to change channel, edit
`broadcaster_id` / `broadcaster_name` in `settings.tres` with the app closed.

If nivek says the Twitch sign-in is missing, expired or lacks a permission, the
log and the device token field's tooltip say so: sign in again at
peanutbudderbot.com. The overlay keeps running meanwhile; only the calls that
need it are skipped.

Raw chat messages are not sent to the overlay, so features that read chat text
are idle (see [docs/FEATURES.md](docs/FEATURES.md)).

Settings from versions that had their own Twitch application (client ID,
secret, redirect URL) are ignored but kept in `settings.tres`. Keep it and your
device token out of commits and builds.

## OBS

The OBS WebSocket module (`lib/no-obs-ws/`) is currently disabled in code
(`RSMain.start_everything`). OBS buttons and rewards only log a warning. Its
input, scene and filter names are hardcoded to the author's setup in
`lib/no-obs-ws/NoOBSWS.gd` and `classes/RSCustom.gd`.

## Settings and local data

`user://settings.ini` selects the application's data directory. It defaults to
Godot's user-data directory (for example
`~/.local/share/godot/app_userdata/Ridiculous Stream` on Linux,
`%APPDATA%\Godot\app_userdata\Ridiculous Stream` on Windows). That directory
holds `settings.tres`, user records, summaries, caches and custom media
folders. Back it up before experimenting. `settings.tres` can contain
credentials, so never commit or share it.

If `settings.tres` exists but can't be read (damaged, or not a settings
file), or is incomplete (cut off, for example by a crash or a full disk), the
overlay starts with default settings but never overwrites the file. It writes
a copy next to it, `settings.tres.unreadable-<UTC time>`, saves nothing for
the rest of the session, and shows a warning at the top of the config window.
Fix or restore the file (or delete it to start fresh), then restart. If a
complete `settings.tmp.tres` (left by an interrupted save) is next to the
broken file, the overlay uses that instead, after keeping the same
`settings.tres.unreadable-<UTC time>` copy of the broken file; if that copy
can't be written, nothing is saved for the session and the config window
warns. The same
save block, without a copy, applies when `settings.ini` can't be read or names
a folder that can't be used. `settings.ini` itself is only written when it
doesn't hold the data folder yet.

Every save writes `settings_file_begin = true` as the first setting and
`settings_file_end = true` as the last; that is how a cut-off file is
recognised, so keep both lines when you edit `settings.tres` by hand (add
your own lines anywhere). When an update renames a setting, a copy of the old
file is kept first as `settings.tres.pre-migration-<UTC time>`. Settings
written by a newer version that this version doesn't know are kept and
written back unchanged.

Media you add (sounds, videos, custom beans) stays on your PC. Godot plays
WAV, Ogg Vorbis and MP3 audio, and Ogg Theora (`.ogv`) video. Convert other
video formats yourself, for example
`ffmpeg -i input.mp4 -q:v 6 -q:a 6 -g:v 64 output.ogv`.

Git ignore rules do not control which files Godot includes in an export.

## Platform status

| | Windows | Linux |
| --- | --- | --- |
| Click-through | `classes/RSMousePass.gd` + the `rs_clickthrough` GDExtension (`addons/rs_clickthrough/bin/*.dll`) | Wayland (patched engine): input regions. X11: the GDExtension's Linux build is a stub, so likely broken. |
| Always-on-top | `Window.always_on_top` | Patched engine only (layer-shell) |
| Transparency | Re-asserted on resize/focus/startup (`classes/RSDisplay.gd`) | Needs a compositor |

The headless smoke test has wrappers for both. The manual by-eye checklist
(transparency, always-on-top, click-through, window fit) has not yet passed on
Windows. macOS is untested. A few features are Windows-only (the Brave history
reward and the floating-menu test button, which uses PowerShell).

## Testing

- Feature inventory and manual checklist: [docs/FEATURES.md](docs/FEATURES.md).
- Setup self-check (offline unless `--online` or `--auth`):
  `tests/self_check.sh` / `tests/self_check.ps1`, see [SETUP.md](SETUP.md#5-self-check).
- Headless smoke test, laser stress test and isolation check:
  [docs/TESTING.md](docs/TESTING.md).
  Use the wrappers (`tests/run_smoke.sh`, `tests/run_smoke.ps1`); they use a
  throwaway data directory so your real settings and relay cursor are not
  touched.

`test/` holds manual developer scripts, not automated tests; see
[docs/TESTING.md](docs/TESTING.md#test-and-tests).

## Code and dependencies

| Location | Purpose |
| --- | --- |
| `RSMain.gd`, `rs_main.tscn` | Application startup, global services and UI |
| `classes/` | Application behaviour, settings and data models |
| `instances/` | Feature scenes and their scripts |
| `lib/no-obs-ws/` | OBS WebSocket integration with application-specific actions |
| `lib/games_info/` | Steam and itch.io information |
| `lib/polygon2d-fracture/` | Polygon fracture support |
| `addons/godot-rapier2d/` | Native Rapier2D physics extension |
| `addons/rs_clickthrough/` | Windows click-through GDExtension (C++; see its README to rebuild) |
| `godot-patches/` | Engine patches for the Linux/Wayland overlay |
| `local_res/`, `assets/`, `ui/`, `shaders/` | Media, UI assets and visual effects |
| `tests/` | Automated headless smoke and stress tests |
| `test/`, `tools/` | Manual experiments and developer tools |

## License

Project code is covered by the root [MIT license](LICENSE). Bundled dependencies
include their own license files. Review third-party media and font licenses
separately before redistributing assets.
