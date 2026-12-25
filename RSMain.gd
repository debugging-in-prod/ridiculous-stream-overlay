# ================== #
#      RSMain.gd     #
# ================== #
# Singleton "RS"

extends Control
class_name RSMain

@onready var debug_view: Control = %debug_view

var globals := RSGlobals.new()
var settings := RSSettings.new()
static var _log: RSLog = RSLog.new(&"RSMain")

# Modules
@onready var mouse_tracker: RSMouseTracker = %RSMouseTracker
@onready var mouse_pass: Node = %RSMousePass
@onready var loader: RSLoader = %RSLoader
@onready var user_mng: RSUserMng = %RSUserMng
@onready var no_obs_ws: NoOBSWS = %NoOBSWS
@onready var shoutout_mng: RSShoutoutMng = %RSShoutoutMng
@onready var custom: RSCustom = %RSCustom
@onready var vetting: RSVetting = %RSVetting
@onready var display: RSDisplay = %RSDisplay
@onready var summary_mng: RSSummaryMng = %RSSummaryMng
# Created in code (not scene nodes). nivek_relay: every event and chat command.
# twitch_api: everything the overlay does on Twitch, through nivek.
var nivek_relay: RSNivekRelay
var twitch_api: RSTwitchApi
# Image downloads (RSLoader).
var http: RSHttpClient
# Created in code under Modules (not scene nodes): split out of RSCustom, which
# keeps forwarders to them (RS.custom.cheer(), RS.custom.slots_runs, ...).
var event_alerts: RSEventAlerts
var cheer: RSCheer
var slots: RSSlots
# "Hydration Check" reward: the screen fills with water and drains (RSHydration).
var hydration: RSHydration
# Roulette wheel widget for the relay's "roulette" spins (RSRoulette).
var roulette: RSRoulette
# Viewer credit banner for cheers, power-ups and extension purchases (RSThanks).
var thanks: RSThanks
# Group goal bar for the relay's "goal" / "goal_unlocked" frames (RSGoalBar).
var goal_bar: RSGoalBar
# The goal as last received, its contributors and the streamer's title / reward
# edits, kept on disk (RSGoalStore). Read at launch, follows the relay from Start.
var goal_store: RSGoalStore
# Goal unlock effects ("chaos" bundle / celebration) and the top contributor
# thank-you, hooked to RSGoalBar.unlock_moment (RSGoalUnlock).
var goal_unlock: RSGoalUnlock
# Chat activity temperature strip for the relay's "chat_activity" frames
# (classes/RSChatTemp.gd, no class_name, so it is preloaded).
const ChatTemp := preload("res://classes/RSChatTemp.gd")
var chat_temp: ChatTemp
# Opt-in diagnostics upload (RSDiagnostics). Created in start_everything(); it
# sends nothing unless RSSettings.share_diagnostics_enabled is on: once from
# _start_sources(), or from the config window's "Send diagnostics" button.
var diagnostics: RSDiagnostics

# Control nodes
@onready var btn_floating_menu: RSFloatingMenu = %btn_floating_menu
@onready var manadono_snow: ColorRect = %manadono_snow

# Panels
@onready var pnl_notifications: PanelContainer = %pnl_notifications
@onready var pnl_settings: RSPnlSettings = %pnl_settings
@onready var pnl_summary: PnlSummary = %pnl_summary
@onready var win_config: RSWinConfig = %win_config
@onready var alert_scene: RSAlertOverlay = %alert_scene
@onready var physic_scene: RSPhysicsScene = %physics_scene

var wheel_of_random: RSWheelOfRandom

## Local custom media store (M5, classes/RSCustomMedia.gd; no class_name, so
## it is preloaded): sounds and videos the streamer adds, copied into
## <data folder>/custom_media/ (user://custom_media/ without a custom data
## folder in settings.ini) and never uploaded. Bound to RS.settings (registry
## and copyright agreement); saves through save_settings() after every import or
## remove (wired in _ready, with use_data_dir and the one-time move of media
## an older version left in user://custom_media/, _start_custom_media). Opens no
## connection and receives no events, and creates no folder unless there is
## media to move or an import, so it is not a source for the startup rule.
## Stopped in _exit_tree (a copy in flight is cancelled and cleaned up).
const CustomMediaStore := preload("res://classes/RSCustomMedia.gd")
var custom_media: CustomMediaStore = CustomMediaStore.new()
## Plays custom media on the overlay (M5 Task 2, classes/RSCustomMediaPlayer.gd,
## no class_name): audio on the Effects bus, .ogv on its own CanvasLayer.
## Created in start_everything() under Modules. Opens no connection and
## receives no events (RSCustom's channel-point dispatch, started after Start,
## calls play_reward), so it is not a source for the startup rule.
const CustomMediaPlayer := preload("res://classes/RSCustomMediaPlayer.gd")
var custom_media_player: CustomMediaPlayer

# Debounced settings save (mark_settings_dirty). Created in code in _ready().
const SETTINGS_SAVE_DELAY_S := 0.75
var _settings_dirty := false
var _tmr_settings_save: Timer
# Set by load_settings() when settings.ini could not be read or its data_dir
# could not be used: settings.ini is then never written this session.
var _settings_ini_locked := false

@onready var pnls_to_start: Array[Control] = [
	pnl_settings,
	pnl_summary,
]


## Launch finished: scene tree and config window up. The relay and the event
## consumers are NOT started yet (that is overlay_activated, below).
signal all_started

# ============================ STARTUP RULE ====================================
# On launch the scene tree loads and only the config window is visible, but
# nothing that receives events or opens a connection is started: no nivek relay,
# no event consumers (custom, slots, goal bar, goal unlock, summary, shoutouts).
# RSTwitchApi exists but only sends when something asks it to. The main window is
# kept off screen
# (_hold_main_window: minimized on Windows/X11, no input on a Wayland layer
# surface) and draws nothing (_apply_overlay_render_gate); the config is its own
# native window (display/window/subwindows/embed_subwindows=false).
# The config window's primary button "Save & Start Overlay" saves the settings,
# closes the config and starts all of that once (_start_sources). The relay then
# connects and nivek replays every event after the saved cursor, so paid events
# that arrived before Start play once, after it. Once started nothing is gated.
# The X of that first config window quits the app (quit_from_config).
# Reopened mid-stream (floating menu "settings") the overlay keeps running; the
# primary button reads "Save & Return", and X returns to the overlay without
# saving (RSWinConfig.discard_unsaved).

## Emitted once, when the user starts the overlay (sources are started first).
signal overlay_activated
## False from launch until "Save & Start Overlay" (see above).
var overlay_active := false
## Tests only: when valid, quit_from_config() calls this instead of quitting.
var quit_hook: Callable = Callable()
# Root viewport canvas_cull_mask to restore when the overlay activates.
var _overlay_cull_mask_saved: int = -1

# How the main (root) window is kept off screen until Start. Godot 4.6 cannot
# hide or unmap the main window (Window.visible can't change on the root), so
# the closest the platform allows is used, see main_window_hold_for().
const HOLD_NONE := "none"
const HOLD_MINIMIZED := "minimized"
const HOLD_NO_INPUT := "no_input"
## The hold used this session (main_window_hold_for, set at launch).
var main_window_hold: String = HOLD_NONE
## True from launch until Start (_release_main_window). Never set again after.
var main_window_held := false

# ================================ INIT ========================================
# Audio buses (RSSfx): before any child enters the tree, so every scene player
# (rs_main.tscn and the scenes under it) and every player created later is
# checked: one on Master or an unknown bus goes to the Effects bus, which the
# "Effects volume" slider scales. Notification sounds name the Notifications
# bus in their .tscn and are left alone.
func _enter_tree() -> void:
	RSSfx.ensure_buses()
	if not get_tree().node_added.is_connected(RSSfx.assign_default_bus):
		get_tree().node_added.connect(RSSfx.assign_default_bus)


func _ready() -> void:
	# RSBoot (the first autoload) found a stale or missing import cache and is
	# repairing it and restarting, or quitting with an error: do nothing (no
	# settings load, no saves, no Twitch or relay).
	var boot: Node = get_node_or_null(^"/root/RSBoot")
	if boot != null and boot.get(&"boot_ok") == false:
		return
	print_rich("[color=]=================================== RIDICULOUS STREAM STARTED ===================================")
	# First, so the main window leaves the screen as early as scripts can act.
	_hold_main_window()
	_tmr_settings_save = Timer.new()
	_tmr_settings_save.name = &"tmr_settings_save"
	_tmr_settings_save.one_shot = true
	_tmr_settings_save.wait_time = SETTINGS_SAVE_DELAY_S
	_tmr_settings_save.process_mode = Node.PROCESS_MODE_ALWAYS
	_tmr_settings_save.timeout.connect(_flush_settings_save)
	add_child(_tmr_settings_save)
	load_settings()
	custom_media.persist = save_settings
	_start_custom_media()
	# The saved "Effects volume" (100 % for a settings.tres without the key).
	RSSfx.set_effects_volume(settings.effects_volume_percent)
	setup_mouse_passthrough()
	start_everything()


## Custom media follows the data folder (RSSettings.data_dir), like
## settings.tres. Media an older version stored in user://custom_media/ is moved
## there in the background (RSCustomMedia.start_migration; nothing happens when
## there is none or no custom data folder is set). Not while settings can't be
## saved this session: the move may have to rename registry entries, which must
## be saved before an old file is deleted. Until moved, files play from the old
## folder.
func _start_custom_media() -> void:
	custom_media.use_data_dir(RSSettings.data_dir)
	if loader.is_settings_save_blocked() or loader.last_load_unreadable:
		if not custom_media.legacy_root.is_empty():
			_log.w("Custom media: not moving media into the data folder this session (settings can't be saved); it keeps playing from the old folder")
		return
	custom_media.start_migration()


func _exit_tree() -> void:
	# A copy or migration still running on its thread: cancel it, wait for it
	# and remove partial copies (RSCustomMedia.shutdown).
	custom_media.shutdown()


func setup_mouse_passthrough():
	var ui_elements = get_all_control_nodes(self)
	for control: Control in ui_elements:
		control.add_to_group("UI")
	mouse_tracker.mouse_track_updated.connect(mouse_pass.set_click_through)
	debug_view.start()


func get_all_control_nodes(node_to_search: Node, found: Array[Control] = []) -> Array[Control]:
	for child in node_to_search.get_children():
		var is_blocking := false
		if child is Control:
			if child.mouse_filter == MOUSE_FILTER_STOP:
				found.append(child)
				is_blocking = true
		# if the current node doesn't blocks the mouse, search children recursive
		if child.get_child_count() > 0 and not is_blocking:
			var new_found_nodes = get_all_control_nodes(child, found)
			found.append_array(new_found_nodes)
	return found


func start_everything() -> void:
	await Engine.get_main_loop().process_frame

	btn_floating_menu.show()

	# The relay (nivek_relay.start) is NOT started here: see the STARTUP RULE
	# notes and _start_sources(). The node exists from launch so the config window
	# can show its token status. twitch_api opens nothing until it is asked to.
	nivek_relay = RSNivekRelay.new()
	nivek_relay.name = &"RSNivekRelay"
	add_child(nivek_relay)
	twitch_api = RSTwitchApi.new()
	twitch_api.name = &"RSTwitchApi"
	add_child(twitch_api)
	http = RSHttpClient.new()
	http.name = &"RSHttpClient"
	add_child(http)
	# Opens nothing until a report is sent (toggle on: at Start, or the button).
	diagnostics = RSDiagnostics.new()
	diagnostics.name = &"RSDiagnostics"
	add_child(diagnostics)
	user_mng.start()
	# Split out of RSCustom. Created before custom.start() so its forwarders
	# always resolve. custom / slots / roulette / goal_store / goal_bar / goal_unlock /
	# chat_temp are started with the sources in _start_sources(); cheer, hydration and thanks only load assets / log here.
	event_alerts = RSEventAlerts.new()
	event_alerts.name = &"RSEventAlerts"
	$Modules.add_child(event_alerts)
	cheer = RSCheer.new()
	cheer.name = &"RSCheer"
	$Modules.add_child(cheer)
	hydration = RSHydration.new()
	hydration.name = &"RSHydration"
	$Modules.add_child(hydration)
	slots = RSSlots.new()
	slots.name = &"RSSlots"
	$Modules.add_child(slots)
	roulette = RSRoulette.new()
	roulette.name = &"RSRoulette"
	$Modules.add_child(roulette)
	thanks = RSThanks.new()
	thanks.name = &"RSThanks"
	$Modules.add_child(thanks)
	goal_store = RSGoalStore.new()
	goal_store.load_state()
	goal_bar = RSGoalBar.new()
	goal_bar.name = &"RSGoalBar"
	$Modules.add_child(goal_bar)
	goal_unlock = RSGoalUnlock.new()
	goal_unlock.name = &"RSGoalUnlock"
	$Modules.add_child(goal_unlock)
	chat_temp = ChatTemp.new()
	chat_temp.name = &"RSChatTemp"
	$Modules.add_child(chat_temp)
	custom_media_player = CustomMediaPlayer.new()
	custom_media_player.name = &"RSCustomMediaPlayer"
	$Modules.add_child(custom_media_player)
	cheer.start()
	hydration.start()
	thanks.start()
	vetting.start()
	# noOBS temporarily disabled — leave the module wired but do not connect.
	# (obs_use_module defaults to true, so this must stay commented out.) The
	# Turn Stream Off uses its own connection path instead, started with the
	# sources and only while a Turn Stream Off toggle is on (_start_sources,
	# NoOBSWS.sync_turn_stream_off_connection).
	#if settings.obs_use_module:
		#no_obs_ws.start()
	btn_floating_menu.start()
	physic_scene.start()
	pnl_notifications.start()
	alert_scene.start()
	win_config.start()

	for pnl: Control in pnls_to_start:
		if pnl.has_method("start"):
			pnl.start()

	# Config-first: open showing the config menu on an ordinary window; apply the
	# transparent overlay on "Save & Start Overlay" / "Save & Return", and remove
	# it again whenever the config is reopened. X: quit before Start, back to the
	# overlay after. See enter_config_mode/enter_overlay_mode.
	win_config.close_requested.connect(_on_config_close_requested)
	# Boot window is 1920x1080 with a title bar (project.godot); on smaller
	# screens it overflowed. Shrink it to the usable screen area and center it,
	# and center the config window. Overlay mode resizes to full screen later.
	# A minimized main window is left alone: resizing it could restore it, and it
	# is only shown at Start, already resized to the screen by RSDisplay.start().
	if main_window_hold != HOLD_MINIMIZED:
		RSUtl.fit_and_center_window_to_display(get_window())
	# The config window is still hidden here (RSWinConfig._init): size it to its
	# content and center it first, so it is shown once at its final size. It must
	# not be resized while on screen at launch: that left a see-through strip
	# under its title bar on Wayland.
	win_config.fit_to_content()
	enter_config_mode()
	# Its decorations (X11/Windows title bar) are only known once shown: fit
	# again for them, as before (same size when the screen has room). Nothing to
	# do without decorations (Wayland reports none), so no resize there.
	# Its height is locked (RSWinConfig.lock_height): lifted for this one fit so
	# it can still shrink for the title bar on a small screen, then locked again
	# at the resulting height. Changing the limits alone never resizes it.
	if win_config.get_size_with_decorations() != win_config.size:
		win_config.unlock_height()
		RSUtl.fit_and_center_window_to_display(win_config)
		win_config.lock_height()

	all_started.emit()


# Starts the overlay: sets overlay_active, lifts the render gate and starts the
# sources once. Only ever goes true, see the STARTUP RULE notes at the top.
func _activate_overlay() -> void:
	if overlay_active:
		return
	overlay_active = true
	_apply_overlay_render_gate()
	_start_sources()
	_log.i("overlay started")
	overlay_activated.emit()


# Everything that receives events or opens a connection, started once when the
# user starts the overlay (never at launch). The relay goes first; the consumers
# bind to its signals in their own start(). Subs, gift batches, resubs and raids
# go through a small filter (_wire_sub_raids) and reach the consumers as
# RS.subscribed / RS.raided. The identity hook is wired before the relay
# connects, so the first ready frame can fill a blank broadcaster.
func _start_sources() -> void:
	if not nivek_relay.broadcaster_identity_received.is_connected(apply_relay_identity):
		nivek_relay.broadcaster_identity_received.connect(apply_relay_identity)
	nivek_relay.start()
	_wire_sub_raids()
	custom.start()
	slots.start()
	roulette.start()
	goal_store.start(nivek_relay)
	goal_bar.start()
	goal_unlock.start()
	chat_temp.start()
	shoutout_mng.start()
	summary_mng.start()
	# OBS WebSocket for Turn Stream Off: connects only if the Turn Stream Off
	# Power-up toggle is on (RSSettings.turn_stream_off_power_up_enabled) and
	# the OBS host/port are set.
	no_obs_ws.sync_turn_stream_off_connection()
	# One diagnostics report, only if "Share diagnostics" is on (opt-in).
	diagnostics.send_startup_report()


## The config window's X (close_requested). Before the overlay was started this
## is the first window at launch: quit the app. After that (config reopened
## mid-stream): back to the overlay, discarding what was not saved.
func _on_config_close_requested() -> void:
	if not overlay_active:
		_log.i("config window closed before the overlay was started: quitting")
		quit_from_config()
		return
	win_config.discard_unsaved()
	enter_overlay_mode()


## Quits from the first config window (nothing started yet). Like the main
## window's X (_notification): only pending debounced UI changes are written.
## Not RS.quit(): the summary was never loaded and must not be written.
func quit_from_config() -> void:
	_flush_settings_save()
	if quit_hook.is_valid():
		quit_hook.call()
		return
	get_tree().quit()


## Render gate: until the overlay is started the main window draws no 2D at all
## (canvas_cull_mask 0 culls every CanvasItem, CanvasLayers included), so even
## nodes created at launch (physics scene, notifications, panels) stay
## invisible. The config window is a native sub-window with its own viewport and
## is not affected. When it is embedded in this viewport instead (headless, or a
## platform without sub-windows) culling would hide it too, so the cull is
## skipped there; nothing event-driven runs before Start anyway.
func _apply_overlay_render_gate() -> void:
	var vp := get_viewport()
	if vp == null:
		return
	if overlay_active:
		if _overlay_cull_mask_saved != -1:
			vp.canvas_cull_mask = _overlay_cull_mask_saved
			_overlay_cull_mask_saved = -1
		return
	if win_config.is_embedded():
		return
	if _overlay_cull_mask_saved == -1:
		_overlay_cull_mask_saved = vp.canvas_cull_mask
	vp.canvas_cull_mask = 0


## True while the render gate hides the main window's 2D (see above).
func is_overlay_render_gated() -> bool:
	return _overlay_cull_mask_saved != -1


## How to keep the main window off screen before Start on this platform.
## Godot 4.6 has no hidden main window (the root Window's visibility can't be
## changed and the display server maps it at startup), so:
## - Windows, X11, macOS: minimized (off screen, a taskbar entry remains).
##   Restored at Start, and minimized again if the user restores it before.
## - Wayland with the layer-shell engine: a layer surface can't be minimized or
##   unmapped from a script, so it stays mapped but takes no input (empty input
##   region, RSMousePass.hold_no_input) and draws nothing (render gate).
## - Stock Wayland (an ordinary capture window): none. A minimized Wayland
##   window can't be restored by the app, so it stays visible but draws nothing.
## - No native sub-windows (headless, or the config embedded in the main window):
##   none, since hiding the main window would hide the config too.
static func main_window_hold_for(display_server: String, overlay_supported: bool, native_subwindows: bool) -> String:
	if not native_subwindows or display_server == "headless":
		return HOLD_NONE
	if display_server == "Wayland":
		return HOLD_NO_INPUT if overlay_supported else HOLD_NONE
	return HOLD_MINIMIZED


## Launch: keeps the main window off screen until Start (main_window_hold_for).
func _hold_main_window() -> void:
	main_window_held = true
	main_window_hold = main_window_hold_for(DisplayServer.get_name(), RSDisplay.supports_desktop_overlay(),
		not win_config.is_embedded())
	match main_window_hold:
		HOLD_MINIMIZED:
			get_window().mode = Window.MODE_MINIMIZED
		HOLD_NO_INPUT:
			mouse_pass.hold_no_input = true
	_log.i("main window held until Start: %s (%s)" % [main_window_hold, DisplayServer.get_name()])


## Start: puts the main window back on screen, before the config window hides.
## RSDisplay.start() then applies the overlay geometry and transparency.
func _release_main_window() -> void:
	if not main_window_held:
		return
	main_window_held = false
	match main_window_hold:
		HOLD_MINIMIZED:
			get_window().mode = Window.MODE_WINDOWED
		HOLD_NO_INPUT:
			mouse_pass.hold_no_input = false
	_log.i("main window released: %s" % main_window_hold)


## Config mode: an ordinary opaque window showing the config menu, overlay removed.
## The app boots into this; reopened via the floating-menu settings button.
## At launch the overlay is not started yet (main window held off screen,
## render gate on, no sources); a reopen later leaves it running and on screen.
func enter_config_mode() -> void:
	# Overlay out of the way: invisible (transparent) and unclickable (full
	# passthrough), floating menu hidden -- so only the native, movable config
	# window is visible. Order matters: hide the menu before set_click_through so the
	# passthrough region collector sees no visible UI and passes everything through.
	mouse_tracker.is_active = false
	btn_floating_menu.hide()
	get_tree().root.transparent_bg = true
	get_window().set_flag(Window.FLAG_TRANSPARENT, true)
	mouse_pass.set_click_through(true)
	_apply_overlay_render_gate()
	win_config.refresh_for_mode()
	win_config.show()
	_log.i("config mode: overlay %s + passthrough; config shown" % ("live" if overlay_active else "not started"))


## Overlay mode: the transparent, click-through desktop overlay; config hidden.
## Entered from the config window's primary button (RSWinConfig.save_and_start)
## or, once started, its X; the first time, this starts the overlay
## (_activate_overlay).
func enter_overlay_mode() -> void:
	_release_main_window()
	win_config.hide()
	btn_floating_menu.show()
	display.start()
	mouse_tracker.is_active = true
	_activate_overlay()


# ===================== SUBS, GIFT BATCHES, RESUBS, RAIDS =====================
## Subs, gift batches, resubs and raids from the relay, each event once and only
## while it is fresh. RSCustom alerts on subscribed and raided and RSSummaryMng
## counts them; sub_gifted and resubscribed have no alert (a gifted sub's alert
## comes from each recipient's subscribe event).
signal subscribed(data: RSTwitchEventData)
signal sub_gifted(data: RSTwitchEventData)
signal resubscribed(data: RSTwitchEventData)
signal raided(data: RSTwitchEventData)

## Read by the smoke test: passed on; dropped because the envelope id was seen
## before; not passed on because replayed or stale (RSCustom.sub_raid_stale_reason).
var sub_raid_routed: int = 0
var sub_raid_id_dupes: int = 0
var sub_raid_refused: int = 0
# Relay envelope ids already seen (any kind), in memory: a re-sent envelope
# (same id, new seq) is dropped. A crash re-delivers in the pre-ready backlog,
# which is never passed on anyway.
var _sub_raid_relay_ids := RSEffects.SeenIds.new(RSEffects.PAID_SEEN_CAP)


# Connects the relay's sub / gift / resub / raid signals, once (idempotent).
# Called from _start_sources, never at launch.
func _wire_sub_raids() -> void:
	for sig: StringName in RSNivekRelay.SUB_RAID_SIGNALS.values():
		if not nivek_relay.is_connected(sig, _on_relay_sub_raid):
			nivek_relay.connect(sig, _on_relay_sub_raid)


## The relay kind of an RSTwitchEventData type (channel.subscribe ->
## subscribe, ...), "" for any other type.
static func sub_raid_kind(type: String) -> String:
	for kind: String in RSNivekRelay.SUB_RAID_SUBSCRIPTIONS:
		if RSNivekRelay.SUB_RAID_SUBSCRIPTIONS[kind] == type:
			return kind
	return ""


# Two real events with the same content (two gifted subs to one viewer, one
# raider twice) have their own envelope ids, so each one shows.
func _on_relay_sub_raid(data: RSTwitchEventData) -> void:
	if data == null:
		return
	var kind := sub_raid_kind(data.type)
	if kind.is_empty():
		return
	if not data.relay_event_id.is_empty() \
			and _sub_raid_relay_ids.check_and_record("%s:%s" % [kind, data.relay_event_id]):
		sub_raid_id_dupes += 1
		_log.d("%s dropped: envelope already seen" % kind)
		return
	var stale: String = RSCustom.sub_raid_stale_reason(data)
	if not stale.is_empty():
		sub_raid_refused += 1
		_log.d("%s not passed on: %s" % [kind, stale])
		return
	sub_raid_routed += 1
	emit_signal(RSNivekRelay.SUB_RAID_SIGNALS[kind], data)


## Forgets the relay ids seen (the smoke test calls it between checks).
func clear_sub_raid_dedupe() -> void:
	_sub_raid_relay_ids = RSEffects.SeenIds.new(RSEffects.PAID_SEEN_CAP)


# ============================ STREAMER IDENTITY ==============================
## Times a ready frame filled a blank broadcaster_id / broadcaster_name (read
## by the smoke test).
var relay_identity_filled: int = 0


## nivek's ready frame named the streamer (RSNivekRelay.broadcaster_identity_received).
## Fills only blank settings, never replaces a saved value
## (fill_blank_broadcaster). Saves and refreshes the config window's channel row.
## Returns whether anything was filled. Logs the login only, never an id.
func apply_relay_identity(user_id: String, user_login: String) -> bool:
	var filled := fill_blank_broadcaster(settings, user_id, user_login)
	if filled.is_empty():
		return false
	relay_identity_filled += 1
	save_settings()
	_log.i("Broadcaster %s filled from the nivek relay: %s" % [" and ".join(filled), settings.broadcaster_name])
	if is_instance_valid(win_config) and win_config.has_method("refresh_twitch_identity"):
		win_config.refresh_twitch_identity()
	return true


## Fills blank `s.broadcaster_id` / `s.broadcaster_name` from a ready frame's
## identity and returns the names of the fields it filled ([] = nothing
## changed). A non-empty saved value is never replaced. The name is filled
## only together with the id, or when the saved id is the same account (an
## id with no name yet), never next to a different saved id. An invalid id
## (not digits) fills nothing; a blank login fills only the id. Pure, static
## for the smoke test.
static func fill_blank_broadcaster(s: RSSettings, user_id: String, user_login: String) -> PackedStringArray:
	var filled := PackedStringArray()
	if s == null:
		return filled
	var id := user_id.strip_edges()
	var login := user_login.strip_edges().to_lower()
	if id.is_empty() or not id.is_valid_int() or id.begins_with("-") or id.begins_with("+"):
		return filled
	var saved_id := s.broadcaster_id.strip_edges()
	if saved_id.is_empty():
		s.broadcaster_id = id
		filled.append("broadcaster_id")
	elif saved_id != id:
		return filled
	if not login.is_empty() and s.broadcaster_name.strip_edges().is_empty():
		s.broadcaster_name = login
		filled.append("broadcaster_name")
	return filled


# ========================== LOAD/SAVE CONFIG ==================================
func load_settings():
	# The config file is stored into user:// and only holds the custom data directory
	# where everything else is stored
	if FileAccess.file_exists(RSSettings._CONFIG_PATH):
		var error := RSSettings._config.load(RSSettings._CONFIG_PATH)
		if OK == error:
			var stored := str(RSSettings._config.get_value("RSSettings", "data_dir", OS.get_user_data_dir()))
			RSSettings.data_dir = stored
			if RSSettings.data_dir != stored:
				# The setter rejected it (not an absolute path, or the folder could
				# not be created), so we would be looking at the wrong folder.
				_settings_ini_locked = true
				loader.block_settings_save("the data folder in %s could not be used: '%s'" % [ProjectSettings.globalize_path(RSSettings._CONFIG_PATH), stored])
			_log.i("Data folder: %s" %RSSettings.data_dir)
		else:
			_log.e("Failed to load global configuration from %s: %d" % [RSSettings._CONFIG_PATH, error])
			# The data folder it points to is unknown: never rewrite it, and save
			# nothing into the default folder this session.
			_settings_ini_locked = true
			loader.block_settings_save("%s could not be read (error %d)" % [ProjectSettings.globalize_path(RSSettings._CONFIG_PATH), error])
	else:
		var error := RSSettings._config.save(RSSettings._CONFIG_PATH)
		if error != OK:
			_log.e("Failed to save global configuration from %s: %d" % [RSSettings._CONFIG_PATH, error])

	_log.i("Loading settings from %s..." % RSSettings.data_dir)
	settings = loader.load_settings(settings)
	if loader.last_load_unreadable:
		# settings.tres exists but could not be read (or was cut off, see
		# RSSettings.is_cut_off), and the defaults are now in memory: keep the
		# file, back it up and refuse every save this session.
		loader.quarantine_unreadable_settings()
	elif loader.last_load_main_unusable:
		# settings.tres exists but could not be used (unreadable, not an
		# RSSettings, or cut off), and the settings came from a complete
		# settings.tmp.tres instead. Keep a verified copy of the broken file
		# before any save replaces it; without one nothing is saved this
		# session (the loader blocks saves and the config window warns).
		loader.backup_unusable_settings_before_recovery()
	if not loader.last_load_unreadable and settings != null and not settings.migrated_keys.is_empty():
		# An older settings.tres with renamed keys (RSSettings.LEGACY_RENAMED_KEYS):
		# their values are already in the new properties. Keep a copy of the file
		# as it is, then save once (debounced) so the file holds the new keys;
		# nothing is reset. Without the copy nothing is saved this session (the
		# loader blocks saves and the config window warns). Names only, no values.
		if loader.backup_settings_before_migration():
			_log.i("Settings: migrated renamed key(s) %s; saving them under the new names." % ", ".join(settings.migrated_keys))
			mark_settings_dirty()
		else:
			_log.e("Settings: renamed key(s) %s not saved under the new names: no backup copy could be written." % ", ".join(settings.migrated_keys))
	if settings != null and not settings.unknown_keys().is_empty():
		# Keys from a newer version: kept as they are and written back on save.
		_log.i("Settings: keeping %d key(s) this version doesn't know: %s" % [settings.unknown_keys().size(), ", ".join(settings.unknown_keys())])


## Returns OK when settings.tres was written.
func save_settings() -> Error:
	# Absorbs any pending debounced save; a failed save stays dirty so the next
	# change, window close or quit retries it.
	_settings_dirty = false
	if _tmr_settings_save:
		_tmr_settings_save.stop()
	# settings.ini is written only when it doesn't hold data_dir yet (first run),
	# and never once it failed to load or held a folder we couldn't use.
	if not _settings_ini_locked and str(RSSettings._config.get_value("RSSettings", "data_dir", "")) != RSSettings.data_dir:
		_log.i("Saving data dir in settings.ini...")
		RSSettings._config.set_value("RSSettings", "data_dir", RSSettings.data_dir)
		RSSettings._config.save(RSSettings._CONFIG_PATH)
	_log.i("Saving settings...")
	var err: Error = loader.save_settings()
	if err != OK:
		_settings_dirty = true
		return err
	return OK


## Call after a UI handler changes RS.settings. Saves settings.tres once the
## changes stop for SETTINGS_SAVE_DELAY_S (each call restarts the timer).
func mark_settings_dirty() -> void:
	_settings_dirty = true
	if _tmr_settings_save and _tmr_settings_save.is_inside_tree():
		_tmr_settings_save.start()


func _flush_settings_save() -> void:
	if _settings_dirty:
		save_settings()


func _notification(what: int) -> void:
	# Window X / Alt+F4 quit without RS.quit(); save pending UI changes first.
	# Only when dirty, so test exits (get_tree().quit()) and untouched sessions
	# never write.
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		_flush_settings_save()
	# The minimized main window was restored (taskbar) before Start: back off
	# screen. Only the main window's focus reaches here, not the config window's.
	elif what == NOTIFICATION_WM_WINDOW_FOCUS_IN and main_window_held and main_window_hold == HOLD_MINIMIZED:
		get_window().mode = Window.MODE_MINIMIZED


func quit():
	_log.i("Exiting...")

	save_settings()
	user_mng.save_all()
	summary_mng.save_current_summary()
	
	get_tree().quit()


# =============================== UTILS =======================================
func play_sfx(
			_from_username: String = "",
			_info: RSCommandInfo = null,
			_args: PackedStringArray = [],
			which: String = "",
		) -> void:
	if which == "quack":
		$sfx/quack.stream = load("res://local_res/sfx_quack_0%s.ogg"%randi_range(1, 2))
		$sfx/quack.play()
		return
	
	for sfx_node: AudioStreamPlayer in %sfx.get_children():
		if sfx_node.name == which:
			sfx_node.play()
			break
