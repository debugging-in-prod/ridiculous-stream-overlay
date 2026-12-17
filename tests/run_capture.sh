#!/usr/bin/env bash
# Runs res://tests/config_capture.tscn on a real display (not --headless) and
# saves an image of the config window.
#
# Usage:
#   xvfb-run -a bash tests/run_capture.sh GODOT OUT.png [STATE]       (X11, Xvfb)
#   CAPTURE_DRIVER=wayland bash tests/run_capture.sh GODOT OUT.png [STATE]
#     GODOT   path to a Godot 4.6 binary (default: $GODOT, then godot4/godot on PATH)
#     OUT     where to write the PNG (default: ./config_capture.png)
#     STATE   optional Twitch state to render: fresh, saved, connected, error or
#             settled (default: $CAPTURE_STATE, else none; see
#             tests/config_capture.gd). connected/error hold the result in the
#             Twitch button mid-fade (tween paused and stepped), settled steps
#             it to the end.
#
# Environment (all optional):
#   CAPTURE_DRIVER   display driver: x11 (default; needs DISPLAY, e.g. from
#                    xvfb-run) or wayland (needs WAYLAND_DISPLAY: run it inside
#                    a Wayland session or a nested/headless compositor; the
#                    window appears on that compositor)
#   CAPTURE_TIMEOUT  seconds before the run is killed (default 60; CAPTURE_HOLD
#                    is added to it)
#   CAPTURE_STATE    same as STATE
#   CAPTURE_HOLD     seconds to keep the window unchanged after the state is
#                    reached (default 0, as in CI). The run prints
#                    "CAPTURE_READY state=<s> height=<h>" when the hold starts,
#                    so an external compositor screenshot tool can capture the
#                    real window (with its title bar/frame) after that line,
#                    e.g. CAPTURE_HOLD=6. Works the same on X11 and Wayland.
#
# Every run prints "CAPTURE state=<state|none> height=<h> window=<size>
# button_rect=<rect> button_size=<size> min_alpha_all=<a> ..." (the config
# window height and size, the Twitch button's rect and size, and the lowest
# alpha over the whole captured viewport) and fails if min_alpha_all < 1, or if
# the window height/size or the button rect differ from the plain fresh layout
# recorded in the same run before the state is applied.
#
# Same isolation as tests/run_smoke.sh: a fresh throwaway user data dir
# (XDG_DATA_HOME, RSO_SMOKE_DATA_DIR) and the relay env vars unset, so real
# settings, tokens and the relay cursor are never touched. The scene stubs the
# network itself. Under a bare Xvfb there is no window manager, so a minimize
# request has no effect on screen; the log still prints what the app asked for.
#
# Exit code: 0 only if CAPTURE_OK appears and Godot exits 0.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
GODOT_BIN="${1:-${GODOT:-}}"
OUT="${2:-$PWD/config_capture.png}"
DRIVER="${CAPTURE_DRIVER:-x11}"
TIMEOUT="${CAPTURE_TIMEOUT:-60}"
STATE="${3:-${CAPTURE_STATE:-}}"
HOLD="${CAPTURE_HOLD:-0}"
if ! [[ "$HOLD" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
	echo "run_capture: CAPTURE_HOLD='$HOLD' is not a number of seconds >= 0." >&2
	exit 2
fi
export CAPTURE_HOLD="$HOLD"
# The hold counts on top of the timeout (whole seconds, rounded up).
TIMEOUT=$(( TIMEOUT + ${HOLD%%.*} + 1 ))

if [[ -z "$GODOT_BIN" ]]; then
	if command -v godot4 >/dev/null 2>&1; then GODOT_BIN="godot4"
	elif command -v godot >/dev/null 2>&1; then GODOT_BIN="godot"
	else
		echo "run_capture: no Godot found. Pass the binary as arg 1 or set GODOT." >&2
		exit 2
	fi
fi
OUT="$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"

case "$DRIVER" in
	wayland)
		if [[ -z "${WAYLAND_DISPLAY:-}" ]]; then
			echo "run_capture: CAPTURE_DRIVER=wayland but WAYLAND_DISPLAY is not set (run it inside a Wayland session or compositor)." >&2
			exit 2
		fi
		;;
	x11)
		if [[ -z "${DISPLAY:-}" ]]; then
			echo "run_capture: no DISPLAY for the x11 driver. Run it under xvfb-run -a, or set CAPTURE_DRIVER=wayland in a Wayland session." >&2
			exit 2
		fi
		;;
esac

CACHE_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}"
mkdir -p "$CACHE_ROOT"
DATA="$(mktemp -d "$CACHE_ROOT/rso-capture.XXXXXX")"
LOG="$(mktemp "${TMPDIR:-/tmp}/rso-capture-log.XXXXXX")"
trap 'rm -rf "$DATA"' EXIT
unset NIVEK_DEVICE_TOKEN NIVEK_RELAY_URL

USER_ARGS=(--capture="$OUT")
if [[ -n "$STATE" ]]; then
	USER_ARGS+=(--state="$STATE")
fi

echo "run_capture: godot=$GODOT_BIN driver=$DRIVER out=$OUT state=${STATE:-none} hold=${HOLD}s log=$LOG"
# Import first (only writes the gitignored .godot/ folder), as run_smoke.sh does.
XDG_DATA_HOME="$DATA" RSO_SMOKE_DATA_DIR="$DATA" timeout 300 \
	"$GODOT_BIN" --headless --path "$REPO" --import >>"$LOG" 2>&1

XDG_DATA_HOME="$DATA" RSO_SMOKE_DATA_DIR="$DATA" timeout "$TIMEOUT" \
	"$GODOT_BIN" --display-driver "$DRIVER" --path "$REPO" res://tests/config_capture.tscn -- "${USER_ARGS[@]}" 2>&1 | tee -a "$LOG"
rc=${PIPESTATUS[0]}

if ! grep -q '^CAPTURE_OK$' "$LOG"; then
	echo "run_capture: FAIL (CAPTURE_OK not found, godot exit code $rc)"
	exit $(( rc == 0 ? 1 : rc ))
fi
if (( rc != 0 )); then
	echo "run_capture: FAIL (CAPTURE_OK printed but godot exited $rc)"
	exit "$rc"
fi
grep -m 1 '^CAPTURE_READY ' "$LOG"
grep '^CAPTURE state=.* min_alpha_all=' "$LOG" | tail -n 1
echo "run_capture: PASS ($OUT)"
exit 0
