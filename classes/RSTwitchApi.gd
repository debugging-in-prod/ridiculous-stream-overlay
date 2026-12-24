extends Node
class_name RSTwitchApi

## Everything the overlay does on Twitch goes through nivek: user and stream
## lookups, chat, announcements, shoutouts, raids, the stream title and
## channel-point rewards. nivek holds the Twitch token; the overlay only sends
## its nivek device token.
##
## Contract: nivek `docs/OVERLAY_API.md`.
##   Base URL: the relay URL with wss -> https and /overlay/connect removed
##     (https://peanutbudderbot.com/api), then /overlay/twitch/...
##   Authorization: Bearer <nivek device token>   (same lookup as the relay)
##   Success: 200 + JSON. Failure: {"error", "code", "required_scope"?}.
##   All ids are strings, unknown body fields are refused.
##
## Every call is safe at any time: with no device token, a blank relay URL (which
## also turns the relay off), no connection, or when the streamer still has to
## sign in to nivek again, it logs one line and returns the empty value (null,
## {}, [] or a Result with ok == false). It never raises, and nothing is retried
## on its own: a chat message or raid whose answer got lost may still have
## happened.
##
## Creating this node opens no connection. The token, request bodies and chat
## text are never logged.

## problem_text() changed (config window hint).
signal problem_changed

const RELAY_SUFFIX := "/overlay/connect"
const ROUTE_PREFIX := "/overlay/twitch"

const ROUTE_USER := "/user"
const ROUTE_USER_COLOR := "/user/color"
const ROUTE_STREAMS := "/streams"
const ROUTE_CHAT := "/chat"
const ROUTE_ANNOUNCEMENT := "/announcement"
const ROUTE_SHOUTOUT := "/shoutout"
const ROUTE_RAID := "/raid"
const ROUTE_CHANNEL := "/channel"
const ROUTE_REWARDS := "/rewards"

## nivek asks for at least 30 s: a call can include a Twitch token refresh.
const REQUEST_TIMEOUT_S := 35.0
const MAX_STREAM_IDS := 100
const MAX_TITLE_LENGTH := 140
const ANNOUNCEMENT_COLORS: Array[String] = ["primary", "blue", "green", "orange", "purple"]

# Codes nivek sends.
const CODE_INVALID_DEVICE_TOKEN := "invalid_device_token"
const CODE_REAUTH_REQUIRED := "twitch_reauth_required"
const CODE_MISSING_SCOPE := "missing_twitch_scope"
const CODE_USER_NOT_FOUND := "user_not_found"
const CODE_REWARD_NOT_MANAGEABLE := "reward_not_manageable"
# Codes set here, when there is no usable answer from nivek.
const CODE_NOT_CONFIGURED := "not_configured"
const CODE_BAD_ARGUMENT := "bad_argument"
const CODE_UNREACHABLE := "unreachable"
const CODE_BAD_RESPONSE := "bad_response"

static var _log: RSLog = RSLog.new(&"RSTwitchApi")


## The outcome of one call.
class Result extends RefCounted:
	var ok: bool = false
	## HTTP status, 0 when no request was made or no answer came.
	var status: int = 0
	## nivek's error code or one of the CODE_* above, "" when ok.
	var code: String = ""
	## The Twitch scope to grant, only with missing_twitch_scope.
	var required_scope: String = ""
	## Seconds to wait, -1 when nivek did not say.
	var retry_after: int = -1
	## The JSON body when ok.
	var data: Dictionary = {}


## Tests only: replaces the network. Called with {"method", "url", "headers",
## "body"}; returns {"result", "code", "headers", "body"} (body a String).
var transport_override := Callable()

var _http: RSHttpClient
# Accounts looked up this session, by "id:<id>" and "login:<login>".
var _user_cache: Dictionary[String, RSTwitchUser] = {}
# Route -> the sign-in problem its last call ran into (Result).
var _problems: Dictionary[String, Result] = {}
var _live_lookup_running: bool = false


#region Requests
## True when a device token and a usable relay URL are configured. A blank relay
## URL turns the relay off (RSNivekRelay.is_enabled) and this with it.
func is_configured() -> bool:
	return not _token().is_empty() and not base_url().is_empty()


## "" when the relay URL is blank or no usable address: no call is made then.
func base_url() -> String:
	var relay: RSNivekRelay = RS.nivek_relay
	return base_from_relay_url(relay.relay_url() if is_instance_valid(relay) else "")


## The API base for a relay URL: wss -> https, ws -> http (http/https kept, no
## scheme = https), user info, query and fragment dropped, /overlay/connect
## removed. A relay URL with another path uses /api on the same host. Blank, any
## other scheme or no host: "" (no call is made).
static func base_from_relay_url(relay_url: String) -> String:
	var url: String = relay_url.strip_edges()
	var origin: String = RSDiagnostics.origin_from_relay_url(url)
	if origin.is_empty():
		return ""
	var path: String = url.get_slice("?", 0).get_slice("#", 0).trim_suffix("/")
	if path.ends_with(RELAY_SUFFIX):
		var rest: String = path.trim_suffix(RELAY_SUFFIX).get_slice("://", 1 if path.contains("://") else 0)
		var slash: int = rest.find("/")
		return origin + (rest.substr(slash) if slash >= 0 else "")
	return origin + "/api"


## Sends one call and returns its outcome (never null). `route` starts with
## ROUTE_*; `query` is a list of [key, value] pairs (a key may repeat); `body`
## null sends none.
func call_api(method: HTTPClient.Method, route: String, query: Array = [], body: Variant = null) -> Result:
	var token: String = _token()
	var base: String = base_url()
	if token.is_empty() or base.is_empty():
		var refused := Result.new()
		refused.code = CODE_NOT_CONFIGURED
		_log.w("%s not sent: no nivek device token (config window, Start tab) or no usable relay URL is set" % route)
		return refused
	var url: String = build_url(base, route, query)
	var headers := PackedStringArray([
		"Accept: application/json",
		"User-Agent: RidiculousStream/%s" % str(ProjectSettings.get_setting("application/config/version", "")),
		"Authorization: Bearer %s" % token,
	])
	var body_text: String = ""
	if body != null:
		headers.append("Content-Type: application/json")
		body_text = JSON.stringify(body)
	var answer := RSHttpClient.Response.new()
	if transport_override.is_valid():
		var fake: Dictionary = await transport_override.call({"method": method, "url": url, "headers": headers, "body": body_text})
		answer.result = fake.get("result", HTTPRequest.RESULT_SUCCESS)
		answer.code = fake.get("code", 0)
		answer.headers = fake.get("headers", PackedStringArray())
		answer.body = str(fake.get("body", "")).to_utf8_buffer()
	else:
		if _http == null:
			_http = RSHttpClient.new()
			_http.name = &"http"
			add_child(_http)
		# No redirects: the device token must not reach another address.
		answer = await _http.request(url, method, headers, body_text, false, REQUEST_TIMEOUT_S)
	var out: Result = parse_response(answer)
	# A device token changed meanwhile: this answer says nothing about the new one.
	if token == _token():
		_note_problem(_route_key(method, route), out)
	if not out.ok:
		_log.w("%s failed: %s" % [_route_key(method, route), failure_text(out)])
	return out


static func build_url(base: String, route: String, query: Array = []) -> String:
	var url: String = base + ROUTE_PREFIX + route
	var parts := PackedStringArray()
	for pair: Array in query:
		parts.append("%s=%s" % [str(pair[0]).uri_encode(), str(pair[1]).uri_encode()])
	return url if parts.is_empty() else url + "?" + "&".join(parts)


## An HTTP answer as a Result. Only a 200 with a JSON object is ok.
static func parse_response(answer: RSHttpClient.Response) -> Result:
	var out := Result.new()
	out.status = answer.code
	if answer.result != HTTPRequest.RESULT_SUCCESS:
		out.status = 0
		out.code = CODE_UNREACHABLE
		return out
	var json := JSON.new()
	var parsed: Dictionary = {}
	var is_object: bool = json.parse(answer.body.get_string_from_utf8()) == OK and json.data is Dictionary
	if is_object:
		parsed = json.data
	if answer.code == 200:
		out.ok = is_object
		out.data = parsed
		if not is_object:
			out.code = CODE_BAD_RESPONSE
		return out
	var code: Variant = parsed.get("code")
	out.code = code if code is String and not code.is_empty() else CODE_BAD_RESPONSE
	var scope: Variant = parsed.get("required_scope")
	if scope is String:
		out.required_scope = scope
	var retry: String = RSDiagnostics._header_value(answer.headers, "retry-after")
	if retry.is_valid_int() and int(retry) >= 0:
		out.retry_after = int(retry)
	return out


## One log line about a failed call: what went wrong and what fixes it. Built
## from the codes only, never from nivek's or Twitch's free text.
static func failure_text(r: Result) -> String:
	match r.code:
		CODE_INVALID_DEVICE_TOKEN:
			return "nivek rejected the device token (401). Create a new one at peanutbudderbot.com and paste it in the config window"
		CODE_REAUTH_REQUIRED:
			return "nivek has no working Twitch sign-in (403). The streamer has to sign in with Twitch again at peanutbudderbot.com"
		CODE_MISSING_SCOPE:
			return "the Twitch sign-in lacks a permission%s (403). The streamer has to sign in with Twitch again at peanutbudderbot.com" % (" (%s)" % r.required_scope if not r.required_scope.is_empty() else "")
		CODE_REWARD_NOT_MANAGEABLE:
			return "Twitch only lets the application that created this reward change it (403)"
		CODE_UNREACHABLE:
			return "nivek could not be reached"
		CODE_BAD_RESPONSE:
			return "unexpected answer from nivek (HTTP %d)" % r.status
	var wait: String = ", try again in %d s" % r.retry_after if r.retry_after >= 0 else ""
	return "%s (HTTP %d%s)" % [r.code, r.status, wait]


## What the streamer has to fix, "" when the last calls went through. Short,
## for the config window.
func problem_text() -> String:
	var signed_out: bool = false
	var scopes := PackedStringArray()
	for route: String in _problems:
		var r: Result = _problems[route]
		match r.code:
			CODE_INVALID_DEVICE_TOKEN:
				return "nivek rejected the device token. Create a new one at peanutbudderbot.com."
			CODE_REAUTH_REQUIRED:
				signed_out = true
			CODE_MISSING_SCOPE:
				if not r.required_scope.is_empty() and not scopes.has(r.required_scope):
					scopes.append(r.required_scope)
				signed_out = true
	if not signed_out:
		return ""
	var text := "Sign in with Twitch again at peanutbudderbot.com so chat, raids and lookups work."
	return text if scopes.is_empty() else text + " Missing: %s." % ", ".join(scopes)


## Forgets earlier problems and lookups (the device token changed).
func reset() -> void:
	_user_cache.clear()
	if not _problems.is_empty():
		_problems.clear()
		problem_changed.emit()


# Keeps the sign-in problem of each route's last call. An answer that needed a
# valid device token and Twitch sign-in clears those problems for every route.
func _note_problem(route: String, r: Result) -> void:
	var before: String = problem_text()
	if r.code in [CODE_INVALID_DEVICE_TOKEN, CODE_REAUTH_REQUIRED, CODE_MISSING_SCOPE]:
		_problems[route] = r
	elif r.ok:
		_problems.erase(route)
		for other: String in _problems.keys():
			if _problems[other].code != CODE_MISSING_SCOPE:
				_problems.erase(other)
	if problem_text() != before:
		problem_changed.emit()


static func _route_key(method: HTTPClient.Method, route: String) -> String:
	var verb: String = {HTTPClient.METHOD_GET: "GET", HTTPClient.METHOD_POST: "POST", HTTPClient.METHOD_PUT: "PUT"}.get(method, "?")
	# The reward id is left out: one entry for all rewards.
	return "%s %s" % [verb, ROUTE_REWARDS if route.begins_with(ROUTE_REWARDS) else route]


func _token() -> String:
	return RS.nivek_relay.device_token() if is_instance_valid(RS.nivek_relay) else ""


static func _bad_argument(what: String) -> Result:
	var out := Result.new()
	out.code = CODE_BAD_ARGUMENT
	_log.w("%s; nothing sent" % what)
	return out


## A Twitch id as the string nivek wants: digits only, "" for anything else
## (0, null, junk). A JSON number is accepted.
static func id_text(v: Variant) -> String:
	var text: String = ""
	if v is String or v is StringName:
		text = str(v).strip_edges()
	elif v is int or v is float:
		text = str(int(v))
	if text.is_empty() or text == "0":
		return ""
	for ch: String in text:
		if ch < "0" or ch > "9":
			return ""
	return text
#endregion


#region Lookups
## GET /user by id or, with an empty id, by login. Not cached. The account is in
## Result.data; code user_not_found means Twitch has no such account.
func request_user(user_id: String, login: String = "") -> Result:
	var id: String = id_text(user_id)
	var name_: String = login.strip_edges().trim_prefix("@")
	if id.is_empty() and name_.is_empty():
		return _bad_argument("user lookup without an id or login")
	var out: Result = await call_api(HTTPClient.METHOD_GET, ROUTE_USER, [["id", id]] if not id.is_empty() else [["login", name_]])
	if out.ok:
		var user: RSTwitchUser = RSTwitchUser.from_json(out.data)
		if user.id.is_empty() or user.login.is_empty():
			out.ok = false
			out.code = CODE_BAD_RESPONSE
			return out
		_user_cache["id:" + user.id] = user
		_user_cache["login:" + user.login.to_lower()] = user
	return out


## The account with this id, null when it doesn't exist or the lookup failed.
## Remembered for the session.
func get_user_by_id(user_id: String) -> RSTwitchUser:
	var key: String = "id:" + id_text(user_id)
	if not _user_cache.has(key):
		await request_user(user_id)
	return _user_cache.get(key)


## The account with this login (a leading @ is fine), null when it doesn't exist
## or the lookup failed. Remembered for the session.
func get_user(login: String) -> RSTwitchUser:
	var key: String = "login:" + login.strip_edges().trim_prefix("@").to_lower()
	if not _user_cache.has(key):
		await request_user("", login)
	return _user_cache.get(key)


## The name colour the user picked, Color.TRANSPARENT when there is none or the
## lookup failed.
func get_user_color(user_id: int) -> Color:
	var id: String = id_text(user_id)
	if id.is_empty():
		return Color.TRANSPARENT
	var out: Result = await call_api(HTTPClient.METHOD_GET, ROUTE_USER_COLOR, [["user_id", id]])
	var color: String = str(out.data.get("color", ""))
	return Color(color) if color.is_valid_html_color() else Color.TRANSPARENT


## The live streams among `user_ids` (default: every known streamer), by user
## id. Asked in batches of MAX_STREAM_IDS. {} while another lookup is running.
func get_live_streamers_data(user_ids: Array = []) -> Dictionary[int, RSTwitchStream]:
	var streams: Dictionary[int, RSTwitchStream] = {}
	if _live_lookup_running:
		return streams
	if user_ids.is_empty():
		user_ids = RS.user_mng.get_known_streamers().keys()
	var ids: Array[String] = []
	for user_id: Variant in user_ids:
		var id: String = id_text(user_id)
		if not id.is_empty() and not ids.has(id):
			ids.append(id)
	_live_lookup_running = true
	for start: int in range(0, ids.size(), MAX_STREAM_IDS):
		var query: Array = []
		for id: String in ids.slice(start, start + MAX_STREAM_IDS):
			query.append(["user_id", id])
		var out: Result = await call_api(HTTPClient.METHOD_GET, ROUTE_STREAMS, query)
		if not out.ok:
			break
		for d: Variant in _array(out.data, "streams"):
			if d is Dictionary:
				var stream: RSTwitchStream = RSTwitchStream.from_json(d)
				if not stream.user_id.is_empty():
					streams[int(stream.user_id)] = stream
	_live_lookup_running = false
	return streams


## The channel-point rewards. `only_manageable`: just those update_reward can
## change. Result.ok tells an empty list from a failed call (see rewards_from).
func request_rewards(only_manageable: bool) -> Result:
	return await call_api(HTTPClient.METHOD_GET, ROUTE_REWARDS, [["only_manageable", "true" if only_manageable else "false"]])


static func rewards_from(r: Result) -> Array[RSTwitchReward]:
	var out: Array[RSTwitchReward] = []
	for d: Variant in _array(r.data, "rewards"):
		if d is Dictionary:
			out.append(RSTwitchReward.from_json(d))
	return out


static func _array(d: Dictionary, key: String) -> Array:
	var v: Variant = d.get(key)
	return v if v is Array else []
#endregion


#region Actions
## Posts to the streamer's own chat, or to `broadcaster_id`'s when given. nivek
## cuts long messages and drops a leading "/" or ".".
func chat(message: String, broadcaster_id: String = "") -> Result:
	if message.strip_edges().is_empty():
		return _bad_argument("empty chat message")
	var body: Dictionary = {"message": message}
	if not broadcaster_id.is_empty():
		var id: String = id_text(broadcaster_id)
		if id.is_empty():
			return _bad_argument("chat message for a channel without a valid id")
		body["broadcaster_id"] = id
	return await call_api(HTTPClient.METHOD_POST, ROUTE_CHAT, [], body)


## `color`: one of ANNOUNCEMENT_COLORS.
func announcement(message: String, color: String = "primary") -> Result:
	if message.strip_edges().is_empty():
		return _bad_argument("empty announcement")
	if not ANNOUNCEMENT_COLORS.has(color):
		color = "primary"
	return await call_api(HTTPClient.METHOD_POST, ROUTE_ANNOUNCEMENT, [], {"message": message, "color": color})


## Twitch refuses it while the streamer is offline or on cooldown.
func shoutout(to_broadcaster_id: String) -> Result:
	return await _to_broadcaster(ROUTE_SHOUTOUT, to_broadcaster_id)


func raid(to_broadcaster_id: String) -> Result:
	return await _to_broadcaster(ROUTE_RAID, to_broadcaster_id)


func _to_broadcaster(route: String, to_broadcaster_id: String) -> Result:
	var id: String = id_text(to_broadcaster_id)
	if id.is_empty():
		return _bad_argument("%s without a valid channel id" % route)
	return await call_api(HTTPClient.METHOD_POST, route, [], {"to_broadcaster_id": id})


## Changes the stream title. nivek refuses more than MAX_TITLE_LENGTH
## characters, so a longer one is cut here.
func set_stream_title(title: String) -> Result:
	title = title.strip_edges()
	if title.is_empty():
		return _bad_argument("empty stream title")
	return await call_api(HTTPClient.METHOD_PUT, ROUTE_CHANNEL, [], {"title": title.left(MAX_TITLE_LENGTH).strip_edges()})


## Sets a reward's enabled state and title. Works only for rewards
## request_rewards(true) lists (else code reward_not_manageable).
func update_reward(reward_id: String, is_enabled: bool, title: String) -> Result:
	if reward_id.strip_edges().is_empty():
		return _bad_argument("reward update without an id")
	return await call_api(HTTPClient.METHOD_PUT, "%s/%s" % [ROUTE_REWARDS, reward_id.uri_encode()], [], {"is_enabled": is_enabled, "title": title})
#endregion
