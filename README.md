# Ridiculous Stream

A transparent, click-through Godot overlay for Twitch streams, with Twitch chat
and channel-point actions, physics-based effects, follow/raid/sub alerts, user
management and session summaries. It is meant to run on Windows and Linux.

This is a GDScript fork of
[iRadEntertainment/ridiculous-stream-overlay](https://github.com/iRadEntertainment/ridiculous-stream-overlay).
Upstream has moved to Godot 4.7 with C#. This fork stays on Godot 4.6 and
GDScript; see [ROADMAP.md](ROADMAP.md).

**New install? Follow [SETUP.md](SETUP.md)** (Godot 4.6.1, Twitch sign-in,
device token, the one-command self-check `tests/self_check.sh` /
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
- A Twitch account and a Twitch application (client ID and secret) for Twitch
  features.
- Optional: a nivek relay device token for Bits/extension events and chat
  commands (`!b`, `!nuke`, ...; they come only through nivek).

## Opening and running the project

1. Clone the repository and open `project.godot` in the Godot 4.6 editor, or
   run `<godot-binary> --path <repo>`. Let the first import finish.
2. Enabled editor plugins (**Project Settings > Plugins**) are `kanban_tasks`,
   `script-ide` and `twitcher`, all bundled. The upstream local tools
   `editorscriptmanager` and `ridiculous_coding` are not enabled and not in
   the repo.
3. Press **F5**. The `RS` autoload loads `rs_main.tscn`; the configured main
   scene is `instances/empty.tscn`. The app opens in config mode: only the
   config window, a normal native window, is on screen. The overlay (main)
   window stays off screen until Start: minimized on Windows and X11 (a taskbar
   entry remains); on Wayland with the patched engine it can't be hidden, so it
   draws nothing and lets every click through. At this point nothing is connected
   and nothing of the overlay shows or plays: no Twitch EventSub/chat, no nivek
   relay. "Connect with Twitcher" only signs you in; a short "Connected!" (or
   "Connect failed: ...") note under it confirms, and once a sign-in is saved
   the button reads "Reconnect with Twitcher". Press **Save & Start
   Overlay** to save the settings, close the config window and start the
   transparent overlay; Twitch and the relay connect then. Events that arrived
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

## Twitch setup

Twitch credentials come from `settings.tres` in the data directory (see below),
not from `rs_main.tscn`. The secret baked into that scene is encrypted per
install and cannot be decrypted on your machine; if it is used, Twitch sign-in
looks successful but EventSub keeps reconnecting with code 4003.

Enter your Twitch application's client ID and secret in the config window:
open **+ Twitch app credentials** (right above **Connect with Twitcher**), fill
both fields and press Enter, **Connect with Twitcher** or the primary button.
The secret field is masked and always shows blank; a blank field keeps the
saved value, and **Forget saved** clears both on the next save.
Nothing else needs editing by hand:
- **Redirect URL**: the drawer shows it read-only (`http://localhost:18297`,
  the one the sign-in listens on). Add exactly that URL as an OAuth Redirect
  URL of your Twitch application. A blank `redirect_url` in `settings.tres`
  means this default.
- **Broadcaster**: press **Connect with Twitcher** and sign in in the browser.
  A blank `broadcaster_id` (and a blank `broadcaster_name`) is filled from the
  account you signed in with and saved. A saved value is never replaced; to
  change channel, edit `broadcaster_id` / `broadcaster_name` in
  `settings.tres` with the app closed.

Changing the client ID (another application, or **Forget saved**) also clears
the saved Twitch sign-in, because a token only works with the application that
issued it; sign in again afterwards. While the overlay is running, the new ID
is saved but the current sign-in keeps chat and events up until the next
**Reconnect with Twitcher** or restart, which then clears it. If reading your
account after the sign-in stalls, the connect fails after 15 s with "signed in,
but could not read your Twitch account" instead of hanging.

Without a Twitch application the overlay runs relay-only: with just a
peanutbudder device token, **Save & Start Overlay** starts the relay and leaves
Twitch off (one warning in the log, no reconnect loop).

Keep credentials and tokens out of commits and builds. The OAuth resource files
`twitch_oauth_setting.tres` and `twitch_oauth_token.tres` are gitignored.

## nivek relay (optional)

The relay delivers cheers, power-ups, Twitch Extension interactions and slot
machine spins over a websocket and replays missed events. To enable it:

```bash
cp nivek_relay.env.example nivek_relay.env   # gitignored; paste the device token
```

The token is looked up in this order: the `NIVEK_DEVICE_TOKEN` environment
variable, `nivek_relay.env`, then the device token field in the config window.
Without a token the relay is disabled and cheers come from Twitch EventSub.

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
| `addons/twitcher/` | Bundled Twitcher 2.2.2 and its dependencies |
| `addons/godot-rapier2d/` | Native Rapier2D physics extension |
| `addons/rs_clickthrough/` | Windows click-through GDExtension (C++; see its README to rebuild) |
| `godot-patches/` | Engine patches for the Linux/Wayland overlay |
| `local_res/`, `ui/`, `shaders/` | Media, UI assets and visual effects |
| `tests/` | Automated headless smoke and stress tests |
| `test/`, `tools/`, `example/` | Manual experiments, developer tools and examples |

Generated Twitch API files can be overwritten by regeneration; consult
`addons/twitcher/generated/README.md` before changing them.

## License

Project code is covered by the root [MIT license](LICENSE). Bundled dependencies
include their own license files. Review third-party media and font licenses
separately before redistributing assets.
