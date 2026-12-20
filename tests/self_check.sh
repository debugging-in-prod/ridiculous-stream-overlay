#!/usr/bin/env bash
# One-command setup self-check (M3 Task 3). Prints one plain line per check:
#   PASS <check> <detail>
#   FAIL <check> <detail>
#   SKIP <check> <detail>
# then "self_check: PASS|FAIL (...)". Exit 0 when nothing FAILed, 1 when
# something did, 2 on a usage error.
#
# Usage:
#   tests/self_check.sh [--godot PATH] [--online] [--auth] [--no-godot]
#                       [--user-dir DIR] [--env-file FILE]
#
#   --godot PATH    Godot 4.6 binary. Falls back to $GODOT, then godot4 / godot
#                   on PATH.
#   --online        Also check that the nivek relay host and Twitch answer over
#                   HTTPS (curl). Sends no credentials. Off by default: without
#                   it (and without --auth) nothing here uses the network.
#   --auth          Also log in: send the device token to the relay and the
#                   saved Twitch token to id.twitch.tv/oauth2/validate (needs
#                   Godot). Off by default. Run it with the overlay closed:
#                   nivek keeps one relay connection per streamer, so a running
#                   overlay is disconnected and has to reconnect; live events
#                   in that gap (the check stays connected up to ~15 s, plus
#                   the overlay's reconnect delay) are replayed to it, and
#                   replayed channel-point redeems and Turn Stream Off run
#                   nothing.
#   --no-godot      Skip the checks that run Godot (version, class cache).
#   --user-dir DIR  The app's Godot user data dir (user://). Default: Godot's
#                   app_userdata/Ridiculous Stream for this OS.
#   --env-file FILE nivek_relay.env to read. Default: <repo>/nivek_relay.env.
#
# Checks:
#   godot_binary, godot_version  the binary runs and is 4.6 (CI pins 4.6.1).
#   class_cache                  .godot/global_script_class_cache.cfg exists and
#                                lists every class_name (RSBoot's own check, in
#                                its dry-run mode: RSO_BOOT_REPAIR_DRY_RUN=1,
#                                no import, no restart, RS loads nothing).
#   data_dir                     where settings.tres is (settings.ini's data_dir).
#   device_token                 the peanutbudder device token is set, in the
#                                order RSNivekRelay reads it: NIVEK_DEVICE_TOKEN,
#                                nivek_relay.env, settings.tres.
#   twitch_app                   RSSettings.is_twitch_app_setup(): client ID,
#                                client secret, redirect URL (blank = the default
#                                http://localhost:18297), redirect port.
#   twitch_ready                 RSSettings.is_twitcher_setup(): also a
#                                broadcaster_id (filled by the first sign-in).
#   twitch_sign_in               user://auth.conf holds a saved Twitch sign-in.
#   relay_reachable, twitch_reachable   only with --online.
#   relay_auth                   only with --auth: opens the relay WebSocket (the
#                                URL RSNivekRelay._url() resolves), sends the hello
#                                frame as RSNivekRelay._on_open() does
#                                ({"type":"hello","token":...,"since":<cursor>},
#                                the overlay's saved user://nivek_relay_cursor.txt,
#                                read-only, 0 without one) and PASSes when nivek
#                                accepts it ("ready", or replayed event frames,
#                                which nivek only sends after a good token). FAIL
#                                when it closes or times out before either (1008
#                                "handshake failed" = token rejected), or no
#                                device token is set. Events are counted and
#                                dropped, never acted on; the socket is closed.
#   twitch_token                 only with --auth: GET
#                                https://id.twitch.tv/oauth2/validate with the
#                                saved Twitch user token (Authorization: OAuth).
#                                PASS on 200 (login, time left, scope count), FAIL
#                                on 401 or any other answer, SKIP with no saved
#                                sign-in, or on 401 when the saved expiry has
#                                passed and a non-empty refresh token is saved
#                                (decrypted in process, never printed or sent;
#                                normal; the overlay refreshes it when it
#                                connects). Never
#                                refreshes the token and calls no chat or Helix
#                                endpoint.
#   Both --auth checks run in tests/self_check_auth.gd, a headless Godot helper
#   copied into a throwaway project (no autoloads, empty user://, throwaway HOME
#   / XDG dirs). Twitcher keeps the tokens in auth.conf AES-encrypted with the
#   key in encryption_key.cfg, so only Godot code can read them: the helper
#   decrypts in process, reads auth.conf, encryption_key.cfg, settings.tres,
#   nivek_relay.env and the relay cursor read-only, and prints only its RSO_SC
#   status lines (the rest of Godot's output is dropped; tests only:
#   RSO_SELF_CHECK_AUTH_LOG_COPY=FILE keeps a copy of it for a leak scan). Paths reach it in env vars; the device token
#   only as NIVEK_DEVICE_TOKEN from your own environment. No value is on argv.
#
# Safety:
#   - Never prints a token, secret, client ID or broadcaster ID: values are only
#     tested for presence (inside awk; they are never put in a shell variable).
#   - Reads settings.ini, settings.tres, auth.conf and nivek_relay.env; writes
#     nothing in the user data dir or the repo. Godot runs only with a throwaway
#     HOME / XDG dirs (so user:// is empty), the relay env vars unset and
#     RSBoot's dry run, which never imports. The --auth helper (above) also
#     runs with a throwaway HOME / XDG dirs.
#   - No credential is ever put on a command line or printed: a token only
#     leaves Godot inside the TLS request or WebSocket frame it is meant for.
#   - The settings checks mirror RSSettings.is_twitch_app_setup() /
#     is_twitcher_setup() on the text of settings.tres (a key that is absent has
#     its default, as ResourceSaver writes only non-default values); they do not
#     run the app. Keep them in step with RSSettings.gd.
#
# Linux and macOS (bash). Windows: tests/self_check.ps1.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_NAME="Ridiculous Stream" # project.godot config/name
REDIRECT_DEFAULT="http://localhost:18297" # RSSettings.TWITCH_REDIRECT_URL_DEFAULT
RELAY_URL_DEFAULT="wss://peanutbudderbot.com/api/overlay/connect" # RSSettings.nivek_relay_url
SIGN_IN_RESET_MARKER="twitch_sign_in_reset.pending" # RSTwitcher.SIGN_IN_RESET_MARKER

usage() {
	sed -n '9,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2
	exit 2
}

GODOT_BIN=""
ONLINE=0
AUTH=0
NO_GODOT=0
USER_DIR=""
ENV_FILE="$REPO/nivek_relay.env"
while (( $# > 0 )); do
	case "$1" in
		--godot) [[ $# -ge 2 ]] || usage; GODOT_BIN="$2"; shift 2 ;;
		--godot=*) GODOT_BIN="${1#--godot=}"; shift ;;
		--online) ONLINE=1; shift ;;
		--auth) AUTH=1; shift ;;
		--no-godot) NO_GODOT=1; shift ;;
		--user-dir) [[ $# -ge 2 ]] || usage; USER_DIR="$2"; shift 2 ;;
		--user-dir=*) USER_DIR="${1#--user-dir=}"; shift ;;
		--env-file) [[ $# -ge 2 ]] || usage; ENV_FILE="$2"; shift 2 ;;
		--env-file=*) ENV_FILE="${1#--env-file=}"; shift ;;
		-h|--help) usage ;;
		*) echo "self_check: unknown argument '$1'" >&2; usage ;;
	esac
done

N_PASS=0; N_FAIL=0; N_SKIP=0
pass() { echo "PASS $1 $2"; N_PASS=$((N_PASS + 1)); }
fail() { echo "FAIL $1 $2"; N_FAIL=$((N_FAIL + 1)); }
skip() { echo "SKIP $1 $2"; N_SKIP=$((N_SKIP + 1)); }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/rso-self-check.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# --- presence helpers (print 1 or 0, never a value) ---------------------------

# tres_has FILE KEY [STRIP]: 1 when KEY in the [resource] section of a Godot
# text resource has a non-empty value (quotes removed; STRIP=1 also trims
# whitespace first, like String.strip_edges()).
tres_has() {
	[[ -f "$1" ]] || { echo 0; return; }
	awk -v k="$2" -v strip="${3:-0}" '
		/^\[/ { in_res = ($0 ~ /^\[resource\]/); next }
		in_res && index($0, k " = ") == 1 {
			v = substr($0, length(k) + 4); sub(/\r$/, "", v)
			if (v ~ /^".*"$/) v = substr(v, 2, length(v) - 2)
			if (strip == "1") gsub(/^[ \t]+|[ \t]+$/, "", v)
			found = (v != ""); exit
		}
		END { print (found ? 1 : 0) }' "$1"
}

# tres_zero FILE KEY: 1 when KEY is present with the value 0 (an int that is
# absent keeps its non-zero default).
tres_zero() {
	[[ -f "$1" ]] || { echo 0; return; }
	awk -v k="$2" '
		/^\[/ { in_res = ($0 ~ /^\[resource\]/); next }
		in_res && index($0, k " = ") == 1 {
			v = substr($0, length(k) + 4); sub(/\r$/, "", v); z = (v + 0 == 0); exit
		}
		END { print (z ? 1 : 0) }' "$1"
}

# tres_present FILE KEY: 1 when KEY is written at all (even empty).
tres_present() {
	[[ -f "$1" ]] || { echo 0; return; }
	awk -v k="$2" '
		/^\[/ { in_res = ($0 ~ /^\[resource\]/); next }
		in_res && index($0, k " = ") == 1 { f = 1; exit }
		END { print (f ? 1 : 0) }' "$1"
}

# env_has FILE KEY: 1 when the .env file sets KEY to a non-empty value, parsed
# like RSNivekRelay._parse_env_file (trimmed, one pair of quotes removed).
env_has() {
	[[ -f "$1" ]] || { echo 0; return; }
	env_scan "$1" "$2" | awk '{ f = ($0 != "") } END { print (f ? 1 : 0) }'
}

# env_scan FILE KEY: the value of KEY as RSNivekRelay._parse_env_file reads it
# (the last assignment wins). Only ever piped into env_has, or used for
# NIVEK_RELAY_URL (a URL); never call it for the token and print the result.
env_scan() {
	[[ -f "$1" ]] || return 0
	awk -v k="$2" -v q="'" '
		{ line = $0; sub(/\r$/, "", line); gsub(/^[ \t]+|[ \t]+$/, "", line) }
		line == "" || substr(line, 1, 1) == "#" { next }
		{
			eq = index(line, "="); if (eq <= 1) next
			key = substr(line, 1, eq - 1); gsub(/^[ \t]+|[ \t]+$/, "", key)
			if (key != k) next
			v = substr(line, eq + 1); gsub(/^[ \t]+|[ \t]+$/, "", v)
			if (length(v) >= 2) {
				a = substr(v, 1, 1); b = substr(v, length(v), 1)
				if ((a == "\"" && b == "\"") || (a == q && b == q)) v = substr(v, 2, length(v) - 2)
			}
			gsub(/^[ \t]+|[ \t]+$/, "", v)
			val = v
		}
		END { print val }' "$1"
}

# auth_has_sign_in FILE: 1 when a section holds an access_token and a non-zero
# expire_date (what RSTwitcher.cache_has_sign_in looks for; values unread).
auth_has_sign_in() {
	[[ -f "$1" ]] || { echo 0; return; }
	awk '
		function close_sec() { if (in_sec && at && nz) found = 1 }
		/^\[/ { close_sec(); in_sec = 1; at = 0; nz = 0; next }
		/^access_token=/ { at = 1 }
		/^expire_date=/ { v = substr($0, 13); sub(/\r$/, "", v); if (v + 0 != 0) nz = 1 }
		END { close_sec(); print (found ? 1 : 0) }' "$1"
}

# ini_value FILE SECTION KEY: a settings.ini string value (a folder path; not a
# secret).
ini_value() {
	[[ -f "$1" ]] || return 0
	awk -v s="[$2]" -v k="$3" '
		{ line = $0; sub(/\r$/, "", line) }
		/^\[/ { in_s = (line == s); next }
		in_s && index(line, k "=") == 1 {
			v = substr(line, length(k) + 2)
			if (v ~ /^".*"$/) v = substr(v, 2, length(v) - 2)
			print v; exit
		}' "$1"
}

# --- Godot ----------------------------------------------------------------------

# Runs Godot with a throwaway HOME / XDG dirs (user:// is empty) and no relay
# env vars, from an empty dir, under a watchdog. Output goes to $1.
# KEEP_RELAY_ENV=1 keeps NIVEK_DEVICE_TOKEN / NIVEK_RELAY_URL (for the --auth
# helper only; never for the app).
run_godot() {
	local log="$1" secs="$2"; shift 2
	local home="$WORK/godot-home"
	mkdir -p "$home/data" "$home/config" "$home/cache"
	local t=()
	command -v timeout >/dev/null 2>&1 && t=(timeout "$secs")
	local drop=(-u RSO_BOOT_REPAIRED)
	[[ "${KEEP_RELAY_ENV:-0}" == 1 ]] || drop+=(-u NIVEK_DEVICE_TOKEN -u NIVEK_RELAY_URL)
	(cd "$home" && env "${drop[@]}" \
		HOME="$home" XDG_DATA_HOME="$home/data" XDG_CONFIG_HOME="$home/config" XDG_CACHE_HOME="$home/cache" \
		${t[@]+"${t[@]}"} "$GODOT_BIN" "$@") >"$log" 2>&1
}

godot_ok=0
if (( NO_GODOT )); then
	skip godot_binary "(--no-godot)"
	skip godot_version "(--no-godot)"
else
	if [[ -z "$GODOT_BIN" ]]; then GODOT_BIN="${GODOT:-}"; fi
	if [[ -z "$GODOT_BIN" ]]; then
		for c in godot4 godot; do
			if command -v "$c" >/dev/null 2>&1; then GODOT_BIN="$(command -v "$c")"; break; fi
		done
	fi
	# A bare command name (no slash) is looked up on PATH.
	if [[ -n "$GODOT_BIN" && "$GODOT_BIN" != */* ]] && command -v "$GODOT_BIN" >/dev/null 2>&1; then
		GODOT_BIN="$(command -v "$GODOT_BIN")"
	fi
	if [[ -z "$GODOT_BIN" ]]; then
		fail godot_binary "no Godot found: pass --godot PATH, set GODOT, or put godot on PATH (Godot 4.6.1, see SETUP.md)"
		skip godot_version "(no Godot)"
	elif [[ ! -f "$GODOT_BIN" || ! -x "$GODOT_BIN" ]]; then
		fail godot_binary "'$GODOT_BIN' is not an executable file"
		skip godot_version "(no Godot)"
	else
		pass godot_binary "$GODOT_BIN"
		run_godot "$WORK/version.log" 60 --headless --version
		rc=$?
		ver="$(grep -m1 -oE '^[0-9]+\.[0-9]+(\.[0-9]+)?[^[:space:]]*' "$WORK/version.log")"
		if (( rc != 0 )) || [[ -z "$ver" ]]; then
			fail godot_version "could not read the version (exit $rc)"
		elif [[ "$ver" =~ ^4\.6\.1(\.|$) ]]; then
			pass godot_version "$ver"
			godot_ok=1
		elif [[ "$ver" =~ ^4\.6(\.|$) ]]; then
			pass godot_version "$ver (4.6 series; CI pins 4.6.1)"
			godot_ok=1
		else
			fail godot_version "$ver: need Godot 4.6 (4.6.1 recommended)"
		fi
	fi
fi

# --- class cache ------------------------------------------------------------------

CACHE="$REPO/.godot/global_script_class_cache.cfg"
IMPORT_HINT="run: \"${GODOT_BIN:-godot}\" --headless --path \"$REPO\" --import"
if [[ ! -f "$CACHE" ]]; then
	fail class_cache "no .godot/global_script_class_cache.cfg (never imported); $IMPORT_HINT"
elif (( ! godot_ok )); then
	skip class_cache "cache file exists; freshness not checked (needs Godot 4.6)"
else
	# RSBoot's dry run: prints "RSBOOT missing=[...] action=..." and quits with 42.
	RSO_BOOT_REPAIR_DRY_RUN=1 run_godot "$WORK/boot.log" 120 --headless --path "$REPO"
	rc=$?
	line="$(grep -m1 -E '^RSBOOT missing=\[' "$WORK/boot.log")"
	if [[ -z "$line" ]]; then
		fail class_cache "RSBoot dry run printed no decision (exit $rc); $IMPORT_HINT"
	else
		missing="$(sed -E 's/^RSBOOT missing=\[([^]]*)\].*/\1/' <<<"$line")"
		classes="$(grep -oE 'classes=[0-9]+' <<<"$line" | head -n1)"
		if [[ -z "$missing" ]]; then
			pass class_cache "up to date (${classes:-classes=?})"
		else
			fail class_cache "stale, missing [$missing]; $IMPORT_HINT (the app also repairs this itself on an editor build)"
		fi
	fi
fi

# --- user data --------------------------------------------------------------------

if [[ -z "$USER_DIR" ]]; then
	case "$(uname -s)" in
		Darwin) USER_DIR="$HOME/Library/Application Support/Godot/app_userdata/$APP_NAME" ;;
		MINGW*|MSYS*|CYGWIN*) USER_DIR="${APPDATA:-$HOME/AppData/Roaming}/Godot/app_userdata/$APP_NAME" ;;
		*) USER_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/godot/app_userdata/$APP_NAME" ;;
	esac
fi
DATA_DIR="$USER_DIR"
ini_dir="$(ini_value "$USER_DIR/settings.ini" RSSettings data_dir)"
if [[ ! -d "$USER_DIR" ]]; then
	skip data_dir "no user data yet ($USER_DIR); start the app once"
elif [[ -n "$ini_dir" && ! -d "$ini_dir" ]]; then
	fail data_dir "settings.ini names a data folder that does not exist: $ini_dir"
else
	[[ -n "$ini_dir" ]] && DATA_DIR="$ini_dir"
	if [[ -f "$DATA_DIR/settings.tres" ]]; then
		pass data_dir "$DATA_DIR (settings.tres found)"
	else
		skip data_dir "$DATA_DIR (no settings.tres yet: all defaults)"
	fi
fi
SETTINGS="$DATA_DIR/settings.tres"
if [[ -f "$SETTINGS" ]] && ! grep -q 'script_class="RSSettings"' "$SETTINGS"; then
	fail settings_file "settings.tres is not an RSSettings text resource (the app keeps it untouched and saves nothing; see README)"
fi

# --- device token -----------------------------------------------------------------

token_src=""
if [[ -n "${NIVEK_DEVICE_TOKEN:-}" && -n "${NIVEK_DEVICE_TOKEN//[[:space:]]/}" ]]; then
	token_src="env NIVEK_DEVICE_TOKEN"
elif [[ "$(env_has "$ENV_FILE" NIVEK_DEVICE_TOKEN)" == 1 ]]; then
	token_src="nivek_relay.env"
elif [[ "$(tres_has "$SETTINGS" nivek_device_token 1)" == 1 ]]; then
	token_src="settings.tres (config window)"
fi

# --- Twitch settings (RSSettings.is_twitch_app_setup / is_twitcher_setup) --------

has_id="$(tres_has "$SETTINGS" client_id)"
has_secret="$(tres_has "$SETTINGS" client_secret)"
port_zero="$(tres_zero "$SETTINGS" redirect_port)"
custom_redirect="$(tres_has "$SETTINGS" redirect_url 1)"
has_bc="$(tres_has "$SETTINGS" broadcaster_id)"
app_ok=0
[[ "$has_id" == 1 && "$has_secret" == 1 && "$port_zero" == 0 ]] && app_ok=1

if [[ -n "$token_src" ]]; then
	pass device_token "set (source: $token_src)"
elif (( app_ok )); then
	skip device_token "not set: relay off, cheers come from Twitch; Bits/extension events need it (SETUP.md)"
else
	fail device_token "not set: NIVEK_DEVICE_TOKEN, nivek_relay.env or the config window's device token field (SETUP.md)"
fi

missing_app=()
[[ "$has_id" == 1 ]] || missing_app+=("client ID")
[[ "$has_secret" == 1 ]] || missing_app+=("client secret")
[[ "$port_zero" == 0 ]] || missing_app+=("redirect_port (0)")
if (( app_ok )); then
	if [[ "$custom_redirect" == 1 ]]; then
		pass twitch_app "client ID and secret set; custom redirect_url (register it on the Twitch app)"
	else
		pass twitch_app "client ID and secret set; redirect URL is the default $REDIRECT_DEFAULT"
	fi
elif [[ -n "$token_src" && "$has_id" == 0 && "$has_secret" == 0 ]]; then
	skip twitch_app "no Twitch application: relay-only (Twitch stays off at Start)"
else
	joined="$(printf '%s, ' "${missing_app[@]}")"
	fail twitch_app "missing: ${joined%, } (config window: + Twitch app credentials)"
fi

if (( ! app_ok )); then
	skip twitch_ready "(no Twitch application)"
	skip twitch_sign_in "(no Twitch application)"
else
	if [[ "$has_bc" == 1 ]]; then
		pass twitch_ready "is_twitcher_setup: application and broadcaster set"
	else
		fail twitch_ready "no broadcaster yet: press Connect with Twitcher once (filled from your account)"
	fi
	if [[ -f "$USER_DIR/$SIGN_IN_RESET_MARKER" ]]; then
		fail twitch_sign_in "the client ID changed while the overlay ran: the saved sign-in is cleared at the next launch; sign in again"
	elif [[ "$(auth_has_sign_in "$USER_DIR/auth.conf")" == 1 ]]; then
		pass twitch_sign_in "a saved Twitch sign-in exists (auth.conf)"
	else
		fail twitch_sign_in "no saved sign-in: press Connect with Twitcher and finish the browser sign-in"
	fi
fi

# --- online -------------------------------------------------------------------------

# http_code URL: prints the HTTP status ("000" when nothing answered).
http_code() {
	curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "$1" 2>/dev/null || true
}
url_host() { sed -E 's#^[a-zA-Z]+://##; s#[/?].*$##; s#^.*@##' <<<"$1"; }

if (( ! ONLINE )); then
	skip relay_reachable "(offline; pass --online)"
	skip twitch_reachable "(offline; pass --online)"
elif ! command -v curl >/dev/null 2>&1; then
	fail relay_reachable "--online needs curl"
	fail twitch_reachable "--online needs curl"
else
	# The relay URL, as RSNivekRelay._url() resolves it (a URL, not a secret;
	# only its host is printed). Never sends the device token.
	relay_url=""
	if [[ -n "${NIVEK_RELAY_URL:-}" && -n "${NIVEK_RELAY_URL//[[:space:]]/}" ]]; then
		relay_url="$NIVEK_RELAY_URL"
	elif [[ "$(env_has "$ENV_FILE" NIVEK_RELAY_URL)" == 1 ]]; then
		relay_url="$(env_scan "$ENV_FILE" NIVEK_RELAY_URL)"
	elif [[ "$(tres_present "$SETTINGS" nivek_relay_url)" == 1 ]]; then
		relay_url="$(awk '/^nivek_relay_url = / { v = substr($0, 19); sub(/\r$/, "", v); gsub(/^"|"$/, "", v); print; exit }' "$SETTINGS")"
	else
		relay_url="$RELAY_URL_DEFAULT"
	fi
	relay_url="$(sed -E 's/^[[:space:]]+|[[:space:]]+$//g' <<<"$relay_url")"
	if [[ -z "$relay_url" ]]; then
		skip relay_reachable "no relay URL set (relay disabled)"
	else
		probe="$(sed -E 's#^wss://#https://#; s#^ws://#http://#' <<<"$relay_url")"
		code="$(http_code "$probe")"
		if [[ "$code" =~ ^[1-5][0-9][0-9]$ ]]; then
			pass relay_reachable "$(url_host "$relay_url") answered HTTP $code (reachability only; the device token is not sent)"
		else
			fail relay_reachable "$(url_host "$relay_url") did not answer (network, DNS or firewall)"
		fi
	fi
	bad=()
	for u in https://id.twitch.tv/oauth2/validate https://api.twitch.tv/helix/users; do
		code="$(http_code "$u")"
		[[ "$code" =~ ^[1-5][0-9][0-9]$ ]] || bad+=("$(url_host "$u")")
	done
	if (( ${#bad[@]} == 0 )); then
		pass twitch_reachable "id.twitch.tv and api.twitch.tv answered (no token sent)"
	else
		fail twitch_reachable "no answer from ${bad[*]} (network, DNS or firewall)"
	fi
fi

# --- authenticated (--auth) ---------------------------------------------------------

# run_auth_helper CHECKS: runs tests/self_check_auth.gd in a throwaway project
# (no autoloads, empty user://) and turns its "RSO_SC <status> <check> <detail>"
# lines into PASS/FAIL/SKIP lines; a check in CHECKS that printed nothing
# FAILs. Nothing else from Godot's output is printed.
run_auth_helper() {
	local want="$1" proj="$WORK/auth-helper" log="$WORK/auth.log"
	mkdir -p "$proj"
	cp "$SCRIPT_DIR/self_check_auth.gd" "$proj/self_check_auth.gd"
	printf '%s\n' 'config_version=5' '' '[application]' '' 'config/name="rso-self-check-auth"' '' \
		'[debug]' '' 'file_logging/enable_file_logging=false' >"$proj/project.godot"
	KEEP_RELAY_ENV=1 RSO_SC_CHECKS="$want" RSO_SC_USER_DIR="$USER_DIR" RSO_SC_SETTINGS="$SETTINGS" \
		RSO_SC_ENV_FILE="$ENV_FILE" run_godot "$log" 90 --headless --path "$proj" --script res://self_check_auth.gd
	local rc=$? line rest st nm det seen=" "
	# Tests only (tests/verify_isolation.sh scans it for leaked values).
	[[ -n "${RSO_SELF_CHECK_AUTH_LOG_COPY:-}" ]] && cp "$log" "$RSO_SELF_CHECK_AUTH_LOG_COPY"
	while IFS= read -r line; do
		line="${line%$'\r'}"
		[[ "$line" == "RSO_SC "* ]] || continue
		rest="${line#RSO_SC }"
		st="${rest%% *}"; rest="${rest#* }"
		nm="${rest%% *}"; det=""
		[[ "$rest" == *" "* ]] && det="${rest#* }"
		case "$nm" in relay_auth|twitch_token) ;; *) continue ;; esac
		[[ "$seen" == *" $nm "* ]] && continue
		case "$st" in
			PASS) pass "$nm" "$det" ;;
			FAIL) fail "$nm" "$det" ;;
			SKIP) skip "$nm" "$det" ;;
			*) continue ;;
		esac
		seen+="$nm "
	done <"$log"
	local c cn
	for c in $want; do
		case "$c" in relay) cn=relay_auth ;; twitch) cn=twitch_token ;; *) continue ;; esac
		[[ "$seen" == *" $cn "* ]] || fail "$cn" "the Godot helper printed no result (exit $rc)"
	done
}

if (( ! AUTH )); then
	skip relay_auth "(opt-in; pass --auth)"
	skip twitch_token "(opt-in; pass --auth)"
else
	auth_checks=""
	if [[ -z "$token_src" ]]; then
		fail relay_auth "no device token set: NIVEK_DEVICE_TOKEN, nivek_relay.env or the config window's device token field (SETUP.md)"
	elif (( godot_ok )); then
		auth_checks+=" relay"
	else
		fail relay_auth "needs Godot 4.6 (runs in a headless Godot helper): pass --godot PATH, without --no-godot"
	fi
	if [[ -f "$USER_DIR/$SIGN_IN_RESET_MARKER" ]]; then
		skip twitch_token "the saved sign-in is cleared at the next launch (the client ID changed); sign in again"
	elif [[ "$(auth_has_sign_in "$USER_DIR/auth.conf")" != 1 ]]; then
		skip twitch_token "no saved sign-in (auth.conf)"
	elif (( godot_ok )); then
		auth_checks+=" twitch"
	else
		fail twitch_token "needs Godot 4.6 (Twitcher encrypts the saved token; only a headless Godot helper can read it): pass --godot PATH, without --no-godot"
	fi
	[[ -n "$auth_checks" ]] && run_auth_helper "$auth_checks"
fi

if (( N_FAIL > 0 )); then
	echo "self_check: FAIL ($N_FAIL failed, $N_PASS passed, $N_SKIP skipped)"
	exit 1
fi
echo "self_check: PASS ($N_PASS passed, $N_SKIP skipped)"
exit 0
