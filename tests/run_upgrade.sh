#!/usr/bin/env bash
# Upgrade / settings-preservation and stale import cache checks, under a
# watchdog. Same isolation, log and exit-code contract as tests/run_smoke.sh.
#
# Usage:
#   tests/run_upgrade.sh /path/to/godot CASE
#     The Godot 4.6 binary must be an explicit path (no PATH lookup, no Flatpak).
#
# CASE:
#   upgrade_preserve      The previous release's user data (tests/fixtures/upgrade_v1,
#                         dummy values, split folder: settings.ini -> data dir) is
#                         staged before launch. The real app boots
#                         (res://tests/upgrade_check.tscn), a debounced save and a
#                         close-request save run, and every fixture value must still
#                         be in settings.tres. settings.ini, auth.conf and
#                         encryption_key.cfg must be byte-identical, the relay cursor
#                         unchanged or advanced, no file deleted. Then a second boot
#                         on that data (nothing restaged, upgrade_check.gd case
#                         "restart") must load what the first one saved, including
#                         the Effects volume (applied at boot).
#   upgrade_turn_stream_off  Same as upgrade_preserve with tests/fixtures/upgrade_v2's
#                         settings.tres (the PR #66 settings before the rename: the
#                         Power-up toggle under its old key, on): the value must load
#                         into turn_stream_off_power_up_enabled, the OBS fields keep
#                         theirs, and the saved file holds the new key and neither
#                         the old one nor the retired shut_down_stream_reward_enabled.
#                         Exactly one settings.tres.pre-migration-* copy with the
#                         fixture's bytes is kept, and the restart boot (as in
#                         upgrade_preserve) makes no second one.
#   upgrade_newer_keys    Same as upgrade_preserve with tests/fixtures/upgrade_v3's
#                         settings.tres (the end markers, keys from a newer version,
#                         a comment), staged with CRLF line endings and no final
#                         newline: not taken for a cut-off file, the newer keys are
#                         written back unchanged by every save, the retired key is
#                         dropped, the saved file ends with settings_file_end; then
#                         the restart boot.
#   upgrade_corrupt       Same, but settings.tres is garbage text: it must stay
#                         byte-identical, one backup copy with the same bytes must
#                         exist, all saves are refused, the config window warns.
#   upgrade_wrong_type    Same as upgrade_corrupt with a valid Gradient resource.
#   upgrade_truncated     Same as upgrade_corrupt with the upgrade_v3 settings.tres
#                         cut off between two properties (it still loads in Godot;
#                         the missing end marker gives it away). Also cuts a
#                         freshly saved temp file in the middle of its lines
#                         (UPGRADE mid_line_cuts): each fails to load or loads as
#                         cut off. Godot logs parse errors for those loads; they
#                         are expected (only SCRIPT ERROR lines fail a boot).
#   stale_cache_dry_run   Scratch copy of the checkout (no .git; its path has a space)
#                         with RSGoalUnlock and RSThanks removed from
#                         .godot/global_script_class_cache.cfg. RSBoot with
#                         RSO_BOOT_REPAIR_DRY_RUN=1 must name exactly those two and
#                         action=import+restart (action=error on a non-editor build),
#                         exit 42 and leave the cache alone.
#   stale_cache_repair    Same scratch copy plus the upgrade_v1 fixture, real repair:
#                         RSBoot imports, restarts, and the restarted process must boot
#                         fully (UPGRADE_OK, preserve checks) with no SCRIPT ERROR
#                         from its 'RSBOOT ok ... after_repair=1' line on (the old
#                         process may print parse errors before it exits).
#   stale_cache_no_godot  Like stale_cache_repair with .godot/ removed entirely (a full
#                         import, the slowest case).
#
# Environment (all optional):
#   SMOKE_TIMEOUT             watchdog seconds for a normal boot (default 90).
#   UPGRADE_REPAIR_TIMEOUT    watchdog for stale_cache_repair (default 300).
#   UPGRADE_NO_GODOT_TIMEOUT  watchdog for stale_cache_no_godot (default 900).
#   SMOKE_LOG                 full log path (default: a temp file, path printed).
#   SMOKE_KEEP_DATA           1 to keep the temp dir (user data, scratch copy).
#
# Isolation: a throwaway XDG_DATA_HOME (= RSO_SMOKE_DATA_DIR) under
# ${XDG_CACHE_HOME:-~/.cache}, relay env vars unset, the test scene pins the
# relay's nivek_relay.env cache empty and the fixture keeps Twitch and the relay
# off. The real checkout's .godot/ is only touched by the --import of the
# upgrade_* cases (as run_smoke.sh does); the stale_cache_* cases work on the
# scratch copy. Refuses on co1n and in a checkout with nivek_relay.env.
#
# Exit code: 0 pass; 124 watchdog timeout; 2 refused / usage; otherwise fail.
# Linux only. Windows: tests/run_upgrade.ps1 (upgrade_* and the dry run).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
FIXTURE="$REPO/tests/fixtures/upgrade_v1"
# upgrade_turn_stream_off: only its settings.tres differs (user files from upgrade_v1).
FIXTURE_V2="$REPO/tests/fixtures/upgrade_v2"
# upgrade_newer_keys / upgrade_truncated: only settings.tres differs.
FIXTURE_V3="$REPO/tests/fixtures/upgrade_v3"
SCENE="res://tests/upgrade_check.tscn"
TIMEOUT="${SMOKE_TIMEOUT:-90}"
REPAIR_TIMEOUT="${UPGRADE_REPAIR_TIMEOUT:-300}"
NO_GODOT_TIMEOUT="${UPGRADE_NO_GODOT_TIMEOUT:-900}"
# Removed from the scratch copy's class cache. RSMain.gd uses both, so without
# the repair RS cannot parse. Sorted, as RSBoot prints them.
STRIP_CLASSES=(RSGoalUnlock RSThanks)
DRY_RUN_EXIT=42 # RSBoot.DRY_RUN_EXIT
STALE_CACHE_EXIT=3 # RSBoot.STALE_CACHE_EXIT

usage() {
	echo "usage: tests/run_upgrade.sh /path/to/godot CASE" >&2
	echo "  CASE: upgrade_preserve upgrade_turn_stream_off upgrade_newer_keys upgrade_corrupt upgrade_wrong_type upgrade_truncated stale_cache_dry_run stale_cache_repair stale_cache_no_godot" >&2
	exit 2
}

GODOT_BIN="${1:-}"
CASE="${2:-}"
[[ -n "$GODOT_BIN" && -n "$CASE" ]] || usage
case "$CASE" in
	upgrade_preserve|upgrade_turn_stream_off|upgrade_newer_keys|upgrade_corrupt|upgrade_wrong_type|upgrade_truncated|stale_cache_dry_run|stale_cache_repair|stale_cache_no_godot) ;;
	*) usage ;;
esac
if [[ "$GODOT_BIN" != */* || ! -f "$GODOT_BIN" || ! -x "$GODOT_BIN" ]]; then
	echo "run_upgrade: '$GODOT_BIN' is not an executable file path" >&2
	exit 2
fi
GODOT_BIN="$(cd "$(dirname "$GODOT_BIN")" && pwd)/$(basename "$GODOT_BIN")"
GODOT_REAL="$(readlink -f "$GODOT_BIN")"

HOST="$(uname -n)"
HOST_SHORT="${HOST%%.*}"
if [[ "${HOST_SHORT,,}" == "co1n" ]]; then
	echo "run_upgrade: REFUSED: this is co1n; never run Godot here (see docs/TESTING.md)" >&2
	exit 2
fi
if [[ -e "$REPO/nivek_relay.env" || -L "$REPO/nivek_relay.env" ]]; then
	echo "run_upgrade: REFUSED: $REPO/nivek_relay.env exists; use a clean clone without it" >&2
	exit 2
fi

CACHE_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}"
mkdir -p "$CACHE_ROOT"
WORK="$(mktemp -d "$CACHE_ROOT/rso-upgrade.XXXXXX")"
DATA="$WORK/xdg-data"
# Godot's user:// for this project under XDG_DATA_HOME.
USER_DIR="$DATA/godot/app_userdata/Ridiculous Stream"
# The data folder settings.ini points at (split layout; the space is on purpose).
SETTINGS_DIR="$WORK/rso data dir"
# Scratch copy of the checkout for the stale_cache_* cases (space on purpose:
# RSBoot passes this path to OS.execute and the restart).
SCRATCH="$WORK/rso scratch checkout"
LOG="${SMOKE_LOG:-$(mktemp "${TMPDIR:-/tmp}/rso-upgrade-log.XXXXXX")}"

# Never let real relay config or a caller's RSBoot/test switches into the run.
unset NIVEK_DEVICE_TOKEN NIVEK_RELAY_URL RSO_BOOT_REPAIR_DRY_RUN RSO_BOOT_REPAIRED \
	RSO_UPGRADE_CASE RSO_UPGRADE_DATA_DIR

# A restarted Godot (RSBoot repair) runs in its own session, outside the
# watchdog's process group. Kill any such process that is still alive: only
# pids printed by RSBoot in this run's log whose executable is this Godot.
kill_leftovers() {
	[[ -f "$LOG" ]] || return 0
	local pid exe
	for pid in $(grep -oE '^RSBOOT .* pid=[0-9]+' "$LOG" | grep -oE '[0-9]+$' | sort -u); do
		exe="$(readlink "/proc/$pid/exe" 2>/dev/null || true)"
		[[ -n "$exe" && "$exe" == "$GODOT_REAL" ]] || continue
		echo "run_upgrade: killing leftover Godot process $pid" | tee -a "$LOG"
		kill -TERM "$pid" 2>/dev/null
		sleep 2
		kill -KILL "$pid" 2>/dev/null
	done
}

cleanup() {
	kill_leftovers
	if [[ "${SMOKE_KEEP_DATA:-0}" == "1" ]]; then
		echo "run_upgrade: kept $WORK"
	else
		rm -rf "$WORK"
	fi
}
trap cleanup EXIT

run_godot() {
	XDG_DATA_HOME="$DATA" RSO_SMOKE_DATA_DIR="$DATA" "$GODOT_BIN" "$@"
}

# Same as tests/run_smoke.sh: runs "$@" with a watchdog of $1 seconds, output
# to stdout and appended to $LOG. Returns the command's exit code, or 124.
with_watchdog() {
	local secs="$1"; shift
	set -m
	( "$@" 2>&1 | tee -a "$LOG"; exit "${PIPESTATUS[0]}" ) &
	local pid=$!
	set +m
	local waited=0
	while kill -0 "$pid" 2>/dev/null; do
		if (( waited >= secs * 10 )); then
			echo "run_upgrade: TIMEOUT after ${secs}s, killing Godot" | tee -a "$LOG"
			kill -TERM -- "-$pid" 2>/dev/null
			sleep 3
			kill -KILL -- "-$pid" 2>/dev/null
			wait "$pid" 2>/dev/null
			return 124
		fi
		sleep 0.1
		waited=$((waited + 1))
	done
	wait "$pid"
	return $?
}

fail() {
	echo "run_upgrade: FAIL ($CASE: $*)" | tee -a "$LOG"
	grep -E '^UPGRADE .* FAIL' "$LOG" || true
	exit 1
}

sha() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }

log_lines() { wc -l < "$LOG"; }

# first_line PATTERN [FROM]: number of the first log line at or after FROM
# (default 1) matching the extended regex PATTERN; empty if none.
first_line() {
	local from="${2:-1}"
	grep -n -E "$1" "$LOG" | cut -d: -f1 | while read -r n; do
		if (( n >= from )); then echo "$n"; break; fi
	done
}

# count_from FROM ERE: log lines at or after FROM matching ERE. grep -c reads
# all of its input, so `set -o pipefail` never sees a SIGPIPE from tail (a
# `| grep -q` could exit early and turn a match into a pipeline failure).
count_from() {
	tail -n "+$1" "$LOG" | grep -c -E "$2"
}

check_no_script_errors() {
	local from="$1" what="$2" n
	n="$(count_from "$from" 'SCRIPT ERROR')"
	if (( n > 0 )); then
		tail -n "+$from" "$LOG" | grep 'SCRIPT ERROR' | head -n 5
		fail "$n SCRIPT ERROR line(s) in $what"
	fi
	echo "run_upgrade: no SCRIPT ERROR in $what"
}

# --- fixture --------------------------------------------------------------------

declare -A BEFORE=()
CURSOR_BEFORE=""

# stage_fixture SETTINGS_SOURCE: copies the upgrade_v1 user data into the
# throwaway dirs and records what the files look like before Godot runs.
stage_fixture() {
	local src="$1" ini f
	mkdir -p "$USER_DIR" "$SETTINGS_DIR" || fail "cannot create the throwaway dirs"
	cp "$FIXTURE/user/auth.conf" "$FIXTURE/user/encryption_key.cfg" \
		"$FIXTURE/user/nivek_relay_cursor.txt" "$USER_DIR/" || fail "cannot stage the fixture"
	cp "$src" "$SETTINGS_DIR/settings.tres" || fail "cannot stage $src"
	ini="$(<"$FIXTURE/user/settings.ini.in")"
	printf '%s\n' "${ini//@DATA_DIR@/"$SETTINGS_DIR"}" > "$USER_DIR/settings.ini" || fail "cannot write settings.ini"
	grep -qxF "data_dir=\"$SETTINGS_DIR\"" "$USER_DIR/settings.ini" || fail "settings.ini template not applied"
	for f in "$USER_DIR/settings.ini" "$USER_DIR/auth.conf" "$USER_DIR/encryption_key.cfg" \
			"$USER_DIR/nivek_relay_cursor.txt" "$SETTINGS_DIR/settings.tres"; do
		BEFORE[$f]="$(sha "$f")"
	done
	CURSOR_BEFORE="$(tr -dc '0-9' < "$USER_DIR/nivek_relay_cursor.txt")"
	export RSO_UPGRADE_DATA_DIR="$SETTINGS_DIR"
	echo "run_upgrade: staged $(basename "$src") as $SETTINGS_DIR/settings.tres; user:// = $USER_DIR"
}

check_unchanged() {
	local f="$1" label="$2"
	[[ -f "$f" ]] || fail "$label was deleted"
	[[ "$(sha "$f")" == "${BEFORE[$f]}" ]] || fail "$label changed"
	echo "run_upgrade: $label byte-identical"
}

# Files every case must leave alone (or only advance, for the cursor).
check_user_files() {
	check_unchanged "$USER_DIR/settings.ini" "settings.ini"
	grep -qxF "data_dir=\"$SETTINGS_DIR\"" "$USER_DIR/settings.ini" \
		|| fail "settings.ini no longer points at $SETTINGS_DIR"
	check_unchanged "$USER_DIR/auth.conf" "auth.conf"
	check_unchanged "$USER_DIR/encryption_key.cfg" "encryption_key.cfg"
	local cursor="$USER_DIR/nivek_relay_cursor.txt" now
	[[ -f "$cursor" ]] || fail "nivek_relay_cursor.txt was deleted"
	now="$(tr -dc '0-9' < "$cursor")"
	[[ -n "$now" ]] && (( now >= CURSOR_BEFORE )) || fail "relay cursor went from $CURSOR_BEFORE to '${now}'"
	echo "run_upgrade: relay cursor $CURSOR_BEFORE -> $now"
	[[ -f "$SETTINGS_DIR/settings.tres" ]] || fail "settings.tres was deleted"
	[[ ! -e "$SETTINGS_DIR/settings.tmp.tres" ]] || fail "settings.tmp.tres left behind"
	[[ ! -e "$USER_DIR/settings.tres" ]] || fail "a settings.tres was written to user:// (the default folder)"
}

# settings.tres was rewritten by the real save path and still holds the
# fixture's credentials (independent of Godot's loader).
check_settings_rewritten() {
	local f="$SETTINGS_DIR/settings.tres" line saves
	# Not an inode comparison: on ext4 the second save's tmp file can reuse the
	# inode the first save freed, so the final inode equals the original one.
	[[ "$(sha "$f")" != "${BEFORE[$f]}" ]] \
		|| fail "settings.tres was not rewritten (same bytes as the fixture)"
	# upgrade_check.gd counts RSLoader saves that moved the tmp file over
	# settings.tres (debounced + close request + Discord invite field).
	saves="$(grep -oE '^UPGRADE saves_ok=[0-9]+' "$LOG" | tail -n 1 | grep -oE '[0-9]+$')"
	[[ -n "$saves" ]] && (( saves >= 2 )) \
		|| fail "expected >= 2 saves through tmp + rename, log says '${saves}'"
	for line in 'client_id = "fixture-client-id-not-real"' 'client_secret = "fixture-client-secret-not-real"' \
			'nivek_device_token = "fixture-device-token-not-real"' 'broadcaster_id = "000000001"' \
			'kevin_channel_extras = true' 'thanks_min_bits = 9' 'discord_url = "https://discord.gg/fixtureUpgrade"' \
			'effects_volume_percent = 37' 'slots_sound_enabled = false' 'slots_volume_percent = 45'; do
		grep -qxF "$line" "$f" || fail "saved settings.tres lacks: ${line%% =*}"
	done
	compgen -G "$SETTINGS_DIR/settings.tres.unreadable-*" >/dev/null && fail "a backup was written for a readable file"
	echo "run_upgrade: settings.tres rewritten ($saves saves through tmp + rename) with the fixture values"
}

# pre_migration_copies: the settings.tres.pre-migration-* files in the data
# folder, one per line (RSLoader.backup_settings_before_migration).
pre_migration_copies() {
	local f
	for f in "$SETTINGS_DIR"/settings.tres.pre-migration-*; do
		[[ -f "$f" ]] && echo "$f"
	done
	return 0
}

check_no_pre_migration_copy() {
	[[ -z "$(pre_migration_copies)" ]] || fail "a pre-migration copy was written although no key was renamed"
	echo "run_upgrade: no pre-migration copy (nothing migrated)"
}

# check_one_pre_migration_copy: exactly one copy, with the staged file's bytes.
check_one_pre_migration_copy() {
	local copies=()
	mapfile -t copies < <(pre_migration_copies)
	(( ${#copies[@]} == 1 )) || fail "expected 1 pre-migration copy, found ${#copies[@]}"
	[[ "$(sha "${copies[0]}")" == "${BEFORE[$SETTINGS_DIR/settings.tres]}" ]] \
		|| fail "pre-migration copy bytes differ from the staged settings.tres"
	echo "run_upgrade: pre-migration copy $(basename "${copies[0]}") byte-identical to the staged file"
}

# The end markers of a saved file (RSSettings.is_cut_off): settings_file_begin
# right after the script line, settings_file_end the last line.
check_end_markers() {
	local f="$SETTINGS_DIR/settings.tres"
	grep -A1 -E '^script = ' "$f" | sed -n 2p | grep -qxF 'settings_file_begin = true' \
		|| fail "saved settings.tres: settings_file_begin is not right after the script line"
	[[ "$(tail -n 1 "$f")" == 'settings_file_end = true' ]] \
		|| fail "saved settings.tres does not end with settings_file_end = true"
	echo "run_upgrade: saved settings.tres starts with settings_file_begin and ends with settings_file_end"
}

# --- scratch copy ---------------------------------------------------------------

CACHE_FILE="$SCRATCH/.godot/global_script_class_cache.cfg"

# Removes the "class": &"X" entries named in $names from a
# global_script_class_cache.cfg ("list=[{" or "list=Array[Dictionary]([{"
# ... "}, {" ... "}]" or "}])"). Exits 3 if the list never closes.
STRIP_AWK='
BEGIN {
	n = split(names, list, " ")
	for (i = 1; i <= n; i++) {
		drop["\"class\": &\"" list[i] "\""] = 1
		drop["\"class\": \"" list[i] "\""] = 1
	}
	in_list = 0
}
!in_list && /^list=.*\[\{$/ {
	in_list = 1; prefix = substr($0, 1, length($0) - 1); cur = ""; keep = 1; kept = 0
	next
}
in_list && ($0 == "}, {" || $0 ~ /^\}\]\)?$/) {
	if (keep) entries[++kept] = cur
	cur = ""; keep = 1
	if ($0 != "}, {") {
		suffix = substr($0, 2)
		if (kept == 0) {
			print prefix suffix
		} else {
			printf "%s{\n", prefix
			for (i = 1; i <= kept; i++) {
				printf "%s", entries[i]
				if (i < kept) printf "}, {\n"
			}
			printf "}%s\n", suffix
		}
		in_list = 0
	}
	next
}
in_list {
	key = $0; sub(/,$/, "", key)
	if (key in drop) keep = 0
	cur = cur $0 "\n"
	next
}
{ print }
END { if (in_list) exit 3 }
'

# make_scratch WITH_GODOT: copies the checkout without .git (and without .godot
# when WITH_GODOT is 0) into $SCRATCH.
make_scratch() {
	local with_godot="$1"
	local excl=(--exclude=./.git --exclude=./nivek_relay.env) log_dir
	# A log dir inside the checkout (e.g. VERIFY_LOG_DIR in the CI workspace)
	# holds this run's growing log: tar would fail with "file changed as we read it".
	log_dir="$(cd "$(dirname "$LOG")" && pwd)"
	if [[ "$log_dir" == "$REPO"/* ]]; then
		excl+=("--exclude=./${log_dir#"$REPO"/}")
	fi
	if (( with_godot )); then
		[[ -f "$REPO/.godot/global_script_class_cache.cfg" ]] \
			|| fail "$REPO/.godot has no class cache; run '<godot> --headless --path . --import' first (verify_isolation.sh step 1 does)"
	else
		excl+=(--exclude=./.godot)
	fi
	mkdir -p "$SCRATCH" || fail "cannot create $SCRATCH"
	tar -C "$REPO" "${excl[@]}" -cf - . | tar -C "$SCRATCH" -xf - || fail "copying the checkout to $SCRATCH failed"
	[[ -f "$SCRATCH/project.godot" ]] || fail "scratch copy has no project.godot"
	if (( ! with_godot )); then
		[[ ! -e "$SCRATCH/.godot" ]] || fail "scratch copy still has .godot"
	fi
	echo "run_upgrade: scratch copy at $SCRATCH ($( (( with_godot )) && echo "with .godot" || echo "without .godot"))"
}

strip_class_cache() {
	local before after c
	before="$(grep -c '^"class": ' "$CACHE_FILE")"
	awk -v names="${STRIP_CLASSES[*]}" "$STRIP_AWK" "$CACHE_FILE" > "$CACHE_FILE.new" \
		|| fail "editing the class cache failed (awk exit $?)"
	mv -f "$CACHE_FILE.new" "$CACHE_FILE" || fail "cannot replace the class cache"
	after="$(grep -c '^"class": ' "$CACHE_FILE")"
	for c in "${STRIP_CLASSES[@]}"; do
		grep -qE "^\"class\": &?\"$c\"" "$CACHE_FILE" && fail "class cache format not recognised: $c is still listed"
	done
	(( after == before - ${#STRIP_CLASSES[@]} )) \
		|| fail "class cache edit removed $((before - after)) entries instead of ${#STRIP_CLASSES[@]} (format not recognised?)"
	grep -qE '^"class": &?"RSGoalBar"' "$CACHE_FILE" || fail "class cache edit removed unrelated entries"
	echo "run_upgrade: removed ${STRIP_CLASSES[*]} from the scratch class cache ($before -> $after entries)"
}

# --- cases ----------------------------------------------------------------------

import_repo() {
	echo "run_upgrade: importing assets (refreshes the global class cache)"
	with_watchdog 300 run_godot --headless --path "$REPO" --import
	if (( $? == 124 )); then echo "run_upgrade: FAIL (import timed out)"; exit 124; fi
}

# boot_case SETTINGS_SOURCE CHECK_CASE: stages the fixture and boots the test scene.
boot_case() {
	local src="$1" check_case="$2" start rc
	import_repo
	stage_fixture "$src"
	export RSO_UPGRADE_CASE="$check_case"
	start=$(( $(log_lines) + 1 ))
	with_watchdog "$TIMEOUT" run_godot --headless --path "$REPO" "$SCENE"
	rc=$?
	if (( rc == 124 )); then echo "run_upgrade: FAIL (timed out after ${TIMEOUT}s)"; exit 124; fi
	(( $(count_from "$start" '^UPGRADE_OK$') > 0 )) || fail "UPGRADE_OK not found, godot exit code $rc"
	(( rc == 0 )) || fail "UPGRADE_OK printed but godot exited $rc"
	check_no_script_errors "$start" "the boot"
	check_user_files
}

case_preserve() {
	boot_case "$FIXTURE/data/settings.tres" preserve
	check_settings_rewritten
	check_end_markers
	check_no_pre_migration_copy
	restart_boot
	check_no_pre_migration_copy
}

# restart_boot: a second boot on the data the preserve boot left (nothing
# restaged, no import): upgrade_check.gd's "restart" case checks that what was
# saved is loaded and the Effects volume is applied at boot.
restart_boot() {
	local start rc
	export RSO_UPGRADE_CASE=restart
	start=$(( $(log_lines) + 1 ))
	with_watchdog "$TIMEOUT" run_godot --headless --path "$REPO" "$SCENE"
	rc=$?
	if (( rc == 124 )); then echo "run_upgrade: FAIL (restart boot timed out after ${TIMEOUT}s)"; exit 124; fi
	(( $(count_from "$start" '^UPGRADE_OK$') > 0 )) || fail "restart boot: UPGRADE_OK not found, godot exit code $rc"
	(( rc == 0 )) || fail "restart boot: UPGRADE_OK printed but godot exited $rc"
	check_no_script_errors "$start" "the restart boot"
	check_user_files
	grep -qxF 'effects_volume_percent = 37' "$SETTINGS_DIR/settings.tres" \
		|| fail "settings.tres lost the Effects volume after the restart boot"
	echo "run_upgrade: restart boot loaded the saved settings (Effects volume 37 %)"
}

# The pre-rename Turn Stream Off keys (upgrade_v2): the saved file holds the
# new key with the old value and not the old key; the OBS fields are still
# there; the retired "Shut down stream" reward toggle's key is dropped
# (independent of Godot's loader).
case_turn_stream_off() {
	local f="$SETTINGS_DIR/settings.tres" line
	grep -qxF 'stream_blackout_bits_enabled = true' "$FIXTURE_V2/data/settings.tres" \
		|| fail "the upgrade_v2 fixture lacks the old key"
	boot_case "$FIXTURE_V2/data/settings.tres" turn_stream_off_migrate
	check_settings_rewritten
	grep -qxF 'shut_down_stream_reward_enabled = true' "$FIXTURE_V2/data/settings.tres" \
		|| fail "the upgrade_v2 fixture lacks the retired reward key"
	for line in 'turn_stream_off_power_up_enabled = true' \
			'obs_websocket_url = "ws://127.0.0.1"' 'obs_websocket_port = 4466' \
			'obs_websocket_password = "fixture-obs-password-not-real"'; do
		grep -qxF "$line" "$f" || fail "saved settings.tres lacks: ${line%% =*}"
	done
	grep -q '^stream_blackout_bits_enabled' "$f" && fail "saved settings.tres still holds the old key"
	grep -q '^shut_down_stream_reward_enabled' "$f" && fail "saved settings.tres still holds the retired reward key"
	echo "run_upgrade: settings.tres migrated (new key written, old and retired keys dropped, OBS fields kept)"
	check_end_markers
	# The file as it was before the migration save is kept, once.
	check_one_pre_migration_copy
	# A second boot finds the new key only: nothing migrated, no new copy.
	restart_boot
	check_one_pre_migration_copy
}

# Keys from a newer version (upgrade_v3), staged with CRLF line endings and no
# final newline (git keeps the repo copy LF): the file is complete, so it loads
# normally; every save writes the newer keys back (upgrade_check.gd compares
# their values) and drops the retired key.
case_newer_keys() {
	local src="$WORK/upgrade_v3_crlf_no_final_newline.tres" f="$SETTINGS_DIR/settings.tres" line
	grep -qxF 'settings_file_end = true' "$FIXTURE_V3/data/settings.tres" || fail "the upgrade_v3 fixture lacks the end marker"
	grep -qxF 'max_messages_in_chat = 42' "$FIXTURE_V3/data/settings.tres" || fail "the upgrade_v3 fixture lacks the retired key"
	# CR before every LF, then the last line's CRLF removed.
	sed 's/$/\r/' "$FIXTURE_V3/data/settings.tres" | head -c -2 > "$src" || fail "cannot write the CRLF copy"
	[[ "$(tail -n 1 "$src")" == 'settings_file_end = true' ]] || fail "the staged copy does not end in the end marker without a newline"
	(( $(grep -c $'\r$' "$src") == $(grep -c '' "$src") - 1 )) || fail "the staged copy is not CRLF throughout"
	boot_case "$src" newer_keys
	check_settings_rewritten
	for line in 'newer_version_count = 12345' 'newer_version_list = Array[String](["one", "two, three"])'; do
		grep -qxF "$line" "$f" || fail "saved settings.tres lacks: ${line%% =*}"
	done
	grep -q '^newer_version_note = ' "$f" || fail "saved settings.tres lacks: newer_version_note"
	grep -q '^newer_version_map = ' "$f" || fail "saved settings.tres lacks: newer_version_map"
	grep -q '^max_messages_in_chat' "$f" && fail "saved settings.tres still holds the retired key"
	check_end_markers
	check_no_pre_migration_copy
	echo "run_upgrade: newer keys written back, retired key dropped"
	restart_boot
	grep -qxF 'newer_version_count = 12345' "$f" || fail "settings.tres lost a newer key after the restart boot"
	check_no_pre_migration_copy
}

case_blocked() {
	local src="$1" check_case="$2" backups f
	boot_case "$src" "$check_case"
	check_unchanged "$SETTINGS_DIR/settings.tres" "settings.tres"
	backups=()
	for f in "$SETTINGS_DIR"/settings.tres.unreadable-*; do
		[[ -f "$f" ]] && backups+=("$f")
	done
	(( ${#backups[@]} == 1 )) || fail "expected 1 backup copy, found ${#backups[@]}"
	[[ "$(sha "${backups[0]}")" == "${BEFORE[$SETTINGS_DIR/settings.tres]}" ]] || fail "backup bytes differ from settings.tres"
	echo "run_upgrade: backup $(basename "${backups[0]}") byte-identical"
	grep -qE '^UPGRADE saves_refused=[1-9][0-9]*$' "$LOG" || fail "saves were not refused"
	check_no_pre_migration_copy
}

# The upgrade_v3 file cut off between two properties: it has the begin marker
# and lacks the end marker (and the credentials after the cut).
case_truncated() {
	local src="$FIXTURE_V3/truncated/settings_truncated.tres"
	grep -qxF 'settings_file_begin = true' "$src" || fail "the truncated fixture lacks the begin marker"
	grep -q 'settings_file_end' "$src" && fail "the truncated fixture holds the end marker"
	cmp -s <(cat "$src") <(head -c "$(wc -c < "$src")" "$FIXTURE_V3/data/settings.tres") \
		|| fail "the truncated fixture is not a prefix of upgrade_v3/data/settings.tres"
	case_blocked "$src" truncated
	grep -q '^UPGRADE mid_line_cuts OK' "$LOG" || fail "the mid-line cut check did not run or failed"
}

# check_decision ALL: checks the RSBoot decision line against the stripped
# classes and sets ACTION to what RSBoot chose. ALL=0: exactly the stripped
# classes; ALL=1 (no .godot): they and RSMain are among the listed ones.
ACTION=""
check_decision() {
	local all="$1" line want c joined
	line="$(grep -m1 -E '^RSBOOT missing=' "$LOG")" || fail "no 'RSBOOT missing=' line"
	echo "run_upgrade: decision: ${line:0:240}"
	if (( all )); then
		for c in "${STRIP_CLASSES[@]}" RSMain; do
			[[ "$line" == *"[$c,"* || "$line" == *"[$c]"* || "$line" == *" $c,"* || "$line" == *" $c]"* ]] \
				|| fail "decision line does not list $c"
		done
	else
		joined="$(printf '%s, ' "${STRIP_CLASSES[@]}")"
		joined="${joined%, }"
		[[ "$line" == "RSBOOT missing=[$joined] action="* ]] \
			|| fail "decision line does not list exactly: $joined"
	fi
	# Official editor builds report editor=true; a build without the editor
	# feature can't import, so RSBoot must choose the error instead.
	if [[ "$line" == *" editor=true "* ]]; then want="import+restart"; else want="error"; fi
	[[ "$line" == *" action=$want "* ]] || fail "expected action=$want"
	ACTION="$want"
}

case_dry_run() {
	local sum rc
	make_scratch 1
	strip_class_cache
	sum="$(sha "$CACHE_FILE")"
	export RSO_BOOT_REPAIR_DRY_RUN=1
	with_watchdog "$TIMEOUT" run_godot --headless --path "$SCRATCH"
	rc=$?
	unset RSO_BOOT_REPAIR_DRY_RUN
	if (( rc == 124 )); then echo "run_upgrade: FAIL (timed out after ${TIMEOUT}s)"; exit 124; fi
	(( rc == DRY_RUN_EXIT )) || fail "godot exited $rc, expected $DRY_RUN_EXIT (RSBoot dry run)"
	check_decision 0
	grep -q ' dry_run=true ' "$LOG" || fail "decision line does not say dry_run=true"
	grep -q '^RSBOOT repairing' "$LOG" && fail "the dry run started an import"
	[[ "$(sha "$CACHE_FILE")" == "$sum" ]] || fail "the dry run changed the class cache"
	grep -q 'RIDICULOUS STREAM STARTED' "$LOG" && fail "RS started during the dry run"
	echo "run_upgrade: RSBoot would run: $ACTION"
}

# case_repair WITH_GODOT WATCHDOG
case_repair() {
	local with_godot="$1" secs="$2" rc l_dec l_imp l_rep l_ok l_pass c
	make_scratch "$with_godot"
	(( with_godot )) && strip_class_cache
	stage_fixture "$FIXTURE/data/settings.tres"
	export RSO_UPGRADE_CASE=preserve
	with_watchdog "$secs" run_godot --headless --path "$SCRATCH" "$SCENE"
	rc=$?
	if (( rc == 124 )); then echo "run_upgrade: FAIL (timed out after ${secs}s)"; exit 124; fi
	check_decision $(( with_godot ? 0 : 1 ))
	if [[ "$ACTION" == "error" ]]; then
		# Not an editor build: RSBoot must refuse to half-start.
		(( rc == STALE_CACHE_EXIT )) || fail "non-editor build: expected exit $STALE_CACHE_EXIT, got $rc"
		grep -q "can't start: the Godot import cache" "$LOG" || fail "no stale-cache error message"
		grep -q 'RIDICULOUS STREAM STARTED' "$LOG" && fail "RS started with a stale cache"
		check_user_files
		echo "run_upgrade: non-editor build: RSBoot refused to start (exit $rc), files untouched"
		return
	fi
	l_dec="$(first_line '^RSBOOT missing=')"
	l_imp="$(first_line '^RSBOOT import exit=' "${l_dec:-1}")"
	[[ -n "$l_imp" ]] || fail "RSBoot did not run the import"
	l_rep="$(first_line '^RSBOOT repaired: restarting' "$l_imp")"
	[[ -n "$l_rep" ]] || fail "RSBoot did not schedule the restart"
	l_ok="$(first_line '^RSBOOT ok .* after_repair=1$' "$l_rep")"
	[[ -n "$l_ok" ]] || fail "the restarted process did not run, or its cache is still stale"
	l_pass="$(first_line '^UPGRADE_OK$' "$l_ok")"
	[[ -n "$l_pass" ]] || fail "the restarted process did not print UPGRADE_OK"
	(( rc == 0 )) || fail "the first process exited $rc, expected 0 (quit for restart)"
	grep -q 'RIDICULOUS STREAM STARTED' <(head -n "$l_rep" "$LOG") && fail "RS started before the repair"
	# Start at the restarted process's own RSBOOT line: between 'RSBOOT repaired'
	# and it, the old process (stale cache) still finishes its frame and can
	# print parse errors (e.g. RSThanks not declared) before it exits.
	check_no_script_errors "$l_ok" "the boot after the repair"
	for c in "${STRIP_CLASSES[@]}" RSMain; do
		grep -qE "^\"class\": &?\"$c\"" "$CACHE_FILE" || fail "class cache still lacks $c after the repair"
	done
	echo "run_upgrade: $(sed -n "${l_imp}p" "$LOG")"
	check_user_files
	check_settings_rewritten
}

echo "run_upgrade: case=$CASE godot=$GODOT_BIN repo=$REPO timeout=${TIMEOUT}s"
echo "run_upgrade: log=$LOG"
: > "$LOG"

case "$CASE" in
	upgrade_preserve) case_preserve ;;
	upgrade_turn_stream_off) case_turn_stream_off ;;
	upgrade_newer_keys) case_newer_keys ;;
	upgrade_corrupt) case_blocked "$FIXTURE/corrupt/settings_garbage.tres" corrupt ;;
	upgrade_wrong_type) case_blocked "$FIXTURE/corrupt/settings_not_rssettings.tres" wrong_type ;;
	upgrade_truncated) case_truncated ;;
	stale_cache_dry_run) case_dry_run ;;
	stale_cache_repair) case_repair 1 "$REPAIR_TIMEOUT" ;;
	stale_cache_no_godot) case_repair 0 "$NO_GODOT_TIMEOUT" ;;
esac

echo "run_upgrade: PASS ($CASE)"
exit 0
