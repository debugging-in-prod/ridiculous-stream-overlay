extends Node
class_name RSDiagnostics

## Opt-in diagnostics upload: sanitized log files, sent to nivek so Kevin can
## read a streamer's errors without asking them to find log files.
##
## Consent: nothing is ever sent while RSSettings.share_diagnostics_enabled is
## false (default). That one toggle (config window, Advanced tab, "Share
## diagnostics") is the consent for both triggers:
## - "startup": once per session, right after "Save & Start Overlay"
##   (RSMain._start_sources -> send_startup_report). No periodic or background
##   uploads.
## - "manual": the "Send diagnostics" button in the config window
##   (RSWinConfig.send_diagnostics), allowed from config mode too.
##
## What is sent: only the newest log files (*.log / *.txt) from the Godot log
## folder (debug/file_logging/log_path, user://logs) and the data folder's logs/
## (RSSettings.get_logs_path; the same folder unless a custom data folder is
## set), each cut to its last MAX_BYTES_PER_FILE bytes, then sanitized
## (sanitize) and capped (MAX_CHARS_PER_FILE, MAX_TOTAL_CHARS). Never
## settings.tres, user media, sounds or videos: other files are never opened.
##
## Endpoint contract (nivek adds the receiving endpoint):
##   POST <scheme>://<relay host>/api/overlay/diagnostics
##   (default https://peanutbudderbot.com/api/overlay/diagnostics)
## The URL is derived from the relay URL (NIVEK_RELAY_URL / nivek_relay.env /
## RSSettings.nivek_relay_url, as RSNivekRelay resolves it): wss -> https,
## ws -> http, the path replaced by DIAGNOSTICS_PATH, query and user info
## dropped (endpoint_from_relay_url), so a self-hosted relay host is respected.
## NIVEK_DIAGNOSTICS_URL (OS env or nivek_relay.env) overrides it.
##   Authorization: Bearer <nivek device token>   (required: same lookup as the
##     relay, never in the body or URL. The endpoint answers 401 without it, so
##     with no device token configured nothing is collected or sent and the
##     status reads STATUS_NO_TOKEN.)
##   Content-Type: application/json
##   {"schema": 1, "app_version": "...", "platform": "<OS.get_name()>",
##    "engine": "<Engine version>", "sent_at": "<ISO 8601 UTC>",
##    "trigger": "manual" | "startup",
##    "logs": [{"name": "<file name only>", "content": "<sanitized text>"}]}
## Any 2xx is success. 401, 413 and 429 (Retry-After in seconds) get their own
## status (http_failure_text); other failures read "Failed: ...". Network
## errors are reported in status_text only (no error popups); nothing here ever
## logs a token, secret or the request body. With no log file (or only blank
## ones) nothing is sent and the status reads STATUS_NO_LOGS.

static var _log: TwitchLogger = TwitchLogger.new(&"RSDiagnostics")

signal report_finished(ok: bool, status: String)

const SCHEMA := 1
const DEFAULT_ENDPOINT := "https://peanutbudderbot.com/api/overlay/diagnostics"
const DIAGNOSTICS_PATH := "/api/overlay/diagnostics"
const ENV_URL := "NIVEK_DIAGNOSTICS_URL"
const TRIGGER_MANUAL := "manual"
const TRIGGER_STARTUP := "startup"

## Newest log files sent, at most.
const MAX_FILES := 3
## Bytes read from the end of each log file (older lines are dropped).
const MAX_BYTES_PER_FILE := 64 * 1024
## Characters kept per file after sanitizing (the tail).
const MAX_CHARS_PER_FILE := 64 * 1024
## Characters of log content in one report, all files together.
const MAX_TOTAL_CHARS := 160 * 1024
const LOG_EXTENSIONS: PackedStringArray = ["log", "txt"]
const REQUEST_TIMEOUT_S := 20.0
## Configured secrets and names shorter than this are not replaced verbatim
## (replacing one or two letters everywhere would wreck the logs); the generic
## patterns still apply to them.
const MIN_REPLACE_LEN := 3
## Viewer IDs shorter than this are not replaced verbatim (see _add_id).
const MIN_ID_LEN := 6
## Environment variables read for the OS account names (account_names).
const ACCOUNT_ENV_KEYS: PackedStringArray = ["USERNAME", "USER", "LOGNAME", "HOME", "USERPROFILE"]

const STATUS_OFF := "Turn on Share diagnostics first"
const STATUS_NO_TOKEN := "Pair this overlay with a device token to send diagnostics"
const STATUS_SENDING := "Sending..."
const STATUS_SENT := "Sent"
const STATUS_BUSY := "Already sending"
const STATUS_NO_LOGS := "No log files to send"
const STATUS_TOKEN_REJECTED := "Device token rejected, pair again"
const STATUS_TOO_LARGE := "Report too large"
## 429 without a usable Retry-After (else "Try again in N min").
const STATUS_RETRY_LATER := "Too many reports, try again later"

const REDACTED := "<redacted>"
const USER := "<user>"

## Last status for the config window ("Sent", "Failed: ...", STATUS_OFF, ...).
var status_text := ""
## HTTP requests started (an attempt counts even if the request call failed).
var request_attempts := 0
## send_report calls refused because the toggle was off.
var refused_off := 0
## send_report calls refused because no device token is configured.
var refused_no_token := 0
## Times the startup hook ran, and whether it sent.
var startup_runs := 0
var startup_sent := false
var last_trigger := ""

## Tests only: replaces endpoint_url() (a local stub server).
var endpoint_override := ""
## Tests only: replaces log_dirs() (a scratch folder).
var log_dirs_override: PackedStringArray = []
## Tests only: extra names collect_names() returns (the smoke test adds "home",
## as a HOME folder named "home" once did on CI, and "secret").
var extra_names: PackedStringArray = []

var _http: HTTPRequest
var _busy := false
var _startup_done := false


func is_enabled() -> bool:
	return RS.settings != null and RS.settings.share_diagnostics_enabled == true


func is_busy() -> bool:
	return _busy


## True when a device token is configured (env NIVEK_DEVICE_TOKEN,
## nivek_relay.env or settings). Without one nothing is sent (the endpoint
## requires it). The value itself is never logged.
func has_device_token() -> bool:
	return not _device_token().is_empty()


## Called once by RSMain._start_sources when the overlay starts: sends one
## "startup" report only if the toggle is on and a device token is configured
## (send_report refuses otherwise). Never again this session.
func send_startup_report() -> void:
	startup_runs += 1
	if _startup_done:
		return
	_startup_done = true
	if not is_enabled():
		return
	startup_sent = send_report(TRIGGER_STARTUP)


## Sends one report now. Refused (false, nothing collected or sent) while the
## toggle is off (STATUS_OFF wins), without a device token (STATUS_NO_TOKEN),
## while a report is in flight or without an endpoint. Refused (false, nothing
## sent) when no log file has any content (STATUS_NO_LOGS).
func send_report(trigger: String) -> bool:
	if not is_enabled():
		refused_off += 1
		_finish(false, STATUS_OFF)
		return false
	var token: String = _device_token()
	if token.is_empty():
		refused_no_token += 1
		last_trigger = trigger
		_finish(false, STATUS_NO_TOKEN)
		return false
	if _busy:
		_finish(false, STATUS_BUSY)
		return false
	var url: String = endpoint_url()
	if url.is_empty():
		_finish(false, "Failed: no diagnostics address")
		return false
	last_trigger = trigger
	var payload: Dictionary = build_payload(trigger)
	if (payload["logs"] as Array).is_empty():
		_finish(false, STATUS_NO_LOGS)
		return false
	var body: String = JSON.stringify(payload)
	var headers := PackedStringArray([
		"Content-Type: application/json",
		"User-Agent: RidiculousStream/%s" % _app_version(),
	])
	headers.append("Authorization: Bearer %s" % token)
	_ensure_http()
	request_attempts += 1
	var err: Error = _http.request(url, headers, HTTPClient.METHOD_POST, body)
	if err != OK:
		_finish(false, "Failed: could not start the request (%s)" % error_string(err))
		return false
	_busy = true
	status_text = STATUS_SENDING
	_log.i("Diagnostics report (%s): sending %d bytes to %s" % [trigger, body.to_utf8_buffer().size(), _url_for_log(url)])
	return true


func _ensure_http() -> void:
	if _http != null:
		return
	_http = HTTPRequest.new()
	_http.name = &"http"
	_http.timeout = REQUEST_TIMEOUT_S
	_http.request_completed.connect(_on_request_completed)
	add_child(_http)


func _on_request_completed(result: int, code: int, headers: PackedStringArray, _body: PackedByteArray) -> void:
	_busy = false
	if result != HTTPRequest.RESULT_SUCCESS:
		_finish(false, "Failed: %s" % result_text(result))
	elif code < 200 or code > 299:
		_finish(false, http_failure_text(code, headers))
	else:
		_finish(true, STATUS_SENT)


## The status for a non-2xx answer: 401 the device token was rejected, 413 the
## report is too large, 429 rate limited ("Try again in N min" from
## Retry-After seconds, rounded up; STATUS_RETRY_LATER without a usable one),
## anything else "Failed: HTTP <code>".
static func http_failure_text(code: int, headers: PackedStringArray) -> String:
	match code:
		401:
			return STATUS_TOKEN_REJECTED
		413:
			return STATUS_TOO_LARGE
		429:
			var retry: String = _header_value(headers, "retry-after")
			if retry.is_valid_int() and int(retry) >= 0:
				return "Try again in %d min" % maxi(1, ceili(int(retry) / 60.0))
			return STATUS_RETRY_LATER
	return "Failed: HTTP %d" % code


## The value of the first header named `header` (lower case; matched
## case-insensitively), "" if none.
static func _header_value(headers: PackedStringArray, header: String) -> String:
	for h: String in headers:
		var colon: int = h.find(":")
		if colon > 0 and h.substr(0, colon).strip_edges().to_lower() == header:
			return h.substr(colon + 1).strip_edges()
	return ""


func _finish(ok: bool, text: String) -> void:
	status_text = text
	if text != STATUS_OFF:
		_log.i("Diagnostics report (%s): %s" % [last_trigger, text])
	report_finished.emit(ok, text)


static func result_text(result: int) -> String:
	if result == HTTPRequest.RESULT_CANT_CONNECT or result == HTTPRequest.RESULT_CONNECTION_ERROR:
		return "no connection"
	if result == HTTPRequest.RESULT_CANT_RESOLVE:
		return "server not found"
	if result == HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
		return "secure connection failed"
	if result == HTTPRequest.RESULT_TIMEOUT:
		return "timed out"
	if result == HTTPRequest.RESULT_NO_RESPONSE:
		return "no response"
	return "network error %d" % result


## Scheme, host and port only (the URL never holds a secret, but keep logs short).
static func _url_for_log(url: String) -> String:
	var i: int = url.find("://")
	if i < 0:
		return url
	var rest: String = url.substr(i + 3)
	var slash: int = rest.find("/")
	return url.substr(0, i + 3) + (rest if slash < 0 else rest.substr(0, slash))


#region Payload
func build_payload(trigger: String) -> Dictionary:
	return {
		"schema": SCHEMA,
		"app_version": _app_version(),
		"platform": OS.get_name(),
		"engine": str(Engine.get_version_info().get("string", "")),
		"sent_at": Time.get_datetime_string_from_system(true) + "Z",
		"trigger": trigger,
		"logs": collect_logs(),
	}


static func _app_version() -> String:
	return str(ProjectSettings.get_setting("application/config/version", ""))


## [{"name", "content"}], newest file first, sanitized and capped. Blank
## files (nothing but whitespace) are left out; [] when there is nothing to send.
func collect_logs() -> Array[Dictionary]:
	var secrets: PackedStringArray = collect_secrets()
	var names: PackedStringArray = collect_names()
	var out: Array[Dictionary] = []
	var total: int = 0
	for path: String in log_files():
		if total >= MAX_TOTAL_CHARS:
			break
		var raw: String = read_tail(path, MAX_BYTES_PER_FILE)
		if raw.strip_edges().is_empty():
			continue
		var text: String = sanitize(raw, secrets, names)
		var room: int = mini(MAX_CHARS_PER_FILE, MAX_TOTAL_CHARS - total)
		if text.length() > room:
			text = text.substr(text.length() - room)
		total += text.length()
		out.append({"name": sanitize(path.get_file(), secrets, names), "content": text})
	return out


## Folders searched for log files (absolute paths, no duplicates).
func log_dirs() -> PackedStringArray:
	if not log_dirs_override.is_empty():
		return log_dirs_override
	var out := PackedStringArray()
	var godot_log: String = str(ProjectSettings.get_setting("debug/file_logging/log_path", "user://logs/godot.log"))
	for d: String in [ProjectSettings.globalize_path(godot_log.get_base_dir()), ProjectSettings.globalize_path(RSSettings.get_logs_path())]:
		var n: String = d.replace("\\", "/").trim_suffix("/")
		if not n.is_empty() and not out.has(n):
			out.append(n)
	return out


## Up to MAX_FILES log files (LOG_EXTENSIONS only), newest first.
func log_files() -> PackedStringArray:
	var found: Array = []
	var seen: Dictionary = {}
	for dir_path: String in log_dirs():
		if not DirAccess.dir_exists_absolute(dir_path):
			continue
		var dir := DirAccess.open(dir_path)
		if dir == null:
			continue
		for f: String in dir.get_files():
			if not is_log_file_name(f):
				continue
			var p: String = dir_path.path_join(f)
			if seen.has(p):
				continue
			seen[p] = true
			found.append([FileAccess.get_modified_time(p), p])
	found.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var out := PackedStringArray()
	for item: Array in found:
		if out.size() >= MAX_FILES:
			break
		out.append(item[1])
	return out


## Only plain log files: never settings, media or anything else.
static func is_log_file_name(file_name: String) -> bool:
	var lower: String = file_name.to_lower()
	if not LOG_EXTENSIONS.has(lower.get_extension()):
		return false
	return not lower.contains("settings") and not lower.contains("token") and not lower.contains("auth")


## The last `max_bytes` bytes of the file as text, starting at a line start
## (so a cut never splits a UTF-8 character). "" if it can't be read.
static func read_tail(path: String, max_bytes: int) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var length: int = f.get_length()
	var cut: bool = length > max_bytes
	if cut:
		f.seek(length - max_bytes)
	var buf: PackedByteArray = f.get_buffer(mini(length, max_bytes))
	f.close()
	if cut:
		var nl: int = buf.find(10)
		buf = buf.slice(nl + 1) if nl >= 0 else PackedByteArray()
	return buf.get_string_from_utf8()
#endregion


#region Secrets and names
## Every configured secret value: the nivek device token (env, nivek_relay.env
## and settings, whichever are set), the Twitch client secret and client ID,
## the Twitch OAuth access/refresh tokens in memory, the OBS password.
func collect_secrets() -> PackedStringArray:
	var out := PackedStringArray()
	var s: RSSettings = RS.settings
	if s != null:
		for v: String in [s.nivek_device_token, s.client_secret, s.client_id, s.obs_websocket_password]:
			_add_value(out, v)
	_add_value(out, OS.get_environment("NIVEK_DEVICE_TOKEN"))
	_add_value(out, _device_token())
	if is_instance_valid(RS.nivek_relay):
		_add_value(out, RS.nivek_relay.env_value("NIVEK_DEVICE_TOKEN"))
	# The OAuth tokens Twitcher holds in memory (read, never logged).
	var auth: Variant = RS.twitcher.get(&"auth") if is_instance_valid(RS.twitcher) else null
	var token: Variant = (auth as Object).get(&"token") if auth is Object and is_instance_valid(auth) else null
	if token is Object and is_instance_valid(token):
		for field: StringName in [&"_access_token", &"_refresh_token"]:
			var v: Variant = (token as Object).get(field)
			if v is String:
				_add_value(out, v)
	return out


## Names that identify the streamer or viewers: the broadcaster name and ID,
## every known or cached chatter (RSUserMng known / unknown: login, display
## name and user ID of MIN_ID_LEN+ digits; and the user files in the users
## folder, named <id>_<login>.json), the OS account name (account_names). No
## cap: sanitize looks each log word up in a set, so any number is cheap.
func collect_names() -> PackedStringArray:
	var seen: Dictionary = {}
	var s: RSSettings = RS.settings
	if s != null:
		_add_name(seen, s.broadcaster_name)
		_add_name(seen, s.broadcaster_id)
	var env: Dictionary = {}
	for env_key: String in ACCOUNT_ENV_KEYS:
		env[env_key] = OS.get_environment(env_key)
	for n: String in account_names(env):
		_add_name(seen, n)
	if is_instance_valid(RS.user_mng):
		for n: Variant in RS.user_mng.username_to_user_id.keys():
			_add_name(seen, str(n))
		for users: Dictionary in [RS.user_mng.known, RS.user_mng.unknown]:
			for u: Variant in users.values():
				if u is RSUser and is_instance_valid(u):
					_add_name(seen, (u as RSUser).username)
					_add_name(seen, (u as RSUser).display_name)
					_add_id(seen, str((u as RSUser).user_id))
	var users_path: String = RSSettings.get_users_path()
	var users_dir: DirAccess = DirAccess.open(users_path) if DirAccess.dir_exists_absolute(users_path) else null
	if users_dir != null:
		for f: String in users_dir.get_files():
			var base: String = f.get_basename()
			var us: int = base.find("_")
			if f.get_extension().to_lower() == "json" and us > 0:
				_add_name(seen, base.substr(us + 1))
				_add_id(seen, base.substr(0, us))
	for n: String in extra_names:
		_add_name(seen, n)
	return PackedStringArray(seen.values())



## The OS account names from these environment values: USERNAME, USER and
## LOGNAME, plus the HOME / USERPROFILE folder name only when it is one of
## those (case-insensitive). A home folder named otherwise (a CI runner's
## ".../home") is no account name, and the home-folder patterns cover the
## path anyway.
static func account_names(env: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var lowered: Array[String] = []
	for k: String in ["USERNAME", "USER", "LOGNAME"]:
		var v: String = str(env.get(k, "")).strip_edges()
		if not v.is_empty() and not out.has(v):
			out.append(v)
			lowered.append(v.to_lower())
	for k: String in ["HOME", "USERPROFILE"]:
		var base: String = str(env.get(k, "")).strip_edges().replace("\\", "/").trim_suffix("/").get_file()
		if not base.is_empty() and lowered.has(base.to_lower()) and not out.has(base):
			out.append(base)
	return out


## A viewer's numeric Twitch ID, only when it is long enough not to be mistaken
## for an ordinary number in the logs (error codes, sizes, volumes).
static func _add_id(seen: Dictionary, id: String) -> void:
	if id.length() >= MIN_ID_LEN and id.is_valid_int():
		_add_name(seen, id)


## One name, deduplicated case-insensitively (sanitize ignores case).
static func _add_name(seen: Dictionary, v: String) -> void:
	var t: String = v.strip_edges()
	if t.length() >= MIN_REPLACE_LEN and not seen.has(t.to_lower()):
		seen[t.to_lower()] = t


static func _add_value(out: PackedStringArray, v: String) -> void:
	var t: String = v.strip_edges()
	if t.length() >= MIN_REPLACE_LEN and not out.has(t):
		out.append(t)


## The device token the relay uses (env NIVEK_DEVICE_TOKEN, nivek_relay.env,
## settings). Only for the Authorization header; never logged.
func _device_token() -> String:
	if is_instance_valid(RS.nivek_relay):
		return RS.nivek_relay.device_token()
	var v: String = OS.get_environment("NIVEK_DEVICE_TOKEN").strip_edges()
	if not v.is_empty():
		return v
	return RS.settings.nivek_device_token.strip_edges() if RS.settings != null else ""
#endregion


#region Endpoint
## endpoint_override (tests), else NIVEK_DIAGNOSTICS_URL (OS env or
## nivek_relay.env), else derived from the relay URL.
func endpoint_url() -> String:
	if not endpoint_override.is_empty():
		return endpoint_override
	var env_url: String = _env(ENV_URL)
	if not env_url.is_empty():
		return env_url
	var relay_url: String = ""
	if is_instance_valid(RS.nivek_relay):
		relay_url = RS.nivek_relay.relay_url()
	elif RS.settings != null:
		relay_url = OS.get_environment("NIVEK_RELAY_URL").strip_edges()
		if relay_url.is_empty():
			relay_url = RS.settings.nivek_relay_url.strip_edges()
	return endpoint_from_relay_url(relay_url)


func _env(key: String) -> String:
	if is_instance_valid(RS.nivek_relay):
		return RS.nivek_relay.env_value(key)
	return OS.get_environment(key).strip_edges()


## The diagnostics URL for a relay URL: wss -> https, ws -> http (http/https
## kept, no scheme = https), same host and port, path DIAGNOSTICS_PATH, no
## query, fragment or user info. Blank relay URL: DEFAULT_ENDPOINT. Any other
## scheme or no host: "" (nothing is sent).
static func endpoint_from_relay_url(relay_url: String) -> String:
	var u: String = relay_url.strip_edges()
	if u.is_empty():
		return DEFAULT_ENDPOINT
	var scheme: String = "https"
	var rest: String = u
	var sep: int = u.find("://")
	if sep >= 0:
		var given: String = u.substr(0, sep).to_lower()
		rest = u.substr(sep + 3)
		match given:
			"wss", "https":
				scheme = "https"
			"ws", "http":
				scheme = "http"
			_:
				return ""
	var end: int = rest.length()
	for ch: String in ["/", "?", "#"]:
		var i: int = rest.find(ch)
		if i >= 0 and i < end:
			end = i
	var authority: String = rest.substr(0, end)
	var at: int = authority.rfind("@")
	if at >= 0:
		authority = authority.substr(at + 1)
	if authority.is_empty() or authority.begins_with(":"):
		return ""
	return "%s://%s%s" % [scheme, authority, DIAGNOSTICS_PATH]
#endregion


#region Sanitizer
# Generic patterns, applied after the configured secrets and before the known
# names (a name such as "home", "users" or "secret" must never break them). Each is
# [pattern, replacement]; ${1} etc. are the pattern's groups. Over-redacting is
# fine: a log that leaks nothing matters more than a readable one.
const _SECRET_KEY := r"(?:access[_-]?token|refresh[_-]?token|id[_-]?token|token|secret|password|passwd|pwd|oauth|authorization|auth[_-]?key|bearer|api[_-]?key|apikey|cookie|session[_-]?id|signature|salt|challenge|credential|private[_-]?key)"
const _NAME_KEY := r"(?:user|login|name|broadcaster|chatter|channel|nick|viewer|display|raider|gifter|recipient|sender|moderator|message|text|input|email|from_|to_)"
# key=value / key: value keys holding a name or user ID, matched anywhere in the
# key: user_name, display-name (IRC tags), msg-param-login, room-id, ...
const _NAME_KV_KEY := r"(?:user|login|name|display|broadcaster|chatter|channel|nick|viewer|raider|gifter|recipient|sender|moderator|room[_-]?id)"
# One name: ASCII letters, digits, _ or any non-ASCII character (localized
# Twitch display names).
const _NAME_CHAR := r"(?:[A-Za-z0-9_]|[^\x00-\x7F])"
# An ASCII word character: the boundary for pure-ASCII names, so a non-ASCII
# neighbour (emoji, ’, …, CJK) ends the word ("kevin👋", "kevin’s", "kevinさん").
const _ASCII_WORD_CHAR := r"[A-Za-z0-9_]"
const _VALUE := r"(\"[^\"\r\n]*\"|'[^'\r\n]*'|[^\s\"',;&}\]]+)"
# A name value: as _VALUE, but a bare one also stops at ")" ("(x=name)").
const _NAME_VALUE := r"(\"[^\"\r\n]*\"|'[^'\r\n]*'|[^\s\"',;&}\])]+)"
static var _rules: Array = []
static var _re_ansi: RegEx
static var _re_long: RegEx
static var _re_digit: RegEx
static var _re_letter: RegEx
## One word as names are matched: a run of _NAME_CHAR.
static var _re_word: RegEx
static var _re_word_only: RegEx
## One ASCII word: a run of _ASCII_WORD_CHAR (pure-ASCII names are looked up in
## these as well, with non-ASCII characters as boundaries).
static var _re_ascii_word: RegEx
static var _re_ascii_word_only: RegEx


static func _compile() -> void:
	if not _rules.is_empty():
		return
	var specs: Array = [
		# Whole Authorization header values (any scheme, to the end of the line).
		[r"(?i)(authorization\"?\s*[:=]\s*)\"?[^\r\n\"]*\"?", "${1}" + REDACTED],
		# IRC / Twitch chat tokens.
		[r"(?i)\boauth:[^\s\"',;&]+", "oauth:" + REDACTED],
		[r"\bPASS\s+\S+", "PASS " + REDACTED],
		[r"(?i)\b(bearer|basic)\s+[A-Za-z0-9\-._~+/]+=*", "${1} " + REDACTED],
		# URL user info and secret query parameters.
		[r"(?i)\b([a-z][a-z0-9+.\-]*://)[^/\s:@\"']+:[^/\s@\"']+@", "${1}" + REDACTED + "@"],
		[r"(?i)([?&#;](?:code|state|access_token|refresh_token|id_token|token|client_secret|client_id|password|key|sig|signature|login|user|channel)=)[^&#\s\"']+", "${1}" + REDACTED],
		# JSON / Godot dictionary string values: "key": "value".
		[r"(?i)(\"[^\"\\\r\n]*" + _SECRET_KEY + r"[^\"\\\r\n]*\"\s*:\s*)\"(?:[^\"\\\r\n]|\\.)*\"", "${1}\"" + REDACTED + "\""],
		[r"(?i)(\"[^\"\\\r\n]*" + _NAME_KEY + r"[^\"\\\r\n]*\"\s*:\s*)\"(?:[^\"\\\r\n]|\\.)*\"", "${1}\"" + USER + "\""],
		# Numeric user IDs in JSON / dictionaries: "broadcaster_user_id": 123.
		[r"(?i)(\"[^\"\\\r\n]*(?:user|broadcaster|chatter|channel|viewer|raider|gifter|recipient|sender|moderator|from_|to_)[^\"\\\r\n]*id\"\s*:\s*)-?\d+", "${1}\"" + USER + "\""],
		# key=value / key: value.
		[r"(?i)\b([\w.\-]*" + _SECRET_KEY + r"[\w.\-]*)(\s*[=:]\s*)" + _VALUE, "${1}${2}" + REDACTED],
		# (Not "user://" paths: the separator is never followed by "//".)
		[r"(?i)\b([\w.\-]*" + _NAME_KV_KEY + r"[\w.\-]*)(\s*[=:](?!//)\s*)" + _NAME_VALUE, "${1}${2}" + USER],
		# Chat and IRC lines: keep the verb, drop who and what (the tags before
		# the verb, display-name=... etc., went with key=value above).
		# IRC verbs are upper case (case-sensitive, so ordinary words survive).
		[r"(?m)^(.*?\b(?:PRIVMSG|WHISPER|JOIN|PART|NOTICE|USERNOTICE|CLEARCHAT|CLEARMSG|ROOMSTATE|USERSTATE|GLOBALUSERSTATE|HOSTTARGET)\b).*$", "${1} " + REDACTED],
		# IRC numeric replies that carry nicks (welcome, NAMES list, MOTD).
		[r"(?m):\S+\s(00[1-4]|353|366|372|375|376)\s.*$", ":<host> ${1} " + REDACTED],
		[r":[^\s!:]+![^\s@]+@\S+", ":" + USER],
		[r"(?i)\b[A-Za-z0-9_]+(\.tmi\.twitch\.tv)\b", USER + "${1}"],
		# Channels written as #name (not a URL fragment or a [color=#f00] code).
		[r"(?<![\w&/=#\\])#[A-Za-z0-9_]{2,25}\b", "#" + USER],
		# E-mail addresses and JSON Web Tokens.
		[r"[\w.+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)+", REDACTED],
		[r"\beyJ[A-Za-z0-9_\-]*\.[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]*", REDACTED],
		# RSVetting lines name the chatter (and, for Impersonate, the target
		# broadcaster) and quote their message: keep only the verb.
		[r"(?im)^(.*?RSVetting.*?\b(?:autoaccepted\.?|blocked|impersonate (?:allowed|blocked)))(?:\s.*)?$", "${1} " + REDACTED],
		[r"\S+(\s+---\s+THIS THING)", USER + "${1}"],
		[r"(?i)(received response \([^)\r\n]*\):\s*)\S+", "${1}" + USER],
		# Names in this app's (and Twitcher's) own log lines.
		[r"(?i)(channel points redeemed\.?\s+)\S+", "${1}" + USER],
		[r"(?i)(identity\s*->\s*)[^\r\n(]+", "${1}" + USER + " "],
		[r"(?i)(\bchat of\s+)[^\r\n(]+", "${1}" + USER + " "],
		[r"(?i)(\b(?:twitch sign-in:|adding user|username was not found:|can't leave|channel updated)\s+)\S+", "${1}" + USER],
		[r"(?i)(\buser_id\s+)\d+", "${1}" + USER],
		[r"(?i)(\b(?:channel|destructibles_names)\()[^)\r\n]*", "${1}" + USER],
		[r"(RSShoutoutMng:\s+)\S+(\s+is\s+(?:not a streamer|already in the queue))", "${1}" + USER + "${2}"],
		[r"\S+(\s+joined\b)", USER + "${1}"],
		# Alerts: "... from <name>", "... by <name>" (follow, sub, raid, cheer,
		# Power-up; localized display names too).
		[r"(?i)\b(from|by)\s+@?" + _NAME_CHAR + r"{2,25}(?!" + _NAME_CHAR + r")", "${1} " + USER],
		# @mentions (not the "@host" of a URL or address).
		[r"(?<![^\s(\[,;:'\"])@[A-Za-z0-9_]{3,25}\b(?![.\-])", "@" + USER],
		# Home folders: C:\Users\<name>, /home/<name>, /Users/<name>.
		[r"(?i)\b([A-Z]:[\\/]+(?:Users|Documents and Settings)[\\/]+)[^\\/\r\n\"'<>|:*?]+", "${1}" + USER],
		[r"(/(?:home|Users)/)[^/\s\"':]+", "${1}" + USER],
		# Removable drives mounted under the account name (/media/<name>, /run/media/<name>).
		[r"(?<![\w:/.])(/(?:run/)?media/)[^/\s\"':]+", "${1}" + USER],
	]
	for spec: Array in specs:
		var re := RegEx.new()
		if re.compile(spec[0]) == OK:
			_rules.append([re, spec[1]])
		else:
			push_error("RSDiagnostics: bad sanitizer pattern %d" % _rules.size())
	_re_ansi = RegEx.create_from_string("\u001b\\[[0-9;?]*[A-Za-z]")
	_re_long = RegEx.create_from_string(r"(?<![A-Za-z0-9_\-])[A-Za-z0-9_\-]{24,}(?![A-Za-z0-9_\-])")
	_re_digit = RegEx.create_from_string("[0-9]")
	_re_letter = RegEx.create_from_string("[A-Za-z]")
	_re_word = RegEx.create_from_string(_NAME_CHAR + "+")
	_re_word_only = RegEx.create_from_string("^" + _NAME_CHAR + "+$")
	_re_ascii_word = RegEx.create_from_string(_ASCII_WORD_CHAR + "+")
	_re_ascii_word_only = RegEx.create_from_string("^" + _ASCII_WORD_CHAR + "+$")


## `text` sanitized, in this order (each step can't be undone by a later one):
## 1. ANSI codes stripped; 2. every configured value in `secrets` replaced
## verbatim (case-insensitive substrings, longest first) with REDACTED;
## 3. the generic patterns above (secrets, chat lines, home folders, ...);
## 4. every known name in `names` replaced with USER as a whole word only
## (case-insensitive), so a chatter called "home" or "secret" can no longer
## turn "/home/<name>" or "client_secret=..." into something the patterns miss;
## 5. long token-like runs (24+ letters/digits/_/- with both a letter and a
## digit) replaced.
static func sanitize(text: String, secrets: PackedStringArray = [], names: PackedStringArray = []) -> String:
	_compile()
	var t: String = _re_ansi.sub(text, "", true)
	var values: Array[String] = []
	for v: String in secrets:
		var sv: String = v.strip_edges()
		if sv.length() >= MIN_REPLACE_LEN and not values.has(sv):
			values.append(sv)
	values.sort_custom(func(a: String, b: String) -> bool: return a.length() > b.length())
	for v: String in values:
		t = t.replacen(v, REDACTED)
	for rule: Array in _rules:
		t = (rule[0] as RegEx).sub(t, rule[1], true)
	t = replace_names(t, names)
	return _redact_long_tokens(t)


## `text` with every name in `names` (MIN_REPLACE_LEN+ characters) replaced by
## USER where it stands as a whole word, ignoring case. Word boundaries: a name
## made only of ASCII characters is bounded by ASCII letters, digits and "_"
## only, so a non-ASCII neighbour (emoji, curly apostrophe, "…", CJK text) does
## not hide it ("kevin👋", "kevin’s", "kevinさん" -> "<user>👋", ...); a name
## holding a non-ASCII character (a localized display name) is bounded by
## those and by any non-ASCII character. Names made only of word characters
## (all Twitch logins, IDs, localized display names) are looked up word by word
## in a set, so any number of names is cheap: first in runs of ASCII word and
## non-ASCII characters (every name), then in runs of ASCII word characters
## (the pure-ASCII names); the second pass only ever replaces more. A word
## "<id>_<login>" (a users folder file name) counts when either part is known.
## Names with other characters (an OS account such as "first.last") are matched
## with an escaped pattern, bounded on the sides that start or end with a word
## character. The placeholders "<user>", "<redacted>" and "<host>" are never
## touched.
static func replace_names(text: String, names: PackedStringArray) -> String:
	_compile()
	var words: Dictionary = {}
	var ascii_words: Dictionary = {}
	var others: Array[String] = []
	for v: String in names:
		var n: String = v.strip_edges()
		if n.length() < MIN_REPLACE_LEN:
			continue
		if _re_word_only.search(n) != null:
			words[n.to_lower()] = true
			if _re_ascii_word_only.search(n) != null:
				ascii_words[n.to_lower()] = true
		elif not others.has(n):
			others.append(n)
	var t: String = text
	others.sort_custom(func(a: String, b: String) -> bool: return a.length() > b.length())
	for n: String in others:
		var re := RegEx.new()
		if re.compile(_name_pattern(n)) == OK:
			t = re.sub(t, USER, true)
	t = _replace_known_words(t, _re_word, words)
	return _replace_known_words(t, _re_ascii_word, ascii_words)


## `t` with every match of `word_re` that is a known word (see _is_known_word)
## replaced by USER, placeholders left alone.
static func _replace_known_words(t: String, word_re: RegEx, words: Dictionary) -> String:
	if words.is_empty():
		return t
	var parts := PackedStringArray()
	var last: int = 0
	for m: RegExMatch in word_re.search_all(t):
		if _is_known_word(m.get_string(), words) and not _is_placeholder(t, m):
			parts.append(t.substr(last, m.get_start() - last))
			parts.append(USER)
			last = m.get_end()
	parts.append(t.substr(last))
	return "".join(parts)


static func _is_known_word(word: String, words: Dictionary) -> bool:
	var w: String = word.to_lower()
	if words.has(w):
		return true
	var us: int = w.find("_")
	if us > 0 and w.substr(0, us).is_valid_int():
		return words.has(w.substr(0, us)) or words.has(w.substr(us + 1))
	return false


static func _is_placeholder(t: String, m: RegExMatch) -> bool:
	var w: String = m.get_string()
	if w != "user" and w != "redacted" and w != "host":
		return false
	return m.get_start() > 0 and t[m.get_start() - 1] == "<" and m.get_end() < t.length() and t[m.get_end()] == ">"


## A case-insensitive pattern for one name holding a non-word character: every
## ASCII punctuation character escaped, word boundaries only on the sides where
## the name starts or ends with a word character: ASCII word characters for a
## pure-ASCII name (a non-ASCII neighbour is a boundary), ASCII word or any
## non-ASCII character for a name holding a non-ASCII character.
static func _name_pattern(n: String) -> String:
	var body: String = ""
	for c: String in n:
		var code: int = c.unicode_at(0)
		if code < 128 and not ((code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122)):
			body += "\\" + c
		else:
			body += c
	var bound: String = _ASCII_WORD_CHAR if _is_ascii(n) else _NAME_CHAR
	var head: String = "(?<!" + bound + ")" if _re_word_only.search(n[0]) != null else ""
	var tail: String = "(?!" + bound + ")" if _re_word_only.search(n[n.length() - 1]) != null else ""
	return "(?i)" + head + body + tail


static func _is_ascii(s: String) -> bool:
	for c: String in s:
		if c.unicode_at(0) >= 128:
			return false
	return true


static func _redact_long_tokens(text: String) -> String:
	var out: String = ""
	var last: int = 0
	for m: RegExMatch in _re_long.search_all(text):
		var s: String = m.get_string()
		if _re_digit.search(s) != null and _re_letter.search(s) != null:
			out += text.substr(last, m.get_start() - last) + REDACTED
			last = m.get_end()
	return out + text.substr(last)
#endregion
