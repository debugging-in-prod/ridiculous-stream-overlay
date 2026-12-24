@tool
extends Node
class_name RSTwitcher

static var _log: TwitchLogger = TwitchLogger.new(&"RSTwitcher")

var is_ready := false
var is_connected_to_twitch := false
## True once start() was called (the user pressed "Save & Start Overlay";
## RSMain._start_sources). Nothing here opens a connection before that.
var started := false
## True after authorize() signed in (config window "Connect with Twitch" before
## the overlay starts). start() then connects even without auto_connect.
var is_authorized := false

@onready var service: TwitchService = %TwitchService
@onready var api: TwitchAPI = %TwitchAPI
@onready var auth: TwitchAuth = %TwitchAuth
@onready var irc: TwitchIRC = %TwitchIRC
@onready var eventsub: TwitchEventsub = %TwitchEventsub
@onready var media_loader: TwitchMediaLoader = %TwitchMediaLoader
@onready var twitch_chat: TwitchChat = %TwitchChat


# irc
signal received_chat_message(message: TwitchChatMessage)
signal first_session_message(message: TwitchChatMessage)
var first_session_message_list: Array[int] = []

# api
signal channel_points_redeemed(RSTwitchEventData)
signal followed(RSTwitchEventData)
signal raided(RSTwitchEventData)
signal subscribed(RSTwitchEventData)
## Gift batches and resubs: routed by RSMain with the relay's copies
## (RSMain.sub_raid_source) but shown as no alert, as before.
signal sub_gifted(RSTwitchEventData)
signal resubscribed(RSTwitchEventData)
signal cheered(RSTwitchEventData)

signal connected_to_twitch
## A sign-in (authorize) or connect (connect_to_twitch) failed. `reason` is a
## short text for the config window, never a token or secret (also kept in
## last_connect_error).
signal connect_failed(reason: String)
## Why the last sign-in or connect failed ("" after a success).
var last_connect_error: String = ""

## Test seams (tests/smoke_all.gd, tests/config_capture.gd); never set in the app.
## authorize_hook, when valid, replaces auth.authorize() in authorize(): called
## with no arguments, returns the sign-in result (bool), no network.
var authorize_hook: Callable
## saved_sign_in_hook, when valid, replaces the saved-token check in
## has_saved_sign_in() (returns bool), so no auth.conf is read or written.
var saved_sign_in_hook: Callable
## current_user_hook, when valid, replaces the Twitch API lookup of the
## signed-in account in fetch_signed_in_user(): called with no arguments,
## returns {"id": String, "login": String} ({} = the lookup failed), no network.
## With authorize_hook set and this one not, no lookup is made at all (a stubbed
## sign-in never reaches the real API; ensure_broadcaster_id is skipped).
var current_user_hook: Callable
## How often forget_saved_sign_in() ran (tests).
var sign_ins_forgotten := 0
## How often ensure_broadcaster_id() filled a blank broadcaster_id (tests).
var broadcaster_ids_resolved := 0

## How long fetch_signed_in_user() waits for the Get Users lookup before it
## gives up with {} (the sign-in then fails with "signed in, but could not read
## your Twitch account"). A stalled request (a 403 the add-on retries, a hang)
## would otherwise keep the config window's connect button busy until restart.
const SIGNED_IN_USER_TIMEOUT_S := 15.0
## The timeout fetch_signed_in_user() uses (tests set a short one; <= 0 = none).
var signed_in_user_timeout_s: float = SIGNED_IN_USER_TIMEOUT_S
## How often a signed-in user lookup timed out (tests).
var signed_in_user_timeouts := 0

## A saved client ID change made while the overlay runs: the old application's
## sign-in is kept live (EventSub and chat keep using it) and cleared at the
## next sign-in/connect ("Reconnect with Twitcher"), or at the next launch
## (SIGN_IN_RESET_MARKER). See defer_sign_in_reset().
var sign_in_reset_pending := false
## Written while a sign-in reset is pending so a restart clears the old
## application's saved sign-in too (_ready). Holds no value, only a fixed line.
## Written / removed only by sync_sign_in_reset_marker(), which RSMain calls
## after settings.tres was saved OK, so the marker always matches the client ID
## on disk (a failed save leaves both as they were).
const SIGN_IN_RESET_MARKER := "user://twitch_sign_in_reset.pending"
## Where the marker is written (SIGN_IN_RESET_MARKER; tests point it at a path
## that can't be written, sign_in_reset_marker_retry).
var sign_in_reset_marker_path: String = SIGN_IN_RESET_MARKER
## The last sync_sign_in_reset_marker() could not bring the marker in line with
## the saved settings (writing it failed, or removing a cancelled one failed).
## The pending / cancelled state is kept, so the next good save retries, and
## RSMain.save_settings() stays dirty so a close request or quit retries too.
## The config window's connect button tooltip says so (refresh_twitch_button).
var sign_in_reset_marker_failed := false
## How often writing or removing the marker failed (tests).
var sign_in_reset_marker_failures := 0
## A pending reset was cancelled (the ID changed back) and the marker may still
## be on disk: sync_sign_in_reset_marker() removes it after the next good save.
var _sign_in_reset_cancelled := false


func _ready() -> void:
	if Engine.is_editor_hint():
		return
	# A client ID change mid-stream in the previous run: clear the old sign-in
	# now, before anything can use it (nothing connects at launch).
	if FileAccess.file_exists(sign_in_reset_marker_path):
		apply_pending_sign_in_reset()


## Starts EventSub and chat. Called once, by RSMain when the overlay starts
## (never at launch): until then nothing receives Twitch events.
func start():
	started = true
	#---------------
	_log.i("Starting...")
	var skip: String = start_skip_reason(RS.settings, RS.settings.auto_connect or is_authorized)
	if not skip.is_empty():
		# Relay-only (only a device token) lands here: a warning, no error, and
		# nothing connects or reconnects.
		_log.w("Twitch not started: %s" % skip)
		return
	#---------------
	#irc.received_privmsg.connect(_on_irc_received_privmsg)
	twitch_chat.message_received.connect(_on_chat_message_received)
	eventsub.event.connect(on_event)
	received_chat_message.connect(check_first_msg)
	first_session_message.connect(check_user_twitch_color)
	is_ready = true
	if RS.settings.auto_connect or is_authorized:
		await get_tree().create_timer(2.0).timeout
		await connect_to_twitch()


## Why start() leaves Twitch off ("" = it starts). Pure, no network:
## - no Twitch application (client ID / secret): relay-only, nothing to sign in
##   with (a fresh install with only a peanutbudder device token);
## - no broadcaster_id and no connect coming (`will_connect` false: neither
##   auto_connect nor a sign-in this session): nothing would fill it. With a
##   connect coming, connect_to_twitch() reads it from the sign-in first.
## Never names a credential.
static func start_skip_reason(s: RSSettings, will_connect: bool) -> String:
	if s == null or not s.is_twitch_app_setup():
		return "no Twitch application in settings (relay-only)"
	if s.broadcaster_id.is_empty() and not will_connect:
		return "no broadcaster yet; sign in with \"Connect with Twitcher\" before Start"
	return ""


## Sign-in only (OAuth), no EventSub or chat: what the config window's
## "Connect with Twitch" does before the overlay is started. connect_to_twitch()
## (service.setup) runs the same authorize first, then opens EventSub and
## subscribes to chat; start() does that once the overlay starts.
func authorize() -> bool:
	apply_pending_sign_in_reset()
	apply_credentials()
	apply_chat_identity()
	apply_broadcaster_id(RS.settings.broadcaster_id)
	_log.i("Signing in (no EventSub/chat until the overlay starts)...")
	if authorize_hook.is_valid():
		var hooked: Variant = await authorize_hook.call()
		is_authorized = bool(hooked)
	else:
		is_authorized = await auth.authorize()
	if not is_authorized:
		_fail_connect(sign_in_failure_reason())
		return false
	_log.i("Signed in to Twitch")
	# Zero hand-editing: a blank broadcaster_id is read from this sign-in.
	if RS.settings.broadcaster_id.is_empty() and can_look_up_signed_in_user():
		if not await ensure_broadcaster_id():
			_fail_connect("signed in, but could not read your Twitch account")
			return false
	last_connect_error = ""
	return true


## False only for a stubbed sign-in (authorize_hook) with no current_user_hook:
## tests that stub the sign-in never reach the real Twitch API.
func can_look_up_signed_in_user() -> bool:
	return current_user_hook.is_valid() or not authorize_hook.is_valid()


## Fills a blank RS.settings.broadcaster_id (and broadcaster_name, if that is
## blank too) from the signed-in account, saves the settings and points chat and
## EventSub at it. A saved broadcaster_id is never replaced (returns true at
## once). Call after a successful sign-in. Returns whether a broadcaster_id is
## set afterwards. Logs the login only, never a token or credential.
func ensure_broadcaster_id() -> bool:
	var s: RSSettings = RS.settings
	if not s.broadcaster_id.is_empty():
		return true
	var who: Dictionary = await fetch_signed_in_user()
	var id: String = str(who.get("id", "")).strip_edges()
	if id.is_empty() or not id.is_valid_int():
		_log.w("Could not read the signed-in Twitch account; broadcaster_id stays blank")
		return false
	s.broadcaster_id = id
	if s.broadcaster_name.strip_edges().is_empty():
		s.broadcaster_name = str(who.get("login", "")).strip_edges()
	broadcaster_ids_resolved += 1
	RS.save_settings()
	_log.i("Broadcaster set from the Twitch sign-in: %s" % s.broadcaster_name)
	apply_chat_identity()
	apply_broadcaster_id(id)
	return true


## The signed-in account as {"id", "login"} ({} when it can't be read). Uses
## the Twitch API (Get Users with no filter = the token's own user) unless
## current_user_hook is set; makes no request for a stubbed sign-in.
## Gives up after signed_in_user_timeout_s with {}; a response that arrives
## after that is dropped (nothing is filled or saved, no signal fires).
func fetch_signed_in_user() -> Dictionary:
	var lookup: Callable
	if current_user_hook.is_valid():
		lookup = current_user_hook
	elif authorize_hook.is_valid() or api == null:
		return {}
	else:
		lookup = _lookup_signed_in_user_api
	var race := _LookupRace.new()
	_run_lookup(lookup, race) # not awaited: it settles the race when it returns
	if not race.settled and signed_in_user_timeout_s > 0.0:
		var tree: SceneTree = get_tree() if is_inside_tree() else (Engine.get_main_loop() as SceneTree)
		if tree != null:
			tree.create_timer(signed_in_user_timeout_s).timeout.connect(_on_lookup_timeout.bind(race))
	if not race.settled:
		await race.finished
	return race.result


## One fetch_signed_in_user() call: settled once, by the lookup or the timeout,
## whichever comes first; the other one is ignored.
class _LookupRace extends RefCounted:
	signal finished
	var settled := false
	var result: Dictionary = {}

	func settle(value: Dictionary) -> void:
		if settled:
			return
		settled = true
		result = value
		finished.emit()


func _run_lookup(lookup: Callable, race: _LookupRace) -> void:
	var hooked: Variant = await lookup.call()
	race.settle(hooked if hooked is Dictionary else {})


func _on_lookup_timeout(race: _LookupRace) -> void:
	if race.settled:
		return
	signed_in_user_timeouts += 1
	_log.w("Reading the signed-in Twitch account timed out after %.1f s" % signed_in_user_timeout_s)
	race.settle({})


## Get Users with no filter = the token's own user.
func _lookup_signed_in_user_api() -> Dictionary:
	var res: TwitchGetUsers.Response = await api.get_users(null)
	if res == null or res.data.is_empty():
		return {}
	var user: TwitchUser = res.data[0]
	if user == null:
		return {}
	return {"id": user.id, "login": user.login}


## Drops the saved Twitch sign-in (the token section in user://auth.conf and
## the token in memory), so the next sign-in starts fresh. RSWinConfig calls it
## when the saved client ID changes before Start: a token belongs to the
## application that issued it and can't be refreshed or used with another one.
## While the overlay runs RSWinConfig defers it instead (defer_sign_in_reset), so
## the live EventSub/chat session keeps its token until the next reconnect or
## restart. Never reads or logs a token value.
func forget_saved_sign_in() -> void:
	sign_ins_forgotten += 1
	is_authorized = false
	var token: OAuthToken = auth.token if auth != null else null
	if token == null:
		return
	if cache_has_sign_in(token._cache_path, token._identifier):
		token.remove_tokens()
	token.invalidate()
	_log.i("Cleared the saved Twitch sign-in (the Twitch application changed)")


## RSWinConfig calls this instead of forget_saved_sign_in() + apply_credentials()
## when the saved client ID changes while the overlay runs: EventSub and chat
## keep running on the current sign-in (its token stays in memory and in
## user://auth.conf, the in-memory application is not swapped, so a token
## refresh still uses the application that issued it). The reset is applied at
## the next sign-in/connect (authorize / connect_to_twitch, i.e. "Reconnect with
## Twitcher") or at the next launch (SIGN_IN_RESET_MARKER, read in _ready).
## Changing the ID back to the live application's cancels it. Returns whether
## a reset is pending afterwards. Compares IDs only; never logs one.
## Memory only: the marker file follows at the next successful RS.save_settings()
## (sync_sign_in_reset_marker), never before, so a failed save can't leave a
## marker that would wipe the sign-in at the next launch while settings.tres
## still holds the old client ID.
func defer_sign_in_reset() -> bool:
	var setting: OAuthSetting = auth.oauth_setting if auth != null else null
	var live_id: String = setting.client_id if setting != null else ""
	if RS.settings.client_id == live_id:
		if sign_in_reset_pending:
			_log.i("Twitch application changed back; the pending sign-in reset is cancelled")
			_sign_in_reset_cancelled = true
		sign_in_reset_pending = false
		return false
	if not sign_in_reset_pending:
		_log.i("Twitch application changed while the overlay runs; the current sign-in stays until the next reconnect or restart")
	sign_in_reset_pending = true
	_sign_in_reset_cancelled = false
	return true


## Brings SIGN_IN_RESET_MARKER in line with the settings just saved. Called by
## RSMain.save_settings() only after settings.tres was written OK: a pending
## reset writes the marker, a cancelled one removes it. Otherwise (nothing
## pending, nothing cancelled) it leaves the file alone, so a marker a previous
## run left is still applied by _ready. Holds no value, only a fixed line.
## Returns false when the marker could not be written or removed (#76 low): the
## pending / cancelled state is kept (never cleared on a failure), so the next
## call, after the next good save, retries; sign_in_reset_marker_failed is set
## until a call succeeds. The warning is logged once per failure streak.
func sync_sign_in_reset_marker() -> bool:
	var path: String = sign_in_reset_marker_path
	if sign_in_reset_pending:
		if not FileAccess.file_exists(path):
			var f := FileAccess.open(path, FileAccess.WRITE)
			if f == null:
				_marker_sync_failed("write", FileAccess.get_open_error())
				return false
			f.store_line("Twitch client ID changed while the overlay ran; sign in again.")
			var write_err: Error = f.get_error()
			f.close()
			if write_err != OK or not FileAccess.file_exists(path):
				_marker_sync_failed("write", write_err)
				return false
	elif _sign_in_reset_cancelled:
		if not _remove_sign_in_reset_marker():
			_marker_sync_failed("remove", ERR_CANT_OPEN)
			return false
		_sign_in_reset_cancelled = false
	if sign_in_reset_marker_failed:
		_log.i("Sign-in reset marker is up to date again")
	sign_in_reset_marker_failed = false
	return true


func _marker_sync_failed(action: String, err: int) -> void:
	sign_in_reset_marker_failures += 1
	if not sign_in_reset_marker_failed:
		_log.w("Could not %s the sign-in reset marker (error %d); it is retried at the next settings save. \"Reconnect with Twitcher\" applies the change now." % [action, err])
	sign_in_reset_marker_failed = true


## Applies a deferred sign-in reset (defer_sign_in_reset, or the marker a
## previous run left): forgets the saved sign-in and removes the marker. The
## caller applies the new credentials (authorize / connect_to_twitch do so right
## after). Returns whether a reset ran.
func apply_pending_sign_in_reset() -> bool:
	if not sign_in_reset_pending and not FileAccess.file_exists(sign_in_reset_marker_path):
		return false
	sign_in_reset_pending = false
	_sign_in_reset_cancelled = false
	forget_saved_sign_in()
	_remove_sign_in_reset_marker()
	sign_in_reset_marker_failed = false
	return true


## Removes the marker. Returns true when it is gone afterwards.
func _remove_sign_in_reset_marker() -> bool:
	var path: String = sign_in_reset_marker_path
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	return not FileAccess.file_exists(path)


## The redirect URL the sign-in actually uses (rs_main.tscn's OAuthSetting,
## RSSettings.TWITCH_REDIRECT_URL_DEFAULT), for the config window.
func oauth_redirect_url() -> String:
	var setting: OAuthSetting = auth.oauth_setting if auth != null else null
	if setting != null and not setting.redirect_url.is_empty():
		return setting.redirect_url
	return RSSettings.TWITCH_REDIRECT_URL_DEFAULT


## Short reason for a failed sign-in, for the config window. The add-on's
## auth.authorize() only returns false, so this names the one cause we can see
## from here (no Twitch application in the settings) or says it didn't finish.
func sign_in_failure_reason() -> String:
	if RS.settings.client_id.is_empty():
		return "no Twitch client ID in settings"
	return "sign-in was not completed"


func _fail_connect(reason: String) -> void:
	last_connect_error = reason
	_log.e("Twitch sign-in/connect failed: %s" % reason)
	connect_failed.emit(reason)


## True when a Twitch sign-in is saved or was made this session, so the config
## window offers "Reconnect with Twitcher". Reads only whether the token cache
## (user://auth.conf, OAuthToken._cache_path) has a section for this token's
## identifier with an expiry; it never decrypts or logs a token.
func has_saved_sign_in() -> bool:
	if is_authorized or is_connected_to_twitch:
		return true
	if saved_sign_in_hook.is_valid():
		return bool(saved_sign_in_hook.call())
	var token: OAuthToken = auth.token if auth != null else null
	if token == null:
		return false
	if token.has_refresh_token() or token.is_token_valid():
		return true
	return cache_has_sign_in(token._cache_path, token._identifier)


## Whether the ConfigFile at `cache_path` holds a token saved under `identifier`
## (the section OAuthToken._persist_tokens writes, with a non-zero expire_date;
## OAuthToken.remove_tokens erases it). Read-only; token values are not read.
static func cache_has_sign_in(cache_path: String, identifier: String) -> bool:
	if cache_path.is_empty() or identifier.is_empty() or not FileAccess.file_exists(cache_path):
		return false
	var cfg := ConfigFile.new()
	if cfg.load(cache_path) != OK or not cfg.has_section(identifier):
		return false
	return cfg.has_section_key(identifier, "access_token") and int(cfg.get_value(identifier, "expire_date", 0)) != 0


## Returns whether it connected. On failure emits connect_failed.
func connect_to_twitch() -> bool:
	# A client ID change made mid-stream: the old sign-in goes now, before the
	# new application signs in (defer_sign_in_reset).
	apply_pending_sign_in_reset()
	apply_credentials()
	if RS.settings.broadcaster_id.is_empty():
		# EventSub subscribes with the broadcaster's id during service.setup(), so
		# a blank one is read from a sign-in first (authorize() emits
		# connect_failed itself when that fails).
		if not await authorize():
			return false
		if RS.settings.broadcaster_id.is_empty():
			_fail_connect("no broadcaster id (sign in again)")
			return false
	apply_chat_identity()
	apply_broadcaster_id(RS.settings.broadcaster_id)
	_log.i("Connecting...")
	is_connected_to_twitch = await service.setup()
	if is_connected_to_twitch:
		last_connect_error = ""
		connected_to_twitch.emit()
		_log.i("Connected to Twitch!")
		# Subscribe to channel.chat.message now that apply_chat_identity() has pointed
		# TwitchChat at the configured broadcaster (and cleared sender_user). This is
		# what feeds received_chat_message (chat notifications, summary, first
		# message) and !help; every other chat command comes from the nivek relay
		# (RSCustom.on_relay_command). Deliberately NOT done via subscribe_on_ready, which
		# fires in TwitchChat._ready() with the scene's baked (iRadDev) identity still
		# present -- the bug be3ae8c was working around. subscribe() is idempotent.
		await twitch_chat.subscribe()
	else:
		_fail_connect("could not connect to Twitch")
	return is_connected_to_twitch


## rs_main.tscn ships the original author's Twitch application credentials baked
## into the OAuthSetting subresource. That client_secret is encrypted with a key
## CryptoKeyProvider generates randomly per install, so it cannot be decrypted on
## any other machine: the token exchange sends an empty secret, Twitch rejects
## it, and no token is ever written to user://auth.conf.
##
## The failure is silent in a way worth knowing about -- auth.authorize() still
## returns true, "Connected to Twitch!" is still logged, and the only symptom is
## that every EventSub subscription is unauthenticated, so Twitch closes the
## socket with 4003 (connection unused) and the client reconnects in a loop.
##
## Take the credentials from RSSettings instead. They live in the user data
## directory rather than the committed scene, so they are not published, and
## set_client_secret() encrypts with the local key on the way in.
##
## A blank saved value clears the in-memory one ("Forget saved" in the config
## window takes effect at once, no restart): with no client ID the next sign-in
## fails with "no Twitch client ID in settings" instead of quietly using the
## previous application (or the scene's baked one); a blank secret is sent as
## blank rather than the previous one.
func apply_credentials() -> void:
	var setting: OAuthSetting = auth.oauth_setting if auth != null else null
	if RS.settings.client_id.is_empty():
		if setting != null and (not setting.client_id.is_empty() or not setting.client_secret.is_empty()):
			setting.client_id = ""
			setting.client_secret = ""
			_log.i("No Twitch application in settings; cleared the one in memory")
		return

	if setting == null:
		_log.e("TwitchAuth has no OAuthSetting; cannot apply credentials")
		return

	setting.client_id = RS.settings.client_id
	if RS.settings.client_secret.is_empty():
		setting.client_secret = ""
	else:
		setting.set_client_secret(RS.settings.client_secret)
	# Never log the client ID or secret (config window drawer, RSWinConfig).
	_log.i("Using the Twitch application from settings")


## rs_main.tscn ships iRadDev's TwitchUser baked into TwitchChat as both
## broadcaster_user and sender_user. A fresh install therefore subscribes to his
## chat, and -- worse -- TwitchChat filters incoming messages with
## `message.broadcaster_user_id == broadcaster_user.id`, so every message from
## your own channel is silently dropped even once the subscription is corrected.
##
## Point it at the configured broadcaster, and clear sender_user so TwitchChat
## resolves the authenticated account itself, which is what the addon documents
## as the default behaviour.
func apply_chat_identity() -> void:
	if RS.settings.broadcaster_id.is_empty():
		_log.w("No broadcaster id configured; leaving chat identity as the scene defines it")
		return

	var user := TwitchUser.new()
	user.id = RS.settings.broadcaster_id
	user.login = RS.settings.broadcaster_name
	user.display_name = RS.settings.broadcaster_name

	twitch_chat.broadcaster_user = user
	twitch_chat.sender_user = null
	_log.i("Chat identity -> %s (%s)" % [user.display_name, user.id])


func apply_broadcaster_id(broadcaster_id: String) -> void:
	_log.i("Applying Broadcaster ID to EventSub conditions: ID (%s)..." % broadcaster_id)
	for sub: TwitchEventsubConfig in eventsub._subscriptions:
		if sub.condition.has(&"broadcaster_user_id"):
			#_log.d("%s.broadcaster_user_id %s -> %s" %[TwitchEventsubDefinition.Type.keys()[sub.type] ,sub.condition.broadcaster_user_id, broadcaster_id])
			sub.condition[&"broadcaster_user_id"] = broadcaster_id
		if sub.condition.has(&"moderator_user_id"):
			#_log.d("%s.moderator_user_id %s -> %s" %[TwitchEventsubDefinition.Type.keys()[sub.type] ,sub.condition.moderator_user_id, broadcaster_id])
			sub.condition[&"moderator_user_id"] = broadcaster_id
		if sub.condition.has(&"user_id"):
			# The chat subscription carries the id of the user *reading* chat, which
			# must be the authenticated account. The scene ships it as iRadDev's, so
			# without this the subscription claims to be someone else.
			sub.condition[&"user_id"] = broadcaster_id
		if sub.condition.has(&"to_broadcaster_user_id"):
			#_log.d("%s.to_broadcaster_user_id %s -> %s" %[TwitchEventsubDefinition.Type.keys()[sub.type] ,sub.condition.to_broadcaster_user_id, broadcaster_id])
			sub.condition[&"to_broadcaster_user_id"] = broadcaster_id


func add_command(
			command: String,
			callback: Callable,
			args_min: int = 0,
			args_max: int = -1,
			permission_level: TwitchCommand.PermissionFlag = TwitchCommand.PermissionFlag.EVERYONE,
			where: TwitchCommand.WhereFlag = TwitchCommand.WhereFlag.CHAT,
			user_cooldown: float = 0,
			global_cooldown: float = 0
		) -> TwitchCommand:
	return service.add_command(
		command,
		callback,
		args_min,
		args_max,
		permission_level,
		where,
		user_cooldown,
		global_cooldown,
	)


func get_user_by_id(user_id: String) -> TwitchUser: return await service.get_user_by_id(user_id)
func get_user(username: String) -> TwitchUser: return await service.get_user(username)


func get_user_color(user_id: int) -> Color:
	var res_col := await api.get_user_chat_color([str(user_id)])
	if not res_col: return Color.TRANSPARENT
	if res_col.data.is_empty(): return Color.TRANSPARENT
	
	var data_col: TwitchUserChatColor = res_col.data.front()
	if !data_col.color.is_valid_html_color(): return Color.TRANSPARENT
	return Color(data_col.color)


func get_team(team_name: String) -> TwitchTeam:
	var opt := TwitchGetTeams.Opt.new()
	opt.name = team_name
	var res: TwitchGetTeams.Response = await api.get_teams(opt)
	if res.data.is_empty():
		return null
	var team: TwitchTeam = res.data.front()
	return team


func get_teams_users(team_name: String) -> Array[TwitchUser]:
	var users: Array[RSUser] = []
	var user_ids: Array[String] = []
	
	var team: TwitchTeam = await get_team(team_name)
	if not team:
		return []
	
	for team_user: TwitchTeam.Users in team.users:
		user_ids.append(team_user.user_id)
	
	return await get_t_users(user_ids)


func get_t_users(user_ids: Array[String]) -> Array[TwitchUser]:
	var users: Array[TwitchUser] = []
	var opt := TwitchGetUsers.Opt.new()
	opt.id = user_ids
	# Left untyped on purpose: stock GDScript (the export templates) statically
	# rejects `for x in TwitchGetUsers.Response` and fails to compile the script,
	# while the patched dev engine defers the check to runtime. Dropping the type
	# annotation defers it on both, with no behaviour change for the dev runtime.
	var res = await api.get_users(opt)
	for user_promise in res:
		var user: TwitchUser = await user_promise
		users.append(user)
	return users


#func _on_irc_received_privmsg(channel_name: String, username: String, message: String, tags: TwitchTags.PrivMsg):
	#received_chat_message.emit(channel_name, username, message, tags)


func _on_chat_message_received(t_message: TwitchChatMessage) -> void:
	received_chat_message.emit(t_message)


func chat(msg: String) -> void:
	service.chat(msg)


func chat_message_to_t_user(msg: String, t_user: TwitchUser) -> void:
	if not t_user:
		_log.w("Chat_message_to_t_user: no t_user.")
		return
	service.chat(msg, t_user)


func whisper(_message: String, _username: String) -> void:
	_log.e("Whisper from bots aren't supported by Twitch anymore. See https://dev.twitch.tv/docs/irc/chat-commands/ at /w")


func announcement(msg: String, color := TwitchAnnouncementColor.PRIMARY):
	service.announcment(msg, color)


func remove_command(command: String) -> void:
	_log.i("Remove command %s" % command)
	service.remove_command(command)


func on_event(type: String, _data: Dictionary) -> void:
	var data := RSTwitchEventData.create_from_event_body(type, _data)
	# Follow-alert chain trace, first step (next: RSCustom.on_followed). Only the
	# type and username are logged, never ids or tokens.
	if type == "channel.follow":
		_log.i("Follow received: %s user=%s" % [type, data.username])
	match(type):
		"channel.follow": followed.emit(data)
		"channel.channel_points_custom_reward_redemption.add": channel_points_redeemed.emit(data)
		"channel.raid": raided.emit(data)
		"channel.cheer": cheered.emit(data)
		"channel.subscribe": subscribed.emit(data)
		"channel.subscription.gift": sub_gifted.emit(data)
		"channel.subscription.message": resubscribed.emit(data)


func gather_user_info_from_username(username: String) -> RSUser:
	var opt := TwitchGetUsers.Opt.new()
	opt.login = [str(username)]
	var response: TwitchGetUsers.Response = await api.get_users(opt)
	if response.data.is_empty():
		return null
	return RSUser.from_twitcher_user(response.data.front())


func gather_user_info_from_user_id(user_id: int) -> RSUser:
	var opt := TwitchGetUsers.Opt.new()
	opt.id = [str(user_id)]
	var response: TwitchGetUsers.Response = await api.get_users(opt)
	if response.data.is_empty():
		return null
	return RSUser.from_twitcher_user(response.data.front())


var is_get_live_stream_data_processing := false
func get_live_streamers_data(user_ids: Array = []) -> Dictionary[int, TwitchStream]:
	if is_get_live_stream_data_processing:
		return {}
	is_get_live_stream_data_processing = true
	if user_ids.is_empty():
		user_ids = RS.user_mng.get_known_streamers().keys()
	
	# cast int to String
	var user_ids_string: Array[String] = []
	for user_id: int in user_ids:
		user_ids_string.append(str(user_id))
	
	var streams_data: Dictionary[int, TwitchStream] = {}
	
	var iter: int = 0
	const MAX_ITER = 100
	while not user_ids_string.is_empty():
		iter += 1
		if iter > MAX_ITER:
			_log.e("Reached max iterations while getting live stream data.")
			break
		
		var new_batch: Array[String] = user_ids_string.slice(0, 99)
		user_ids_string = user_ids_string.slice(99)
		
		# NOTE: a fresh Opt per batch. TwitchAPI.get_streams() writes the pagination
		# cursor back into the Opt it is given, so reusing one would carry the
		# previous batch's `after` cursor into the next batch's request.
		var opt := TwitchGetStreams.Opt.new()
		opt.type = "live"
		opt.user_id = new_batch
		
		var response := await api.get_streams(opt)
		for stream_data: TwitchStream in await response.all():
			if stream_data:
				streams_data[int(stream_data.user_id)] = stream_data
	is_get_live_stream_data_processing = false
	return streams_data


func get_subscriptions() -> Dictionary[int, TwitchBroadcasterSubscription]:
	var results: Dictionary[int, TwitchBroadcasterSubscription] = {}
	var subscriptions_iterator := await api.get_broadcaster_subscriptions(
		TwitchGetBroadcasterSubscriptions.Opt.new(),
		RS.settings.broadcaster_id
	)
	_log.i("Fetching all subscribers...")
	for subscriber_data: TwitchBroadcasterSubscription in await subscriptions_iterator.all():
		if subscriber_data: # Always good to check
			results[int(subscriber_data.user_id)] = subscriber_data
	_log.i("Fetching subscribers finished.")
	return results


func check_first_msg(t_message: TwitchChatMessage) -> void:
	var user_id: int = int(t_message.chatter_user_id)
	if not user_id in first_session_message_list:
		first_session_message_list.append(user_id)
		first_session_message.emit(t_message)


func check_user_twitch_color(t_message: TwitchChatMessage) -> void:
	var color: String = t_message.color
	var user_id: int = int(t_message.chatter_user_id)
	if color.is_empty(): return
	if RS.user_mng.is_user_id_known(user_id):
		var user: RSUser = await RS.user_mng.get_any_user_from_user_id(user_id)
		if user.twitch_chat_color != Color(color):
			user.twitch_chat_color = Color(color)
			RSUserMng.save_user_to_json(user, RSSettings.get_users_path())


func raid(to_broadcaster_id: String) -> void:
	var opt := TwitchStartARaid.Opt.new()
	opt.from_broadcaster_id = RS.settings.broadcaster_id
	opt.to_broadcaster_id = to_broadcaster_id
	await api.start_a_raid(opt)


func get_follower_count() -> int:
	var opt = TwitchGetChannelFollowers.Opt.new()
	opt.first = str(100)
	var response := await api.get_channel_followers(opt, RS.settings.broadcaster_id)
	var count = response.data.size()
	
	while not response.pagination.cursor.is_empty():
		opt = TwitchGetChannelFollowers.Opt.new()
		opt.after = response.pagination.cursor
		response = await api.get_channel_followers(opt, RS.settings.broadcaster_id)
		count += response.data.size()
	return count


func get_moderators() -> Array[TwitchUserModerator]:
	var opt = TwitchGetModerators.Opt.new()
	opt.first = str(100)
	var response: TwitchGetModerators.Response = await api.get_moderators(opt, RS.settings.broadcaster_id)
	
	var total: Array[TwitchUserModerator] = []
	total.append_array(response.data)
	while not response.pagination.cursor.is_empty():
		opt = TwitchGetModerators.Opt.new()
		opt.after = response.pagination.cursor
		response = await api.get_moderators(opt, RS.settings.broadcaster_id)
		total.append_array(response.data)
	
	return total
