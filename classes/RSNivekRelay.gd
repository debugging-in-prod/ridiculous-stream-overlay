extends Node
class_name RSNivekRelay

## Consumes the nivek overlay relay over a websocket and re-emits its events.
## It is the only source of Twitch events. Cheers, channel-point redemptions,
## follows and other single-viewer purchases go out as RSTwitchEventData
## signals consumers bind to directly; slot machine spins (kind "slots") and
## roulette spins (kind "roulette") as raw payload Dictionaries (slots_spun,
## roulette_spun). Subs, gift batches, resubs and raids (kinds subscribe,
## sub_gift, resub, raid) are RSTwitchEventData too, but consumers bind to
## RSMain's signals of the same names, which drop re-sent, replayed and stale
## ones (RSMain._on_relay_sub_raid). The ready frame's broadcaster_user_id /
## broadcaster_user_login are passed on (broadcaster_identity_received) so
## RSMain can fill a blank saved broadcaster. Chat messages are not relayed;
## chat commands (!b, !nuke, ...) arrive as live-only `command`
## frames, not events (command_received, _handle_command): no seq, no id, never
## replayed, no effect on the cursor. Unknown kinds are logged and skipped. Every event
## advances the cursor, whatever its kind. Relay RSTwitchEventData carries the
## envelope id and seq (relay_event_id, relay_seq) so paid handlers can dedupe
## per purchase (RSCustom.paid_seen: power-ups, extensions, cheers), plus how
## it arrived (relay_replay: replayed backlog or flagged replay/backfill;
## relay_ts / relay_newest_ts: server times) so a live-only effect (Turn
## Stream Off, RSCustom.turn_stream_off_stale_reason), channel-point reward
## effects (RSCustom.redemption_stale_reason) and follow alerts
## (RSCustom.follow_stale_reason) can refuse replayed or stale
## events. Every other consumer ignores those, so replay behaves as before. See
## ~/code/nivek cmd/core-api overlay relay.
##
## Group goals (kinds "goal" and "goal_unlocked") are full-state frames,
## validated here (goal_parse) and emitted as normalised Dictionaries
## (goal_updated / goal_unlocked) for RSGoalBar. Replayed ones are held and only
## the newest state is emitted at "ready" (_flush_replayed_goal). nivek also
## sends one "goal" state frame with seq 0 after ready (the active goal, or one
## unlocked in the last 10 minutes): it is not in the replay log, so it never
## meets the skip rules below, never moves _conn_seq and never moves or writes
## the cursor.
##
## Which seqs are skipped (_handle_event; a missing seq (0) or no cursor yet (0)
## skips nothing beyond the first rule):
##   1. seq at or below the highest seq already seen on THIS connection
##      (_conn_seq): a frame re-sent on one connection. Skipped (events_skipped).
##   2. before "ready" (replay phase), seq at or below the saved cursor: already
##      handled before a crash/reconnect. Skipped (events_skipped).
##   3. after "ready", seq at or below the saved cursor: nivek only replays
##      seq > since and sends "ready" first, so a post-ready event below the
##      cursor can only be a LIVE event from a server whose seq is behind ours
##      (DB restore, dev -> prod switch). It is delivered, the cursor is reset to
##      it (cursor_resets) and a warning is logged; without this every live
##      event up to the old cursor would be dropped, paid ones too.
## Tradeoff of rule 3: a replay frame arriving AFTER ready (nivek doesn't send
## those) would now be delivered; paid events carrying an id are still caught by
## RSCustom's id dedupe.
##
## The cursor file is written atomically (tmp file + rename, see
## write_cursor_file), so a crash mid-write can't truncate it to 0 and replay
## everything.
##
## Why events come through nivek instead of straight from Twitch: durable
## replay, and no Twitch app credentials on the streamer's PC.
## The server keeps a per-broadcaster ordered log; we persist the highest seq we
## have processed and send it as `since` on (re)connect, so a restart or dropped
## socket replays every missed event exactly once instead of losing it.

## A cheer (type "channel.cheer").
signal cheered(data: RSTwitchEventData)

## A channel-point redemption. `data` has the type
## "channel.channel_points_custom_reward_redemption.add"
## (redemption_event_body).
signal channel_points_redeemed(data: RSTwitchEventData)

## A follow. `data` has the type "channel.follow" (follow_event_body). RSCustom
## dedupes and refuses replayed or stale ones.
signal followed(data: RSTwitchEventData)

## Subs, gift batches, resubs and raids. Only RSMain listens and passes each
## event on once (RSMain._on_relay_sub_raid). `data` has the Twitch type
## (channel.subscribe, channel.subscription.gift, channel.subscription.message,
## channel.raid), rebuilt from nivek's flat payload (sub_event_body,
## sub_gift_event_body, resub_event_body, raid_event_body).
signal subscribed(data: RSTwitchEventData)
signal sub_gifted(data: RSTwitchEventData)
signal resubscribed(data: RSTwitchEventData)
signal raided(data: RSTwitchEventData)

## The ready frame named the streamer: `user_id` (digits) and `user_login`
## (lowercase), either "" when nivek left it out, sent junk or couldn't look it
## up. Emitted only when at least one is usable. RSMain fills a blank saved
## broadcaster_id / broadcaster_name from it (RSMain.apply_relay_identity).
signal broadcaster_identity_received(user_id: String, user_login: String)

## Custom Power-up redemptions (paid with Bits).
signal power_up_redeemed(data: RSTwitchEventData)

## Twitch Extension Bits interactions (a Bits-in-Extensions product purchase from
## the panel). nivek-only, like power-ups; consumers dispatch on product_sku.
signal extension_interaction(data: RSTwitchEventData)

## A slot machine spin a chatter made through nivek. nivek decides the outcome
## and settles the bet before it sends the event; the overlay only animates it.
## `data` is the raw payload {spin_id, user_id, user_login, user_name, result,
## symbols, bet, payout, new_balance, unit_name, created_at}. Relay-only.
## `ctx` says how it arrived, for the staleness check: {replay: bool (delivered
## before "ready", i.e. backlog after our cursor), ts: float (unix time of the
## event's server timestamp `ts`, -1.0 if absent), newest_ts: float (newest
## server ts seen on this connection, -1.0 if none)}. Live spins are emitted on
## arrival (newest_ts includes this event); replayed spins are held and emitted
## once the backlog is over (ready, or the socket closing), so their newest_ts
## covers the whole replay.
## Field checks, dedupe by spin_id and the staleness cut-off are done by the
## consumer (RSCustom.on_slots_spun / slots_stale_reason), so the smoke test can
## drive them directly.
signal slots_spun(data: Dictionary, ctx: Dictionary)

## A roulette spin a chatter made through nivek (kind "roulette"). nivek picks
## the pocket and settles the bet first; the overlay only animates it. `data`
## is the raw payload {spin_id, user, bet_type, bet_value, pocket, color,
## result, bet, payout, new_balance, unit_name, created_at}; `ctx` is the same
## {replay, ts, newest_ts} as slots_spun, and replayed spins are held until the
## backlog is over the same way. Field checks, dedupe by spin_id and the 30 s
## cut-off are done by the consumer (RSRoulette.on_roulette_spun).
signal roulette_spun(data: Dictionary, ctx: Dictionary)

## A group goal's full state (kind "goal"): `data` is goal_parse's normalised
## {id: int, title: String, current: int, target: int, status: String,
## effect_key: String}; `meta` is {replay: bool, seq: int (0 for the post-ready
## state frame), id: String (envelope id), ts: float (-1.0 if absent)}. Never a
## delta: draw from the latest frame. Replayed frames are held until the
## backlog is over and only the newest is emitted (replay = true).
signal goal_updated(data: Dictionary, meta: Dictionary)

## The goal frame just before this one unlocked the goal (kind
## "goal_unlocked", same data and meta shape as goal_updated). A cue to play
## the unlock moment once; a replayed one (meta.replay) must not play it.
## Newer nivek adds data.top_contributor {name, bits, anonymous} (only when
## valid; see top_contributor_parse); older nivek never sends it.
signal goal_unlocked(data: Dictionary, meta: Dictionary)

## Every valid "goal" / "goal_unlocked" frame in arrival order (same data and meta
## as above), before goal_updated / goal_unlocked and with replayed ones not held:
## RSGoalStore matches each to the Bits event before it.
signal goal_frame(data: Dictionary, meta: Dictionary)

## The authoritative set of EventSub types nivek has enabled for this
## broadcaster changed (nivek PR #315): a ready frame carrying
## `enabled_subscription_types`, or a live `subscriptions` frame (revocation, webhook
## verification completing, startup reconciliation finishing after we
## connected). `types` is the new set, sorted.
signal enabled_subscription_types_changed(types: PackedStringArray)

## A viewer's chat command (`command` frame). `cmd` is command_parse's
## normalised Dictionary. nivek reads chat, resolves aliases and applies the
## cooldowns; the overlay parses and clamps the arguments and applies its own
## toggles (RSCustom.on_relay_command). Live only: one sent while the overlay
## was not connected never arrives.
signal command_received(cmd: Dictionary)

## How busy chat is right now (`chat_activity` frame). `data` is
## chat_activity_parse's normalised Dictionary. Live state only: nothing is held
## or replayed, and a frame older than the server time already seen is dropped.
signal chat_activity_received(data: Dictionary)

## Emitted whenever the connection state changes (opened, closed, caught up).
## The config window listens so it can show whether the device token works.
signal status_changed

static var _log: RSLog = RSLog.new(&"RSNivekRelay")

# Wire protocol (matches cmd/core-api/endpoints/overlay/connect.go +
# internal/libraries/overlayrelay/const.go).
const _MSG_HELLO := "hello"
const _MSG_READY := "ready"
const _MSG_EVENT := "event"
# Live update of the enabled EventSub types: the complete set (not a delta),
# no seq / id / event, never touches the cursor or replay state.
const _MSG_SUBSCRIPTIONS := "subscriptions"
# A viewer's chat command: live only, no seq / id / event, never touches the
# cursor or replay state.
const _MSG_COMMAND := "command"
# How busy chat is: live only, no seq / id / event, never touches the cursor or
# replay state.
const _MSG_CHAT_ACTIVITY := "chat_activity"
## A chat_activity frame this much older than the newest server time seen on the
## connection is stale and dropped. Server times only, so the PC's clock is
## irrelevant.
const CHAT_ACTIVITY_STALE_S := 15.0

const _KIND_CHEER := "cheer"
const _KIND_REDEMPTION := "redemption"
const _KIND_POWER_UP := "power_up"
const _KIND_EXTENSION := "extension"
const _KIND_FOLLOW := "follow"
const _KIND_SUBSCRIBE := "subscribe"
const _KIND_SUB_GIFT := "sub_gift"
const _KIND_RESUB := "resub"
const _KIND_RAID := "raid"
## Relay kind -> its EventSub type, which is also the RSTwitchEventData type.
const SUB_RAID_SUBSCRIPTIONS := {
	"subscribe": "channel.subscribe",
	"sub_gift": "channel.subscription.gift",
	"resub": "channel.subscription.message",
	"raid": "channel.raid",
}
## Relay kind -> the signal it is emitted on (same name on RSMain).
const SUB_RAID_SIGNALS := {
	"subscribe": &"subscribed",
	"sub_gift": &"sub_gifted",
	"resub": &"resubscribed",
	"raid": &"raided",
}
## The EventSub types the overlay shows something for. nivek confirming them is
## only logged (_log_missing_types); events are shown whenever they arrive.
const EXPECTED_SUBSCRIPTIONS: Array[String] = [
	"channel.cheer", "channel.channel_points_custom_reward_redemption.add", "channel.follow",
	"channel.subscribe", "channel.subscription.gift", "channel.subscription.message", "channel.raid",
]
const _KIND_SLOTS := "slots"
const _KIND_ROULETTE := "roulette"
const _KIND_GOAL := "goal"
const _KIND_GOAL_UNLOCKED := "goal_unlocked"
## Goal statuses nivek sends (goal_parse rejects anything else).
const GOAL_STATUSES: Array[String] = ["active", "unlocked", "cancelled"]

# Persisted delivery cursor: the highest per-user seq we have handled. Kept in a
# tiny standalone file rather than settings.tres so a per-cheer write never races
# the app's own settings saves.
const _CURSOR_PATH := "user://nivek_relay_cursor.txt"
# Written first, then renamed over _CURSOR_PATH (write_cursor_file). Its content
# ends with "\n" once complete, so _load_cursor can trust a leftover one.
const _CURSOR_TMP_PATH := "user://nivek_relay_cursor.txt.tmp"

var _ws: RSWebSocket
var _last_seq: int = 0
var _ready_seen: bool = false
# Highest seq seen on the current connection (0 at open). Rule 1 in the class
# doc. Reset with _ready_seen in _reset_connection_state.
var _conn_seq: int = 0
# Unix time of the newest server `ts` seen on the current connection (events,
# or the ready frame if it carries one); -1.0 until one arrives. Reset on every
# (re)connect. Lets the slots check judge a replayed spin by server time.
var _newest_ts: float = -1.0
# Slots spins replayed before "ready": [{data: Dictionary, ts: float}]. Held
# until the backlog is over (ready, or the socket closing first) so each one is
# judged against the newest ts of the WHOLE replay, not just the events before
# it. Their seq is already in the cursor; only the animation waits.
var _replayed_slots: Array[Dictionary] = []
# Roulette spins replayed before "ready", held like _replayed_slots.
var _replayed_roulette: Array[Dictionary] = []
# Goal frames replayed before "ready": only the newest state ({data, meta}, see
# _hold_replayed_goal) and the newest goal_unlocked are kept; emitted together
# by _flush_replayed_goal when the backlog is over. {} when none.
var _replayed_goal: Dictionary = {}
var _replayed_goal_unlocked: Dictionary = {}
# EventSub types nivek has enabled for this broadcaster, as last told on the
# current connection (`enabled_subscription_types` in the ready frame or a live
# `subscriptions` frame; a set: type -> true). Each update replaces the whole
# set. Empty until nivek sends one (it omits the field while it doesn't know
# yet; an older nivek never sends it) and after the socket closes or restarts
# (_reset_connection_state, _on_closed).
var _enabled_subscription_types: Dictionary = {}
# True once nivek sent an enabled_subscription_types set on the current connection
# (possibly empty). Cleared with _enabled_subscription_types.
var _enabled_subscription_types_known: bool = false
## `subscriptions` frames applied, and ones dropped because enabled_subscription_types
## was missing or not an array (read by the smoke test).
var subscriptions_updates: int = 0
var subscriptions_invalid: int = 0
## `command` frames dropped because command_parse rejected them (read by the
## smoke test).
var commands_invalid: int = 0
## `chat_activity` frames dropped because chat_activity_parse rejected them, and
## ones dropped as stale (read by the smoke test).
var chat_activity_invalid: int = 0
var chat_activity_stale: int = 0
# Newest server ts of a chat_activity frame on this connection, -1.0 = none.
# Separate from _newest_ts, which judges replayed events.
var _chat_activity_ts: float = -1.0
## Goal frames dropped because the payload failed goal_parse (read by the
## smoke test). The cursor still advances past them.
var goal_frames_invalid: int = 0
## follow frames dropped because the payload was unusable (follow_event_body
## returned {}; read by the smoke test). The cursor still advances past them.
var follow_invalid: int = 0
## subscribe / sub_gift / resub / raid frames dropped because the payload was
## unusable (the *_event_body builders returned {}; read by the smoke test).
## The cursor still advances past them.
var sub_raid_invalid: int = 0
## The streamer named by the latest ready frame ("" when not sent or unusable;
## kept across reconnects until a ready frame names one again).
var broadcaster_user_id: String = ""
var broadcaster_user_login: String = ""
## Event frames dropped as already handled (rules 1 and 2 in the class doc). See
## _handle_event; read by the smoke test.
var events_skipped: int = 0
## Live events that arrived below the saved cursor after "ready" (rule 3): the
## cursor was reset to them and they were delivered.
var cursor_resets: int = 0


## True when the relay is configured (address and device token). Without it no
## event reaches the overlay.
func is_enabled() -> bool:
	return not _url().is_empty() and not _token().is_empty()


## True once start() was called. RSMain calls it when the overlay starts
## ("Save & Start Overlay"), never at launch, so the backlog nivek stored while
## the app was closed or the config window was open is replayed (seq > cursor)
## only once the overlay is live.
var started: bool = false


func start() -> void:
	started = true
	if not is_enabled():
		_log.i("nivek relay disabled (relay url or device token not set): no events or chat commands will arrive. Set the device token in the config window")
		return

	_last_seq = _load_cursor()

	_ws = RSWebSocket.new()
	_ws.name = &"NivekWebsocket"
	_ws.connection_url = _url()
	add_child(_ws)
	_ws.connection_established.connect(_on_open)
	_ws.connection_closed.connect(_on_closed)
	_ws.message_received.connect(_on_message)
	_ws.open_connection()

	_log.i("nivek relay starting -> %s (resuming from seq %d)" % [_url(), _last_seq])


## Tears the socket down and starts again, picking up whatever _token() now
## resolves to. Called after the device token is changed at runtime so the user
## does not have to restart the overlay.
func restart() -> void:
	if _ws != null:
		# Drop auto_reconnect first, or close() just schedules another attempt
		# with the old token. remove_child() frees the name for the new socket.
		_ws.auto_reconnect = false
		_ws.close()
		remove_child(_ws)
		_ws.queue_free()
		_ws = null
	_flush_replayed_slots()
	_flush_replayed_roulette()
	_flush_replayed_goal()
	_reset_connection_state()
	status_changed.emit()
	start()


## True once the server has replayed up to our cursor and said "ready".
func is_ready() -> bool:
	return _ready_seen


## The EventSub types nivek last confirmed on this connection (ready frame or
## `subscriptions` frame; sorted; empty before one arrives, after a close, or
## when the set is empty).
func enabled_subscription_types() -> PackedStringArray:
	var out := PackedStringArray(_enabled_subscription_types.keys())
	out.sort()
	return out


## True when nivek currently delivers events of EventSub type `type`:
## configured, caught up ("ready") on an open connection, and `type` is in its
## latest enabled_subscription_types. Informational only.
func handles_subscription(type: String) -> bool:
	return _ready_seen and is_enabled() and _enabled_subscription_types.has(type)


## The ready frame's broadcaster_user_id and broadcaster_user_login as
## {"id": String, "login": String}. The id is kept only when it is all digits
## (a JSON number is accepted too); the login must be a string and is
## stripped, lowercased and kept only when it is a valid Twitch login
## (letters, digits, underscore, 1-25).
## Missing, null or junk reads "". Static for the smoke test.
static func parse_broadcaster_identity(frame: Dictionary) -> Dictionary:
	var id := _payload_str(frame, "broadcaster_user_id").strip_edges()
	if not (id.is_valid_int() and not id.begins_with("-") and not id.begins_with("+")):
		id = ""
	var login_v: Variant = frame.get("broadcaster_user_login")
	var login := (login_v as String).strip_edges().to_lower() if login_v is String else ""
	if not _is_twitch_login(login):
		login = ""
	return {"id": id, "login": login}


static func _is_twitch_login(login: String) -> bool:
	if login.is_empty() or login.length() > 25:
		return false
	for ch: String in login:
		if not ((ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") or ch == "_"):
			return false
	return true


## A ready or `subscriptions` frame's `enabled_subscription_types` as a set (type ->
## true). Absent, null or not an array (nivek omits it while it doesn't know
## yet; an older nivek, e.g. dbbad0e, never sends it) reads empty; non-string
## or blank entries are left out. Static for the smoke test.
static func parse_enabled_subscription_types(frame: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	var v: Variant = frame.get("enabled_subscription_types")
	if typeof(v) != TYPE_ARRAY:
		return out
	for item: Variant in v:
		if typeof(item) != TYPE_STRING:
			continue
		var t := (item as String).strip_edges()
		if not t.is_empty():
			out[t] = true
	return out


## Which of the three sources in _token() is actually supplying the token.
## The settings field is the LOWEST priority, so the config window has to be able
## to tell the user when an env var or nivek_relay.env is overriding what they
## typed -- otherwise the field looks broken.
func token_source() -> String:
	if not OS.get_environment("NIVEK_DEVICE_TOKEN").strip_edges().is_empty():
		return "env"
	if not _env_loaded:
		_env_cache = _parse_env_file(_ENV_FILE)
		_env_loaded = true
	if not str(_env_cache.get("NIVEK_DEVICE_TOKEN", "")).strip_edges().is_empty():
		return "file"
	if not RS.settings.nivek_device_token.strip_edges().is_empty():
		return "settings"
	return "unset"


# Secrets resolution, most secure first:
#   1. OS environment variable (never touches disk in the project)
#   2. a gitignored `.env` file next to the project (see nivek_relay.env.example)
#   3. the settings resource field (saved under the app data dir, not the repo)
# This keeps the device token out of any tracked file.
const _ENV_FILE := "res://nivek_relay.env"
var _env_cache: Dictionary
var _env_loaded: bool = false


func _url() -> String:
	var v := _from_env("NIVEK_RELAY_URL")
	if not v.is_empty():
		return v
	return RS.settings.nivek_relay_url.strip_edges()


func _token() -> String:
	var v := _from_env("NIVEK_DEVICE_TOKEN")
	if not v.is_empty():
		return v
	return RS.settings.nivek_device_token.strip_edges()


## The device token _token() resolves to. For RSDiagnostics' Authorization
## and RSTwitchApi's Authorization headers only; never log it.
func device_token() -> String:
	return _token()


## The relay URL _url() resolves to (RSDiagnostics and RSTwitchApi derive their
## addresses from it).
func relay_url() -> String:
	return _url()


## `key` from the OS environment, else from nivek_relay.env ("" if neither).
func env_value(key: String) -> String:
	return _from_env(key)


func _from_env(key: String) -> String:
	var v := OS.get_environment(key).strip_edges()
	if not v.is_empty():
		return v
	if not _env_loaded:
		_env_cache = _parse_env_file(_ENV_FILE)
		_env_loaded = true
	return str(_env_cache.get(key, "")).strip_edges()


func _parse_env_file(path: String) -> Dictionary:
	var out: Dictionary = {}
	if not FileAccess.file_exists(path):
		return out
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_log.w("could not open %s: %s" % [path, error_string(FileAccess.get_open_error())])
		return out
	while not f.eof_reached():
		var line := f.get_line().strip_edges()
		if line.is_empty() or line.begins_with("#"):
			continue
		var eq := line.find("=")
		if eq <= 0:
			continue
		var k := line.substr(0, eq).strip_edges()
		var val := line.substr(eq + 1).strip_edges()
		# Strip a single pair of surrounding quotes if present.
		if val.length() >= 2 and ((val.begins_with("\"") and val.ends_with("\"")) or (val.begins_with("'") and val.ends_with("'"))):
			val = val.substr(1, val.length() - 2)
		out[k] = val
	f.close()
	return out


func _on_open() -> void:
	# The token authenticates in the first frame (not a header): the server keeps
	# it out of proxy/request logs. `since` asks for everything after our cursor.
	_reset_connection_state()
	var hello := {
		"type": _MSG_HELLO,
		"token": _token(),
		"since": _last_seq,
	}
	var err := _ws.send_text(JSON.stringify(hello))
	if err != OK:
		_log.e("failed to send hello: %s" % error_string(err))
	else:
		_log.d("sent hello (since=%d)" % _last_seq)
	status_changed.emit()


# One line at ready and on each `subscriptions` update: the event types nivek
# has not enabled for this streamer, whose alerts can't show (type names only).
func _log_missing_types(field_sent: bool) -> void:
	if not field_sent:
		_log.i("nivek relay: no enabled_subscription_types yet (nivek doesn't know them yet, or is older)")
		return
	var missing := PackedStringArray()
	for type: String in EXPECTED_SUBSCRIPTIONS:
		if not _enabled_subscription_types.has(type):
			missing.append(type)
	if missing.is_empty():
		_log.i("nivek relay: every event type the overlay uses is enabled")
	else:
		_log.w("nivek relay: not enabled, so these events won't arrive: %s. The streamer may have to sign in with Twitch again at peanutbudderbot.com" % ", ".join(missing))


## Per-connection state, cleared when a connection opens (and on restart): not
## ready yet, no server ts seen, no seq seen. The smoke test calls this to
## simulate a reconnect offline (_on_open needs a socket).
func _reset_connection_state() -> void:
	_ready_seen = false
	_newest_ts = -1.0
	_chat_activity_ts = -1.0
	_conn_seq = 0
	_enabled_subscription_types.clear()
	_enabled_subscription_types_known = false


func _on_closed() -> void:
	# RSWebSocket reconnects on its own with backoff; _on_open re-sends hello
	# from the (advanced) cursor, so this is informational.
	_log.i("nivek relay connection closed; will reconnect")
	_enabled_subscription_types.clear()
	_enabled_subscription_types_known = false
	# Closed mid-replay: their seqs are already in the cursor, so judge the held
	# spins now with what this connection saw rather than lose them silently.
	_flush_replayed_slots()
	_flush_replayed_roulette()
	_flush_replayed_goal()
	status_changed.emit()


func _on_message(bytes: PackedByteArray) -> void:
	var text := bytes.get_string_from_utf8()
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		_log.w("dropping non-object frame: %s" % text)
		return

	var frame: Dictionary = parsed
	match str(frame.get("type", "")):
		_MSG_READY:
			_ready_seen = true
			_newest_ts = maxf(_newest_ts, frame_ts(frame))
			# Field omitted (nivek doesn't know yet, or an older nivek): keep
			# whatever a `subscriptions` frame already set on this connection
			# (empty otherwise); a later `subscriptions` frame fills it in.
			if frame.has("enabled_subscription_types"):
				_set_enabled_subscription_types(parse_enabled_subscription_types(frame))
			_handle_ready_identity(frame)
			_log.i("nivek relay caught up (ready) at seq %d" % _last_seq)
			_log_missing_types(_enabled_subscription_types_known)
			_flush_replayed_slots()
			_flush_replayed_roulette()
			_flush_replayed_goal()
			status_changed.emit()
		_MSG_EVENT:
			_handle_event(frame.get("event", {}))
		_MSG_SUBSCRIPTIONS:
			_handle_subscriptions(frame)
		_MSG_COMMAND:
			_handle_command(frame)
		_MSG_CHAT_ACTIVITY:
			_handle_chat_activity(frame)
		_:
			# pong or anything else: nothing to do (WebSocketPeer auto-pongs pings).
			pass


# The streamer named by a ready frame (newer nivek): stored and passed on to
# RSMain, which fills only a blank saved broadcaster. Missing or unusable
# fields (older nivek, or nivek's lookup failed) change nothing and never
# touch the connection. Logs the login only, never the id.
func _handle_ready_identity(frame: Dictionary) -> void:
	var who := parse_broadcaster_identity(frame)
	var id: String = who["id"]
	var login: String = who["login"]
	if id.is_empty() and login.is_empty():
		if frame.has("broadcaster_user_id") or frame.has("broadcaster_user_login"):
			_log.w("nivek relay: ready frame names no usable broadcaster, ignored")
		return
	broadcaster_user_id = id
	broadcaster_user_login = login
	_log.i("nivek relay: ready names broadcaster %s" % (login if not login.is_empty() else "(no login)"))
	broadcaster_identity_received.emit(id, login)


# A live `subscriptions` frame: nivek's complete, authoritative set of enabled
# EventSub types for this broadcaster (not a delta). Replaces the stored set.
# Deliberately touches nothing else: no seq, cursor, _conn_seq, _newest_ts,
# ready state or held replay (the frame has no seq / id / event). Accepted
# before ready too.
# A frame without an array enabled_subscription_types is ignored (set kept).
func _handle_subscriptions(frame: Dictionary) -> void:
	if typeof(frame.get("enabled_subscription_types")) != TYPE_ARRAY:
		subscriptions_invalid += 1
		_log.w("nivek relay: subscriptions frame without an enabled_subscription_types array, ignored")
		return
	subscriptions_updates += 1
	_set_enabled_subscription_types(parse_enabled_subscription_types(frame))
	_log_missing_types(true)


# A live `command` frame. Deliberately touches nothing but the counter and the
# signal: no seq, cursor, _conn_seq, _newest_ts, ready state, held replay, ack or
# id dedupe (the frame has none of those; nivek delivers it at most once).
func _handle_command(frame: Dictionary) -> void:
	var cmd := command_parse(frame)
	if cmd.is_empty():
		commands_invalid += 1
		_log.w("nivek relay: malformed command frame, ignored")
		return
	command_received.emit(cmd)


## A `command` frame as {command: String, args: PackedStringArray, user_id,
## user_login, user_name, user_color: String, is_mod, is_broadcaster: bool,
## ts: String}, or {} when malformed: `command` missing or blank, or any field
## of the wrong type. Other missing fields read "" / false / no args. Whether
## the command is known is up to the consumer. Static for the smoke test.
static func command_parse(frame: Dictionary) -> Dictionary:
	var out := {"args": PackedStringArray()}
	for key: String in ["command", "user_id", "user_login", "user_name", "user_color", "ts"]:
		var v: Variant = frame.get(key, "")
		if typeof(v) != TYPE_STRING:
			return {}
		out[key] = v
	if (out["command"] as String).strip_edges().is_empty():
		return {}
	for key: String in ["is_mod", "is_broadcaster"]:
		var v: Variant = frame.get(key, false)
		if typeof(v) != TYPE_BOOL:
			return {}
		out[key] = v
	var args_v: Variant = frame.get("args", [])
	if typeof(args_v) != TYPE_ARRAY:
		return {}
	var args := PackedStringArray()
	for arg: Variant in args_v:
		if typeof(arg) != TYPE_STRING:
			return {}
		args.append(arg)
	out["args"] = args
	return out


# A live `chat_activity` frame. Like _handle_command it touches no seq, cursor,
# _newest_ts, ready state or held replay.
func _handle_chat_activity(frame: Dictionary) -> void:
	var data := chat_activity_parse(frame)
	if data.is_empty():
		chat_activity_invalid += 1
		_log.w("nivek relay: malformed chat_activity frame, ignored")
		return
	var ts := frame_ts(frame)
	if ts > 0.0:
		if maxf(_newest_ts, _chat_activity_ts) - ts > CHAT_ACTIVITY_STALE_S:
			chat_activity_stale += 1
			_log.i("nivek relay: stale chat_activity frame, ignored")
			return
		_chat_activity_ts = maxf(_chat_activity_ts, ts)
	chat_activity_received.emit(data)


## A `chat_activity` frame as {level: float (0..1), msgs_per_min: float (-1.0
## when missing), target: float, triggered, cooldown, live: bool, ts: String},
## or {} when malformed: a field of the wrong type, a negative or non-finite
## number, or neither level nor msgs_per_min on a live frame. Other missing
## fields read 0 / false / live true / "". Unknown fields are ignored. Static for
## the smoke test.
static func chat_activity_parse(frame: Dictionary) -> Dictionary:
	var out := {"level": 0.0, "msgs_per_min": -1.0, "target": 0.0}
	for key: String in ["level", "msgs_per_min", "target"]:
		if not frame.has(key):
			continue
		var v: Variant = frame[key]
		if typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT:
			return {}
		var n := float(v)
		if not is_finite(n) or n < 0.0:
			return {}
		out[key] = n
	out["level"] = minf(out["level"], 1.0)
	for key: String in ["triggered", "cooldown", "live"]:
		var v: Variant = frame.get(key, key == "live")
		if typeof(v) != TYPE_BOOL:
			return {}
		out[key] = v
	if out["live"] and not frame.has("level") and not frame.has("msgs_per_min"):
		return {}
	var ts: Variant = frame.get("ts", "")
	if typeof(ts) != TYPE_STRING:
		return {}
	out["ts"] = ts
	return out


# Stores a new authoritative set (ready frame or `subscriptions` frame) and
# emits enabled_subscription_types_changed when it differs from the previous one or
# is the first set on this connection.
func _set_enabled_subscription_types(types: Dictionary) -> void:
	var changed: bool = not _enabled_subscription_types_known or types.size() != _enabled_subscription_types.size()
	if not changed:
		for t: String in types:
			if not _enabled_subscription_types.has(t):
				changed = true
				break
	_enabled_subscription_types = types
	_enabled_subscription_types_known = true
	if changed:
		enabled_subscription_types_changed.emit(enabled_subscription_types())


func _handle_event(event: Variant) -> void:
	if typeof(event) != TYPE_DICTIONARY:
		return
	var ev: Dictionary = event
	var seq := int(ev.get("seq", 0))
	var kind := str(ev.get("kind", ""))
	# Skip rules 1-3 from the class doc. A missing seq (0) skips nothing; no
	# cursor yet (0) only leaves rule 1.
	# seq 0 (or below) = not in the replay log, e.g. nivek's post-ready goal
	# state frame "goal_state:<goalId>:<current>". Guard: it must never be
	# skipped by rules 1-3 (they compare log positions it doesn't have), never
	# set _conn_seq (a later seq-0 frame would then look re-sent), and never
	# reset the cursor (rule 3). All of that lives inside this `seq > 0` block.
	if seq > 0:
		if seq <= _conn_seq:
			# 1. Re-sent on this connection.
			events_skipped += 1
			_log.i("nivek relay: event seq %d (%s) is at or below seq %d already seen on this connection, skipped" % [seq, kind, _conn_seq])
			return
		if _last_seq > 0 and seq <= _last_seq:
			if not _ready_seen:
				# 2. Replay at or below the cursor: handled before the reconnect.
				_conn_seq = seq
				events_skipped += 1
				_log.i("nivek relay: event seq %d (%s) is at or below the cursor %d, skipped" % [seq, kind, _last_seq])
				return
			# 3. Live event below the cursor: the server is behind us. Deliver it
			# and move the cursor back so the advance below persists seq.
			cursor_resets += 1
			_log.w("nivek relay: live event seq %d is below the saved cursor %d; the server's seq is behind (DB restore or a different nivek?). Resetting the cursor to %d and delivering." % [seq, _last_seq, seq])
			_last_seq = seq - 1
		_conn_seq = seq
	# Envelope id (nivek's TwitchMessageId): the EventSub message id for power_up
	# and cheer, the Bits transaction id for extension. "" when missing.
	var id_v: Variant = ev.get("id")
	var event_id := "" if id_v == null else str(id_v).strip_edges()
	var payload: Variant = ev.get("data", {})
	# Backlog replayed after our cursor arrives before "ready"; live events after.
	var replay := not _ready_seen
	var ts := frame_ts(ev)
	_newest_ts = maxf(_newest_ts, ts)
	# For live-only effects (Turn Stream Off): replayed, or flagged by nivek
	# as a replay/backfill on the envelope or the payload. Set on the
	# RSTwitchEventData (relay_replay) only; nothing else here changes.
	var paid_ctx := {"replay": replay or flagged_replay(ev) or flagged_replay(payload), "ts": ts, "newest_ts": _newest_ts}

	match kind:
		_KIND_CHEER:
			# nivek's cheer payload {user_id,user_login,user_name,is_anonymous,
			# bits,message} lines up field-for-field with what the existing parser
			# reads for "channel.cheer".
			if typeof(payload) == TYPE_DICTIONARY:
				cheered.emit(_with_relay_ids(RSTwitchEventData.create_from_event_body("channel.cheer", payload), event_id, seq, paid_ctx))
		_KIND_REDEMPTION:
			# nivek's flat RedemptionPayload {user_id, user_login, user_name,
			# reward_id, reward_title, reward_cost, user_input, status} is
			# rebuilt into the Twitch body shape the parser reads.
			if typeof(payload) == TYPE_DICTIONARY:
				var body := redemption_event_body(payload, ev.get("ts"))
				channel_points_redeemed.emit(_with_relay_ids(RSTwitchEventData.create_from_event_body("channel.channel_points_custom_reward_redemption.add", body), event_id, seq, paid_ctx))
			else:
				_log.w("nivek relay: redemption event without an object payload (seq %d), ignored" % seq)
		_KIND_POWER_UP:
			# nivek's flat PowerUpPayload {power_up_id, power_up_title, bits,
			# user_*} maps onto RSTwitchEventData via the matching parser case.
			if typeof(payload) == TYPE_DICTIONARY:
				power_up_redeemed.emit(_with_relay_ids(RSTwitchEventData.create_from_event_body("channel.custom_power_up_redemption.add", payload), event_id, seq, paid_ctx))
		_KIND_EXTENSION:
			# nivek's flat ExtensionPayload {product_sku, bits, user_*} maps onto
			# RSTwitchEventData via the "extension.bits" parser case.
			if typeof(payload) == TYPE_DICTIONARY:
				extension_interaction.emit(_with_relay_ids(RSTwitchEventData.create_from_event_body("extension.bits", payload), event_id, seq, paid_ctx))
		_KIND_FOLLOW:
			# nivek's flat FollowPayload rebuilt into the Twitch body shape the
			# parser reads. Dedupe and the replayed / stale skip happen
			# in RSCustom.on_followed, like redemptions. Only usernames are
			# logged, never ids.
			var body := follow_event_body(payload)
			if body.is_empty():
				follow_invalid += 1
				_log.w("nivek relay: follow event (seq %d) with a missing or unusable payload, ignored" % seq)
			else:
				var data := _with_relay_ids(RSTwitchEventData.create_from_event_body("channel.follow", body), event_id, seq, paid_ctx)
				_log.i("nivek relay: follow (%s, seq %d) user=%s" % ["replayed" if data.relay_replay else "live", seq, data.username])
				followed.emit(data)
		_KIND_SUBSCRIBE, _KIND_SUB_GIFT, _KIND_RESUB, _KIND_RAID:
			# Rebuilt into the Twitch body shape the parser reads. Envelope-id
			# dedupe and the replayed / stale rule are applied in
			# RSMain._on_relay_sub_raid. Only
			# usernames are logged, never ids.
			var body := sub_raid_event_body(kind, payload)
			if body.is_empty():
				sub_raid_invalid += 1
				_log.w("nivek relay: %s event (seq %d) with a missing or unusable payload, ignored" % [kind, seq])
			else:
				var data := _with_relay_ids(RSTwitchEventData.create_from_event_body(SUB_RAID_SUBSCRIPTIONS[kind], body), event_id, seq, paid_ctx)
				var who := data.from_broadcaster_username if kind == _KIND_RAID else data.username
				_log.i("nivek relay: %s (%s, seq %d) user=%s" % [kind, "replayed" if data.relay_replay else "live", seq, who])
				emit_signal(SUB_RAID_SIGNALS[kind], data)
		_KIND_SLOTS:
			# Passed on as-is with how it arrived (see slots_spun):
			# RSCustom.on_slots_spun validates the fields, drops duplicates
			# (spin_id) and stale spins. A live spin goes out now; a replayed one
			# is held until the backlog is over (_flush_replayed_slots). Either
			# way the cursor below advances, so a dropped spin is never replayed.
			if typeof(payload) != TYPE_DICTIONARY:
				_log.w("nivek relay: slots event without an object payload (seq %d), ignored" % seq)
			elif replay:
				_replayed_slots.append({"data": payload, "ts": ts})
			else:
				slots_spun.emit(payload, {"replay": false, "ts": ts, "newest_ts": _newest_ts})
		_KIND_ROULETTE:
			# Same as slots: passed on as-is (RSRoulette.on_roulette_spun checks
			# the fields, dedupes by spin_id and drops stale spins); a replayed
			# spin is held until the backlog is over. The cursor advances either way.
			if typeof(payload) != TYPE_DICTIONARY:
				_log.w("nivek relay: roulette event without an object payload (seq %d), ignored" % seq)
			elif replay:
				_replayed_roulette.append({"data": payload, "ts": ts})
			else:
				roulette_spun.emit(payload, {"replay": false, "ts": ts, "newest_ts": _newest_ts})
		_KIND_GOAL, _KIND_GOAL_UNLOCKED:
			# Full state, never a delta (see goal_updated). No envelope-id dedupe
			# here or in RSCustom.paid_seen: ids are "goal:<id>:<current>",
			# "goal_unlocked:<id>" and, for the seq-0 state frame,
			# "goal_state:<id>:<current>", and RSGoalBar judges frames by goal id
			# and current instead. Invalid payloads are dropped with a warning;
			# the cursor below still advances past them (seq 0: it doesn't).
			var goal := goal_parse(payload)
			if goal.is_empty():
				goal_frames_invalid += 1
				_log.w("nivek relay: %s event (seq %d) with a missing or invalid payload (%s), ignored" % [kind, seq, str(payload).left(200)])
			else:
				var meta := {"replay": replay, "seq": seq, "id": event_id, "ts": ts}
				goal_frame.emit(goal, meta)
				if replay:
					_hold_replayed_goal(kind, goal, meta)
				elif kind == _KIND_GOAL:
					goal_updated.emit(goal, meta)
				else:
					goal_unlocked.emit(goal, meta)
		_:
			# Includes the old durable "command" event kind (chat commands are
			# `command` frames now, _handle_command): logged and dropped, but the
			# cursor below still advances.
			_log.w("nivek relay: unknown event kind '%s' (seq %d)" % [kind, seq])

	# Advance the cursor for EVERY event we consume -- including unknown kinds,
	# malformed payloads, and slots spins that are invalid, duplicate,
	# stale or hidden -- so a reconnect never replays them. Persist after handling
	# so a crash mid-emit re-delivers rather than skips. Paid events and
	# channel-point redemptions carrying an id are not run twice by that
	# re-delivery: RSCustom saves their id to the paid ledger (RSPaidLedger)
	# before the effect runs and skips it as a duplicate after the restart (a
	# redemption re-delivered in the backlog is skipped as replayed anyway).
	# Follow alerts work the same way (RSCustom.follow_seen).
	# Guard: a seq-0 frame (goal state) never moves or writes the cursor.
	if seq > 0 and seq > _last_seq:
		_last_seq = seq
		_persist_cursor()


## `ctx` (optional): {replay: bool, ts: float, newest_ts: float}, copied onto
## relay_replay / relay_ts / relay_newest_ts.
static func _with_relay_ids(data: RSTwitchEventData, event_id: String, seq: int, ctx: Dictionary = {}) -> RSTwitchEventData:
	data.relay_event_id = event_id
	data.relay_seq = seq
	data.relay_replay = ctx.get("replay", false) == true
	data.relay_ts = float(ctx.get("ts", -1.0))
	data.relay_newest_ts = float(ctx.get("newest_ts", -1.0))
	return data


## nivek's flat FollowPayload (user_id, user_login, user_name, followed_at)
## rebuilt as the Twitch EventSub body RSTwitchEventData.create_from_event_body
## reads for "channel.follow", or {} when unusable: not an object, or no
## viewer name at all (user_login and user_name both empty). Otherwise every
## field is optional: a missing, null or wrongly typed string reads "".
## user_id is left out unless it is a whole number, as on a Twitch body
## without one (user_id stays 0). Static so the smoke test can check it
## directly.
static func follow_event_body(payload: Variant) -> Dictionary:
	if typeof(payload) != TYPE_DICTIONARY:
		return {}
	var p: Dictionary = payload
	var login := _payload_str(p, "user_login")
	var display := _payload_str(p, "user_name")
	if login.strip_edges().is_empty() and display.strip_edges().is_empty():
		return {}
	var body := {"user_login": login, "user_name": display, "followed_at": _payload_str(p, "followed_at")}
	var user_id := _payload_str(p, "user_id")
	if user_id.is_valid_int():
		body["user_id"] = user_id
	return body


## The Twitch EventSub body for relay kind `kind` (subscribe, sub_gift, resub,
## raid) built from nivek's flat payload, or {} when unusable. Static for the
## smoke test.
static func sub_raid_event_body(kind: String, payload: Variant) -> Dictionary:
	match kind:
		_KIND_SUBSCRIBE: return sub_event_body(payload)
		_KIND_SUB_GIFT: return sub_gift_event_body(payload)
		_KIND_RESUB: return resub_event_body(payload)
		_KIND_RAID: return raid_event_body(payload)
	return {}


# user_login / user_name (and user_id when it is a whole number) from a flat
# payload, or {} when neither name is usable.
static func _user_fields(p: Dictionary) -> Dictionary:
	var login := _payload_str(p, "user_login")
	var display := _payload_str(p, "user_name")
	if login.strip_edges().is_empty() and display.strip_edges().is_empty():
		return {}
	var out := {"user_login": login, "user_name": display}
	var user_id := _payload_str(p, "user_id")
	if user_id.is_valid_int():
		out["user_id"] = user_id
	return out


# Tier as Twitch's string ("1000" / "2000" / "3000"); a number is accepted.
# Missing or junk: "0" (the parser reads tier 0; the alert shows Tier 1).
static func _tier_str(p: Dictionary) -> String:
	return str(maxi(_payload_int(p, "tier"), 0))


## nivek's subscribe payload (user_id, user_login, user_name, tier, is_gift) as
## the "channel.subscribe" body, or {} when not an object or no viewer name.
## is_gift reads true only for true / "true".
static func sub_event_body(payload: Variant) -> Dictionary:
	if typeof(payload) != TYPE_DICTIONARY:
		return {}
	var p: Dictionary = payload
	var body := _user_fields(p)
	if body.is_empty():
		return {}
	body["tier"] = _tier_str(p)
	body["is_gift"] = _payload_bool(p, "is_gift")
	return body


## nivek's sub_gift payload (user_*, is_anonymous, tier, total,
## cumulative_total) as the "channel.subscription.gift" body, or {} when not
## an object, or a named gift without a gifter name (an anonymous gift needs
## none).
static func sub_gift_event_body(payload: Variant) -> Dictionary:
	if typeof(payload) != TYPE_DICTIONARY:
		return {}
	var p: Dictionary = payload
	var anon := _payload_bool(p, "is_anonymous")
	var body := _user_fields(p)
	if body.is_empty():
		if not anon:
			return {}
		body = {"user_login": "", "user_name": ""}
	body["is_anonymous"] = anon
	body["tier"] = _tier_str(p)
	body["total"] = _payload_int(p, "total")
	body["cumulative_total"] = _payload_int(p, "cumulative_total")
	return body


## nivek's resub payload (user_*, tier, message, cumulative_months,
## streak_months, duration_months) as the "channel.subscription.message" body
## (message as Twitch's {text}), or {} when not an object or no viewer name.
static func resub_event_body(payload: Variant) -> Dictionary:
	if typeof(payload) != TYPE_DICTIONARY:
		return {}
	var p: Dictionary = payload
	var body := _user_fields(p)
	if body.is_empty():
		return {}
	var msg: Variant = p.get("message")
	if msg is Dictionary:
		msg = (msg as Dictionary).get("text")
	body["message"] = {"text": msg if msg is String else ""}
	body["tier"] = _tier_str(p)
	body["cumulative_months"] = _payload_int(p, "cumulative_months")
	body["streak_months"] = _payload_int(p, "streak_months")
	body["duration_months"] = _payload_int(p, "duration_months")
	return body


## nivek's raid payload (from_broadcaster_user_id, from_broadcaster_user_login,
## from_broadcaster_user_name, viewers) as the "channel.raid" body, or {} when
## not an object or no raider name. from_broadcaster_user_id is "0" unless a
## whole number (the parser needs the key).
static func raid_event_body(payload: Variant) -> Dictionary:
	if typeof(payload) != TYPE_DICTIONARY:
		return {}
	var p: Dictionary = payload
	var login := _payload_str(p, "from_broadcaster_user_login")
	var display := _payload_str(p, "from_broadcaster_user_name")
	if login.strip_edges().is_empty() and display.strip_edges().is_empty():
		return {}
	var raider_id := _payload_str(p, "from_broadcaster_user_id")
	return {
		"from_broadcaster_user_id": raider_id if raider_id.is_valid_int() else "0",
		"from_broadcaster_user_login": login,
		"from_broadcaster_user_name": display,
		"viewers": maxi(_payload_int(p, "viewers"), 0),
	}


# payload[key] as a bool: true or "true" (any case), else false.
static func _payload_bool(payload: Dictionary, key: String) -> bool:
	var v: Variant = payload.get(key)
	if v is bool:
		return v
	return v is String and (v as String).strip_edges().to_lower() == "true"


## nivek's flat redemption payload (overlayrelay.RedemptionPayload: user_id,
## user_login, user_name, reward_id, reward_title, reward_cost, user_input,
## status) rebuilt as the Twitch EventSub body for
## RSTwitchEventData.create_from_event_body for
## "channel.channel_points_custom_reward_redemption.add" (reward fields nested
## under "reward"). Every field is optional: a missing, null or wrongly typed
## string reads "", reward_cost reads 0 unless it is a number (or an integer
## string). user_id is left out when empty, as on a Twitch body without one
## (user_id stays 0). The relay has no reward prompt (""); `ts` (the envelope's
## server time) stands in for Twitch's redeemed_at when it is an RFC 3339
## string. Static so the smoke test can check it directly.
static func redemption_event_body(payload: Dictionary, ts: Variant = null) -> Dictionary:
	var body := {
		"user_login": _payload_str(payload, "user_login"),
		"user_name": _payload_str(payload, "user_name"),
		"user_input": _payload_str(payload, "user_input"),
		"status": _payload_str(payload, "status"),
		"reward": {
			"id": _payload_str(payload, "reward_id"),
			"title": _payload_str(payload, "reward_title"),
			"cost": _payload_int(payload, "reward_cost"),
			"prompt": "",
		},
	}
	var user_id := _payload_str(payload, "user_id")
	if user_id.is_valid_int():
		body["user_id"] = user_id
	if ts is String and not (ts as String).strip_edges().is_empty():
		body["redeemed_at"] = (ts as String).strip_edges()
	return body


# payload[key] as a String: a String as is, a whole number as its digits
# (JSON numbers arrive as floats), anything else (missing, null, object) "".
static func _payload_str(payload: Dictionary, key: String) -> String:
	var v: Variant = payload.get(key)
	if v is String:
		return v
	if v is int:
		return str(v)
	if v is float and is_finite(v) and float(v) == floorf(v):
		return str(int(v))
	return ""


# payload[key] as an int: a number (truncated) or an integer string, else 0.
static func _payload_int(payload: Dictionary, key: String) -> int:
	var v: Variant = payload.get(key)
	if v is int:
		return v
	if v is float and is_finite(v):
		return int(v)
	if v is String and (v as String).strip_edges().is_valid_int():
		return int((v as String).strip_edges())
	return 0


## True when nivek marked an envelope or payload as replayed / backfilled
## (any of REPLAY_FLAGS set to true, "true" or 1). Not a Dictionary: false.
const REPLAY_FLAGS: Array[String] = ["replay", "replayed", "is_replay", "backfill", "is_backfill"]
static func flagged_replay(d: Variant) -> bool:
	if typeof(d) != TYPE_DICTIONARY:
		return false
	var dict: Dictionary = d
	for k: String in REPLAY_FLAGS:
		var v: Variant = dict.get(k)
		if v == null:
			continue
		if (v is bool and v) or (v is String and (v as String).strip_edges().to_lower() == "true") \
				or ((v is int or v is float) and float(v) == 1.0):
			return true
	return false


## Emits the slots spins held during a replay, in order, as replay events judged
## against the newest ts of the whole backlog (and of the ready frame, if it
## has one). RSCustom's queue of one then shows the latest fresh one, if any.
func _flush_replayed_slots() -> void:
	if _replayed_slots.is_empty():
		return
	var held := _replayed_slots
	_replayed_slots = []
	for entry: Dictionary in held:
		var data: Dictionary = entry["data"]
		slots_spun.emit(data, {"replay": true, "ts": entry["ts"], "newest_ts": _newest_ts})


## Emits the roulette spins held during a replay, like _flush_replayed_slots.
func _flush_replayed_roulette() -> void:
	if _replayed_roulette.is_empty():
		return
	var held := _replayed_roulette
	_replayed_roulette = []
	for entry: Dictionary in held:
		var data: Dictionary = entry["data"]
		roulette_spun.emit(data, {"replay": true, "ts": entry["ts"], "newest_ts": _newest_ts})


## A goal payload normalised to {id: int, title: String, current: int,
## target: int, status: String, effect_key: String} plus, only when nivek sent a
## valid one, top_contributor (top_contributor_parse), or {} when unusable: not
## an object, id / current / target not numbers (a string "12" is refused),
## title not a string, status not in GOAL_STATUSES, or target <= 0. A negative
## current is clamped to 0; a missing or non-string effect_key reads "". The
## title is passed on raw (RSGoalBar cleans it for display).
static func goal_parse(payload: Variant) -> Dictionary:
	if typeof(payload) != TYPE_DICTIONARY:
		return {}
	var d: Dictionary = payload
	var id_v: Variant = d.get("id")
	var cur_v: Variant = d.get("current")
	var tgt_v: Variant = d.get("target")
	var title_v: Variant = d.get("title")
	var status_v: Variant = d.get("status")
	if not (_is_number(id_v) and _is_number(cur_v) and _is_number(tgt_v)):
		return {}
	if typeof(title_v) != TYPE_STRING or typeof(status_v) != TYPE_STRING:
		return {}
	var status: String = status_v
	if not GOAL_STATUSES.has(status):
		return {}
	var target := int(tgt_v)
	if target <= 0:
		return {}
	var key_v: Variant = d.get("effect_key")
	var goal := {
		"id": int(id_v),
		"title": str(title_v),
		"current": maxi(int(cur_v), 0),
		"target": target,
		"status": status,
		"effect_key": str(key_v) if typeof(key_v) == TYPE_STRING else "",
	}
	# Optional (newer nivek, goal_unlocked frames only). Added only when valid,
	# so frames without it (or with a malformed one) parse exactly as before.
	var top := top_contributor_parse(d.get("top_contributor"))
	if not top.is_empty():
		goal["top_contributor"] = top
	return goal


## nivek's optional goal_unlocked "top_contributor" normalised to {name: String,
## bits: int, anonymous: bool}, or {} when absent or malformed: not an object,
## name not a string, bits not a number or negative, anonymous present but not
## a bool. A missing anonymous reads false; name may be "" (unknown login). The
## name is passed on raw (RSThanks cleans it for display).
static func top_contributor_parse(v: Variant) -> Dictionary:
	if typeof(v) != TYPE_DICTIONARY:
		return {}
	var t: Dictionary = v
	var name_v: Variant = t.get("name")
	var bits_v: Variant = t.get("bits")
	var anon_v: Variant = t.get("anonymous", false)
	if typeof(name_v) != TYPE_STRING or not _is_number(bits_v) or typeof(anon_v) != TYPE_BOOL:
		return {}
	if int(bits_v) < 0:
		return {}
	return {"name": str(name_v), "bits": int(bits_v), "anonymous": bool(anon_v)}


static func _is_number(v: Variant) -> bool:
	return typeof(v) == TYPE_INT or typeof(v) == TYPE_FLOAT


# Keeps only the newest replayed goal state: for the same goal id the higher
# (or equal, later) current wins, otherwise the higher (or equal, later) seq.
# A replayed goal_unlocked is also a state candidate (same data) and is kept
# so the flush can tell RSGoalBar the goal is already done.
func _hold_replayed_goal(kind: String, goal: Dictionary, meta: Dictionary) -> void:
	var cand := {"data": goal, "meta": meta}
	var newer := _replayed_goal.is_empty()
	if not newer:
		var held_data: Dictionary = _replayed_goal["data"]
		var held_meta: Dictionary = _replayed_goal["meta"]
		if int(goal["id"]) == int(held_data["id"]):
			newer = int(goal["current"]) >= int(held_data["current"])
		else:
			newer = int(meta["seq"]) >= int(held_meta["seq"])
	if newer:
		_replayed_goal = cand
	if kind == _KIND_GOAL_UNLOCKED:
		_replayed_goal_unlocked = cand


## Emits the newest goal state held during a replay (goal_updated, replay =
## true), then the held goal_unlocked if it is for that same goal (replay =
## true: RSGoalBar marks it done without the unlock moment). Called at ready,
## when the socket closes, and on restart.
func _flush_replayed_goal() -> void:
	if _replayed_goal.is_empty() and _replayed_goal_unlocked.is_empty():
		return
	var held := _replayed_goal
	var held_unlock := _replayed_goal_unlocked
	_replayed_goal = {}
	_replayed_goal_unlocked = {}
	if held.is_empty():
		return
	var data: Dictionary = held["data"]
	goal_updated.emit(data, held["meta"])
	if not held_unlock.is_empty():
		var unlock_data: Dictionary = held_unlock["data"]
		if int(unlock_data["id"]) == int(data["id"]):
			goal_unlocked.emit(unlock_data, held_unlock["meta"])


## Unix time of a frame's or event's server timestamp `ts`: an RFC 3339 string
## (parsed like slots created_at) or a number of seconds, or milliseconds, since
## the epoch. -1.0 when absent or unusable.
static func frame_ts(d: Dictionary) -> float:
	var v: Variant = d.get("ts")
	if v is String:
		var text: String = v
		return RSCustom.slots_parse_time(text)
	if v is int or v is float:
		var n := float(v)
		if n > 1.0e11: # milliseconds (1e11 s is the year 5138)
			n /= 1000.0
		return n if n > 0.0 else -1.0
	return -1.0


func _load_cursor() -> int:
	var seq := read_cursor_file(_CURSOR_PATH, _CURSOR_TMP_PATH)
	# A leftover tmp (crash between write and rename, or a failed rename): fold
	# the chosen value back into the real file, which also consumes the tmp.
	if FileAccess.file_exists(_CURSOR_TMP_PATH):
		_log.i("nivek relay: leftover cursor tmp file found, cursor resumes at %d" % seq)
		write_cursor_file(_CURSOR_PATH, _CURSOR_TMP_PATH, seq)
	return seq


func _persist_cursor() -> void:
	write_cursor_file(_CURSOR_PATH, _CURSOR_TMP_PATH, _last_seq)


## The cursor stored in `path`, falling back to `tmp_path` (see
## write_cursor_file). The main file counts when it holds an int >= 0 (with or
## without a trailing newline: older builds wrote none). The tmp file counts only
## when complete: it ends with "\n" and holds an int >= 0; a tmp without the
## newline is an interrupted write and is ignored. Both valid: the main one,
## unless the tmp is larger (written, then the rename never happened). Neither:
## 0. Static and path-driven so the smoke test can use temp paths.
static func read_cursor_file(path: String, tmp_path: String) -> int:
	var main_text := _read_text(path)
	var main_ok := _cursor_text_valid(main_text.strip_edges())
	var tmp_text := _read_text(tmp_path)
	var tmp_ok := tmp_text.ends_with("\n") and _cursor_text_valid(tmp_text.strip_edges())
	var main_seq: int = int(main_text.strip_edges()) if main_ok else 0
	var tmp_seq: int = int(tmp_text.strip_edges()) if tmp_ok else 0
	if main_ok and tmp_ok:
		return maxi(main_seq, tmp_seq)
	if main_ok:
		return main_seq
	if tmp_ok:
		_log.w("nivek relay: cursor file %s is missing or invalid, using %s (seq %d)" % [path, tmp_path, tmp_seq])
		return tmp_seq
	return 0


## Writes `seq` + "\n" to `tmp_path`, then renames it over `path`, so `path`
## always holds a complete number. Same Windows handling as
## RSLoader.save_settings: a rename onto an existing file can fail there, so
## only then remove the old file and rename again (a crash in between leaves just
## the complete tmp, which read_cursor_file falls back to). On failure the tmp is
## kept for the same reason.
static func write_cursor_file(path: String, tmp_path: String, seq: int) -> Error:
	var f := FileAccess.open(tmp_path, FileAccess.WRITE)
	if f == null:
		var open_err := FileAccess.get_open_error()
		_log.w("could not write cursor file %s: %s" % [tmp_path, error_string(open_err)])
		return open_err
	f.store_string(str(seq) + "\n")
	f.close()
	var src := ProjectSettings.globalize_path(tmp_path)
	var dst := ProjectSettings.globalize_path(path)
	var result := DirAccess.rename_absolute(src, dst)
	if result != OK and FileAccess.file_exists(path):
		DirAccess.remove_absolute(dst)
		result = DirAccess.rename_absolute(src, dst)
	if result != OK:
		_log.w("could not move cursor file %s to %s: %s" % [tmp_path, path, error_string(result)])
	return result


# Whole file as text, "" when missing or unreadable.
static func _read_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_log.w("could not open cursor file %s: %s" % [path, error_string(FileAccess.get_open_error())])
		return ""
	var text := f.get_as_text()
	f.close()
	return text


static func _cursor_text_valid(s: String) -> bool:
	return s.is_valid_int() and int(s) >= 0
