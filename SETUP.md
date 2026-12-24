# Setup

How to get Ridiculous Stream from a fresh clone to a working overlay, written
for people and for coding agents (Claude Code, Gemini, Grok Bot and others).
Each step says who does it. For background see [README.md](README.md); for the
tests, [docs/TESTING.md](docs/TESTING.md).

The only setup a streamer has to do by hand is:

1. the **Twitch sign-in** at peanutbudderbot.com, and
2. the **device token** from there, given to the overlay. It carries all
   Twitch events, chat commands and calls to Twitch.

Everything else has a default.

## Rules for agents

- **The streamer signs in to Twitch and accepts any consent screen in their
  own browser.** An agent never does that step and never asks for the result.
- **Tokens and secrets never go in a repo file or in agent chat.** That
  covers the device token and `settings.tres`. Don't ask the streamer to paste them to you, don't
  `cat`/print `settings.tres` or `nivek_relay.env`, and don't
  commit them. The streamer types them into the config window (or sets the
  env var) themselves.
- To check the state of an install, run the [self-check](#5-self-check). It
  prints only PASS / FAIL / SKIP and the source of a value, never the value.

## 1. Install Godot 4.6.1 (agent or streamer)

Use the **standard** Godot 4.6.1 build (not .NET; the project is GDScript
only). CI uses exactly this version. Downloads:
<https://github.com/godotengine/godot/releases/tag/4.6.1-stable>.

**Linux (x86_64)**

```bash
mkdir -p ~/godot && cd ~/godot
curl -fLO https://github.com/godotengine/godot/releases/download/4.6.1-stable/Godot_v4.6.1-stable_linux.x86_64.zip
echo "cecd0cb6b55e931318a9d7237dc4197d69ea914966787a454808523626e2789f  Godot_v4.6.1-stable_linux.x86_64.zip" | sha256sum -c -
unzip Godot_v4.6.1-stable_linux.x86_64.zip
chmod +x Godot_v4.6.1-stable_linux.x86_64
export GODOT=~/godot/Godot_v4.6.1-stable_linux.x86_64   # used by the scripts below
```

(The checksum is the one `.github/workflows/ci.yml` pins.) On Wayland a stock
Godot runs the overlay as an ordinary window; a true always-on-top,
click-through overlay needs the patched engine: see [LINUX.md](LINUX.md).

**Windows (64-bit)**

Download `Godot_v4.6.1-stable_win64.exe.zip` from the release page and unzip
it, e.g. to `C:\Godot\`. It holds `Godot_v4.6.1-stable_win64.exe` (to run the
overlay) and `Godot_v4.6.1-stable_win64_console.exe` (use this one for the
scripts, so their output is captured):

```powershell
$env:GODOT = 'C:\Godot\Godot_v4.6.1-stable_win64_console.exe'
```

## 2. Get the project and import it (agent or streamer)

```bash
git clone https://github.com/debugging-in-prod/ridiculous-stream-overlay.git
cd ridiculous-stream-overlay
"$GODOT" --headless --path . --import
```

(Windows: `& $env:GODOT --headless --path . --import`.) The import only
writes the gitignored `.godot/` folder. If you skip it, the app's first
autoload (`RSBoot`) runs it and restarts once on an editor build, or stops
with the command to run.

## 3. Twitch sign-in (streamer)

Sign in with Twitch at <https://peanutbudderbot.com> with the account you
stream from, and accept the consent screen. If you signed in there a long time
ago, do it once more: nivek needs the current permissions to post in chat,
raid, send shoutouts and change the title for you. You don't need a Twitch
application, a client ID or a secret.

## 4. Device token (streamer)

Create a device token on the peanutbudderbot.com dashboard (it is shown once;
treat it like a password; a new one replaces the old one). Put it in **one** of
these; the first one set wins:

1. The environment variable `NIVEK_DEVICE_TOKEN` in the environment that
   starts Godot. The streamer sets it, e.g. in their shell profile or, on
   Windows, in System Properties > Environment Variables.
2. `nivek_relay.env` in the repo folder (`cp nivek_relay.env.example
   nivek_relay.env`, then fill in `NIVEK_DEVICE_TOKEN=`). The file is
   gitignored; never commit it. The test scripts refuse to run in a checkout
   that has it.
3. The **device token** field in the config window: start the overlay with
   `"$GODOT" --path .` (Windows:
   `Godot_v4.6.1-stable_win64.exe --path C:\path\to\ridiculous-stream-overlay`),
   paste it and press Enter. Only the config window appears; nothing connects
   yet. The field's tooltip shows whether an env var or `nivek_relay.env`
   overrides it, and the relay state after Start.

The field is saved in `settings.tres` in the app's data folder (outside the
repo: `~/.local/share/godot/app_userdata/Ridiculous Stream/` on Linux,
`%APPDATA%\Godot\app_userdata\Ridiculous Stream\` on Windows, unless
`settings.ini` there names another folder).

Your channel ID and name are filled in on the first connection; nothing else
needs typing.

The relay URL defaults to `wss://peanutbudderbot.com/api/overlay/connect`
(`NIVEK_RELAY_URL` overrides it). There is no OS keychain support yet.

## 5. Self-check

One command checks the install and prints one line per check:

```bash
tests/self_check.sh                     # uses $GODOT, else godot4/godot on PATH
tests/self_check.sh --godot /path/to/godot
tests/self_check.sh --online            # also: is the relay reachable?
tests/self_check.sh --auth              # also: does the device token work?
```

```powershell
powershell -ExecutionPolicy Bypass -File tests\self_check.ps1 -Godot C:\Godot\Godot_v4.6.1-stable_win64_console.exe
powershell -ExecutionPolicy Bypass -File tests\self_check.ps1 -Online
powershell -ExecutionPolicy Bypass -File tests\self_check.ps1 -Auth
```

It is offline unless you pass `--online` / `-Online` (reachability only, no
credentials sent) or `--auth` / `-Auth` (see below), prints no token, and writes nothing in your data folder. Exit code
0 means nothing failed.

`--auth` / `-Auth` logs in for real and needs Godot: `relay_auth` sends your
device token to the nivek relay the way the overlay does and passes when the
relay accepts it. The token is never printed. It can't tell whether nivek's
Twitch sign-in is still valid; if it isn't, the overlay says so in its log and
in the device token field's tooltip.
**Close the overlay first**: the relay keeps one connection per streamer, so
the check disconnects a running overlay. It reconnects on its own and gets the
missed events replayed, but a replayed channel-point redeem or Turn Stream Off
Power-up runs no effect. The gap lasts while the check is connected (it starts
from the overlay's saved relay position, so usually a moment, at most about
15 s) plus the overlay's reconnect delay.

A finished setup looks like:

```
PASS godot_binary /home/you/godot/Godot_v4.6.1-stable_linux.x86_64
PASS godot_version 4.6.1.stable.official.<build>
PASS class_cache up to date (classes=...)
PASS data_dir /home/you/.local/share/godot/app_userdata/Ridiculous Stream (settings.tres found)
PASS device_token set (source: env NIVEK_DEVICE_TOKEN)
SKIP relay_reachable (offline; pass --online)
SKIP relay_auth (opt-in; pass --auth)
self_check: PASS (5 passed, 2 skipped)
```

With `--auth` the `relay_auth` line reads like:

```
PASS relay_auth peanutbudderbot.com accepted the device token (ready; 0 replayed event(s) ignored; follows from the relay)
```

What a FAIL means:

| Line | Do this |
|---|---|
| `godot_binary` / `godot_version` | Install Godot 4.6.1 (step 1) and pass `--godot` or set `GODOT`. |
| `class_cache` | Run the import command it prints (step 2). |
| `device_token` | Step 4. |
| `relay_reachable` | Network, DNS or firewall. This only tests that the host answers; no token is sent. |
| `relay_auth` (`--auth`) | "rejected": the device token is wrong or revoked; create a new one and set it (step 4). "no device token": step 4. "could not connect" / "no answer": network, or a wrong `NIVEK_RELAY_URL`. |

All options and the exact rules: [docs/TESTING.md → Setup
self-check](docs/TESTING.md#setup-self-check).

## 6. Tests (agent)

Run them from a clean clone **without** `nivek_relay.env` and with
`NIVEK_DEVICE_TOKEN` / `NIVEK_RELAY_URL` unset; they use throwaway data
folders, never the streamer's settings.

- **Linux:** `tests/verify_isolation.sh "$GODOT"` (explicit binary path, Godot
  4.6). It runs the isolation check, the laser stress test, the smoke suite,
  the upgrade and stale-cache cases and the self-check test, and ends with
  `verify_isolation: PASS`. This is what CI runs on every pull request. Don't
  run it on the streaming PC.
- **Windows:** `tests\run_smoke.ps1` for the isolation check, laser stress
  and smoke suite (commands in [docs/TESTING.md](docs/TESTING.md#running-on-windows-powershell)),
  plus `tests\run_upgrade.ps1`.
- Single runs: `tests/run_smoke.sh "$GODOT"` (smoke suite, ends with
  `SMOKE_ALL_OK`); laser stress:
  `SMOKE_SCENE=res://tests/laser_stress.tscn SMOKE_MARKER=STRESS_OK tests/run_smoke.sh "$GODOT"`.

## 7. What "working" looks like

- `tests/self_check.sh` (or `.ps1`) ends with `self_check: PASS`.
- Launching logs one `RSBOOT ok ...` line and the `RIDICULOUS STREAM STARTED`
  banner, and only the config window is on screen.
- **Save & Start Overlay** closes the config window and shows the transparent
  overlay with the floating menu. The log then shows
  `nivek relay starting -> ...` and `nivek relay caught up (ready) at seq N`;
  reopened from the floating menu, the device token tooltip reads "Relay
  connected." and **Channel** shows your channel's name.
- A test redeem, cheer or extension purchase plays its effect once (events
  that arrived before Start are replayed once after it).

Still to confirm by eye on each machine: transparency, always-on-top,
click-through and window fit ([manual checklist](docs/FEATURES.md#manual-by-eye-checklist)).
