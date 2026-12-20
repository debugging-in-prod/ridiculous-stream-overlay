@tool
extends Resource
class_name RSSettings

const _CONFIG_PATH := "user://settings.ini"
static var _config := ConfigFile.new()

static var data_dir: String = OS.get_user_data_dir():
	set(value):
		if value == data_dir: return
		if !value.is_absolute_path():
			push_error("Failed to assign data directory for Ridiculous Stream: '%s'" % [value])
			return
		if !DirAccess.dir_exists_absolute(value):
			print_verbose("Ridiculous Stream data directory does not exist and will be created: '%s'")
			if OK == DirAccess.make_dir_recursive_absolute(value):
				# Only change the directory if it exists and managed to be created
				data_dir = value
				_store_data_dir()
			else:
				push_error("Failed to create data directory for Ridiculous Stream: '%s'" % [value])
		else:
			data_dir = value
			_store_data_dir()


## Writes data_dir to settings.ini only when the file holds a different value,
## so applying the stored value at startup never rewrites settings.ini.
static func _store_data_dir() -> void:
	if str(_config.get_value("RSSettings", "data_dir", "")) == data_dir:
		return
	_config.set_value("RSSettings", "data_dir", data_dir)
	_config.save(_CONFIG_PATH)


# UTILITIES
static func get_settings_filepath() -> String: return data_dir.path_join(RS_SETTINGS_FILE_NAME)
static func get_users_path() -> String: return data_dir.path_join(RS_USER_FOLDER)
static func get_profile_pics_path() -> String: return data_dir.path_join(RS_PROFILE_PICS_FOLDER)
static func get_redeems_path() -> String: return data_dir.path_join(RS_REDEEMS_FOLDER)
static func get_obj_path() -> String: return data_dir.path_join(RS_OBJ_FOLDER)
static func get_sfx_path() -> String: return data_dir.path_join(RS_SFX_FOLDER)
static func get_logs_path() -> String: return data_dir.path_join(RS_LOG_FOLDER)
static func get_summaries_path() -> String: return data_dir.path_join(RS_SUMMARIES)

static var project_settings_twitch_publish: bool:
	get: return ProjectSettings.get_setting("ridiculous_stream/twitch/publish", false)

static var project_settings_twitch_client_id: String:
	get: return ProjectSettings.get_setting("ridiculous_stream/twitch/client_id", "")

static var project_settings_twitch_redirect_uri: String:
	get: return ProjectSettings.get_setting("ridiculous_stream/twitch/redirect_uri", "http://localhost:7170")

static var project_settings_twitch_grant_type: OAuth.AuthorizationFlow:
	get:
		var default_grant_type := OAuth.AuthorizationFlow.AUTHORIZATION_CODE_FLOW
		if project_settings_twitch_publish:
			default_grant_type = OAuth.AuthorizationFlow.IMPLICIT_FLOW

		var default_grant_type_key := OAuth.AuthorizationFlow.keys()[default_grant_type] as String
		var grant_type_key := ProjectSettings.get_setting(
			"ridiculous_stream/twitch/grant_type",
			default_grant_type_key
		) as String
		var grant_type := OAuth.AuthorizationFlow.get(
			grant_type_key,
			default_grant_type
		) as OAuth.AuthorizationFlow
		return grant_type


const LOCAL_RES_FOLDER = "res://local_res/"
const RS_SETTINGS_FILE_NAME = "settings.tres"
const RS_VETTING_FILE_NAME = "user_vetting_list.json"
const RS_LOG_FOLDER = "logs/"
const RS_SUMMARIES = "summaries/"
const RS_USER_FOLDER = "users/"
const RS_PROFILE_PICS_FOLDER = "users/profile_pics/"
const RS_REDEEMS_FOLDER = "redeems/"
const RS_OBJ_FOLDER = "obj/"
const RS_SFX_FOLDER = "sfx/"


@export var welcome_version: String = &""

@export var twitch_features_enabled: Array[String] = []
@export var twitch_scopes: Array[String] = []

# RS settings
@export var app_scale: float = 1.0
@export var welcome_display_always := true
@export var debug_mode := false

# Overlay feature toggles, set from the configuration window (RSWinConfig).
# A UI handler that changes any setting must call RS.mark_settings_dirty()
# afterwards, or the change is only written on RS.quit(). Plain assignment
# does not emit `changed` and nothing else watches these fields.
@export var chat_notifications_enabled := true
@export var names_on_screen_enabled := true
## Text banner + sound for follows, raids and subs (RSCustom.show_event_alert).
@export var event_alerts_enabled := true
## Slot machine widget for nivek relay "slots" spins (RSCustom.on_slots_spun).
## Off only hides the animation: nivek settles every spin either way.
@export var slots_widget_enabled := true
## Roulette wheel widget for nivek relay "roulette" spins (RSRoulette).
## Off only hides the animation: nivek settles every spin either way. A
## settings.tres written before this field existed has no key for it and loads
## with this default (on); no migration needed.
@export var roulette_widget_enabled := true
# Kevin's own channel behaviour: chat text triggers (kiwi, theyagich "wb!",
# dawdle), the first-message-of-session handler (needs OBS), the channel-specific
# channel-point reward titles, Kevin's chat commands and named !b presets, and
# the actions on his OBS names in RSCustom (obs_* names below). Off by default so another
# streamer's overlay only runs the generic effects. Turn on with "Kevin channel
# extras" in the config window (Interactions tab, "Channel Extras"), or
# `kevin_channel_extras = true` in settings.tres. The "A mullion beanz" and
# "jumpscare" Power-ups are NOT behind it any more: they have their own toggles
# below.
@export var kevin_channel_extras := false

# Interactions tab toggles (RSWinConfig, built in _build_interactions_controls).
# Each is the gate (RSEffects entry gate, a bool on RS.settings) of the triggers
# listed. A settings.tres written before these existed has no key for them and
# loads them with these defaults; no migration (the old kevin_channel_extras
# value is NOT copied into the two Power-up toggles: they start off).
## Power-ups section, off by default: the custom Power-up "A mullion beanz"
## (11 x "!b 69"; RSCustom.MULLION_BEANZ_POWER_UP). Not a Kevin extra.
@export var mullion_beanz_power_up_enabled := false
## Power-ups section, off by default: the custom Power-up "jumpscare" AND the
## Extension Bits SKU "jumpscare_woman" (both RSCustom.jumpscare_woman through
## the paid jumpscare queue). One toggle for both. Not a Kevin extra.
@export var jumpscare_enabled := false
## Effects section, on by default (existing setups keep them): the "beans"
## channel-point reward, the Extension Bits SKUs "beans" / "test_beans" and the
## "!b [n]" chat command (Kevin's named !b presets also need kevin_channel_extras).
@export var beans_effect_enabled := true
## Effects section, on by default: the "Granades!" channel-point reward and the
## Extension Bits SKU "grenades". (The !g chat command is not gated.)
@export var grenades_effect_enabled := true
## Effects section, on by default: the "fart" channel-point reward and the
## "!fart" chat command.
@export var fart_effect_enabled := true
## Effects section, on by default: the Cheer! channel-point reward (title
## cheer_reward_title).
@export var cheer_effect_enabled := true
## Channel-point reward title that plays the cheerleader effect (RSCustom.cheer).
## Must match the Twitch reward title exactly. Empty means the default,
## RSCustom.CHEER_REWARD_TITLE ("Cheer!"). Change it in settings.tres.
@export var cheer_reward_title := "Cheer!"
## Invite link the !discord chat command posts as "Join Discord: <url>"
## (RSCustom.discord_reply). Set with "Discord invite" in the config window.
## A settings.tres written before this field existed has no key for it and
## loads with this default (the link that used to be hard-coded), so nothing
## changes for existing users and no migration is needed. Empty (blank) turns
## the reply off: !discord then posts nothing and plays no sound, so another
## streamer can stop advertising the default server.
const DISCORD_URL_DEFAULT := "https://discord.gg/4YhKaHkcMb"
@export var discord_url: String = DISCORD_URL_DEFAULT
## Viewer thanks banner (RSThanks): "<name> cheered!" / "<name> unleashed
## <effect>!" + "Thank you!" for cheers, power-ups and extension purchases.
@export var thanks_enabled := true
## Where the banner goes: "bottom_center" or "lower_right" (RSThanks.PRESETS).
@export var thanks_position := "bottom_center"
## Seconds each banner stays up; RSThanks clamps it to 2..8.
@export var thanks_duration_s := 3.5
## Cheers below this many Bits get no banner (0 = every cheer).
@export var thanks_min_bits := 0
## Group goal bar (RSGoalBar) for nivek's goal frames. Nothing shows until
## nivek sends a goal, so it is on by default.
@export var goal_bar_enabled := true
## Where the bar goes: "top_left" or "mid_left" (RSGoalBar.PRESETS).
@export var goal_bar_position := "top_left"
## Goal unlock effects (RSGoalUnlock): a live goal unlock plays its effect_key
## bundle ("chaos" = Chaos mode) or a short celebration. Also the gate of the
## RSGoalUnlock.effects registry table.
@export var goal_unlock_effects_enabled := true
## Goal unlock thank-you banner (RSGoalUnlock -> RSThanks.credit_goal): names
## the top contributor, or thanks chat. Also needs thanks_enabled.
@export var goal_unlock_thanks_enabled := true
## "Effects volume" slider in the config window, 0..100 %: scales the Effects
## bus (every effect, reward and widget sound, Beer Nye's video, TTS) through
## RSSfx.set_effects_volume. The Notifications bus (chat message sounds, the
## follow / raid / sub alert sound) is never scaled. A settings.tres written
## before this field existed has no key for it and loads with this default
## (100 %, i.e. as loud as before); no migration needed.
@export_range(0, 100) var effects_volume_percent: int = 100
## "Share diagnostics" (config window, Advanced tab): explicit opt-in consent
## to send sanitized log files to nivek (RSDiagnostics): once after "Save &
## Start Overlay", and from the "Send diagnostics" button. Off (the default):
## nothing is ever sent, the button included. A settings.tres written before
## this field existed has no key for it and loads it as false; the saver
## skips it while false, so an untouched file gains no line. No migration.
@export var share_diagnostics_enabled := false

@export var auto_connect : bool = false
# max_messages_in_chat (default 100) was removed: it was never used (the chat
# panel's cap is RSPnlChat.max_display_messages). Older settings.tres files
# still contain it; the loader ignores the unknown key and the next save drops
# it (tests: upgrade_preserve retired_key_*, smoke settings_retired_max_messages).

# no-OBS-ws settings
@export var obs_use_module := true
@export var obs_autoconnect : bool
## OBS WebSocket (v5) host, e.g. "localhost", "127.0.0.1" or "ws://127.0.0.1"
## (NoOBSWS.obs_url adds "ws://" when no scheme is given). Set in the config
## window's "OBS WebSocket" drawer. Only used for Turn Stream Off below.
@export var obs_websocket_url : String
@export var obs_websocket_port : int
## Never logged or shown in clear: the config window's field is secret.
@export var obs_websocket_password : String

# OBS scene / source / filter names used by Kevin's channel-specific OBS
# actions (NoOBSWS, RSCustom, the floating-menu OBS buttons). Every action that
# uses them stays behind kevin_channel_extras; these fields only say which OBS
# names those actions talk to. Set in the config window (Advanced tab, "OBS
# scene & source names" drawer) or in settings.tres. Each default is the name
# that used to be hard-coded, so an existing setup behaves exactly as before:
# a settings.tres written before these existed has no key for them and loads
# these defaults; no migration. The saver skips a field while it holds its
# default, so an untouched install's file gains no new lines. A blank value
# (hand-edited settings.tres) means the default (obs_name).
## Property name -> default. Read by obs_name() and the config drawer.
const OBS_NAME_DEFAULTS := {
	&"obs_overlay_scene": "Overlay Stream",
	&"obs_mute_icon_source": "mute_icon",
	&"obs_brb_source": "BRB_text",
	&"obs_mic_input": "Mic/Aux",
	&"obs_browser_input": "Brave",
	&"obs_music_input": "Mozilla",
	&"obs_pixelate_source": "main_desk",
	&"obs_pixelate_filter": "Blur",
	&"obs_cam_cutout_source": "Cam-cutout",
	&"obs_cam_composite_source": "Cam-composite",
	&"obs_colour_filter": "Colour Correction",
	&"obs_do_it_media": "do_it_1.mp4, do_it_2.mp4, do_it_3.mp4",
	&"obs_panda_no_media": "Panda_no",
}
## Scene holding the mute icon and the cig-break BRB text.
@export var obs_overlay_scene: String = "Overlay Stream"
## Source in obs_overlay_scene shown while the mic is muted.
@export var obs_mute_icon_source: String = "mute_icon"
## Source in obs_overlay_scene toggled by the cig-break reward / button.
@export var obs_brb_source: String = "BRB_text"
## Audio input muted by the "Toggle mute mic on stream" reward / mic button.
@export var obs_mic_input: String = "Mic/Aux"
## Audio input muted by the floating-menu Brave button.
@export var obs_browser_input: String = "Brave"
## Audio input muted by !toggle_music.
@export var obs_music_input: String = "Mozilla"
## Source whose obs_pixelate_filter the floating-menu pixelate button toggles.
@export var obs_pixelate_source: String = "main_desk"
@export var obs_pixelate_filter: String = "Blur"
## Sources whose obs_colour_filter "Change streamer colour" sets (colour on the
## cutout, opacity on the composite).
@export var obs_cam_cutout_source: String = "Cam-cutout"
@export var obs_cam_composite_source: String = "Cam-composite"
@export var obs_colour_filter: String = "Colour Correction"
## Media sources restarted by "Do it!" (one picked at random), comma-separated.
@export var obs_do_it_media: String = "do_it_1.mp4, do_it_2.mp4, do_it_3.mp4"
## Media source restarted by !pandano.
@export var obs_panda_no_media: String = "Panda_no"


## The OBS name in `key` (an OBS_NAME_DEFAULTS property), trimmed; its default
## when blank.
func obs_name(key: StringName) -> String:
	var v: String = str(get(key)).strip_edges()
	return v if not v.is_empty() else str(OBS_NAME_DEFAULTS.get(key, ""))


## The comma-separated OBS names in `key`, trimmed, blanks dropped (the
## default list when nothing is left).
func obs_name_list(key: StringName) -> PackedStringArray:
	var out := PackedStringArray()
	for part: String in obs_name(key).split(","):
		if not part.strip_edges().is_empty():
			out.append(part.strip_edges())
	if out.is_empty():
		for part: String in str(OBS_NAME_DEFAULTS.get(key, "")).split(","):
			if not part.strip_edges().is_empty():
				out.append(part.strip_edges())
	return out

# Turn Stream Off: ends the stream through OBS (StopStream) after the 10 s
# countdown banner (RSAlertOverlay.initialize_stop_streaming, no cancel). A
# premium Bits effect only: one opt-in, off by default; NoOBSWS only connects
# while it is on (NoOBSWS.turn_stream_off_wanted). A settings.tres written
# before it existed has no key for it and loads it as false.
## The custom Power-up "Turn Stream Off" (RSCustom.TURN_STREAM_OFF_POWER_UP)
## via the nivek relay. Only fresh live events can fire it.
## Renamed from an earlier key (LEGACY_RENAMED_KEYS): an older settings.tres
## that holds the old key loads its value into this one (see _set).
@export var turn_stream_off_power_up_enabled := false:
	set(value):
		turn_stream_off_power_up_enabled = value
		_explicit_keys[&"turn_stream_off_power_up_enabled"] = true
# shut_down_stream_reward_enabled (default false) was removed: the "Shut down
# stream" channel-point reward no longer ends the stream (Turn Stream Off is
# the Power-up only). Older settings.tres files may still contain it; like
# max_messages_in_chat above, the loader ignores the unknown key and the next
# save drops it (tests: upgrade_turn_stream_off retired_key_*, smoke
# settings_retired_shut_down_stream_reward).

# Custom media (M5): sounds and videos the streamer adds. They are copied into
# custom_media/ in the data folder (data_dir, next to settings.tres; that is
# user://custom_media/ without a custom data folder) on this PC and never
# uploaded or hosted anywhere (RSCustomMedia.gd; files an older version left in
# user://custom_media/ are moved there at startup, RSCustomMedia.start_migration).
# A settings.tres written before these existed has no key
# for them and loads them as false / empty; no migration needed. The saver
# skips both while they hold their defaults, so an untouched install's file
# gains no new lines.
## The streamer confirmed they own or have permission to use what they add
## (no copyright breach). RSCustomMedia refuses every import until it is true.
@export var custom_media_copyright_agreed := false
## Imported media, one Dictionary per file: {"id": String, "name": String,
## "kind": "audio" | "video", "file": String}. "file" is a bare file name
## inside the media folder (never a path; RSCustomMedia.is_safe_file_name), so
## entries stay valid when the folder moves. The migration may rename "file"
## when the data folder already held another file of that name (both kept).
## Written and read only through RSCustomMedia; malformed entries are kept as
## they are (never dropped on load) and simply refuse to play.
@export var custom_media_entries: Array[Dictionary] = []

## Settings keys renamed in a later release: old key -> new key. An older
## settings.tres still holds the old key; on load _set() copies its value into
## the new property (no reset), unless the file also holds the new key (the new
## key wins). Only exported properties are saved, so the next save writes the
## new key and drops the old one. RSMain.load_settings schedules that save when
## migrated_keys is not empty.
## - stream_blackout_bits_enabled: the "Turn Stream Off" Power-up toggle, before
##   the feature was renamed (tests: upgrade_turn_stream_off, smoke
##   settings_turn_stream_off_migration).
const LEGACY_RENAMED_KEYS := {
	&"stream_blackout_bits_enabled": &"turn_stream_off_power_up_enabled",
}
## Old keys that were found on load and migrated (names only).
var migrated_keys: PackedStringArray = []
# New keys set on this instance (by the loader or code), so a legacy key never
# overwrites a value the file already holds under the new name.
var _explicit_keys: Dictionary = {}


# Called by the resource loader (Object.set) for properties the script doesn't
# declare, i.e. old keys. Unknown keys other than LEGACY_RENAMED_KEYS are still
# ignored (retired keys, see max_messages_in_chat and
# shut_down_stream_reward_enabled above).
func _set(property: StringName, value: Variant) -> bool:
	if not LEGACY_RENAMED_KEYS.has(property):
		return false
	var new_key: StringName = LEGACY_RENAMED_KEYS[property]
	if not _explicit_keys.has(new_key):
		set(new_key, value)
		# set() went through the setter: clear the mark so a later new key in the
		# same file still wins over this legacy value.
		_explicit_keys.erase(new_key)
	if not migrated_keys.has(String(property)):
		migrated_keys.append(String(property))
	return true

# Nivek overlay relay (durable cheer feed). Leave blank to keep cheers on the
# direct-Twitch path. When both are set, RSNivekRelay becomes the cheer source.
# url e.g. "wss://peanutbudderbot.com/api/overlay/connect"; token is a device
# token minted from the nivek dashboard for this broadcaster.
@export var nivek_relay_url: String = "wss://peanutbudderbot.com/api/overlay/connect"
@export var nivek_device_token: String = ""

# Twitcher settings
## Blank on a fresh install: filled (with broadcaster_name, when that is blank
## too) from the signed-in account after the first Twitch sign-in
## (RSTwitcher.ensure_broadcaster_id). A saved value is never replaced.
@export var broadcaster_id: String
@export var broadcaster_name: String
@export var client_id: String
@export var client_secret: String
## Blank means TWITCH_REDIRECT_URL_DEFAULT (effective_redirect_url). The blank
## is kept as it is (never written as the default), so a saved value keeps its
## meaning and an old settings.tres needs no migration.
@export var redirect_url: String
@export var redirect_port: int = 7170

## The local OAuth redirect URL Twitcher listens on in this repo: the
## OAuthSetting in rs_main.tscn (smoke check twitch_zero_setup compares them).
## Register exactly this URL as an "OAuth Redirect URL" of the Twitch
## application (dev.twitch.tv/console); the config window's credentials drawer
## shows it.
const TWITCH_REDIRECT_URL_DEFAULT := "http://localhost:18297"


## redirect_url, or TWITCH_REDIRECT_URL_DEFAULT when it is blank.
func effective_redirect_url() -> String:
	var url: String = redirect_url.strip_edges()
	return url if not url.is_empty() else TWITCH_REDIRECT_URL_DEFAULT


## The Twitch application is set up: client ID and secret (config window
## drawer) and a redirect URL (blank = the default). Enough to sign in; the
## broadcaster is read from that sign-in when it is blank.
func is_twitch_app_setup() -> bool:
	if !client_id: return false
	if !client_secret: return false
	if effective_redirect_url().is_empty(): return false
	if !redirect_port: return false
	return true


## Everything Twitch needs to subscribe: the application and the broadcaster.
func is_twitcher_setup() -> bool:
	if !broadcaster_id: return false
	return is_twitch_app_setup()
