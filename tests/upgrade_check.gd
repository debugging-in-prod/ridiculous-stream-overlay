# Upgrade / settings-preservation check. Boots the real RS autoload on user
# data staged by tests/run_upgrade.sh from tests/fixtures/upgrade_v1 (the
# previous release's format, dummy values only), forces saves through the real
# paths and re-reads settings.tres from disk.
#
# RSO_UPGRADE_CASE selects what is checked:
#   preserve    every fixture key is loaded, shown in the config window and
#               still on disk with its fixture value after a debounced save,
#               a close-request save and a Discord invite field save (new
#               fields may be added); discord_url, absent from the fixture,
#               loads as RSSettings.DISCORD_URL_DEFAULT; the Turn Stream Off
#               toggles (absent) load and save as false, the fixture's OBS
#               values show in the config window. Retired keys
#               (RETIRED_KEYS, fields removed from RSSettings on purpose) are
#               the one exception: the fixture keeps them as the old-format
#               proof, the file must still load as RSSettings without being
#               quarantined, the key must be gone from the script, and the
#               saves drop it from disk.
#               custom_media_copyright_agreed / custom_media_entries (M5),
#               absent from the fixture, load as false / empty, no
#               user://custom_media/ folder and no custom_media/ folder in the
#               data folder is created, and the media folder follows the data
#               folder from settings.ini (custom_media_defaults).
#               The Interactions tab toggles, absent from the fixture, load with
#               the Effects toggles (beans / grenades / fart / cheer) on and the
#               Power-up toggles ("A mullion beanz", Jumpscare) off although the
#               fixture has kevin_channel_extras = true, the config toggles show
#               it, and the saves keep it (interactions_toggles_default /
#               interactions_toggles_saved; also in turn_stream_off_migrate).
#               share_diagnostics_enabled, absent from the fixture, loads off
#               (toggle off, Send diagnostics disabled, no report attempted) and
#               stays off and unwritten on disk after the saves
#               (share_diagnostics_default / share_diagnostics_saved_off).
#               The OBS scene / source names (RSSettings.OBS_NAME_DEFAULTS),
#               absent from the fixture, load as their defaults (the names
#               that used to be hard-coded), the config drawer shows them, and
#               the saves write none of them (obs_names_default /
#               obs_names_not_written); then one name is saved through the
#               drawer next to every fixture value unchanged
#               (obs_name_save_preserves; restart loads it).
#               effects_volume_percent, absent from the fixture, loads as 100
#               (slider 100 %, Effects bus at 0 dB); the slider is then dragged
#               to RESTART_EFFECTS_VOLUME (one preview sound on release, none
#               while dragging) and saved with the other values.
#               slots_sound_enabled / slots_volume_percent, absent from the
#               fixture, load on / 100 % (as loud as before) and the config row
#               shows them; the jackpot tiers need no setting
#               (slots_sound_default). They are then turned off / set to
#               RESTART_SLOTS_VOLUME, saved next to every fixture value
#               (slots_sound_saved) and loaded by restart
#               (restart_slots_sound).
#               The Twitch app credentials drawer: the fixture's client ID shows
#               (secret field secret and blank, drawer collapsed), blank fields
#               keep both saved credentials, new dummy credentials save next to
#               every other fixture value unchanged, then the fixture's are
#               entered back (the wrapper greps them on disk). No credential
#               value, fixture or test, may appear in anything logged.
#               Zero hand-editing (M3 Task 2, twitch_zero_setup_*): the
#               fixture's missing redirect_url loads blank, means
#               RSSettings.TWITCH_REDIRECT_URL_DEFAULT and is never written; the
#               fixture's Twitch setup is complete with it; a sign-in never
#               replaces the fixture's broadcaster_id/name, and neither does
#               nivek's ready-frame identity (relay_identity_keeps_saved); every client ID
#               change (drawer check, "Forget saved") cleared the saved sign-in
#               (the fixture's auth.conf holds no section the token uses, so the
#               wrapper's byte check proves nothing else in it was touched) and
#               reached Twitcher's OAuthSetting at once; "Forget saved" clears it
#               there at once; the fixture's credentials are entered back.
#   turn_stream_off_migrate
#               the same checks on tests/fixtures/upgrade_v2 (upgrade_v1 plus
#               the Turn Stream Off settings as PR #66 saved them before the
#               rename: the Power-up toggle under its old key, on, and the
#               since-removed "Shut down stream" reward toggle on). Renamed keys
#               (RSSettings.LEGACY_RENAMED_KEYS) are compared under their new
#               name: the old key's value loads into the new key (true, the
#               config toggle shows it), the OBS values keep theirs, OBS is not
#               connected, and every save writes the new key and drops the old
#               one. The reward toggle's key is retired (RETIRED_KEYS): the
#               file still loads, the config window has no such toggle, and
#               every save drops the key. Before that first save one verified
#               copy of the fixture file is kept as
#               settings.tres.pre-migration-<UTC> (migration_backup); the other
#               cases make no such copy (no_migration_backup).
#   newer_keys  the same checks on tests/fixtures/upgrade_v3 (upgrade_v1 plus
#               the end markers, four keys from a "newer version" and a comment
#               line), staged with CRLF line endings and no final newline: the
#               file is not taken for a cut-off one (not_cut_off), the newer
#               keys load in file order with their values (newer_keys_loaded)
#               and every save writes them back unchanged (compared through
#               `expected` after each save, and newer_keys_saved at the end),
#               while the retired key is dropped as in preserve. Every
#               preserve-like case checks that the saved file starts with
#               settings_file_begin and ends with settings_file_end
#               (saved_end_markers).
#   restart     a second boot on the data the preserve case left (the wrapper
#               runs it right after preserve, upgrade_turn_stream_off and
#               upgrade_newer_keys, nothing restaged): every upgrade_v1 value
#               and the values preserve saved are loaded, the Effects
#               volume is back at RESTART_EFFECTS_VOLUME (slider, readout and
#               Effects bus applied at boot), the OBS overlay scene name is
#               PRESERVE_OBS_SCENE (the other OBS names defaults), the
#               Notifications bus at 0 dB; the saved file is not taken for a
#               cut-off one and nothing is migrated again (restart_not_cut_off,
#               restart_no_migration).
#   corrupt     settings.tres is garbage text,
#   wrong_type  settings.tres is a valid resource that is not an RSSettings,
#   truncated   settings.tres is the upgrade_v3 file cut off between two
#               properties (Godot's loader accepts it; RSSettings.is_cut_off):
#               the save block is on, a backup copy exists with the same bytes,
#               the config window shows the warning ("incomplete (cut off)" for
#               truncated only), and the debounced save, the
#               close-request save and a direct save are all refused with the
#               file unchanged. truncated also cuts a freshly saved temp file
#               in the middle of its lines (mid_line_cuts, see
#               _check_mid_line_cuts): each cut fails to load or loads as cut
#               off; the parse errors Godot logs for them are expected.
# RSO_UPGRADE_DATA_DIR is the data folder settings.ini points at.
#
# Byte-level checks of the other files (settings.ini, auth.conf,
# encryption_key.cfg, cursor, backup) are done by the wrapper after Godot exits.
#
# Prints one "UPGRADE <name> OK|FAIL <detail>" line per check, then UPGRADE_OK
# (exit 0) or UPGRADE_FAIL (exit 1). Run it through the wrapper only:
#   tests/run_upgrade.sh <godot> upgrade_preserve
#   tests/run_upgrade.sh <godot> upgrade_turn_stream_off
#   tests/run_upgrade.sh <godot> upgrade_newer_keys
#   tests/run_upgrade.sh <godot> upgrade_truncated
#
# Offline: the overlay is never started here (no "Save & Start Overlay"), so
# RSTwitcher.start never runs, and the fixture keeps the relay (empty
# nivek_relay_url) and auto_connect off, so nothing is blanked in memory (that
# would be written by the forced saves). (The fixture's blank redirect_url used
# to keep Twitch off too; since M3 Task 2 a blank one means
# RSSettings.TWITCH_REDIRECT_URL_DEFAULT, so the fixture's Twitch setup is now
# complete: twitch_zero_setup_* checks.) The zero-setup checks stub the sign-in
# and the account lookup (RSTwitcher.authorize_hook / current_user_hook). The relay env vars are unset and its
# nivek_relay.env cache is pinned empty, as in tests/test_isolation.gd.
extends Node

const Isolation := preload("res://tests/test_isolation.gd")
const FIXTURE_SETTINGS := "res://tests/fixtures/upgrade_v1/data/settings.tres"
## Case turn_stream_off_migrate: upgrade_v1 plus the pre-rename Turn Stream Off keys.
const FIXTURE_SETTINGS_V2 := "res://tests/fixtures/upgrade_v2/data/settings.tres"
## Case newer_keys: upgrade_v1 plus the end markers and keys from a newer version.
const FIXTURE_SETTINGS_V3 := "res://tests/fixtures/upgrade_v3/data/settings.tres"
const BOOT_TIMEOUT_S := 20.0
const CASES: Array[String] = ["preserve", "restart", "turn_stream_off_migrate", "newer_keys", "corrupt", "wrong_type", "truncated"]
## Cases that run _check_preserve (the others but restart run _check_blocked).
const PRESERVE_CASES: Array[String] = ["preserve", "turn_stream_off_migrate", "newer_keys"]
## Keys RSSettings doesn't declare, written into the upgrade_v3 fixture as a
## newer version could (case newer_keys): kept on load, written back on save.
const NEWER_KEYS: Array[String] = ["newer_version_note", "newer_version_list", "newer_version_map", "newer_version_count"]
## "Effects volume" the preserve case saves and the restart case must load
## (tests/run_upgrade.sh greps settings.tres for it too).
const RESTART_EFFECTS_VOLUME := 37
# Slots volume the preserve case saves (with the slots sound off).
const RESTART_SLOTS_VOLUME := 45
## What preserve writes on top of the fixture (restart checks them).
const PRESERVE_THANKS_MIN_BITS := 9
const PRESERVE_DISCORD := "https://discord.gg/fixtureUpgrade"
## OBS overlay scene name the preserve case saves through the config drawer
## (the restart case must load it; the other OBS names stay defaults).
const PRESERVE_OBS_SCENE := "Fixture Upgrade Scene"
## Fixture keys whose RSSettings field was removed on purpose. Old settings.tres
## files still contain them; they are ignored on load and dropped on save. Every
## other fixture key must still round-trip.
## - max_messages_in_chat: meant for the on-screen chat panel but never used;
##   removed in M1.5, the panel itself in issue #108 (chat_panel_removed).
## - shut_down_stream_reward_enabled: the "Shut down stream" channel-point
##   reward toggle; Turn Stream Off is the Bits Power-up only now (ROADMAP.md).
##   Only formats from upgrade_v2 on hold it (RETIRED_KEYS_FROM_V2).
const RETIRED_KEYS: Array[String] = ["max_messages_in_chat", "shut_down_stream_reward_enabled"]
## Retired keys the upgrade_v1 format never had: retired_key_in_fixture only
## requires them in the upgrade_v2 fixture (case turn_stream_off_migrate). They
## are still checked as gone from RSSettings and dropped from disk in every case.
const RETIRED_KEYS_FROM_V2: Array[String] = ["shut_down_stream_reward_enabled"]

## Dummy credentials the preserve case types into the Twitch credentials
## drawer (never real ones); the fixture's are entered back afterwards.
const PRESERVE_TWITCH_CLIENT_ID := "upgrade-twitch-client-id-not-real"
const PRESERVE_TWITCH_CLIENT_SECRET := "upgrade-twitch-client-secret-not-real"

var _failures := 0
var _count := 0
var _case := ""
var _leak_logger := LeakLogger.new()


## Keeps every message and error logged in this process (any thread), so the
## preserve case can check that no credential value was ever logged.
class LeakLogger extends Logger:
	var _mutex := Mutex.new()
	var _lines: PackedStringArray = []

	func _log_message(message: String, _error: bool) -> void:
		_mutex.lock()
		_lines.append(message)
		_mutex.unlock()

	func _log_error(function: String, file: String, _line: int, code: String, rationale: String,
			_editor_notify: bool, _error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		_mutex.lock()
		_lines.append("%s %s %s %s" % [file, function, code, rationale])
		_mutex.unlock()

	## Number of logged lines that contain any of `values` (empty ones ignored).
	func count_containing(values: Array) -> int:
		var n := 0
		_mutex.lock()
		for line: String in _lines:
			for v: Variant in values:
				if not str(v).is_empty() and line.contains(str(v)):
					n += 1
		_mutex.unlock()
		return n


func _ready() -> void:
	# RSBoot is repairing the import cache and restarting (or failing): this
	# process only exits. The restarted process runs the checks.
	var boot: Node = get_node_or_null(^"/root/RSBoot")
	if boot != null and boot.get(&"boot_ok") == false:
		return
	OS.add_logger(_leak_logger)
	_case = OS.get_environment("RSO_UPGRADE_CASE")
	print("UPGRADE case=%s" % _case)
	# Everything up to the first await runs before RS starts the relay (one
	# frame from now, RSMain.start_everything).
	for key in Isolation.RELAY_ENV_VARS:
		OS.unset_environment(key)
	RS.child_entered_tree.connect(func(node: Node) -> void:
		if node is RSNivekRelay:
			node._env_cache = {}
			node._env_loaded = true
	)
	var started := [false]
	RS.all_started.connect(func(): started[0] = true, CONNECT_ONE_SHOT)
	_report("isolated", Isolation.is_isolated(), "user data dir '%s' is not inside RSO_SMOKE_DATA_DIR; use tests/run_upgrade.sh" % OS.get_user_data_dir())
	_report("clean_checkout", not FileAccess.file_exists("res://nivek_relay.env"), "res://nivek_relay.env exists; use a checkout without it")
	_report("case", _case in CASES, "RSO_UPGRADE_CASE must be one of %s" % [CASES])
	if _failures > 0:
		_finish()
		return
	_run.call_deferred(started)


func _run(started: Array) -> void:
	var booted: bool = await _until(func(): return started[0], BOOT_TIMEOUT_S)
	_report("boot", booted, "RS.all_started not emitted within %.0f s" % BOOT_TIMEOUT_S)
	if not booted:
		_finish()
		return
	await _frames(2)
	var relay: RSNivekRelay = RS.nivek_relay
	var inert: bool = relay != null and not relay.is_enabled() and relay._ws == null \
		and not RS.twitcher.is_ready and not RS.twitcher.is_connected_to_twitch
	_report("network_inert", inert, "relay or Twitch started")
	var expected_dir := OS.get_environment("RSO_UPGRADE_DATA_DIR")
	_report("data_dir_from_settings_ini", _same_path(RSSettings.data_dir, expected_dir),
		"RSSettings.data_dir='%s' expected '%s'" % [RSSettings.data_dir, expected_dir])
	if _case in PRESERVE_CASES:
		await _check_preserve()
	elif _case == "restart":
		_check_restart()
	else:
		await _check_blocked()
	_finish()


## Interactions tab toggles (RSSettings): Effects on by default, Power-ups off.
const INTERACTIONS_EFFECT_KEYS: Array[String] = ["beans_effect_enabled", "grenades_effect_enabled",
	"fart_effect_enabled", "cheer_effect_enabled"]
const INTERACTIONS_POWER_UP_KEYS: Array[String] = ["mullion_beanz_power_up_enabled", "jumpscare_enabled"]


## True when `r` holds the Interactions defaults (none of the keys in the
## fixture, Effects true, Power-ups false, kevin_channel_extras as in the
## fixture) and, with a config window `wc`, its toggles show them.
func _interactions_defaults_ok(r: RSSettings, wc: RSWinConfig, expected: Dictionary) -> bool:
	if r == null:
		return false
	for key: String in INTERACTIONS_EFFECT_KEYS + INTERACTIONS_POWER_UP_KEYS:
		if expected.has(key):
			return false
	for key: String in INTERACTIONS_EFFECT_KEYS:
		if r.get(key) != true:
			return false
	for key: String in INTERACTIONS_POWER_UP_KEYS:
		if r.get(key) != false:
			return false
	if r.kevin_channel_extras != (expected.get("kevin_channel_extras", false) == true):
		return false
	if wc != null:
		var toggles: Dictionary = wc.interactions_toggles()
		for key: String in INTERACTIONS_EFFECT_KEYS + INTERACTIONS_POWER_UP_KEYS:
			var ck: CheckButton = toggles.get(StringName(key), null)
			if ck == null or ck.button_pressed != (r.get(key) == true):
				return false
		if wc.ck_kevin_channel_extras.button_pressed != r.kevin_channel_extras:
			return false
	return true


## "key=value ..." for the Interactions toggles (booleans only, no secrets).
func _interactions_state(r: RSSettings, wc: RSWinConfig) -> String:
	if r == null:
		return "<not loaded>"
	var parts: PackedStringArray = []
	for key: String in INTERACTIONS_EFFECT_KEYS + INTERACTIONS_POWER_UP_KEYS + ["kevin_channel_extras"]:
		parts.append("%s=%s" % [key, r.get(key)])
	if wc != null:
		var toggles: Dictionary = wc.interactions_toggles()
		for key: String in INTERACTIONS_EFFECT_KEYS + INTERACTIONS_POWER_UP_KEYS:
			var ck: CheckButton = toggles.get(StringName(key), null)
			parts.append("toggle_%s=%s" % [key, ck.button_pressed if ck != null else "missing"])
	return " ".join(parts)


func _check_preserve() -> void:
	var fixture := _fixture_values()
	var migrate: bool = _case == "turn_stream_off_migrate"
	# Split the fixture into retired keys (checked separately below) and the
	# keys that must keep their value. Renamed keys must keep their value under
	# the new name.
	var expected := fixture.duplicate()
	var retired: Dictionary = {}
	for key in RETIRED_KEYS:
		if expected.has(key):
			retired[key] = expected[key]
			expected.erase(key)
	var renamed: Dictionary = {} # old key -> new key, for the ones in the fixture
	for old_key: StringName in RSSettings.LEGACY_RENAMED_KEYS:
		if expected.has(String(old_key)):
			var new_key: String = String(RSSettings.LEGACY_RENAMED_KEYS[old_key])
			renamed[String(old_key)] = new_key
			expected[new_key] = expected[String(old_key)]
			expected.erase(String(old_key))
	_report("fixture_parsed", expected.size() >= 15 and expected.has("client_secret") and (not migrate or renamed.size() >= 1),
		"parsed %d keys (%d renamed) from %s" % [fixture.size(), renamed.size(), _fixture_path()])
	var loader: RSLoader = RS.loader
	_report("save_not_blocked", not loader.is_settings_save_blocked(), loader.settings_save_block_reason)
	# The staged file (with the retired keys) loaded as RSSettings and was not
	# treated as unreadable.
	_report("not_quarantined", RS.settings is RSSettings and not loader.settings_quarantined and not loader.last_load_unreadable,
		"settings=%s quarantined=%s unreadable=%s" % [RS.settings, loader.settings_quarantined, loader.last_load_unreadable])
	# Not taken for a cut-off file: upgrade_v1/v2 have no end markers (older
	# format), upgrade_v3 has both and is staged with CRLF line endings and no
	# final newline (newer_keys).
	_report("not_cut_off", not loader.last_load_cut_off and not loader.settings_cut_off and not RS.settings.is_cut_off(),
		"last_load_cut_off=%s settings_cut_off=%s is_cut_off=%s" % [loader.last_load_cut_off, loader.settings_cut_off, RS.settings.is_cut_off()])
	_check_migration_backup(migrate)
	# Keys from a newer version (upgrade_v3 only) are kept in file order; the
	# retired and renamed keys are not kept as unknown keys.
	var unknown: PackedStringArray = RS.settings.unknown_keys()
	if _case == "newer_keys":
		var newer_bad := _diff(RS.settings, _subset(expected, NEWER_KEYS))
		_report("newer_keys_loaded", unknown == PackedStringArray(NEWER_KEYS) and newer_bad.is_empty(),
			"unknown_keys=[%s] differs: %s" % [", ".join(unknown), ", ".join(newer_bad)])
	else:
		_report("no_unknown_keys", unknown.is_empty(), "unknown_keys=[%s]" % ", ".join(unknown))
	_check_retired_loaded(retired)
	# The fixture is from a version with the on-screen chat panel (issue #108):
	# the panel is gone, while the chat notifications toggle, a separate feature,
	# keeps its saved value.
	var panel_gone: bool = not ("pnl_chat" in RS) and RS.get_node_or_null(^"%pnl_chat") == null
	var notif_kept: bool = expected.has("chat_notifications_enabled") \
		and RS.settings.chat_notifications_enabled == expected["chat_notifications_enabled"]
	_report("chat_panel_removed", panel_gone and retired.has("max_messages_in_chat") and notif_kept,
		"panel_gone=%s old_key_in_fixture=%s chat_notifications_kept=%s" % [
		panel_gone, retired.has("max_messages_in_chat"), notif_kept])
	var mem_bad := _diff(RS.settings, expected)
	_report("loaded_in_memory", mem_bad.is_empty(), "differs: %s" % ", ".join(mem_bad))
	# The streamer's identity from nivek's ready frame (RSMain.apply_relay_identity,
	# what the relay's broadcaster_identity_received calls) never replaces the
	# fixture's saved broadcaster_id / broadcaster_name, from another account
	# or the same one, and changes no other value.
	var saves_id0: int = loader.settings_saves_ok
	var filled_other: bool = RS.apply_relay_identity("999000999", "rso_upgrade_other")
	var filled_same: bool = RS.apply_relay_identity(str(expected.get("broadcaster_id", "")), "rso_upgrade_other")
	var id_bad := _diff(RS.settings, expected)
	_report("relay_identity_keeps_saved", not filled_other and not filled_same and id_bad.is_empty() \
		and loader.settings_saves_ok == saves_id0,
		"filled_other=%s filled_same=%s saved=%s differs: %s" % [filled_other, filled_same,
		loader.settings_saves_ok != saves_id0, ", ".join(id_bad)])

	# The #48 symptom: the config window showed an empty token field.
	var wc: RSWinConfig = RS.win_config
	var token_shown: bool = wc.ln_device_token.text == str(expected.get("nivek_device_token", "?"))
	_report("ui_token_field", token_shown, "device token field does not show the fixture token (length %d)" % wc.ln_device_token.text.length())
	_report("ui_broadcaster", wc.lb_twitch_login.text.contains(str(expected.get("broadcaster_name", "?"))), "lb_twitch_login='%s'" % wc.lb_twitch_login.text)
	_report("ui_no_warning", wc.lb_settings_warning != null and not wc.lb_settings_warning.visible, "settings warning is visible")
	# discord_url is newer than the fixture format and not in it: it loads as
	# the default (the formerly hard-coded link) and the field shows it.
	var discord_default: bool = not expected.has("discord_url") \
		and RS.settings.discord_url == RSSettings.DISCORD_URL_DEFAULT \
		and wc.ln_discord_url.text == RSSettings.DISCORD_URL_DEFAULT
	_report("discord_url_default", discord_default, "fixture_has_key=%s discord_url='%s' field='%s'" % [
		expected.has("discord_url"), RS.settings.discord_url, wc.ln_discord_url.text])
	# The OBS scene / source names are newer than the fixture format: each loads
	# as its default and its config field shows it.
	var obs_bad: PackedStringArray = []
	for key: StringName in RSSettings.OBS_NAME_DEFAULTS:
		var want: String = RSSettings.OBS_NAME_DEFAULTS[key]
		var ln: LineEdit = wc.obs_name_edits.get(key)
		if expected.has(String(key)) or str(RS.settings.get(key)) != want or ln == null or ln.text != want:
			obs_bad.append(String(key))
	_report("obs_names_default", obs_bad.is_empty() and wc.obs_name_edits.size() == RSSettings.OBS_NAME_DEFAULTS.size(),
		"not default: %s" % ", ".join(obs_bad))
	# roulette_widget_enabled is newer than the fixture format and not in it: it
	# loads as the default (on) and the config toggle shows it.
	var roulette_default: bool = not expected.has("roulette_widget_enabled") \
		and RS.settings.roulette_widget_enabled == true and wc.ck_roulette_widget.button_pressed
	_report("roulette_widget_default", roulette_default, "fixture_has_key=%s roulette_widget_enabled=%s toggle=%s" % [
		expected.has("roulette_widget_enabled"), RS.settings.roulette_widget_enabled, wc.ck_roulette_widget.button_pressed])
	# Custom media (M5) is newer than the fixture format and not in it: the
	# copyright agreement loads off and the registry empty (no migration), and
	# nothing creates the media folder at launch, neither the old
	# user://custom_media/ nor custom_media/ in the fixture's data folder. The
	# store follows the data folder from settings.ini (like settings.tres) and,
	# with no old media to move, runs no background move.
	var cm_data_root := RSSettings.data_dir.path_join(RS.CustomMediaStore.FOLDER_NAME)
	var cm_follows: bool = RS.CustomMediaStore.same_path(RS.custom_media.root, RS.CustomMediaStore.root_for_data_dir(RSSettings.data_dir)) \
		and RS.custom_media.legacy_root.is_empty() and not RS.custom_media.is_busy()
	var cm_default: bool = not expected.has("custom_media_copyright_agreed") and not expected.has("custom_media_entries") \
		and RS.settings.custom_media_copyright_agreed == false and RS.settings.custom_media_entries.is_empty() \
		and not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(RS.CustomMediaStore.DEFAULT_ROOT)) \
		and not DirAccess.dir_exists_absolute(cm_data_root) and cm_follows
	_report("custom_media_defaults", cm_default, "fixture_has_keys=%s agreed=%s entries=%d media_folder_exists=%s data_folder_media_exists=%s root_follows_data_dir=%s(%s)" % [
		expected.has("custom_media_copyright_agreed") or expected.has("custom_media_entries"),
		RS.settings.custom_media_copyright_agreed, RS.settings.custom_media_entries.size(),
		DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(RS.CustomMediaStore.DEFAULT_ROOT)),
		DirAccess.dir_exists_absolute(cm_data_root), cm_follows, RS.custom_media.root])
	# effects_volume_percent is newer than the fixture format and not in it: it
	# loads as 100 % (as loud as before), the slider shows it and the Effects bus
	# was applied at 0 dB; the Notifications bus is at 0 dB too.
	var fx_default: bool = not expected.has("effects_volume_percent") \
		and not FileAccess.get_file_as_string(_fixture_path()).contains("effects_volume_percent") \
		and RS.settings.effects_volume_percent == 100
	_report("effects_volume_default", fx_default and _effects_volume_applied(100),
		"fixture_has_key=%s effects_volume_percent=%s %s" % [expected.has("effects_volume_percent"),
		RS.settings.effects_volume_percent, _effects_volume_state()])
	# The slots sound settings are newer than the fixture format and not in it:
	# on at 100 %, i.e. the level the slots always had. The jackpot tiers follow
	# from the spin's symbols, so an old file gets them without any key.
	var fixture_text := FileAccess.get_file_as_string(_fixture_path())
	var ss_absent: bool = not fixture_text.contains("slots_sound_enabled") and not fixture_text.contains("slots_volume_percent")
	var ss_level: bool = is_equal_approx(RSSlots.slots_sfx_db(RS.settings.slots_volume_percent), RSSlots.SLOTS_SFX_VOLUME_DB)
	var tiers_ok: bool = RSSlots.slots_tier(PackedStringArray(["seven", "seven", "seven"])) == RSSlots.SLOTS_TIER_JACKPOT \
		and RSSlots.slots_tier(PackedStringArray(["star", "star", "star"])) == RSSlots.SLOTS_TIER_WIN
	_report("slots_sound_default", ss_absent and _slots_sound_shown(true, 100) and ss_level and tiers_ok,
		"fixture_lacks_keys=%s usual_level=%s jackpot_tiers=%s %s" % [ss_absent, ss_level, tiers_ok, _slots_sound_state()])
	# thanks_position is newer than the fixture format and not in it: the old
	# file puts the banner at the default bottom_center, and the position option
	# selects it under its US-spelled label. The stored value is the preset key
	# (never the label text), so the label's spelling change needs no migration.
	var opt := wc.opt_thanks_position
	var thanks_default: bool = not expected.has("thanks_position") \
		and RS.settings.thanks_position == RSThanks.PRESET_BOTTOM_CENTER \
		and opt != null and opt.selected == RSThanks.PRESETS.find(RSThanks.PRESET_BOTTOM_CENTER) \
		and opt.get_item_text(opt.selected) == "Bottom center"
	_report("thanks_position_default", thanks_default, "fixture_has_key=%s thanks_position='%s' selected=%d label='%s'" % [
		expected.has("thanks_position"), RS.settings.thanks_position, opt.selected if opt else -1,
		opt.get_item_text(opt.selected) if opt and opt.selected >= 0 else ""])

	# The thanks banner's slots / rewards toggles are newer than the fixture
	# format and not in it: both load on and the config toggles show it.
	var credits_default: bool = not expected.has("thanks_slots_enabled") and not expected.has("thanks_redemptions_enabled") \
		and RS.settings.thanks_slots_enabled and RS.settings.thanks_redemptions_enabled \
		and wc.ck_thanks_slots.button_pressed and wc.ck_thanks_redemptions.button_pressed
	_report("thanks_credits_default", credits_default, "slots=%s/%s redemptions=%s/%s (setting/toggle)" % [
		RS.settings.thanks_slots_enabled, wc.ck_thanks_slots.button_pressed,
		RS.settings.thanks_redemptions_enabled, wc.ck_thanks_redemptions.button_pressed])

	# The fixture's OBS WebSocket values show in the config window's drawer
	# (collapsed, password field secret), and OBS is not connected (the overlay
	# was not started). Booleans only in the details: no values are printed.
	var obs_fields: bool = wc.ln_obs_host.text == str(expected.get("obs_websocket_url", "?")) \
		and wc.ln_obs_port.text == str(expected.get("obs_websocket_port", "?")) \
		and wc.ln_obs_password.text == str(expected.get("obs_websocket_password", "?")) \
		and wc.ln_obs_password.secret and not wc.is_obs_drawer_open()
	var obs_idle: bool = not RS.no_obs_ws.has_socket() and RS.no_obs_ws.connect_attempts == 0
	if migrate:
		# The pre-rename keys: the Power-up toggle's old key (true) loads into
		# turn_stream_off_power_up_enabled and the toggle shows it; the old key
		# was recorded as migrated. The retired reward toggle's key (true in the
		# fixture) is ignored: no such setting or config toggle any more, and it
		# is not a migrated (renamed) key either.
		var pu_on: bool = renamed.get("stream_blackout_bits_enabled", "") == "turn_stream_off_power_up_enabled" \
			and expected.get("turn_stream_off_power_up_enabled") == true \
			and RS.settings.turn_stream_off_power_up_enabled == true and wc.ck_turn_stream_off_power_up.button_pressed \
			and RS.settings.migrated_keys.has("stream_blackout_bits_enabled")
		var reward_retired: bool = retired.get("shut_down_stream_reward_enabled") == true \
			and not ("ck_shut_down_stream_reward" in wc) \
			and not RS.settings.migrated_keys.has("shut_down_stream_reward_enabled")
		_report("turn_stream_off_migrated", pu_on and reward_retired and obs_fields and obs_idle,
			"power_up_toggle_migrated_on=%s reward_toggle_retired=%s obs_fields_shown=%s obs_not_connected=%s" % [
			pu_on, reward_retired, obs_fields, obs_idle])
	else:
		# The Turn Stream Off toggle is newer than the fixture: it loads as false,
		# even though the fixture has kevin_channel_extras = true (it is not a
		# Kevin extra), and nothing is migrated.
		var tso_off: bool = not expected.has("turn_stream_off_power_up_enabled") \
			and RS.settings.turn_stream_off_power_up_enabled == false \
			and not wc.ck_turn_stream_off_power_up.button_pressed \
			and RS.settings.migrated_keys.is_empty()
		_report("turn_stream_off_defaults", tso_off and obs_fields and obs_idle,
			"toggles_off=%s obs_fields_shown=%s obs_not_connected=%s" % [tso_off, obs_fields, obs_idle])

	# The Interactions tab toggles are newer than both fixture formats and not in
	# them: the Effects toggles (beans / grenades / fart / cheer) load ON, so an
	# upgraded install keeps those effects, and the Power-up toggles ("A mullion
	# beanz", Jumpscare) load OFF even though the fixture has
	# kevin_channel_extras = true (they are not Kevin extras any more; nothing
	# is copied from the extras, nothing migrated). The config toggles show it.
	_report("interactions_toggles_default", _interactions_defaults_ok(RS.settings, wc, expected),
		"%s" % _interactions_state(RS.settings, wc))
	# "Share diagnostics" (opt-in log upload) is newer than both fixture formats
	# and not in them: it loads off, the config toggle shows it off, "Send
	# diagnostics" is disabled and no report was attempted at boot.
	var diag: RSDiagnostics = RS.diagnostics
	var diag_off: bool = not expected.has("share_diagnostics_enabled") and RS.settings.share_diagnostics_enabled == false \
		and wc.ck_share_diagnostics != null and not wc.ck_share_diagnostics.button_pressed \
		and wc.btn_send_diagnostics != null and wc.btn_send_diagnostics.disabled \
		and diag != null and diag.request_attempts == 0
	_report("share_diagnostics_default", diag_off, "setting=%s toggle=%s button_disabled=%s attempts=%s" % [
		RS.settings.share_diagnostics_enabled,
		wc.ck_share_diagnostics.button_pressed if wc.ck_share_diagnostics != null else "missing",
		wc.btn_send_diagnostics.disabled if wc.btn_send_diagnostics != null else "missing",
		diag.request_attempts if diag != null else "missing"])

	var path := RSSettings.get_settings_filepath()
	var saves0: int = loader.settings_saves_ok
	# Real debounced save, through a UI handler. thanks_min_bits is newer than
	# the fixture format and not in it: it proves the file was rewritten and
	# that new fields sit next to the old ones. The Effects volume slider is
	# moved in the same burst (the restart case loads it back).
	# The slider is moved the way a mouse drag does (drag_started, value
	# changes, drag_ended): exactly one preview sound, on release, at the new
	# level on the Effects bus; none while dragging.
	wc._on_sp_thanks_min_bits_changed(7)
	var previews: Array[int] = []
	var preview_db: Array[float] = []
	var fx_bus := AudioServer.get_bus_index(RSSfx.EFFECTS_BUS)
	var rec := func(pct: int) -> void:
		previews.append(pct)
		preview_db.append(AudioServer.get_bus_volume_db(fx_bus))
	wc.effects_volume_previewed.connect(rec)
	wc.sl_effects_volume.drag_started.emit()
	wc.sl_effects_volume.value = 90
	wc.sl_effects_volume.value = RESTART_EFFECTS_VOLUME
	await _wait(RSWinConfig.EFFECTS_VOLUME_PREVIEW_SETTLE_S + 0.2)
	var none_while_dragging: bool = previews.is_empty()
	wc.sl_effects_volume.drag_ended.emit(true)
	var one_on_release: bool = previews.size() == 1 and previews[0] == RESTART_EFFECTS_VOLUME and preview_db.size() == 1 \
		and is_equal_approx(preview_db[0], RSSfx.effects_db_for(RESTART_EFFECTS_VOLUME)) \
		and wc.sfx_effects_volume_preview.bus == RSSfx.EFFECTS_BUS
	wc.effects_volume_previewed.disconnect(rec)
	_report("effects_volume_release_preview", none_while_dragging and one_on_release,
		"none_while_dragging=%s previews=%s db=%s" % [none_while_dragging, previews, preview_db])
	var fx_live: bool = RS.settings.effects_volume_percent == RESTART_EFFECTS_VOLUME \
		and _effects_volume_applied(RESTART_EFFECTS_VOLUME)
	# The slots sound controls, in the same burst (restart loads them back).
	wc.ck_slots_sound.button_pressed = false
	wc.sl_slots_volume.value = RESTART_SLOTS_VOLUME
	var pending: bool = RS._settings_dirty
	await _wait(RS.SETTINGS_SAVE_DELAY_S + 0.5)
	var flushed: bool = not RS._settings_dirty
	var after_debounce := _reload(path)
	var bad1 := _diff(after_debounce, expected)
	var new_field1: bool = after_debounce != null and after_debounce.thanks_min_bits == 7
	_report("debounced_save_preserves", pending and flushed and new_field1 and bad1.is_empty(),
		"pending=%s flushed=%s new_field_written=%s differs: %s" % [pending, flushed, new_field1, ", ".join(bad1)])
	var fx_saved: bool = after_debounce != null and after_debounce.effects_volume_percent == RESTART_EFFECTS_VOLUME
	_report("effects_volume_saved", fx_live and fx_saved and bad1.is_empty(),
		"applied_live=%s on_disk=%s other_values_differ: %s %s" % [fx_live,
		str(after_debounce.effects_volume_percent) if after_debounce != null else "<no file>", ", ".join(bad1), _effects_volume_state()])
	var ss_saved: bool = after_debounce != null and after_debounce.slots_sound_enabled == false \
		and after_debounce.slots_volume_percent == RESTART_SLOTS_VOLUME
	_report("slots_sound_saved", ss_saved and _slots_sound_shown(false, RESTART_SLOTS_VOLUME) and bad1.is_empty(),
		"on_disk=%s other_values_differ: %s %s" % [ss_saved, ", ".join(bad1), _slots_sound_state()])
	_report("retired_keys_dropped_debounced", _retired_on_disk(path).is_empty(), "still on disk: %s" % ", ".join(_retired_on_disk(path)))

	# Close-request save (window X / Alt+F4 path), invoked on RS directly so
	# the test keeps running.
	wc._on_sp_thanks_min_bits_changed(PRESERVE_THANKS_MIN_BITS)
	wc.ck_thanks_redemptions.button_pressed = false # the restart case loads it back
	RS.notification(NOTIFICATION_WM_CLOSE_REQUEST)
	var flushed2: bool = not RS._settings_dirty
	var after_close := _reload(path)
	var bad2 := _diff(after_close, expected)
	var new_field2: bool = after_close != null and after_close.thanks_min_bits == PRESERVE_THANKS_MIN_BITS
	_report("close_request_save_preserves", flushed2 and new_field2 and bad2.is_empty(),
		"flushed=%s new_field_written=%s differs: %s" % [flushed2, new_field2, ", ".join(bad2)])
	_report("thanks_credits_saved", after_close != null and after_close.thanks_slots_enabled \
		and not after_close.thanks_redemptions_enabled and bad2.is_empty(),
		"slots on and redemptions off not on disk, or other values differ: %s" % ", ".join(bad2))
	_report("retired_keys_dropped_close", _retired_on_disk(path).is_empty(), "still on disk: %s" % ", ".join(_retired_on_disk(path)))
	# The Discord invite field (Enter): written next to every fixture value.
	wc.ln_discord_url.text = PRESERVE_DISCORD
	wc.apply_discord_url()
	var after_discord := _reload(path)
	var bad3 := _diff(after_discord, expected)
	var discord_written: bool = after_discord != null and after_discord.discord_url == PRESERVE_DISCORD
	_report("discord_url_save_preserves", discord_written and bad3.is_empty(),
		"discord_url_written=%s differs: %s" % [discord_written, ", ".join(bad3)])
	# The Effects volume survived the two later saves (what the restart loads).
	var fx_kept: bool = after_discord != null and after_discord.effects_volume_percent == RESTART_EFFECTS_VOLUME
	_report("effects_volume_kept", fx_kept, "effects_volume_percent on disk=%s" % [
		str(after_discord.effects_volume_percent) if after_discord != null else "<no file>"])
	# The custom media fields kept their defaults through three real saves, so
	# the saver wrote no line for them: an old file gains nothing it didn't hold.
	var cm_text := FileAccess.get_file_as_string(path)
	_report("custom_media_not_written", not cm_text.is_empty() and not cm_text.contains("custom_media"),
		"settings.tres holds a custom_media key after saving defaults")
	# Same for the OBS names: three saves wrote none of them.
	var obs_written: PackedStringArray = []
	for key: StringName in RSSettings.OBS_NAME_DEFAULTS:
		if cm_text.contains("\n%s = " % key):
			obs_written.append(String(key))
	_report("obs_names_not_written", not cm_text.is_empty() and obs_written.is_empty(),
		"written while default: %s" % ", ".join(obs_written))
	# One OBS name saved through the drawer (Enter): written next to every
	# fixture value; the other names stay defaults and unwritten.
	(wc.obs_name_edits[&"obs_overlay_scene"] as LineEdit).text = PRESERVE_OBS_SCENE
	wc.apply_obs_name_fields()
	var after_obs := _reload(path)
	var bad_obs := _diff(after_obs, expected)
	var obs_text := FileAccess.get_file_as_string(path)
	var obs_saved: bool = after_obs != null and after_obs.obs_overlay_scene == PRESERVE_OBS_SCENE \
		and after_obs.obs_brb_source == RSSettings.OBS_NAME_DEFAULTS[&"obs_brb_source"] \
		and not obs_text.contains("\nobs_brb_source = ")
	_report("obs_name_save_preserves", obs_saved and bad_obs.is_empty(),
		"scene_written=%s differs: %s" % [obs_saved, ", ".join(bad_obs)])
	if migrate:
		# The rewritten file holds the new key (true), not the old one. It is
		# also in `expected`, so _diff above already compared every save. The
		# retired reward key is gone (retired_keys_dropped_* above and below).
		var text := FileAccess.get_file_as_string(path)
		var new_on_disk: bool = after_discord != null and after_discord.turn_stream_off_power_up_enabled == true \
			and text.contains("\nturn_stream_off_power_up_enabled = true")
		var old_gone: bool = true
		for old_key: String in renamed:
			old_gone = old_gone and not text.contains("\n%s = " % old_key)
		_report("turn_stream_off_saved_migrated", new_on_disk and old_gone,
			"new_key_on_disk=%s old_key_dropped=%s" % [new_on_disk, old_gone])
	else:
		# The rewritten file still has the Turn Stream Off toggle off.
		var tso_disk: bool = after_discord != null and after_discord.turn_stream_off_power_up_enabled == false
		_report("turn_stream_off_saved_off", tso_disk, "toggle off on disk after the saves=%s" % tso_disk)
	_report("retired_keys_dropped_discord", _retired_on_disk(path).is_empty(), "still on disk: %s" % ", ".join(_retired_on_disk(path)))
	# The rewritten file still has the Interactions defaults (Effects on,
	# Power-ups off) and kevin_channel_extras as the fixture had it.
	_report("interactions_toggles_saved", _interactions_defaults_ok(after_discord, null, expected),
		"on disk after the saves: %s" % _interactions_state(after_discord, null))
	# Still off on disk after the saves, and the key is not written while it
	# holds its default (an untouched file gains no line).
	var diag_disk: bool = after_discord != null and after_discord.share_diagnostics_enabled == false \
		and not FileAccess.get_file_as_string(path).contains("share_diagnostics_enabled")
	_report("share_diagnostics_saved_off", diag_disk, "off on disk and key not written=%s" % diag_disk)
	# After all three saves the banner position read back from disk is still
	# bottom_center (written or left at its default, either way the same place).
	var pos_on_disk: String = after_discord.thanks_position if after_discord != null else "<not loaded>"
	_report("thanks_position_save_preserves", pos_on_disk == RSThanks.PRESET_BOTTOM_CENTER \
		and RS.settings.thanks_position == RSThanks.PRESET_BOTTOM_CENTER,
		"on_disk='%s' in_memory='%s'" % [pos_on_disk, RS.settings.thanks_position])
	var forgotten0: int = RS.twitcher.sign_ins_forgotten
	_check_twitch_credentials_drawer(path, expected)
	await _check_twitch_zero_setup(path, expected, forgotten0)
	_check_saved_markers(path, expected)
	_report("no_tmp_left", not FileAccess.file_exists(path.get_basename() + ".tmp.tres"), "settings.tmp.tres left behind")
	# All three saves above went through tmp + rename. Boot-time saves are not counted.
	var saves: int = loader.settings_saves_ok - saves0
	_report("saves_moved", saves >= 3, "%d save(s) moved the temp file over settings.tres, expected >= 3" % saves)
	print("UPGRADE saves_ok=%d" % saves)


## The Twitch app credentials drawer on the upgraded data (preserve and
## turn_stream_off_migrate): the fixture's credentials load into it, blank
## fields keep them, new dummy ones save (Enter) next to every other fixture
## value unchanged, then the fixture's are entered back, so the file ends as
## the wrapper expects. Nothing logged so far contains any of the values.
## Details print booleans and key names only.
func _check_twitch_credentials_drawer(path: String, expected: Dictionary) -> void:
	var wc: RSWinConfig = RS.win_config
	var fixture_id: String = str(expected.get("client_id", ""))
	var fixture_secret: String = str(expected.get("client_secret", ""))
	var loaded: bool = not fixture_id.is_empty() and not fixture_secret.is_empty() \
		and not wc.is_twitch_credentials_drawer_open() and wc.ln_twitch_client_id.text == fixture_id \
		and wc.ln_twitch_client_secret.secret and wc.ln_twitch_client_secret.text.is_empty() \
		and wc.has_saved_twitch_secret() \
		and wc.ln_twitch_client_secret.placeholder_text == RSWinConfig.TWITCH_SECRET_SAVED_PLACEHOLDER
	_report("twitch_credentials_loaded", loaded, "fixture credentials not shown as saved in the drawer (id_field_matches=%s secret_field_blank=%s secret=%s collapsed=%s)" % [
		wc.ln_twitch_client_id.text == fixture_id, wc.ln_twitch_client_secret.text.is_empty(),
		wc.ln_twitch_client_secret.secret, not wc.is_twitch_credentials_drawer_open()])

	# Blank fields: nothing changes.
	wc.ln_twitch_client_id.text = ""
	wc.ln_twitch_client_secret.text = ""
	wc.apply_twitch_credentials()
	var bad_blank := _diff(_reload(path), expected)
	_report("twitch_credentials_blank_keeps", bad_blank.is_empty(), "differs: %s" % ", ".join(bad_blank))

	# New credentials: written, every other fixture value kept.
	wc.ln_twitch_client_id.text = PRESERVE_TWITCH_CLIENT_ID
	wc.ln_twitch_client_secret.text = PRESERVE_TWITCH_CLIENT_SECRET
	wc.apply_twitch_credentials()
	var expected_new := expected.duplicate()
	expected_new["client_id"] = PRESERVE_TWITCH_CLIENT_ID
	expected_new["client_secret"] = PRESERVE_TWITCH_CLIENT_SECRET
	var after_new := _reload(path)
	var bad_new := _diff(after_new, expected_new)
	_report("twitch_credentials_save_preserves", bad_new.is_empty() and wc.ln_twitch_client_secret.text.is_empty(),
		"differs: %s" % ", ".join(bad_new))

	# The fixture's credentials entered back.
	wc.ln_twitch_client_id.text = fixture_id
	wc.ln_twitch_client_secret.text = fixture_secret
	wc.apply_twitch_credentials()
	var bad_back := _diff(_reload(path), expected)
	_report("twitch_credentials_restored", bad_back.is_empty(), "differs: %s" % ", ".join(bad_back))

	var leaks: int = _leak_logger.count_containing([fixture_id, fixture_secret,
		PRESERVE_TWITCH_CLIENT_ID, PRESERVE_TWITCH_CLIENT_SECRET])
	_report("twitch_credentials_not_logged", leaks == 0, "%d logged line(s) contain a credential value" % leaks)


## Zero hand-editing of Twitch settings on the upgraded data (M3 Task 2), right
## after _check_twitch_credentials_drawer (which changed the client ID to a
## dummy and back: `forgotten0` is RSTwitcher.sign_ins_forgotten before it).
## Details print booleans and key names only.
func _check_twitch_zero_setup(path: String, expected: Dictionary, forgotten0: int) -> void:
	var s: RSSettings = RS.settings
	var tw: RSTwitcher = RS.twitcher
	var wc: RSWinConfig = RS.win_config
	var text := FileAccess.get_file_as_string(path)
	# redirect_url: not in the fixture, loads blank, means the default, never written.
	var redirect_ok: bool = not expected.has("redirect_url") and s.redirect_url.is_empty() \
		and s.effective_redirect_url() == RSSettings.TWITCH_REDIRECT_URL_DEFAULT \
		and not text.contains("\nredirect_url = ") \
		and wc.ln_twitch_redirect_url != null and wc.ln_twitch_redirect_url.text == RSSettings.TWITCH_REDIRECT_URL_DEFAULT
	_report("twitch_zero_setup_redirect_default", redirect_ok,
		"fixture_has_key=%s blank_in_memory=%s effective_is_default=%s written_to_disk=%s drawer_shows_it=%s" % [
		expected.has("redirect_url"), s.redirect_url.is_empty(),
		s.effective_redirect_url() == RSSettings.TWITCH_REDIRECT_URL_DEFAULT, text.contains("\nredirect_url = "),
		wc.ln_twitch_redirect_url != null and wc.ln_twitch_redirect_url.text == RSSettings.TWITCH_REDIRECT_URL_DEFAULT])
	# The fixture's Twitch setup is now complete without editing settings.tres.
	var setup_ok: bool = s.is_twitch_app_setup() and s.is_twitcher_setup() \
		and RSTwitcher.start_skip_reason(s, false).is_empty()
	_report("twitch_zero_setup_complete", setup_ok, "app_setup=%s twitcher_setup=%s start_skip_reason_empty=%s" % [
		s.is_twitch_app_setup(), s.is_twitcher_setup(), RSTwitcher.start_skip_reason(s, false).is_empty()])

	# A (stubbed) sign-in never replaces the saved broadcaster: no lookup made.
	var lookups := [0]
	tw.authorize_hook = func() -> bool: return true
	tw.current_user_hook = func() -> Dictionary:
		lookups[0] += 1
		return {"id": "999999999", "login": "upgrade_other_account"}
	var signed: bool = await tw.authorize()
	tw.authorize_hook = Callable()
	tw.current_user_hook = Callable()
	tw.is_authorized = false
	tw.last_connect_error = ""
	var bad_bc := _diff(_reload(path), expected)
	var bc_ok: bool = signed and lookups[0] == 0 \
		and s.broadcaster_id == str(expected.get("broadcaster_id", "?")) \
		and s.broadcaster_name == str(expected.get("broadcaster_name", "?")) and bad_bc.is_empty()
	_report("twitch_zero_setup_broadcaster_kept", bc_ok, "signed_in=%s lookups=%d id_kept=%s name_kept=%s differs: %s" % [
		signed, lookups[0], s.broadcaster_id == str(expected.get("broadcaster_id", "?")),
		s.broadcaster_name == str(expected.get("broadcaster_name", "?")), ", ".join(bad_bc)])

	# The drawer check's two client ID changes each cleared the saved sign-in and
	# reached Twitcher at once (the fixture's ID is in OAuthSetting now).
	var setting: OAuthSetting = tw.auth.oauth_setting
	var fixture_id: String = str(expected.get("client_id", ""))
	var fixture_secret: String = str(expected.get("client_secret", ""))
	var switch_ok: bool = tw.sign_ins_forgotten == forgotten0 + 2 and setting.client_id == fixture_id \
		and setting.get_client_secret() == fixture_secret
	_report("twitch_zero_setup_client_switch", switch_ok, "sign_ins_cleared=%d (want 2) oauth_setting_has_fixture_app=%s" % [
		tw.sign_ins_forgotten - forgotten0, setting.client_id == fixture_id])

	# "Forget saved" clears the application in memory at once (no restart),
	# then the fixture's credentials are entered back.
	wc.forget_twitch_credentials()
	wc.apply_twitch_credentials()
	var cleared: bool = s.client_id.is_empty() and s.client_secret.is_empty() \
		and setting.client_id.is_empty() and setting.client_secret.is_empty()
	wc.ln_twitch_client_id.text = fixture_id
	wc.ln_twitch_client_secret.text = fixture_secret
	wc.apply_twitch_credentials()
	var bad_back := _diff(_reload(path), expected)
	var back: bool = bad_back.is_empty() and setting.client_id == fixture_id and tw.sign_ins_forgotten == forgotten0 + 4
	_report("twitch_zero_setup_forget_in_memory", cleared and back, "cleared_at_once=%s restored=%s differs: %s" % [
		cleared, back, ", ".join(bad_back)])
	var leaks: int = _leak_logger.count_containing([fixture_id, fixture_secret])
	_report("twitch_zero_setup_not_logged", leaks == 0, "%d logged line(s) contain a credential value" % leaks)


## Backup before a migration save (RSLoader.backup_settings_before_migration):
## with renamed keys (`migrate`) exactly one "settings.tres.pre-migration-*"
## copy with the fixture's bytes, next to settings.tres, and saving not blocked;
## without them no such copy at all.
func _check_migration_backup(migrate: bool) -> void:
	var loader: RSLoader = RS.loader
	var settings_path := RSSettings.get_settings_filepath()
	var prefix := settings_path.get_file() + ".pre-migration-"
	var copies := _files_with_prefix(settings_path.get_base_dir(), prefix)
	var bk: String = loader.settings_migration_backup_path
	if migrate:
		var ok: bool = not bk.is_empty() and _same_path(bk.get_base_dir(), settings_path.get_base_dir()) \
			and bk.get_file().begins_with(prefix) \
			and FileAccess.get_file_as_bytes(bk) == FileAccess.get_file_as_bytes(_fixture_path()) \
			and copies.size() == 1 and not loader.settings_migration_backup_failed
		_report("migration_backup", ok, "backup='%s' copies=%d failed=%s" % [bk, copies.size(), loader.settings_migration_backup_failed])
	else:
		_report("no_migration_backup", bk.is_empty() and copies.is_empty() and not loader.settings_migration_backup_failed,
			"backup='%s' copies=%d" % [bk, copies.size()])


## The file the saves above left: settings_file_begin right after the script
## line, settings_file_end the very last line (after the kept unknown keys),
## and (newer_keys) every newer key still there with its fixture value.
func _check_saved_markers(path: String, expected: Dictionary) -> void:
	var lines := _resource_lines(FileAccess.get_file_as_string(path))
	var begin_ok: bool = lines.size() >= 2 and lines[0].begins_with("script = ") and lines[1] == "settings_file_begin = true"
	var end_ok: bool = lines.size() >= 3 and lines[lines.size() - 1] == "%s = true" % RSSettings.FILE_END_KEY
	_report("saved_end_markers", begin_ok and end_ok, "begin_marker_second_line=%s end_marker_last_line=%s" % [begin_ok, end_ok])
	if _case == "newer_keys":
		var disk := _reload(path)
		var bad := _diff(disk, _subset(expected, NEWER_KEYS))
		var text := FileAccess.get_file_as_string(path)
		var kept: bool = bad.is_empty() and disk != null and disk.unknown_keys() == PackedStringArray(NEWER_KEYS) \
			and text.contains("\nnewer_version_count = 12345\n")
		_report("newer_keys_saved", kept, "differs: %s unknown_keys_on_reload=[%s]" % [
			", ".join(bad), ", ".join(disk.unknown_keys()) if disk != null else "<not loaded>"])


func _check_blocked() -> void:
	var loader: RSLoader = RS.loader
	var path := RSSettings.get_settings_filepath()
	var at_boot := FileAccess.get_file_as_bytes(path)
	_report("unreadable_detected", loader.settings_quarantined, "settings.tres was not quarantined as unreadable")
	# Cut off (truncated: the upgrade_v3 file cut between two properties, which
	# Godot's loader accepts) or really unreadable (corrupt, wrong_type).
	var want_cut: bool = _case == "truncated"
	_report("cut_off_detected" if want_cut else "not_cut_off", loader.settings_cut_off == want_cut and loader.last_load_cut_off == want_cut,
		"settings_cut_off=%s last_load_cut_off=%s" % [loader.settings_cut_off, loader.last_load_cut_off])
	_report("save_blocked", loader.is_settings_save_blocked(), "no save block")
	var backup: String = loader.settings_backup_path
	var backup_ok: bool = not backup.is_empty() and backup.get_base_dir() == path.get_base_dir() \
		and backup.get_file().begins_with("settings.tres.unreadable-") \
		and FileAccess.get_file_as_bytes(backup) == at_boot
	_report("backup_copy", backup_ok, "backup='%s'" % backup)
	var wc: RSWinConfig = RS.win_config
	var warn: Label = wc.lb_settings_warning
	var warn_ok: bool = warn != null and warn.visible and warn.text.contains(path) \
		and (backup.is_empty() or warn.text.contains(backup)) \
		and warn.text.contains("incomplete (cut off)") == want_cut
	_report("ui_warning", warn_ok, "warning label missing, hidden or without the paths")

	var refused0: int = loader.settings_saves_refused
	# Debounced save after a UI change.
	wc._on_sp_thanks_min_bits_changed(7)
	await _wait(RS.SETTINGS_SAVE_DELAY_S + 0.5)
	var refused_debounce: bool = loader.settings_saves_refused == refused0 + 1 and RS._settings_dirty
	_report("debounced_save_refused", refused_debounce, "refused=%d (was %d) dirty=%s" % [loader.settings_saves_refused, refused0, RS._settings_dirty])
	# Close-request save.
	RS.notification(NOTIFICATION_WM_CLOSE_REQUEST)
	_report("close_request_save_refused", loader.settings_saves_refused == refused0 + 2, "refused=%d" % loader.settings_saves_refused)
	# Direct save (what RS.quit(), Save & Start Overlay / Save & Return and the
	# device token field call).
	RS.save_settings()
	_report("direct_save_refused", loader.settings_saves_refused == refused0 + 3, "refused=%d" % loader.settings_saves_refused)
	_report("file_unchanged", FileAccess.get_file_as_bytes(path) == at_boot, "settings.tres changed")
	_report("no_tmp_written", not FileAccess.file_exists(path.get_basename() + ".tmp.tres"), "settings.tmp.tres was written")
	print("UPGRADE saves_refused=%d" % loader.settings_saves_refused)
	if want_cut:
		_check_mid_line_cuts()


## Case truncated: cuts in the middle of a line of a freshly saved settings file
## (RSSettings.is_cut_off). Most of them make Godot's loader log a parse error
## (a cut after the "=", inside a number, a string or the end marker's "true"),
## so they are checked here: the wrappers fail a boot only on SCRIPT ERROR
## lines, and these are engine errors (upgrade_corrupt logs the same kind). The
## smoke test (settings_cut_off_detection) fails a feature on any error with a
## GDScript backtrace, so it keeps only the cuts that load without one (line
## boundaries, inside a key). An RSSettings with a few dummy non-default values
## is saved to a temp file in user:// (the throwaway dir); each line from the
## one after the begin marker to the end marker is cut inside its key, right
## after the "=", right after "= ", in the middle of its value and before its
## last character, and the end marker's line also after each of its
## characters. Every cut must fail to load or load as cut off, never as a
## complete file; at least one of each must occur. RS.settings and
## settings.tres are not touched; the temp files are removed.
func _check_mid_line_cuts() -> void:
	const MARK_BITS := 4321
	const MARK_ID := "upgrade-cut-client-id-not-real"
	var full_path := ProjectSettings.globalize_path("user://upgrade_cut_probe_full.tres")
	var probe_path := ProjectSettings.globalize_path("user://upgrade_cut_probe.tres")
	var src := RSSettings.new()
	src.thanks_min_bits = MARK_BITS
	src.kevin_channel_extras = true
	src.cheer_reward_title = "Upgrade Cut Cheer"
	src.obs_websocket_port = 4466
	src.client_id = MARK_ID
	src.redirect_port = 7272
	var saved: bool = ResourceSaver.save(src, full_path) == OK
	var text := FileAccess.get_file_as_string(full_path) if saved else ""
	var lines: PackedStringArray = text.split("\n")
	var begin_i: int = lines.find("settings_file_begin = true")
	var end_line := "%s = true" % RSSettings.FILE_END_KEY
	var end_i: int = lines.find(end_line)
	if not (saved and begin_i > 0 and end_i > begin_i):
		DirAccess.remove_absolute(full_path)
		_report("mid_line_cuts", false, "probe file not saved as expected: saved=%s begin_line=%d end_line=%d" % [saved, begin_i, end_i])
		return
	# The first k lines, each with its newline, then `piece`.
	var cut := func(k: int, piece: String) -> String:
		return "\n".join(lines.slice(0, k)) + "\n" + piece
	var probes: Array[String] = []
	for k in range(begin_i + 1, end_i + 1):
		var line: String = lines[k]
		var eq: int = line.find(" = ")
		var at := {}
		if eq > 1:
			at[int(eq * 0.5)] = true
			at[eq + 2] = true
			at[eq + 3] = true
			at[eq + 3 + int((line.length() - eq - 3) * 0.5)] = true
		at[line.length() - 1] = true
		if k == end_i:
			for p in range(1, line.length()):
				at[p] = true
		for p: int in at:
			if p > 0 and p < line.length():
				probes.append(cut.call(k, line.substr(0, p)))
	var bad := PackedStringArray()
	var cut_off := 0
	var unreadable := 0
	for i in probes.size():
		var f := FileAccess.open(probe_path, FileAccess.WRITE)
		if f == null:
			bad.append("probe_%d_not_written" % i)
			continue
		f.store_string(probes[i])
		f.close()
		var res: Resource = ResourceLoader.load(probe_path, "", ResourceLoader.CACHE_MODE_IGNORE)
		if res == null:
			unreadable += 1
		elif res is RSSettings and (res as RSSettings).is_cut_off():
			cut_off += 1
		else:
			var s := res as RSSettings
			bad.append("probe_%d->%s" % [i, "other" if s == null \
				else ("ok" if s.thanks_min_bits == MARK_BITS and s.client_id == MARK_ID and s.redirect_port == 7272 else "ok_partial")])
	DirAccess.remove_absolute(full_path)
	DirAccess.remove_absolute(probe_path)
	var cleaned: bool = not FileAccess.file_exists(full_path) and not FileAccess.file_exists(probe_path)
	_report("mid_line_cuts", bad.is_empty() and cut_off > 0 and unreadable > 0 and cleaned,
		"wrong: [%s] cuts=%d cut_off=%d unreadable=%d cleaned=%s" % [", ".join(bad), probes.size(), cut_off, unreadable, cleaned])


## Second boot on what a preserve-like case saved (tests/run_upgrade.sh runs it
## right after preserve, turn_stream_off_migrate and newer_keys, without
## restaging): the saved values are loaded and
## the Effects volume is applied at boot. Nothing is saved here.
func _check_restart() -> void:
	var fixture := _fixture_values()
	var expected := fixture.duplicate()
	for key in RETIRED_KEYS:
		expected.erase(key)
	var loader: RSLoader = RS.loader
	_report("restart_save_not_blocked", not loader.is_settings_save_blocked(), loader.settings_save_block_reason)
	var bad := _diff(RS.settings, expected)
	_report("restart_fixture_values", bad.is_empty(), "differs: %s" % ", ".join(bad))
	var s: RSSettings = RS.settings
	var preserve_ok: bool = s.thanks_min_bits == PRESERVE_THANKS_MIN_BITS and s.discord_url == PRESERVE_DISCORD
	_report("restart_preserve_values", preserve_ok, "thanks_min_bits=%d discord_url_is_preserve_value=%s" % [
		s.thanks_min_bits, s.discord_url == PRESERVE_DISCORD])
	_report("restart_thanks_credits", s.thanks_slots_enabled and not s.thanks_redemptions_enabled \
		and RS.win_config.ck_thanks_slots.button_pressed and not RS.win_config.ck_thanks_redemptions.button_pressed,
		"slots=%s redemptions=%s" % [s.thanks_slots_enabled, s.thanks_redemptions_enabled])
	var obs_ok: bool = s.obs_overlay_scene == PRESERVE_OBS_SCENE \
		and s.obs_mic_input == RSSettings.OBS_NAME_DEFAULTS[&"obs_mic_input"]
	_report("restart_obs_names", obs_ok, "overlay_scene_is_preserve_value=%s mic_input_is_default=%s" % [
		s.obs_overlay_scene == PRESERVE_OBS_SCENE, s.obs_mic_input == RSSettings.OBS_NAME_DEFAULTS[&"obs_mic_input"]])
	var fx_ok: bool = s.effects_volume_percent == RESTART_EFFECTS_VOLUME and _effects_volume_applied(RESTART_EFFECTS_VOLUME)
	_report("restart_effects_volume", fx_ok, "effects_volume_percent=%d %s" % [s.effects_volume_percent, _effects_volume_state()])
	_report("restart_slots_sound", _slots_sound_shown(false, RESTART_SLOTS_VOLUME), _slots_sound_state())
	# The file the first boot saved (with both end markers) is not taken for a
	# cut-off one, and holds the renamed keys under their new names already, so
	# nothing is migrated or backed up again.
	var not_cut: bool = not loader.last_load_cut_off and not loader.settings_quarantined and not s.is_cut_off()
	var no_migration: bool = s.migrated_keys.is_empty() and loader.settings_migration_backup_path.is_empty()
	_report("restart_not_cut_off", not_cut, "last_load_cut_off=%s quarantined=%s" % [loader.last_load_cut_off, loader.settings_quarantined])
	_report("restart_no_migration", no_migration, "migrated_keys=[%s] backup='%s'" % [
		", ".join(s.migrated_keys), loader.settings_migration_backup_path])


## The slots sound settings are `on` / `pct` and the config row shows them.
func _slots_sound_shown(on: bool, pct: int) -> bool:
	var wc: RSWinConfig = RS.win_config
	return RS.settings.slots_sound_enabled == on and RS.settings.slots_volume_percent == pct \
		and wc.ck_slots_sound != null and wc.ck_slots_sound.button_pressed == on \
		and roundi(wc.sl_slots_volume.value) == pct \
		and wc.lb_slots_volume_value.text == RSWinConfig.effects_volume_text(pct)


func _slots_sound_state() -> String:
	var wc: RSWinConfig = RS.win_config
	if wc.ck_slots_sound == null:
		return "controls missing"
	return "enabled=%s volume=%d toggle=%s slider=%s readout='%s'" % [RS.settings.slots_sound_enabled,
		RS.settings.slots_volume_percent, wc.ck_slots_sound.button_pressed, wc.sl_slots_volume.value,
		wc.lb_slots_volume_value.text]


## The "Effects volume" `pct` is in effect: slider and readout show it, the
## Effects bus is at RSSfx.effects_db_for(pct) (muted only at 0), and the
## Notifications bus is untouched (0 dB, not muted).
func _effects_volume_applied(pct: int) -> bool:
	var wc: RSWinConfig = RS.win_config
	var fx := AudioServer.get_bus_index(RSSfx.EFFECTS_BUS)
	var nt := AudioServer.get_bus_index(RSSfx.NOTIFICATIONS_BUS)
	if wc.sl_effects_volume == null or fx == -1 or nt == -1:
		return false
	return roundi(wc.sl_effects_volume.value) == pct \
		and wc.lb_effects_volume_value.text == RSWinConfig.effects_volume_text(pct) \
		and RSSfx.effects_volume_percent == pct \
		and is_equal_approx(AudioServer.get_bus_volume_db(fx), RSSfx.effects_db_for(pct)) \
		and AudioServer.is_bus_mute(fx) == (pct == 0) \
		and is_equal_approx(AudioServer.get_bus_volume_db(nt), 0.0) and not AudioServer.is_bus_mute(nt)


func _effects_volume_state() -> String:
	var wc: RSWinConfig = RS.win_config
	var fx := AudioServer.get_bus_index(RSSfx.EFFECTS_BUS)
	var nt := AudioServer.get_bus_index(RSSfx.NOTIFICATIONS_BUS)
	return "slider=%s readout='%s' effects_bus=%s notifications_bus=%s" % [
		str(wc.sl_effects_volume.value) if wc.sl_effects_volume != null else "<none>",
		wc.lb_effects_volume_value.text if wc.lb_effects_volume_value != null else "<none>",
		("%.2f dB mute=%s" % [AudioServer.get_bus_volume_db(fx), AudioServer.is_bus_mute(fx)]) if fx != -1 else "<missing>",
		("%.2f dB mute=%s" % [AudioServer.get_bus_volume_db(nt), AudioServer.is_bus_mute(nt)]) if nt != -1 else "<missing>"]


## Retired keys: each is in the fixture (the old-format proof; keys in
## RETIRED_KEYS_FROM_V2 only in the upgrade_v2 one), absent from RSSettings
## (script and loaded instance), and the file loaded anyway. One
## "UPGRADE retired_key <name> ..." line per key names it in the log.
func _check_retired_loaded(retired: Dictionary) -> void:
	var script_props: Dictionary = {}
	var script: Script = RSSettings
	for p: Dictionary in script.get_script_property_list():
		script_props[p.name] = true
	for key in RETIRED_KEYS:
		var in_fixture: bool = retired.has(key)
		var gone: bool = not script_props.has(key) and not (key in RS.settings) and RS.settings.get(key) == null
		print("UPGRADE retired_key %s fixture_value=%s in_fixture=%s gone_from_RSSettings=%s loaded_as_RSSettings=%s (ignored on load, not compared)" % [
			key, retired.get(key, "<absent>"), in_fixture, gone, RS.settings is RSSettings])
		if _case == "turn_stream_off_migrate" or not RETIRED_KEYS_FROM_V2.has(key):
			_report("retired_key_in_fixture", in_fixture, "%s is not in %s; keep it there as the old-format proof" % [key, _fixture_path()])
		_report("retired_key_gone", gone, "%s is still a property of RSSettings" % key)


## Retired keys still written in the file at `path`.
func _retired_on_disk(path: String) -> PackedStringArray:
	var out := PackedStringArray()
	var text := FileAccess.get_file_as_string(path)
	for key in RETIRED_KEYS:
		if text.contains("\n%s = " % key):
			out.append(key)
	return out


# ============================== helpers =======================================
## The repo copy of the settings.tres this case staged.
func _fixture_path() -> String:
	if _case == "turn_stream_off_migrate":
		return FIXTURE_SETTINGS_V2
	if _case == "newer_keys":
		return FIXTURE_SETTINGS_V3
	return FIXTURE_SETTINGS


## key -> value for every property in the fixture's [resource] section (the
## pristine copy in the repo, not the staged one).
func _fixture_values() -> Dictionary:
	var out: Dictionary = {}
	var in_resource := false
	for raw: String in FileAccess.get_file_as_string(_fixture_path()).split("\n"):
		var line := raw.strip_edges()
		if line.begins_with("["):
			in_resource = line == "[resource]"
			continue
		var eq := line.find(" = ")
		if not in_resource or eq < 0:
			continue
		var key := line.substr(0, eq)
		if key != "script":
			out[key] = str_to_var(line.substr(eq + 3))
	return out


## The entries of `d` whose key is in `keys`.
func _subset(d: Dictionary, keys: Array[String]) -> Dictionary:
	var out: Dictionary = {}
	for key: String in keys:
		if d.has(key):
			out[key] = d[key]
		else:
			out[key] = "<missing from the fixture>"
	return out


## Property lines of a saved .tres's [resource] section (blank lines and
## "; comments" skipped, CR stripped).
func _resource_lines(text: String) -> PackedStringArray:
	var out := PackedStringArray()
	var in_resource := false
	for raw: String in text.split("\n"):
		var line := raw.strip_edges()
		if line.begins_with("["):
			in_resource = line == "[resource]"
			continue
		if in_resource and not line.is_empty() and not line.begins_with(";"):
			out.append(line)
	return out


## File names in `dir` that begin with `prefix`.
func _files_with_prefix(dir: String, prefix: String) -> PackedStringArray:
	var out := PackedStringArray()
	var da := DirAccess.open(dir)
	if da == null:
		return out
	for f: String in da.get_files():
		if f.begins_with(prefix):
			out.append(f)
	return out


## Keys whose value in `s` differs from `expected` (names only, no values).
func _diff(s: RSSettings, expected: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	if s == null:
		out.append("<settings.tres did not load as RSSettings>")
		return out
	for key: String in expected:
		if not _same(s.get(key), expected[key]):
			out.append(key)
	return out


func _same(a: Variant, b: Variant) -> bool:
	if a is Array and b is Array:
		if a.size() != b.size():
			return false
		for i in a.size():
			if not _same(a[i], b[i]):
				return false
		return true
	if typeof(a) == TYPE_FLOAT or typeof(b) == TYPE_FLOAT:
		return typeof(a) in [TYPE_FLOAT, TYPE_INT] and typeof(b) in [TYPE_FLOAT, TYPE_INT] \
			and is_equal_approx(float(a), float(b))
	if (a is String or a is StringName) and (b is String or b is StringName):
		return String(a) == String(b)
	return typeof(a) == typeof(b) and a == b


func _same_path(a: String, b: String) -> bool:
	var x := a.replace("\\", "/").trim_suffix("/")
	var y := b.replace("\\", "/").trim_suffix("/")
	if OS.get_name() == "Windows":
		return not y.is_empty() and x.to_lower() == y.to_lower()
	return not y.is_empty() and x == y


## settings.tres as it is on disk now (bypasses the resource cache).
func _reload(path: String) -> RSSettings:
	var res: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	return res as RSSettings


func _until(cond: Callable, timeout_s: float) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if cond.call():
			return true
		await get_tree().process_frame
	return cond.call()


func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


func _report(check: String, ok: bool, detail: String = "") -> void:
	_count += 1
	if not ok:
		_failures += 1
	print("UPGRADE %s %s %s" % [check, "OK" if ok else "FAIL", "" if ok else detail])


func _finish() -> void:
	if _failures == 0 and _count > 0:
		print("UPGRADE summary: %d checks OK (case %s)" % [_count, _case])
		print("UPGRADE_OK")
		get_tree().quit(0)
	else:
		print("UPGRADE summary: %d of %d checks FAILED (case %s)" % [_failures, _count, _case])
		print("UPGRADE_FAIL")
		get_tree().quit(1)
