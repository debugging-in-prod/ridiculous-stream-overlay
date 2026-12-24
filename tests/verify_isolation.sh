#!/usr/bin/env bash
# Runs the isolation verification sequence on a Linux test machine:
#   1. isolation_check  (res://tests/isolation_check.tscn, ISOLATION_OK)
#   2. laser_stress     (res://tests/laser_stress.tscn, STRESS_OK)
#   3. smoke suite      (res://tests/smoke_all.tscn, SMOKE_ALL_OK)
#   4-12. upgrade and stale import cache checks through tests/run_upgrade.sh
#      (pass line "run_upgrade: PASS (<case>)"):
#      4 upgrade_preserve, 5 upgrade_turn_stream_off, 6 upgrade_newer_keys,
#      7 upgrade_corrupt, 8 upgrade_wrong_type, 9 upgrade_truncated,
#      10 stale_cache_dry_run, 11 stale_cache_repair, 12 stale_cache_no_godot.
#   13. self_check     (tests/self_check.sh; see run_self_check_step:
#      PASS/FAIL/SKIP lines and exit codes on throwaway user dirs with fake
#      sentinel values, no network use offline, the --auth checks against a
#      loopback fake relay / validate server only, no sentinel in the output).
# Steps 1-3 go through tests/run_smoke.sh, which supplies the throwaway user
# data dir, clears the relay env vars inside the Godot environment and checks
# the pass marker under a watchdog. The test scenes apply the in-process stubs
# (tests/test_isolation.gd, smoke_all.gd). Steps 4-12 use tests/run_upgrade.sh,
# which does the same for the upgrade fixture and scratch checkout copies.
# This script adds the preconditions and the sequencing; it does not duplicate
# those protections.
#
# Usage:
#   tests/verify_isolation.sh /path/to/godot
#     The Godot binary must be given explicitly as a path to an executable
#     file. No PATH lookup and no Flatpak. It must report version 4.6.
#
# Environment (optional):
#   VERIFY_LOG_DIR  directory for the logs (default: a new temp dir, printed).
#                   Must not exist yet or must be empty.
#   SMOKE_TIMEOUT   passed through to run_smoke.sh / run_upgrade.sh (watchdog
#                   seconds per step; run_upgrade.sh has longer defaults for
#                   the repair steps, see its header).
#
# Refuses to run (exit 2):
#   - on co1n (the streaming PC; its Godot can touch the real overlay data),
#   - in a checkout that contains nivek_relay.env,
#   - with a Godot binary that is not 4.6.
#
# Stops at the first failed step (wrapper exit code, missing pass marker, or a
# missing required line below) and returns nonzero. Steps after it are not run.
#
# Scope: covers the nivek relay and Twitch startup only. Other code paths that
# may use the network are not audited, so this is not proof of offline
# operation. See docs/TESTING.md.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"

die() { echo "verify_isolation: REFUSED: $*" >&2; exit 2; }

# --- Preconditions (no Godot invocation before these pass) -------------------

GODOT_BIN="${1:-}"
[[ -n "$GODOT_BIN" ]] || die "pass the Godot 4.6 binary path as arg 1"
[[ "$GODOT_BIN" == */* ]] || die "'$GODOT_BIN' is not a path; give the binary's path explicitly"
[[ -f "$GODOT_BIN" && -x "$GODOT_BIN" ]] || die "'$GODOT_BIN' is not an executable file"
GODOT_BIN="$(cd "$(dirname "$GODOT_BIN")" && pwd)/$(basename "$GODOT_BIN")"

HOST="$(uname -n)"
HOST_SHORT="${HOST%%.*}"
if [[ "${HOST_SHORT,,}" == "co1n" ]]; then
	die "this is co1n; never run Godot here (see docs/TESTING.md)"
fi

if [[ -e "$REPO/nivek_relay.env" || -L "$REPO/nivek_relay.env" ]]; then
	die "$REPO/nivek_relay.env exists; use a clean clone without it"
fi

# Clear relay config and wrapper overrides for every child process. run_smoke.sh
# clears the relay vars again inside the Godot environment.
unset NIVEK_DEVICE_TOKEN NIVEK_RELAY_URL RSO_SMOKE_DATA_DIR GODOT \
	SMOKE_SCENE SMOKE_MARKER SMOKE_LOG SMOKE_KEEP_DATA \
	RSO_BOOT_REPAIR_DRY_RUN RSO_BOOT_REPAIRED RSO_UPGRADE_CASE RSO_UPGRADE_DATA_DIR

if [[ -n "${VERIFY_LOG_DIR:-}" ]]; then
	LOG_DIR="$VERIFY_LOG_DIR"
	mkdir -p "$LOG_DIR" || die "cannot create $LOG_DIR"
	[[ -z "$(ls -A "$LOG_DIR")" ]] || die "$LOG_DIR is not empty; logs must not mix runs"
else
	LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/rso-verify.XXXXXX")"
fi
LOG_DIR="$(cd "$LOG_DIR" && pwd)"

# Godot version, from a throwaway data dir as well, and run from that dir so no
# project.godot is picked up from the working directory.
CACHE_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}"
mkdir -p "$CACHE_ROOT"
VERSION_DATA="$(mktemp -d "$CACHE_ROOT/rso-verify-version.XXXXXX")"
trap 'rm -rf "$VERSION_DATA"' EXIT
VERSION_LOG="$LOG_DIR/00-godot-version.log"
(cd "$VERSION_DATA" && XDG_DATA_HOME="$VERSION_DATA" timeout 60 "$GODOT_BIN" --headless --version) >"$VERSION_LOG" 2>&1
version_rc=$?
GODOT_VERSION="$(grep -m1 -E '^[0-9]+\.[0-9]+' "$VERSION_LOG")"
if (( version_rc != 0 )) || [[ ! "$GODOT_VERSION" =~ ^4\.6(\.|$) ]]; then
	die "Godot version check failed (exit $version_rc, version '${GODOT_VERSION:-none}'); need 4.6. See $VERSION_LOG"
fi

COMMIT="$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo unknown)"
DIRTY="$(git -C "$REPO" status --porcelain --untracked-files=no 2>/dev/null | wc -l)"

# --- Steps --------------------------------------------------------------------

UPGRADE_STEPS=(upgrade_preserve upgrade_turn_stream_off upgrade_newer_keys upgrade_corrupt
	upgrade_wrong_type upgrade_truncated stale_cache_dry_run stale_cache_repair stale_cache_no_godot)
STEPS=(isolation_check laser_stress smoke_all "${UPGRADE_STEPS[@]}" self_check)
declare -A RESULT=()
for s in "${STEPS[@]}"; do RESULT[$s]="not run"; done
declare -A LOGS=()

summary() {
	echo
	echo "verify_isolation: summary"
	echo "  commit:   $COMMIT$( (( DIRTY > 0 )) && echo " (+$DIRTY modified tracked file(s))")"
	echo "  godot:    $GODOT_VERSION ($GODOT_BIN)"
	echo "  platform: $(uname -srm)"
	echo "  logs:     $LOG_DIR"
	local s
	for s in "${STEPS[@]}"; do
		printf '  %-20s %s%s\n' "$s" "${RESULT[$s]}" "${LOGS[$s]:+  (${LOGS[$s]})}"
	done
	echo "  scope:    nivek relay and Twitch startup only; other network paths are unaudited"
}

# require_lines LOG STEP PATTERN... : every extended-regex PATTERN must match a line.
require_lines() {
	local log="$1" step="$2"; shift 2
	local p missing=0
	for p in "$@"; do
		if ! grep -qE "$p" "$log"; then
			echo "verify_isolation: $step: required line missing: $p"
			missing=1
		fi
	done
	return "$missing"
}

# run_step NAME SCENE MARKER NN : runs one scene through run_smoke.sh.
run_step() {
	local name="$1" scene="$2" marker="$3" n="$4"
	local log="$LOG_DIR/$n-$name.log"
	LOGS[$name]="$log"
	echo
	echo "verify_isolation: step $n: $name"
	SMOKE_SCENE="$scene" SMOKE_MARKER="$marker" SMOKE_LOG="$log" \
		"$SCRIPT_DIR/run_smoke.sh" "$GODOT_BIN"
	local rc=$?
	if (( rc != 0 )); then
		RESULT[$name]="FAIL (run_smoke.sh exit $rc)"
		summary
		exit "$rc"
	fi
	RESULT[$name]="PASS"
}

# run_upgrade_step CASE NN : runs one tests/run_upgrade.sh case (the step is
# named after the case). Its pass line is "run_upgrade: PASS (<case>)".
run_upgrade_step() {
	local name="$1" n="$2"
	local log="$LOG_DIR/$n-$name.log"
	LOGS[$name]="$log"
	echo
	echo "verify_isolation: step $n: $name"
	SMOKE_LOG="$log" bash "$SCRIPT_DIR/run_upgrade.sh" "$GODOT_BIN" "$name"
	local rc=$?
	if (( rc != 0 )); then
		RESULT[$name]="FAIL (run_upgrade.sh exit $rc)"
		summary
		exit "$rc"
	fi
	RESULT[$name]="PASS"
}

fail_step() {
	RESULT[$1]="FAIL ($2)"
	summary
	exit 1
}

# run_self_check_step NN : tests/self_check.sh, offline, against throwaway user
# dirs and env files holding fake sentinel values (never real ones):
#   ready     every setup step done (split layout: settings.ini -> a data dir
#             with a space; device token from the env var): exit 0, PASS for
#             godot_version, class_cache (RSBoot dry run on this checkout),
#             device_token, twitch_app, twitch_ready, twitch_sign_in; SKIP for
#             both reachability checks.
#   fresh     nothing set up: exit 1, FAIL device_token and twitch_app.
#   relay     only a device token in an env file: exit 0, PASS device_token
#             (nivek_relay.env), SKIP twitch_app (relay-only).
#   no_bc     app credentials but no broadcaster / sign-in yet: exit 1.
#   bad_godot a Godot path that does not exist: exit 1, FAIL godot_binary.
#   online    --online with a fake curl first on PATH (no real request): PASS
#             relay_reachable / twitch_reachable; curl never got a sentinel.
#   --auth cases, against tests/self_check_fake_server.gd on 127.0.0.1 (a fake
#   nivek relay: good token -> event + ready, the no-ready token -> other
#   frames + close 1000, else close 1008; a fake
#   /oauth2/validate: good token -> 200, else 401), with auth.conf /
#   encryption_key.cfg fixtures that script encrypts the way Twitcher does:
#   auth_ok       good device token, valid saved sign-in, saved relay cursor
#                 42: exit 0, PASS relay_auth and twitch_token.
#   auth_bad      wrong device token, revoked saved token that hasn't expired:
#                 exit 1, FAIL relay_auth (rejected, close 1008) and
#                 twitch_token (401, revoked or invalid).
#   auth_expired  good device token, expired saved token with a refresh token,
#                 only a complete cursor .tmp (7): exit 0, PASS relay_auth,
#                 SKIP twitch_token (the overlay refreshes it).
#   auth_expired_norefresh  expired saved token, no refresh token (the
#                 refresh_token key is there, holding an encrypted "", as
#                 Twitcher writes it for an implicit-flow sign-in): exit 1,
#                 FAIL twitch_token (401, expired, no refresh token).
#   auth_envfile  the token from an env file: PASS relay_auth, SKIP
#                 twitch_token (no sign-in).
#   auth_noready  a device token the fake relay answers with frames that are
#                 neither "ready" nor "event", then close 1000: exit 1, FAIL
#                 relay_auth (token not confirmed), SKIP twitch_token.
#   auth_none     no token, no sign-in: FAIL relay_auth, SKIP twitch_token;
#   auth_no_godot --no-godot: FAIL both. These two send nothing.
#   The fake server must have seen exactly the hello frames
#   {"since":<cursor>,"token":...,"type":"hello"} (since a plain int: the
#   fixture's saved cursor, else 0) and validate requests of those cases, and
#   logs only whether a token matched. The helper's raw Godot log of each case
#   (RSO_SELF_CHECK_AUTH_LOG_COPY) is kept for the sentinel scan.
#   Without --auth both checks SKIP (ready, fresh).
# Offline means no network: in every case but "online", fake curl / wget / nc
# first on PATH must not be called, and the proxy variables point at a closed
# port. When unprivileged network namespaces work (unshare -rn), the "fresh"
# case also runs with no network at all.
# Every line must start with PASS / FAIL / SKIP or "self_check:", no sentinel
# may appear in stdout or stderr of any case, in the --auth helper's raw Godot
# log, in what the fake tools or the fake server were given or printed, and the
# user dirs and env files (relay cursors included) must be unchanged.
run_self_check_step() {
	local n="$1" name=self_check
	local log="$LOG_DIR/$n-$name.log"
	LOGS[$name]="$log"
	echo
	echo "verify_isolation: step $n: $name"
	: >"$log"
	local T
	T="$(mktemp -d "${TMPDIR:-/tmp}/rso-self-check-test.XXXXXX")"
	local sfx="$RANDOM$RANDOM$RANDOM"
	local S_TOKEN="rso-sentinel-env-token-$sfx" S_FILE_TOKEN="rso-sentinel-file-token-$sfx"
	local S_TRES_TOKEN="rso-sentinel-tres-token-$sfx" S_CID="rso-sentinel-client-id-$sfx"
	local S_SECRET="rso-sentinel-client-secret-$sfx" S_BID="$(printf '9%09d%09d' "$RANDOM" "$RANDOM")" S_OBS="rso-sentinel-obs-pw-$sfx"
	local S_ACCESS="rso-sentinel-access-$sfx" S_REFRESH="rso-sentinel-refresh-$sfx"
	local sentinels=("$S_TOKEN" "$S_FILE_TOKEN" "$S_TRES_TOKEN" "$S_CID" "$S_SECRET" "$S_BID" "$S_OBS" "$S_ACCESS" "$S_REFRESH")
	local problems=()

	# Fake network tools: record a call and answer like a server that says 401.
	mkdir -p "$T/bin"
	local tool
	for tool in curl wget nc; do
		printf '#!/bin/sh\necho "%s $*" >> "%s/net-calls.log"\n[ "%s" = curl ] && printf 401\nexit 0\n' \
			"$tool" "$T" "$tool" >"$T/bin/$tool"
		chmod +x "$T/bin/$tool"
	done

	# ready: split layout, every value a sentinel.
	local U="$T/user ready" D="$T/data dir ready"
	mkdir -p "$U" "$D" "$T/user fresh" "$T/user relay" "$T/user no_bc"
	printf '[RSSettings]\n\ndata_dir="%s"\n' "$D" >"$U/settings.ini"
	cat >"$D/settings.tres" <<EOF_TRES
[gd_resource type="Resource" script_class="RSSettings" format=3]

[ext_resource type="Script" path="res://classes/RSSettings.gd" id="1_rsset"]

[resource]
script = ExtResource("1_rsset")
obs_websocket_password = "$S_OBS"
nivek_device_token = "$S_TRES_TOKEN"
broadcaster_id = "$S_BID"
broadcaster_name = "rso_sentinel_login"
client_id = "$S_CID"
client_secret = "$S_SECRET"
EOF_TRES
	printf '[Auth-%s]\n\nexpire_date=1\ntype=&"User Access Token"\naccess_token="%s"\nrefresh_token="%s"\n' \
		"$sfx" "$S_ACCESS" "$S_REFRESH" >"$U/auth.conf"
	# no_bc: the app only (no broadcaster, no auth.conf).
	cat >"$T/user no_bc/settings.tres" <<EOF_TRES
[gd_resource type="Resource" script_class="RSSettings" format=3]

[resource]
client_id = "$S_CID"
client_secret = "$S_SECRET"
EOF_TRES
	printf '# sentinel\nNIVEK_DEVICE_TOKEN="%s"\n' "$S_FILE_TOKEN" >"$T/relay.env"

	# --auth: fake sentinel tokens, Twitcher-format encrypted auth.conf fixtures
	# and a loopback fake relay + /oauth2/validate server, both written by
	# tests/self_check_fake_server.gd in a throwaway project. Its files live in
	# $F, outside $T (which is hashed below).
	local S_BAD_DEVICE="rso-sentinel-bad-device-$sfx" S_AUTH_ACCESS="rso-sentinel-auth-access-$sfx"
	local S_BAD_ACCESS="rso-sentinel-auth-bad-access-$sfx" S_AUTH_REFRESH="rso-sentinel-auth-refresh-$sfx"
	local S_EXP_ACCESS="rso-sentinel-auth-expired-access-$sfx" S_NOREF_ACCESS="rso-sentinel-auth-noref-access-$sfx"
	local S_NOREADY_DEVICE="rso-sentinel-noready-device-$sfx"
	local S_KEY
	S_KEY="$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')"
	sentinels+=("$S_BAD_DEVICE" "$S_AUTH_ACCESS" "$S_BAD_ACCESS" "$S_AUTH_REFRESH" "$S_EXP_ACCESS" "$S_NOREF_ACCESS" "$S_NOREADY_DEVICE" "$S_KEY")
	local F UA="$T/user auth_ok" UB="$T/user auth_bad" UE="$T/user auth_expired" UN="$T/user auth_expired_norefresh"
	F="$(mktemp -d "${TMPDIR:-/tmp}/rso-self-check-fake.XXXXXX")"
	mkdir -p "$F/proj" "$F/home/data" "$F/home/config" "$F/home/cache" "$UA" "$UB" "$UE" "$UN"
	cp "$SCRIPT_DIR/self_check_fake_server.gd" "$F/proj/"
	printf '%s\n' 'config_version=5' '' '[application]' '' 'config/name="rso-self-check-fake"' '' \
		'[debug]' '' 'file_logging/enable_file_logging=false' >"$F/proj/project.godot"
	# fake_godot VAR=VALUE... : runs the fake server script in the foreground
	# with these env vars (the background server is started inline below).
	local FAKE_ENV=(env -u NIVEK_DEVICE_TOKEN -u NIVEK_RELAY_URL HOME="$F/home" XDG_DATA_HOME="$F/home/data"
		XDG_CONFIG_HOME="$F/home/config" XDG_CACHE_HOME="$F/home/cache")
	local FAKE_CMD=(timeout 200 "$GODOT_BIN" --headless --path "$F/proj" --script res://self_check_fake_server.gd)
	fake_godot() {
		(cd "$F/home" && exec "${FAKE_ENV[@]}" "$@" "${FAKE_CMD[@]}")
	}
	local u
	for u in "$UA" "$UB" "$UE" "$UN"; do
		cat >"$u/settings.tres" <<EOF_TRES
[gd_resource type="Resource" script_class="RSSettings" format=3]

[resource]
broadcaster_id = "$S_BID"
client_id = "$S_CID"
client_secret = "$S_SECRET"
EOF_TRES
	done
	fake_godot RSO_FAKE_MAKE_AUTH_DIR="$UA" RSO_FAKE_KEY="$S_KEY" RSO_FAKE_ACCESS_TOKEN="$S_AUTH_ACCESS" \
		RSO_FAKE_REFRESH_TOKEN="$S_AUTH_REFRESH" >>"$F/make.out" 2>&1
	fake_godot RSO_FAKE_MAKE_AUTH_DIR="$UB" RSO_FAKE_KEY="$S_KEY" RSO_FAKE_ACCESS_TOKEN="$S_BAD_ACCESS" \
		RSO_FAKE_REFRESH_TOKEN="$S_AUTH_REFRESH" >>"$F/make.out" 2>&1
	fake_godot RSO_FAKE_MAKE_AUTH_DIR="$UE" RSO_FAKE_KEY="$S_KEY" RSO_FAKE_ACCESS_TOKEN="$S_EXP_ACCESS" \
		RSO_FAKE_REFRESH_TOKEN="$S_AUTH_REFRESH" RSO_FAKE_EXPIRED=1 >>"$F/make.out" 2>&1
	fake_godot RSO_FAKE_MAKE_AUTH_DIR="$UN" RSO_FAKE_KEY="$S_KEY" RSO_FAKE_ACCESS_TOKEN="$S_NOREF_ACCESS" \
		RSO_FAKE_REFRESH_TOKEN="" RSO_FAKE_EXPIRED=1 >>"$F/make.out" 2>&1
	for u in "$UA" "$UB" "$UE" "$UN"; do
		[[ -f "$u/auth.conf" && -f "$u/encryption_key.cfg" ]] \
			|| problems+=("auth fixtures: the fake server script did not write $(basename "$u")/auth.conf / encryption_key.cfg")
	done
	# auth_expired: a real refresh token (the sentinel encrypts to 2+ blocks).
	# auth_expired_norefresh: the key is present, as Twitcher always writes it,
	# holding an encrypted "" (one 16-byte PKCS#7 block = 24 base64 chars), so
	# the helper has to decrypt it to see there is no refresh token.
	grep -qE '^refresh_token="[A-Za-z0-9+/=]{44,}"$' "$UE/auth.conf" 2>/dev/null \
		|| problems+=("auth fixtures: auth_expired has no (multi-block) refresh_token")
	grep -qE '^refresh_token="[A-Za-z0-9+/]{22}=="$' "$UN/auth.conf" 2>/dev/null \
		|| problems+=("auth fixtures: auth_expired_norefresh has no refresh_token key holding an encrypted empty value")
	# Saved relay cursors the helper sends as "since" (read-only; hashed below):
	# auth_ok the main file, auth_expired only a complete .tmp.
	printf '42\n' >"$UA/nivek_relay_cursor.txt"
	printf '7\n' >"$UE/nivek_relay_cursor.txt.tmp"
	printf 'NIVEK_DEVICE_TOKEN = "%s"\n' "$S_TOKEN" >"$T/good.env"
	local before_user after_user
	before_user="$(cd "$T" && find . -type f ! -name 'net-calls.log' -exec sha256sum {} + | sort)"

	# sc CASE EXPECTED_RC ARGS... : runs one case; output in $T/CASE.out.
	sc() {
		local c="$1" want="$2"; shift 2
		local out="$T/$c.out"
		env -u NIVEK_DEVICE_TOKEN -u NIVEK_RELAY_URL -u GODOT PATH="$T/bin:$PATH" \
			http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 \
			HTTP_PROXY=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9 ALL_PROXY=http://127.0.0.1:9 \
			"$@" >"$out" 2>&1
		local rc=$?
		{ echo "=== case $c (want exit $want, got $rc)"; cat "$out"; } >>"$log"
		(( rc == want )) || problems+=("$c: exit $rc, want $want")
		if grep -vqE '^(PASS|FAIL|SKIP) [a-z_]+( |$)|^self_check: (PASS|FAIL) \(' "$out"; then
			# Line number only: the line itself could hold a leaked value.
			problems+=("$c: line $(grep -nvE '^(PASS|FAIL|SKIP) [a-z_]+( |$)|^self_check: (PASS|FAIL) \(' "$out" | head -n1 | cut -d: -f1) not in PASS/FAIL/SKIP format")
		fi
	}
	# need CASE REGEX... : every regex must match a line of the case output.
	need() {
		local c="$1"; shift
		local p
		for p in "$@"; do
			grep -qE "$p" "$T/$c.out" || problems+=("$c: missing line /$p/")
		done
	}
	no_net() {
		[[ ! -s "$T/net-calls.log" ]] || problems+=("$1: offline run called $(cut -d' ' -f1 "$T/net-calls.log" | sort -u | tr '\n' ' ')")
	}
	local SC="$SCRIPT_DIR/self_check.sh"

	sc ready 0 NIVEK_DEVICE_TOKEN="$S_TOKEN" "$SC" --godot "$GODOT_BIN" --user-dir "$U" --env-file "$T/none.env"
	need ready '^PASS godot_binary ' '^PASS godot_version 4\.6' '^PASS class_cache up to date' '^PASS data_dir ' \
		'^PASS device_token set \(source: env NIVEK_DEVICE_TOKEN\)' '^PASS twitch_app .*default http://localhost:18297' \
		'^PASS twitch_ready ' '^PASS twitch_sign_in ' '^SKIP relay_reachable ' '^SKIP twitch_reachable ' \
		'^SKIP relay_auth \(opt-in; pass --auth\)' '^SKIP twitch_token \(opt-in; pass --auth\)' '^self_check: PASS '
	no_net ready

	sc fresh 1 "$SC" --no-godot --user-dir "$T/user fresh" --env-file "$T/none.env"
	need fresh '^SKIP godot_version ' '^FAIL device_token ' '^FAIL twitch_app ' '^SKIP twitch_ready ' \
		'^SKIP relay_auth \(opt-in' '^SKIP twitch_token \(opt-in' '^self_check: FAIL '
	no_net fresh

	sc relay 0 "$SC" --no-godot --user-dir "$T/user relay" --env-file "$T/relay.env"
	need relay '^PASS device_token set \(source: nivek_relay.env\)' '^SKIP twitch_app .*relay-only' '^self_check: PASS '
	no_net relay

	sc no_bc 1 "$SC" --no-godot --user-dir "$T/user no_bc" --env-file "$T/relay.env"
	need no_bc '^PASS twitch_app ' '^FAIL twitch_ready ' '^FAIL twitch_sign_in ' '^self_check: FAIL '
	no_net no_bc

	sc bad_godot 1 "$SC" --godot "$T/no such godot" --user-dir "$U" --env-file "$T/none.env"
	need bad_godot '^FAIL godot_binary ' '^SKIP godot_version '
	no_net bad_godot

	local netns=no
	if command -v unshare >/dev/null 2>&1 && unshare -rn true 2>/dev/null; then
		netns=yes
		sc fresh_netns 1 unshare -rn "$SC" --no-godot --user-dir "$T/user fresh" --env-file "$T/none.env"
		need fresh_netns '^FAIL device_token ' '^self_check: FAIL '
	fi
	echo "self_check: network namespace case: $netns" >>"$log"

	sc online 0 NIVEK_DEVICE_TOKEN="$S_TOKEN" "$SC" --no-godot --online --user-dir "$U" --env-file "$T/none.env"
	need online '^PASS relay_reachable peanutbudderbot\.com answered HTTP 401' '^PASS twitch_reachable ' '^self_check: PASS '
	grep -q '^curl ' "$T/net-calls.log" 2>/dev/null || problems+=("online: fake curl was not called")

	# --auth cases against the loopback fake server (no real network: the relay
	# URL and the validate URL point at 127.0.0.1; curl is not used). The online
	# case's fake-tool calls are kept for the sentinel scan below.
	cp "$T/net-calls.log" "$T/net-calls-online.out" 2>/dev/null
	: >"$T/net-calls.log"
	local fake_pid="" WS_PORT="" HTTP_PORT="" i
	# One subshell that execs, so $! is timeout's pid (it forwards the kill).
	(cd "$F/home" && exec "${FAKE_ENV[@]}" RSO_FAKE_PORT_FILE="$F/ports" RSO_FAKE_LOG="$F/fake.log" RSO_FAKE_SECS=180 \
		RSO_FAKE_GOOD_DEVICE_TOKEN="$S_TOKEN" RSO_FAKE_NOREADY_DEVICE_TOKEN="$S_NOREADY_DEVICE" \
		RSO_FAKE_GOOD_ACCESS_TOKEN="$S_AUTH_ACCESS" \
		RSO_FAKE_CLIENT_ID="$S_CID" "${FAKE_CMD[@]}") >"$F/server.out" 2>&1 &
	fake_pid=$!
	for i in $(seq 1 60); do
		[[ -s "$F/ports" ]] && break
		sleep 0.5
	done
	if [[ -s "$F/ports" ]]; then
		WS_PORT="$(sed -nE 's/^ws=([0-9]+) .*/\1/p' "$F/ports")"
		HTTP_PORT="$(sed -nE 's/.* http=([0-9]+)$/\1/p' "$F/ports")"
	fi
	if [[ -z "$WS_PORT" || -z "$HTTP_PORT" ]]; then
		problems+=("auth: the fake relay / validate server did not start (see $F/server.out)")
	else
		: >"$F/fake.log"
		local AUTH_ENV=(NIVEK_RELAY_URL="ws://127.0.0.1:$WS_PORT/api/overlay/connect"
			RSO_SELF_CHECK_TWITCH_VALIDATE_URL="http://127.0.0.1:$HTTP_PORT/oauth2/validate")
		fake_lines() { grep -c "$1" "$F/fake.log" 2>/dev/null || true; }

		# auth_ok: good device token (env) and a valid saved sign-in.
		sc auth_ok 0 NIVEK_DEVICE_TOKEN="$S_TOKEN" "${AUTH_ENV[@]}" RSO_SELF_CHECK_AUTH_LOG_COPY="$F/auth-auth_ok.log" \
			"$SC" --godot "$GODOT_BIN" --auth --user-dir "$UA" --env-file "$T/none.env"
		need auth_ok '^PASS relay_auth 127\.0\.0\.1:[0-9]+ accepted the device token \(ready; 1 replayed event\(s\) ignored; follows from the relay\)$' \
			'^PASS twitch_token Twitch accepted the saved sign-in \(login rso_fake_login, expires in 2h 00m, 2 scope\(s\)\)$' \
			'^SKIP relay_reachable ' '^self_check: PASS '
		# auth_bad: the relay rejects the token (close 1008), Twitch answers 401
		# for a revoked saved token that hasn't expired.
		sc auth_bad 1 NIVEK_DEVICE_TOKEN="$S_BAD_DEVICE" "${AUTH_ENV[@]}" RSO_SELF_CHECK_AUTH_LOG_COPY="$F/auth-auth_bad.log" \
			"$SC" --godot "$GODOT_BIN" --auth --user-dir "$UB" --env-file "$T/none.env"
		need auth_bad '^FAIL relay_auth 127\.0\.0\.1:[0-9]+ rejected the device token \(close 1008 "handshake failed"\)' \
			'^FAIL twitch_token Twitch answered 401: the saved sign-in was revoked or is invalid' '^self_check: FAIL '
		# auth_expired: Twitch answers 401 for an expired saved token that has a
		# refresh token: normal, SKIP (the overlay refreshes it), overall PASS.
		sc auth_expired 0 NIVEK_DEVICE_TOKEN="$S_TOKEN" "${AUTH_ENV[@]}" RSO_SELF_CHECK_AUTH_LOG_COPY="$F/auth-auth_expired.log" \
			"$SC" --godot "$GODOT_BIN" --auth --user-dir "$UE" --env-file "$T/none.env"
		need auth_expired '^PASS relay_auth 127\.0\.0\.1:[0-9]+ accepted the device token \(ready' \
			'^SKIP twitch_token saved access token expired; the overlay refreshes it when it connects \(not checked here, never refreshed\)$' \
			'^self_check: PASS '
		# auth_expired_norefresh: expired and no refresh token: FAIL.
		sc auth_expired_norefresh 1 NIVEK_DEVICE_TOKEN="$S_TOKEN" "${AUTH_ENV[@]}" \
			RSO_SELF_CHECK_AUTH_LOG_COPY="$F/auth-auth_expired_norefresh.log" \
			"$SC" --godot "$GODOT_BIN" --auth --user-dir "$UN" --env-file "$T/none.env"
		need auth_expired_norefresh '^PASS relay_auth ' \
			'^FAIL twitch_token Twitch answered 401: the saved access token has expired and there is no refresh token' \
			'^self_check: FAIL \(1 failed'
		# auth_envfile: the token from nivek_relay.env (quoted, spaces around
		# "="), as RSNivekRelay reads it; no sign-in, so twitch_token SKIPs.
		sc auth_envfile 0 "${AUTH_ENV[@]}" RSO_SELF_CHECK_AUTH_LOG_COPY="$F/auth-auth_envfile.log" \
			"$SC" --godot "$GODOT_BIN" --auth --user-dir "$T/user relay" --env-file "$T/good.env"
		need auth_envfile '^PASS device_token set \(source: nivek_relay.env\)' '^PASS relay_auth .* accepted the device token' \
			'^SKIP twitch_token no saved sign-in' '^self_check: PASS '
		# auth_noready: the relay answers the hello with frames that are neither
		# "ready" nor "event" and closes normally: the token was not confirmed,
		# FAIL (the only failure: everything else in "user relay" passes).
		sc auth_noready 1 NIVEK_DEVICE_TOKEN="$S_NOREADY_DEVICE" "${AUTH_ENV[@]}" \
			RSO_SELF_CHECK_AUTH_LOG_COPY="$F/auth-auth_noready.log" \
			"$SC" --godot "$GODOT_BIN" --auth --user-dir "$T/user relay" --env-file "$T/none.env"
		need auth_noready '^FAIL relay_auth 127\.0\.0\.1:[0-9]+ answered with 2 frame\(s\) but no ready or event frame; the token was not confirmed$' \
			'^SKIP twitch_token no saved sign-in' '^self_check: FAIL \(1 failed'
		local seen_before
		seen_before="$(wc -l <"$F/fake.log")"
		# auth_none: --auth with no device token and no sign-in; nothing is sent.
		sc auth_none 1 "${AUTH_ENV[@]}" "$SC" --no-godot --auth --user-dir "$T/user fresh" --env-file "$T/none.env"
		need auth_none '^FAIL relay_auth no device token set' '^SKIP twitch_token no saved sign-in' '^self_check: FAIL '
		# auth_no_godot: --auth needs the Godot helper; nothing is sent.
		sc auth_no_godot 1 NIVEK_DEVICE_TOKEN="$S_TOKEN" "${AUTH_ENV[@]}" "$SC" --no-godot --auth \
			--user-dir "$UA" --env-file "$T/none.env"
		need auth_no_godot '^FAIL relay_auth needs Godot' '^FAIL twitch_token needs Godot' '^self_check: FAIL '
		[[ "$(wc -l <"$F/fake.log")" == "$seen_before" ]] || problems+=("auth_none / auth_no_godot: contacted the fake server")

		# What the fake server saw: the exact hello shape (since the saved
		# cursor as a plain int, else 0; keys type/token/since only), one
		# request per check, nothing else.
		[[ "$(fake_lines '^ws hello type=hello since_raw=42 keys=since,token,type token=good$')" == 1 ]] \
			|| problems+=("auth: want 1 good hello frame with since 42 (auth_ok, saved cursor) of the exact shape")
		[[ "$(fake_lines '^ws hello type=hello since_raw=7 keys=since,token,type token=good$')" == 1 ]] \
			|| problems+=("auth: want 1 good hello frame with since 7 (auth_expired, cursor .tmp) of the exact shape")
		[[ "$(fake_lines '^ws hello type=hello since_raw=0 keys=since,token,type token=good$')" == 2 ]] \
			|| problems+=("auth: want 2 good hello frames with since 0 (auth_envfile, auth_expired_norefresh) of the exact shape")
		[[ "$(fake_lines '^ws hello type=hello since_raw=0 keys=since,token,type token=bad$')" == 1 ]] \
			|| problems+=("auth: want 1 bad hello frame (auth_bad) of the exact shape")
		[[ "$(fake_lines '^ws hello type=hello since_raw=0 keys=since,token,type token=noready$')" == 1 ]] \
			|| problems+=("auth: want 1 no-ready hello frame (auth_noready) of the exact shape")
		[[ "$(fake_lines '^http GET /oauth2/validate auth=good$')" == 1 ]] || problems+=("auth: want 1 good validate request")
		[[ "$(fake_lines '^http GET /oauth2/validate auth=bad$')" == 3 ]] \
			|| problems+=("auth: want 3 bad validate requests (auth_bad, auth_expired, auth_expired_norefresh)")
		[[ "$(wc -l <"$F/fake.log")" == 10 ]] || problems+=("auth: the fake server got $(wc -l <"$F/fake.log") requests, want 10")
		# The helper's raw Godot log of every case that ran it, for the scan.
		local c
		for c in auth_ok auth_bad auth_expired auth_expired_norefresh auth_envfile auth_noready; do
			[[ -s "$F/auth-$c.log" ]] || problems+=("$c: the helper's Godot log was not kept (RSO_SELF_CHECK_AUTH_LOG_COPY)")
		done
	fi
	kill "$fake_pid" 2>/dev/null
	wait "$fake_pid" 2>/dev/null
	[[ ! -s "$T/net-calls.log" ]] || problems+=("auth: called $(cut -d' ' -f1 "$T/net-calls.log" | sort -u | tr '\n' ' ')")

	# No sentinel anywhere: case outputs, the --auth helper's raw Godot logs,
	# what the fake tools and the fake server were given, and the fake server's
	# own output.
	local f s
	for f in "$T"/*.out "$F"/auth-*.log "$T/net-calls.log" "$F/fake.log" "$F/server.out" "$F/make.out"; do
		[[ -f "$f" ]] || continue
		for s in "${sentinels[@]}"; do
			if grep -qF -- "$s" "$f"; then problems+=("$(basename "$f"): leaked a sentinel value"); fi
		done
	done
	# Nothing in the user dirs or env files changed.
	after_user="$(cd "$T" && find . -type f ! -name 'net-calls.log' ! -name '*.out' -exec sha256sum {} + | sort)"
	before_user="$(grep -v '\.out$' <<<"$before_user")"
	[[ "$before_user" == "$after_user" ]] || problems+=("user data or env files changed")

	rm -rf "$T" "$F"
	if (( ${#problems[@]} > 0 )); then
		printf 'verify_isolation: self_check: %s\n' "${problems[@]}" | tee -a "$log"
		fail_step "$name" "${#problems[@]} problem(s), see log"
	fi
	echo "verify_isolation: self_check: all cases OK (netns=$netns)"
	RESULT[$name]="PASS"
}

echo "verify_isolation: commit=$COMMIT godot=$GODOT_VERSION host=$HOST_SHORT logs=$LOG_DIR"

# 1. Isolation check. ISOLATION_OK already requires every check, but require
# the positive control explicitly so it cannot silently drop out.
run_step isolation_check res://tests/isolation_check.tscn ISOLATION_OK 01
require_lines "${LOGS[isolation_check]}" isolation_check \
	'^ISOLATION stubs_in_time OK' '^ISOLATION data_dir OK' '^ISOLATION clean_checkout OK' \
	'^ISOLATION relay_no_connection OK' '^ISOLATION network_inert OK' \
	'^ISOLATION control_connects OK' \
	|| fail_step isolation_check "required ISOLATION line missing"

# 2. Laser stress, including its post-boot inert check.
run_step laser_stress res://tests/laser_stress.tscn STRESS_OK 02
require_lines "${LOGS[laser_stress]}" laser_stress '^STRESS: relay and Twitch inert$' \
	|| fail_step laser_stress "inert check line missing"

# 3. Smoke suite.
run_step smoke_all res://tests/smoke_all.tscn SMOKE_ALL_OK 03
if grep -qE '^SMOKE .* FAIL' "${LOGS[smoke_all]}"; then
	fail_step smoke_all "SMOKE FAIL line(s) in log"
fi
# Checks that must have run (not just "no FAIL"): the M4 Extension catalog with
# kevin_channel_extras off, Kevin's extras gated (M2: his chat commands and
# OBS actions too, generic commands still on; the OBS scene/source names are
# configurable and have their config drawer), the chat commands from nivek
# (dispatch, ignored frames, cursor untouched, no double fire), the Interactions tab
# toggles (sections, defaults, each of the six gating its triggers), the opt-in
# diagnostics upload (off sends nothing, on sends one sanitized report to a
# loopback stub, startup once, no device token sends nothing, endpoint
# derivation, default off), the #75 marker fix,
# the M5 local custom media store, UI and playback (+ #77 save failure, #78
# no-frame fallback and closed-window pick), the #76 marker retry, the Effects
# volume slider's release preview (before Start and mid-stream), the tabbed
# config window (five tabs, fixed height, every tab and drawer shown with no
# resize, one setting per tab persisted, preview timer cancelled on hide), the
# config window never resized while shown, and an unreadable paid ledger
# (user://paid_effects.json) kept as .bad instead of being overwritten.
require_lines "${LOGS[smoke_all]}" smoke_all \
	'^SMOKE extension_catalog_generic OK' \
	'^SMOKE extension_sku_extras_off OK' \
	'^SMOKE kevin_extras_gated_skus OK' \
	'^SMOKE kevin_extras_off OK' \
	'^SMOKE kevin_chat_commands_gated OK' \
	'^SMOKE obs_names_configurable OK' \
	'^SMOKE config_obs_names_drawer OK' \
	'^SMOKE kevin_extras_generic_commands OK' \
	'^SMOKE relay_commands_dispatch OK' \
	'^SMOKE relay_commands_ignored OK' \
	'^SMOKE relay_commands_cursor OK' \
	'^SMOKE relay_commands_no_double_fire OK' \
	'^SMOKE config_interactions_sections OK' \
	'^SMOKE settings_interactions_defaults OK' \
	'^SMOKE interactions_toggle_mullion_beanz OK' \
	'^SMOKE interactions_toggle_jumpscare OK' \
	'^SMOKE interactions_toggle_beans OK' \
	'^SMOKE interactions_toggle_grenades OK' \
	'^SMOKE interactions_toggle_fart OK' \
	'^SMOKE interactions_toggle_cheer OK' \
	'^SMOKE reward_hydration OK' \
	'^SMOKE hydration_stop OK' \
	'^SMOKE config_diagnostics OK' \
	'^SMOKE diagnostics_off_sends_nothing OK' \
	'^SMOKE diagnostics_manual_sanitized OK' \
	'^SMOKE diagnostics_startup_off OK' \
	'^SMOKE diagnostics_startup_on OK' \
	'^SMOKE diagnostics_no_token OK' \
	'^SMOKE diagnostics_endpoint OK' \
	'^SMOKE diagnostics_sanitize OK' \
	'^SMOKE diagnostics_name_boundaries OK' \
	'^SMOKE settings_share_diagnostics_default OK' \
	'^SMOKE twitch_client_id_mid_stream OK' \
	'^SMOKE custom_media_agreement_gate OK' \
	'^SMOKE custom_media_formats_load OK' \
	'^SMOKE custom_media_unsupported_ffmpeg_hint OK' \
	'^SMOKE custom_media_path_guard OK' \
	'^SMOKE custom_media_persist_remove OK' \
	'^SMOKE config_custom_media_drawer OK' \
	'^SMOKE custom_media_persist_failure OK' \
	'^SMOKE custom_media_root_follows_data_dir OK' \
	'^SMOKE custom_media_migration_move OK' \
	'^SMOKE custom_media_migration_collision OK' \
	'^SMOKE custom_media_migration_interrupted OK' \
	'^SMOKE custom_media_migration_rerun OK' \
	'^SMOKE custom_media_migration_fallback OK' \
	'^SMOKE custom_media_async_import OK' \
	'^SMOKE custom_media_playback OK' \
	'^SMOKE custom_media_no_frame_fallback OK' \
	'^SMOKE custom_media_pick_ignored_hidden OK' \
	'^SMOKE effects_volume_preview OK' \
	'^SMOKE effects_volume_preview_mid_stream OK' \
	'^SMOKE slots_jackpot_tiers OK' \
	'^SMOKE slots_sound_settings OK' \
	'^SMOKE config_tabs OK' \
	'^SMOKE config_tab_spacing OK' \
	'^SMOKE config_twitch_channel_tooltip OK' \
	'^SMOKE config_shown_once OK resized_while_shown=\[\]' \
	'^SMOKE config_height_lock OK' \
	'^SMOKE sign_in_reset_marker_retry OK' \
	'^SMOKE paid_ledger_bad_preserved OK' \
	'^SMOKE settings_cut_off_detection OK' \
	'^SMOKE settings_recovery_backup OK' \
	'^SMOKE obs_custom_names_fake_obs OK' \
	'^SMOKE settings_unknown_keys_kept OK' \
	|| fail_step smoke_all "required SMOKE line(s) missing"

# 4-12. User settings survive an update (renamed keys migrated after a backup
# copy, keys from newer versions kept), an unreadable or cut-off settings.tres
# is never overwritten, and a stale or missing class cache is repaired instead
# of half-starting. run_upgrade.sh prints its pass line to stdout only; also
# require the marker lines in each step log.
n=4
for s in "${UPGRADE_STEPS[@]}"; do
	run_upgrade_step "$s" "$(printf '%02d' "$n")"
	case "$s" in
		upgrade_preserve|upgrade_turn_stream_off|upgrade_newer_keys) require_lines "${LOGS[$s]}" "$s" '^UPGRADE_OK$' \
				'^UPGRADE custom_media_defaults OK' '^UPGRADE custom_media_not_written OK' \
				'^UPGRADE effects_volume_release_preview OK' \
				'^UPGRADE slots_sound_default OK' '^UPGRADE slots_sound_saved OK' \
				'^UPGRADE interactions_toggles_default OK' '^UPGRADE interactions_toggles_saved OK' \
				'^UPGRADE share_diagnostics_default OK' '^UPGRADE share_diagnostics_saved_off OK' \
				'^UPGRADE obs_names_default OK' '^UPGRADE obs_names_not_written OK' '^UPGRADE obs_name_save_preserves OK' \
				'^UPGRADE not_cut_off OK' '^UPGRADE saved_end_markers OK' \
			|| fail_step "$s" "UPGRADE_OK, a custom_media, effects_volume_release_preview, slots_sound, interactions_toggles, share_diagnostics, obs_name(s), not_cut_off or saved_end_markers line missing" ;;
		upgrade_truncated) require_lines "${LOGS[$s]}" "$s" '^UPGRADE_OK$' '^UPGRADE cut_off_detected OK' \
				'^UPGRADE mid_line_cuts OK' \
			|| fail_step "$s" "UPGRADE_OK, cut_off_detected or mid_line_cuts missing" ;;
		upgrade_*) require_lines "${LOGS[$s]}" "$s" '^UPGRADE_OK$' \
			|| fail_step "$s" "UPGRADE_OK missing" ;;
		stale_cache_dry_run) require_lines "${LOGS[$s]}" "$s" '^RSBOOT missing=\[RSGoalUnlock, RSThanks\] action=' \
			|| fail_step "$s" "RSBOOT decision line missing" ;;
		stale_cache_*) require_lines "${LOGS[$s]}" "$s" '^RSBOOT missing=' \
			|| fail_step "$s" "RSBOOT decision line missing" ;;
	esac
	# upgrade_preserve also runs the restart boot: the Effects volume chosen
	# with the slider (released after a drag) is back after the restart.
	if [ "$s" = upgrade_preserve ]; then
		require_lines "${LOGS[$s]}" "$s" '^UPGRADE restart_effects_volume OK' '^UPGRADE restart_obs_names OK' \
				'^UPGRADE restart_slots_sound OK' \
				'^UPGRADE no_migration_backup OK' \
			|| fail_step "$s" "restart_effects_volume, restart_obs_names, restart_slots_sound or no_migration_backup line missing"
	fi
	# The renamed keys are backed up once before the migration save; a second
	# boot migrates nothing.
	if [ "$s" = upgrade_turn_stream_off ]; then
		require_lines "${LOGS[$s]}" "$s" '^UPGRADE migration_backup OK' '^UPGRADE restart_no_migration OK' \
			|| fail_step "$s" "migration_backup or restart_no_migration line missing"
	fi
	# Keys from a newer version are loaded and written back by every save.
	if [ "$s" = upgrade_newer_keys ]; then
		require_lines "${LOGS[$s]}" "$s" '^UPGRADE newer_keys_loaded OK' '^UPGRADE newer_keys_saved OK' \
			|| fail_step "$s" "newer_keys_loaded or newer_keys_saved line missing"
	fi
	n=$((n + 1))
done

# 13. Setup self-check, offline.
run_self_check_step 13

summary
echo "verify_isolation: PASS"
exit 0
