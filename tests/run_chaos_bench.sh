#!/usr/bin/env bash
# Runs res://tests/chaos_bench.tscn (Chaos mode frame-time benchmark) on a real
# display (not --headless) so rendering cost is included.
#
# Usage:
#   bash tests/run_chaos_bench.sh GODOT [bench args...]
#     GODOT   path to a Godot 4.6 binary (default: $GODOT, then godot4/godot on PATH)
#   bench args (see tests/chaos_bench.gd):
#     --counts=69,250,500     bean counts (default 69,250,500,800,1200,1600,2000)
#     --settle=1.5 --record=4 seconds per count
#     --capture=DIR           save DIR/chaos_bench_<n>.png per count
#     --capture-at=N          ... only for count N
#     --chaos-capture=FILE    run only the real chaos bundle, save FILE at 40 %
#     --capped                keep the project's 60 fps cap and vsync
#
# Examples:
#   bash tests/run_chaos_bench.sh ~/bin/godot                     (real X11 session)
#   xvfb-run -a -s "-screen 0 1920x1080x24" bash tests/run_chaos_bench.sh ~/bin/godot
#   CAPTURE_DRIVER=wayland bash tests/run_chaos_bench.sh ~/bin/godot --counts=69,500
# Under Xvfb, GL is software (llvmpipe): the BENCH_INFO adapter shows it. Use a
# real session on the GPU box for numbers that mean anything.
#
# Environment: CAPTURE_DRIVER x11 (default, needs DISPLAY) or wayland (needs
# WAYLAND_DISPLAY); BENCH_TIMEOUT seconds before the run is killed (default 600).
#
# Same isolation as tests/run_capture.sh: a throwaway user data dir
# (XDG_DATA_HOME, RSO_SMOKE_DATA_DIR), the relay env vars unset, network stubbed
# in the scene. Prints every "BENCH ..." line again at the end.
# Exit code: 0 only if BENCH_OK appears and Godot exits 0.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
GODOT_BIN="${1:-${GODOT:-}}"
[[ $# -gt 0 ]] && shift
DRIVER="${CAPTURE_DRIVER:-x11}"
TIMEOUT="${BENCH_TIMEOUT:-600}"

if [[ -z "$GODOT_BIN" ]]; then
	if command -v godot4 >/dev/null 2>&1; then GODOT_BIN="godot4"
	elif command -v godot >/dev/null 2>&1; then GODOT_BIN="godot"
	else
		echo "run_chaos_bench: no Godot found. Pass the binary as arg 1 or set GODOT." >&2
		exit 2
	fi
fi

case "$DRIVER" in
	wayland)
		if [[ -z "${WAYLAND_DISPLAY:-}" ]]; then
			echo "run_chaos_bench: CAPTURE_DRIVER=wayland but WAYLAND_DISPLAY is not set." >&2
			exit 2
		fi
		;;
	x11)
		if [[ -z "${DISPLAY:-}" ]]; then
			echo "run_chaos_bench: no DISPLAY for the x11 driver. Run it in an X session, under xvfb-run -a, or set CAPTURE_DRIVER=wayland." >&2
			exit 2
		fi
		;;
	*)
		echo "run_chaos_bench: unknown CAPTURE_DRIVER '$DRIVER' (x11 or wayland)." >&2
		exit 2
		;;
esac

# Godot runs with the project as its working directory: make output paths absolute.
abspath() {
	local p="$1"
	[[ "$p" = /* ]] || p="$PWD/$p"
	echo "$p"
}
USER_ARGS=()
for a in "$@"; do
	case "$a" in
		--capture=*) USER_ARGS+=("--capture=$(abspath "${a#--capture=}")") ;;
		--chaos-capture=*) USER_ARGS+=("--chaos-capture=$(abspath "${a#--chaos-capture=}")") ;;
		*) USER_ARGS+=("$a") ;;
	esac
done

CACHE_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}"
mkdir -p "$CACHE_ROOT"
DATA="$(mktemp -d "$CACHE_ROOT/rso-bench.XXXXXX")"
LOG="$(mktemp "${TMPDIR:-/tmp}/rso-bench-log.XXXXXX")"
trap 'rm -rf "$DATA"' EXIT
unset NIVEK_DEVICE_TOKEN NIVEK_RELAY_URL

echo "run_chaos_bench: godot=$GODOT_BIN driver=$DRIVER args=${USER_ARGS[*]:-} log=$LOG"
# Import first (only writes the gitignored .godot/ folder), as run_smoke.sh does.
XDG_DATA_HOME="$DATA" RSO_SMOKE_DATA_DIR="$DATA" timeout 300 \
	"$GODOT_BIN" --headless --path "$REPO" --import >>"$LOG" 2>&1

XDG_DATA_HOME="$DATA" RSO_SMOKE_DATA_DIR="$DATA" timeout "$TIMEOUT" \
	"$GODOT_BIN" --display-driver "$DRIVER" --path "$REPO" res://tests/chaos_bench.tscn -- "${USER_ARGS[@]}" 2>&1 | tee -a "$LOG"
rc=${PIPESTATUS[0]}

echo "----"
grep -E '^BENCH(_INFO)? ' "$LOG"
if ! grep -q '^BENCH_OK$' "$LOG"; then
	echo "run_chaos_bench: FAIL (BENCH_OK not found, godot exit code $rc)"
	exit $(( rc == 0 ? 1 : rc ))
fi
if (( rc != 0 )); then
	echo "run_chaos_bench: FAIL (BENCH_OK printed but godot exited $rc)"
	exit "$rc"
fi
echo "run_chaos_bench: PASS"
exit 0
